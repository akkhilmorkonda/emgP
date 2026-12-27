import EMGPatchKit
import SwiftUI

@MainActor
struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var tab = AppModel.initialTab

    var body: some View {
        @Bindable var model = model
        TabView(selection: $tab) {
            TrainView()
                .tabItem { Label("Train", systemImage: "figure.strengthtraining.traditional") }
                .tag(0)
            HistoryView()
                .tabItem { Label("History", systemImage: "chart.bar.fill") }
                .tag(1)
        }
        .tint(Theme.accent)
        .preferredColorScheme(.dark)
        // Here, so that it shows over whichever screen is open.
        .sheet(item: $model.labelRequest) { set in
            LabelSheet(set: set, label: model.draftLabel(for: set))
        }
    }
}

/// The session's latest error, and what is wrong with the patch.
@MainActor
struct ProblemBanner: View {
    @Environment(AppModel.self) private var model

    static func deviceProblem(_ state: DeviceState?) -> String? {
        switch state {
        case .charging: return "The patch is charging. Unplug it to train."
        case .lowBattery: return "The patch battery is low. Charge it before training."
        case .fault: return "The patch reports a sensor fault. Switch it off and on again."
        default: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let problem = ProblemBanner.deviceProblem(model.snapshot.status?.state) {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.warn)
            }
            if let error = model.snapshot.error {
                HStack(alignment: .top) {
                    Label(error.message, systemImage: "xmark.octagon.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.stop)
                    Spacer()
                    Button("Dismiss") { model.clearError() }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.dim)
                }
            }
        }
    }
}
