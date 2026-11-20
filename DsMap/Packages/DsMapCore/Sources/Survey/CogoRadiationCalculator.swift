import CoordSys
import Foundation

/// COGO 極坐標法(光線法):已知站點+後視點,加上觀測水平角(從後視方向順時針轉到目標)+水平距,算目標點座標。
public enum CogoRadiationCalculator {
    public static func calculate(station: LatLon, backsight: LatLon, observedAngleDeg: Double, distanceM: Double) -> LatLon {
        let s = Twd97.fromWgs84(station)
        let b = Twd97.fromWgs84(backsight)
        var bearingToBacksight = atan2(b.x - s.x, b.y - s.y) * 180 / .pi
        if bearingToBacksight < 0 { bearingToBacksight += 360 }
        // 方位角與水平角皆為順時針增加,所以是「加」。
        let target = Polar.forward(from: s, bearingDeg: bearingToBacksight + observedAngleDeg, distanceM: distanceM)
        return Twd97.toWgs84(target)
    }
}
