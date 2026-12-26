import Foundation

/// Encoders for writes to the control characteristic.
public enum ControlCommand {
    public static func start(_ mode: MeasureMode) -> Data { Data([Opcode.start.rawValue, mode.rawValue]) }
    public static func stop() -> Data { Data([Opcode.stop.rawValue]) }
    public static func setNotch(_ on: Bool) -> Data { Data([Opcode.setNotch.rawValue, on ? 1 : 0]) }
    public static func setBegin() -> Data { Data([Opcode.setBegin.rawValue]) }
    public static func setEnd() -> Data { Data([Opcode.setEnd.rawValue]) }
    public static func setLowerFirst(_ on: Bool) -> Data {
        Data([Opcode.setLowerFirst.rawValue, on ? 1 : 0])
    }

    public static func modelBegin(length: UInt16) -> Data {
        var b = [Opcode.modelBegin.rawValue]
        b.put16(length)
        return Data(b)
    }

    public static func modelData(offset: UInt16, bytes: Data) -> Data {
        var b = [Opcode.modelData.rawValue]
        b.put16(offset)
        b.append(contentsOf: bytes)
        return Data(b)
    }

    public static func modelCommit() -> Data { Data([Opcode.modelCommit.rawValue]) }

    /// MODEL_BEGIN, the MODEL_DATA chunks and MODEL_COMMIT, each at most `maxWriteLength` bytes.
    /// Returns nil when a write cannot carry at least one byte of data, or the blob is too long.
    public static func modelUpload(blob: Data, maxWriteLength: Int) -> [Data]? {
        let chunk = maxWriteLength - 3
        guard chunk >= 1, !blob.isEmpty, blob.count <= ModelBlob.patchBufferLength else { return nil }
        let bytes = [UInt8](blob)
        var writes = [modelBegin(length: UInt16(bytes.count))]
        for offset in stride(from: 0, to: bytes.count, by: chunk) {
            let end = Swift.min(offset + chunk, bytes.count)
            writes.append(modelData(offset: UInt16(offset), bytes: Data(bytes[offset..<end])))
        }
        writes.append(modelCommit())
        return writes
    }
}

/// CRC-32 (IEEE, as in zlib).
public struct CRC32 {
    private static let table: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    private var state: UInt32 = 0xFFFF_FFFF

    public init() {}

    public mutating func update<S: Sequence>(_ bytes: S) where S.Element == UInt8 {
        var c = state
        for byte in bytes { c = CRC32.table[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8) }
        state = c
    }

    public var value: UInt32 { state ^ 0xFFFF_FFFF }

    public static func checksum<S: Sequence>(_ bytes: S) -> UInt32 where S.Element == UInt8 {
        var crc = CRC32()
        crc.update(bytes)
        return crc.value
    }
}

/// The 288-byte ridge-regression model the patch accepts (`lib/sigproc/fail_model.h`).
public enum ModelBlob {
    public static let length = 8 + 3 * 4 * EMGProtocol.repFeatureCount + 4
    /// Size of the firmware's receive buffer (`BLE_MODEL_BUF_LEN`).
    public static let patchBufferLength = 512

    /// Same bytes as `pack_model` in `tools/emgproto.py`. Returns nil unless there are 23
    /// weights, means and scales.
    public static func pack(version: UInt16, bias: Float, weights: [Float], means: [Float],
                            scales: [Float]) -> Data? {
        let n = EMGProtocol.repFeatureCount
        guard weights.count == n, means.count == n, scales.count == n else { return nil }
        var b: [UInt8] = []
        b.put16(version)
        b.put16(UInt16(n))
        b.putFloat(bias)
        (weights + means + scales).forEach { b.putFloat($0) }
        b.put32(CRC32.checksum(b))
        return Data(b)
    }

    /// The checks the firmware's loader makes.
    public static func isValid(_ data: Data) -> Bool {
        let b = [UInt8](data)
        let n = EMGProtocol.repFeatureCount
        guard b.count == length, b.u16(2) == UInt16(n), b.u16(0) != 0,
              b.u32(length - 4) == CRC32.checksum(b[0..<(length - 4)]),
              b.f32(4).isFinite else { return false }
        for i in 0..<n {
            let weight = b.f32(8 + 4 * i)
            let mean = b.f32(8 + 4 * n + 4 * i)
            let scale = b.f32(8 + 8 * n + 4 * i)
            if !weight.isFinite || !mean.isFinite || !scale.isFinite || !(scale > 0) { return false }
        }
        return true
    }
}
