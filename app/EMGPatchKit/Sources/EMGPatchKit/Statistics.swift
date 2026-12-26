import Foundation

/// Counts lost packets of one stream from its 16-bit packet counter.
public struct SequenceTracker: Sendable {
    public private(set) var received = 0
    public private(set) var lost = 0
    private var last: UInt16?

    public init() {}

    /// Returns how many packets were lost just before this one.
    @discardableResult
    public mutating func add(seq: UInt16) -> Int {
        received += 1
        defer { last = seq }
        guard let last else { return 0 }
        let missing = Int(seq &- last &- 1)
        lost += missing
        return missing
    }
}

/// Detects holes in one stream's sample indices. The first packet sets the baseline: the raw
/// IMU stream does not start at index 0.
public struct IndexTracker: Sendable {
    /// One past the last sample received.
    public private(set) var nextIndex: UInt32?
    public private(set) var samples = 0
    public private(set) var missing = 0

    public init() {}

    /// Returns how many samples are missing just before this packet.
    @discardableResult
    public mutating func add(firstIndex: UInt32, count: Int) -> Int {
        var gap = 0
        if let nextIndex, firstIndex > nextIndex {
            gap = Int(firstIndex - nextIndex)
        }
        missing += gap
        samples += count
        nextIndex = firstIndex &+ UInt32(count)
        return gap
    }
}

public struct StreamCounts: Equatable, Sendable, Codable {
    public var packets = 0
    public var lostPackets = 0
    public var samples = 0
    /// Holes seen in the sample indices.
    public var missingSamples = 0
    /// Packets flagged by the patch as following lost samples.
    public var gapFlags = 0

    public init() {}
}

/// Loss, gaps and measured sample rates of the four streams since START.
public struct StreamStatistics: Sendable {
    private var sequences: [StreamID: SequenceTracker] = [:]
    private var indices: [StreamID: IndexTracker] = [:]
    private var gapFlags: [StreamID: Int] = [:]
    private var emgFit = RateFit()
    private var imuFit = RateFit()

    public init() {}

    public mutating func add(_ packet: DataPacket) {
        let header = packet.header
        let stream = header.stream
        sequences[stream, default: SequenceTracker()].add(seq: header.seq)
        if header.flags.contains(.gap) {
            gapFlags[stream, default: 0] += 1
            // Lost IMU frames do not show in the indices, so the fit would be bent.
            if stream == .imu { imuFit = RateFit() }
        }
        if stream != .rep {
            indices[stream, default: IndexTracker()]
                .add(firstIndex: header.firstIndex, count: Int(header.count))
        }
        if let index = header.timestampIndex, !header.flags.contains(.late) {
            if stream == .emg { emgFit.add(index: index, timeMicros: header.timeMicros) }
            if stream == .imu { imuFit.add(index: index, timeMicros: header.timeMicros) }
        }
    }

    public func counts(_ stream: StreamID) -> StreamCounts {
        var counts = StreamCounts()
        counts.packets = sequences[stream]?.received ?? 0
        counts.lostPackets = sequences[stream]?.lost ?? 0
        counts.samples = stream == .rep ? counts.packets : indices[stream]?.samples ?? 0
        counts.missingSamples = indices[stream]?.missing ?? 0
        counts.gapFlags = gapFlags[stream] ?? 0
        return counts
    }

    /// One past the last sample received, or nil before the stream's first packet.
    public func nextIndex(_ stream: StreamID) -> UInt32? { indices[stream]?.nextIndex }

    public var totalLostPackets: Int { sequences.values.reduce(0) { $0 + $1.lost } }
    public var emgRateHz: Double? { emgFit.rateHz }
    public var imuRateHz: Double? { imuFit.rateHz }
}
