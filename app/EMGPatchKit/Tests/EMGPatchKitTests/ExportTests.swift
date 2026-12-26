import XCTest
@testable import EMGPatchKit

/// Stands in for the `bleak` library so that the real `tools/emg_logger.py` can be run on the
/// packets a test captured.
private let replayScript = """
import argparse, asyncio, os, sys, types
tools, packets, out = sys.argv[1:4]
sys.path.insert(0, tools)
data = [bytes.fromhex(l) for l in open(packets).read().split()]
status = bytes([1, 2, 0, 0]) + bytes(16)
callbacks = {}

class Client:
    mtu_size = 185
    def __init__(self, dev): pass
    async def __aenter__(self): return self
    async def __aexit__(self, *a): return False
    async def start_notify(self, uuid, cb): callbacks[uuid] = cb
    async def write_gatt_char(self, uuid, value, response=True):
        import emgproto as P
        if value[0] == P.OP_START:
            callbacks[P.UUID_STATUS](None, status)
        if value[0] == P.OP_SET_BEGIN:
            for p in data:
                callbacks[P.UUID_DATA](None, bytearray(p))

class Scanner:
    @staticmethod
    async def find_device_by_filter(f, timeout=0):
        return types.SimpleNamespace(name="replay", address="0")

sys.modules["bleak"] = types.SimpleNamespace(BleakClient=Client, BleakScanner=Scanner)
async def no_wait(seconds): pass
asyncio.sleep = no_wait
import emg_logger
sys.stdout = open(os.devnull, "w")
asyncio.new_event_loop().run_until_complete(emg_logger.run(
    argparse.Namespace(mode="training", seconds=0, out=out, no_notch=False)))
"""

final class ExportTests: XCTestCase {
    private func compareWithLogger(_ configuration: MockPatch.Configuration) throws {
        let tools = repositoryRoot.appendingPathComponent("tools")
        guard FileManager.default.fileExists(
            atPath: tools.appendingPathComponent("emg_logger.py").path) else {
            throw XCTSkip("tools are not next to the package")
        }
        let rig = try Rig(self, configuration: configuration)
        rig.startMeasuring(.training)
        rig.session.beginSet()
        rig.wait(20)
        rig.stop()
        let folder = try XCTUnwrap(rig.finished.first)

        let work = try temporaryDirectory(self)
        let packets = work.appendingPathComponent("packets.txt")
        try rig.tap.dataNotifications.map(\.hex).joined(separator: "\n")
            .write(to: packets, atomically: true, encoding: .utf8)
        try runTool("python3", ["-c", replayScript, tools.path, packets.path,
                            work.appendingPathComponent("python").path],
                environment: ["PYTHONDONTWRITEBYTECODE": "1"])
        let urls = try CSVExporter.export(folder: folder, to: work, prefix: "swift")
        XCTAssertEqual(urls.count, 6)

        for name in ["emg", "imu", "act", "reps", "timestamps"] {
            let expected = try Data(contentsOf: work.appendingPathComponent("python_\(name).csv"))
            let actual = try Data(contentsOf: work.appendingPathComponent("swift_\(name).csv"))
            let a = String(decoding: expected, as: UTF8.self).components(separatedBy: "\r\n")
            let b = String(decoding: actual, as: UTF8.self).components(separatedBy: "\r\n")
            XCTAssertGreaterThan(a.count, 3, "\(name) has rows")
            XCTAssertEqual(a.count, b.count, name)
            if let i = zip(a, b).enumerated().first(where: { $0.element.0 != $0.element.1 })?.offset {
                XCTFail("\(name) line \(i): logger \(a[i]) / app \(b[i])")
            }
            XCTAssertEqual(expected, actual, name)
        }
    }

    func testExportIsByteForByteWhatTheLoggerWrites() throws {
        try compareWithLogger(MockPatch.Configuration())
    }

    func testExportWithShortRepsAndLostPackets() throws {
        var configuration = MockPatch.Configuration()
        configuration.maximumWriteLength = 80
        configuration.packetLoss = 0.02
        try compareWithLogger(configuration)
    }

    func testRoundingMatchesPython() throws {
        var values = [0.0, -0.0, 0.0005, -0.0005, 0.0015, 1.0005, 2.675, -1.2345, 1234.5675,
                      403_343.4805, -403_343.5286]
        var generator = SeededGenerator(seed: 3)
        for _ in 0..<2000 { values.append((generator.unit() - 0.5) * 1000) }
        for i in -3000...3000 { values.append(Double(i) / 4096) }
        let input = values.map { String($0.bitPattern) }.joined(separator: "\n")
        let script = """
        import struct, sys
        for line in sys.stdin.read().split():
            v = struct.unpack("<d", struct.pack("<Q", int(line)))[0]
            print(round(v, 3), round(v, 5))
        """
        let lines = try runTool("python3", ["-c", script], input: input).split(separator: "\n")
        XCTAssertEqual(lines.count, values.count)
        for (value, line) in zip(values, lines) {
            XCTAssertEqual("\(CSVExporter.rounded(value, places: 3)) "
                + CSVExporter.rounded(value, places: 5), String(line), "\(value)")
        }
    }

    func testSetsFile() throws {
        let rig = try Rig(self)
        rig.startMeasuring(.normal)
        rig.session.beginSet()
        rig.wait(3)
        rig.session.endSet()
        rig.session.setLabel(SetLabel(load: 2.5, loadUnit: .kg, notes: "a, \"b\""),
                             for: rig.endedSets[0])
        rig.stop()
        let work = try temporaryDirectory(self)
        try CSVExporter.export(folder: rig.finished[0], to: work, prefix: "p")
        let text = try String(contentsOf: work.appendingPathComponent("p_sets.csv"),
                              encoding: .utf8)
        XCTAssertTrue(text.contains("Leg press,2.5,kg,,0,,"), text)
        XCTAssertTrue(text.contains("\"a, \"\"b\"\"\""), text)
    }

    func testZipOpensWithPython() throws {
        let rig = try Rig(self)
        rig.startMeasuring(.training)
        rig.wait(5)
        rig.stop()
        let folder = rig.finished[0]
        let zip = try temporaryDirectory(self).appendingPathComponent("r.zip")
        try ZipArchive.zip(folder: folder, to: zip)
        let script = """
        import sys, zipfile
        with zipfile.ZipFile(sys.argv[1]) as z:
            assert z.testzip() is None
            for i in z.infolist():
                assert z.read(i) == open(sys.argv[2] + "/" + i.filename.split("/", 1)[1], "rb").read()
                print(i.filename)
        """
        let names = try runTool("python3", ["-c", script, zip.path, folder.path])
            .split(separator: "\n").map(String.init)
        XCTAssertEqual(names, ["act.csv", "emg.bin", "imu.bin", "meta.json", "reps.csv",
                               "timestamps.bin"].map { "\(folder.lastPathComponent)/\($0)" })
    }
}
