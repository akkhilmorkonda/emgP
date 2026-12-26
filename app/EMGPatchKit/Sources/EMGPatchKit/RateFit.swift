import Foundation

/// Least-squares sample rate from (sample index, hardware timestamp) pairs. Keeps running
/// sums only, so it can run for hours. Timestamps are the patch's 32-bit microsecond clock,
/// which wraps every 71.6 minutes.
public struct RateFit: Sendable {
    public private(set) var count = 0
    private var meanIndex = 0.0
    private var meanTime = 0.0
    private var sxx = 0.0
    private var sxy = 0.0
    private var wraps: UInt64 = 0
    private var last: UInt32?
    private var originIndex: UInt32 = 0
    private var originTime: UInt64 = 0

    public init() {}

    public mutating func add(index: UInt32, timeMicros: UInt32) {
        if let last, Int64(timeMicros) < Int64(last) - (1 << 31) {
            wraps += 1
        }
        last = timeMicros
        let time = UInt64(timeMicros) + (wraps << 32)
        if count == 0 {
            originIndex = index
            originTime = time
        }
        // Relative to the first pair, to keep the doubles small.
        let x = Double(Int64(index) - Int64(originIndex))
        let y = Double(Int64(time) - Int64(originTime))
        count += 1
        let dx = x - meanIndex
        meanIndex += dx / Double(count)
        meanTime += (y - meanTime) / Double(count)
        sxx += dx * (x - meanIndex)
        sxy += dx * (y - meanTime)
    }

    /// Samples per second, or nil with fewer than 3 pairs.
    public var rateHz: Double? {
        guard count >= 3, sxy != 0 else { return nil }
        return 1e6 * sxx / sxy
    }
}
