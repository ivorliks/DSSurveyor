import CoordSys
import Foundation
import GisIO
import MapModel

/// 匯入結果快取:重開 App 或切換項目時直接載入,不必重新解析原檔(大型 DWG 解析要好幾秒,記憶體峰值也高)。
///
/// - 位置:`Library/Caches/LayerCache/<匯入資料夾名>.bin`。不進 iCloud 備份;系統空間不足時可能被清掉,
///   清掉就退回讀原檔,結果相同。
/// - 只快取大圖(`shouldCache`);小圖讀原檔本來就快,不必多佔空間。手繪圖層會經常改動,不快取。
/// - 失效:原檔大小或修改時間、座標系統、來源名稱(決定圖層名稱)、`GisLayerLoader.rulesVersion`
///   任一不同時視為過期(`LayerCacheCodec` 比對 fingerprint),重讀原檔並重建。
/// - 刪除匯入來源或項目時一併刪除(`remove(directory:)`)。
enum LayerCache {
    static var defaultRoot: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("LayerCache")
    }

    /// 頂點數(點、文字各算一個)達到這個數量,或讀原檔超過 `minSeconds`,才建快取。
    static let minVertices = 20_000
    static let minSeconds = 0.3

    static func shouldCache(_ layers: [Layer], seconds: Double) -> Bool {
        seconds >= minSeconds || vertexCount(layers) >= minVertices
    }

    static func vertexCount(_ layers: [Layer]) -> Int {
        layers.reduce(0) { n, l in
            n + l.points.count + l.texts.count
                + l.lines.reduce(0) { $0 + $1.parts.reduce(0) { $0 + $1.count } }
                + l.polygons.reduce(0) { $0 + $1.rings.reduce(0) { $0 + $1.count } }
        }
    }

    static func file(forDirectory directory: String, root: URL) -> URL {
        let name = (directory as NSString).lastPathComponent
        return root.appendingPathComponent((name.isEmpty ? "_" : name) + ".bin")
    }

    /// 原檔與匯入設定的識別字串;取不到原檔屬性時回傳 nil(不使用快取)。
    static func fingerprint(_ record: ImportRecord, primary: URL) -> String? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: primary.path),
              let size = (a[.size] as? NSNumber)?.int64Value, let modified = a[.modificationDate] as? Date else { return nil }
        struct Key: Encodable {
            var rules: Int, kind: GisImportKind, name: String, file: String
            var crs: ShapefileCrs?, system: CoordinateSystem?
            var size: Int64, modified: Double
        }
        let key = Key(rules: GisLayerLoader.rulesVersion, kind: record.kind, name: record.name, file: record.primaryFile,
                      crs: record.crs, system: record.system, size: size, modified: modified.timeIntervalSince1970)
        let enc = JSONEncoder()
        enc.outputFormatting = .sortedKeys
        return (try? enc.encode(key)).map { String(decoding: $0, as: UTF8.self) }
    }

    static func load(_ record: ImportRecord, primary: URL, root: URL) -> [Layer]? {
        guard let fp = fingerprint(record, primary: primary),
              let data = try? Data(contentsOf: file(forDirectory: record.directory, root: root), options: .mappedIfSafe)
        else { return nil }
        guard let layers = LayerCacheCodec.decode(data, fingerprint: fp) else {
            remove(directory: record.directory, root: root) // 過期或損毀
            return nil
        }
        return layers
    }

    static func save(_ layers: [Layer], record: ImportRecord, primary: URL, root: URL) {
        guard let fp = fingerprint(record, primary: primary) else { return }
        let started = Date()
        let data = LayerCacheCodec.encode(layers, fingerprint: fp)
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try data.write(to: file(forDirectory: record.directory, root: root), options: .atomic)
            dlog("LAYERS", String(format: "已存快取 %@:%.1f MB,%.2f 秒", record.name, Double(data.count) / 1e6, Date().timeIntervalSince(started)))
        } catch {
            dlog("LAYERS", "寫入快取失敗 \(record.name): \(error)")
        }
    }

    static func remove(directory: String, root: URL) {
        try? FileManager.default.removeItem(at: file(forDirectory: directory, root: root))
    }
}
