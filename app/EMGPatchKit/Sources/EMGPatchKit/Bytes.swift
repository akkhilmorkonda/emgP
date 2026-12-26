import Foundation

/// Little-endian reads and writes on byte arrays.
extension Array where Element == UInt8 {
    func u16(_ offset: Int) -> UInt16 {
        UInt16(self[offset]) | UInt16(self[offset + 1]) << 8
    }

    func i16(_ offset: Int) -> Int16 { Int16(bitPattern: u16(offset)) }

    func u32(_ offset: Int) -> UInt32 {
        UInt32(u16(offset)) | UInt32(u16(offset + 2)) << 16
    }

    /// Signed 24-bit value.
    func i24(_ offset: Int) -> Int32 {
        let raw = UInt32(self[offset]) | UInt32(self[offset + 1]) << 8 | UInt32(self[offset + 2]) << 16
        return Int32(bitPattern: raw << 8) >> 8
    }

    func f32(_ offset: Int) -> Float { Float(bitPattern: u32(offset)) }

    mutating func put8(_ value: UInt8) { append(value) }

    mutating func put16(_ value: UInt16) {
        append(UInt8(truncatingIfNeeded: value))
        append(UInt8(truncatingIfNeeded: value >> 8))
    }

    mutating func put24(_ value: Int32) {
        let raw = UInt32(bitPattern: value)
        append(UInt8(truncatingIfNeeded: raw))
        append(UInt8(truncatingIfNeeded: raw >> 8))
        append(UInt8(truncatingIfNeeded: raw >> 16))
    }

    mutating func put32(_ value: UInt32) {
        put16(UInt16(truncatingIfNeeded: value))
        put16(UInt16(truncatingIfNeeded: value >> 16))
    }

    mutating func putFloat(_ value: Float) { put32(value.bitPattern) }
}
