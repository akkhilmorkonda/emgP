import EMGPatchKit
import SwiftUI

@MainActor
struct RecordingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            List {
                ForEach(model.recordings) { recording in
                    NavigationLink(value: recording.folder) {
                        RecordingRow(recording: recording,
                                     live: model.isRecording(recording.folder))
                    }
                    .deleteDisabled(model.isRecording(recording.folder))
                }
                .onDelete { offsets in
                    let folders = offsets.map { model.recordings[$0].folder }
                    folders.forEach { model.delete($0) }
                }
            }
            .overlay {
                if model.recordings.isEmpty {
                    ContentUnavailableView("No recordings yet", systemImage: "waveform")
                }
            }
            .navigationTitle("Recordings")
            .navigationDestination(for: URL.self) { RecordingDetailView(folder: $0) }
            .onAppear { model.refreshRecordings() }
            .refreshable { model.refreshRecordings() }
        }
    }
}

@MainActor
private struct RecordingRow: View {
    let recording: Recording
    let live: Bool

    var body: some View {
        VStack(alignment: .leading) {
            Text(recording.meta.startTime.formatted(date: .abbreviated, time: .shortened))
                .font(.headline)
            Text(summary).font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private var summary: String {
        let meta = recording.meta
        var parts = [meta.mode.name, meta.sets.count == 1 ? "1 set" : "\(meta.sets.count) sets"]
        if live {
            parts.append("recording now")
        } else if let end = meta.endTime {
            parts.append(durationText(end.timeIntervalSince(meta.startTime)))
        } else {
            parts.append("interrupted")
        }
        return parts.joined(separator: ", ")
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
struct RecordingDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let folder: URL
    @State private var editing: SetReference?
    @State private var confirmingDelete = false
    @State private var folderZip: URL?
    @State private var csvZip: URL?
    @State private var working = false
    @State private var exportError: String?

    private var recording: Recording? {
        model.recordings.first { $0.folder.lastPathComponent == folder.lastPathComponent }
    }

    var body: some View {
        List {
            if let recording {
                info(recording.meta)
                sets(recording.meta)
                if model.isRecording(folder) {
                    Text("Stop the recording to export or delete it.")
                        .foregroundStyle(.secondary)
                } else {
                    export
                    Button("Delete recording", role: .destructive) { confirmingDelete = true }
                }
            }
        }
        .navigationTitle(folder.lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { set in
            LabelSheet(set: set, label: model.draftLabel(for: set))
        }
        .confirmationDialog("Delete this recording?", isPresented: $confirmingDelete,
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

    private func info(_ meta: RecordingMeta) -> some View {
        Section {
            LabeledContent("Mode", value: meta.mode.name)
            LabeledContent("Device", value: meta.deviceName)
            LabeledContent("Lost packets", value: "\(meta.streams.lostPackets)")
            if let emg = meta.emgRateHz {
                LabeledContent("EMG rate", value: String(format: "%.2f Hz", emg))
            }
            if let imu = meta.imuRateHz {
                LabeledContent("IMU rate", value: String(format: "%.2f Hz", imu))
            }
            if let reason = meta.stopReason {
                Text("Ended early: \(reason)").foregroundStyle(.orange)
            }
        }
    }

    private func sets(_ meta: RecordingMeta) -> some View {
        Section("Sets") {
            if meta.sets.isEmpty {
                Text("No sets").foregroundStyle(.secondary)
            }
            ForEach(meta.sets) { set in
                Button {
                    editing = SetReference(recording: folder, number: set.number,
                                           detectedReps: set.detectedReps)
                } label: {
                    VStack(alignment: .leading) {
                        Text("Set \(set.number): \(set.label?.exercise ?? "not labelled")")
                        Text(describe(set)).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .disabled(model.isRecording(folder))
            }
        }
    }

    private func describe(_ set: RecordedSet) -> String {
        var parts: [String] = []
        if let label = set.label {
            if let load = label.load {
                parts.append("\(LabelSheet.format(load)) \(label.loadUnit.rawValue)")
            }
            if let reps = label.reps { parts.append("\(reps) reps") }
            if label.reachedFailure { parts.append("to failure") }
            if let guess = label.repsLeftGuess { parts.append("guessed \(guess) left") }
        } else {
            parts.append("\(set.detectedReps) reps counted")
        }
        if let end = set.endSeconds { parts.append(durationText(end - set.startSeconds)) }
        return parts.joined(separator: ", ")
    }

    private var export: some View {
        Section("Export") {
            if let folderZip {
                ShareLink("Share recording folder (zip)", item: folderZip)
            } else {
                Button("Prepare recording folder") { prepare(.folder) }
                    .disabled(working)
            }
            if let csvZip {
                ShareLink("Share CSV files (zip)", item: csvZip)
            } else {
                Button("Prepare CSV files") { prepare(.csv) }
                    .disabled(working)
            }
            if working { ProgressView() }
            if let exportError { Text(exportError).foregroundStyle(.red) }
        }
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
