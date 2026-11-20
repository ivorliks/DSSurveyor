import Foundation

public struct DbfField: Equatable, Sendable {
    public var name: String
    public var type: Character
    public var length: Int
    public var decimalCount: Int

    public init(name: String, type: Character, length: Int, decimalCount: Int = 0) {
        self.name = name
        self.type = type
        self.length = length
        self.decimalCount = decimalCount
    }
}

public struct DbfTable: Equatable, Sendable {
    public var fields: [DbfField]
    public var records: [[String]]

    public init(fields: [DbfField], records: [[String]]) {
        self.fields = fields
        self.records = records
    }
}

/// DBF(dBase III)屬性表讀寫。所有欄位型別一律保留原始字串(僅去頭尾空白),不做數值轉換,
/// 避免 Date/Logical 欄位造成整份讀取失敗。編碼可指定(臺灣圖資常見 Big5)。
public enum DbfIo {

    /// - charset: 指定編碼;nil 時自動偵測(先看同名 `.cpg`,再判斷位元組是否為合法 UTF-8,否則視為 Big5)。
    public static func read(_ url: URL, charset: String.Encoding? = .utf8) -> DbfTable? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let bytes = Array(data)
        let resolved = charset ?? cpgEncoding(beside: url) ?? detectEncoding(bytes)
        return try? parse(bytes, resolved)
    }

    /// 無編碼宣告時的判斷:資料區(不含檔頭)全是合法 UTF-8(含純 ASCII)就用 UTF-8,否則用臺灣圖資常見的 Big5。
    /// 只看資料區:檔頭是二進位(欄位長度等),本身就不是合法 UTF-8。
    static func detectEncoding(_ bytes: [UInt8]) -> String.Encoding {
        guard bytes.count > 10 else { return .utf8 }
        let headerSize = Int(bytes[8]) | Int(bytes[9]) << 8
        guard headerSize < bytes.count else { return .utf8 }
        return String(data: Data(bytes[headerSize...]), encoding: .utf8) != nil ? .utf8 : .big5
    }

    /// 讀 shapefile 慣例的 `.cpg` 側車檔(內容如 "UTF-8"、"BIG5"、"950")。
    static func cpgEncoding(beside url: URL) -> String.Encoding? {
        let cpg = url.deletingPathExtension().appendingPathExtension("cpg")
        guard let text = try? String(contentsOf: cpg, encoding: .utf8) else { return nil }
        let v = text.trimmed.uppercased()
        if v.contains("UTF") { return .utf8 }
        if v.contains("BIG5") || v == "950" || v.contains("CP950") { return .big5 }
        if v.contains("1252") || v.contains("ISO-8859-1") || v.contains("LATIN") { return .isoLatin1 }
        return nil
    }

    static func parse(_ bytes: [UInt8], _ charset: String.Encoding) throws -> DbfTable {
        var c = ByteCursor(bytes)
        c.skip(4) // version(1) + last update(3)
        let numRecords = try c.readInt32LE()
        let headerSize = try c.readInt16LE()
        c.skip(2) // record size,不信任此值
        c.skip(17)
        c.skip(1)
        c.skip(2)

        let fieldCount = max(0, (headerSize - 33) / 32)
        var fields: [DbfField] = []
        for _ in 0..<fieldCount {
            let raw = TextCodec.decode(try c.readBytes(11), charset)
            let name = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \u{0}"))
            let type = Character(UnicodeScalar(UInt8(try c.readUInt8())))
            c.skip(4)
            let length = try c.readUInt8()
            let decimalCount = try c.readUInt8()
            c.skip(14)
            fields.append(DbfField(name: name, type: type, length: length, decimalCount: decimalCount))
        }
        c.skip(1) // header terminator 0x0D

        var records: [[String]] = []
        for _ in 0..<max(0, numRecords) {
            c.skip(1) // deletion flag
            var row: [String] = []
            for f in fields {
                row.append(TextCodec.decode(try c.readBytes(f.length), charset).trimmed)
            }
            records.append(row)
        }
        return DbfTable(fields: fields, records: records)
    }

    public static func write(_ url: URL, _ table: DbfTable, charset: String.Encoding = .utf8) throws {
        try Data(build(table.fields, table.records, charset)).write(to: url)
    }

    static func build(_ fields: [DbfField], _ records: [[String]], _ charset: String.Encoding) -> [UInt8] {
        let headerSize = 32 + fields.count * 32 + 1
        let recordSize = 1 + fields.reduce(0) { $0 + $1.length }
        let w = ByteWriter()

        w.writeUInt8(0x03) // dBase III, 無 memo
        let now = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: Date())
        w.writeUInt8((now.year ?? 2000) % 100)
        w.writeUInt8(now.month ?? 1)
        w.writeUInt8(now.day ?? 1)
        w.writeInt32LE(records.count)
        w.writeInt16LE(headerSize)
        w.writeInt16LE(recordSize)
        for _ in 0..<17 { w.writeUInt8(0) }
        w.writeUInt8(0)
        w.writeInt16LE(0)

        for f in fields {
            w.writePadded(f.name, length: 11)
            w.writeUInt8(Int(f.type.asciiValue ?? 0x43))
            w.writeInt32LE(0)
            w.writeUInt8(f.length)
            w.writeUInt8(f.decimalCount)
            for _ in 0..<14 { w.writeUInt8(0) }
        }
        w.writeUInt8(0x0D)

        for record in records {
            w.writeUInt8(0x20)
            for (i, f) in fields.enumerated() {
                let raw = TextCodec.encode(i < record.count ? record[i] : "", charset)
                if raw.count >= f.length {
                    w.writeBytes(Array(raw[0..<f.length]))
                } else {
                    w.writeBytes(raw + [UInt8](repeating: 0x20, count: f.length - raw.count))
                }
            }
        }
        w.writeUInt8(0x1A)
        return w.bytes
    }
}
