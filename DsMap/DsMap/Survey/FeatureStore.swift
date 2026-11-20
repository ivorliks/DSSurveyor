import Foundation
import MapModel
import Observation
import Survey

/// 目前項目的點、線、面圖徵(手繪與之後的編碼連線),存 JSON(項目資料夾)。
/// 每個圖徵有自己的 id 與修改時間;刪除的記在 `deleted`,雲端同步時送出刪除。
@MainActor
@Observable
final class FeatureStore {
    private(set) var features: [CadFeature]
    private(set) var deleted: [Tombstone]

    @ObservationIgnored private var fileURL: URL
    @ObservationIgnored private let saveQueue = DispatchQueue(label: "dsmap.features.save")

    private struct Persisted: Codable {
        var features: [CadFeature]
        var deleted: [Tombstone]
    }

    init(fileURL: URL) {
        self.fileURL = fileURL
        (features, deleted) = Self.read(fileURL)
    }

    /// 項目資料夾裡還沒有圖徵檔(舊版項目,手繪圖徵只存在 KML)。
    var fileExists: Bool { FileManager.default.fileExists(atPath: fileURL.path) }

    func flush() { saveQueue.sync {} }

    func load(from url: URL) {
        saveQueue.sync {}
        fileURL = url
        (features, deleted) = Self.read(url)
    }

    private static func read(_ url: URL) -> ([CadFeature], [Tombstone]) {
        guard let data = try? Data(contentsOf: url), let p = try? JSONDecoder().decode(Persisted.self, from: data) else { return ([], []) }
        return (p.features, p.deleted)
    }

    func add(_ feature: CadFeature) {
        features.append(feature)
        save()
    }

    func update(_ feature: CadFeature) {
        guard let i = features.firstIndex(where: { $0.id == feature.id }) else { return }
        var f = feature
        f.updatedAtMillis = CadLayerStore.nowMillis()
        features[i] = f
        save()
    }

    func remove(ids: Set<UUID>) {
        let now = CadLayerStore.nowMillis()
        deleted.append(contentsOf: features.filter { ids.contains($0.id) }.map { Tombstone(id: $0.id, deletedAtMillis: now) })
        features.removeAll { ids.contains($0.id) }
        save()
    }

    /// 舊版手繪圖層(KML)轉成圖徵,放在預設圖層。只在項目還沒有圖徵檔時做一次。
    func migrate(fromDrawing layer: Layer?) {
        guard !fileExists else { return }
        let now = CadLayerStore.nowMillis()
        func name(_ key: String?, _ fields: [String]) -> String { key ?? fields.first ?? "" }
        func memo(_ fields: [String]) -> String { fields.count > 1 ? fields[1] : "" }
        var migrated: [CadFeature] = []
        for p in layer?.points ?? [] {
            migrated.append(CadFeature(kind: .point, name: name(p.key, p.fields), vertices: [CadVertex(position: p.locate)],
                                       memo: memo(p.fields), createdAtMillis: now))
        }
        for l in layer?.lines ?? [] {
            for part in l.parts where part.count >= 2 {
                migrated.append(CadFeature(kind: .line, name: name(l.key, l.fields), vertices: part.map { CadVertex(position: $0) },
                                           memo: memo(l.fields), createdAtMillis: now))
            }
        }
        for g in layer?.polygons ?? [] {
            guard var ring = g.rings.first else { continue }
            if ring.count > 1, ring.first == ring.last { ring.removeLast() }
            guard ring.count >= 3 else { continue }
            migrated.append(CadFeature(kind: .polygon, name: name(g.key, g.fields), vertices: ring.map { CadVertex(position: $0) },
                                       memo: memo(g.fields), createdAtMillis: now))
        }
        features = migrated
        save()
        if !migrated.isEmpty { dlog("FEATURES", "手繪圖層轉成 \(migrated.count) 個圖徵") }
    }

    private func save() {
        let snapshot = Persisted(features: features, deleted: deleted)
        let url = fileURL
        saveQueue.async {
            if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: url, options: .atomic) }
        }
    }
}
