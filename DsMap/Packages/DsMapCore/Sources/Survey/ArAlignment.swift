import Foundation

/// 平面點(公尺)。AR 側為 ARKit 世界座標的 (x, -z)(重力對齊時與東/北同為右手系,只差一個旋轉);
/// 測量側為以 `ArAlignmentCollector.origin` 為原點的 TWD97 東/北偏移。
public struct Planar: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }

    static func + (a: Planar, b: Planar) -> Planar { Planar(a.x + b.x, a.y + b.y) }
    static func - (a: Planar, b: Planar) -> Planar { Planar(a.x - b.x, a.y - b.y) }
    func scaled(_ k: Double) -> Planar { Planar(x * k, y * k) }
    public var length: Double { hypot(x, y) }
}

/// 一個對齊站:使用者停下時,天線在 AR 世界的位置與同時段 RTK 固定解的平均。
public struct ArStation: Equatable, Sendable {
    public var ar: Planar
    /// 天線在 AR 世界的高度(ARKit y,公尺)。
    public var arHeight: Double
    public var en: Planar
    /// 天線正高(公尺)。
    public var height: Double
    public var sampleCount: Int

    public init(ar: Planar, arHeight: Double, en: Planar, height: Double, sampleCount: Int) {
        self.ar = ar
        self.arHeight = arHeight
        self.en = en
        self.height = height
        self.sampleCount = sampleCount
    }
}

/// AR 世界 → 測量座標的剛體轉換(旋轉 + 平移,比例固定 1):en = R(yaw)·ar + t;高程 = arHeight + heightOffset。
public struct ArAlignment: Equatable, Sendable {
    /// AR (x,-z) 軸相對東/北軸的旋轉(度,逆時針為正)。
    public var yawDeg: Double
    public var translation: Planar
    public var heightOffset: Double
    /// 各站平面殘差 RMS(公尺)。
    public var rmsM: Double
    public var stationCount: Int
    /// 各站 AR 位置的最大間距(公尺);太短則方位角不可靠。
    public var spreadM: Double
    /// 各站 AR 位置的中心(LiDAR 打點時估計方位誤差的槓桿臂從這裡量)。
    public var arCentroid = Planar(0, 0)

    /// 至少需要的站數與分布範圍(P1g3 建議走 5–10 m)。
    public static let minStations = 3
    public static let minSpreadM = 5.0
    /// 殘差超過此值時視為對齊不可靠(2–3 站的 RTK 與 ARKit 誤差合計通常在數公分內)。
    public static let maxRmsM = 0.05

    public var isUsable: Bool {
        stationCount >= Self.minStations && spreadM >= Self.minSpreadM && rmsM <= Self.maxRmsM
    }

    public func toSurvey(_ ar: Planar) -> Planar {
        let r = yawDeg * .pi / 180
        return Planar(cos(r) * ar.x - sin(r) * ar.y + translation.x, sin(r) * ar.x + cos(r) * ar.y + translation.y)
    }

    public func toAr(_ en: Planar) -> Planar {
        let r = -yawDeg * .pi / 180
        let d = en - translation
        return Planar(cos(r) * d.x - sin(r) * d.y, sin(r) * d.x + cos(r) * d.y)
    }

    /// 2D 剛體最小平方擬合(Procrustes,不含縮放)。少於 2 站或各站重合回傳 nil。
    public static func solve(_ stations: [ArStation]) -> ArAlignment? {
        guard stations.count >= 2 else { return nil }
        let n = Double(stations.count)
        let ca = stations.reduce(Planar(0, 0)) { $0 + $1.ar }.scaled(1 / n)
        let ce = stations.reduce(Planar(0, 0)) { $0 + $1.en }.scaled(1 / n)
        var dot = 0.0, cross = 0.0
        for s in stations {
            let a = s.ar - ca, e = s.en - ce
            dot += a.x * e.x + a.y * e.y
            cross += a.x * e.y - a.y * e.x
        }
        guard hypot(dot, cross) > 1e-9 else { return nil }
        let yaw = atan2(cross, dot)
        let rotatedCa = Planar(cos(yaw) * ca.x - sin(yaw) * ca.y, sin(yaw) * ca.x + cos(yaw) * ca.y)
        var result = ArAlignment(yawDeg: yaw * 180 / .pi, translation: ce - rotatedCa,
                                 heightOffset: stations.reduce(0) { $0 + $1.height - $1.arHeight } / n,
                                 rmsM: 0, stationCount: stations.count, spreadM: 0)
        result.rmsM = (stations.reduce(0) { $0 + pow((result.toSurvey($1.ar) - $1.en).length, 2) } / n).squareRoot()
        var spread = 0.0
        for i in stations.indices { for j in stations.indices where j > i { spread = max(spread, (stations[i].ar - stations[j].ar).length) } }
        result.spreadM = spread
        result.arCentroid = ca
        return result
    }
}

/// 收集對齊站:持續餵入 AR 天線位置與 RTK 定位(時間同為單調秒數,例如 `ProcessInfo.systemUptime`)。
/// 使用者停住(`dwellSec` 內 AR 位置變動 < `stillToleranceM`)時,收集這段期間的 RTK 固定解;
/// 再次移動時,若期間有 ≥ `minRtkSamples` 筆固定解就產生一個站。只用停住時的資料,
/// 避開 RTK 傳輸延遲(0.1–0.3 s)在走動中造成的數十公分配對誤差。保留最近 `maxStations` 站,
/// 讓對齊隨走動持續更新、修正 ARKit 漂移。
public final class ArAlignmentCollector {
    public let origin: (x: Double, y: Double)
    public var dwellSec = 1.0
    public var stillToleranceM = 0.02
    public var minRtkSamples = 2
    public var maxStations = 12

    public private(set) var stations: [ArStation] = []
    public private(set) var isStill = false
    /// 目前停住期間已收到的 RTK 固定解筆數(畫面顯示進度用)。
    public var pendingSampleCount: Int { pendingRtk.count }

    private var arHistory: [(t: Double, x: Double, y: Double, z: Double)] = []
    private var pendingRtk: [(en: Planar, h: Double)] = []
    private var stillAr: [(x: Double, y: Double, z: Double)] = []

    /// `origin`:TWD97 平面座標(公尺),之後的東/北都相對它,避免大數值損失精度。
    public init(originX: Double, originY: Double) {
        origin = (originX, originY)
    }

    public var alignment: ArAlignment? { ArAlignment.solve(stations) }

    /// 餵入天線在 AR 世界的位置。回傳 true 代表剛產生一個新站。
    @discardableResult
    public func feedAr(time t: Double, x: Double, y: Double, z: Double) -> Bool {
        arHistory.append((t, x, y, z))
        arHistory.removeAll { t - $0.t > dwellSec }
        let still = arHistory.count >= 2 && (arHistory.last!.t - arHistory.first!.t) >= dwellSec * 0.8 && isWithinTolerance()
        defer { isStill = still }
        if still {
            stillAr.append((x, y, z))
            return false
        }
        if isStill { return finishStation() }
        return false
    }

    /// 餵入 RTK 定位(TWD97 平面座標 + 天線正高)。只在停住時、且為固定解才採用。
    public func feedRtk(x: Double, y: Double, height: Double, isFixed: Bool) {
        guard isStill else { return }
        guard isFixed else { pendingRtk.removeAll(); return } // 停住期間掉出固定解,這一站作廢
        pendingRtk.append((Planar(x - origin.x, y - origin.y), height))
    }

    /// 使用者手動結束這一站(例如按「記錄此站」),不必等到移動。
    @discardableResult
    public func finishStation() -> Bool {
        defer { pendingRtk.removeAll(); stillAr.removeAll() }
        guard pendingRtk.count >= minRtkSamples, !stillAr.isEmpty else { return false }
        let n = Double(stillAr.count), m = Double(pendingRtk.count)
        let station = ArStation(
            ar: Planar(stillAr.reduce(0) { $0 + $1.x } / n, -stillAr.reduce(0) { $0 + $1.z } / n),
            arHeight: stillAr.reduce(0) { $0 + $1.y } / n,
            en: Planar(pendingRtk.reduce(0) { $0 + $1.en.x } / m, pendingRtk.reduce(0) { $0 + $1.en.y } / m),
            height: pendingRtk.reduce(0) { $0 + $1.h } / m,
            sampleCount: pendingRtk.count)
        stations.append(station)
        if stations.count > maxStations { stations.removeFirst(stations.count - maxStations) }
        return true
    }

    public func reset() {
        stations.removeAll(); arHistory.removeAll(); pendingRtk.removeAll(); stillAr.removeAll(); isStill = false
    }

    private func isWithinTolerance() -> Bool {
        let n = Double(arHistory.count)
        let mx = arHistory.reduce(0) { $0 + $1.x } / n, mz = arHistory.reduce(0) { $0 + $1.z } / n
        return arHistory.allSatisfy { hypot($0.x - mx, $0.z - mz) < stillToleranceM }
    }
}

/// LiDAR 打點:把 AR 世界的一點換成測量座標,並估計誤差(見「DSSurveyor LiDAR 測量方案」)。
public struct LidarPoint: Equatable, Sendable {
    /// 相對 `ArAlignmentCollector.origin` 的東/北(公尺)。
    public var en: Planar
    /// 正高(與 RTK 天線高程同一基準)。
    public var height: Double
    /// LiDAR 射程(相機到點,公尺)。
    public var rangeM: Double
    /// 點到對齊站中心的水平距離(公尺)。
    public var leverM: Double
    /// 離最後一個對齊站後走過的距離(公尺);遮蔽區續測時 ARKit 漂移隨它增加。
    public var walkedM: Double
    /// 估計水平誤差(1 sigma,公尺)。
    public var sigmaM: Double

    /// 假設值:RTK 固定解水平 1.5 cm;LiDAR 1 cm + 0.5% × 射程;ARKit 漂移為行走距離的 1%。
    public static let rtkSigmaM = 0.015
    public static func lidarSigmaM(rangeM: Double) -> Double { 0.01 + 0.005 * rangeM }
    public static let driftRatio = 0.01
    public static func driftSigmaM(walkedM: Double) -> Double { driftRatio * walkedM }

    /// - arPoint: ARKit 世界座標 (x, y, z)。
    /// - walkedM: 離最後一個對齊站後走過的距離。
    public init(alignment a: ArAlignment, arX: Double, arY: Double, arZ: Double, rangeM: Double, walkedM: Double = 0) {
        let ar = Planar(arX, -arZ)
        en = a.toSurvey(ar)
        height = arY + a.heightOffset
        self.rangeM = rangeM
        self.walkedM = walkedM
        leverM = (ar - a.arCentroid).length
        sigmaM = (pow(Self.rtkSigmaM, 2) + pow(a.rmsM, 2) + pow(a.yawSigmaRad * leverM, 2)
                  + pow(Self.lidarSigmaM(rangeM: rangeM), 2) + pow(Self.driftSigmaM(walkedM: walkedM), 2)).squareRoot()
    }
}

extension ArAlignment {
    /// 方位角的估計誤差(弧度):站殘差 ÷ 半站距 ÷ √站數。
    public var yawSigmaRad: Double {
        rmsM / max(spreadM / 2, 0.5) / Double(max(stationCount, 1)).squareRoot()
    }
}
