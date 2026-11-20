import CoordSys
import Foundation
import MapModel
import Survey

/// 圖層裡可被搜尋/放樣/定位的一個圖徵(點、線的第一個 part、面的第一個環)。
struct FeatureCandidate: Identifiable {
    enum Kind { case point, line, polygon }

    let id = UUID()
    let layerName: String
    let label: String
    let kind: Kind
    let vertices: [LatLon]
    /// 屬性欄位(SHP 的 DBF 值等)。
    let fields: [String]
    /// 導航目的地:點是它自己;線是外框中心;面優先用標籤點,沒有才用外框中心。
    let naviTarget: LatLon
    /// 「定位」用的顯示範圍(單點或很短的線至少有最小展開範圍)。
    let locateBounds: LatLonBounds

    var stakeoutMode: StakeoutMode {
        switch kind {
        case .point: return .point
        case .line: return .line
        case .polygon: return .polygon
        }
    }

    /// 屬性摘要(略過空值與與名稱重複者,最多 3 個)。
    var attributeSummary: String {
        fields.filter { !$0.isEmpty && $0 != label }.prefix(3).joined(separator: " | ")
    }
}

enum FeatureIndex {
    /// 候選過多時的上限(數萬筆地籍多邊形),以搜尋縮小範圍。
    static let maxCandidates = 20_000
    /// 約 90 公尺(中緯度),單點/短線放大時的最小顯示範圍。
    static let minLocateSpanDeg = 0.0008

    nonisolated static func build(_ layers: [Layer]) -> [FeatureCandidate] {
        var out: [FeatureCandidate] = []
        for layer in layers {
            for (i, pt) in layer.points.enumerated() where out.count < maxCandidates {
                out.append(FeatureCandidate(layerName: layer.name, label: pt.key ?? String(localized: "點\(i + 1)"), kind: .point, vertices: [pt.locate],
                                            fields: pt.fields, naviTarget: pt.locate, locateBounds: padded(bounds(of: [pt.locate]))))
            }
            for (i, ln) in layer.lines.enumerated() where out.count < maxCandidates {
                guard let part = ln.parts.first, part.count >= 2 else { continue }
                let b = bounds(of: part)
                out.append(FeatureCandidate(layerName: layer.name, label: ln.key ?? String(localized: "線\(i + 1)"), kind: .line, vertices: part,
                                            fields: ln.fields, naviTarget: center(of: b), locateBounds: padded(b)))
            }
            for (i, pg) in layer.polygons.enumerated() where out.count < maxCandidates {
                guard var ring = pg.rings.first else { continue }
                if ring.count > 1, ring.first == ring.last { ring.removeLast() } // 閉合環的重複終點不重複放樣
                guard ring.count >= 3 else { continue }
                let b = bounds(of: ring)
                out.append(FeatureCandidate(layerName: layer.name, label: pg.key ?? String(localized: "面\(i + 1)"), kind: .polygon, vertices: ring,
                                            fields: pg.fields, naviTarget: pg.labelPoint ?? center(of: b), locateBounds: padded(b)))
            }
        }
        return out
    }

    /// 關鍵字比對(不分大小寫):名稱、圖層名稱、任一屬性欄位包含即符合。
    static func matches(_ c: FeatureCandidate, query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return true }
        return c.label.localizedCaseInsensitiveContains(q)
            || c.layerName.localizedCaseInsensitiveContains(q)
            || c.fields.contains { $0.localizedCaseInsensitiveContains(q) }
    }

    static func bounds(of pts: [LatLon]) -> LatLonBounds {
        var b = LatLonBounds(minLon: .infinity, minLat: .infinity, maxLon: -.infinity, maxLat: -.infinity)
        for p in pts {
            b.minLon = min(b.minLon, p.lonDeg); b.maxLon = max(b.maxLon, p.lonDeg)
            b.minLat = min(b.minLat, p.latDeg); b.maxLat = max(b.maxLat, p.latDeg)
        }
        return b
    }

    static func center(of b: LatLonBounds) -> LatLon {
        LatLon(lonDeg: (b.minLon + b.maxLon) / 2, latDeg: (b.minLat + b.maxLat) / 2)
    }

    static func padded(_ b: LatLonBounds) -> LatLonBounds {
        let lonPad = max(minLocateSpanDeg - (b.maxLon - b.minLon), 0) / 2
        let latPad = max(minLocateSpanDeg - (b.maxLat - b.minLat), 0) / 2
        return LatLonBounds(minLon: b.minLon - lonPad, minLat: b.minLat - latPad, maxLon: b.maxLon + lonPad, maxLat: b.maxLat + latPad)
    }
}
