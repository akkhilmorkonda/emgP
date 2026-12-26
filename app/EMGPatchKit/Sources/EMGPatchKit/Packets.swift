import Foundation

/// The 20-byte status characteristic (`struct emg_status`).
public struct PatchStatus: Equatable, Sendable {
    public var proto: UInt8
    public var state: DeviceState
    public var flags: StatusFlags
    public var result: CommandResult
    public var batteryMillivolts: UInt16
    public var modelVersion: UInt16
    public var emgBadFrames: UInt16
    public var emgOverruns: UInt16
    public var imuOverruns: UInt16
    public var txDropped: UInt16
    public var timeMicros: UInt32

    public var leadOffP: Bool { flags.contains(.leadOffP) }
    public var leadOffN: Bool { flags.contains(.leadOffN) }

    public init(proto: UInt8 = EMGProtocol.version, state: DeviceState = .idle,
                flags: StatusFlags = [], result: CommandResult = .ok,
                batteryMillivolts: UInt16 = 0, modelVersion: UInt16 = 0,
                emgBadFrames: UInt16 = 0, emgOverruns: UInt16 = 0, imuOverruns: UInt16 = 0,
                txDropped: UInt16 = 0, timeMicros: UInt32 = 0) {
        self.proto = proto
        self.state = state
        self.flags = flags
        self.result = result
        self.batteryMillivolts = batteryMillivolts
        self.modelVersion = modelVersion
        self.emgBadFrames = emgBadFrames
        self.emgOverruns = emgOverruns
        self.imuOverruns = imuOverruns
        self.txDropped = txDropped
        self.timeMicros = timeMicros
    }

    public init?(data: Data) {
        guard data.count >= EMGProtocol.statusLength else { return nil }
        let b = [UInt8](data)
        self.init(proto: b[0], state: DeviceState(rawValue: b[1]), flags: StatusFlags(rawValue: b[2]),
                  result: CommandResult(rawValue: b[3]), batteryMillivolts: b.u16(4),
                  modelVersion: b.u16(6), emgBadFrames: b.u16(8), emgOverruns: b.u16(10),
                  imuOverruns: b.u16(12), txDropped: b.u16(14), timeMicros: b.u32(16))
    }

    public func encoded() -> Data {
        var b: [UInt8] = [proto, state.rawValue, flags.rawValue, result.rawValue]
        for value in [batteryMillivolts, modelVersion, emgBadFrames, emgOverruns, imuOverruns, txDropped] {
            b.put16(value)
        }
        b.put32(timeMicros)
        return Data(b)
    }
}

/// The 16-byte header of every data notification (`struct emg_data_hdr`).
public struct DataHeader: Equatable, Sendable {
    public var stream: StreamID
    public var flags: HeaderFlags
    public var seq: UInt16
    public var firstIndex: UInt32
    public var timeMicros: UInt32
    public var timeIndexOffset: UInt16
    public var count: UInt8

    public init(stream: StreamID, flags: HeaderFlags, seq: UInt16, firstIndex: UInt32,
                timeMicros: UInt32, timeIndexOffset: UInt16, count: UInt8) {
        self.stream = stream
        self.flags = flags
        self.seq = seq
        self.firstIndex = firstIndex
        self.timeMicros = timeMicros
        self.timeIndexOffset = timeIndexOffset
        self.count = count
    }

    /// Index of the sample `timeMicros` belongs to, when the timestamp is valid.
    public var timestampIndex: UInt32? {
        flags.contains(.timestampValid) ? firstIndex &+ UInt32(timeIndexOffset) : nil
    }

    func encodedBytes() -> [UInt8] {
        var b: [UInt8] = [stream.rawValue, flags.rawValue]
        b.put16(seq)
        b.put32(firstIndex)
        b.put32(timeMicros)
        b.put16(timeIndexOffset)
        b.put8(count)
        b.put8(0)
        return b
    }
}

public struct IMUFrame: Equatable, Sendable {
    public var gx, gy, gz, ax, ay, az: Int16

    public init(gx: Int16, gy: Int16, gz: Int16, ax: Int16, ay: Int16, az: Int16) {
        self.gx = gx
        self.gy = gy
        self.gz = gz
        self.ax = ax
        self.ay = ay
        self.az = az
    }

    public var values: [Int16] { [gx, gy, gz, ax, ay, az] }
}

/// Payload of a rep-result packet (`struct emg_rep_packet`).
public struct RepResult: Equatable, Sendable {
    public var repNumber: UInt16
    public var confident: Bool
    public var modelVersion: UInt16
    /// Reps left before failure x 100; negative means no prediction.
    public var repsLeftX100: Int16
    public var startFrame: UInt32
    public var endFrame: UInt32
    /// In `EMGProtocol.featureNames` order. Fewer than 23 when the MTU is small.
    public var features: [Float]

    public var repsLeft: Double? { repsLeftX100 < 0 ? nil : Double(repsLeftX100) / 100.0 }

    public init(repNumber: UInt16, confident: Bool, modelVersion: UInt16, repsLeftX100: Int16,
                startFrame: UInt32, endFrame: UInt32, features: [Float]) {
        self.repNumber = repNumber
        self.confident = confident
        self.modelVersion = modelVersion
        self.repsLeftX100 = repsLeftX100
        self.startFrame = startFrame
        self.endFrame = endFrame
        self.features = features
    }

    static let fixedLength = 16
}

public enum DataPayload: Equatable, Sendable {
    /// ADS1292 counts.
    case emg([Int32])
    case imu([IMUFrame])
    /// Microvolts.
    case activation([UInt16])
    case rep(RepResult)
}

public struct DataPacket: Equatable, Sendable {
    public var header: DataHeader
    public var payload: DataPayload

    public init(header: DataHeader, payload: DataPayload) {
        self.header = header
        self.payload = payload
    }

    /// Returns nil for an unknown stream or a notification shorter than its header says.
    public init?(data: Data) {
        guard data.count >= EMGProtocol.headerLength else { return nil }
        let b = [UInt8](data)
        guard let stream = StreamID(rawValue: b[0]) else { return nil }
        let header = DataHeader(stream: stream, flags: HeaderFlags(rawValue: b[1]), seq: b.u16(2),
                                firstIndex: b.u32(4), timeMicros: b.u32(8),
                                timeIndexOffset: b.u16(12), count: b[14])
        let count = Int(header.count)
        let base = EMGProtocol.headerLength
        let room = b.count - base
        let payload: DataPayload
        switch stream {
        case .emg:
            guard room >= 3 * count else { return nil }
            payload = .emg((0..<count).map { b.i24(base + 3 * $0) })
        case .imu:
            guard room >= 12 * count else { return nil }
            payload = .imu((0..<count).map { i in
                let o = base + 12 * i
                return IMUFrame(gx: b.i16(o), gy: b.i16(o + 2), gz: b.i16(o + 4),
                                ax: b.i16(o + 6), ay: b.i16(o + 8), az: b.i16(o + 10))
            })
        case .activation:
            guard room >= 2 * count else { return nil }
            payload = .activation((0..<count).map { b.u16(base + 2 * $0) })
        case .rep:
            guard room >= RepResult.fixedLength + 4 * count,
                  count <= EMGProtocol.repFeatureCount else { return nil }
            payload = .rep(RepResult(
                repNumber: b.u16(base), confident: b[base + 2] != 0,
                modelVersion: b.u16(base + 4), repsLeftX100: b.i16(base + 6),
                startFrame: b.u32(base + 8), endFrame: b.u32(base + 12),
                features: (0..<count).map { b.f32(base + RepResult.fixedLength + 4 * $0) }))
        }
        self.init(header: header, payload: payload)
    }

    /// Wire bytes, as the firmware lays them out. `header.count` follows the payload.
    public func encoded() -> Data {
        var body: [UInt8] = []
        var header = header
        switch payload {
        case .emg(let samples):
            header.count = UInt8(samples.count)
            samples.forEach { body.put24($0) }
        case .imu(let frames):
            header.count = UInt8(frames.count)
            for frame in frames {
                frame.values.forEach { body.put16(UInt16(bitPattern: $0)) }
            }
        case .activation(let values):
            header.count = UInt8(values.count)
            values.forEach { body.put16($0) }
        case .rep(let rep):
            header.count = UInt8(rep.features.count)
            body.put16(rep.repNumber)
            body.put8(rep.confident ? 1 : 0)
            body.put8(0)
            body.put16(rep.modelVersion)
            body.put16(UInt16(bitPattern: rep.repsLeftX100))
            body.put32(rep.startFrame)
            body.put32(rep.endFrame)
            rep.features.forEach { body.putFloat($0) }
        }
        return Data(header.encodedBytes() + body)
    }
}
