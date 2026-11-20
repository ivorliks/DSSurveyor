import CoordSys
import Foundation
import MapModel

/// 臺灣地籍複丈系統交換格式讀取:`.par`(宗地資料)、`.coa`(界址點座標)、`.bnp`(每宗地界址點序列,含弧線標記)
/// 三檔一組,`.ctl`(控制點)/`.upn`(都市計劃樁)為可選圖層。座標為 TWD67 或 TWD97 平面公尺(依 .coa 檔頭代碼)。
/// 屬性文字固定 Big5。
///
/// 弧線界址點(BNP 內標記 `+`/`-`):原版把整數迴圈步進值直接當弧度傳入 cos/sin(未轉角度),
/// 弧掃角為數十度時會產生跳躍形狀;此處改用正規三點定圓弧插補,弧線界址畫成平滑曲線。
public enum ParIo {
    /// 對應原 `arr_ParcelProt`,地目代碼 'A'~'W'(排除 'I'/'O')依序對應。
    private static let parcelTypes = ["建", "田", "旱", "雜", "水", "道", "溜", "原", " ", "林", "養", "墓", "祠", "鐵", " ", "公", "堤", "池", "溝", "礦", "線", "牧", "鹽"]
    private static let arcStepDeg = 5.0
    private static let arcMaxSegments = 72

    public struct ParLayers {
        /// 宗地(多邊形,含弧線插補後的完整邊界)。
        public var parcels: Layer
        /// 界址點。
        public var boundaryPoints: Layer
        /// 控制點,來源 .ctl 不存在時為 nil。
        public var controlPoints: Layer?
        /// 都市計劃樁,來源 .upn 不存在時為 nil。
        public var urbanStakes: Layer?
    }

    public static func read(_ parURL: URL, crs: ShapefileCrs? = nil, textCharset: String.Encoding = .big5) -> ParLayers? {
        let dir = parURL.deletingLastPathComponent()
        let base = parURL.deletingPathExtension().lastPathComponent
        guard let coaURL = siblingFile(dir, base, "coa"), let bnpURL = siblingFile(dir, base, "bnp") else { return nil }
        let ctlURL = siblingFile(dir, base, "ctl")
        let upnURL = siblingFile(dir, base, "upn")

        guard let (resolvedCrs, coaPoints) = decodeCoa(coaURL, textCharset, crs),
              let parEntries = decodePar(parURL, textCharset),
              let bnpLines = try? readLines(bnpURL, encoding: textCharset) else { return nil }
        let polygons = decodeBnp(bnpLines, parEntries, coaPoints, resolvedCrs)
        if polygons.isEmpty { return nil }

        var boundary: [PointFeature] = []
        for (id, pt) in coaPoints.enumerated() {
            guard let pt, !(pt.x == 0 && pt.y == 0) else { continue }
            boundary.append(PointFeature(locate: resolvedCrs.toWgs84(pt.x, pt.y), key: String(id), fields: [String(id)]))
        }

        return ParLayers(
            parcels: Layer(name: base, polygons: polygons),
            boundaryPoints: Layer(name: "\(base)_界址點", points: boundary),
            controlPoints: decodeKeyedPoints(ctlURL, textCharset, resolvedCrs, keyStart: 0, keyLen: 8, yStart: 8, yLen: 11, xStart: 19, xLen: 10)
                .map { Layer(name: "\(base)_控制點", points: $0) },
            urbanStakes: decodeKeyedPoints(upnURL, textCharset, resolvedCrs, keyStart: 0, keyLen: 12, yStart: 12, yLen: 11, xStart: 23, xLen: 10)
                .map { Layer(name: "\(base)_都計樁", points: $0) }
        )
    }

    /// 解析界址坐標檔 COA:檔頭代碼判斷座標系統,內容依點號建立稀疏陣列(索引=點號)。
    private static func decodeCoa(_ url: URL, _ charset: String.Encoding, _ crsOverride: ShapefileCrs?) -> (ShapefileCrs, [ProjectedPoint?])? {
        guard let lines = try? readLines(url, encoding: charset), let headerLine = lines.first else { return nil }
        let header = FixedText(headerLine)
        if header.count < 13 { return nil }

        var crs = crsOverride
        if crs == nil {
            var code = Int(header.trimmed(12, 13)) ?? -1
            if code < 1 || code > 5 { code = Int(header.trimmed(min(16, header.count), min(21, header.count))) ?? -1 }
            switch code {
            case 1, 2, 3, 4: crs = .twd67 // TM2 67 / TM3 / 舊地籍坐標系 / TM6,皆歸為 TWD67
            case 5: crs = .twd97 // TM2 97
            default: crs = nil
            }
        }
        guard let resolved = crs else { return nil }

        var seen = Set<Int>()
        var entries: [(Int, ProjectedPoint)] = []
        var maxId = 0
        for rawLine in lines.dropFirst() {
            let raw = FixedText(rawLine)
            if raw.count < 38 { continue }
            guard let id = Int(raw.trimmed(0, 5)), seen.insert(id).inserted else { continue }
            guard let y = Double(raw.trimmed(6, 22)) else { continue }
            // X 欄位起點依 Y 欄位實際位數浮動(小數點是否落在絕對位置 28)。
            let k = raw[28] == "." ? 22 : 23
            guard let x = Double(raw.trimmed(k, min(k + 15, raw.count))) else { continue }
            entries.append((id, ProjectedPoint(x: x, y: y)))
            maxId = max(maxId, id)
        }
        if entries.isEmpty { return nil }

        var coaPoints = [ProjectedPoint?](repeating: nil, count: maxId + 1)
        for (id, pt) in entries where id >= 0 { coaPoints[id] = pt }
        return (resolved, coaPoints)
    }

    private struct ParEntry {
        var landId: Int
        var landKey: String
        var parcelType: String
        var areaText: String
        var labelPoint: ProjectedPoint
    }

    /// 解析宗地資料檔 PAR:地號(母-子)、地目、登記面積、標籤點;依地號排序(BNP 合併比對需要)。
    private static func decodePar(_ url: URL, _ charset: String.Encoding) -> [ParEntry]? {
        guard let lines = try? readLines(url, encoding: charset), lines.count >= 2 else { return nil }
        var seen = Set<Int>()
        var entries: [ParEntry] = []
        for rawLine in lines.dropFirst() {
            let raw = FixedText(rawLine)
            if raw.count < 61 { continue }
            guard let area = Double(raw.trimmed(12, 22)),
                  let landM = Int(raw.trimmed(22, 26)),
                  let landC = Int(raw.trimmed(26, 30)) else { continue }
            let landId = landM * 10000 + landC
            guard seen.insert(landId).inserted else { continue }

            let typeCode = Int(raw[40]?.unicodeScalars.first?.value ?? 0)
            let parcelType = (65...87).contains(typeCode) ? parcelTypes[typeCode - 65] : ""
            let y = Double(raw.trimmed(44, 53)) ?? 0
            let x = Double(raw.trimmed(53, 61)) ?? 0
            entries.append(ParEntry(landId: landId, landKey: "\(landM)-\(landC)", parcelType: parcelType,
                                    areaText: "\(area)", labelPoint: ProjectedPoint(x: x, y: y)))
        }
        if entries.isEmpty { return nil }
        return entries.sorted { $0.landId < $1.landId }
    }

    /// 解析界址檔 BNP:與已依地號排序的宗地做雙指標合併比對,找出每宗地對應的界址點序列
    /// (可能跨多列,每列最多 11 個點),組成多邊形。
    private static func decodeBnp(_ lines: [String], _ parEntries: [ParEntry], _ coaPoints: [ProjectedPoint?], _ crs: ShapefileCrs) -> [PolygonFeature] {
        if lines.count < 2 || parEntries.isEmpty { return [] }
        var polygons: [PolygonFeature] = []

        var lineIdx = 1 // 第 0 列是檔頭
        func nextLine() -> String? {
            guard lineIdx < lines.count else { return nil }
            defer { lineIdx += 1 }
            return lines[lineIdx]
        }

        var parIndex = 0
        var current = nextLine()
        outer: while let cur = current {
            var cosIds: [Int] = []
            var arcs: [Bool] = []

            // 序號(offset 8..11)非 1 代表不是新宗地起始列,資料異常保護:往後找到序號 1 為止。
            var strVal: String? = cur
            while let sv = strVal, sv.count >= 11, Int(FixedText(sv).trimmed(8, 11)) != 1 {
                strVal = nextLine()
                if strVal == nil || strVal!.count < 20 { break }
            }
            guard let sv = strVal, sv.count >= 20 else { break outer }
            let s = FixedText(sv)

            let landKey = s.sub(0, 8).replacingOccurrences(of: " ", with: "0")
            let landKeyT = FixedText(landKey)
            let landM = Int(landKeyT.trimmed(0, 4)) ?? 0
            let landC = Int(landKeyT.trimmed(4, 8)) ?? 0
            let landId = landM * 10000 + landC

            if parIndex >= parEntries.count { break outer }
            if landId < parEntries[parIndex].landId { current = nextLine(); continue outer }
            var state = landId == parEntries[parIndex].landId ? 1 : -1
            if state != 1 {
                state = -1
                while true {
                    parIndex += 1
                    if parIndex >= parEntries.count { break }
                    if landId < parEntries[parIndex].landId { state = -1; break }
                    if landId == parEntries[parIndex].landId { state = 1; break }
                }
            }
            if state == -1 { current = nextLine(); continue outer }
            if parIndex >= parEntries.count { break outer }

            let ptCount = Int(s.trimmed(11, 15)) ?? 0
            if ptCount <= 0 { current = nextLine(); continue outer }
            let rowCount = (ptCount - ((ptCount - 1) % 11)) / 11 + 1

            func readGroups(_ line: FixedText, _ count: Int) {
                for g in 0..<max(0, count) {
                    let start = 15 + g * 6
                    if start + 6 > line.count { break }
                    let arcChar = line[start]
                    guard let id = Int(line.trimmed(start + 1, start + 6)) else { continue }
                    cosIds.append(id)
                    arcs.append(arcChar == "+" || arcChar == "-")
                }
            }

            func continuationMatches(_ line: FixedText, _ seq: Int) -> Bool {
                line.count >= 11 && line.sub(0, 8).replacingOccurrences(of: " ", with: "0") == landKey && Int(line.trimmed(8, 11)) == seq
            }

            if rowCount == 1 {
                readGroups(s, ptCount)
            } else {
                readGroups(s, 11)
                var j = 1
                while j < rowCount - 1 {
                    guard let next = nextLine() else { break }
                    let n = FixedText(next)
                    if continuationMatches(n, j + 1) { readGroups(n, 11) }
                    j += 1
                }
                if let last = nextLine() {
                    let l = FixedText(last)
                    if continuationMatches(l, rowCount) { readGroups(l, ptCount - 11 * (rowCount - 1)) }
                }
            }

            if !cosIds.isEmpty,
               let pg = buildPolygon(parEntries.indices.contains(parIndex) ? parEntries[parIndex] : nil, cosIds, arcs, coaPoints, crs) {
                polygons.append(pg)
            }
            current = nextLine()
        }
        return polygons
    }

    /// 依界址點序列組出多邊形;弧線標記點會用前後點內插出平滑曲線。
    private static func buildPolygon(_ parEntry: ParEntry?, _ cosIdsIn: [Int], _ arcsIn: [Bool], _ coaPoints: [ProjectedPoint?], _ crs: ShapefileCrs) -> PolygonFeature? {
        guard let parEntry, !arcsIn.isEmpty else { return nil }
        var cosIds = cosIdsIn
        var arcs = arcsIn

        func point(_ id: Int?) -> ProjectedPoint? {
            guard let id, coaPoints.indices.contains(id) else { return nil }
            return coaPoints[id]
        }

        // 首尾點若標記為弧,需借用另一端的點才能湊出完整的三點弧。
        if arcs[0] {
            cosIds.insert(cosIds[arcs.count - 1], at: 0)
            arcs.insert(false, at: 0)
        }
        if arcs[arcs.count - 1] {
            cosIds.append(cosIds[0])
            arcs.append(false)
        }

        var projected: [ProjectedPoint] = []
        var usedIds: [Int] = []
        var i = 0
        while i < cosIds.count {
            let id = cosIds[i]
            guard let pt = point(id), !(pt.x == 0 && pt.y == 0) else { i += 1; continue }
            if arcs[i] {
                let prev = point(i - 1 >= 0 ? cosIds[i - 1] : nil)
                let next = point(i + 1 < cosIds.count ? cosIds[i + 1] : nil)
                if let prev, let next {
                    let arcPts = interpolateArc(prev, pt, next)
                    if arcPts.count > 2 { projected.append(contentsOf: arcPts[1..<(arcPts.count - 1)]) }
                }
            } else {
                projected.append(pt)
            }
            usedIds.append(id)
            i += 1
        }
        if projected.count < 3 { return nil }

        return PolygonFeature(
            rings: [projected.map { crs.toWgs84($0.x, $0.y) }],
            labelPoint: crs.toWgs84(parEntry.labelPoint.x, parEntry.labelPoint.y),
            key: parEntry.landKey,
            fields: [parEntry.landKey, parEntry.parcelType, parEntry.areaText, usedIds.map(String.init).joined(separator: ",")]
        )
    }

    /// 以 p1(起點)/p2(弧上一點)/p3(終點)求外接圓並依圓心角等分取樣;三點共線時退回折線。
    private static func interpolateArc(_ p1: ProjectedPoint, _ p2: ProjectedPoint, _ p3: ProjectedPoint) -> [ProjectedPoint] {
        let d = 2 * (p1.x * (p2.y - p3.y) + p2.x * (p3.y - p1.y) + p3.x * (p1.y - p2.y))
        if abs(d) < 1e-9 { return [p1, p2, p3] }

        let p1sq = p1.x * p1.x + p1.y * p1.y
        let p2sq = p2.x * p2.x + p2.y * p2.y
        let p3sq = p3.x * p3.x + p3.y * p3.y
        let cx = (p1sq * (p2.y - p3.y) + p2sq * (p3.y - p1.y) + p3sq * (p1.y - p2.y)) / d
        let cy = (p1sq * (p3.x - p2.x) + p2sq * (p1.x - p3.x) + p3sq * (p2.x - p1.x)) / d
        let radius = hypot(p1.x - cx, p1.y - cy)

        let a1 = atan2(p1.y - cy, p1.x - cx)
        let a2 = atan2(p2.y - cy, p2.x - cx)
        let a3 = atan2(p3.y - cy, p3.x - cx)

        func sweepFrom(_ from: Double, _ to: Double) -> Double {
            var s = to - from
            while s < 0 { s += 2 * .pi }
            while s >= 2 * .pi { s -= 2 * .pi }
            return s
        }

        let sweepToMid = sweepFrom(a1, a2)
        let sweepToEnd = sweepFrom(a1, a3)
        // 逆時針先到 mid 再到 end 才是正確方向,否則取反方向(順時針,掃描角為負)。
        let totalSweep = sweepToMid < sweepToEnd ? sweepToEnd : sweepToEnd - 2 * .pi

        let segments = min(max(Int((abs(totalSweep) / (arcStepDeg * .pi / 180)).rounded()), 2), arcMaxSegments)
        var result = [p1]
        for k in 1..<segments {
            let angle = a1 + totalSweep * (Double(k) / Double(segments))
            result.append(ProjectedPoint(x: cx + radius * cos(angle), y: cy + radius * sin(angle)))
        }
        result.append(p3)
        return result
    }

    /// CTL/UPN 共用的「固定寬度 key+Y+X」單點圖層解析(略過檔頭第一列)。
    private static func decodeKeyedPoints(
        _ url: URL?, _ charset: String.Encoding, _ crs: ShapefileCrs,
        keyStart: Int, keyLen: Int, yStart: Int, yLen: Int, xStart: Int, xLen: Int
    ) -> [PointFeature]? {
        guard let url, let lines = try? readLines(url, encoding: charset), lines.count >= 2 else { return nil }
        var points: [PointFeature] = []
        for rawLine in lines.dropFirst() {
            let raw = FixedText(rawLine)
            if raw.count < xStart + xLen { continue }
            let key = raw.trimmed(keyStart, keyStart + keyLen)
            guard let y = Double(raw.trimmed(yStart, yStart + yLen)), let x = Double(raw.trimmed(xStart, xStart + xLen)) else { continue }
            // 任一座標為 0 的是沒有座標的佔位資料(真實 BD3304.CTL 有 X=0.000 的控制點),不是有效點位;
            // 不濾掉會被換算到經度 119° 外海,把圖層範圍撐大。(Android 版只濾了界址點,控制點/都計樁漏了)
            if x == 0 || y == 0 { continue }
            points.append(PointFeature(locate: crs.toWgs84(x, y), key: key, fields: [key]))
        }
        return points.isEmpty ? nil : points
    }
}
