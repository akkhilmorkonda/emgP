import Foundation

/// Samples with consecutive indices, as one packet carried them.
public struct SampleBlock<Sample: Equatable & Sendable>: Equatable, Sendable {
    public var firstIndex: UInt32
    public var flags: HeaderFlags
    public var samples: [Sample]
}

public struct TimestampRecord: Equatable, Sendable {
    public var stream: StreamID
    public var flags: HeaderFlags
    public var index: UInt32
    public var timeMicros: UInt32
}

/// Reads a recording's binary files. A record cut off by a crash is ignored.
public enum RecordingReader {
    public enum ReadError: Error, Equatable {
        case badHeader(String)
    }

    private static func body(_ folder: URL, _ name: String, magic: String) throws -> [UInt8] {
        let bytes = [UInt8](try Data(contentsOf: folder.appendingPathComponent(name)))
        let header = RecordingFiles.fileHeaderLength
        guard bytes.count >= header, Array(bytes[0..<4]) == [UInt8](magic.utf8),
              bytes.u16(4) == 1 else {
            throw ReadError.badHeader(name)
        }
        return Array(bytes[header...])
    }

    private static func blocks<Sample>(
        _ bytes: [UInt8], sampleLength: Int, _ read: (Int) -> Sample
    ) -> [SampleBlock<Sample>] {
        var out: [SampleBlock<Sample>] = []
        var offset = 0
        while offset + RecordingFiles.blockHeaderLength <= bytes.count {
            let count = Int(bytes.u16(offset + 4))
            let start = offset + RecordingFiles.blockHeaderLength
            guard start + count * sampleLength <= bytes.count else { break }
            out.append(SampleBlock(
                firstIndex: bytes.u32(offset),
                flags: HeaderFlags(rawValue: UInt8(truncatingIfNeeded: bytes.u16(offset + 6))),
                samples: (0..<count).map { read(start + $0 * sampleLength) }))
            offset = start + count * sampleLength
        }
        return out
    }

    public static func emg(folder: URL) throws -> [SampleBlock<Int32>] {
        let b = try body(folder, RecordingFiles.emg, magic: RecordingFiles.emgMagic)
        return blocks(b, sampleLength: 3) { b.i24($0) }
    }

    public static func imu(folder: URL) throws -> [SampleBlock<IMUFrame>] {
        let b = try body(folder, RecordingFiles.imu, magic: RecordingFiles.imuMagic)
        return blocks(b, sampleLength: 12) { o in
            IMUFrame(gx: b.i16(o), gy: b.i16(o + 2), gz: b.i16(o + 4),
                     ax: b.i16(o + 6), ay: b.i16(o + 8), az: b.i16(o + 10))
        }
    }

    public static func timestamps(folder: URL) throws -> [TimestampRecord] {
        let b = try body(folder, RecordingFiles.timestamps, magic: RecordingFiles.timestampMagic)
        let length = RecordingFiles.timestampRecordLength
        return stride(from: 0, to: b.count - b.count % length, by: length).compactMap { o in
            StreamID(rawValue: b[o]).map {
                TimestampRecord(stream: $0, flags: HeaderFlags(rawValue: b[o + 1]),
                                index: b.u32(o + 4), timeMicros: b.u32(o + 8))
            }
        }
    }

    /// Rows of a CSV file without its header, split at commas.
    public static func rows(folder: URL, file: String) throws -> [[String]] {
        let text = try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
        return text.components(separatedBy: "\r\n").dropFirst().filter { !$0.isEmpty }
            .map { $0.components(separatedBy: ",") }
    }
}
