import EMGPatchKit
import SwiftUI

/// Past workouts, newest first.
@MainActor
struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @State private var path: [URL] = []

    private var workouts: [Recording] {
        model.recordings.filter { !$0.meta.sets.isEmpty || model.isRecording($0.folder) }
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if workouts.isEmpty {
                        empty
                    } else {
                        ForEach(workouts) { recording in
                            NavigationLink(value: recording.folder) {
                                WorkoutCard(recording: recording,
                                            live: model.isRecording(recording.folder))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("History")
            .navigationDestination(for: URL.self) { WorkoutDetailView(folder: $0) }
            .onAppear {
                model.refreshRecordings()
                if AppModel.demoOpenFirst, path.isEmpty, let first = workouts.first {
                    path = [first.folder]
                }
            }
            .refreshable { model.refreshRecordings() }
        }
    }

    private var empty: some View {
        VStack(spacing: 14) {
            Image(systemName: "chart.bar.fill")
                .font(.system(size: 34, weight: .bold))
                .foregroundStyle(Theme.accent)
                .frame(width: 76, height: 76)
                .background(Theme.accent.opacity(0.16), in: Circle())
            Text("No workouts yet")
                .font(.system(size: 22, weight: .heavy))
            Text("Your sets show up here after your first workout.")
                .font(.subheadline)
                .foregroundStyle(Theme.dim)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
        .card()
    }
}

/// One workout, as it appears in the feed.
@MainActor
struct WorkoutCard: View {
    let recording: Recording
    let live: Bool

    private var summary: WorkoutSummary { WorkoutSummary(recording.meta) }

    var body: some View {
        let summary = self.summary
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Eyebrow(recording.meta.startTime.formatted(
                        .dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()))
                    Text(summary.title)
                        .font(.system(size: 22, weight: .heavy))
                        .foregroundStyle(.white)
                }
                Spacer()
                if live {
                    Tag(text: "Live", color: Theme.go)
                } else if summary.failureSets > 0 {
                    Tag(text: "To failure")
                }
            }
            HStack(alignment: .top) {
                StatTile(label: "Sets", value: "\(summary.sets)")
                StatTile(label: "Reps", value: "\(summary.reps)")
                if let load = summary.topLoad {
                    StatTile(label: "Top load", value: load)
                } else if let duration = summary.duration {
                    StatTile(label: "Time", value: duration)
                }
            }
            if summary.bars.count > 1 {
                SetBars(bars: summary.bars)
            }
        }
        .card()
    }
}

/// One bar per set, as tall as its rep count; sets taken to failure are highlighted.
struct SetBars: View {
    let bars: [WorkoutSummary.SetBar]

    var body: some View {
        let most = max(1, bars.map(\.reps).max() ?? 1)
        HStack(alignment: .bottom, spacing: 6) {
            ForEach(bars) { bar in
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(bar.toFailure ? Theme.accent : Theme.accent.opacity(0.35))
                    .frame(width: 18, height: 8 + 36 * CGFloat(bar.reps) / CGFloat(most))
            }
        }
        .frame(height: 44, alignment: .bottom)
    }
}

private enum ExportKind: Sendable {
    case folder, csv
}

/// Makes a zip in the temporary directory, ready to share.
private func makeExport(of folder: URL, kind: ExportKind) throws -> URL {
    let manager = FileManager.default
    let name = folder.lastPathComponent + (kind == .csv ? "_csv" : "")
    let work = manager.temporaryDirectory.appendingPathComponent("exports", isDirectory: true)
    try manager.createDirectory(at: work, withIntermediateDirectories: true)
    let zip = work.appendingPathComponent("\(name).zip")
    switch kind {
    case .folder:
        try ZipArchive.zip(folder: folder, to: zip)
    case .csv:
        let csv = work.appendingPathComponent(name, isDirectory: true)
        try? manager.removeItem(at: csv)
        try CSVExporter.export(folder: folder, to: csv, prefix: folder.lastPathComponent)
        try ZipArchive.zip(folder: csv, to: zip)
        try? manager.removeItem(at: csv)
    }
    return zip
}

@MainActor
struct WorkoutDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let folder: URL
    @State private var editing: SetReference?
    @State private var confirmingDelete = false
    @State private var folderZip: URL?
    @State private var csvZip: URL?
    @State private var working = false
    @State private var exportError: String?
    @State private var showingDetails = false

    private var recording: Recording? {
        model.recordings.first { $0.folder.lastPathComponent == folder.lastPathComponent }
    }

    private var live: Bool { model.isRecording(folder) }

    var body: some View {
        ScrollView {
            if let recording {
                VStack(alignment: .leading, spacing: 18) {
                    header(recording)
                    sets(recording.meta)
                    if live {
                        Text("Finish the workout to export or delete it.")
                            .font(.subheadline)
                            .foregroundStyle(Theme.dim)
                    } else {
                        export
                        details(recording.meta)
                        Button("Delete workout") { confirmingDelete = true }
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(Theme.stop)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 4)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { set in
            LabelSheet(set: set, label: model.draftLabel(for: set))
        }
        .confirmationDialog("Delete this workout?", isPresented: $confirmingDelete,
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                model.delete(folder)
                dismiss()
            }
        }
        // Labels are part of both exports.
        .onChange(of: recording?.meta) {
            folderZip = nil
            csvZip = nil
        }
    }

    private func header(_ recording: Recording) -> some View {
        let summary = WorkoutSummary(recording.meta)
        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Eyebrow(recording.meta.startTime.formatted(date: .complete, time: .shortened))
                Text(summary.title)
                    .font(.system(size: 32, weight: .heavy))
            }
            HStack(alignment: .top) {
                StatTile(label: "Sets", value: "\(summary.sets)")
                StatTile(label: "Reps", value: "\(summary.reps)")
                StatTile(label: "Time", value: summary.duration ?? "\u{2013}")
            }
            if let reason = recording.meta.stopReason {
                Label("Ended early: \(reason)", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.warn)
            }
        }
        .card()
    }

    private func sets(_ meta: RecordingMeta) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Eyebrow("Sets")
            if meta.sets.isEmpty {
                Text("No sets were recorded.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.dim)
                    .card()
            }
            ForEach(meta.sets) { set in
                Button {
                    editing = SetReference(recording: folder, number: set.number,
                                           detectedReps: set.detectedReps)
                } label: {
                    setRow(set)
                }
                .buttonStyle(.plain)
                .disabled(live)
            }
        }
    }

    private func setRow(_ set: RecordedSet) -> some View {
        let reps = set.label?.reps ?? set.detectedReps
        return HStack(spacing: 14) {
            Text("\(set.number)")
                .font(Theme.number(18))
                .foregroundStyle(Theme.accent)
                .frame(width: 38, height: 38)
                .background(Theme.accent.opacity(0.16), in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(headline(set, reps: reps))
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)
                Text(detail(set))
                    .font(.subheadline)
                    .foregroundStyle(Theme.dim)
            }
            Spacer()
            if set.label?.reachedFailure == true {
                Tag(text: "Failure")
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Theme.dim)
        }
        .card(padding: 14)
    }

    private func headline(_ set: RecordedSet, reps: Int) -> String {
        let repsText = reps == 1 ? "1 rep" : "\(reps) reps"
        if let label = set.label, let load = label.load {
            return "\(LabelSheet.format(load)) \(label.loadUnit.rawValue) \u{00D7} \(repsText)"
        }
        return repsText
    }

    private func detail(_ set: RecordedSet) -> String {
        var parts: [String] = []
        if let label = set.label {
            parts.append(label.exercise)
            if let guess = label.repsLeftGuess, guess > 0, !label.reachedFailure {
                parts.append("\(guess) left in the tank")
            }
        } else {
            parts.append("Tap to log weight")
        }
        if let end = set.endSeconds { parts.append(durationText(end - set.startSeconds)) }
        return parts.joined(separator: " \u{00B7} ")
    }

    private var export: some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow("Export")
            exportRow(title: "Spreadsheet files (CSV)", url: csvZip, kind: .csv)
            exportRow(title: "Raw recording", url: folderZip, kind: .folder)
            if working {
                ProgressView().tint(Theme.accent)
            }
            if let exportError {
                Text(exportError)
                    .font(.subheadline)
                    .foregroundStyle(Theme.stop)
            }
        }
        .card()
    }

    @ViewBuilder
    private func exportRow(title: String, url: URL?, kind: ExportKind) -> some View {
        if let url {
            ShareLink(item: url) {
                exportLabel(title, icon: "square.and.arrow.up", ready: true)
            }
        } else {
            Button { prepare(kind) } label: {
                exportLabel(title, icon: "arrow.down.doc", ready: false)
            }
            .disabled(working)
        }
    }

    private func exportLabel(_ title: String, icon: String, ready: Bool) -> some View {
        HStack {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .bold))
            Text(ready ? "Share \(title)" : "Prepare \(title)")
                .font(.system(size: 16, weight: .semibold))
            Spacer()
        }
        .foregroundStyle(ready ? Theme.go : .white)
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Theme.cardRaised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func details(_ meta: RecordingMeta) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                showingDetails.toggle()
            } label: {
                HStack {
                    Eyebrow("Recording details")
                    Spacer()
                    Image(systemName: showingDetails ? "chevron.up" : "chevron.down")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Theme.dim)
                }
            }
            .buttonStyle(.plain)
            if showingDetails {
                detailRow("Patch", meta.deviceName)
                detailRow("Raw data", meta.mode == .training ? "Recorded" : "Not recorded")
                detailRow("Lost packets", "\(meta.streams.lostPackets)")
                if let emg = meta.emgRateHz {
                    detailRow("EMG rate", String(format: "%.2f Hz", emg))
                }
                if let imu = meta.imuRateHz {
                    detailRow("Motion rate", String(format: "%.2f Hz", imu))
                }
                detailRow("Folder", folder.lastPathComponent)
            }
        }
        .card()
    }

    private func detailRow(_ name: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(name)
                .foregroundStyle(Theme.dim)
            Spacer()
            Text(value)
                .multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }

    private func prepare(_ kind: ExportKind) {
        working = true
        exportError = nil
        let folder = folder
        Task { @MainActor in
            // A long recording takes a while: keep it off the main thread.
            let result = await Task.detached(priority: .userInitiated) {
                Result { try makeExport(of: folder, kind: kind) }
            }.value
            working = false
            switch result {
            case .success(let url):
                if kind == .folder { folderZip = url } else { csvZip = url }
            case .failure(let error):
                exportError = error.localizedDescription
            }
        }
    }
}
