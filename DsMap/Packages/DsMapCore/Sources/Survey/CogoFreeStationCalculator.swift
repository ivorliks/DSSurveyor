import CoordSys
import Foundation

/// 一筆自由設站觀測:對一個已知點的水平角讀數(儀器隨意歸零)、垂直角(0=水平視線)、斜距。
public struct FreeStationObservation: Equatable, Sendable {
    public var knownPoint: LatLon
    public var horizontalAngleDeg: Double
    public var verticalAngleDeg: Double
    public var slopeDistanceM: Double

    public init(knownPoint: LatLon, horizontalAngleDeg: Double, verticalAngleDeg: Double = 0, slopeDistanceM: Double) {
        self.knownPoint = knownPoint
        self.horizontalAngleDeg = horizontalAngleDeg
        self.verticalAngleDeg = verticalAngleDeg
        self.slopeDistanceM = slopeDistanceM
    }
}

public struct FreeStationResult: Equatable, Sendable {
    public var stationPosition: LatLon
    /// 儀器水平角零方向的真方位角(度,0=正北順時針)。
    public var orientationDeg: Double
    /// 已知點反算誤差 RMS(公尺)。
    public var rmsErrorM: Double
    public var pointCount: Int
}

/// COGO 自由設站:在未知點架站,觀測 ≥2 個已知點,以最小平方解出設站點座標+方位角
/// (不同於原版只用前兩點,這裡所有已知點都參與平差)。
public enum CogoFreeStationCalculator {

    public static func solve(_ observations: [FreeStationObservation]) -> FreeStationResult? {
        if observations.count < 2 { return nil }

        let locals = observations.map { obs -> ProjectedPoint in
            let horizontalDist = obs.slopeDistanceM * cos(obs.verticalAngleDeg * .pi / 180)
            let rad = obs.horizontalAngleDeg * .pi / 180
            return ProjectedPoint(x: horizontalDist * sin(rad), y: horizontalDist * cos(rad))
        }
        let globals = observations.map { Twd97.fromWgs84($0.knownPoint) }

        guard let fit = Similarity2D.solve(sources: locals, targets: globals) else { return nil }
        let stationGlobal = fit.apply(ProjectedPoint(x: 0, y: 0))

        var sumSq = 0.0
        for i in observations.indices {
            let p = fit.apply(locals[i])
            let dx = p.x - globals[i].x
            let dy = p.y - globals[i].y
            sumSq += dx * dx + dy * dy
        }
        let rms = (sumSq / Double(observations.count)).squareRoot()

        // Similarity2D 用數學逆時針旋轉,局部水平角為順時針慣例,故真方位角是 -rotation。
        let neg = -fit.rotationDeg
        let orientation = (neg.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)

        return FreeStationResult(
            stationPosition: Twd97.toWgs84(stationGlobal),
            orientationDeg: orientation,
            rmsErrorM: rms,
            pointCount: observations.count
        )
    }
}
