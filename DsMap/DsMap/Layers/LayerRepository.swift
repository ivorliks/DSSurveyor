import CoordSys
import Foundation
import GisIO
import MapModel
import Observation
import Survey

/// 匯入來源的持久化記錄:檔案複製在 Documents/imports/<uuid>/,重開 App 時據此重新載入。
struct ImportRecord: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var kind: GisImportKind
    /// 相對於 Documents 的資料夾。
    var directory: String
    /// 主檔檔名(已轉小寫)。
    var primaryFile: String
    var crs: ShapefileCrs?
    /// 以項目座標系統匯入時記下的系統(重開 App 時用同一套換算,不受之後改設定影響)。
    var system: CoordinateSystem?
}

struct LoadedLayer: Identifiable {
    let id: UUID
    let sourceID: UUID
    let sourceName: String
    let kind: GisImportKind
    var layer: Layer
    let prepared: PreparedLayer
}

/// 目前已載入(疊圖顯示中)的圖層清單:可見度、顏色、排序、移除,並持久化到 Application Support。
/// 清單順序即疊圖順序(後面的蓋在前面上)。對應 Android 版的 `LayerRepository`。
@MainActor
@Observable
final class LayerRepository {
    private(set) var layers: [LoadedLayer] = []
    private(set) var sources: [ImportRecord] = []
    private(set) var loadingCount = 0
    /// 每次圖層集合、順序、顏色、可見度變動就遞增,供畫面判斷是否需要更新疊圖。
    private(set) var revision = 0

    @ObservationIgnored private var stateURL: URL
    /// 每次切換項目遞增;還原到一半又切換時,丟棄舊項目的結果。
    @ObservationIgnored private var generation = 0
    /// 匯入檔案所在的根目錄(預設 Documents;測試可注入暫存目錄)。
    @ObservationIgnored private let documentsRoot: URL
    /// 序列佇列:連續多次存檔必須依序寫入,否則舊快照可能後完成而蓋掉新快照。
    @ObservationIgnored private let saveQueue = DispatchQueue(label: "dsmap.layers.save")

    private static let palette: [UInt32] = [
        0xFFFF3B30, 0xFF34C759, 0xFF0A84FF, 0xFFFFD60A, 0xFFAF52DE, 0xFFFF9500, 0xFF5AC8FA, 0xFFFF2D55,
    ]

    private struct LayerState: Codable { var visible: Bool; var colorARGB: UInt32 }
    private struct Persisted: Codable {
        var sources: [ImportRecord]
        /// 顯示順序與各圖層狀態;key = "<sourceID>|<圖層名>"。
        var order: [String]
        var states: [String: LayerState]
    }

    /// 手繪圖層固定的來源 ID(整個 App 只有一份,存成 KML)。
    /// 常數 UUID,可安全地在非隔離 context(`loadLayers` 背景還原)存取,故標記 nonisolated。
    nonisolated static let drawingSourceID = UUID(uuidString: "D0A11111-0000-4000-8000-000000000001")!
    static let drawingLayerName = "手繪圖層"

    init(stateURL: URL? = nil, documentsRoot: URL? = nil) {
        self.documentsRoot = documentsRoot ?? PhotoStore.documents
        if let stateURL {
            self.stateURL = stateURL
        } else {
            let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("DsMap")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.stateURL = dir.appendingPathComponent("layers.json")
        }
    }

    var isLoading: Bool { loadingCount > 0 }

    private static func key(_ sourceID: UUID, _ layerName: String) -> String { "\(sourceID.uuidString)|\(layerName)" }

    // MARK: - 載入

    /// App 啟動時依持久化記錄重新載入所有匯入圖層(解析在背景執行緒,不卡住畫面)。
    func restore() async {
        guard let data = try? Data(contentsOf: stateURL), let saved = try? JSONDecoder().decode(Persisted.self, from: data) else { return }
        let gen = generation
        sources = saved.sources
        loadingCount += saved.sources.count
        var loaded: [String: LoadedLayer] = [:]

        await withTaskGroup(of: (ImportRecord, [Layer]).self) { group in
            for record in saved.sources {
                let root = documentsRoot
                group.addTask { (record, Self.loadLayers(for: record, root: root)) }
            }
            for await (record, layers) in group {
                if gen == generation { loadingCount -= 1 }
                for (i, layer) in layers.enumerated() {
                    let key = Self.key(record.id, layer.name)
                    var l = layer
                    if let s = saved.states[key] {
                        l.visible = s.visible
                        l.defaultStyle.color = s.colorARGB
                    } else if record.kind != .dxf || l.defaultStyle.color == 0 {
                        l.defaultStyle = FeatureStyle(color: Self.palette[i % Self.palette.count], sizePx: 2)
                    }
                    loaded[key] = LoadedLayer(id: UUID(), sourceID: record.id, sourceName: record.name, kind: record.kind,
                                              layer: l, prepared: await Self.prepare(l))
                }
            }
        }

        guard gen == generation else { return }
        // 依持久化順序排列;新出現(理論上不會)的附在最後。
        var ordered = saved.order.compactMap { loaded.removeValue(forKey: $0) }
        ordered.append(contentsOf: loaded.values)
        layers = ordered
        revision += 1
        dlog("LAYERS", "已還原 \(layers.count) 個圖層")
    }

    /// 切換項目:清空目前圖層,改讀新項目的圖層記錄。
    /// 等排隊中的存檔寫完(項目資料夾搬移前呼叫)。
    func flush() { saveQueue.sync {} }

    func switchTo(stateURL url: URL) async {
        saveQueue.sync {}
        generation += 1
        stateURL = url
        layers = []
        sources = []
        loadingCount = 0
        revision += 1
        await restore()
    }

    /// 同一份圖層記錄搬到新路徑(項目資料夾改名):只換存檔位置,不重新讀圖資。
    func retarget(stateURL url: URL) {
        saveQueue.sync {}
        stateURL = url
    }

    /// 某個項目圖層記錄中,匯入檔案所在的資料夾(相對 Documents);刪除項目時一併清掉。
    nonisolated static func sourceDirectories(stateURL: URL) -> [String] {
        guard let data = try? Data(contentsOf: stateURL), let saved = try? JSONDecoder().decode(Persisted.self, from: data) else { return [] }
        return saved.sources.map(\.directory)
    }

    /// 由持久化記錄重建候選並讀取。失敗回傳空陣列(該來源本次略過)。
    nonisolated private static func loadLayers(for record: ImportRecord, root: URL) -> [Layer] {
        let dir = root.appendingPathComponent(record.directory)
        let candidates = GisImportScanner.candidates(from: GisImportScanner.files(in: dir))
        guard var candidate = candidates.first(where: { $0.primary.lastPathComponent == record.primaryFile && $0.kind == record.kind }) else {
            dlog("LAYERS", "找不到來源檔 \(record.primaryFile)")
            return []
        }
        // 匯入時檔案複製為小寫檔名,掃描出來的名稱也是小寫;沿用匯入當下記錄的名稱,
        // 否則重開後圖層改名,而圖層狀態(顏色/顯示)是以名稱對應存的,會整個對不上。
        candidate.name = record.name
        do {
            let layers = try GisLayerLoader.load(candidate, crs: record.crs, system: record.system)
            // 手繪圖層存成 drawing.kml,載入時 GisLayerLoader 以檔名命名,這裡還原成顯示名稱(圖層狀態以名稱對應)。
            if record.id == drawingSourceID { return layers.map { var l = $0; l.name = record.name; return l } }
            return layers
        } catch {
            dlog("LAYERS", "重新載入失敗 \(record.name): \(error)")
            return []
        }
    }

    nonisolated private static func prepare(_ layer: Layer) async -> PreparedLayer {
        await Task.detached(priority: .userInitiated) { PreparedLayer(layer) }.value
    }

    // MARK: - 新增

    /// 加入一個匯入來源產生的圖層(自動配色、背景預處理)。
    func add(record: ImportRecord, layers newLayers: [Layer]) async {
        loadingCount += 1
        defer { loadingCount -= 1 }
        sources.append(record)
        var added: [LoadedLayer] = []
        for layer in newLayers {
            var l = layer
            // DXF 圖層有自己的顏色,保留;其他格式自動配色。
            if record.kind != .dxf || l.defaultStyle.color == 0 {
                l.defaultStyle = FeatureStyle(color: Self.palette[(layers.count + added.count) % Self.palette.count], sizePx: 2)
            }
            added.append(LoadedLayer(id: UUID(), sourceID: record.id, sourceName: record.name, kind: record.kind,
                                     layer: l, prepared: await Self.prepare(l)))
        }
        layers.append(contentsOf: added)
        changed()
    }

    // MARK: - 手繪圖層

    /// 目前的手繪圖層(遷移到 `FeatureStore` 時讀一次)。
    var drawingLayer: Layer? { layers.first { $0.sourceID == Self.drawingSourceID }?.layer }

    /// 依 `FeatureStore` 的圖徵重建手繪圖層並存成 KML(圖徵檔才是正本;KML 讓重開 App 時照常疊圖,
    /// 「檔案」App 也看得到)。沒有圖徵時移除這個圖層。
    func refreshDrawing(_ features: [CadFeature], points: [UUID: SurveyPoint]) async {
        let existing = layers.first { $0.sourceID == Self.drawingSourceID }
        var layer = existing?.layer ?? Layer(name: Self.drawingLayerName, defaultStyle: FeatureStyle(color: 0xFFFF9500, sizePx: 3))
        layer.points = []
        layer.lines = []
        layer.polygons = []
        for f in features {
            let vertices = f.resolvedPositions(points: points)
            let fields = f.memo.isEmpty ? [f.name] : [f.name, f.memo]
            switch f.kind {
            case .point:
                guard let v = vertices.first else { continue }
                layer.points.append(PointFeature(locate: v, key: f.name, fields: fields))
            case .line:
                guard vertices.count >= 2 else { continue }
                layer.lines.append(LineFeature(parts: [vertices], key: f.name, fields: fields))
            case .polygon:
                guard vertices.count >= 3 else { continue }
                layer.polygons.append(PolygonFeature(rings: [vertices + [vertices[0]]], key: f.name, fields: fields))
            }
        }
        if features.isEmpty {
            if let existing { remove(existing.id) }
            return
        }

        // 每個項目各有一份手繪圖層;舊版(轉成第一個項目的資料)沿用 imports/drawing。
        let relative = sources.first { $0.id == Self.drawingSourceID }?.directory ?? "imports/drawing-\(UUID().uuidString)"
        let dir = documentsRoot.appendingPathComponent(relative)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? KmlIo.write(layer, to: dir.appendingPathComponent("drawing.kml"))
        if !sources.contains(where: { $0.id == Self.drawingSourceID }) {
            sources.append(ImportRecord(id: Self.drawingSourceID, name: Self.drawingLayerName, kind: .kml, directory: relative,
                                        primaryFile: "drawing.kml", crs: nil))
        }

        let prepared = await Self.prepare(layer)
        if let i = layers.firstIndex(where: { $0.sourceID == Self.drawingSourceID }) {
            layers[i] = LoadedLayer(id: layers[i].id, sourceID: Self.drawingSourceID, sourceName: Self.drawingLayerName, kind: .kml,
                                    layer: layer, prepared: prepared)
        } else {
            layers.append(LoadedLayer(id: UUID(), sourceID: Self.drawingSourceID, sourceName: Self.drawingLayerName, kind: .kml,
                                      layer: layer, prepared: prepared))
        }
        changed()
    }

    // MARK: - 修改

    func setVisible(_ id: UUID, _ visible: Bool) {
        guard let i = layers.firstIndex(where: { $0.id == id }) else { return }
        layers[i].layer.visible = visible
        changed()
    }

    func setColor(_ id: UUID, _ argb: UInt32) {
        guard let i = layers.firstIndex(where: { $0.id == id }) else { return }
        layers[i].layer.defaultStyle.color = argb
        changed()
    }

    /// 移除一個圖層;來源底下已無圖層時一併刪除複製進 App 的來源檔案。
    func remove(_ id: UUID) {
        guard let i = layers.firstIndex(where: { $0.id == id }) else { return }
        let sourceID = layers[i].sourceID
        layers.remove(at: i)
        if !layers.contains(where: { $0.sourceID == sourceID }), let s = sources.firstIndex(where: { $0.id == sourceID }) {
            try? FileManager.default.removeItem(at: documentsRoot.appendingPathComponent(sources[s].directory))
            sources.remove(at: s)
        }
        changed()
    }

    /// 移除整個匯入來源(其所有圖層與複製進 App 的檔案)。重複匯入同名檔案時用來取代舊版。
    func removeSource(_ sourceID: UUID) {
        layers.removeAll { $0.sourceID == sourceID }
        if let s = sources.firstIndex(where: { $0.id == sourceID }) {
            try? FileManager.default.removeItem(at: documentsRoot.appendingPathComponent(sources[s].directory))
            sources.remove(at: s)
        }
        changed()
    }

    /// 已匯入的同名同類型來源(不分大小寫);手繪圖層不算。
    func existingSource(named name: String, kind: GisImportKind) -> ImportRecord? {
        sources.first { $0.id != Self.drawingSourceID && $0.kind == kind && $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// 同一來源內調整順序(對應 `List.onMove`;`offsets`/`destination` 為該來源圖層清單內的索引)。
    func move(inSource sourceID: UUID, from offsets: IndexSet, to destination: Int) {
        let indices = layers.indices.filter { layers[$0].sourceID == sourceID }
        guard let first = indices.first else { return }
        var group = indices.map { layers[$0] }
        group.move(fromOffsets: offsets, toOffset: destination)
        layers.replaceSubrange(first..<(first + group.count), with: group)
        changed()
    }

    func bounds(of id: UUID) -> LatLonBounds? {
        layers.first { $0.id == id }?.layer.bounds()
    }

    private func changed() {
        revision += 1
        save()
    }

    private func save() {
        var states: [String: LayerState] = [:]
        var order: [String] = []
        for l in layers {
            let k = Self.key(l.sourceID, l.layer.name)
            order.append(k)
            states[k] = LayerState(visible: l.layer.visible, colorARGB: l.layer.defaultStyle.color)
        }
        let snapshot = Persisted(sources: sources, order: order, states: states)
        let url = stateURL
        saveQueue.async {
            if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: url, options: .atomic) }
        }
    }
}
