import Foundation

struct ByteError: Error {}

/// Shapefile/DBF 二進位讀取:小端序整數/浮點數,以及 Shapefile record header 用的大端序整數。
/// 越界讀取拋出 `ByteError`(Kotlin 版為 IndexOutOfBounds,由呼叫端吞掉回傳 nil)。
struct ByteCursor {
    private let bytes: [UInt8]
    private(set) var pos = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    var remaining: Int { bytes.count - pos }

    mutating func skip(_ n: Int) { pos += n }

    private mutating func take(_ n: Int) throws -> ArraySlice<UInt8> {
        guard n >= 0, pos >= 0, pos + n <= bytes.count else { throw ByteError() }
        defer { pos += n }
        return bytes[pos..<(pos + n)]
    }

    mutating func readInt32LE() throws -> Int {
        let b = try take(4)
        let v = UInt32(b[b.startIndex]) | UInt32(b[b.startIndex + 1]) << 8 | UInt32(b[b.startIndex + 2]) << 16 | UInt32(b[b.startIndex + 3]) << 24
        return Int(Int32(bitPattern: v))
    }

    mutating func readInt32BE() throws -> Int {
        let b = try take(4)
        let v = UInt32(b[b.startIndex]) << 24 | UInt32(b[b.startIndex + 1]) << 16 | UInt32(b[b.startIndex + 2]) << 8 | UInt32(b[b.startIndex + 3])
        return Int(Int32(bitPattern: v))
    }

    mutating func readInt16LE() throws -> Int {
        let b = try take(2)
        return Int(b[b.startIndex]) | Int(b[b.startIndex + 1]) << 8
    }

    mutating func readUInt8() throws -> Int {
        Int(try take(1).first!)
    }

    mutating func readDoubleLE() throws -> Double {
        let b = try take(8)
        var bits: UInt64 = 0
        for i in (0..<8).reversed() { bits = (bits << 8) | UInt64(b[b.startIndex + i]) }
        return Double(bitPattern: bits)
    }

    mutating func readBytes(_ n: Int) throws -> [UInt8] {
        Array(try take(n))
    }
}

final class ByteWriter {
    private(set) var bytes: [UInt8] = []

    var size: Int { bytes.count }

    @discardableResult func writeInt32LE(_ v: Int) -> Self {
        let u = UInt32(truncatingIfNeeded: v)
        bytes.append(contentsOf: [UInt8(u & 0xFF), UInt8((u >> 8) & 0xFF), UInt8((u >> 16) & 0xFF), UInt8((u >> 24) & 0xFF)])
        return self
    }

    @discardableResult func writeInt32BE(_ v: Int) -> Self {
        let u = UInt32(truncatingIfNeeded: v)
        bytes.append(contentsOf: [UInt8((u >> 24) & 0xFF), UInt8((u >> 16) & 0xFF), UInt8((u >> 8) & 0xFF), UInt8(u & 0xFF)])
        return self
    }

    @discardableResult func writeInt16LE(_ v: Int) -> Self {
        let u = UInt16(truncatingIfNeeded: v)
        bytes.append(contentsOf: [UInt8(u & 0xFF), UInt8(u >> 8)])
        return self
    }

    @discardableResult func writeUInt8(_ v: Int) -> Self {
        bytes.append(UInt8(truncatingIfNeeded: v))
        return self
    }

    @discardableResult func writeDoubleLE(_ v: Double) -> Self {
        let bits = v.bitPattern
        for i in 0..<8 { bytes.append(UInt8((bits >> UInt64(i * 8)) & 0xFF)) }
        return self
    }

    @discardableResult func writeBytes(_ b: [UInt8]) -> Self {
        bytes.append(contentsOf: b)
        return self
    }

    @discardableResult func writePadded(_ text: String, length: Int, padByte: UInt8 = 0) -> Self {
        let raw = Array(text.unicodeScalars.filter { $0.isASCII }.map { UInt8($0.value) })
        let truncated = raw.count > length ? Array(raw[0..<length]) : raw
        bytes.append(contentsOf: truncated)
        bytes.append(contentsOf: [UInt8](repeating: padByte, count: length - truncated.count))
        return self
    }
}
