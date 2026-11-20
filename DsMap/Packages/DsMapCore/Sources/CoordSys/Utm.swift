import Foundation

/// WGS84 經緯度與 UTM 互轉(USGS Bulletin 1532,含 Norway/Svalbard 分帶例外)。
public enum Utm {
    private static let aWgs84 = 6378137.0
    private static let ee = 0.00669437999014132
    private static let ee2 = 0.00673949674227643
    private static let k0 = 0.9996

    public struct Result: Equatable, Sendable {
        public let point: ProjectedPoint
        public let zone: Int
    }

    /// 依經緯度決定 UTM 分帶(含 Norway/Svalbard 例外)。
    public static func zone(for ll: LatLon) -> Int {
        let lon = ll.lonDeg - Double(Int((ll.lonDeg + 180) / 360)) * 360.0
        let lat = ll.latDeg
        var zone = Int((lon + 186) / 6)
        if lat >= 56.0 && lat < 64.0 && lon >= 3.0 && lon < 12.0 { zone = 32 }
        if lat >= 72.0 && lat < 84.0 {
            if lon >= 0.0 && lon < 9.0 { zone = 31 }
            else if lon >= 9.0 && lon < 21.0 { zone = 33 }
            else if lon >= 21.0 && lon < 33.0 { zone = 35 }
            else if lon >= 33.0 && lon < 42.0 { zone = 37 }
        }
        return zone
    }

    public static func fromWgs84(_ ll: LatLon) -> Result {
        let zone = zone(for: ll)
        return Result(point: fromWgs84(ll, zone: zone), zone: zone)
    }

    /// 以指定分帶投影(一個作業區內的多個點必須共用同一分帶,否則跨帶時座標不連續)。
    public static func fromWgs84(_ ll: LatLon, zone: Int) -> ProjectedPoint {
        var lon = ll.lonDeg
        let lat = ll.latDeg
        lon -= Double(Int((ll.lonDeg + 180) / 360)) * 360.0

        let latRad = toRadians(lat)
        let lonRad = toRadians(lon)
        let lonOriginRad = toRadians(Double(zone) * 6 - 183.0)

        let n = aWgs84 / sqrt(1 - ee * pow(sin(latRad), 2))
        let t = pow(tan(latRad), 2)
        let c = ee2 * pow(cos(latRad), 2)
        let a = cos(latRad) * (lonRad - lonOriginRad)
        let m = 6367449.14596082 * latRad - 16038.5083331556 * sin(2 * latRad) +
            16.8322007280688 * sin(4 * latRad) - 0.0218007662126218 * sin(6 * latRad)

        let x = k0 * n * (a + (1 - t + c) * pow(a, 3) / 6 +
            (5 - 18 * t + t * t + 72 * c - 58 * ee2) * pow(a, 5) / 120) + 500000.0
        let y = k0 * (m + n * tan(latRad) * (pow(a, 2) / 2 +
            (5 - t + 9 * c + 4 * c * c) * pow(a, 4) / 24 +
            (61 - 58 * t + t * t + 600 * c - 330 * ee2) * pow(a, 6) / 720))

        return ProjectedPoint(x: x, y: y, z: ll.altM)
    }

    public static func toWgs84(_ pt: ProjectedPoint, zone: Int) -> LatLon {
        let x = pt.x - 500000.0
        let y = pt.y
        let lonOrigin = Double(zone) * 6 - 183.0

        let m = y / k0
        let mu = m / 6367449.14596082
        let phi1 = mu + 0.00251882658439068 * sin(2 * mu) +
            0.00000370094903562051 * sin(4 * mu) +
            0.00000000744781376750388 * sin(6 * mu)

        let v = 1 - ee * pow(sin(phi1), 2)
        let n1 = aWgs84 / sqrt(v)
        let t1 = pow(tan(phi1), 2)
        let c1 = ee2 * pow(cos(phi1), 2)
        let r1 = 6335439.32729282 / pow(v, 1.5)
        let d = x / (n1 * k0)

        let lat = phi1 - (n1 * tan(phi1) / r1) *
            (pow(d, 2) / 2 - (5 + 3 * t1 + 10 * c1 - 4 * c1 * c1 - 9 * ee2) * pow(d, 4) / 24 +
                (61 + 90 * t1 + 298 * c1 + 45 * t1 * t1 - 252 * ee2 - 3 * c1 * c1) * pow(d, 6) / 720)
        let lon = (d - (1 + 2 * t1 + c1) * pow(d, 3) / 6 +
            (5 - 2 * c1 + 28 * t1 - 3 * c1 * c1 + 8 * ee2 + 24 * t1 * t1) * pow(d, 5) / 120) / cos(phi1)

        return LatLon(lonDeg: lonOrigin + toDegrees(lon), latDeg: toDegrees(lat), altM: pt.z)
    }
}
