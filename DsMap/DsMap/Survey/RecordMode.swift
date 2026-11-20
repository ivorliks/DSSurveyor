import Foundation

/// 記錄點的三種模式(對應原 dtMap `Survey_RTK` 的單點/多點測量,外加「單點多紀錄」):
/// - single: 收集連續多筆定位、平均後平均差達門檻才存一點(見 `PointAverager`)。
/// - singleMulti: 占位 N 秒,這段時間收到的每一筆定位都個別存成一列,不平均。
/// - continuous: 每隔 K 秒自動重複一次 single 的收集流程,不需每次手動互動。
enum RecordMode: String, CaseIterable, Identifiable {
    case single, singleMulti, continuous

    var id: String { rawValue }

    var title: String {
        switch self {
        case .single: return String(localized: "單點紀錄")
        case .singleMulti: return String(localized: "單點多紀錄")
        case .continuous: return String(localized: "連續紀錄")
        }
    }

    var detail: String {
        switch self {
        case .single: return String(localized: "連續收集多筆定位並平均,平均差達門檻才存成一個點。")
        case .singleMulti: return String(localized: "在同一點停留一段時間,期間收到的每一筆定位各存一列,不平均。")
        case .continuous: return String(localized: "沿路徑移動時,每隔一段時間自動重複單點紀錄並存檔,直到手動停止。")
        }
    }
}
