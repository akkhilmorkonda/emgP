import Foundation

/// An append-only file with a memory buffer. Used only on the recorder's IO queue.
private final class BufferedFile {
    private let handle: FileHandle
    private var buffer: [UInt8] = []
    private let limit = 32 * 1024

    init(url: URL, header: [UInt8]) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: Data(header)) else {
            throw CocoaError(.fileWriteUnknown)
        }
        handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        buffer.reserveCapacity(limit + 1024)
    }

    func append<S: Sequence>(_ bytes: S) throws where S.Element == UInt8 {
        buffer.append(contentsOf: bytes)
        if buffer.count >= limit { try flush() }
    }

    func flush() throws {
        guard !buffer.isEmpty else { return }
        try handle.write(contentsOf: Data(buffer))
        buffer.removeAll(keepingCapacity: true)
    }

    func close() throws {
        try flush()
        try handle.close()
    }
}

/// Writes one recording folder.
///
/// Call every method from one thread or serial queue. File writes happen on the recorder's own
/// queue, so no call but `finish` and `discard` waits for the disk.
public final class Recorder {
    public let folder: URL
    /// Changes reach disk on `saveMeta` and `finish`.
    public private(set) var meta: RecordingMeta
    public private(set) var isFinished = false

    private let queue = DispatchQueue(label: "com.akkhilmorkonda.emgpatch.recorder", qos: .utility)
    private let emg: BufferedFile
    private let imu: BufferedFile
    private let timestamps: BufferedFile
    private let activation: BufferedFile
    private let reps: BufferedFile
    private var lastFlush = Date()

    private let errorLock = NSLock()
    private var storedError: Error?
    /// The first write that failed, such as on a full disk.
    public var writeError: Error? {
        errorLock.lock()
        defer { errorLock.unlock() }
        return storedError
    }

    public init(parentDirectory: URL, meta: RecordingMeta) throws {
        self.meta = meta
        let folder = try Recorder.makeFolder(in: parentDirectory, meta: meta)
        self.folder = folder
        func file(_ name: String, _ header: [UInt8]) throws -> BufferedFile {
            try BufferedFile(url: folder.appendingPathComponent(name), header: header)
        }
        emg = try file(RecordingFiles.emg,
                       RecordingFiles.fileHeader(magic: RecordingFiles.emgMagic, recordLength: 3))
        imu = try file(RecordingFiles.imu,
                       RecordingFiles.fileHeader(magic: RecordingFiles.imuMagic, recordLength: 12))
        timestamps = try file(RecordingFiles.timestamps, RecordingFiles.fileHeader(
            magic: RecordingFiles.timestampMagic,
            recordLength: RecordingFiles.timestampRecordLength))
        activation = try file(RecordingFiles.activation, Array(RecordingFiles.activationHeader.utf8))
        reps = try file(RecordingFiles.reps, Array(RecordingFiles.repsHeader.utf8))
        try meta.save(folder: folder)
    }

    private static func makeFolder(in parent: URL, meta: RecordingMeta) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let base = "\(formatter.string(from: meta.startTime))_\(meta.mode.name)"
        let manager = FileManager.default
        try manager.createDirectory(at: parent, withIntermediateDirectories: true)
        var url = parent.appendingPathComponent(base, isDirectory: true)
        var suffix = 2
        while manager.fileExists(atPath: url.path) {
            url = parent.appendingPathComponent("\(base)_\(suffix)", isDirectory: true)
            suffix += 1
        }
        try manager.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private func perform(_ work: @escaping () throws -> Void) {
        queue.async { [self] in
            do { try work() } catch { note(error) }
        }
    }

    private func note(_ error: Error) {
        errorLock.lock()
        defer { errorLock.unlock() }
        if storedError == nil { storedError = error }
    }

    /// `set` is the number of the set a rep result belongs to, if any.
    public func append(_ packet: DataPacket, set: Int? = nil) {
        guard !isFinished else { return }
        perform { [self] in try write(packet, set: set) }
        if Date().timeIntervalSince(lastFlush) >= 1 { flush() }
    }

    /// Runs on the IO queue.
    private func write(_ packet: DataPacket, set: Int?) throws {
        let header = packet.header
        if let index = header.timestampIndex {
            var b: [UInt8] = [header.stream.rawValue, header.flags.rawValue]
            b.put16(0)
            b.put32(index)
            b.put32(header.timeMicros)
            try timestamps.append(b)
        }
        func block(_ count: Int) -> [UInt8] {
            var b: [UInt8] = []
            b.put32(header.firstIndex)
            b.put16(UInt16(count))
            b.put16(UInt16(header.flags.rawValue))
            return b
        }
        switch packet.payload {
        case .emg(let samples):
            var b = block(samples.count)
            samples.forEach { b.put24($0) }
            try emg.append(b)
        case .imu(let frames):
            var b = block(frames.count)
            for frame in frames {
                for value in [frame.gx, frame.gy, frame.gz, frame.ax, frame.ay, frame.az] {
                    b.put16(UInt16(bitPattern: value))
                }
            }
            try imu.append(b)
        case .activation(let values):
            var rows = ""
            for (i, value) in values.enumerated() {
                rows += "\(header.firstIndex &+ UInt32(i)),\(value)\r\n"
            }
            try activation.append(rows.utf8)
        case .rep(let rep):
            var fields = [
                set.map(String.init) ?? "",
                String(rep.repNumber),
                rep.repsLeft.map { $0.description } ?? "",
                rep.confident ? "1" : "0",
                String(rep.modelVersion),
                String(rep.startFrame),
                String(rep.endFrame),
            ]
            for i in 0..<EMGProtocol.repFeatureCount {
                fields.append(i < rep.features.count ? Double(rep.features[i]).description : "")
            }
            try reps.append((fields.joined(separator: ",") + "\r\n").utf8)
        }
    }

    /// Pushes buffered data to disk without waiting.
    public func flush() {
        guard !isFinished else { return }
        lastFlush = Date()
        perform { [self] in
            for file in [emg, imu, timestamps, activation, reps] { try file.flush() }
        }
    }

    // MARK: Sets and summary

    /// Returns the new set's number, from 1.
    @discardableResult
    public func beginSet(_ marks: SetMarks) -> Int {
        let number = (meta.sets.last?.number ?? 0) + 1
        meta.sets.append(RecordedSet(number: number, start: marks))
        saveMeta()
        return number
    }

    private func updateSet(_ number: Int, _ change: (inout RecordedSet) -> Void) {
        guard let i = meta.sets.firstIndex(where: { $0.number == number }) else { return }
        change(&meta.sets[i])
        saveMeta()
    }

    public func endSet(_ number: Int, marks: SetMarks) {
        updateSet(number) { $0.close(marks) }
    }

    public func noteRep(_ repNumber: Int, set number: Int) {
        guard let i = meta.sets.firstIndex(where: { $0.number == number }) else { return }
        meta.sets[i].detectedReps = max(meta.sets[i].detectedReps, repNumber)
    }

    public func setLabel(_ label: SetLabel, set number: Int) {
        updateSet(number) { $0.label = label }
    }

    public func updateSummary(_ statistics: StreamStatistics, status: PatchStatus?) {
        meta.streams = StreamSummary(statistics)
        meta.emgRateHz = statistics.emgRateHz
        meta.imuRateHz = statistics.imuRateHz
        if let status, status.state.isMeasuring {
            meta.patchDroppedPackets = Int(status.txDropped)
            meta.modelVersion = Int(status.modelVersion)
        }
    }

    public func saveMeta() {
        let snapshot = meta
        let folder = folder
        if isFinished {
            queue.sync {
                do { try snapshot.save(folder: folder) } catch { note(error) }
            }
        } else {
            perform { try snapshot.save(folder: folder) }
        }
    }

    /// Writes everything out and closes the files. Returns when they are on disk.
    public func finish(endTime: Date = Date(), stopReason: String? = nil) {
        guard !isFinished else { return }
        isFinished = true
        meta.endTime = endTime
        meta.stopReason = stopReason
        meta.complete = true
        queue.sync {
            for file in [emg, imu, timestamps, activation, reps] {
                do { try file.close() } catch { note(error) }
            }
        }
        saveMeta()
    }

    /// Closes and deletes the folder, for a measurement that never started.
    public func discard() {
        finish()
        try? FileManager.default.removeItem(at: folder)
    }
}
