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
    /// 相鄰兩筆定位時間差超過這個值(毫秒)就重新收集,避免把不同地點的定位平均在一起。
    private let maxGapMillis: Int64


    public init(sampleCount: Int, toleranceM: Double, maxGapMillis: Int64 = 3000) {
        precondition(sampleCount >= 1, "sampleCount 必須至少為 1")
        precondition(toleranceM > 0, "toleranceM 必須是正數")
        self.sampleCount = sampleCount
        self.toleranceM = toleranceM
        self.maxGapMillis = maxGapMillis
    }

    /// 清空視窗(收到不能用的定位時呼叫:視窗必須是連續、可用的定位)。
    public func reset() { window.removeAll() }

    public func offer(_ fix: GnssFix) -> AverageResult {
        if let last = window.last, last.timestampMillis > 0, fix.timestampMillis > 0,
           abs(fix.timestampMillis - last.timestampMillis) > maxGapMillis {
            window.removeAll()
        }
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
            // 其餘欄位(差分齡期、PDOP…)沿用最新一筆;大地起伏與 H/V 精度取平均,存檔後才還原得出橢球高、精度欄不會空白。
            var averaged = latest
            averaged.position = LatLon(lonDeg: avgLatLon.lonDeg, latDeg: avgLatLon.latDeg, altM: avgAlt)
            averaged.geoidSeparationM = window.reduce(0) { $0 + $1.geoidSeparationM } / n
            averaged.horizontalErrorM = Self.mean(window.compactMap(\.horizontalErrorM))
            averaged.verticalErrorM = Self.mean(window.compactMap(\.verticalErrorM))
            averaged.tiltDeg = nil
            let tilts = window.compactMap(\.tiltDeg)
            if !tilts.isEmpty { averaged.tiltDeg = tilts.reduce(0, +) / Double(tilts.count) }
            window.removeAll()
            return .converged(averagedFix: averaged, sampleCount: sampleCount, deviationM: deviationM)
        }

        window.removeFirst()
        return .collecting(samplesSoFar: window.count)
    }

    private static func mean(_ v: [Double]) -> Double? { v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) }
}
