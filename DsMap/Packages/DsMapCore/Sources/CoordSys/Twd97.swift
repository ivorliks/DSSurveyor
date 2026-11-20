import Foundation

/// TWD97(2 度分帶,含離島)與 WGS84 互轉,以及與 TWD67 的四參數平面轉換。
/// 本島中央經線 121°、離島 119°,公式相同,以中央經線為參數。
public enum Twd97 {
    private static let aWgs84 = 6378137.0
    private static let ee = 0.0066943799893122479
    private static let k0 = 0.9999
    private static let falseEasting = 250000.0

    public static let centralMeridianMain = 121.0
    public static let centralMeridianOutlying = 119.0

    /// WGS84 經緯度 -> TWD97 2 度分帶投影座標。
    public static func fromWgs84(_ ll: LatLon, centralMeridianDeg: Double = centralMeridianMain) -> ProjectedPoint {
        let lon0 = toRadians(centralMeridianDeg)
        let lonr = toRadians(ll.lonDeg)
        let latr = toRadians(ll.latDeg)

        let e2 = ee / (1 - ee)
        let nu = aWgs84 / sqrt(1 - ee * pow(sin(latr), 2))
        let p = lonr - lon0

        let a = 6367449.1458247406
        let b = 16038.508660986079
        let c = 16.832613258969694
        let d = 0.021984404054382942
        let e = 0.00031270521514912403

        let s = a * latr - b * sin(2 * latr) + c * sin(4 * latr) - d * sin(6 * latr) + e * sin(8 * latr)
        let k1 = s * k0
        let k2 = k0 * nu * sin(2 * latr) / 4.0
        let k3 = (k0 * nu * sin(latr) * pow(cos(latr), 3) / 24.0) *
            (5 - pow(tan(latr), 2) + 9 * e2 * pow(cos(latr), 2) + 4 * pow(e2, 2) * pow(cos(latr), 4))
        let y = k1 + k2 * pow(p, 2) + k3 * pow(p, 4)
        let k4 = k0 * nu * cos(latr)
        let k5 = (k0 * nu * pow(cos(latr), 3) / 6.0) * (1 - pow(tan(latr), 2) + e2 * pow(cos(latr), 2))
        let x = k4 * p + k5 * pow(p, 3) + falseEasting

        return ProjectedPoint(x: x, y: y, z: ll.altM)
    }

    /// TWD97 2 度分帶投影座標 -> WGS84 經緯度。
    public static func toWgs84(_ pt: ProjectedPoint, centralMeridianDeg: Double = centralMeridianMain) -> LatLon {
        let x = pt.x - falseEasting
        let y = pt.y

        let m = y / k0
        let mu = m / 6367449.1459621415

        let j1 = 0.0025188265840777112
        let j2 = 0.0000037009490347008103
        let j3 = 0.0000000074478137647276506
        let j4 = 0.00000000001703599323012904

        let fp = mu + j1 * sin(2 * mu) + j2 * sin(4 * mu) + j3 * sin(6 * mu) + j4 * sin(8 * mu)

        let e2 = 0.0067394967414360352
        // Snyder C1 = e'² cos²φ1(原本誤寫成 (e' cosφ1)²,反算經度在分帶邊緣差約 2.5 公分)
        let c1 = e2 * pow(cos(fp), 2)
        let t1 = pow(tan(fp), 2)
        let r1 = 6335439.3272981085 / pow(1 - ee * pow(sin(fp), 2), 1.5)
        let n1 = aWgs84 / pow(1 - ee * pow(sin(fp), 2), 0.5)

        let d = x / (n1 * k0)

        let q1 = n1 * tan(fp) / r1
        let q2 = pow(d, 2) / 2.0
        let q3 = (5 + 3 * t1 + 10 * c1 - 4 * pow(c1, 2) - 9 * e2) * pow(d, 4) / 24.0
        let q4 = (61 + 90 * t1 + 298 * c1 + 45 * pow(t1, 2) - 3 * pow(c1, 2) - 252 * e2) * pow(d, 6) / 720.0
        let lat = fp - q1 * (q2 - q3 + q4)

        let q5 = d
        let q6 = (1 + 2 * t1 + c1) * pow(d, 3) / 6
        let q7 = (5 - 2 * c1 + 28 * t1 - 3 * pow(c1, 2) + 8 * e2 + 24 * pow(t1, 2)) * pow(d, 5) / 120.0
        let lon = centralMeridianDeg + toDegrees((q5 - q6 + q7) / cos(fp))

        return LatLon(lonDeg: lon, latDeg: toDegrees(lat), altM: pt.z)
    }

    // TWD67 -> TWD97 四參數(常用公告值);反向以同一組參數精確求逆,確保來回一致。
    private static let twd67Dx = 807.8
    private static let twd67Dy = -248.6
    private static let twd67A1 = 1 + 0.00001549
    private static let twd67B = 0.000006521

    /// TWD67 → TWD97 四參數寫成平面仿射(給 `CoordinateSystem.twd67TM2` 用;x = 東、y = 北)。
    public static let twd67ToTwd97Affine = PlanarAffine(m11: twd67A1, m12: twd67B, m21: twd67B, m22: twd67A1,
                                                        tE: twd67Dx, tN: twd67Dy)

    /// TWD97 2 度分帶 -> TWD67(GRS67) 2 度分帶,4 參數平面轉換(fromTwd67 的精確反函數)。
    public static func toTwd67(_ pt97: ProjectedPoint) -> ProjectedPoint {
        let u = pt97.x - twd67Dx
        let v = pt97.y - twd67Dy
        let det = twd67A1 * twd67A1 - twd67B * twd67B
        return ProjectedPoint(x: (twd67A1 * u - twd67B * v) / det, y: (twd67A1 * v - twd67B * u) / det, z: pt97.z)
    }

    /// TWD67(GRS67) 2 度分帶 -> TWD97 2 度分帶,4 參數平面轉換。
    public static func fromTwd67(_ pt67: ProjectedPoint) -> ProjectedPoint {
        return ProjectedPoint(
            x: pt67.x * twd67A1 + twd67B * pt67.y + twd67Dx,
            y: pt67.y * twd67A1 + twd67B * pt67.x + twd67Dy,
            z: pt67.z)
    }
}
