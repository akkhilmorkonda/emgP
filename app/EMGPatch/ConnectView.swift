import EMGPatchKit
import SwiftUI

@MainActor
struct ConnectView: View {
    @Environment(AppModel.self) private var model

    private var snapshot: SessionSnapshot { model.snapshot }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ProblemBanner()
                    LabeledContent("Status", value: connectionText)
                    if snapshot.connection == .disconnected {
                        Button("Scan and connect") { model.connect() }
                    } else {
                        Button(snapshot.connection == .connected ? "Disconnect" : "Cancel",
                               role: .destructive) { model.disconnect() }
                    }
                }

                if let status = snapshot.status {
                    Section("Patch") {
                        LabeledContent("State", value: status.state.name)
                        LabeledContent("Battery",
                                       value: String(format: "%.2f V",
                                                     Double(status.batteryMillivolts) / 1000))
                        LabeledContent("Electrode contact", value: contactText(status))
                        LabeledContent("Model", value: status.modelVersion == 0
                            ? "built-in" : "version \(status.modelVersion)")
                    }
                }

                Section {
                    Toggle("60 Hz notch filter",
                           isOn: Binding(get: { model.notch }, set: { model.setNotch($0) }))
                        .disabled(snapshot.phase.isActive)
                    Toggle("Reps start with lowering",
                           isOn: Binding(get: { model.lowerFirst },
                                         set: { model.setLowerFirst($0) }))
                        .disabled(snapshot.phase.isActive)
                } header: {
                    Text("Settings")
                } footer: {
                    Text("Turn on \u{201C}Reps start with lowering\u{201D} if each rep begins at the top of the press.")
                }

                Section {
                    Toggle("Use mock patch",
                           isOn: Binding(get: { model.useMock }, set: { model.setUseMock($0) }))
                        .disabled(snapshot.phase.isActive)
                } footer: {
                    Text("A simulated patch with made-up data, for trying the app without hardware.")
                }
            }
            .navigationTitle("EMG Patch")
        }
    }

    private var connectionText: String {
        switch snapshot.connection {
        case .disconnected: return "Not connected"
        case .scanning: return "Looking for the patch\u{2026}"
        case .connecting: return "Connecting\u{2026}"
        case .connected: return "Connected to \(snapshot.deviceName ?? "patch")"
        }
    }

    private func contactText(_ status: PatchStatus) -> String {
        // The patch only checks the electrodes while it measures.
        guard status.state.isMeasuring else { return "checked while measuring" }
        switch (status.leadOffP, status.leadOffN) {
        case (false, false): return "good"
        case (true, false): return "IN1P is off"
        case (false, true): return "IN1N is off"
        case (true, true): return "both electrodes off"
        }
    }
}
