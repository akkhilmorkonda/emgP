import Foundation

public enum LoadUnit: String, Codable, CaseIterable, Sendable {
    case kg, lb
}

/// What the lifter says about a set.
public struct SetLabel: Codable, Equatable, Sendable {
    public var exercise: String
    public var load: Double?
    public var loadUnit: LoadUnit
    public var reps: Int?
    public var reachedFailure: Bool
    public var repsLeftGuess: Int?
    public var notes: String

    public init(exercise: String = "Leg press", load: Double? = nil, loadUnit: LoadUnit = .lb,
                reps: Int? = nil, reachedFailure: Bool = false, repsLeftGuess: Int? = nil,
                notes: String = "") {
        self.exercise = exercise
        self.load = load
        self.loadUnit = loadUnit
        self.reps = reps
        self.reachedFailure = reachedFailure
        self.repsLeftGuess = repsLeftGuess
        self.notes = notes
    }
}

/// Where the streams were when a set started or ended.
public struct SetMarks: Equatable, Sendable {
    /// One past the last sample received, per stream; nil when the stream has sent nothing.
    public var emg: UInt32?
    public var imu: UInt32?
    public var activation: UInt32?
    /// Seconds since the recording started, on the phone's clock.
    public var seconds: Double

    public init(emg: UInt32? = nil, imu: UInt32? = nil, activation: UInt32? = nil,
                seconds: Double = 0) {
        self.emg = emg
        self.imu = imu
        self.activation = activation
        self.seconds = seconds
    }
}

/// A set in `meta.json`. Start indices are inclusive, end indices exclusive, in the patch's
/// sample numbering. A nil index means the stream was not being received.
public struct RecordedSet: Codable, Equatable, Identifiable, Sendable {
    public var number: Int
    public var emgStart: UInt32?
    public var emgEnd: UInt32?
    public var imuStart: UInt32?
    public var imuEnd: UInt32?
    public var activationStart: UInt32?
    public var activationEnd: UInt32?
    public var startSeconds: Double
    public var endSeconds: Double?
    /// Highest rep number the patch reported for this set.
    public var detectedReps: Int
    public var label: SetLabel?

    public var id: Int { number }

    public init(number: Int, start: SetMarks) {
        self.number = number
        emgStart = start.emg
        imuStart = start.imu
        activationStart = start.activation
        startSeconds = start.seconds
        detectedReps = 0
    }

    mutating func close(_ marks: SetMarks) {
        // A stream whose first packet came after the set began starts at the set's start.
        if emgStart == nil, marks.emg != nil { emgStart = 0 }
        if imuStart == nil, marks.imu != nil { imuStart = 0 }
        if activationStart == nil, marks.activation != nil { activationStart = 0 }
        emgEnd = marks.emg
        imuEnd = marks.imu
        activationEnd = marks.activation
        endSeconds = marks.seconds
    }
}

public struct StreamSummary: Codable, Equatable, Sendable {
    public var emg = StreamCounts()
    public var imu = StreamCounts()
    public var activation = StreamCounts()
    public var reps = StreamCounts()

    public init() {}

    public init(_ statistics: StreamStatistics) {
        emg = statistics.counts(.emg)
        imu = statistics.counts(.imu)
        activation = statistics.counts(.activation)
        reps = statistics.counts(.rep)
    }

    public var lostPackets: Int {
        emg.lostPackets + imu.lostPackets + activation.lostPackets + reps.lostPackets
    }
}

/// The contents of `meta.json`.
public struct RecordingMeta: Codable, Equatable, Sendable {
    public static let currentFormatVersion = 1

    public var formatVersion = RecordingMeta.currentFormatVersion
    public var appVersion: String
    public var protocolVersion = Int(EMGProtocol.version)
    public var startTime: Date
    public var endTime: Date?
    public var deviceName: String
    public var mode: MeasureMode
    public var notch: Bool
    public var lowerFirst: Bool
    public var modelVersion: Int
    /// False while recording, and left false if the app was killed.
    public var complete = false
    /// Why the recording ended, when it was not the Stop button.
    public var stopReason: String?
    public var streams = StreamSummary()
    public var emgRateHz: Double?
    public var imuRateHz: Double?
    /// Packets the patch itself dropped because its radio queue was full.
    public var patchDroppedPackets: Int?
    public var sets: [RecordedSet] = []

    public init(appVersion: String, startTime: Date, deviceName: String, mode: MeasureMode,
                notch: Bool, lowerFirst: Bool = false, modelVersion: Int = 0) {
        self.appVersion = appVersion
        self.startTime = startTime
        self.deviceName = deviceName
        self.mode = mode
        self.notch = notch
        self.lowerFirst = lowerFirst
        self.modelVersion = modelVersion
    }

    static let fileName = "meta.json"

    static func load(folder: URL) throws -> RecordingMeta {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let data = try Data(contentsOf: folder.appendingPathComponent(fileName))
        return try decoder.decode(RecordingMeta.self, from: data)
    }

    func save(folder: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self)
            .write(to: folder.appendingPathComponent(RecordingMeta.fileName), options: .atomic)
    }
}

/// File names inside a recording folder. The binary layouts are described in `app/README.md`.
public enum RecordingFiles {
    public static let meta = "meta.json"
    public static let emg = "emg.bin"
    public static let imu = "imu.bin"
    public static let timestamps = "timestamps.bin"
    public static let activation = "act.csv"
    public static let reps = "reps.csv"

    public static let emgMagic = "EMG1"
    public static let imuMagic = "IMU1"
    public static let timestampMagic = "TSP1"
    public static let fileHeaderLength = 8
    public static let blockHeaderLength = 8
    public static let timestampRecordLength = 12

    static let activationHeader = "index,activation_uV\r\n"
    static let repsHeader: String =
        (["set", "rep", "reps_left", "confident", "model", "start_frame", "end_frame"]
            + EMGProtocol.featureNames).joined(separator: ",") + "\r\n"

    /// Magic, format version and bytes per sample or record.
    static func fileHeader(magic: String, recordLength: Int) -> [UInt8] {
        var b = [UInt8](magic.utf8)
        b.put16(1)
        b.put16(UInt16(recordLength))
        return b
    }
}
