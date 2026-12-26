import XCTest
@testable import EMGPatchKit

final class RecorderTests: XCTestCase {
    func testAFullRunIsReadBack() throws {
        var configuration = MockPatch.Configuration()
        configuration.clockStartMicros = UInt32.max - 20_000_000  // wraps during the first set
        let rig = try Rig(self, configuration: configuration)
        rig.startMeasuring(.training)
        rig.wait(1)

        rig.session.beginSet()
        rig.wait(45)
        rig.session.endSet()
        let first = try XCTUnwrap(rig.endedSets.first)
        XCTAssertEqual(first.number, 1)
        XCTAssertEqual(first.detectedReps, 10)
        // Labelled while the recording is still being written.
        let label = SetLabel(load: 270, loadUnit: .lb, reps: 10, reachedFailure: true,
                             repsLeftGuess: 0, notes: "felt \"heavy\", knees ok")
        rig.session.setLabel(label, for: first)
        rig.wait(5)

        rig.session.beginSet()
        rig.wait(12)
        rig.stop()  // ends the second set
        XCTAssertEqual(rig.session.phase, .idle)
        XCTAssertNil(rig.session.error)
        XCTAssertEqual(rig.endedSets.map(\.number), [1, 2])

        // Labelled after the recording has finished.
        let second = SetLabel(exercise: "Hack squat", load: 100, loadUnit: .kg, reps: 3)
        rig.session.setLabel(second, for: rig.endedSets[1])

        let recordings = rig.store.list()
        XCTAssertEqual(recordings.count, 1)
        let folder = try XCTUnwrap(recordings.first?.folder)
        XCTAssertEqual(folder.lastPathComponent, rig.finished.first?.lastPathComponent)
        XCTAssertTrue(folder.lastPathComponent.hasSuffix("_training"))
        let meta = recordings[0].meta
        XCTAssertTrue(meta.complete)
        XCTAssertNil(meta.stopReason)
        XCTAssertEqual(meta.appVersion, "1.0-test")
        XCTAssertEqual(meta.protocolVersion, 1)
        XCTAssertEqual(meta.deviceName, "EMG Patch (mock)")
        XCTAssertEqual(meta.mode, .training)
        XCTAssertTrue(meta.notch)
        XCTAssertNotNil(meta.endTime)
        XCTAssertEqual(meta.streams.lostPackets, 0)
        XCTAssertEqual(meta.patchDroppedPackets, 0)
        XCTAssertEqual(try XCTUnwrap(meta.emgRateHz), 2000.6, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(meta.imuRateHz), 399.4, accuracy: 0.01)

        // Samples: all there, in order, and as many as the run's length.
        let emg = try RecordingReader.emg(folder: folder)
        let imu = try RecordingReader.imu(folder: folder)
        let emgCount = emg.reduce(0) { $0 + $1.samples.count }
        let imuCount = imu.reduce(0) { $0 + $1.samples.count }
        XCTAssertEqual(emgCount, meta.streams.emg.samples)
        XCTAssertEqual(imuCount, meta.streams.imu.samples)
        XCTAssertEqual(emg.first?.firstIndex, 0)
        XCTAssertEqual(try XCTUnwrap(imu.first).firstIndex, 599, "frames before the start are skipped")
        for (a, b) in zip(emg, emg.dropFirst()) {
            XCTAssertEqual(a.firstIndex + UInt32(a.samples.count), b.firstIndex)
        }
        for (a, b) in zip(imu, imu.dropFirst()) {
            XCTAssertEqual(a.firstIndex + UInt32(a.samples.count), b.firstIndex)
        }
        // Start delay 1.5 s, then streaming until STOP: 1.5 + 1 + 45 + 5 + 12 s of samples.
        XCTAssertEqual(Double(emgCount) / 2000.6, 64.5, accuracy: 0.2)
        XCTAssertEqual(Double(imuCount) / 399.4, 64.5, accuracy: 0.2)

        let timestamps = try RecordingReader.timestamps(folder: folder)
        XCTAssertEqual(Set(timestamps.map(\.stream)), [.emg, .imu, .activation])
        XCTAssertTrue(timestamps.contains { $0.timeMicros < 10_000_000 }, "after the wrap")

        // Set boundaries.
        XCTAssertEqual(meta.sets.map(\.number), [1, 2])
        let one = meta.sets[0], two = meta.sets[1]
        XCTAssertEqual(Double(one.emgEnd! - one.emgStart!) / 2000.6, 45, accuracy: 0.1)
        XCTAssertEqual(Double(one.imuEnd! - one.imuStart!) / 399.4, 45, accuracy: 0.1)
        XCTAssertEqual(Double(one.activationEnd! - one.activationStart!) / 50, 45, accuracy: 0.3)
        XCTAssertEqual(try XCTUnwrap(one.endSeconds) - one.startSeconds, 45, accuracy: 0.001)
        XCTAssertEqual(Double(two.emgStart! - one.emgEnd!) / 2000.6, 5, accuracy: 0.1)
        XCTAssertEqual(Double(two.emgEnd! - two.emgStart!) / 2000.6, 12, accuracy: 0.1)
        XCTAssertLessThanOrEqual(two.emgEnd!, UInt32(emgCount))
        XCTAssertLessThanOrEqual(two.imuEnd!, imu.last!.firstIndex + UInt32(imu.last!.samples.count))

        // Labels.
        XCTAssertEqual(one.label, label)
        XCTAssertEqual(two.label, second)
        XCTAssertEqual(one.detectedReps, 10)
        XCTAssertGreaterThan(two.detectedReps, 1)

        // Rep rows carry their set, and fall inside its frames.
        let reps = try RecordingReader.rows(folder: folder, file: RecordingFiles.reps)
        XCTAssertEqual(reps.filter { $0[0] == "1" }.count, 10)
        XCTAssertEqual(reps.filter { $0[0] == "2" }.count, two.detectedReps)
        for row in reps where row[0] == "1" {
            XCTAssertGreaterThanOrEqual(UInt32(row[5])!, one.imuStart!)
            XCTAssertLessThanOrEqual(UInt32(row[6])!, one.imuEnd!)
        }
        let activation = try RecordingReader.rows(folder: folder, file: RecordingFiles.activation)
        XCTAssertEqual(activation.count, meta.streams.activation.samples)
    }

    func testNormalModeHasNoRawStreams() throws {
        let rig = try Rig(self)
        rig.startMeasuring(.normal)
        rig.session.beginSet()
        rig.wait(8)
        rig.stop()
        let folder = try XCTUnwrap(rig.finished.first)
        XCTAssertTrue(try RecordingReader.emg(folder: folder).isEmpty)
        XCTAssertTrue(try RecordingReader.imu(folder: folder).isEmpty)
        let set = try XCTUnwrap(rig.store.load(folder: folder)?.meta.sets.first)
        XCTAssertNil(set.emgStart)
        XCTAssertNil(set.imuEnd)
        XCTAssertNotNil(set.activationStart)
        XCTAssertGreaterThan(set.detectedReps, 0)
    }

    func testDataReachesDiskWhileRecordingAndACutFileStillReads() throws {
        let rig = try Rig(self)
        rig.startMeasuring(.training)
        rig.wait(10)
        let folder = try XCTUnwrap(rig.session.recordingFolder)
        // Over 32 KB per stream has been written out; meta.json exists from the start.
        let meta = try XCTUnwrap(rig.store.load(folder: folder)).meta
        XCTAssertFalse(meta.complete)
        var size = 0
        for _ in 0..<200 where size < 32 * 1024 {
            size = (try Data(contentsOf: folder.appendingPathComponent("emg.bin"))).count
            Thread.sleep(forTimeInterval: 0.01)
        }
        XCTAssertGreaterThanOrEqual(size, 32 * 1024)
        rig.stop()

        let url = folder.appendingPathComponent("emg.bin")
        let whole = try Data(contentsOf: url)
        let blocks = try RecordingReader.emg(folder: folder).count
        try whole.dropLast(7).write(to: url)
        XCTAssertEqual(try RecordingReader.emg(folder: folder).count, blocks - 1)
    }

    func testDelete() throws {
        let rig = try Rig(self)
        rig.startMeasuring(.normal)
        rig.stop()
        try rig.store.delete(folder: try XCTUnwrap(rig.finished.first))
        XCTAssertTrue(rig.store.list().isEmpty)
    }

    func testSameSecondGetsADifferentFolder() throws {
        let directory = try temporaryDirectory(self)
        let meta = RecordingMeta(appVersion: "1", startTime: Date(timeIntervalSince1970: 0),
                                 deviceName: "d", mode: .normal, notch: true)
        let a = try Recorder(parentDirectory: directory, meta: meta)
        let b = try Recorder(parentDirectory: directory, meta: meta)
        XCTAssertNotEqual(a.folder, b.folder)
        XCTAssertTrue(b.folder.lastPathComponent.hasSuffix("_2"))
        a.finish()
        b.discard()
        XCTAssertEqual(RecordingStore(directory: directory).list().count, 1)
    }
}
