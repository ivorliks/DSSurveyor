import CoordSys
import Foundation

/// 地圖量距/量面積(頂點投影到 TWD97 後以平面幾何計算)。
public enum MeasureCalculator {
    /// 逐段歐式距離加總;少於 2 點回傳 0。
    public static func lineDistanceM(_ points: [LatLon]) -> Double {
        if points.count < 2 { return 0 }
        let p = points.map { Twd97.fromWgs84($0) }
        var total = 0.0
        for i in 1..<p.count { total += hypot(p[i].x - p[i - 1].x, p[i].y - p[i - 1].y) }
        return total
    }

    /// 鞋帶公式,自動視為封閉多邊形;少於 3 點回傳 0。
    public static func polygonAreaM2(_ points: [LatLon]) -> Double {
        if points.count < 3 { return 0 }
        let p = points.map { Twd97.fromWgs84($0) }
        var sum = 0.0
        for i in p.indices {
            let a = p[i]
            let b = p[(i + 1) % p.count]
            sum += a.x * b.y - b.x * a.y
        }
        return abs(sum) / 2.0
    }
}
