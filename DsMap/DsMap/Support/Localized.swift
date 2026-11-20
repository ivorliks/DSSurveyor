import GisIO
import Survey

/// 顯示用的在地化文字。核心套件(DsMapCore)不含任何使用者可見字串,由 App 層負責。
extension GisImportKind {
    var label: String {
        switch self {
        case .shapefile: return "SHP"
        case .kml: return "KML"
        case .mif: return "MIF"
        case .par: return String(localized: "地籍(PAR)")
        case .mbtiles: return String(localized: "離線地圖")
        case .dxf: return "DXF"
        case .dwg: return "DWG"
        }
    }
}

extension StakeoutTarget {
    /// 「第 N/M 點」;單點放樣回傳 nil。
    var progressText: String? {
        progress.map { String(localized: "第 \($0.index)/\($0.count) 點") }
    }
}
