import Foundation

extension String.Encoding {
    /// Big5(臺灣圖資常見編碼)。
    public static let big5 = String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.big5.rawValue))
    )
}

enum TextCodec {
    /// 寬容解碼:整段失敗時逐步捨棄尾端可能被截斷的多位元組字元,仍失敗則僅保留 ASCII
    /// (對應 Java `String(bytes, charset)` 遇到非法序列以替代字元取代、不中斷整份讀取的行為)。
    static func decode<S: Sequence>(_ bytes: S, _ encoding: String.Encoding) -> String where S.Element == UInt8 {
        let array = Array(bytes)
        if encoding == .utf8 { return String(decoding: array, as: UTF8.self) }
        if let s = String(bytes: array, encoding: encoding) { return s }
        for drop in 1...2 where array.count > drop {
            if let s = String(bytes: array.dropLast(drop), encoding: encoding) { return s }
        }
        return String(decoding: array.filter { $0 < 0x80 }, as: UTF8.self)
    }

    static func encode(_ text: String, _ encoding: String.Encoding) -> [UInt8] {
        Array(text.data(using: encoding, allowLossyConversion: true) ?? Data())
    }
}

/// 逐行讀取(以 0x0A 切行,去掉行尾 0x0D)。UTF-8 與 Big5 的多位元組字元不含 0x0A,可安全逐行解碼。
/// 逐行解碼避免把數十萬行的大檔一次材化成字串陣列(全臺村里界 .mif 41 萬行)。
struct LineSequence: Sequence, IteratorProtocol {
    private let data: [UInt8]
    private let encoding: String.Encoding
    private var pos = 0

    init(_ data: Data, encoding: String.Encoding) {
        self.data = Array(data)
        self.encoding = encoding
        // 略過 UTF-8 BOM
        if encoding == .utf8, self.data.starts(with: [0xEF, 0xBB, 0xBF]) { pos = 3 }
    }

    mutating func next() -> String? {
        guard pos < data.count else { return nil }
        var end = pos
        while end < data.count && data[end] != 0x0A { end += 1 }
        var lineEnd = end
        if lineEnd > pos && data[lineEnd - 1] == 0x0D { lineEnd -= 1 }
        let line = TextCodec.decode(data[pos..<lineEnd], encoding)
        pos = end + 1
        return line
    }
}

func readLines(_ url: URL, encoding: String.Encoding) throws -> [String] {
    Array(LineSequence(try Data(contentsOf: url), encoding: encoding))
}

/// 固定寬度欄位擷取:以字元位置取子字串,越界時夾在範圍內(不拋例外)。
struct FixedText {
    private let chars: [Character]
    init(_ s: String) { chars = Array(s) }
    var count: Int { chars.count }
    subscript(_ i: Int) -> Character? { chars.indices.contains(i) ? chars[i] : nil }
    func sub(_ from: Int, _ to: Int) -> String {
        let a = max(0, min(from, chars.count))
        let b = max(a, min(to, chars.count))
        return String(chars[a..<b])
    }
    func trimmed(_ from: Int, _ to: Int) -> String {
        sub(from, to).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// 副檔名大小寫不一定(.coa/.COA),兩種都嘗試(真實圖資常見全大寫)。
func siblingFile(_ dir: URL, _ base: String, _ ext: String) -> URL? {
    [ext, ext.uppercased()]
        .map { dir.appendingPathComponent("\(base).\($0)") }
        .first { FileManager.default.fileExists(atPath: $0.path) }
}
