import CoordSys
import Foundation
import Observation
import Survey

/// 目前項目的控制點校正清單(量測值 ↔ 已知局部座標),存 JSON(項目資料夾)。
/// 轉換參數不另存快照,每次由目前的控制點清單即時解算,避免「控制點改了但參數還是舊的」。
@MainActor
@Observable
final class LocalizationStore {
    private(set) var pairs: [ControlPointPair]

    @ObservationIgnored private var fileURL: URL
    /// 序列佇列:連續多次存檔必須依序寫入,否則舊快照可能後完成而蓋掉新快照。
    @ObservationIgnored private let saveQueue = DispatchQueue(label: "dsmap.localization.save")

    init(fileURL: URL? = nil) {
        let url = fileURL ?? Self.defaultFileURL()
        self.fileURL = url
        pairs = Self.read(url)
    }

    /// 切換項目:先等尚未寫完的存檔完成,再改讀新項目的檔案。
    /// 等排隊中的存檔寫完(項目資料夾搬移前呼叫)。
    func flush() { saveQueue.sync {} }

    func load(from url: URL) {
        saveQueue.sync {}
        fileURL = url
        pairs = Self.read(url)
    }

    private static func read(_ url: URL) -> [ControlPointPair] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([ControlPointPair].self, from: data)) ?? []
    }

    private static func defaultFileURL() -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("DsMap")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("localization.json")
    }

    /// 以目前控制點解算的轉換(1 點為單點校正);沒有控制點或點位重合為 nil。
    /// - base: 量測值換成項目平面座標的方式(`CoordinateService.base`);校正疊在項目座標系統之上。
    func transform(base: (LatLon) -> ProjectedPoint) -> LocalizationTransform? { LocalizationCalculator.solve(pairs, base: base) }

    func add(_ pair: ControlPointPair) { pairs.append(pair); save() }

    func update(at index: Int, _ pair: ControlPointPair) {
        guard pairs.indices.contains(index) else { return }
        pairs[index] = pair
        save()
    }

    func remove(atOffsets offsets: IndexSet) {
        pairs.remove(atOffsets: offsets)
        save()
    }

    func removeAll() { pairs.removeAll(); save() }

    /// 下一個預設點名 K1、K2…(避開已存在的)。
    func nextLabel() -> String {
        let existing = Set(pairs.map(\.label))
        var n = pairs.count + 1
        while existing.contains("K\(n)") { n += 1 }
        return "K\(n)"
    }

    private func save() {
        let snapshot = pairs
        let url = fileURL
        saveQueue.async {
            if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: url, options: .atomic) }
        }
    }
}
