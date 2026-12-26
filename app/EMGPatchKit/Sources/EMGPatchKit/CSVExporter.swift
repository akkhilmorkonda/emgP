import Foundation

/// Converts a recording folder to the CSV files `tools/emg_logger.py` writes, plus
/// `<prefix>_sets.csv` with the set labels.
public enum CSVExporter {
    private final class Output {
        private let handle: FileHandle
        private var text = ""

        init(url: URL, header: [String]) throws {
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            handle = try FileHandle(forWritingTo: url)
            line(header)
        }

        func line(_ fields: [String]) {
            text += fields.joined(separator: ",") + "\r\n"
        }

        func flush(ifOver limit: Int = 0) throws {
            guard text.utf8.count > limit else { return }
            try handle.write(contentsOf: Data(text.utf8))
            text.removeAll(keepingCapacity: true)
        }

        func close() throws {
            try flush()
            try handle.close()
        }
    }

    /// `round(value, places)` then `str()`, as Python writes it.
    static func rounded(_ value: Double, places: Int) -> String {
        var scale = 1.0
        for _ in 0..<places { scale *= 10 }
        let scaled = value * scale
        // Near a tie, only printing the exact binary value rounds the way Python does.
        if abs(abs(scaled - scaled.rounded(.down)) - 0.5) < 1e-6 {
            return Double(String(format: "%.*f", Int32(places), value))!.description
        }
        return (scaled.rounded() / scale).description
    }

    /// Writes into `directory`, which is created, and returns the files written.
    @discardableResult
    public static func export(folder: URL, to directory: URL, prefix: String? = nil) throws -> [URL] {
        let prefix = prefix ?? folder.lastPathComponent
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        var urls: [URL] = []
        func output(_ suffix: String, _ header: [String]) throws -> Output {
            let url = directory.appendingPathComponent("\(prefix)_\(suffix).csv")
            urls.append(url)
            return try Output(url: url, header: header)
        }

        let emg = try output("emg", ["index", "counts", "uV"])
        for block in try RecordingReader.emg(folder: folder) {
            for (i, v) in block.samples.enumerated() {
                emg.line([String(block.firstIndex &+ UInt32(i)), String(v),
                          rounded(Double(v) * EMGProtocol.microvoltsPerCount, places: 3)])
            }
            try emg.flush(ifOver: 1 << 16)
        }
        try emg.close()

        let imu = try output("imu", ["index", "gx_dps", "gy_dps", "gz_dps", "ax_g", "ay_g", "az_g"])
        for block in try RecordingReader.imu(folder: folder) {
            for (i, f) in block.samples.enumerated() {
                imu.line([String(block.firstIndex &+ UInt32(i))]
                    + [f.gx, f.gy, f.gz].map {
                        rounded(Double($0) / EMGProtocol.gyroLSBPerDPS, places: 3)
                    }
                    + [f.ax, f.ay, f.az].map {
                        rounded(Double($0) / EMGProtocol.accelLSBPerG, places: 5)
                    })
            }
            try imu.flush(ifOver: 1 << 16)
        }
        try imu.close()

        let activation = try output("act", ["index", "activation_uV"])
        for row in try RecordingReader.rows(folder: folder, file: RecordingFiles.activation)
        where row.count == 2 {
            activation.line(row)
            try activation.flush(ifOver: 1 << 16)
        }
        try activation.close()

        let reps = try output("reps", ["rep", "reps_left", "confident", "model", "start_frame",
                                       "end_frame"] + EMGProtocol.featureNames)
        for row in try RecordingReader.rows(folder: folder, file: RecordingFiles.reps)
        where row.count == 7 + EMGProtocol.repFeatureCount {
            reps.line(Array(row.dropFirst()))
        }
        try reps.close()

        let timestamps = try output("timestamps", ["stream", "index", "t_us"])
        for record in try RecordingReader.timestamps(folder: folder) {
            timestamps.line([String(record.stream.rawValue), String(record.index),
                             String(record.timeMicros)])
            try timestamps.flush(ifOver: 1 << 16)
        }
        try timestamps.close()

        let sets = try output("sets", [
            "set", "emg_start", "emg_end", "imu_start", "imu_end", "act_start", "act_end",
            "exercise", "load", "load_unit", "reps", "reached_failure", "reps_left_guess",
            "detected_reps", "notes",
        ])
        for set in try RecordingMeta.load(folder: folder).sets {
            let label = set.label
            sets.line([
                String(set.number), text(set.emgStart), text(set.emgEnd), text(set.imuStart),
                text(set.imuEnd), text(set.activationStart), text(set.activationEnd),
                quoted(label?.exercise ?? ""), text(label?.load),
                label.map { $0.loadUnit.rawValue } ?? "", text(label?.reps),
                label.map { $0.reachedFailure ? "1" : "0" } ?? "", text(label?.repsLeftGuess),
                String(set.detectedReps), quoted(label?.notes ?? ""),
            ])
        }
        try sets.close()
        return urls
    }

    private static func text<T: CustomStringConvertible>(_ value: T?) -> String {
        value?.description ?? ""
    }

    private static func quoted(_ field: String) -> String {
        guard field.unicodeScalars.contains(where: { ",\"\r\n".unicodeScalars.contains($0) })
        else { return field }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
