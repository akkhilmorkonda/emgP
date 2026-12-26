import Foundation

/// Constants of Bluetooth protocol version 1. Source of truth: `firmware/src/proto.h`.
public enum EMGProtocol {
    public static let version: UInt8 = 1
    public static let deviceName = "EMG Patch"

    public static let serviceUUID = "e3160001-7a2c-4b5e-9d1f-6c8a5b3e4f10"
    public static let controlUUID = "e3160002-7a2c-4b5e-9d1f-6c8a5b3e4f10"
    public static let statusUUID = "e3160003-7a2c-4b5e-9d1f-6c8a5b3e4f10"
    public static let dataUUID = "e3160004-7a2c-4b5e-9d1f-6c8a5b3e4f10"

    public static let statusLength = 20
    public static let headerLength = 16
    /// Largest data notification (ATT MTU 247 - 3).
    public static let maxDataLength = 244

    /// ADS1292 at gain 6 with a 2.42 V reference.
    public static let microvoltsPerCount: Double = 2.42e6 / (6.0 * 8_388_607.0)
    public static let gyroLSBPerDPS: Double = 16.4
    public static let accelLSBPerG: Double = 4096.0

    public static let nominalEMGRate: Double = 2000
    public static let nominalIMURate: Double = 400
    public static let activationRate: Double = 50

    public static let repFeatureCount = 23
    /// Names of the rep features, in firmware order (`lib/sigproc/rep_features.h`).
    public static let featureNames: [String] = {
        let base = [
            "lift_s", "lower_s", "pause_s", "peak_dps", "mean_dps", "rom_deg",
            "emg_rms_uv", "emg_median_hz", "emg_lo_hi_ratio", "mmg_rms_mg", "mmg_mean_hz",
        ]
        return base + base.map { "d_" + $0 } + ["rep_num"]
    }()
}

public enum Opcode: UInt8, Sendable {
    case start = 0x01
    case stop = 0x02
    case setNotch = 0x03
    case setBegin = 0x04
    case setEnd = 0x05
    case setLowerFirst = 0x06
    case modelBegin = 0x10
    case modelData = 0x11
    case modelCommit = 0x12
}

public enum MeasureMode: UInt8, Sendable, Codable, CaseIterable {
    /// Activation and rep results only.
    case normal = 1
    /// The above plus raw EMG and raw IMU.
    case training = 2

    public var name: String { self == .normal ? "normal" : "training" }

    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        self = text == "normal" ? .normal : .training
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(name)
    }
}

public enum DeviceState: Equatable, Sendable {
    case idle, normal, training, charging, lowBattery, fault
    case unknown(UInt8)

    public init(rawValue: UInt8) {
        switch rawValue {
        case 0: self = .idle
        case 1: self = .normal
        case 2: self = .training
        case 3: self = .charging
        case 4: self = .lowBattery
        case 5: self = .fault
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: UInt8 {
        switch self {
        case .idle: return 0
        case .normal: return 1
        case .training: return 2
        case .charging: return 3
        case .lowBattery: return 4
        case .fault: return 5
        case .unknown(let value): return value
        }
    }

    public var isMeasuring: Bool { self == .normal || self == .training }

    public var name: String {
        switch self {
        case .idle: return "idle"
        case .normal: return "normal"
        case .training: return "training"
        case .charging: return "charging"
        case .lowBattery: return "low battery"
        case .fault: return "fault"
        case .unknown(let value): return "state \(value)"
        }
    }
}

public enum CommandResult: Equatable, Sendable {
    case ok, badArgument, refused, frontEndFailed, imuFailed, modelRejected, mtuTooSmall
    case unknown(UInt8)

    public init(rawValue: UInt8) {
        switch rawValue {
        case 0: self = .ok
        case 1: self = .badArgument
        case 2: self = .refused
        case 3: self = .frontEndFailed
        case 4: self = .imuFailed
        case 5: self = .modelRejected
        case 6: self = .mtuTooSmall
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: UInt8 {
        switch self {
        case .ok: return 0
        case .badArgument: return 1
        case .refused: return 2
        case .frontEndFailed: return 3
        case .imuFailed: return 4
        case .modelRejected: return 5
        case .mtuTooSmall: return 6
        case .unknown(let value): return value
        }
    }

    public var name: String {
        switch self {
        case .ok: return "ok"
        case .badArgument: return "bad argument"
        case .refused: return "refused (charging or low battery)"
        case .frontEndFailed: return "EMG front end failed"
        case .imuFailed: return "IMU failed"
        case .modelRejected: return "model rejected"
        case .mtuTooSmall: return "MTU too small for raw streaming"
        case .unknown(let value): return "result \(value)"
        }
    }
}

public struct StatusFlags: OptionSet, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let leadOffP = StatusFlags(rawValue: 1 << 0)
    public static let leadOffN = StatusFlags(rawValue: 1 << 1)
    public static let notch = StatusFlags(rawValue: 1 << 2)
    public static let inSet = StatusFlags(rawValue: 1 << 3)
    public static let usbPower = StatusFlags(rawValue: 1 << 4)
    public static let crystalTime = StatusFlags(rawValue: 1 << 5)
}

public enum StreamID: UInt8, Sendable, CaseIterable {
    case emg = 1
    case imu = 2
    case activation = 3
    case rep = 4
}

public struct HeaderFlags: OptionSet, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let timestampValid = HeaderFlags(rawValue: 1 << 0)
    public static let late = HeaderFlags(rawValue: 1 << 1)
    public static let gap = HeaderFlags(rawValue: 1 << 2)
}
