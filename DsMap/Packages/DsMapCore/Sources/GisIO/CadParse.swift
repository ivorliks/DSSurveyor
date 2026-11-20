import CoordSys
import Foundation
import MapModel

/// 讀取結果與附帶資訊(目前只有 CAD 用到)。
public struct GisLoadResult: Sendable {
    public var layers: [Layer]
    /// CAD 中關閉或凍結、因此沒有匯入的圖層名稱(依圖層表順序)。
    public var skippedHiddenLayers: [String] = []
}

/// DXF / DWG 解析後、套用座標系統前的中間結果。換座標系統重讀時可以直接沿用。
struct CadParsed {
    var output: DxfIo.Output
    var layerTable: [String: DxfIo.LayerInfo]
    /// 圖層表順序(回報略過的圖層用)
    var order: [String]

    func result(crs: ShapefileCrs?, system: CoordinateSystem?, baseName: String) throws -> GisLoadResult {
        let layers = try output.layers(crs: crs, system: system, baseName: baseName, layerTable: layerTable)
        let hidden = order.filter { layerTable[$0]?.visible == false }
        return GisLoadResult(layers: layers, skippedHiddenLayers: hidden)
    }
}

/// 最近一次解析的 CAD 檔(只留一份)。
///
/// TM2 座標的圖第一次匯入時要先讀完才知道需要詢問 TWD97/TWD67,使用者選定後會用同一個檔案再讀一次;
/// 大圖解析要好幾秒(手機上更久),這裡讓第二次直接沿用解析結果。
///
/// 以檔名、大小與修改時間(含小數秒)判斷是否為同一個檔案,不比對資料夾:App 重試時會把檔案再複製(或搬移)
/// 到另一個資料夾,複製與搬移都保留修改時間,這樣才能沿用。
final class CadParseCache: @unchecked Sendable {
    static let shared = CadParseCache()

    private struct Key: Equatable {
        var name: String
        var size: Int
        var modified: Date
    }

    private let lock = NSLock()
    private var entry: (key: Key, parsed: CadParsed)?

    func parsed(_ url: URL, parse: () throws -> CadParsed) throws -> CadParsed {
        let key = Self.key(url)
        if let key {
            lock.lock()
            let hit = entry?.key == key ? entry?.parsed : nil
            lock.unlock()
            if let hit { return hit }
        }
        let parsed = try parse()
        if let key {
            lock.lock()
            entry = (key, parsed)
            lock.unlock()
        }
        return parsed
    }

    func clear() {
        lock.lock()
        entry = nil
        lock.unlock()
    }

    private static func key(_ url: URL) -> Key? {
        // 不用 URL.resourceValues:同一個 URL 物件會快取屬性,檔案改過也讀到舊值
        let path = url.standardizedFileURL.path
        guard let a = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (a[.size] as? NSNumber)?.intValue, let modified = a[.modificationDate] as? Date else { return nil }
        return Key(name: url.lastPathComponent, size: size, modified: modified)
    }
}
