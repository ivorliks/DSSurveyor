import CoordSys
import Foundation

/// 直線截點法:在兩已知點之間的線段上等分或等距內插中間點(原版標示「後方交會」,實際為線段取點)。
public enum CogoLineSubdivisionCalculator {

    /// 把 p1→p2 等分成 `count` 份,回傳中間的 count-1 個點(不含兩端點)。
    public static func byCount(_ p1: LatLon, _ p2: LatLon, count: Int) -> [LatLon] {
        if count < 2 { return [] }
        let a = Twd97.fromWgs84(p1)
        let b = Twd97.fromWgs84(p2)
        let len12 = hypot(b.x - a.x, b.y - a.y)
        let ang12 = atan2(b.y - a.y, b.x - a.x)
        let step = len12 / Double(count)
        let c1 = step * cos(ang12)
        let s1 = step * sin(ang12)
        return (1..<count).map { i in
            Twd97.toWgs84(ProjectedPoint(x: a.x + c1 * Double(i), y: a.y + s1 * Double(i)))
        }
    }

    /// 沿 p1→p2 每隔 `intervalM` 公尺取一點,直到超過線段長度為止(不含兩端點)。
    public static func byInterval(_ p1: LatLon, _ p2: LatLon, intervalM: Double) -> [LatLon] {
        if intervalM <= 0 { return [] }
        let a = Twd97.fromWgs84(p1)
        let b = Twd97.fromWgs84(p2)
        let len12 = hypot(b.x - a.x, b.y - a.y)
        let ang12 = atan2(b.y - a.y, b.x - a.x)
        let c1 = intervalM * cos(ang12)
        let s1 = intervalM * sin(ang12)
        var result: [LatLon] = []
        var i = 1
        while intervalM * Double(i) < len12 {
            result.append(Twd97.toWgs84(ProjectedPoint(x: a.x + c1 * Double(i), y: a.y + s1 * Double(i))))
            i += 1
        }
        return result
    }
}
