import Compression
import Foundation

public enum ZipError: Error, Equatable {
    case notAZip
    case corrupt(String)
    case unsupportedMethod(Int)
}

/// 最小 zip 讀寫:測量匯出(CSV + 相片、SHP/KML 打包)與匯入用。
/// 寫出採 STORE(不壓縮,JPEG/CSV 本來就壓縮效益有限,且最相容);讀取支援 STORE 與 DEFLATE。
/// 解壓具 zip-slip 防護:條目名稱逃出目標資料夾者一律略過。
public enum ZipArchive {
    public struct Entry: Equatable {
        public var name: String
        public var data: Data
        public init(name: String, data: Data) {
            self.name = name
            self.data = data
        }
    }

    public static func isZip(_ data: Data) -> Bool {
        data.count >= 4 && data.prefix(4).elementsEqual([0x50, 0x4B, 0x03, 0x04])
    }

    // MARK: - 寫出

    public static func create(_ entries: [Entry]) -> Data {
        var out = Data()
        var central = Data()
        let (dosTime, dosDate) = dosDateTime(Date())

        for e in entries {
            let name = Data(e.name.utf8)
            let crc = crc32(e.data)
            let offset = out.count

            out.appendLE32(0x04034B50)
            out.appendLE16(20)            // version needed
            out.appendLE16(0x0800)        // flags: UTF-8 names
            out.appendLE16(0)             // method: store
            out.appendLE16(dosTime); out.appendLE16(dosDate)
            out.appendLE32(crc)
            out.appendLE32(UInt32(e.data.count)); out.appendLE32(UInt32(e.data.count))
            out.appendLE16(UInt16(name.count)); out.appendLE16(0)
            out.append(name); out.append(e.data)

            central.appendLE32(0x02014B50)
            central.appendLE16(20); central.appendLE16(20)
            central.appendLE16(0x0800); central.appendLE16(0)
            central.appendLE16(dosTime); central.appendLE16(dosDate)
            central.appendLE32(crc)
            central.appendLE32(UInt32(e.data.count)); central.appendLE32(UInt32(e.data.count))
            central.appendLE16(UInt16(name.count)); central.appendLE16(0); central.appendLE16(0)
            central.appendLE16(0); central.appendLE16(0)   // disk start, internal attrs
            central.appendLE32(0)                          // external attrs
            central.appendLE32(UInt32(offset))
            central.append(name)
        }

        let cdOffset = out.count
        out.append(central)
        out.appendLE32(0x06054B50)
        out.appendLE16(0); out.appendLE16(0)
        out.appendLE16(UInt16(entries.count)); out.appendLE16(UInt16(entries.count))
        out.appendLE32(UInt32(central.count)); out.appendLE32(UInt32(cdOffset))
        out.appendLE16(0)
        return out
    }

    // MARK: - 讀取

    /// 讀出所有檔案條目(略過資料夾與不安全的路徑)。
    public static func entries(from zip: Data) throws -> [Entry] {
        let bytes = [UInt8](zip)
        guard isZip(zip) || bytes.count >= 22 else { throw ZipError.notAZip }

        // 由尾端找 End of Central Directory。
        var eocd = -1
        var i = bytes.count - 22
        while i >= max(0, bytes.count - 22 - 65_535) {
            if le32(bytes, i) == 0x06054B50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipError.notAZip }
        let count = Int(le16(bytes, eocd + 10))
        var p = Int(le32(bytes, eocd + 16))

        var result: [Entry] = []
        for _ in 0..<count {
            guard p + 46 <= bytes.count, le32(bytes, p) == 0x02014B50 else { throw ZipError.corrupt("central directory") }
            let method = Int(le16(bytes, p + 10))
            let compSize = Int(le32(bytes, p + 20))
            let uncompSize = Int(le32(bytes, p + 24))
            let nameLen = Int(le16(bytes, p + 28)), extraLen = Int(le16(bytes, p + 30)), commentLen = Int(le16(bytes, p + 32))
            let localOffset = Int(le32(bytes, p + 42))
            guard p + 46 + nameLen <= bytes.count else { throw ZipError.corrupt("name") }
            let name = String(decoding: bytes[(p + 46)..<(p + 46 + nameLen)], as: UTF8.self)
            p += 46 + nameLen + extraLen + commentLen

            if name.hasSuffix("/") { continue }
            guard localOffset + 30 <= bytes.count, le32(bytes, localOffset) == 0x04034B50 else { throw ZipError.corrupt("local header") }
            let dataStart = localOffset + 30 + Int(le16(bytes, localOffset + 26)) + Int(le16(bytes, localOffset + 28))
            guard dataStart + compSize <= bytes.count else { throw ZipError.corrupt("data") }
            let comp = bytes[dataStart..<(dataStart + compSize)]

            switch method {
            case 0:
                result.append(Entry(name: name, data: Data(comp)))
            case 8:
                var dst = [UInt8](repeating: 0, count: max(uncompSize, 1))
                let n = comp.withUnsafeBufferPointer { src in
                    compression_decode_buffer(&dst, dst.count, src.baseAddress!, src.count, nil, COMPRESSION_ZLIB)
                }
                guard n == uncompSize else { throw ZipError.corrupt("inflate \(name)") }
                result.append(Entry(name: name, data: Data(dst.prefix(n))))
            default:
                throw ZipError.unsupportedMethod(method)
            }
        }
        return result
    }

    /// 解壓到 `directory`,回傳實際寫出的檔案。條目名稱若會逃出 `directory`(zip-slip)則略過。
    @discardableResult
    public static func extract(_ zip: Data, to directory: URL) throws -> [URL] {
        let base = directory.standardizedFileURL.path
        var written: [URL] = []
        for entry in try entries(from: zip) {
            guard !entry.name.hasPrefix("/") else { continue }
            let target = directory.appendingPathComponent(entry.name).standardizedFileURL
            guard target.path.hasPrefix(base + "/") else { continue }
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try entry.data.write(to: target)
            written.append(target)
        }
        return written
    }

    // MARK: - helpers

    private static func le16(_ b: [UInt8], _ o: Int) -> UInt16 {
        let lo = UInt16(b[o]), hi = UInt16(b[o + 1])
        return lo | (hi << 8)
    }

    private static func le32(_ b: [UInt8], _ o: Int) -> UInt32 {
        let b0 = UInt32(b[o]), b1 = UInt32(b[o + 1]), b2 = UInt32(b[o + 2]), b3 = UInt32(b[o + 3])
        return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
    }

    private static func dosDateTime(_ date: Date) -> (UInt16, UInt16) {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let hour: Int = c.hour ?? 0, minute: Int = c.minute ?? 0, second: Int = c.second ?? 0
        let year: Int = max((c.year ?? 1980) - 1980, 0), month: Int = c.month ?? 1, day: Int = c.day ?? 1
        let time: Int = (hour << 11) | (minute << 5) | (second / 2)
        let date: Int = (year << 9) | (month << 5) | day
        return (UInt16(time), UInt16(date))
    }

    private static let crcTable: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFFFFFF
        for b in data { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFFFFFF
    }
}

private extension Data {
    mutating func appendLE16(_ v: UInt16) { append(contentsOf: [UInt8(v & 0xFF), UInt8(v >> 8)]) }
    mutating func appendLE32(_ v: UInt32) {
        append(contentsOf: [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8(v >> 24)])
    }
}
