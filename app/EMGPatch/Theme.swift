import EMGPatchKit
import SwiftUI

/// The app's look: dark, high contrast, big numbers.
enum Theme {
    static let background = Color(red: 0.043, green: 0.047, blue: 0.059)
    static let card = Color(red: 0.090, green: 0.098, blue: 0.122)
    static let cardRaised = Color(red: 0.133, green: 0.145, blue: 0.176)
    static let line = Color.white.opacity(0.08)
    static let dim = Color(red: 0.604, green: 0.627, blue: 0.667)
    /// Primary actions and highlights.
    static let accent = Color(red: 0.988, green: 0.322, blue: 0.0)
    static let go = Color(red: 0.0, green: 0.839, blue: 0.561)
    static let stop = Color(red: 1.0, green: 0.231, blue: 0.306)
    static let warn = Color(red: 1.0, green: 0.773, blue: 0.2)

    static func number(_ size: CGFloat) -> Font {
        .system(size: size, weight: .heavy, design: .rounded)
    }
}

/// A small upper-case label above a value or a section.
struct Eyebrow: View {
    let text: String
    var color: Color = Theme.dim

    init(_ text: String, color: Color = Theme.dim) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 12, weight: .semibold))
            .tracking(1.4)
            .foregroundStyle(color)
    }
}

extension View {
    /// A rounded dark panel.
    func card(padding: CGFloat = 18) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// A full-width capsule button.
struct BigButtonStyle: ButtonStyle {
    var color: Color = Theme.accent
    var textColor: Color = .white
    var height: CGFloat = 60

    func makeBody(configuration: Configuration) -> some View {
        BigButtonBody(configuration: configuration, color: color, textColor: textColor,
                      height: height)
    }
}

private struct BigButtonBody: View {
    @Environment(\.isEnabled) private var isEnabled
    let configuration: ButtonStyleConfiguration
    let color: Color
    let textColor: Color
    let height: CGFloat

    var body: some View {
        configuration.label
            .textCase(.uppercase)
            .font(.system(size: 18, weight: .heavy))
            .tracking(1.2)
            .foregroundStyle(textColor)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(color.opacity(configuration.isPressed ? 0.7 : 1), in: Capsule())
            .opacity(isEnabled ? 1 : 0.35)
    }
}

/// One number with its label, as on a workout summary.
struct StatTile: View {
    let label: String
    let value: String
    var unit: String = ""
    var valueColor: Color = .white

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Eyebrow(label)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value)
                    .font(Theme.number(28))
                    .monospacedDigit()
                    .foregroundStyle(valueColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if !unit.isEmpty {
                    Text(unit)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.dim)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A small rounded tag, such as "TO FAILURE".
struct Tag: View {
    let text: String
    var color: Color = Theme.accent

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .heavy))
            .tracking(1)
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(color.opacity(0.16), in: Capsule())
    }
}

/// A weight without a trailing ".0".
func formatLoad(_ load: Double?) -> String {
    guard let load else { return "" }
    return load == load.rounded() ? String(format: "%.0f", load) : String(format: "%g", load)
}

func durationText(_ seconds: TimeInterval) -> String {
    let total = Int(max(0, seconds))
    if total >= 3600 {
        return String(format: "%d:%02d:%02d", total / 3600, (total / 60) % 60, total % 60)
    }
    return String(format: "%d:%02d", total / 60, total % 60)
}

/// Rough charge of the patch's single lithium cell from its voltage.
func batteryPercent(millivolts: Int) -> Int {
    let curve: [(Int, Int)] = [(4150, 100), (4000, 85), (3850, 65), (3750, 45), (3680, 25),
                               (3550, 10), (3300, 0)]
    if millivolts >= curve[0].0 { return 100 }
    for i in 1..<curve.count where millivolts >= curve[i].0 {
        let (highMV, highPct) = curve[i - 1]
        let (lowMV, lowPct) = curve[i]
        return lowPct + (millivolts - lowMV) * (highPct - lowPct) / (highMV - lowMV)
    }
    return 0
}

/// What a workout (one recording) adds up to, for cards and totals.
struct WorkoutSummary {
    struct SetBar: Identifiable {
        let id: Int
        let reps: Int
        let toFailure: Bool
    }

    let title: String
    let sets: Int
    let reps: Int
    let failureSets: Int
    let topLoad: String?
    let duration: String?
    let bars: [SetBar]

    init(_ meta: RecordingMeta) {
        var names: [String: Int] = [:]
        var totalReps = 0
        var failures = 0
        var top: (Double, LoadUnit)?
        var bars: [SetBar] = []
        for set in meta.sets {
            let reps = set.label?.reps ?? set.detectedReps
            totalReps += reps
            let failed = set.label?.reachedFailure ?? false
            if failed { failures += 1 }
            if let label = set.label {
                let name = label.exercise.trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { names[name, default: 0] += 1 }
                if let load = label.load, load > (top?.0 ?? 0) { top = (load, label.loadUnit) }
            }
            bars.append(SetBar(id: set.number, reps: reps, toFailure: failed))
        }
        title = names.max { $0.value < $1.value }?.key ?? "Workout"
        sets = meta.sets.count
        reps = totalReps
        failureSets = failures
        topLoad = top.map { "\(formatLoad($0.0)) \($0.1.rawValue)" }
        duration = meta.endTime.map { durationText($0.timeIntervalSince(meta.startTime)) }
        self.bars = bars
    }
}
