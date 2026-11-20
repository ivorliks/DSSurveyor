import CoordSys
import Foundation
import MapModel

/// MapInfo Interchange Format(.mif/.mid)讀取。
/// .mif 是純文字幾何描述,.mid 是逐列對應同一批物件的屬性表(CSV,可能含引號),兩者依 Data 區段內物件順序一一對應。
/// 只支援 Point/Line/Pline/Region;Text/Arc/Rect/Ellipse 略過。座標系統從檔頭 `CoordSys Earth Projection` 判斷
/// (8,33=TWD97、8,32=TWD67、1,0 或 1,104=WGS84),判斷不出來回傳 nil。屬性文字預設 Big5。
/// 逐行串流讀取,不會把整個檔案材化成字串陣列(全臺村里界 .mif 41 萬行)。
public enum MifIo {

    public static func read(
        _ mifURL: URL, crs: ShapefileCrs? = nil, textCharset: String.Encoding = .big5, layerName: String? = nil
    ) -> Layer? {
        let dir = mifURL.deletingLastPathComponent()
        let base = mifURL.deletingPathExtension().lastPathComponent
        guard let midURL = siblingFile(dir, base, "mid"),
              let mifData = try? Data(contentsOf: mifURL),
              let midData = try? Data(contentsOf: midURL) else { return nil }
        let cursor = LineCursor(LineSequence(mifData, encoding: textCharset))
        var mid = LineSequence(midData, encoding: textCharset)
        return parse(cursor, &mid, crs, layerName ?? base)
    }

    /// 可「放回一行」的游標,讓 Region 掃描後續樣式列時能正確識別下一物件的起始列。
    private final class LineCursor {
        private var source: LineSequence
        private var pending: String?

        init(_ source: LineSequence) { self.source = source }

        func next() -> String? {
            if let p = pending { pending = nil; return p }
            return source.next()
        }

        func pushBack(_ line: String) { pending = line }
    }

    private static func tokens(_ s: String) -> [String] {
        s.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    private static func parse(_ cursor: LineCursor, _ mid: inout LineSequence, _ crsOverride: ShapefileCrs?, _ layerName: String) -> Layer? {
        var crs = crsOverride

        // header:找座標系統、跳過 Columns 欄位定義,直到 Data 區段開始。
        while true {
            guard let raw = cursor.next() else { return nil }
            let upper = raw.trimmed.uppercased()
            if crs == nil { crs = detectCrs(upper) }
            if upper.hasPrefix("COLUMNS") {
                let count = Int(String(upper.dropFirst("COLUMNS".count)).trimmed) ?? 0
                for _ in 0..<max(0, count) { _ = cursor.next() }
            } else if upper.hasPrefix("DATA") {
                break
            }
        }
        guard let crs else { return nil }

        var points: [PointFeature] = []
        var lines: [LineFeature] = []
        var polygons: [PolygonFeature] = []

        func nextMidRecord() -> [String]? { mid.next().map(parseMidLine) }

        while let rawLine = cursor.next() {
            let raw = rawLine.trimmed
            if raw.isEmpty { continue }
            let upper = raw.uppercased()

            if upper.hasPrefix("POINT") {
                let t = tokens(raw)
                if t.count > 2, let x = Double(t[1]), let y = Double(t[2]) {
                    let record = nextMidRecord()
                    points.append(PointFeature(locate: crs.toWgs84(x, y), key: record?.first, fields: record ?? []))
                }
            } else if upper.hasPrefix("PLINE") {
                var parts: [[LatLon]] = []
                if upper.contains("MULTIPLE") {
                    let after = upper.components(separatedBy: "MULTIPLE").last ?? ""
                    let multiCount = Int(after.trimmed) ?? 0
                    for _ in 0..<max(0, multiCount) {
                        let cnt = cursor.next().flatMap { Int($0.trimmed) } ?? 0
                        parts.append(readCoordLines(cursor, cnt, crs))
                    }
                } else {
                    let cnt = Int(String(upper.dropFirst("PLINE".count)).trimmed) ?? 0
                    parts.append(readCoordLines(cursor, cnt, crs))
                }
                let record = nextMidRecord()
                lines.append(LineFeature(parts: parts, key: record?.first, fields: record ?? []))
            } else if upper.hasPrefix("LINE") {
                let t = tokens(raw)
                if t.count > 4, let x1 = Double(t[1]), let y1 = Double(t[2]), let x2 = Double(t[3]), let y2 = Double(t[4]) {
                    let record = nextMidRecord()
                    lines.append(LineFeature(parts: [[crs.toWgs84(x1, y1), crs.toWgs84(x2, y2)]],
                                             key: record?.first, fields: record ?? []))
                }
            } else if upper.hasPrefix("REGION") {
                let ringCount = Int(String(upper.dropFirst("REGION".count)).trimmed) ?? 1
                var rings: [[LatLon]] = []
                for _ in 0..<max(0, ringCount) {
                    let cnt = cursor.next().flatMap { Int($0.trimmed) } ?? 0
                    rings.append(readCoordLines(cursor, cnt, crs))
                }
                // Region 幾何後可能接 PEN/BRUSH/CENTER 等樣式列,掃到下一個幾何關鍵字或檔尾為止;CENTER 記成 labelPoint。
                var labelPoint: LatLon?
                while let peek = cursor.next() {
                    let peekUpper = peek.trimmed.uppercased()
                    if isGeometryKeyword(peekUpper) { cursor.pushBack(peek); break }
                    if peekUpper.hasPrefix("CENTER") {
                        let t = tokens(peek.trimmed)
                        if t.count > 2, let cx = Double(t[1]), let cy = Double(t[2]) { labelPoint = crs.toWgs84(cx, cy) }
                    }
                }
                let record = nextMidRecord()
                polygons.append(PolygonFeature(rings: rings, labelPoint: labelPoint, key: record?.first, fields: record ?? []))
            }
            // else: Text/Arc/Rect/Ellipse 等不支援型別,略過該列。
        }
        return Layer(name: layerName, points: points, lines: lines, polygons: polygons)
    }

    private static func isGeometryKeyword(_ upper: String) -> Bool {
        upper.hasPrefix("POINT") || upper.hasPrefix("PLINE") || upper.hasPrefix("LINE") || upper.hasPrefix("REGION")
    }

    private static func detectCrs(_ upperLine: String) -> ShapefileCrs? {
        let n = upperLine.replacingOccurrences(of: " ", with: "")
        if n.hasPrefix("COORDSYSEARTHPROJECTION8,33") { return .twd97 }
        if n.hasPrefix("COORDSYSEARTHPROJECTION8,32") { return .twd67 }
        if n.hasPrefix("COORDSYSEARTHPROJECTION1,0") || n.hasPrefix("COORDSYSEARTHPROJECTION1,104") { return .wgs84 }
        return nil
    }

    private static func readCoordLines(_ cursor: LineCursor, _ count: Int, _ crs: ShapefileCrs) -> [LatLon] {
        var result: [LatLon] = []
        for _ in 0..<max(0, count) {
            guard let line = cursor.next() else { continue }
            let t = tokens(line.trimmed)
            if t.count >= 2, let x = Double(t[0]), let y = Double(t[1]) { result.append(crs.toWgs84(x, y)) }
        }
        return result
    }

    /// .mid 一列一筆記錄,逗號分隔,欄位可能有雙引號包住。
    static func parseMidLine(_ line: String) -> [String] {
        let chars = Array(line)
        var result: [String] = []
        var idx = 0
        while idx < chars.count {
            if chars[idx] == "\"" {
                if let end = chars[(idx + 1)...].firstIndex(of: "\"") {
                    result.append(String(chars[(idx + 1)..<end]))
                    idx = end + 1
                    if idx < chars.count && chars[idx] == "," { idx += 1 }
                } else {
                    result.append(String(chars[(idx + 1)...]))
                    break
                }
            } else {
                if let end = chars[idx...].firstIndex(of: ",") {
                    result.append(String(chars[idx..<end]).trimmed)
                    idx = end + 1
                } else {
                    result.append(String(chars[idx...]).trimmed)
                    break
                }
            }
        }
        return result
    }
}
