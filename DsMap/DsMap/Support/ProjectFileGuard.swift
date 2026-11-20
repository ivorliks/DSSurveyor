import Foundation

/// 讀取項目資料檔(測量點、控制點、手繪圖形、測量圖層)。
///
/// 檔案不存在回傳 nil;**檔案在但解碼失敗**時,先把原檔改名為 `<檔名>.corrupt-<時間>` 保留再回傳 nil。
/// 否則畫面會顯示空清單,使用者一記新點,存檔就把整個原檔蓋掉。
enum ProjectFileGuard {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var pending: [String] = []

    static func decode<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            quarantine(url, error: error)
            return nil
        }
    }

    /// 取出(並清空)尚未告知使用者的備份檔名。
    static func takeQuarantined() -> [String] {
        lock.withLock { defer { pending = [] }; return pending }
    }

    private static func quarantine(_ url: URL, error: Error) {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let backup = url.deletingLastPathComponent()
            .appendingPathComponent("\(url.lastPathComponent).corrupt-\(f.string(from: Date()))")
        do {
            try FileManager.default.moveItem(at: url, to: backup)
            dlog("FILE", "\(url.lastPathComponent) 無法讀取(\(error)),已備份為 \(backup.lastPathComponent)")
            lock.withLock { pending.append(backup.lastPathComponent) }
        } catch {
            dlog("FILE", "\(url.lastPathComponent) 無法讀取,備份也失敗:\(error)")
        }
    }
}
