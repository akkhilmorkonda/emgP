import Foundation

public struct Recording: Identifiable, Equatable, Sendable {
    public var folder: URL
    public var meta: RecordingMeta

    public var id: URL { folder }
    public var name: String { folder.lastPathComponent }
}

/// The finished recordings in a directory. Do not edit the recording a session is writing:
/// label it through the session.
public struct RecordingStore: Sendable {
    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    /// Newest first. Folders without a readable `meta.json` are skipped.
    public func list() -> [Recording] {
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return contents.compactMap { load(folder: $0) }
            .sorted { ($0.meta.startTime, $0.name) > ($1.meta.startTime, $1.name) }
    }

    public func load(folder: URL) -> Recording? {
        guard let meta = try? RecordingMeta.load(folder: folder) else { return nil }
        return Recording(folder: folder, meta: meta)
    }

    public func setLabel(_ label: SetLabel, set number: Int, in folder: URL) throws {
        var meta = try RecordingMeta.load(folder: folder)
        guard let i = meta.sets.firstIndex(where: { $0.number == number }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        meta.sets[i].label = label
        try meta.save(folder: folder)
    }

    public func delete(folder: URL) throws {
        try FileManager.default.removeItem(at: folder)
    }
}
