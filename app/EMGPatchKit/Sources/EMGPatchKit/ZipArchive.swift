import Foundation

/// Writes an uncompressed zip file, for sharing a recording as one file.
public enum ZipArchive {
    public enum ZipError: Error, Equatable {
        case tooLarge
    }

    private static let chunk = 1 << 20
    /// 1980-01-01, the earliest date the format can hold.
    private static let date: UInt16 = 0x0021
    private static let utf8Names: UInt16 = 0x0800

    /// Zips a folder's files (not its subfolders) under the folder's name.
    public static func zip(folder: URL, to destination: URL) throws {
        let files = try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .filter { !$0.hasDirectoryPath }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        try zip(files: files, under: folder.lastPathComponent, to: destination)
    }

    public static func zip(files: [URL], under directory: String, to destination: URL) throws {
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let out = try FileHandle(forWritingTo: destination)
        defer { try? out.close() }
        var central: [UInt8] = []
        var offset: UInt64 = 0

        for file in files {
            let name = [UInt8]("\(directory)/\(file.lastPathComponent)".utf8)
            // First pass for the size and checksum, which go before the data.
            var crc = CRC32()
            var size: UInt64 = 0
            try read(file) { data in
                crc.update(data)
                size += UInt64(data.count)
            }
            guard size < UInt32.max, offset < UInt32.max - UInt32(chunk) else {
                throw ZipError.tooLarge
            }

            var fields: [UInt8] = []   // shared by both headers, from "version needed"
            fields.put16(20)
            fields.put16(utf8Names)
            fields.put16(0)            // stored
            fields.put16(0)            // time
            fields.put16(date)
            fields.put32(crc.value)
            fields.put32(UInt32(size))
            fields.put32(UInt32(size))
            fields.put16(UInt16(name.count))
            fields.put16(0)            // extra length

            var local: [UInt8] = []
            local.put32(0x0403_4B50)
            local += fields
            local += name
            try out.write(contentsOf: Data(local))
            var copied: UInt64 = 0
            try read(file, limit: size) { data in
                try out.write(contentsOf: data)
                copied += UInt64(data.count)
            }
            guard copied == size else { throw CocoaError(.fileReadUnknown) }

            central.put32(0x0201_4B50)
            central.put16(20)          // version made by
            central += fields
            central.put16(0)           // comment length
            central.put16(0)           // disk
            central.put16(0)           // internal attributes
            central.put32(0)           // external attributes
            central.put32(UInt32(offset))
            central += name
            offset += UInt64(local.count) + size
        }

        guard offset + UInt64(central.count) < UInt32.max else { throw ZipError.tooLarge }
        var end: [UInt8] = []
        end.put32(0x0605_4B50)
        end.put16(0)
        end.put16(0)
        end.put16(UInt16(files.count))
        end.put16(UInt16(files.count))
        end.put32(UInt32(central.count))
        end.put32(UInt32(offset))
        end.put16(0)
        try out.write(contentsOf: Data(central + end))
    }

    private static func read(_ url: URL, limit: UInt64 = .max,
                             _ body: (Data) throws -> Void) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var left = limit
        while left > 0 {
            let want = Int(Swift.min(left, UInt64(chunk)))
            guard let data = try handle.read(upToCount: want), !data.isEmpty else { break }
            try body(data)
            left -= UInt64(data.count)
        }
    }
}
