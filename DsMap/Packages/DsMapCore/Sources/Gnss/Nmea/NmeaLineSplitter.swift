import Foundation

/// 將串流位元組組成完整 NMEA 語句(以 `*` 切分,不驗證校驗和,忠實保留原版行為)。
/// 輸出保留開頭 `$`、不含 `*校驗和`。每條儀器連線一個實例,需持續存活以保留緩衝區。
///
/// 內部以位元組處理:Swift 的 `\r\n` 是單一 Character,直接用 String 索引會與 Kotlin 版偏差。
///
/// 部分接收機(例如 Stonex S599 的 Wi-Fi 9000 埠)在同一串流夾雜 IMU 等二進位資料,
/// 因此每段只取最後一個 `$` 起算的內容,沒有 `$` 的雜訊段直接丟棄。
public final class NmeaLineSplitter {
    private var buffer: [UInt8] = []
    /// 長時間沒有 `*`(純二進位資料)時,緩衝區只保留最後這麼多位元組。
    private static let maxBuffer = 4096

    public init() {}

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
}
