import Foundation
import Observation

/// 項目資料檔的存檔狀態。
///
/// 各資料庫都在背景佇列寫檔;寫不進去(最常見是儲存空間不足)時,畫面上的資料看起來還在,
/// 實際檔案卻是舊的,App 一關就遺失。所以寫檔一律經過 `write`:失敗記下來,主畫面常駐顯示警告,
/// 直到同一個檔案下次寫入成功。
@MainActor
@Observable
final class SaveHealth {
    static let shared = SaveHealth()

    /// 目前寫不進去的檔案(「項目資料夾/檔名」)→ 原因。
    private(set) var failures: [String: String] = [:]

    /// 警告列文字;沒有失敗時為 nil。
    var message: String? {
        guard !failures.isEmpty else { return nil }
        let files = failures.keys.sorted().joined(separator: "、")
        let reasons = Set(failures.values).sorted().joined(separator: "、")
        return String(localized: "資料存檔失敗(\(reasons)):\(files)。畫面上的資料尚未存進檔案,請先釋放儲存空間再按重試。")
    }

    /// 編碼後原子寫入,並回報結果。可在任意執行緒呼叫。
    @discardableResult
    nonisolated static func write<T: Encodable>(_ value: T, to url: URL, encoder: JSONEncoder = JSONEncoder()) -> Bool {
        do {
            let data = try encoder.encode(value)
            return write(data, to: url)
        } catch {
            report(url, error: error)
            return false
        }
    }

    /// 原子寫入,並回報結果。可在任意執行緒呼叫。
    @discardableResult
    nonisolated static func write(_ data: Data, to url: URL) -> Bool {
        do {
            try data.write(to: url, options: .atomic)
            report(url, error: nil)
            return true
        } catch {
            report(url, error: error)
            return false
        }
    }

    /// 結果依呼叫順序送到主執行緒(同一檔案先失敗後成功時,最後狀態是成功)。
    nonisolated static func report(_ url: URL, error: Error?) {
        let key = "\(url.deletingLastPathComponent().lastPathComponent)/\(url.lastPathComponent)"
        let reason = error.map(describe)
        if let error { dlog("FILE", "寫入 \(key) 失敗:\(error)") }
        DispatchQueue.main.async {
            MainActor.assumeIsolated { shared.update(key, reason: reason) }
        }
    }

    func update(_ key: String, reason: String?) {
        if let reason {
            failures[key] = reason
        } else if failures[key] != nil {
            failures[key] = nil
        }
    }

    nonisolated static func describe(_ error: Error) -> String {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain, ns.code == NSFileWriteOutOfSpaceError { return String(localized: "儲存空間不足") }
        if ns.domain == NSPOSIXErrorDomain, ns.code == Int(ENOSPC) { return String(localized: "儲存空間不足") }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError,
           underlying.domain == NSPOSIXErrorDomain, underlying.code == Int(ENOSPC) { return String(localized: "儲存空間不足") }
        return error.localizedDescription
    }
}
