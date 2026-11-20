import CoordSys
import Gnss
import Foundation

public enum AverageResult: Equatable {
    /// 收集中,`samplesSoFar` 是目前視窗內已有幾筆。
    case collecting(samplesSoFar: Int)
    /// 平均差已達門檻,`averagedFix` 可直接存成 `SurveyPoint`。
    case converged(averagedFix: GnssFix, sampleCount: Int, deviationM: Double)
}

/// 單點紀錄的「連續收集多筆、平均後檢查平均差」引擎(對應原 `Survey_RTK.HandleMsg`):
/// 固定收集最新 `sampleCount` 筆定位(滑動視窗),算平均座標,再算每筆到平均值的平面距離平均
/// (平均差);平均差 < `toleranceM` 才算收斂,否則丟掉最舊一筆繼續等。
public final class PointAverager {
    private let sampleCount: Int
    private let toleranceM: Double
    private var window: [GnssFix] = []

    public init(sampleCount: Int, toleranceM: Double) {
        precondition(sampleCount >= 1, "sampleCount 必須至少為 1")
        precondition(toleranceM > 0, "toleranceM 必須是正數")
        self.sampleCount = sampleCount
        self.toleranceM = toleranceM
    }

    public func offer(_ fix: GnssFix) -> AverageResult {
        window.append(fix)
        if window.count < sampleCount { return .collecting(samplesSoFar: window.count) }

        let projected = window.map { Twd97.fromWgs84($0.position) }
        let n = Double(projected.count)
        let avgX = projected.reduce(0) { $0 + $1.x } / n
        let avgY = projected.reduce(0) { $0 + $1.y } / n
        let avgAlt = window.reduce(0) { $0 + $1.position.altM } / Double(window.count)

        let deviationM = projected.map { hypot($0.x - avgX, $0.y - avgY) }.reduce(0, +) / n

        if deviationM < toleranceM {
            let avgLatLon = Twd97.toWgs84(ProjectedPoint(x: avgX, y: avgY))
            let latest = window[window.count - 1]
            var averaged = GnssFix(
                position: LatLon(lonDeg: avgLatLon.lonDeg, latDeg: avgLatLon.latDeg, altM: avgAlt),
                fixQuality: latest.fixQuality,
                satelliteCount: latest.satelliteCount,
                hdop: latest.hdop,
                speedKmh: latest.speedKmh,
                headingDeg: latest.headingDeg,
                timestampMillis: latest.timestampMillis
            )
            let tilts = window.compactMap(\.tiltDeg)
            if !tilts.isEmpty { averaged.tiltDeg = tilts.reduce(0, +) / Double(tilts.count) }
            window.removeAll()
            return .converged(averagedFix: averaged, sampleCount: sampleCount, deviationM: deviationM)
        }

        window.removeFirst()
        return .collecting(samplesSoFar: window.count)
    }
}
