import Charts
import EMGPatchKit
import SwiftUI

@MainActor
struct RecordView: View {
    @Environment(AppModel.self) private var model

    private var snapshot: SessionSnapshot { model.snapshot }

    private var canStart: Bool {
        snapshot.connection == .connected && snapshot.phase == .idle
    }

    private var isMeasuring: Bool {
        if case .measuring = snapshot.phase { return true }
        return false
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    ProblemBanner()
                    contactWarning

                    Picker("Mode", selection: $model.mode) {
                        Text("Normal").tag(MeasureMode.normal)
                        Text("Training (raw data)").tag(MeasureMode.training)
                    }
                    .pickerStyle(.segmented)
                    .disabled(snapshot.phase.isActive)

                    startStopButton
                    setButton
                    numbers
                    chart
                    counters
                }
                .padding()
            }
            .navigationTitle("Record")
        }
    }

    @ViewBuilder private var contactWarning: some View {
        if isMeasuring, let status = snapshot.status, status.leadOffP || status.leadOffN {
            Label("An electrode has lost contact.", systemImage: "bolt.slash.fill")
                .foregroundStyle(.orange)
        }
    }

    @ViewBuilder private var startStopButton: some View {
        switch snapshot.phase {
        case .idle:
            Button("Start") { model.start() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!canStart)
            if snapshot.connection != .connected {
                Text("Connect to the patch on the Connect tab first.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        case .starting:
            HStack {
                ProgressView()
                Text("Starting\u{2026}")
                Button("Cancel") { model.stop() }
            }
        case .measuring:
            Button("Stop recording", role: .destructive) { model.stop() }
                .buttonStyle(.bordered)
                .controlSize(.large)
        case .stopping:
            HStack {
                ProgressView()
                Text("Stopping\u{2026}")
            }
        }
    }

    private var setButton: some View {
        Button {
            if snapshot.inSet { model.endSet() } else { model.beginSet() }
        } label: {
            Text(snapshot.inSet ? "End set" : "Start set")
                .font(.largeTitle.bold())
                .frame(maxWidth: .infinity, minHeight: 96)
        }
        .buttonStyle(.borderedProminent)
        .tint(snapshot.inSet ? .red : .green)
        .disabled(!isMeasuring)
    }

    private var numbers: some View {
        HStack(alignment: .top) {
            VStack {
                Text("\(snapshot.repCount)")
                    .font(.system(size: 56, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text("reps").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            VStack {
                Text(repsLeftText)
                    .font(.system(size: 56, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text("reps left").foregroundStyle(.secondary)
                if let rep = snapshot.latestRep, rep.repsLeft != nil {
                    Text(rep.confident ? "confident" : "low confidence")
                        .font(.caption)
                        .foregroundStyle(rep.confident ? Color.green : Color.orange)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var repsLeftText: String {
        guard let left = snapshot.latestRep?.repsLeft else { return "\u{2013}" }
        return String(format: "%.1f", left)
    }

    private var chart: some View {
        let end = max(10, snapshot.activation.last?.seconds ?? 0)
        return VStack(alignment: .leading) {
            Text("Activation (\u{00B5}V)").font(.headline)
            Chart(snapshot.activation) { point in
                LineMark(x: .value("Seconds", point.seconds),
                         y: .value("Microvolts", Int(point.microvolts)))
            }
            .chartXScale(domain: (end - 10)...end)
            .frame(height: 180)
        }
    }

    private var counters: some View {
        VStack(spacing: 4) {
            LabeledContent("Lost packets", value: "\(snapshot.streams.lostPackets)")
            LabeledContent("Dropped on the patch", value: "\(snapshot.status?.txDropped ?? 0)")
            if let emg = snapshot.emgRateHz, let imu = snapshot.imuRateHz {
                LabeledContent("Sample rates",
                               value: String(format: "%.1f / %.1f Hz", emg, imu))
            }
            LabeledContent("Time", value: durationText(snapshot.elapsed))
            LabeledContent("Sets recorded", value: "\(snapshot.setsRecorded)")
        }
        .font(.footnote)
    }
}

func durationText(_ seconds: TimeInterval) -> String {
    let total = Int(max(0, seconds))
    return String(format: "%d:%02d", total / 60, total % 60)
}
