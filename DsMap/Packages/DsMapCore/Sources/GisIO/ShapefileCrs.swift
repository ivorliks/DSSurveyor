import CoordSys
import Foundation

/// Shapefile/圖資座標系統判斷與轉換。優先讀 .prj(WKT)關鍵字,找不到才退回座標量級啟發式判斷。
/// 只支援 core:coordsys 已實作的 WGS84/TWD97/TWD67。
public enum ShapefileCrs: String, CaseIterable, Sendable, Codable {
    case wgs84 = "WGS84"
    case twd97 = "TWD97"
    case twd67 = "TWD67"

    public func toWgs84(_ x: Double, _ y: Double) -> LatLon {
        switch self {
        case .wgs84: return LatLon(lonDeg: x, latDeg: y)
        case .twd97: return Twd97.toWgs84(ProjectedPoint(x: x, y: y))
        case .twd67: return Twd97.toWgs84(Twd97.fromTwd67(ProjectedPoint(x: x, y: y)))
        }
    }

    public func fromWgs84(_ ll: LatLon) -> ProjectedPoint {
        switch self {
        case .wgs84: return ProjectedPoint(x: ll.lonDeg, y: ll.latDeg, z: ll.altM)
        case .twd97: return Twd97.fromWgs84(ll)
        case .twd67: return Twd97.toTwd67(Twd97.fromWgs84(ll))
        }
    }

    /// 解析 .prj 內容(WKT),辨識不出來回傳 nil。
    public static func fromPrjWkt(_ wkt: String) -> ShapefileCrs? {
        let text = wkt.trimmed.replacingOccurrences(of: " ", with: "").uppercased()
        // "GRS_1980" 為常見縮寫,MapInfo 匯出會用完整拼寫 "GEODETIC_REFERENCE_SYSTEM_OF_1980"。
        if text.contains("GRS_1980") || text.contains("GEODETIC_REFERENCE_SYSTEM_OF_1980") { return .twd97 }
        if text.contains("GRS_1967") || text.contains("HU_TZU_SHAN") { return .twd67 }
        if text.contains("WGS_1984") { return .wgs84 }
        return nil
    }

    /// 座標量級啟發式:經緯度範圍內視為 WGS84,數值遠大於角度範圍視為 TWD97 公尺座標。
    public static func fromCoordinateMagnitude(_ x: Double, _ y: Double) -> ShapefileCrs? {
        if abs(x) <= 180 && abs(y) <= 90 { return .wgs84 }
        if abs(x) > 100_000 && abs(y) > 1_000_000 { return .twd97 }
        return nil
    }
}
