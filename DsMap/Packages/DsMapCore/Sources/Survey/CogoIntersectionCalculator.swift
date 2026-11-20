import CoordSys
import Foundation

/// COGO 交會法:兩已知點各自觀測同一目標點(對應原 `Survey_TS.cal_Intersection()`)。
public enum CogoIntersectionCalculator {

    /// 距離-距離(交弧法)。距離不合三角不等式回傳空陣列;否則永遠回傳兩個候選點,由人工判斷取哪一個。
    public static func byDistances(_ p1: LatLon, _ p2: LatLon, _ d1: Double, _ d2: Double) -> [LatLon] {
        let a = Twd97.fromWgs84(p1)
        let b = Twd97.fromWgs84(p2)
        let len12 = hypot(b.x - a.x, b.y - a.y)
        if len12 <= 0 || len12 > d1 + d2 || d1 > len12 + d2 || d2 > len12 + d1 { return [] }

        let lenCir = (len12 + d1 + d2) / 2
        let areaSq = lenCir * (lenCir - len12) * (lenCir - d1) * (lenCir - d2)
        if areaSq < 0 { return [] }
        let area = sqrt(areaSq)
        let vv1 = len12 * len12
        let vv2 = d2 * d2 - d1 * d1

        let p1x = (a.x + b.x) / 2 + (a.x - b.x) * vv2 / (2 * vv1) - 2 * area * (a.y - b.y) / vv1
        let p1y = (a.y + b.y) / 2 + (a.y - b.y) * vv2 / (2 * vv1) + 2 * area * (a.x - b.x) / vv1
        let p2x = (a.x + b.x) / 2 + (a.x - b.x) * vv2 / (2 * vv1) + 2 * area * (a.y - b.y) / vv1
        let p2y = (a.y + b.y) / 2 + (a.y - b.y) * vv2 / (2 * vv1) - 2 * area * (a.x - b.x) / vv1

        return [Twd97.toWgs84(ProjectedPoint(x: p1x, y: p1y)), Twd97.toWgs84(ProjectedPoint(x: p2x, y: p2y))]
    }

    /// 角度-角度(古典兩點交會法)。角度為 0/180 度或範圍矛盾回傳 nil。
    public static func byAngles(_ p1: LatLon, _ p2: LatLon, _ angle1Deg: Double, _ angle2Deg: Double) -> LatLon? {
        func norm(_ v: Double) -> Double { (v.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) }
        let v1 = norm(angle1Deg)
        let v2 = norm(angle2Deg)
        if v1.truncatingRemainder(dividingBy: 180) == 0 || v2.truncatingRemainder(dividingBy: 180) == 0 { return nil }
        if v1 < 180 && v2 <= 180 + v1 { return nil }
        if v1 > 180 && v2 >= v1 - 180 { return nil }

        let a = Twd97.fromWgs84(p1)
        let b = Twd97.fromWgs84(p2)
        let s1 = 1 / tan(v1 * .pi / 180)
        let s2 = 1 / tan(-v2 * .pi / 180)
        let x = (b.y - a.y + a.x * s2 + b.x * s1) / (s1 + s2)
        let y = (a.x - b.x + a.y * s2 + b.y * s1) / (s1 + s2)
        return Twd97.toWgs84(ProjectedPoint(x: x, y: y))
    }
}
