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
    /// Keep the raw sensor streams, for training the reps-left model.
    private(set) var recordRaw: Bool
    /// The user connected a patch before, so look for it again at launch.
    private(set) var autoConnect: Bool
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
        static let recordRaw = "recordRaw"
        static let autoConnect = "autoConnect"
    }

    init() {
        let defaults = UserDefaults.standard
        #if targetEnvironment(simulator)
        let mockByDefault = true
        #else
        let mockByDefault = false
        #endif
        useMock = Self.demo ? true : defaults.object(forKey: Key.useMock) as? Bool ?? mockByDefault
        notch = defaults.object(forKey: Key.notch) as? Bool ?? true
        lowerFirst = defaults.bool(forKey: Key.lowerFirst)
        let raw = defaults.object(forKey: Key.recordRaw) as? Bool ?? true
        recordRaw = raw
        autoConnect = defaults.bool(forKey: Key.autoConnect)
        documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        mode = raw ? .training : .normal
        makeBridge()
        refreshRecordings()
        if Self.demo {
            runDemo()
        } else if (useMock || autoConnect) && !Self.demoDisconnected {
            bridge?.perform { $0.connect() }
        }
    }

    // MARK: Demo run

    /// Launched with `-uiDemo`, the app records one set from the mock patch by itself. The
    /// cloud build uses this to take screenshots; it is not reachable from the screens.
    static let demo = ProcessInfo.processInfo.arguments.contains("-uiDemo")

    private static func argument(after flag: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let at = arguments.firstIndex(of: flag), at + 1 < arguments.count else {
            return nil
        }
        return arguments[at + 1]
    }

    /// The tab to open on, from `-uiDemoTab <0-1>`.
    static var initialTab: Int { Int(argument(after: "-uiDemoTab") ?? "") ?? 0 }
    /// `-uiDemoSheet device` opens the patch sheet at launch.
    static var demoSheet: String? { argument(after: "-uiDemoSheet") }
    /// `-uiDemoOpenFirst` opens the newest workout in History.
    static let demoOpenFirst = ProcessInfo.processInfo.arguments.contains("-uiDemoOpenFirst")
    /// `-uiDemoDisconnected` shows the app with no patch connected.
    static let demoDisconnected = ProcessInfo.processInfo.arguments.contains("-uiDemoDisconnected")

    private func runDemo() {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            connect()
            try? await Task.sleep(for: .seconds(6))
            start()
            try? await Task.sleep(for: .seconds(4))
            beginSet()
            try? await Task.sleep(for: .seconds(34))
            endSet()
            try? await Task.sleep(for: .seconds(10))
            if let set = labelRequest {
                var label = draftLabel(for: set)
                label.load = 270
                label.reachedFailure = true
                label.repsLeftGuess = 0
                saveLabel(label, for: set)
                labelRequest = nil
            }
            try? await Task.sleep(for: .seconds(14))
            stop()
        }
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
        // Demo mode needs no pairing: it is ready as soon as it is switched on.
        if on { bridge?.perform { $0.connect() } }
    }

    func connect() {
        autoConnect = true
        UserDefaults.standard.set(true, forKey: Key.autoConnect)
        bridge?.perform { $0.connect() }
    }

    func disconnect() {
        autoConnect = false
        UserDefaults.standard.set(false, forKey: Key.autoConnect)
        bridge?.perform { $0.disconnect() }
    }

    func setRecordRaw(_ on: Bool) {
        recordRaw = on
        UserDefaults.standard.set(on, forKey: Key.recordRaw)
        mode = on ? .training : .normal
    }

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

    /// Totals over the last seven days.
    var week: (workouts: Int, sets: Int, reps: Int) {
        let since = Date().addingTimeInterval(-7 * 24 * 3600)
        var totals = (workouts: 0, sets: 0, reps: 0)
        for recording in recordings where recording.meta.startTime >= since {
            let summary = WorkoutSummary(recording.meta)
            guard summary.sets > 0 else { continue }
            totals.workouts += 1
            totals.sets += summary.sets
            totals.reps += summary.reps
        }
        return totals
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
