import XCTest
@testable import EMGPatchKit

/// Packets as `firmware/tests/host/test_proto.c` lays them out with the firmware's C structs.
private let golden: [String: String] = [
    "status": "01022600480f0700010002000300040015cd5b07",
    "emg": "01010102a086010000ffffff02000300ffffffffff7f000080",
    "imu": "020101022a00000000ffffff010002000100feff0300fcff0500faff1040f0bf"
        + "0000001000f0ff7f",
    "act": "030101023200000000ffffff0400050000000100fa00ffff0c00",
    "rep": "040001022413000000ffffff040017000400010007000e02a00f000024130000"
        + "000000000000003f0000803f0000c03f00000040000020400000404000006040"
        + "00008040000090400000a0400000b0400000c0400000d0400000e0400000f040"
        + "00000041000008410000104100001841000020410000284100003041",
    "rep_short": "040001022413000000ffffff040006000400000007009cffa00f000024130000"
        + "000000000000003f0000803f0000c03f0000004000002040",
]

final class GoldenVectorTests: XCTestCase {
    private func packet(_ name: String) throws -> DataPacket {
        try XCTUnwrap(DataPacket(data: bytes(hex: golden[name]!)))
    }

    /// Builds the C program and feeds it a model blob, as `tools/test_emgproto.py` does.
    private func cOutput(modelBlob: Data) throws -> [String: String] {
        let firmware = repositoryRoot.appendingPathComponent("firmware")
        let source = firmware.appendingPathComponent("tests/host/test_proto.c")
        guard FileManager.default.fileExists(atPath: source.path) else {
            throw XCTSkip("firmware sources are not next to the package")
        }
        let executable = try temporaryDirectory(self).appendingPathComponent("test_proto")
        try runTool("gcc", [
            "-std=c11", "-Wall", "-Wextra", "-Werror",
            "-I", firmware.appendingPathComponent("lib/sigproc").path, source.path,
            firmware.appendingPathComponent("lib/sigproc/fail_model.c").path,
            firmware.appendingPathComponent("lib/sigproc/sp_dsp.c").path,
            "-lm", "-o", executable.path,
        ])
        let output = try runTool(executable.path, [], input: modelBlob.hex + "\n")
        var lines: [String: String] = [:]
        for line in output.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1)
            lines[String(parts[0])] = String(parts[1])
        }
        return lines
    }

    func testVectorsStillMatchTheFirmwareStructs() throws {
        let output = try cOutput(modelBlob: Data())
        for (name, hex) in golden {
            XCTAssertEqual(output[name], hex, name)
        }
    }

    func testStatus() throws {
        let status = try XCTUnwrap(PatchStatus(data: bytes(hex: golden["status"]!)))
        XCTAssertEqual(status.proto, 1)
        XCTAssertEqual(status.state, .training)
        XCTAssertEqual(status.result, .ok)
        XCTAssertEqual(status.flags, [.leadOffN, .notch, .crystalTime])
        XCTAssertFalse(status.leadOffP)
        XCTAssertTrue(status.leadOffN)
        XCTAssertEqual(status.batteryMillivolts, 3912)
        XCTAssertEqual(status.modelVersion, 7)
        XCTAssertEqual([status.emgBadFrames, status.emgOverruns, status.imuOverruns,
                        status.txDropped], [1, 2, 3, 4])
        XCTAssertEqual(status.timeMicros, 123_456_789)
        XCTAssertEqual(status.encoded().hex, golden["status"])
        XCTAssertNil(PatchStatus(data: bytes(hex: "0102")))
    }

    func testEMG() throws {
        let p = try packet("emg")
        XCTAssertEqual(p.header.stream, .emg)
        XCTAssertEqual(p.header.seq, 513)
        XCTAssertEqual(p.header.firstIndex, 100_000)
        XCTAssertEqual(p.header.timeMicros, 0xFFFF_FF00)
        XCTAssertEqual(p.header.timestampIndex, 100_002)
        XCTAssertEqual(p.payload, .emg([-1, 8_388_607, -8_388_608]))
    }

    func testIMU() throws {
        let p = try packet("imu")
        XCTAssertEqual(p.header.stream, .imu)
        XCTAssertEqual(p.header.firstIndex, 42)
        XCTAssertEqual(p.header.timeIndexOffset, 1)
        XCTAssertEqual(p.payload, .imu([
            IMUFrame(gx: 1, gy: -2, gz: 3, ax: -4, ay: 5, az: -6),
            IMUFrame(gx: 16400, gy: -16400, gz: 0, ax: 4096, ay: -4096, az: 32767),
        ]))
    }

    func testActivation() throws {
        let p = try packet("act")
        XCTAssertEqual(p.header.stream, .activation)
        XCTAssertEqual(p.payload, .activation([0, 1, 250, 65535, 12]))
    }

    func testRep() throws {
        guard case .rep(let rep) = try packet("rep").payload else { return XCTFail("not a rep") }
        XCTAssertEqual(rep.repNumber, 4)
        XCTAssertTrue(rep.confident)
        XCTAssertEqual(rep.modelVersion, 7)
        XCTAssertEqual(rep.repsLeft, 5.26)
        XCTAssertEqual(rep.startFrame, 4000)
        XCTAssertEqual(rep.endFrame, 4900)
        XCTAssertEqual(rep.features.count, 23)
        XCTAssertEqual(rep.features, (0..<23).map { 0.5 * Float($0) })
    }

    func testShortRepOnASmallMTU() throws {
        guard case .rep(let rep) = try packet("rep_short").payload else {
            return XCTFail("not a rep")
        }
        XCTAssertNil(rep.repsLeft)
        XCTAssertFalse(rep.confident)
        XCTAssertEqual(rep.features.count, 6)
    }

    func testEncodingGivesTheSameBytes() throws {
        for name in ["emg", "imu", "act", "rep", "rep_short"] {
            XCTAssertEqual(try packet(name).encoded().hex, golden[name], name)
        }
    }

    func testTruncatedAndUnknownPacketsAreRejected() {
        for name in ["emg", "imu", "act", "rep", "rep_short"] {
            let data = bytes(hex: golden[name]!)
            XCTAssertNil(DataPacket(data: data.prefix(data.count - 1)), name)
        }
        XCTAssertNil(DataPacket(data: Data(count: 4)))
        XCTAssertNil(DataPacket(data: Data([9] + [UInt8](repeating: 0, count: 20))))
    }

    func testDecodingASliceWithANonZeroStartIndex() throws {
        let padded = Data([0xAA, 0xBB]) + bytes(hex: golden["act"]!)
        let p = try XCTUnwrap(DataPacket(data: padded.dropFirst(2)))
        XCTAssertEqual(p.payload, .activation([0, 1, 250, 65535, 12]))
    }

    private var exampleBlob: Data {
        ModelBlob.pack(version: 7, bias: 8, weights: (0..<23).map { Float(0.1 * Double($0)) },  // as Python rounds
                       means: .init(repeating: 1, count: 23),
                       scales: .init(repeating: 2, count: 23))!
    }

    func testModelBlobMatchesPython() throws {
        let tools = repositoryRoot.appendingPathComponent("tools")
        guard FileManager.default.fileExists(
            atPath: tools.appendingPathComponent("emgproto.py").path) else {
            throw XCTSkip("tools are not next to the package")
        }
        let script = """
        import emgproto as P
        print(P.pack_model(7, 8.0, [0.1 * i for i in range(23)], [1.0] * 23, [2.0] * 23).hex())
        """
        let python = try runTool("python3", ["-c", script],
                             environment: ["PYTHONPATH": tools.path,
                                           "PYTHONDONTWRITEBYTECODE": "1"])
        XCTAssertEqual(exampleBlob.count, 288)
        XCTAssertEqual(exampleBlob.hex, python.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func testModelBlobIsAcceptedByTheFirmwareLoader() throws {
        XCTAssertTrue(ModelBlob.isValid(exampleBlob))
        XCTAssertEqual(try cOutput(modelBlob: exampleBlob)["model_load"], "0 7")

        var corrupt = exampleBlob
        corrupt[10] ^= 1
        XCTAssertFalse(ModelBlob.isValid(corrupt))
        XCTAssertEqual(try cOutput(modelBlob: corrupt)["model_load"], "-3 0")
    }
}

final class CommandTests: XCTestCase {
    func testCommandEncodings() {
        XCTAssertEqual(ControlCommand.start(.normal).hex, "0101")
        XCTAssertEqual(ControlCommand.start(.training).hex, "0102")
        XCTAssertEqual(ControlCommand.stop().hex, "02")
        XCTAssertEqual(ControlCommand.setNotch(true).hex, "0301")
        XCTAssertEqual(ControlCommand.setNotch(false).hex, "0300")
        XCTAssertEqual(ControlCommand.setBegin().hex, "04")
        XCTAssertEqual(ControlCommand.setEnd().hex, "05")
        XCTAssertEqual(ControlCommand.setLowerFirst(true).hex, "0601")
        XCTAssertEqual(ControlCommand.modelBegin(length: 288).hex, "102001")
        XCTAssertEqual(ControlCommand.modelData(offset: 0x0102, bytes: Data([0xAB])).hex, "110201ab")
        XCTAssertEqual(ControlCommand.modelCommit().hex, "12")
    }

    func testModelUploadIsSplitToTheWriteLength() throws {
        let blob = Data((0..<288).map { UInt8($0 & 0xFF) })
        for length in [4, 20, 182, 244, 512] {
            let writes = try XCTUnwrap(
                ControlCommand.modelUpload(blob: blob, maxWriteLength: length))
            XCTAssertEqual(writes.first, ControlCommand.modelBegin(length: 288))
            XCTAssertEqual(writes.last, ControlCommand.modelCommit())
            var rebuilt = [UInt8]()
            for write in writes.dropFirst().dropLast() {
                let b = [UInt8](write)
                XCTAssertLessThanOrEqual(b.count, length)
                XCTAssertEqual(b[0], 0x11)
                XCTAssertEqual(Int(b.u16(1)), rebuilt.count)
                rebuilt += b.dropFirst(3)
            }
            XCTAssertEqual(Data(rebuilt), blob)
        }
        XCTAssertNil(ControlCommand.modelUpload(blob: blob, maxWriteLength: 3))
        XCTAssertNil(ControlCommand.modelUpload(blob: Data(count: 513), maxWriteLength: 100))
    }

    func testConstants() {
        XCTAssertEqual(EMGProtocol.featureNames.count, 23)
        XCTAssertEqual(EMGProtocol.featureNames[0], "lift_s")
        XCTAssertEqual(EMGProtocol.featureNames[11], "d_lift_s")
        XCTAssertEqual(EMGProtocol.featureNames[22], "rep_num")
        XCTAssertEqual(EMGProtocol.microvoltsPerCount, 0.04808, accuracy: 0.00001)
        XCTAssertEqual(CRC32.checksum("123456789".utf8), 0xCBF4_3926)
    }

    /// The app declares these separately in places, so hold them to the header.
    func testUUIDsMatchProtoHeader() throws {
        let header = repositoryRoot.appendingPathComponent("firmware/src/proto.h")
        guard let text = try? String(contentsOf: header, encoding: .utf8) else {
            throw XCTSkip("firmware sources are not next to the package")
        }
        for (name, uuid) in [("SERVICE", EMGProtocol.serviceUUID),
                             ("CONTROL", EMGProtocol.controlUUID),
                             ("STATUS", EMGProtocol.statusUUID), ("DATA", EMGProtocol.dataUUID)] {
            let first = uuid.prefix(8)
            XCTAssertNotNil(text.range(of: "EMG_UUID_\(name)\\s+EMG_UUID_ENCODE\\(0x\(first)\\)",
                                       options: .regularExpression), name)
            XCTAssertTrue(uuid.hasSuffix("-7a2c-4b5e-9d1f-6c8a5b3e4f10"))
        }
    }
}

final class StatisticsTests: XCTestCase {
    func testRateFitAcrossATimestampWrap() {
        var fit = RateFit()
        XCTAssertNil(fit.rateHz)
        for i in 0..<200 {
            let index = i * 20 + 19
            let t = (0xFFFF_F000 + Int(Double(index) * 500.25)) & 0xFFFF_FFFF
            fit.add(index: UInt32(index), timeMicros: UInt32(t))
        }
        XCTAssertEqual(try XCTUnwrap(fit.rateHz), 1e6 / 500.25, accuracy: 0.01)
    }

    func testRateFitStaysExactOverHours() {
        var fit = RateFit()
        // 3 hours of 30 ms packets at 2000.6 Hz: the clock wraps twice.
        for i in 1...360_000 {
            let index = i * 60
            let t = UInt64((Double(index) / 2000.6 * 1e6).rounded())
            fit.add(index: UInt32(index), timeMicros: UInt32(truncatingIfNeeded: t))
        }
        XCTAssertEqual(try XCTUnwrap(fit.rateHz), 2000.6, accuracy: 0.0001)
    }

    func testLossAcrossASequenceWrap() {
        var tracker = SequenceTracker()
        for seq: UInt16 in [65533, 65534, 65535, 0, 1] { tracker.add(seq: seq) }
        XCTAssertEqual(tracker.lost, 0)
        var lossy = SequenceTracker()
        XCTAssertEqual(lossy.add(seq: 65534), 0)
        XCTAssertEqual(lossy.add(seq: 1), 2)  // 65535 and 0
        XCTAssertEqual(lossy.add(seq: 3), 1)
        XCTAssertEqual(lossy.lost, 3)
        XCTAssertEqual(lossy.received, 3)
    }

    func testGapsFromFirstIndex() {
        var tracker = IndexTracker()
        XCTAssertEqual(tracker.add(firstIndex: 600, count: 16), 0)  // baseline, not a gap
        XCTAssertEqual(tracker.add(firstIndex: 616, count: 16), 0)
        XCTAssertEqual(tracker.add(firstIndex: 664, count: 16), 32)
        XCTAssertEqual(tracker.missing, 32)
        XCTAssertEqual(tracker.samples, 48)
        XCTAssertEqual(tracker.nextIndex, 680)
    }
}
