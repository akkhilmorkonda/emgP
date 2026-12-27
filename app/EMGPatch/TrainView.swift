import EMGPatchKit
import SwiftUI

/// The first tab: get the patch connected and start a workout. While a workout runs it
/// becomes the live screen.
@MainActor
struct TrainView: View {
    @Environment(AppModel.self) private var model
    @State private var showingDevice = AppModel.demoSheet == "device"

    private var snapshot: SessionSnapshot { model.snapshot }
    private var inWorkout: Bool { snapshot.phase.isActive }

    var body: some View {
        Group {
            if inWorkout {
                WorkoutView()
            } else {
                home
            }
        }
        .toolbar(inWorkout ? .hidden : .visible, for: .tabBar)
        .sheet(isPresented: $showingDevice) { DeviceSheet() }
        .onAppear {
            // For screenshots of the set log: `-uiDemoSheet log`.
            if AppModel.demoSheet == "log", model.labelRequest == nil {
                model.labelRequest = SetReference(
                    recording: model.documents.appendingPathComponent("demo"),
                    number: 2, detectedReps: 8)
            }
        }
    }

    private var home: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                hero
                weekCard
                if let last = model.recordings.first(where: { !$0.meta.sets.isEmpty }) {
                    VStack(alignment: .leading, spacing: 10) {
                        Eyebrow("Last workout")
                        WorkoutCard(recording: last, live: false)
                    }
                } else {
                    howItWorks
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        .background(Theme.background.ignoresSafeArea())
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                Eyebrow(Date().formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                Text("Train")
                    .font(.system(size: 40, weight: .heavy))
            }
            Spacer()
            Button { showingDevice = true } label: { deviceChip }
                .buttonStyle(.plain)
        }
    }

    private var deviceChip: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(chipColor)
                .frame(width: 9, height: 9)
            Text(chipText)
                .font(.system(size: 14, weight: .semibold))
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Theme.dim)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.card, in: Capsule())
    }

    private var chipColor: Color {
        switch snapshot.connection {
        case .connected: return ProblemBanner.deviceProblem(snapshot.status?.state) == nil
            ? Theme.go : Theme.warn
        case .scanning, .connecting: return Theme.warn
        case .disconnected: return Theme.dim
        }
    }

    private var chipText: String {
        switch snapshot.connection {
        case .connected:
            if let status = snapshot.status {
                return "Patch \(batteryPercent(millivolts: Int(status.batteryMillivolts)))%"
            }
            return "Patch"
        case .scanning, .connecting: return "Searching"
        case .disconnected: return "No patch"
        }
    }

    // MARK: Hero

    private var hero: some View {
        VStack(alignment: .leading, spacing: 18) {
            ProblemBanner()
            switch snapshot.connection {
            case .connected: readyHero
            case .scanning, .connecting: searchingHero
            case .disconnected: connectHero
            }
        }
        .card(padding: 22)
    }

    private func heroText(icon: String, color: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(color)
                .frame(width: 52, height: 52)
                .background(color.opacity(0.16), in: Circle())
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.system(size: 22, weight: .heavy))
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var readyHero: some View {
        let blocked = ProblemBanner.deviceProblem(snapshot.status?.state) != nil
        heroText(icon: "bolt.fill", color: Theme.go,
                 title: model.useMock ? "Demo patch ready" : "Patch ready",
                 detail: "Stick the patch on the muscle you are training, then start.")
        Button("Start workout") { model.start() }
            .buttonStyle(BigButtonStyle())
            .disabled(blocked)
    }

    @ViewBuilder private var searchingHero: some View {
        HStack(spacing: 16) {
            ProgressView()
                .controlSize(.large)
                .tint(Theme.accent)
                .frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 6) {
                Text("Looking for your patch")
                    .font(.system(size: 22, weight: .heavy))
                Text("Switch it on and keep it near your phone.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.dim)
            }
        }
        Button("Cancel") { model.disconnect() }
            .buttonStyle(BigButtonStyle(color: Theme.cardRaised))
    }

    @ViewBuilder private var connectHero: some View {
        heroText(icon: "dot.radiowaves.left.and.right", color: Theme.accent,
                 title: "Connect your patch",
                 detail: "Switch the patch on and keep it near your phone.")
        Button("Connect patch") { model.connect() }
            .buttonStyle(BigButtonStyle())
        if !model.useMock {
            Button("No patch yet? Try the demo") { model.setUseMock(true) }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.dim)
                .frame(maxWidth: .infinity)
        }
    }

    // MARK: This week

    private var weekCard: some View {
        let week = model.week
        return VStack(alignment: .leading, spacing: 14) {
            Eyebrow("Last 7 days")
            HStack(alignment: .top) {
                StatTile(label: "Workouts", value: "\(week.workouts)")
                StatTile(label: "Sets", value: "\(week.sets)")
                StatTile(label: "Reps", value: "\(week.reps)")
            }
        }
        .card()
    }

    // MARK: First run

    private var howItWorks: some View {
        VStack(alignment: .leading, spacing: 16) {
            Eyebrow("How it works")
            step(1, "Start a workout", "The patch wakes up and starts reading your muscle.")
            step(2, "Tap Start set, then lift", "Reps are counted for you as you go.")
            step(3, "Tap End set and log it", "Add the weight and whether you hit failure.")
        }
        .card()
    }

    private func step(_ number: Int, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(number)")
                .font(Theme.number(16))
                .foregroundStyle(Theme.accent)
                .frame(width: 32, height: 32)
                .background(Theme.accent.opacity(0.16), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 16, weight: .bold))
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
