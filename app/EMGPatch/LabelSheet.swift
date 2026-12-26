import EMGPatchKit
import SwiftUI

/// Labels one set: the defaults come from the last label, so most sets take a few taps.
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

    static func format(_ load: Double?) -> String {
        guard let load else { return "" }
        return load == load.rounded() ? String(format: "%.0f", load) : String(format: "%g", load)
    }

    private var parsedLoad: Double? {
        Double(loadText.replacingOccurrences(of: ",", with: "."))
    }

    private func nudgeLoad(_ direction: Double) {
        let step: Double = label.loadUnit == .lb ? 10 : 5
        loadText = LabelSheet.format(max(0, (parsedLoad ?? 0) + direction * step))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Exercise", text: $label.exercise)
                        .focused($typing)
                    HStack {
                        TextField("Load", text: $loadText)
                            .keyboardType(.decimalPad)
                            .focused($typing)
                        Button("\u{2212}") { nudgeLoad(-1) }
                            .buttonStyle(.bordered)
                        Button("+") { nudgeLoad(1) }
                            .buttonStyle(.bordered)
                        Picker("Unit", selection: $label.loadUnit) {
                            ForEach(LoadUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 90)
                    }
                    Stepper("Reps completed: \(label.reps ?? 0)",
                            value: Binding(get: { label.reps ?? 0 }, set: { label.reps = $0 }),
                            in: 0...100)
                    Toggle("Reached failure", isOn: $label.reachedFailure)
                    Picker("Reps left (your guess)", selection: $label.repsLeftGuess) {
                        Text("No guess").tag(Int?.none)
                        ForEach(0...10, id: \.self) { Text("\($0)").tag(Int?.some($0)) }
                    }
                }
                Section("Notes") {
                    TextField("Notes", text: $label.notes, axis: .vertical)
                        .focused($typing)
                }
            }
            .navigationTitle("Set \(set.number)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Skip") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var saved = label
                        saved.load = parsedLoad
                        saved.reps = label.reps ?? 0
                        model.saveLabel(saved, for: set)
                        dismiss()
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { typing = false }
                }
            }
        }
    }
}
