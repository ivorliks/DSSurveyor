import Foundation
import GisIO
import MapKit

/// 離線地圖(.mbtiles)檔案管理:檔案放在 Documents/maps/。
enum OfflineMaps {
    static var directory: URL {
        let dir = PhotoStore.documents.appendingPathComponent("maps")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func list() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { $0.lowercased().hasSuffix(".mbtiles") }.sorted()
    }

    static func url(for file: String) -> URL { directory.appendingPathComponent(file) }

    @MainActor static func delete(_ file: String) {
        try? FileManager.default.removeItem(at: url(for: file))
        invalidate()
    }

    /// 底圖選單用的(檔名, 顯示名稱)清單,快取起來:選單在地圖頁的 body 裡,每次重繪都列資料夾、開 SQLite 太貴。
    /// 新增或刪除離線地圖後呼叫 `invalidate()`。
    @MainActor static func entries() -> [(file: String, name: String)] {
        if let c = cache { return c }
        let v = list().map { (file: $0, name: info($0)?.name ?? $0) }
        cache = v
        return v
    }

    @MainActor private static var cache: [(file: String, name: String)]?
    @MainActor static func invalidate() { cache = nil }

    /// 讀取中繼資料(名稱、中心點);開不起來回傳 nil。
    static func info(_ file: String) -> (name: String, center: (lon: Double, lat: Double, zoom: Int)?)? {
        guard let r = MBTilesReader(url: url(for: file)) else { return nil }
        return (r.name ?? (file as NSString).deletingPathExtension, r.center)
    }
}

/// 以 MBTiles 為圖磚來源的底圖;封裝檔內找不到的圖磚顯示空白,不會退回連線抓取。
/// 只支援點陣圖磚(png/jpg/webp),向量圖磚(pbf)不支援。
final class MBTilesOverlay: MKTileOverlay {
    private let reader: MBTilesReader
    /// 封裝檔實際的最高層級;更高的層級用上層圖磚放大補上(見 `TileOverzoom`)。
    private let nativeMaxZ: Int

    init?(file: String) {
        guard let r = MBTilesReader(url: OfflineMaps.url(for: file)), r.isRasterFormat else { return nil }
        reader = r
        nativeMaxZ = r.maxZoom ?? 18
        super.init(urlTemplate: nil)
        tileSize = CGSize(width: 256, height: 256)
        minimumZ = r.minZoom ?? 0
        // 3x 螢幕上 MapKit 在 N 級畫面會要 N+1 級圖磚,超過 maximumZ 就留白而不會退回放大,所以設大並自己補。
        maximumZ = 22
        canReplaceMapContent = true
    }

    override func loadTile(at path: MKTileOverlayPath, result: @escaping (Data?, Error?) -> Void) {
        if path.z > nativeMaxZ {
            let p = TileOverzoom.parent(of: path, nativeMaxZ: nativeMaxZ)
            if let data = reader.tile(z: p.parent.z, x: p.parent.x, y: p.parent.y),
               let cropped = TileOverzoom.crop(data, dz: p.dz, subX: p.subX, subY: p.subY) {
                result(cropped, nil)
            } else {
                result(nil, NSError(domain: "MBTiles", code: 404))
            }
            return
        }
        if let data = reader.tile(z: path.z, x: path.x, y: path.y) {
            result(data, nil)
        } else {
            result(nil, NSError(domain: "MBTiles", code: 404))
        }
    }
}

/// 地圖底圖來源。
enum BaseSource: Hashable {
    case nlsc(NlscLayer)
    /// Documents/maps 內的 .mbtiles 檔名。
    case offline(String)

    var storageKey: String {
        switch self {
        case .nlsc(let l): return "nlsc:\(l.rawValue)"
        case .offline(let f): return "offline:\(f)"
        }
    }

    init?(storageKey: String) {
        if storageKey.hasPrefix("nlsc:"), let l = NlscLayer(rawValue: String(storageKey.dropFirst(5))) { self = .nlsc(l) }
        else if storageKey.hasPrefix("offline:") { self = .offline(String(storageKey.dropFirst(8))) }
        else { return nil }
    }

    func makeOverlay() -> MKTileOverlay? {
        switch self {
        case .nlsc(let l): return l.makeOverlay()
        case .offline(let f): return MBTilesOverlay(file: f)
        }
    }
}
