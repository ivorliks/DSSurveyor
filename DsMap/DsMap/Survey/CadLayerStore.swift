import Foundation
import Observation
import Survey

/// 目前項目的測量圖層表(比照 Cube-a CADLayers),存 JSON(項目資料夾)。
/// 檔案不存在時建立預設圖層「0」與「LIDAR」;點或編碼用到不存在的圖層名稱時自動新增。
@MainActor
@Observable
final class CadLayerStore {
    private(set) var layers: [CadLayer]

    @ObservationIgnored private var fileURL: URL
    /// 序列佇列:連續多次存檔必須依序寫入,否則舊快照可能後完成而蓋掉新快照。
    @ObservationIgnored private let saveQueue = DispatchQueue(label: "dsmap.cadlayers.save")

    init(fileURL: URL) {
        self.fileURL = fileURL
        layers = Self.read(fileURL)
    }

    /// 等排隊中的存檔寫完(項目資料夾搬移前呼叫)。
    func flush() { saveQueue.sync {} }

    func load(from url: URL) {
        saveQueue.sync {}
        fileURL = url
        layers = Self.read(url)
    }

    private static func read(_ url: URL) -> [CadLayer] {
        guard let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode([CadLayer].self, from: data), !saved.isEmpty else {
            return CadLayers.defaults(now: nowMillis())
        }
        return saved
    }

    static func nowMillis() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    func layer(named name: String) -> CadLayer? { CadLayers.index(of: name, in: layers).map { layers[$0] } }

    /// 圖層不存在或設為顯示時為 true(不存在的圖層之後會被建立,預設顯示)。
    func isVisible(_ name: String) -> Bool { layer(named: name)?.visible ?? true }

    /// 取得圖層的正式名稱;不存在就新增(依序配色)。
    @discardableResult
    func ensure(_ name: String) -> String {
        let n = CadLayers.normalized(name)
        if let i = CadLayers.index(of: n, in: layers) { return layers[i].name }
        layers.append(CadLayer(name: n, colorARGB: CadLayers.palette[layers.count % CadLayers.palette.count],
                               updatedAtMillis: Self.nowMillis()))
        save()
        return n
    }

    /// 修改圖層屬性(名稱不在這裡改,點與圖徵是以名稱對應圖層)。
    func update(_ layer: CadLayer) {
        guard let i = layers.firstIndex(where: { $0.id == layer.id }) else { return }
        var l = layer
        l.name = layers[i].name
        l.updatedAtMillis = Self.nowMillis()
        layers[i] = l
        save()
    }

    /// 刪除圖層;預設圖層不能刪。是否還有點或圖徵在用由呼叫端檢查。
    func remove(_ id: UUID) {
        guard let i = layers.firstIndex(where: { $0.id == id }), layers[i].name != CadLayers.defaultName else { return }
        layers.remove(at: i)
        save()
    }

    private func save() {
        let snapshot = layers
        let url = fileURL
        saveQueue.async {
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? enc.encode(snapshot) { try? data.write(to: url, options: .atomic) }
        }
    }
}
