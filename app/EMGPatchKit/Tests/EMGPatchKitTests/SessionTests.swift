import XCTest
@testable import EMGPatchKit

final class SessionTests: XCTestCase {
    func testConnectShowsStatus() throws {
        let rig = try Rig(self)
        let snapshot = rig.session.snapshot()
        XCTAssertEqual(snapshot.connection, .connected)
        XCTAssertEqual(snapshot.status?.state, .idle)
        XCTAssertEqual(snapshot.status?.batteryMillivolts, 3950)
        XCTAssertNil(snapshot.error)
    }

    func testStartWaitsForTheStartCheck() throws {
        let rig = try Rig(self)
        rig.session.start(.training)
        rig.wait(2.4)
        XCTAssertEqual(rig.session.phase, .starting(.training))
        // Data already flows after the patch's 1.5 s start delay.
        XCTAssertGreaterThan(rig.session.statistics.counts(.emg).packets, 0)
        rig.wait(0.2)
        XCTAssertEqual(rig.session.phase, .measuring(.training))
        XCTAssertEqual(rig.tap.writes.map(\.hex), ["0301", "0600", "0102"])
    }

    func testStartNeedsAConnection() throws {
        let rig = try Rig(self, connect: false)
        rig.session.start(.normal)
        XCTAssertEqual(rig.session.error, .notConnected)
        XCTAssertEqual(rig.session.phase, .idle)
        XCTAssertTrue(rig.store.list().isEmpty)
    }

    func testChargingAndLowBatteryAreRefusedAtOnce() throws {
        let rig = try Rig(self)
        rig.mock.charging = true
        rig.wait(1.1)
        rig.session.start(.normal)
        XCTAssertEqual(rig.session.error, .charging)
        XCTAssertTrue(rig.tap.writes.isEmpty)

        rig.mock.charging = false
        rig.mock.lowBattery = true
        rig.wait(1.1)
        rig.session.start(.normal)
        XCTAssertEqual(rig.session.error, .lowBattery)
    }

    func testThePatchRefusingIsSurfacedByTheStartCheck() throws {
        let rig = try Rig(self)
        rig.mock.charging = true  // no status has said so yet
        rig.session.start(.training)
        rig.wait(3)
        XCTAssertEqual(rig.session.phase, .idle)
        XCTAssertEqual(rig.session.error, .charging)
        XCTAssertTrue(rig.store.list().isEmpty, "a failed start leaves no folder")
    }

    func testSensorFault() throws {
        let rig = try Rig(self)
        rig.mock.sensorFault = true
        rig.session.start(.normal)
        rig.wait(3)
        XCTAssertEqual(rig.session.error, .sensorFault(.frontEndFailed))
        XCTAssertEqual(rig.session.phase, .idle)
    }

    func testMTUTooSmallForTrainingButNotNormal() throws {
        var configuration = MockPatch.Configuration()
        configuration.maximumWriteLength = 60
        let rig = try Rig(self, configuration: configuration)
        rig.session.start(.training)
        rig.wait(3)
        XCTAssertEqual(rig.session.error, .mtuTooSmall)
        XCTAssertEqual(rig.session.phase, .idle)
        rig.startMeasuring(.normal)
        XCTAssertNil(rig.session.error)
    }

    func testNoAnswer() throws {
        let rig = try Rig(self)
        rig.tap.swallowWrites = true
        rig.session.start(.training)
        rig.wait(4.4)
        XCTAssertEqual(rig.session.phase, .starting(.training))
        rig.wait(0.2)
        XCTAssertEqual(rig.session.phase, .idle)
        XCTAssertEqual(rig.session.error, .noResponse)
        XCTAssertEqual(rig.tap.writes.last, ControlCommand.stop())
        XCTAssertTrue(rig.store.list().isEmpty)
    }

    func testPluggingInTheChargerEndsAndKeepsTheRecording() throws {
        let rig = try Rig(self)
        rig.startMeasuring(.training)
        rig.session.beginSet()
        rig.wait(5)
        rig.mock.charging = true
        rig.wait(1.5)
        XCTAssertEqual(rig.session.phase, .idle)
        XCTAssertEqual(rig.session.error, .charging)
        let recording = try XCTUnwrap(rig.store.list().first)
        XCTAssertTrue(recording.meta.complete)
        XCTAssertEqual(recording.meta.stopReason, SessionError.charging.message)
        XCTAssertNotNil(recording.meta.sets.first?.emgEnd)
        XCTAssertEqual(rig.endedSets.count, 1, "the open set still asks for its label")
    }

    func testLosingTheConnection() throws {
        let rig = try Rig(self)
        rig.startMeasuring(.training)
        rig.wait(2)
        rig.mock.disconnect()
        XCTAssertEqual(rig.session.phase, .idle)
        XCTAssertEqual(rig.session.error, .disconnected)
        XCTAssertNil(rig.session.snapshot().status)
        XCTAssertTrue(try XCTUnwrap(rig.store.list().first).meta.complete)
    }

    func testDisconnectingOnPurposeIsNotAnError() throws {
        let rig = try Rig(self)
        rig.startMeasuring(.training)
        rig.session.beginSet()
        rig.wait(2)
        rig.session.disconnect()
        XCTAssertEqual(rig.session.phase, .idle)
        XCTAssertNil(rig.session.error)
        XCTAssertEqual(rig.session.snapshot().connection, .disconnected)
        let meta = try XCTUnwrap(rig.store.list().first).meta
        XCTAssertTrue(meta.complete)
        XCTAssertNil(meta.stopReason)
        XCTAssertNotNil(meta.sets.first?.emgEnd)
    }

    func testStopWhileStarting() throws {
        let rig = try Rig(self)
        rig.session.start(.training)
        rig.wait(0.5)
        rig.stop()
        XCTAssertEqual(rig.session.phase, .idle)
        XCTAssertNil(rig.session.error)
        rig.wait(2)
        XCTAssertEqual(rig.session.status?.state, .idle)
    }

    func testRestartingGivesASecondRecording() throws {
        let rig = try Rig(self)
        rig.startMeasuring(.training)
        rig.wait(1)
        rig.stop()
        rig.startMeasuring(.training)
        rig.wait(1)
        rig.stop()
        XCTAssertEqual(rig.store.list().count, 2)
        XCTAssertEqual(Set(rig.finished).count, 2)
        XCTAssertEqual(rig.session.statistics.totalLostPackets, 0)
    }

    func testSetsNeedAMeasurement() throws {
        let rig = try Rig(self)
        rig.session.beginSet()
        XCTAssertFalse(rig.session.inSet)
        XCTAssertTrue(rig.tap.writes.isEmpty)
    }

    func testNotchSetting() throws {
        let rig = try Rig(self)
        rig.session.setNotch(false)
        rig.startMeasuring(.normal)
        XCTAssertFalse(try XCTUnwrap(rig.session.status).flags.contains(.notch))
        rig.stop()
        XCTAssertFalse(try XCTUnwrap(rig.store.list().first).meta.notch)
    }

    func testInjectedLossIsCounted() throws {
        var configuration = MockPatch.Configuration()
        configuration.shouldDrop = { stream, seq in stream == .emg && (seq == 10 || seq == 11) }
        let rig = try Rig(self, configuration: configuration)
        rig.startMeasuring(.training)
        rig.wait(2)
        let counts = rig.session.statistics.counts(.emg)
        XCTAssertEqual(counts.lostPackets, 2)
        XCTAssertEqual(counts.missingSamples, 80)  // 40 samples a packet at this MTU
        XCTAssertEqual(rig.session.status?.txDropped, 2)
        XCTAssertEqual(rig.session.statistics.counts(.imu).lostPackets, 0)
        rig.stop()
        XCTAssertEqual(try XCTUnwrap(rig.store.list().first).meta.streams.emg.lostPackets, 2)
    }

    func testRandomLoss() throws {
        var configuration = MockPatch.Configuration()
        configuration.packetLoss = 0.05
        let rig = try Rig(self, configuration: configuration)
        rig.startMeasuring(.training)
        rig.wait(20)
        let lost = rig.session.statistics.totalLostPackets
        XCTAssertGreaterThan(lost, 20)
        // The tracker cannot see a loss before the first or after the last packet received.
        XCTAssertEqual(Double(lost), Double(rig.mock.droppedPackets), accuracy: 6)
        XCTAssertEqual(try XCTUnwrap(rig.session.statistics.emgRateHz), 2000.6, accuracy: 0.05)
    }

    func testModelUploadMakesPredictionsConfident() throws {
        var configuration = MockPatch.Configuration()
        configuration.maximumWriteLength = 80
        let rig = try Rig(self, configuration: configuration)
        let blob = try XCTUnwrap(ModelBlob.pack(
            version: 7, bias: 8, weights: .init(repeating: 0, count: 23),
            means: .init(repeating: 0, count: 23), scales: .init(repeating: 1, count: 23)))
        rig.session.uploadModel(blob)
        rig.wait(1)
        XCTAssertNil(rig.session.error)
        XCTAssertEqual(rig.session.status?.modelVersion, 7)

        rig.startMeasuring(.training)
        rig.session.beginSet()
        rig.wait(15)
        let rep = try XCTUnwrap(rig.session.latestRep)
        XCTAssertTrue(rep.confident)
        XCTAssertEqual(rep.modelVersion, 7)
        XCTAssertEqual(rep.features.count, 12, "only 12 features fit a 80-byte payload")
    }

    func testARejectedModel() throws {
        let rig = try Rig(self)
        rig.session.uploadModel(Data(count: 288))
        XCTAssertEqual(rig.session.error, .modelRejected)
        rig.session.clearError()
        // What the patch itself does with a bad blob.
        ControlCommand.modelUpload(blob: Data(count: 288), maxWriteLength: 182)!
            .forEach { rig.tap.writeControl($0) }
        rig.wait(0.5)
        XCTAssertEqual(rig.session.status?.result, .modelRejected)
        XCTAssertEqual(rig.session.status?.modelVersion, 0)
    }

    func testRepsAndRepsLeftFallThroughASet() throws {
        let rig = try Rig(self)
        rig.startMeasuring(.normal)
        var seen: [RepResult] = []
        var peak: UInt16 = 0
        rig.session.onUpdate = { [unowned rig] in
            peak = max(peak, rig.session.snapshot().latestActivation ?? 0)
            if let rep = rig.session.latestRep, rep.repNumber != seen.last?.repNumber {
                seen.append(rep)
            }
        }
        rig.session.beginSet()
        rig.wait(45)
        XCTAssertEqual(seen.map(\.repNumber), (1...10).map(UInt16.init))
        XCTAssertEqual(rig.session.repCount, 10)
        XCTAssertNil(seen[0].repsLeft)
        XCTAssertNil(seen[1].repsLeft)
        XCTAssertGreaterThan(try XCTUnwrap(seen[2].repsLeft), try XCTUnwrap(seen[9].repsLeft))
        XCTAssertFalse(seen[5].confident, "the built-in model is never confident")
        // Slower, stronger and lower in frequency at the end.
        XCTAssertGreaterThan(seen[9].features[0], seen[0].features[0])
        XCTAssertGreaterThan(seen[9].features[6], seen[0].features[6])
        XCTAssertLessThan(seen[9].features[7], seen[0].features[7])
        XCTAssertLessThanOrEqual(rig.session.snapshot().activation.count,
                                 PatchSession.activationHistory)
        XCTAssertGreaterThan(peak, 300)
    }
}

/// The signal the mock makes, not just its bookkeeping.
final class SyntheticSignalTests: XCTestCase {
    func testEMGGrowsStrongerAndSlower() throws {
        let rig = try Rig(self)
        rig.startMeasuring(.training)
        rig.session.beginSet()
        rig.wait(45)
        rig.stop()
        let folder = try XCTUnwrap(rig.finished.first)
        var samples: [UInt32: Int32] = [:]
        for block in try RecordingReader.emg(folder: folder) {
            for (i, v) in block.samples.enumerated() { samples[block.firstIndex + UInt32(i)] = v }
        }
        let set = try XCTUnwrap(rig.store.load(folder: folder)?.meta.sets.first)
        let plan = SyntheticRep.plan(count: 10)
        /// RMS and zero crossings per second during a rep's lift.
        func measure(_ rep: SyntheticRep) -> (rms: Double, crossings: Double) {
            let base = Double(set.emgStart!)
            let range = Int(base + (rep.start + 0.2) * 2000)..<Int(base + (rep.liftEnd - 0.2) * 2000)
            let values = range.map { Double(samples[UInt32($0)]!) }
            let crossings = zip(values, values.dropFirst()).filter { ($0 < 0) != ($1 < 0) }.count
            let rms = (values.reduce(0) { $0 + $1 * $1 } / Double(values.count)).squareRoot()
            return (rms * EMGProtocol.microvoltsPerCount,
                    Double(crossings) / (Double(values.count) / 2000))
        }
        let first = measure(plan[0]), last = measure(plan[9])
        XCTAssertGreaterThan(last.rms, first.rms * 1.5)
        XCTAssertLessThan(last.crossings, first.crossings * 0.85)
    }
}
