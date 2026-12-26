import Foundation

public enum SessionPhase: Equatable, Sendable {
    case idle
    case starting(MeasureMode)
    case measuring(MeasureMode)
    case stopping

    public var isActive: Bool { self != .idle }
}

public enum SessionError: Error, Equatable, Sendable {
    case notConnected
    case charging
    case lowBattery
    case sensorFault(CommandResult)
    case mtuTooSmall
    case startFailed(DeviceState, CommandResult)
    case noResponse
    case stoppedByPatch(DeviceState)
    case disconnected
    case unsupportedProtocol(UInt8)
    case modelRejected
    case transport(String)
    case recording(String)

    public var message: String {
        switch self {
        case .notConnected: return "Connect to the patch first."
        case .charging:
            return "The patch is on USB power. Unplug it to measure."
        case .lowBattery: return "The patch battery is low. Charge it, then try again."
        case .sensorFault(let result):
            return "A sensor on the patch failed (\(result.name)). Switch it off and on."
        case .mtuTooSmall:
            return "This connection's packets are too small for training mode. Reconnect, or use normal mode."
        case .startFailed(let state, let result):
            return "The patch did not start (\(state.name), \(result.name))."
        case .noResponse: return "The patch did not answer. Move closer and try again."
        case .stoppedByPatch(let state): return "The patch stopped measuring (\(state.name))."
        case .disconnected: return "The connection was lost, which stops the measurement."
        case .unsupportedProtocol(let version):
            return "The patch speaks protocol \(version); this app speaks \(EMGProtocol.version)."
        case .modelRejected: return "The patch rejected the model."
        case .transport(let message): return message
        case .recording(let message): return "Recording failed: \(message)"
        }
    }
}

public struct ActivationPoint: Equatable, Identifiable, Sendable {
    public var index: UInt32
    public var microvolts: UInt16
    public var id: UInt32 { index }
    /// Seconds since START.
    public var seconds: Double { Double(index) / EMGProtocol.activationRate }
}

/// A set in a recording, for labelling it.
public struct SetReference: Equatable, Hashable, Identifiable, Sendable {
    public var recording: URL
    public var number: Int
    public var detectedReps: Int
    public var id: String { "\(recording.lastPathComponent)#\(number)" }

    public init(recording: URL, number: Int, detectedReps: Int) {
        self.recording = recording
        self.number = number
        self.detectedReps = detectedReps
    }
}

/// Everything a screen shows, as one value that can cross threads.
public struct SessionSnapshot: Sendable {
    public var connection: TransportState = .disconnected
    public var deviceName: String?
    public var phase: SessionPhase = .idle
    public var status: PatchStatus?
    public var streams = StreamSummary()
    public var emgRateHz: Double?
    public var imuRateHz: Double?
    /// About the last 10 seconds.
    public var activation: [ActivationPoint] = []
    public var latestRep: RepResult?
    /// Reps the patch counted since the set (or measurement) began.
    public var repCount = 0
    public var inSet = false
    public var setsRecorded = 0
    public var recording: URL?
    /// Seconds since Start while a measurement is running.
    public var elapsed: TimeInterval = 0
    public var error: SessionError?

    public init() {}

    public var latestActivation: UInt16? { activation.last?.microvolts }
}

/// Runs a measurement: commands, the start check, sets, live values and recording.
///
/// Call everything on the serial queue the transport and scheduler use.
public final class PatchSession: PatchTransportDelegate {
    public static let startCheckDelay: TimeInterval = 2.5
    static let startRetryDelay: TimeInterval = 2.0
    /// Time for packets still queued on the patch to arrive after it stops.
    static let drainDelay: TimeInterval = 0.4
    static let stopTimeout: TimeInterval = 3.0
    static let lateRepWindow: TimeInterval = 1.5
    static let activationHistory = 500

    public let transport: PatchTransport
    private let scheduler: PatchScheduler
    private let recordingsDirectory: URL?
    private let appVersion: String

    /// Sent to the patch at each start.
    public var notch = true
    public var lowerFirst = false

    /// Something in `snapshot()` changed.
    public var onUpdate: (() -> Void)?
    /// A recorded set ended and wants its label.
    public var onSetEnded: ((SetReference) -> Void)?
    public var onRecordingFinished: ((URL) -> Void)?

    public private(set) var phase: SessionPhase = .idle
    public private(set) var status: PatchStatus?
    public private(set) var statistics = StreamStatistics()
    public private(set) var error: SessionError?
    public private(set) var latestRep: RepResult?
    public private(set) var repCount = 0

    private var recorder: Recorder?
    private var activation: [ActivationPoint] = []
    private var statusSerial = 0
    private var startSerial = 0
    private var startTime: TimeInterval = 0
    /// Cancels checks left over from an earlier start or stop.
    private var generation = 0
    private var draining = false
    private var openSet: Int?
    private var lastSet: (number: Int, endedAt: TimeInterval)?
    private var setCount = 0
    private var statusesSinceSave = 0
    private var pendingModel: UInt16?
    private var reportedWriteError = false

    /// With no `recordingsDirectory`, nothing is written.
    public init(transport: PatchTransport, scheduler: PatchScheduler,
                recordingsDirectory: URL?, appVersion: String) {
        self.transport = transport
        self.scheduler = scheduler
        self.recordingsDirectory = recordingsDirectory
        self.appVersion = appVersion
        transport.delegate = self
    }

    public var inSet: Bool { openSet != nil }
    public var recordingFolder: URL? { recorder?.folder }

    public func snapshot() -> SessionSnapshot {
        var s = SessionSnapshot()
        s.connection = transport.state
        s.deviceName = transport.deviceName
        s.phase = phase
        s.status = status
        s.streams = StreamSummary(statistics)
        s.emgRateHz = statistics.emgRateHz
        s.imuRateHz = statistics.imuRateHz
        s.activation = activation
        s.latestRep = latestRep
        s.repCount = repCount
        s.inSet = inSet
        s.setsRecorded = setCount
        s.recording = recorder?.folder
        s.elapsed = phase.isActive ? scheduler.now - startTime : 0
        s.error = error
        return s
    }

    private func changed() { onUpdate?() }

    private func fail(_ error: SessionError) {
        self.error = error
        changed()
    }

    public func clearError() {
        error = nil
        changed()
    }

    public func connect() { transport.connect() }

    /// Ends any measurement first, so that asking to disconnect is not reported as a loss.
    public func disconnect() {
        if phase != .idle {
            stop()
            finish(nil)
        }
        transport.disconnect()
    }

    // MARK: Measurement

    public func start(_ mode: MeasureMode) {
        guard phase == .idle else { return }
        guard transport.state == .connected else { return fail(.notConnected) }
        if let status {
            if status.proto != EMGProtocol.version { return fail(.unsupportedProtocol(status.proto)) }
            if status.state == .charging { return fail(.charging) }
            if status.state == .lowBattery { return fail(.lowBattery) }
        }
        error = nil
        statistics = StreamStatistics()
        activation = []
        latestRep = nil
        repCount = 0
        openSet = nil
        lastSet = nil
        setCount = 0
        draining = false
        reportedWriteError = false
        startTime = scheduler.now
        generation += 1

        if let recordingsDirectory {
            let meta = RecordingMeta(
                appVersion: appVersion, startTime: Date(),
                deviceName: transport.deviceName ?? EMGProtocol.deviceName, mode: mode,
                notch: notch, lowerFirst: lowerFirst,
                modelVersion: Int(status?.modelVersion ?? 0))
            do {
                recorder = try Recorder(parentDirectory: recordingsDirectory, meta: meta)
            } catch {
                return fail(.recording(error.localizedDescription))
            }
        }

        phase = .starting(mode)
        startSerial = statusSerial
        transport.writeControl(ControlCommand.setNotch(notch))
        transport.writeControl(ControlCommand.setLowerFirst(lowerFirst))
        transport.writeControl(ControlCommand.start(mode))
        scheduleStartCheck(after: PatchSession.startCheckDelay, retry: true)
        changed()
    }

    private func scheduleStartCheck(after delay: TimeInterval, retry: Bool) {
        let expected = generation
        scheduler.schedule(after: delay) { [weak self] in
            self?.checkStart(generation: expected, retry: retry)
        }
    }

    private func checkStart(generation expected: Int, retry: Bool) {
        guard expected == generation, case .starting(let mode) = phase else { return }
        if let status, statusSerial > startSerial {
            if status.state == (mode == .training ? .training : .normal) {
                phase = .measuring(mode)
                return changed()
            }
            switch (status.state, status.result) {
            case (.charging, _): return abortStart(.charging)
            case (.lowBattery, _): return abortStart(.lowBattery)
            case (.fault, let result): return abortStart(.sensorFault(result))
            case (_, .mtuTooSmall): return abortStart(.mtuTooSmall)
            case (.idle, .ok): break
            case (let state, let result): return abortStart(.startFailed(state, result))
            }
        }
        if retry {
            scheduleStartCheck(after: PatchSession.startRetryDelay, retry: false)
        } else {
            abortStart(.noResponse)
        }
    }

    private func abortStart(_ reason: SessionError) {
        transport.writeControl(ControlCommand.stop())
        finish(reason)
    }

    public func stop() {
        guard phase != .stopping else { return }
        if phase == .idle {
            // In case the patch is still measuring after a command got lost.
            if transport.state == .connected { transport.writeControl(ControlCommand.stop()) }
            return
        }
        if inSet { endSet() }
        phase = .stopping
        generation += 1
        transport.writeControl(ControlCommand.stop())
        let expected = generation
        scheduler.schedule(after: PatchSession.stopTimeout) { [weak self] in
            guard let self, expected == self.generation, self.phase == .stopping else { return }
            self.finish(nil)
        }
        changed()
    }

    /// Ends the measurement on the phone's side. `reason` is nil after a normal stop.
    private func finish(_ reason: SessionError?) {
        generation += 1
        if inSet { closeOpenSet() }
        phase = .idle
        draining = false
        if let recorder {
            self.recorder = nil
            if recorder.meta.sets.isEmpty && statistics.counts(.activation).packets == 0
                && statistics.counts(.emg).packets == 0 {
                recorder.discard()
            } else {
                recorder.updateSummary(statistics, status: status)
                recorder.finish(stopReason: reason?.message)
                if let writeError = recorder.writeError {
                    error = .recording(writeError.localizedDescription)
                }
                onRecordingFinished?(recorder.folder)
            }
        }
        if let reason { error = reason }
        changed()
    }

    // MARK: Sets

    private func marks() -> SetMarks {
        SetMarks(emg: statistics.nextIndex(.emg), imu: statistics.nextIndex(.imu),
                 activation: statistics.nextIndex(.activation),
                 seconds: scheduler.now - startTime)
    }

    public func beginSet() {
        guard case .measuring = phase, openSet == nil else { return }
        transport.writeControl(ControlCommand.setBegin())
        setCount = recorder?.beginSet(marks()) ?? setCount + 1
        openSet = setCount
        lastSet = nil
        latestRep = nil
        repCount = 0
        changed()
    }

    public func endSet() {
        guard openSet != nil else { return }
        transport.writeControl(ControlCommand.setEnd())
        closeOpenSet()
        changed()
    }

    private func closeOpenSet() {
        guard let number = openSet else { return }
        openSet = nil
        lastSet = (number, scheduler.now)
        guard let recorder else { return }
        recorder.endSet(number, marks: marks())
        recorder.updateSummary(statistics, status: status)
        recorder.saveMeta()
        recorder.flush()
        onSetEnded?(SetReference(recording: recorder.folder, number: number,
                                 detectedReps: repCount))
    }

    /// Labels a set, whether or not its recording is still being written.
    public func setLabel(_ label: SetLabel, for set: SetReference) {
        if let recorder, recorder.folder == set.recording {
            recorder.setLabel(label, set: set.number)
        } else {
            do {
                try RecordingStore(directory: set.recording.deletingLastPathComponent())
                    .setLabel(label, set: set.number, in: set.recording)
            } catch {
                return fail(.recording(error.localizedDescription))
            }
        }
        changed()
    }

    // MARK: Settings

    /// Takes effect at once, and at later starts.
    public func setNotch(_ on: Bool) {
        notch = on
        if transport.state == .connected { transport.writeControl(ControlCommand.setNotch(on)) }
    }

    /// Takes effect from the next set.
    public func setLowerFirst(_ on: Bool) {
        lowerFirst = on
        if transport.state == .connected {
            transport.writeControl(ControlCommand.setLowerFirst(on))
        }
    }

    /// Sends a model blob (`ModelBlob.pack`). The patch keeps it until it is switched off.
    public func uploadModel(_ blob: Data) {
        guard transport.state == .connected else { return fail(.notConnected) }
        guard ModelBlob.isValid(blob), let writes = ControlCommand.modelUpload(
            blob: blob, maxWriteLength: transport.maximumWriteLength) else {
            return fail(.modelRejected)
        }
        pendingModel = [UInt8](blob).u16(0)
        writes.forEach { transport.writeControl($0) }
    }

    // MARK: PatchTransportDelegate

    public func transport(_ transport: PatchTransport, didChange state: TransportState) {
        if state != .connected {
            status = nil
            pendingModel = nil
            if phase == .stopping {
                finish(nil)
            } else if phase != .idle {
                finish(.disconnected)
            }
        }
        changed()
    }

    public func transport(_ transport: PatchTransport, didReceiveStatus data: Data) {
        guard let new = PatchStatus(data: data) else { return }
        status = new
        statusSerial += 1
        if new.proto != EMGProtocol.version { error = .unsupportedProtocol(new.proto) }

        if let version = pendingModel {
            if new.modelVersion == version {
                pendingModel = nil
            } else if new.result == .modelRejected {
                pendingModel = nil
                error = .modelRejected
            }
        }

        switch phase {
        case .measuring where !new.state.isMeasuring:
            switch new.state {
            case .charging: finish(.charging)
            case .lowBattery: finish(.lowBattery)
            case .fault: finish(.sensorFault(new.result))
            default: finish(.stoppedByPatch(new.state))
            }
        case .stopping where !new.state.isMeasuring && !draining:
            draining = true
            let expected = generation
            scheduler.schedule(after: PatchSession.drainDelay) { [weak self] in
                guard let self, expected == self.generation, self.phase == .stopping else { return }
                self.finish(nil)
            }
        default:
            break
        }

        // Keep meta.json current in case the app is killed.
        statusesSinceSave += 1
        if statusesSinceSave >= 5, let recorder {
            statusesSinceSave = 0
            recorder.updateSummary(statistics, status: new)
            recorder.saveMeta()
            if let writeError = recorder.writeError, !reportedWriteError {
                reportedWriteError = true
                error = .recording(writeError.localizedDescription)
            }
        }
        changed()
    }

    public func transport(_ transport: PatchTransport, didReceiveData data: Data) {
        // Anything arriving while idle is left over from an earlier measurement.
        guard phase != .idle, let packet = DataPacket(data: data) else { return }
        statistics.add(packet)
        var repSet: Int?
        switch packet.payload {
        case .activation(let values):
            for (i, value) in values.enumerated() {
                activation.append(ActivationPoint(index: packet.header.firstIndex &+ UInt32(i),
                                                  microvolts: value))
            }
            if activation.count > PatchSession.activationHistory {
                activation.removeFirst(activation.count - PatchSession.activationHistory)
            }
        case .rep(let rep):
            latestRep = rep
            repCount = Int(rep.repNumber)
            // A rep can finish just as the set is ended.
            if let openSet {
                repSet = openSet
            } else if let lastSet, scheduler.now - lastSet.endedAt <= PatchSession.lateRepWindow {
                repSet = lastSet.number
            }
            if let repSet { recorder?.noteRep(Int(rep.repNumber), set: repSet) }
        case .emg, .imu:
            break
        }
        recorder?.append(packet, set: repSet)
        changed()
    }

    public func transport(_ transport: PatchTransport, didFail message: String) {
        fail(.transport(message))
    }
}
