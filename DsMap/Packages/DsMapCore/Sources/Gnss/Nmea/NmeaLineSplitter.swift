import Foundation

/// 將串流位元組組成完整 NMEA 語句(以 `*` 切分)。輸出保留開頭 `$`、不含 `*校驗和`。
/// 每條儀器連線一個實例,需持續存活以保留緩衝區。
///
/// 預設驗證 XOR 校驗和,不符就丟棄:BLE 漏封包、二進位資料夾雜或重連時新舊資料接在一起,
/// 都可能拼出欄位錯位、但仍「看起來合理」的 GGA(原版不驗證)。
///
/// 內部以位元組處理:Swift 的 `\r\n` 是單一 Character,直接用 String 索引會與 Kotlin 版偏差。
///
/// 部分接收機(例如 Stonex S599 的 Wi-Fi 9000 埠)在同一串流夾雜 IMU 等二進位資料,
/// 因此每段只取最後一個 `$` 起算的內容,沒有 `$` 的雜訊段直接丟棄。
public final class NmeaLineSplitter {
    private var buffer: [UInt8] = []
    /// 長時間沒有 `*`(純二進位資料)時,緩衝區只保留最後這麼多位元組。
    private static let maxBuffer = 4096

    private let validatesChecksum: Bool
    /// 校驗和不符而丟棄的語句數(診斷用)。
    public private(set) var droppedCount = 0

    public init(validatesChecksum: Bool = true) {
        self.validatesChecksum = validatesChecksum
    }

    public func append(_ chunk: String) -> [String] {
        append(bytes: Array(chunk.utf8))
    }

    public func append(_ data: Data) -> [String] {
        append(bytes: Array(data))
    }

    private func append(bytes: [UInt8]) -> [String] {
        buffer.append(contentsOf: bytes)
        var lines: [String] = []
        let star = UInt8(ascii: "*")
        while true {
            guard buffer.count > 2,
                  let idx = buffer[2...].firstIndex(of: star),
                  buffer.count > idx + 4 else { break }
            if let start = buffer[0..<idx].lastIndex(of: UInt8(ascii: "$")) {
                guard !validatesChecksum || Self.checksumMatches(buffer, start: start, star: idx) else {
                    droppedCount += 1
                    buffer.removeSubrange(0..<(idx + 3))
                    continue
                }
                let line = String(decoding: buffer[start..<idx], as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                lines.append(line)
            }
            buffer.removeSubrange(0..<(idx + 3))
        }
        if buffer.count > Self.maxBuffer {
            buffer.removeFirst(buffer.count - Self.maxBuffer)
        }
        return lines
    }

    public func reset() {
        buffer.removeAll()
    }

    /// `$` 與 `*` 之間所有位元組的 XOR,與 `*` 後兩位 16 進位(大小寫皆可)比對。
    static func checksumMatches(_ b: [UInt8], start: Int, star: Int) -> Bool {
        guard let hi = hex(b[star + 1]), let lo = hex(b[star + 2]) else { return false }
        var x: UInt8 = 0
        for i in (start + 1)..<star { x ^= b[i] }
        return x == hi << 4 | lo
    }

    private static func hex(_ c: UInt8) -> UInt8? {
        switch c {
        case 0x30...0x39: return c - 0x30
        case 0x41...0x46: return c - 0x41 + 10
        case 0x61...0x66: return c - 0x61 + 10
        default: return nil
        }
    }
}
