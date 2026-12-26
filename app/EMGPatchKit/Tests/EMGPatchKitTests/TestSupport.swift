import Foundation
import XCTest
@testable import EMGPatchKit

/// The `emg-patch` folder, found from this file's path.
let repositoryRoot: URL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // EMGPatchKitTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // EMGPatchKit
    .deletingLastPathComponent()  // app
    .deletingLastPathComponent()  // emg-patch

func bytes(hex: String) -> Data {
    let chars = Array(hex)
    return Data(stride(from: 0, to: chars.count - 1, by: 2).map {
        UInt8(String(chars[$0...($0 + 1)]), radix: 16)!
    })
}

extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}

func temporaryDirectory(_ test: XCTestCase) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("emgkit-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    test.addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return url
}

/// Runs a tool from PATH and returns its standard output, or skips the test without the tool.
@discardableResult
func runTool(_ tool: String, _ arguments: [String], input: String? = nil,
         environment: [String: String] = [:]) throws -> String {
    #if os(iOS)
    throw XCTSkip("no subprocesses on iOS")
    #else
    let search = (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin")
        .split(separator: ":")
    var path = tool.hasPrefix("/") ? tool : nil
    if path == nil {
        path = search.map { "\($0)/\(tool)" }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    guard let path else { throw XCTSkip("\(tool) is not installed") }

    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
    let out = Pipe(), errors = Pipe(), stdin = Pipe()
    process.standardOutput = out
    process.standardError = errors
    process.standardInput = stdin
    try process.run()
    stdin.fileHandleForWriting.write(Data((input ?? "").utf8))
    try stdin.fileHandleForWriting.close()
    let output = out.fileHandleForReading.readDataToEndOfFile()
    let problem = errors.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 0,
                   "\(tool) failed: \(String(decoding: problem, as: UTF8.self))")
    return String(decoding: output, as: UTF8.self)
    #endif
}

/// Passes everything through to a `MockPatch`, keeping the data notifications, and can
/// swallow writes.
final class TapTransport: PatchTransport, PatchTransportDelegate {
    let inner: PatchTransport
    weak var delegate: PatchTransportDelegate?
    var dataNotifications: [Data] = []
    var writes: [Data] = []
    var swallowWrites = false

    init(_ inner: PatchTransport) {
        self.inner = inner
        inner.delegate = self
    }

    var state: TransportState { inner.state }
    var deviceName: String? { inner.deviceName }
    var maximumWriteLength: Int { inner.maximumWriteLength }
    func connect() { inner.connect() }
    func disconnect() { inner.disconnect() }

    func writeControl(_ data: Data) {
        writes.append(data)
        if !swallowWrites { inner.writeControl(data) }
    }

    func transport(_ transport: PatchTransport, didChange state: TransportState) {
        delegate?.transport(self, didChange: state)
    }

    func transport(_ transport: PatchTransport, didReceiveStatus data: Data) {
        delegate?.transport(self, didReceiveStatus: data)
    }

    func transport(_ transport: PatchTransport, didReceiveData data: Data) {
        dataNotifications.append(data)
        delegate?.transport(self, didReceiveData: data)
    }

    func transport(_ transport: PatchTransport, didFail message: String) {
        delegate?.transport(self, didFail: message)
    }
}

/// A mock patch, a session on top of it and virtual time.
final class Rig {
    let scheduler = ManualScheduler()
    let mock: MockPatch
    let tap: TapTransport
    let session: PatchSession
    let directory: URL
    var endedSets: [SetReference] = []
    var finished: [URL] = []

    init(_ test: XCTestCase, configuration: MockPatch.Configuration = .init(),
         connect: Bool = true) throws {
        directory = try temporaryDirectory(test)
        mock = MockPatch(scheduler: scheduler, configuration: configuration)
        tap = TapTransport(mock)
        session = PatchSession(transport: tap, scheduler: scheduler,
                               recordingsDirectory: directory, appVersion: "1.0-test")
        session.onSetEnded = { [unowned self] in endedSets.append($0) }
        session.onRecordingFinished = { [unowned self] in finished.append($0) }
        if connect {
            session.connect()
            wait(1.5)
        }
    }

    func wait(_ seconds: TimeInterval) { scheduler.advance(by: seconds) }

    var store: RecordingStore { RecordingStore(directory: directory) }

    func startMeasuring(_ mode: MeasureMode, file: StaticString = #filePath, line: UInt = #line) {
        session.start(mode)
        wait(3)
        XCTAssertEqual(session.phase, .measuring(mode), file: file, line: line)
    }

    func stop() {
        session.stop()
        wait(3)
    }
}
