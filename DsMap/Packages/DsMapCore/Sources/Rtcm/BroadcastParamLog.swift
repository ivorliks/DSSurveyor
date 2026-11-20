import CoordSys
import Foundation

/// NTRIP 錄製時附帶的 CSV:每次回報 GGA、每次廣播參數改變各記一列,
/// 用來對照「參數隨位置怎麼變」(VRS 依回報位置產生 1021/1023/1025)。
public enum BroadcastParamLog {
    public enum Event: String, Sendable {
        /// 回報概略位置給 caster。
        case gga
        /// 廣播參數組(fingerprint)改變。
        case params
    }

    public static let header = [
        "utc", "event", "lat", "lon", "h", "fix", "fingerprint", "source", "target",
        "dX", "dY", "dZ", "rX_arcsec", "rY_arcsec", "rZ_arcsec", "scale_ppm",
        "target_a", "target_invf",
        "proj_type", "lat0", "lon0", "k0", "false_e", "false_n",
        "grid_lat0", "grid_lon0", "grid_dlat", "grid_dlon", "grid_mean_h", "grid_covers",
        "msg_counts",
    ].joined(separator: ",")

    public static func row(event: Event, utc: Date, position: LatLon?, fixQuality: Int?,
                           state: RtcmTransformState?, messageCounts: [Int: Int]) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var cols = [f.string(from: utc), event.rawValue]
        cols += position.map { [num($0.latDeg, 9), num($0.lonDeg, 9), num($0.altM, 3)] } ?? ["", "", ""]
        cols.append(fixQuality.map(String.init) ?? "")
        if let s = state {
            let h = s.helmert
            let arcsec = 180 / Double.pi * 3600
            cols += [s.fingerprint, quote(h.sourceName), quote(h.targetName),
                     num(h.dXm, 3), num(h.dYm, 3), num(h.dZm, 3),
                     num(h.rXRad * arcsec, 5), num(h.rYRad * arcsec, 5), num(h.rZRad * arcsec, 5), num(h.scalePpm, 5)]
            cols += h.targetEllipsoid.map { [num($0.a, 3), num($0.a / ($0.a - $0.b), 9)] } ?? ["", ""]
            if let p = s.projection {
                cols += [String(p.projectionType), num(p.latitudeOfOriginDeg, 9), num(p.longitudeOfOriginDeg, 9),
                         num(p.scaleFactor, 10), num(p.falseEasting, 3), num(p.falseNorthing, 3)]
            } else {
                cols += Array(repeating: "", count: 6)
            }
            if let g = s.grid {
                cols += [num(g.originLatDeg, 6), num(g.originLonDeg, 6), num(g.deltaNsDeg, 6), num(g.deltaEwDeg, 6), num(g.meanHeightM, 3),
                         position.map { s.gridCovers($0) ? "1" : "0" } ?? ""]
            } else {
                cols += Array(repeating: "", count: 6)
            }
        } else {
            cols += Array(repeating: "", count: 24)
        }
        cols.append(messageCounts.sorted { $0.key < $1.key }.map { "\($0.key)x\($0.value)" }.joined(separator: " "))
        return cols.joined(separator: ",")
    }

    private static func num(_ v: Double, _ digits: Int) -> String { String(format: "%.\(digits)f", v) }

    private static func quote(_ s: String) -> String {
        s.contains(",") || s.contains("\"") ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
    }
}
