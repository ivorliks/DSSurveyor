import MapKit

/// 台灣國土測繪中心(NLSC)WMTS 圖磚來源。REST 風格:`{base}/default/GoogleMapsCompatible/{z}/{y}/{x}`。
/// 對應 Android 版 `NlscTileSource`。
enum NlscLayer: String, CaseIterable, Identifiable {
    /// 電子地圖(含等高線)。
    case emap = "EMAP"
    /// 電子地圖(不含等高線)。
    case emap6 = "EMAP6"
    /// 正射影像(航照)。
    case photo2 = "PHOTO2"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .emap: return String(localized: "電子地圖")
        case .emap6: return String(localized: "電子地圖(無等高線)")
        case .photo2: return String(localized: "正射影像")
        }
    }

    func makeOverlay() -> MKTileOverlay {
        // MKTileOverlay 的 URL 樣板可任意排列 {z}/{y}/{x}。
        let overlay = LoggingTileOverlay(urlTemplate: "https://wmts.nlsc.gov.tw/wmts/\(rawValue)/default/GoogleMapsCompatible/{z}/{y}/{x}")
        overlay.tileSize = CGSize(width: 256, height: 256)
        overlay.minimumZ = 0
        // NLSC 原生最高 z20(z21 以上回傳空內容);超出的層級由 `LoggingTileOverlay` 用上層圖磚放大補上。
        overlay.maximumZ = 22
        overlay.canReplaceMapContent = true
        return overlay
    }

    /// NLSC 實際提供圖磚的最高層級。
    static let nativeMaxZ = 20
}

/// NLSC 圖磚:層級超過原生最高層級時取上層圖磚裁切放大(見 `TileOverzoom`)。DEBUG 時記錄請求結果。
final class LoggingTileOverlay: MKTileOverlay {
    override func loadTile(at path: MKTileOverlayPath, result: @escaping (Data?, Error?) -> Void) {
        if path.z > NlscLayer.nativeMaxZ {
            let p = TileOverzoom.parent(of: path, nativeMaxZ: NlscLayer.nativeMaxZ)
            super.loadTile(at: p.parent) { data, error in
                guard let data, let cropped = TileOverzoom.crop(data, dz: p.dz, subX: p.subX, subY: p.subY) else {
                    result(nil, error ?? NSError(domain: "Tile", code: 1))
                    return
                }
                result(cropped, nil)
            }
            return
        }
        #if DEBUG
        super.loadTile(at: path) { data, error in
            dlog("TILE", "z\(path.z) x\(path.x) y\(path.y) -> \(data.map { "\($0.count)B" } ?? "nil") \(error.map { "ERR \($0.localizedDescription)" } ?? "")")
            result(data, error)
        }
        #else
        super.loadTile(at: path, result: result)
        #endif
    }
}
