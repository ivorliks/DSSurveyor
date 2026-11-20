import Foundation
import Survey
import SwiftUI

/// 點位分類代碼清單(對應原 dtMap 的 PtCode)。記錄時選過或手動輸入的新代碼會自動記起來,
/// 最近用過的排前面。
/// 另有編碼庫(比照 Cube-a 的編碼庫):編碼 → 點/線/面、圖層、說明;編碼庫跨項目共用,
/// 用到的圖層在各項目裡自動建立。沒在編碼庫的代碼視為點編碼,放預設圖層。
final class SurveyCodeStore {
    private static let key = "survey_codes"
    private static let libraryKey = "survey_code_library"
    private static let maxCodes = 100
    private static var defaults: [String] {
        [String(localized: "界址點"), String(localized: "地形點"), String(localized: "道路"), String(localized: "電桿"),
         String(localized: "水溝"), String(localized: "建物角"), String(localized: "控制點")]
    }

    private let store: UserDefaults

    init(store: UserDefaults = .standard) { self.store = store }

    func codes() -> [String] {
        guard let raw = store.string(forKey: Self.key) else {
            save(Self.defaults)
            return Self.defaults
        }
        return raw.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// 記住一個(可能是新的)代碼;已存在就移到最前面。
    func remember(_ code: String) {
        let c = code.trimmingCharacters(in: .whitespaces)
        guard !c.isEmpty else { return }
        let rest = codes().filter { $0.caseInsensitiveCompare(c) != .orderedSame }
        save(Array(([c] + rest).prefix(Self.maxCodes)))
    }

    func remove(_ code: String) {
        save(codes().filter { $0.caseInsensitiveCompare(code.trimmingCharacters(in: .whitespaces)) != .orderedSame })
    }

    private func save(_ list: [String]) {
        store.set(list.joined(separator: "\n"), forKey: Self.key)
    }

    // MARK: - 編碼庫

    func library() -> [SurveyCodeDefinition] {
        guard let data = store.data(forKey: Self.libraryKey) else { return [] }
        return (try? JSONDecoder().decode([SurveyCodeDefinition].self, from: data)) ?? []
    }

    func definition(for code: String) -> SurveyCodeDefinition? { SurveyCodeDefinition.find(code, in: library()) }

    /// 新增或取代(同編碼不分大小寫)一筆定義,並記入最近使用的代碼。
    func setDefinition(_ d: SurveyCodeDefinition) {
        var def = d
        def.code = d.code.trimmingCharacters(in: .whitespaces)
        def.layer = CadLayers.normalized(d.layer)
        guard !def.code.isEmpty else { return }
        var list = library().filter { $0.id != def.id }
        list.append(def)
        saveLibrary(list.sorted { $0.code.localizedStandardCompare($1.code) == .orderedAscending })
        remember(def.code)
    }

    func removeDefinition(_ code: String) {
        saveLibrary(library().filter { $0.code.caseInsensitiveCompare(code) != .orderedSame })
    }

    private func saveLibrary(_ list: [SurveyCodeDefinition]) {
        store.set(try? JSONEncoder().encode(list), forKey: Self.libraryKey)
    }
}

/// 依點位代碼自動配色:同一個代碼永遠對應同一個顏色(順序來自持久化的記住清單,跨次啟動穩定)。
enum SurveyCodeColors {
    private static let palette: [UIColor] = [
        UIColor(red: 1.00, green: 0.23, blue: 0.19, alpha: 1), // 紅
        UIColor(red: 0.20, green: 0.78, blue: 0.35, alpha: 1), // 綠
        UIColor(red: 0.04, green: 0.52, blue: 1.00, alpha: 1), // 藍
        UIColor(red: 1.00, green: 0.84, blue: 0.04, alpha: 1), // 黃
        UIColor(red: 0.69, green: 0.32, blue: 0.87, alpha: 1), // 紫
        UIColor(red: 1.00, green: 0.58, blue: 0.00, alpha: 1), // 橘
        UIColor(red: 0.35, green: 0.78, blue: 0.98, alpha: 1), // 青
        UIColor(red: 1.00, green: 0.18, blue: 0.33, alpha: 1), // 桃紅
        UIColor(red: 0.20, green: 0.68, blue: 0.90, alpha: 1), // 天藍
        UIColor(red: 0.19, green: 0.82, blue: 0.35, alpha: 1), // 淺綠
    ]

    /// 未輸入代碼的點用灰色,不佔用色盤。
    static func color(for code: String, codes: [String]) -> UIColor {
        guard !code.trimmingCharacters(in: .whitespaces).isEmpty else { return .systemGray }
        let index = codes.firstIndex(of: code) ?? codes.count
        return palette[index % palette.count]
    }
}
