import EMGPatchKit
import Foundation

/// Owns the patch session and the serial queue that it, its transport and the Bluetooth
/// callbacks all run on. Deliberately not tied to the main actor.
final class SessionBridge: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.akkhilmorkonda.emgpatch.session",
                                      qos: .userInitiated)
    private let session: PatchSession
    private let onSnapshot: @Sendable (SessionSnapshot) -> Void
    /// Touched only on `queue`.
    private var publishScheduled = false
    private var isShutDown = false

    init(useMock: Bool, recordingsDirectory: URL, appVersion: String,
         notch: Bool, lowerFirst: Bool,
         onSnapshot: @escaping @Sendable (SessionSnapshot) -> Void,
         onSetEnded: @escaping @Sendable (SetReference) -> Void,
         onRecordingFinished: @escaping @Sendable (URL) -> Void) {
        let scheduler = QueueScheduler(queue: queue)
        let transport: PatchTransport = useMock
            ? MockPatch(scheduler: scheduler)
            : BLETransport(queue: queue)
        session = PatchSession(transport: transport, scheduler: scheduler,
                               recordingsDirectory: recordingsDirectory, appVersion: appVersion)
        session.notch = notch
        session.lowerFirst = lowerFirst
        self.onSnapshot = onSnapshot
        session.onSetEnded = onSetEnded
        session.onRecordingFinished = onRecordingFinished
        session.onUpdate = { [weak self] in self?.scheduleSnapshot() }
    }

    /// Runs `work` with the session, on its queue.
    func perform(_ work: @escaping @Sendable (PatchSession) -> Void) {
        queue.async { [self] in work(session) }
    }

    /// Stops any measurement and disconnects, after which nothing more is reported.
    func shutDown() {
        queue.async { [self] in
            session.onSetEnded = nil
            session.onRecordingFinished = nil
            session.onUpdate = nil
            isShutDown = true
            session.stop()
            session.disconnect()
        }
    }

    /// Data arrives about a hundred times a second; the screen needs ten.
    private func scheduleSnapshot() {
        guard !publishScheduled else { return }
        publishScheduled = true
        queue.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self else { return }
            self.publishScheduled = false
            if !self.isShutDown { self.onSnapshot(self.session.snapshot()) }
        }
    }
}
