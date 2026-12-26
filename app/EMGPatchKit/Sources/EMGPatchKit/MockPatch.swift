import Foundation

/// A patch that exists only in software, for the simulator and tests. It answers commands as
/// the firmware does (`firmware/src/main.c`, `pipeline.c`) and sends wire-format packets for a
/// synthetic leg-press set that goes to failure after each SET_BEGIN.
///
/// Call everything on the scheduler's queue.
public final class MockPatch: PatchTransport {
    public struct Configuration {
        /// MTU - 3; 182 is what many iPhones negotiate.
        public var maximumWriteLength = 182
        public var connectDelay: TimeInterval = 0.4
        public var commandDelay: TimeInterval = 0.03
        public var startDelay: TimeInterval = 1.5
        public var repsPerSet = 10
        /// Each sensor's own oscillator: not quite nominal.
        public var emgRateHz = 2000.6
        public var imuRateHz = 399.4
        /// Chance that a data packet is dropped.
        public var packetLoss = 0.0
        /// Drops chosen packets, for tests.
        public var shouldDrop: ((StreamID, UInt16) -> Bool)?
        public var seed: UInt64 = 1
        /// Value of the timestamp clock when a measurement starts.
        public var clockStartMicros: UInt32 = 0
        public var batteryMillivolts: UInt16 = 3950

        public init() {}
    }

    public var configuration: Configuration

    /// USB power attached: stops a measurement and refuses START.
    public var charging = false { didSet { powerChanged() } }
    public var lowBattery = false { didSet { powerChanged() } }
    public var sensorFault = false
    public var leadOffP = false
    public var leadOffN = false

    public weak var delegate: PatchTransportDelegate?
    public private(set) var state: TransportState = .disconnected
    public var deviceName: String? { state == .connected ? "EMG Patch (mock)" : nil }
    public var maximumWriteLength: Int { configuration.maximumWriteLength }

    /// Data packets dropped since START, as `tx_dropped` in the status.
    public private(set) var droppedPackets = 0

    private let scheduler: PatchScheduler
    private var random: SeededGenerator
    /// Changes on every connect and disconnect, to cancel what was scheduled before.
    private var link = 0
    /// Changes on every start and stop of the streams.
    private var run = 0

    private var deviceState: DeviceState = .idle
    private var result: CommandResult = .ok
    private var notch = true
    private var lowerFirst = false
    private var inSet = false
    private var modelVersion: UInt16 = 0
    private var modelBuffer: [UInt8] = []
    private var commandQueue: [[UInt8]] = []
    private var busy = false

    // Streaming
    private var training = false
    private var emgStartTime: TimeInterval = 0
    private var imuStartTime: TimeInterval = 0
    private var emgProduced = 0
    private var imuProduced = 0
    private var actIndex = 0
    private var actSamples = 0
    private var actSum = 0.0
    private var actValues: [UInt16] = []
    private var emgBuffer: [Int32] = []
    private var emgBufferFirst = 0
    private var emgPerPacket = 60
    private var imuPerPacket = 16
    private var sequence: [StreamID: UInt16] = [:]
    private var emgPhase = [0.0, 1.3, 4.1]
    private var mmgPhase = 0.0
    private var plan: [SyntheticRep] = []
    private var setStartTime: TimeInterval = 0
    private var setBaseFrame = 0
    private var nextRep = 0

    public init(scheduler: PatchScheduler, configuration: Configuration = Configuration()) {
        self.scheduler = scheduler
        self.configuration = configuration
        random = SeededGenerator(seed: configuration.seed)
    }

    private var measuring: Bool { deviceState.isMeasuring }

    private func later(_ delay: TimeInterval, _ action: @escaping (MockPatch) -> Void) {
        let expected = link
        scheduler.schedule(after: delay) { [weak self] in
            guard let self, expected == self.link else { return }
            action(self)
        }
    }

    // MARK: Link

    public func connect() {
        guard state == .disconnected else { return }
        link += 1
        setState(.connecting)
        later(configuration.connectDelay) { mock in
            mock.setState(.connected)
            mock.publishStatus()
            mock.statusTick()
        }
    }

    public func disconnect() {
        guard state != .disconnected else { return }
        link += 1
        stopStreams()
        deviceState = charging ? .charging : lowBattery ? .lowBattery : .idle
        commandQueue = []
        busy = false
        setState(.disconnected)
    }

    private func setState(_ new: TransportState) {
        state = new
        delegate?.transport(self, didChange: new)
    }

    // MARK: Status

    private func statusTick() {
        later(1.0) { mock in
            // The firmware's main loop is blocked while the sensors power up.
            if !mock.busy { mock.publishStatus() }
            mock.statusTick()
        }
    }

    private func publishStatus() {
        guard state == .connected else { return }
        var flags: StatusFlags = [.crystalTime]
        if measuring && leadOffP { flags.insert(.leadOffP) }
        if measuring && leadOffN { flags.insert(.leadOffN) }
        if notch { flags.insert(.notch) }
        if inSet { flags.insert(.inSet) }
        if charging { flags.insert(.usbPower) }
        let status = PatchStatus(
            state: deviceState, flags: flags, result: result,
            batteryMillivolts: configuration.batteryMillivolts, modelVersion: modelVersion,
            txDropped: UInt16(truncatingIfNeeded: droppedPackets),
            timeMicros: measuring ? micros(at: scheduler.now) : 0)
        delegate?.transport(self, didReceiveStatus: status.encoded())
    }

    private func powerChanged() {
        if charging || lowBattery {
            stopStreams()
            deviceState = charging ? .charging : .lowBattery
        } else if deviceState == .charging || deviceState == .lowBattery {
            deviceState = .idle
        }
    }

    // MARK: Commands

    public func writeControl(_ data: Data) {
        guard state == .connected else {
            delegate?.transport(self, didFail: "Write failed: not connected.")
            return
        }
        let bytes = [UInt8](data)
        later(configuration.commandDelay) { $0.received(bytes) }
    }

    /// The GATT write handler: model bytes are taken at once, commands are queued.
    private func received(_ p: [UInt8]) {
        guard let first = p.first else { return writeError("empty write") }
        switch Opcode(rawValue: first) {
        case .modelBegin:
            guard p.count >= 3, Int(p.u16(1)) <= ModelBlob.patchBufferLength else {
                return writeError("invalid attribute length")
            }
            modelBuffer = [UInt8](repeating: 0, count: Int(p.u16(1)))
        case .modelData:
            guard p.count >= 4 else { return writeError("invalid attribute length") }
            let offset = Int(p.u16(1))
            guard offset + p.count - 3 <= modelBuffer.count else {
                return writeError("invalid offset")
            }
            modelBuffer.replaceSubrange(offset..<(offset + p.count - 3), with: p[3...])
        default:
            commandQueue.append(p)
            drainCommands()
        }
    }

    private func writeError(_ what: String) {
        delegate?.transport(self, didFail: "Write failed: \(what).")
    }

    private func drainCommands() {
        while !busy, !commandQueue.isEmpty {
            let command = commandQueue.removeFirst()
            handle(command)
            if !busy { publishStatus() }
        }
    }

    private func handle(_ p: [UInt8]) {
        let argument = p.count > 1 ? p[1] : 0
        switch Opcode(rawValue: p[0]) {
        case .start:
            handleStart(argument)
        case .stop:
            if measuring || deviceState == .fault {
                stopStreams()
                deviceState = .idle
            }
            result = .ok
        case .setNotch:
            notch = argument != 0
            result = .ok
        case .setLowerFirst:
            lowerFirst = argument != 0
            result = .ok
        case .setBegin:
            if measuring {
                beginSyntheticSet()
                result = .ok
            } else {
                result = .refused
            }
        case .setEnd:
            inSet = false
            // The lifter racks the weight: no further reps.
            let elapsed = scheduler.now - setStartTime
            plan.removeAll { $0.start > elapsed }
            result = .ok
        case .modelCommit:
            if ModelBlob.isValid(Data(modelBuffer)) {
                modelVersion = modelBuffer.u16(0)
                result = .ok
            } else {
                result = .modelRejected
            }
        default:
            result = .badArgument
        }
    }

    private func handleStart(_ argument: UInt8) {
        if deviceState == .charging || deviceState == .lowBattery {
            result = .refused
            return
        }
        if sensorFault {
            result = .frontEndFailed
            deviceState = .fault
            return
        }
        guard let mode = MeasureMode(rawValue: argument) else {
            result = .badArgument
            return
        }
        let room = min(configuration.maximumWriteLength, EMGProtocol.maxDataLength)
        if mode == .training && room < EMGProtocol.headerLength + 3 * 20 {
            result = .mtuTooSmall
            return
        }
        stopStreams()
        busy = true
        let requested = scheduler.now
        later(configuration.startDelay) { mock in
            mock.busy = false
            // The cable may have gone in while the sensors powered up.
            if mock.deviceState != .charging && mock.deviceState != .lowBattery {
                mock.startStreams(mode, imuStart: requested, room: room)
                mock.deviceState = mode == .training ? .training : .normal
                mock.result = .ok
            } else {
                mock.result = .refused
            }
            mock.publishStatus()
            mock.drainCommands()
        }
    }

    // MARK: Streams

    private func startStreams(_ mode: MeasureMode, imuStart: TimeInterval, room: Int) {
        training = mode == .training
        let payload = max(0, min(room, 16 + 16 * 12) - EMGProtocol.headerLength)
        emgPerPacket = min(max(payload / 3 / 20 * 20, 20), 60)
        imuPerPacket = min(max(payload / 12, 1), 16)
        emgStartTime = scheduler.now
        imuStartTime = imuStart
        emgProduced = 0
        // Frames collected while the front end powered up are thrown away.
        imuProduced = Int((scheduler.now - imuStart) * configuration.imuRateHz)
        actIndex = 0
        actSamples = 0
        actSum = 0
        actValues = []
        emgBuffer = []
        sequence = [:]
        droppedPackets = 0
        inSet = false
        plan = []
        nextRep = 0
        setStartTime = scheduler.now
        setBaseFrame = imuProduced
        run += 1
        streamTick()
    }

    private func stopStreams() {
        run += 1
        inSet = false
        plan = []
        nextRep = 0
    }

    private func beginSyntheticSet() {
        inSet = true
        setStartTime = scheduler.now
        setBaseFrame = imuProduced
        plan = SyntheticRep.plan(count: configuration.repsPerSet)
        nextRep = 0
    }

    private func streamTick() {
        let expected = run
        later(0.01) { mock in
            guard expected == mock.run else { return }
            mock.produce()
            mock.streamTick()
        }
    }

    private func micros(at time: TimeInterval) -> UInt32 {
        let elapsed = UInt64(max(0, (time - emgStartTime) * 1e6).rounded())
        return configuration.clockStartMicros &+ UInt32(truncatingIfNeeded: elapsed)
    }

    private func motion(at time: TimeInterval) -> SyntheticMotion {
        SyntheticMotion.at(time - setStartTime, plan: plan)
    }

    private func produce() {
        let now = scheduler.now
        let emgDue = Int((now - emgStartTime) * configuration.emgRateHz)
        while emgProduced + 20 <= emgDue { produceEMGBatch() }
        let imuDue = Int((now - imuStartTime) * configuration.imuRateHz)
        while imuProduced + 16 <= imuDue { produceIMUBlock() }
    }

    private func produceEMGBatch() {
        let rate = configuration.emgRateHz
        if emgBuffer.isEmpty { emgBufferFirst = emgProduced }
        var batchTime = emgStartTime
        for _ in 0..<20 {
            batchTime = emgStartTime + Double(emgProduced) / rate
            let m = motion(at: batchTime)
            var value = 0.0
            for (i, ratio) in [0.7, 1.0, 1.35].enumerated() {
                emgPhase[i] += 2 * .pi * m.medianHz * ratio / rate
                value += sin(emgPhase[i])
            }
            value *= m.envelopeMicrovolts * 0.8
            value += (random.unit() - 0.5) * 6
            let counts = (value / EMGProtocol.microvoltsPerCount).rounded()
            if training { emgBuffer.append(Int32(max(-8_388_608, min(8_388_607, counts)))) }
            actSum += m.envelopeMicrovolts
            actSamples += 1
            emgProduced += 1
        }
        let time = micros(at: batchTime)

        // Activation: 50 values a second, 5 to a packet.
        if actSamples >= 40 {
            actValues.append(UInt16(max(0, min(65535, (actSum / Double(actSamples)).rounded()))))
            actIndex += 1
            actSum = 0
            actSamples = 0
            if actValues.count == 5 {
                send(.activation, flags: .timestampValid, firstIndex: actIndex - 5, time: time,
                     offset: 4, payload: .activation(actValues))
                actValues = []
            }
        }

        if training && emgBuffer.count + 20 > emgPerPacket {
            send(.emg, flags: .timestampValid, firstIndex: emgBufferFirst, time: time,
                 offset: emgBuffer.count - 1, payload: .emg(emgBuffer))
            emgBuffer = []
        }
    }

    private func produceIMUBlock() {
        let rate = configuration.imuRateHz
        let first = imuProduced
        var frames: [IMUFrame] = []
        for i in 0..<16 {
            let time = imuStartTime + Double(first + i) / rate
            let m = motion(at: time)
            mmgPhase += 2 * .pi * m.mmgHz / rate
            let noise = random.unit() - 0.5
            func raw(_ value: Double) -> Int16 {
                Int16(max(-32768, min(32767, value.rounded())))
            }
            frames.append(IMUFrame(
                gx: raw((m.gyroX + noise) * EMGProtocol.gyroLSBPerDPS),
                gy: raw(noise * 8), gz: raw(-noise * 8),
                ax: raw(noise * 12), ay: raw(0.17 * EMGProtocol.accelLSBPerG + noise * 12),
                az: raw((0.985 + m.mmgG * sin(mmgPhase)) * EMGProtocol.accelLSBPerG)))
        }
        imuProduced += 16
        // The watermark capture marks the block's 16th frame.
        let time = micros(at: imuStartTime + Double(first + 15) / rate)

        sendRepIfDue()

        guard training else { return }
        var offset = 0
        while offset < 16 {
            let n = min(imuPerPacket, 16 - offset)
            let timed = 15 >= offset && 15 < offset + n
            send(.imu, flags: timed ? .timestampValid : [], firstIndex: first + offset,
                 time: time, offset: timed ? 15 - offset : 0,
                 payload: .imu(Array(frames[offset..<(offset + n)])))
            offset += n
        }
    }

    private func sendRepIfDue() {
        guard nextRep < plan.count else { return }
        let rep = plan[nextRep]
        guard scheduler.now - setStartTime >= rep.end else { return }
        nextRep += 1
        func frame(_ setTime: Double) -> UInt32 {
            UInt32(max(0, (setStartTime + setTime - imuStartTime) * configuration.imuRateHz))
        }
        // As the firmware: no prediction before the third rep.
        var left: Int16 = -100
        if rep.number >= 3 {
            let truth = Double(configuration.repsPerSet - rep.number)
            left = Int16((max(0, truth + (random.unit() - 0.5) * 0.8) * 100).rounded())
        }
        let room = min(configuration.maximumWriteLength, EMGProtocol.maxDataLength)
        let fit = (room - EMGProtocol.headerLength - 16) / 4
        guard fit >= 0 else { return }
        let features = SyntheticRep.features(of: rep, in: plan)
        let result = RepResult(
            repNumber: UInt16(rep.number), confident: modelVersion > 0 && rep.number >= 3,
            modelVersion: modelVersion, repsLeftX100: left, startFrame: frame(rep.start),
            endFrame: frame(rep.end),
            features: Array(features.prefix(min(fit, EMGProtocol.repFeatureCount))))
        send(.rep, flags: [], firstIndex: Int(result.endFrame), time: 0, offset: 0,
             payload: .rep(result))
    }

    private func send(_ stream: StreamID, flags: HeaderFlags, firstIndex: Int, time: UInt32,
                      offset: Int, payload: DataPayload) {
        let seq = sequence[stream, default: 0]
        sequence[stream] = seq &+ 1
        var drop = configuration.shouldDrop?(stream, seq) ?? false
        if configuration.packetLoss > 0 && random.unit() < configuration.packetLoss { drop = true }
        if drop {
            droppedPackets += 1
            return
        }
        let header = DataHeader(stream: stream, flags: flags, seq: seq,
                                firstIndex: UInt32(truncatingIfNeeded: firstIndex),
                                timeMicros: time, timeIndexOffset: UInt16(offset), count: 0)
        delegate?.transport(self, didReceiveData: DataPacket(header: header, payload: payload).encoded())
    }
}
