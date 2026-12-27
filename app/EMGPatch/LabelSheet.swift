import EMGPatchKit
import SwiftUI

/// Logs one set. The defaults come from the last set, so most sets take one or two taps.
@MainActor
struct LabelSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let set: SetReference
    @State private var label: SetLabel
    @State private var loadText: String
    @FocusState private var typing: Bool

    init(set: SetReference, label: SetLabel) {
        self.set = set
        _label = State(initialValue: label)
        _loadText = State(initialValue: LabelSheet.format(label.load))
    }

    static func format(_ load: Double?) -> String { formatLoad(load) }

    private var parsedLoad: Double? {
        Double(loadText.replacingOccurrences(of: ",", with: "."))
    }

    private func nudgeLoad(_ direction: Double) {
        let step: Double = label.loadUnit == .lb ? 10 : 5
        loadText = LabelSheet.format(max(0, (parsedLoad ?? 0) + direction * step))
    }

    private var reps: Int { label.reps ?? 0 }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    titleBar
                    repsCard
                    loadCard
                    failureCard
                    guessCard
                    moreCard
                }
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 16)
            }
            .scrollDismissesKeyboard(.immediately)
            Button("Save set") { save() }
                .buttonStyle(BigButtonStyle())
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .padding(.bottom, 12)
        }
        .background(Theme.background.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { typing = false }
            }
        }
    }

    private func save() {
        var saved = label
        saved.load = parsedLoad
        saved.reps = reps
        model.saveLabel(saved, for: set)
        dismiss()
    }

    private var titleBar: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Eyebrow("Set \(set.number)", color: Theme.go)
                Text("Nice work. Log it.")
                    .font(.system(size: 28, weight: .heavy))
            }
            Spacer()
            Button("Skip") { dismiss() }
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Theme.dim)
                .padding(.top, 4)
        }
    }

    private func roundButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .heavy))
                .foregroundStyle(.white)
                .frame(width: 52, height: 52)
                .background(Theme.cardRaised, in: Circle())
        }
        .buttonStyle(.plain)
    }

    private var repsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Eyebrow("Reps")
            HStack {
                roundButton("minus") { label.reps = max(0, reps - 1) }
                Spacer()
                Text("\(reps)")
                    .font(Theme.number(64))
                    .monospacedDigit()
                Spacer()
                roundButton("plus") { label.reps = min(100, reps + 1) }
            }
            if set.detectedReps > 0 {
                Text("The patch counted \(set.detectedReps).")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.dim)
            }
        }
        .card()
    }

    private var loadCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Eyebrow("Weight")
                Spacer()
                Picker("Unit", selection: $label.loadUnit) {
                    ForEach(LoadUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 110)
            }
            HStack {
                roundButton("minus") { nudgeLoad(-1) }
                Spacer()
                TextField("0", text: $loadText)
                    .keyboardType(.decimalPad)
                    .focused($typing)
                    .multilineTextAlignment(.center)
                    .font(Theme.number(48))
                    .monospacedDigit()
                    .frame(maxWidth: 170)
                Spacer()
                roundButton("plus") { nudgeLoad(1) }
            }
        }
        .card()
    }

    private func choice(_ title: String, selected: Bool, color: Color = Theme.accent,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 16, weight: .heavy))
                .foregroundStyle(selected ? Color.white : Theme.dim)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(selected ? color : Theme.cardRaised,
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var failureCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Eyebrow("Did you hit failure?")
            HStack(spacing: 10) {
                choice("Yes, failed", selected: label.reachedFailure) {
                    label.reachedFailure = true
                    label.repsLeftGuess = 0
                }
                choice("No", selected: !label.reachedFailure, color: Color.white.opacity(0.24)) {
                    label.reachedFailure = false
                    if label.repsLeftGuess == 0 { label.repsLeftGuess = nil }
                }
            }
        }
        .card()
    }

    @ViewBuilder private var guessCard: some View {
        if !label.reachedFailure {
            VStack(alignment: .leading, spacing: 10) {
                Eyebrow("How many more could you have done?")
                HStack(spacing: 8) {
                    ForEach(1...5, id: \.self) { count in
                        choice(count == 5 ? "5+" : "\(count)",
                               selected: label.repsLeftGuess == count) {
                            label.repsLeftGuess = label.repsLeftGuess == count ? nil : count
                        }
                    }
                }
            }
            .card()
        }
    }

    private var moreCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow("Exercise")
            TextField("Exercise", text: $label.exercise)
                .focused($typing)
                .font(.system(size: 18, weight: .bold))
            Divider().overlay(Theme.line)
            TextField("Notes (optional)", text: $label.notes, axis: .vertical)
                .focused($typing)
                .font(.system(size: 16))
        }
        .card()
    }
}
