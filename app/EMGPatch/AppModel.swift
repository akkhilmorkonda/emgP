import EMGPatchKit
import Foundation
import Observation

/// What the screens show and do. The work happens in `SessionBridge`.
@MainActor
@Observable
final class AppModel {
    private(set) var snapshot = SessionSnapshot()
    private(set) var recordings: [Recording] = []
    /// The set waiting for its label.
    var labelRequest: SetReference?
    private(set) var useMock: Bool
    var mode: MeasureMode = .training
    private(set) var notch: Bool
    private(set) var lowerFirst: Bool

    let documents: URL
    var store: RecordingStore { RecordingStore(directory: documents) }

    @ObservationIgnored private var bridge: SessionBridge?

    private enum Key {
        static let useMock = "useMock"
        static let notch = "notch"
        static let lowerFirst = "lowerFirst"
        static let exercise = "lastExercise"
        static let load = "lastLoad"
        static let loadUnit = "lastLoadUnit"
    }

    init() {
        let defaults = UserDefaults.standard
        #if targetEnvironment(simulator)
        let mockByDefault = true
        #else
        let mockByDefault = false
        #endif
        useMock = defaults.object(forKey: Key.useMock) as? Bool ?? mockByDefault
        notch = defaults.object(forKey: Key.notch) as? Bool ?? true
        lowerFirst = defaults.bool(forKey: Key.lowerFirst)
        documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        makeBridge()
        refreshRecordings()
    }

    private func makeBridge() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
            as? String ?? "1.0"
        bridge = SessionBridge(
            useMock: useMock, recordingsDirectory: documents, appVersion: version,
            notch: notch, lowerFirst: lowerFirst,
            onSnapshot: { [weak self] snapshot in
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated { self?.snapshot = snapshot }
                }
            },
            onSetEnded: { [weak self] set in
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated { self?.labelRequest = set }
                }
            },
            onRecordingFinished: { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated { self?.refreshRecordings() }
                }
            })
    }

    // MARK: Connection and settings

    func setUseMock(_ on: Bool) {
        guard on != useMock, !snapshot.phase.isActive else { return }
        useMock = on
        UserDefaults.standard.set(on, forKey: Key.useMock)
        bridge?.shutDown()
        snapshot = SessionSnapshot()
        makeBridge()
    }

    func connect() { bridge?.perform { $0.connect() } }
    func disconnect() { bridge?.perform { $0.disconnect() } }

    func setNotch(_ on: Bool) {
        notch = on
        UserDefaults.standard.set(on, forKey: Key.notch)
        bridge?.perform { $0.setNotch(on) }
    }

    func setLowerFirst(_ on: Bool) {
        lowerFirst = on
        UserDefaults.standard.set(on, forKey: Key.lowerFirst)
        bridge?.perform { $0.setLowerFirst(on) }
    }

    // MARK: Measurement

    func start() {
        let mode = mode
        bridge?.perform { $0.start(mode) }
    }

    func stop() { bridge?.perform { $0.stop() } }
    func beginSet() { bridge?.perform { $0.beginSet() } }
    func endSet() { bridge?.perform { $0.endSet() } }
    func clearError() { bridge?.perform { $0.clearError() } }

    // MARK: Recordings

    func refreshRecordings() {
        recordings = store.list()
    }

    /// True for the folder the session is writing now.
    func isRecording(_ folder: URL) -> Bool {
        snapshot.recording?.lastPathComponent == folder.lastPathComponent
    }

    /// The label to start from: what the set has, or else the last one saved with this set's
    /// rep count.
    func draftLabel(for set: SetReference) -> SetLabel {
        if let existing = store.load(folder: set.recording)?.meta.sets
            .first(where: { $0.number == set.number })?.label {
            return existing
        }
        let defaults = UserDefaults.standard
        return SetLabel(
            exercise: defaults.string(forKey: Key.exercise) ?? "Leg press",
            load: defaults.object(forKey: Key.load) as? Double,
            loadUnit: LoadUnit(rawValue: defaults.string(forKey: Key.loadUnit) ?? "") ?? .lb,
            reps: set.detectedReps)
    }

    func saveLabel(_ label: SetLabel, for set: SetReference) {
        let defaults = UserDefaults.standard
        defaults.set(label.exercise, forKey: Key.exercise)
        if let load = label.load { defaults.set(load, forKey: Key.load) }
        defaults.set(label.loadUnit.rawValue, forKey: Key.loadUnit)
        bridge?.perform { [weak self] session in
            session.setLabel(label, for: set)
            // The recorder writes on its own queue; give it a moment before reading back.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                MainActor.assumeIsolated { self?.refreshRecordings() }
            }
        }
    }

    func delete(_ folder: URL) {
        guard !isRecording(folder) else { return }
        try? store.delete(folder: folder)
        refreshRecordings()
    }
}
