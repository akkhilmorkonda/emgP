import EMGPatchKit
import SwiftUI

/// The patch: its connection, battery, and the few settings.
@MainActor
struct DeviceSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private var snapshot: SessionSnapshot { model.snapshot }
    private var busy: Bool { snapshot.phase.isActive }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    patchCard
                    settingsCard
                    advancedCard
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Patch")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .fontWeight(.bold)
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
    }

    private var connectionText: String {
        switch snapshot.connection {
        case .disconnected: return "Not connected"
        case .scanning: return "Looking for the patch"
        case .connecting: return "Connecting"
        case .connected: return model.useMock ? "Demo patch" : (snapshot.deviceName ?? "Patch")
        }
    }

    private var patchCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            ProblemBanner()
            HStack(spacing: 14) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(snapshot.connection == .connected ? Theme.go : Theme.dim)
                    .frame(width: 50, height: 50)
                    .background(Theme.cardRaised, in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Eyebrow(snapshot.connection == .connected ? "Connected" : "Patch",
                            color: snapshot.connection == .connected ? Theme.go : Theme.dim)
                    Text(connectionText)
                        .font(.system(size: 20, weight: .heavy))
                }
            }
            if let status = snapshot.status, snapshot.connection == .connected {
                HStack(alignment: .top) {
                    StatTile(label: "Battery",
                             value: "\(batteryPercent(millivolts: Int(status.batteryMillivolts)))",
                             unit: "%")
                    StatTile(label: "Electrodes", value: contactText(status))
                }
            }
            if snapshot.connection == .disconnected {
                Button("Connect patch") { model.connect() }
                    .buttonStyle(BigButtonStyle())
            } else {
                Button(snapshot.connection == .connected ? "Disconnect" : "Cancel") {
                    model.disconnect()
                }
                .buttonStyle(BigButtonStyle(color: Theme.cardRaised))
                .disabled(busy)
            }
        }
        .card()
    }

    private func contactText(_ status: PatchStatus) -> String {
        // The patch only checks the electrodes while it measures.
        guard status.state.isMeasuring else { return "\u{2013}" }
        return status.leadOffP || status.leadOffN ? "Check" : "Good"
    }

    private func toggleRow(_ title: String, _ detail: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 16, weight: .bold))
                Text(detail)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .tint(Theme.accent)
        .disabled(busy)
    }

    private var settingsCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            Eyebrow("Settings")
            toggleRow("Demo mode", "Try the app with a made-up patch. No hardware needed.",
                      isOn: Binding(get: { model.useMock }, set: { model.setUseMock($0) }))
            Divider().overlay(Theme.line)
            toggleRow("Reps start by lowering",
                      "Turn on if each rep begins at the top, as on a leg press.",
                      isOn: Binding(get: { model.lowerFirst }, set: { model.setLowerFirst($0) }))
        }
        .card()
    }

    private var advancedCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            Eyebrow("Advanced")
            toggleRow("Save raw sensor data",
                      "Needed to train the reps-left estimate. Uses more battery.",
                      isOn: Binding(get: { model.recordRaw }, set: { model.setRecordRaw($0) }))
            Divider().overlay(Theme.line)
            toggleRow("Mains hum filter", "Removes 60 Hz electrical noise from the signal.",
                      isOn: Binding(get: { model.notch }, set: { model.setNotch($0) }))
            if let status = snapshot.status {
                Divider().overlay(Theme.line)
                HStack {
                    Text("Reps-left model").foregroundStyle(Theme.dim)
                    Spacer()
                    Text(status.modelVersion == 0 ? "Built-in" : "Version \(status.modelVersion)")
                }
                .font(.subheadline)
            }
        }
        .card()
    }
}
