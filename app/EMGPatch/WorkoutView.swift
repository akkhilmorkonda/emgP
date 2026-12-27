import Charts
import EMGPatchKit
import SwiftUI
import UIKit

/// The live screen during a workout: one big button, the rep count, and how hard the muscle
/// is working.
@MainActor
struct WorkoutView: View {
    @Environment(AppModel.self) private var model
    @State private var peak: Double = 120
    @State private var lastSetEnded: Date?
    @State private var confirmingFinish = false

    private var snapshot: SessionSnapshot { model.snapshot }

    private var isMeasuring: Bool {
        if case .measuring = snapshot.phase { return true }
        return false
    }

    private var activation: Double { Double(snapshot.latestActivation ?? 0) }
    private var effort: Double { min(1, max(0, activation / peak)) }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            ScrollView {
                VStack(spacing: 18) {
                    ProblemBanner()
                    chips
                    ring
                    HStack(spacing: 12) {
                        repsLeftTile
                        effortTile
                    }
                    chart
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 16)
            }
            setButton
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .padding(.bottom, 12)
        }
        .background(Theme.background.ignoresSafeArea())
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .onChange(of: snapshot.latestActivation) {
            // The ring fills against the strongest contraction seen in this workout.
            if activation > peak { peak = activation }
        }
        .onChange(of: snapshot.inSet) {
            if !snapshot.inSet { lastSetEnded = Date() }
        }
        .sensoryFeedback(.impact, trigger: snapshot.repCount)
        .confirmationDialog("Finish this workout?", isPresented: $confirmingFinish,
                            titleVisibility: .visible) {
            Button("Finish workout") { model.stop() }
            Button("Keep going", role: .cancel) {}
        }
    }

    // MARK: Top

    private var topBar: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Eyebrow("Workout")
                Text(durationText(snapshot.elapsed))
                    .font(Theme.number(30))
                    .monospacedDigit()
            }
            Spacer()
            Button("Finish") {
                if snapshot.setsRecorded == 0 && !snapshot.inSet {
                    model.stop()
                } else {
                    confirmingFinish = true
                }
            }
            .font(.system(size: 15, weight: .heavy))
            .tracking(1)
            .foregroundStyle(.white)
            .padding(.horizontal, 20)
            .padding(.vertical, 11)
            .background(Theme.cardRaised, in: Capsule())
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    private var contactLost: Bool {
        guard isMeasuring, let status = snapshot.status else { return false }
        return status.leadOffP || status.leadOffN
    }

    private var chips: some View {
        HStack(spacing: 8) {
            chip(contactLost ? "Check electrodes" : "Good contact",
                 icon: contactLost ? "bolt.slash.fill" : "checkmark.circle.fill",
                 color: contactLost ? Theme.warn : Theme.go)
            if let status = snapshot.status {
                chip("\(batteryPercent(millivolts: Int(status.batteryMillivolts)))%",
                     icon: "battery.75percent", color: Theme.dim)
            }
            Spacer()
            chip(snapshot.setsRecorded == 1 ? "1 set" : "\(snapshot.setsRecorded) sets",
                 icon: "square.stack.fill", color: Theme.dim)
        }
    }

    private func chip(_ text: String, icon: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .bold))
            Text(text)
                .font(.system(size: 13, weight: .semibold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.card, in: Capsule())
    }

    // MARK: Ring

    private var ring: some View {
        ZStack {
            Circle()
                .stroke(Theme.card, lineWidth: 22)
            Circle()
                .trim(from: 0, to: isMeasuring ? max(0.02, effort) : 0)
                .stroke(
                    AngularGradient(colors: [Theme.accent.opacity(0.55), Theme.accent],
                                    center: .center, startAngle: .degrees(0),
                                    endAngle: .degrees(360)),
                    style: StrokeStyle(lineWidth: 22, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.15), value: effort)
            ringCenter
        }
        .frame(width: 250, height: 250)
        .padding(.vertical, 6)
    }

    @ViewBuilder private var ringCenter: some View {
        if !isMeasuring {
            VStack(spacing: 10) {
                ProgressView().tint(Theme.accent)
                Eyebrow(snapshot.phase == .stopping ? "Saving" : "Waking the patch")
            }
        } else if snapshot.inSet {
            VStack(spacing: 0) {
                Text("\(snapshot.repCount)")
                    .font(Theme.number(104))
                    .monospacedDigit()
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                Eyebrow(snapshot.repCount == 1 ? "Rep" : "Reps")
            }
        } else if let ended = lastSetEnded {
            VStack(spacing: 4) {
                Eyebrow("Rest", color: Theme.go)
                Text(durationText(Date().timeIntervalSince(ended)))
                    .font(Theme.number(64))
                    .monospacedDigit()
            }
        } else {
            VStack(spacing: 6) {
                Text("Ready")
                    .font(.system(size: 40, weight: .heavy))
                Eyebrow("Tap start set")
            }
        }
    }

    // MARK: Numbers

    private var repsLeftTile: some View {
        let rep = snapshot.inSet ? snapshot.latestRep : nil
        let left = rep?.repsLeft
        return VStack(alignment: .leading, spacing: 8) {
            StatTile(label: "Reps left",
                     value: left.map { String(format: "%.0f", $0.rounded()) } ?? "\u{2013}",
                     valueColor: left == nil ? Theme.dim : .white)
            if let rep, left != nil {
                Tag(text: rep.confident ? "Confident" : "Estimate",
                    color: rep.confident ? Theme.go : Theme.warn)
            } else {
                Text("Shows after rep 3")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.dim)
            }
        }
        .card(padding: 16)
    }

    private var effortTile: some View {
        VStack(alignment: .leading, spacing: 8) {
            StatTile(label: "Effort", value: isMeasuring ? "\(Int(effort * 100))" : "\u{2013}",
                     unit: "%")
            Text("Of your strongest rep")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.dim)
        }
        .card(padding: 16)
    }

    // MARK: Chart

    private var chart: some View {
        let end = max(10, snapshot.activation.last?.seconds ?? 0)
        return VStack(alignment: .leading, spacing: 12) {
            Eyebrow("Muscle activation")
            Chart(snapshot.activation) { point in
                AreaMark(x: .value("Seconds", point.seconds),
                         y: .value("Microvolts", Double(point.microvolts)))
                    .foregroundStyle(LinearGradient(
                        colors: [Theme.accent.opacity(0.45), Theme.accent.opacity(0.02)],
                        startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("Seconds", point.seconds),
                         y: .value("Microvolts", Double(point.microvolts)))
                    .foregroundStyle(Theme.accent)
                    .lineStyle(StrokeStyle(lineWidth: 2.5))
            }
            .chartXScale(domain: (end - 10)...end)
            .chartYScale(domain: 0...max(peak * 1.1, 150))
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .frame(height: 96)
        }
        .card(padding: 16)
    }

    // MARK: The button

    private var setButton: some View {
        Button {
            if snapshot.inSet { model.endSet() } else { model.beginSet() }
        } label: {
            Text(snapshot.inSet ? "End set" : "Start set")
        }
        .buttonStyle(BigButtonStyle(color: snapshot.inSet ? Theme.stop : Theme.go,
                                    textColor: snapshot.inSet ? .white : .black,
                                    height: 76))
        .disabled(!isMeasuring)
        .sensoryFeedback(.success, trigger: snapshot.inSet)
    }
}
