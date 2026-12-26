import Foundation

/// Deterministic random numbers (SplitMix64), so mock runs repeat.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// 0..<1
    mutating func unit() -> Double { Double(next() >> 11) * (1.0 / 9_007_199_254_740_992.0) }
}

/// One rep of a synthetic leg-press set that goes to failure. Times are seconds since the set began.
struct SyntheticRep {
    let number: Int
    let start: Double
    let lift: Double
    let lower: Double
    let pause: Double
    /// 0 for the first rep, 1 for the last.
    let fatigue: Double

    var liftEnd: Double { start + lift }
    var end: Double { start + lift + lower }

    static let rangeDegrees = 80.0

    /// EMG envelope during the lift, microvolts: rises with fatigue.
    var burstMicrovolts: Double { 150 + 250 * fatigue }
    /// Centre of the EMG spectrum: falls with fatigue.
    var medianHz: Double { 95 - 35 * fatigue }
    var peakDPS: Double { SyntheticRep.rangeDegrees * .pi / (2 * lift) }
    var mmgMilliG: Double { 10 + 15 * fatigue }
    var mmgHz: Double { 25 - 8 * fatigue }

    static func plan(count: Int, lead: Double = 1.0) -> [SyntheticRep] {
        var time = lead
        return (0..<max(0, count)).map { i in
            let p = count > 1 ? Double(i) / Double(count - 1) : 0
            let rep = SyntheticRep(number: i + 1, start: time, lift: 0.9 + 1.4 * p * p,
                                   lower: 1.4 + 0.2 * p, pause: 0.4 + 0.5 * p * p, fatigue: p)
            time = rep.end + rep.pause
            return rep
        }
    }

    /// The 23 features in `EMGProtocol.featureNames` order; changes are relative to the mean of
    /// reps 1 and 2, as in the firmware.
    static func features(of rep: SyntheticRep, in plan: [SyntheticRep]) -> [Float] {
        func base(_ r: SyntheticRep) -> [Double] {
            let pause = r.number > 1 ? plan[r.number - 2].pause : 0
            return [r.lift, r.lower, pause, r.peakDPS, r.peakDPS * 2 / .pi, rangeDegrees,
                    r.burstMicrovolts / 2.0.squareRoot(), r.medianHz, 0.8 + 0.9 * r.fatigue,
                    r.mmgMilliG, r.mmgHz]
        }
        let floors = [0.1, 0.1, 0.25, 5, 5, 5, 5, 10, 0.05, 1, 5]
        let current = base(rep)
        let references = plan.prefix(min(rep.number, 2)).map(base)
        var deltas: [Double] = []
        for i in current.indices {
            let reference = references.reduce(0) { $0 + $1[i] } / Double(references.count)
            deltas.append((current[i] - reference) / max(abs(reference), floors[i]))
        }
        return (current + deltas + [Double(rep.number)]).map { Float($0) }
    }
}

/// What the lifter's leg is doing at a moment.
struct SyntheticMotion {
    var envelopeMicrovolts = 6.0
    var medianHz = 95.0
    var gyroX = 0.0
    var mmgG = 0.0
    var mmgHz = 25.0

    static func at(_ time: Double, plan: [SyntheticRep]) -> SyntheticMotion {
        var m = SyntheticMotion()
        guard let rep = plan.last(where: { $0.start <= time }), time < rep.end else { return m }
        m.medianHz = rep.medianHz
        m.mmgHz = rep.mmgHz
        let lifting = time < rep.liftEnd
        let phase = lifting ? (time - rep.start) / rep.lift : (time - rep.liftEnd) / rep.lower
        let shape = sin(.pi * min(max(phase, 0), 1))
        let amplitude = rep.burstMicrovolts * (lifting ? 1 : 0.45)
        m.envelopeMicrovolts = 6 + amplitude * min(1, shape * 1.6)
        m.gyroX = lifting ? rep.peakDPS * shape
            : -rep.peakDPS * rep.lift / rep.lower * shape
        m.mmgG = rep.mmgMilliG / 1000 * shape * (lifting ? 1 : 0.5)
        return m
    }
}
