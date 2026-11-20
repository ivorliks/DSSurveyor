import CoordSys
import Foundation

public struct StakeOutResult: Equatable, Sendable {
    public var distanceM: Double
    /// 方位角 0..360,0 為正北,順時針。
    public var bearingDeg: Double
    /// 目標相對目前位置的東向偏移(公尺),正值代表目標在東邊。
    public var eastOffsetM: Double
    /// 目標相對目前位置的北向偏移(公尺)。
    public var northOffsetM: Double
}

/// 放樣成果:實測點相對設計點的偏差(實測 − 設計)。
public struct StakeoutDeviation: Equatable, Codable, Sendable {
    public var targetName: String
    public var design: LatLon
    /// 東/北偏差(公尺),正值代表實測點在設計點的東/北邊。
    public var eastM: Double
    public var northM: Double
    /// 挖填(公尺)= 設計高 − 實測地面高;正值為填、負值為挖。沒有設計高時為 nil。
    public var cutFillM: Double?

    public var horizontalM: Double { hypot(eastM, northM) }

    public init(targetName: String, design: LatLon, eastM: Double, northM: Double, cutFillM: Double?) {
        self.targetName = targetName
        self.design = design
        self.eastM = eastM
        self.northM = northM
        self.cutFillM = cutFillM
    }
}

/// 放樣導航:目前位置到目標點的水平距離與方位角(以 TWD97 投影後做平面計算)。
public enum StakeOutCalculator {
    public static func calculate(current: LatLon, target: LatLon) -> StakeOutResult {
        let a = Twd97.fromWgs84(current)
        let b = Twd97.fromWgs84(target)
        let dx = b.x - a.x
        let dy = b.y - a.y
        var bearing = atan2(dx, dy) * 180 / .pi
        if bearing < 0 { bearing += 360 }
        return StakeOutResult(distanceM: hypot(dx, dy), bearingDeg: bearing, eastOffsetM: dx, northOffsetM: dy)
    }

    /// 地面高 = 天線高程 − 桿高;挖填 = 設計高 − 地面高。
    public static func cutFill(antennaAltM: Double, poleHeightM: Double, designHeightM: Double?) -> Double? {
        designHeightM.map { $0 - (antennaAltM - poleHeightM) }
    }

    /// 記錄放樣點時的偏差。`measured` 為天線位置(高程為天線正高)。
    public static func deviation(measured: LatLon, poleHeightM: Double, target: StakeoutTarget) -> StakeoutDeviation {
        let r = calculate(current: measured, target: target.current)
        return StakeoutDeviation(
            targetName: target.progress.map { "\(target.name) #\($0.index)" } ?? target.name,
            design: target.current,
            eastM: -r.eastOffsetM, northM: -r.northOffsetM,
            cutFillM: cutFill(antennaAltM: measured.altM, poleHeightM: poleHeightM, designHeightM: target.designHeightM))
    }
}
