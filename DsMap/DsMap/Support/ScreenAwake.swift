import UIKit

/// 螢幕常亮:設定「App 執行中螢幕不休眠」開著,或有畫面要求(放樣、收集點位、接收機鏡頭)時,關閉系統自動鎖定。
@MainActor
enum ScreenAwake {
    private static var holds = Set<String>()
    /// 對應 `AppSettings.keepScreenAwake`。
    static var always = true { didSet { refresh() } }

    static func hold(_ reason: String, _ on: Bool) {
        if on { holds.insert(reason) } else { holds.remove(reason) }
        refresh()
    }

    static func refresh() {
        UIApplication.shared.isIdleTimerDisabled = always || !holds.isEmpty
    }
}
