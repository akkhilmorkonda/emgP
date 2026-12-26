import EMGPatchKit
import SwiftUI

@MainActor
struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        TabView {
            ConnectView()
                .tabItem { Label("Connect", systemImage: "dot.radiowaves.left.and.right") }
            RecordView()
                .tabItem { Label("Record", systemImage: "waveform.path.ecg") }
            RecordingsView()
                .tabItem { Label("Recordings", systemImage: "list.bullet") }
        }
        // Here, so that it shows over whichever tab is open.
        .sheet(item: $model.labelRequest) { set in
            LabelSheet(set: set, label: model.draftLabel(for: set))
        }
    }
}

/// The session's latest error, and what is wrong with the patch.
@MainActor
struct ProblemBanner: View {
    @Environment(AppModel.self) private var model

    private var deviceProblem: String? {
        switch model.snapshot.status?.state {
        case .charging: return "The patch is charging. It does not measure while on USB power."
        case .lowBattery: return "The patch battery is low. Charge it before recording."
        case .fault:
            return "The patch reports a sensor fault. Switch it off and on again."
        default: return nil
        }
    }

    var body: some View {
        if let deviceProblem {
            Label(deviceProblem, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
        if let error = model.snapshot.error {
            HStack(alignment: .top) {
                Label(error.message, systemImage: "xmark.octagon.fill")
                    .foregroundStyle(.red)
                Spacer()
                Button("Dismiss") { model.clearError() }
                    .buttonStyle(.borderless)
            }
        }
    }
}
