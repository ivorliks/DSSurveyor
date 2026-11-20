import CoordSys
import Foundation

/// 控制點對:RTK 量測值(WGS84)↔ 已知值(工地局部座標,公尺)。
public struct ControlPointPair: Equatable, Codable, Sendable {
    public var label: String
    public var measured: LatLon
    public var known: ProjectedPoint

    public init(label: String, measured: LatLon, known: ProjectedPoint) {
        self.label = label
        self.measured = measured
        self.known = known
    }
}

extension ProjectedPoint: Codable {
    enum CodingKeys: String, CodingKey { case x, y, z }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(x: try c.decode(Double.self, forKey: .x),
                  y: try c.decode(Double.self, forKey: .y),
                  z: try c.decodeIfPresent(Double.self, forKey: .z) ?? 0)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(x, forKey: .x)
        try c.encode(y, forKey: .y)
        try c.encode(z, forKey: .z)
    }
}

/// 現場控制點校正結果:2D 相似轉換(縮放+旋轉+平移),作用於 TWD97 平面公尺座標。
public struct LocalizationTransform: Equatable, Sendable {
    public var scale: Double
    public var rotationDeg: Double
    public var translateX: Double
    public var translateY: Double
    /// 校正殘差 RMS(公尺)。
    public var rmsErrorM: Double
    public var pointCount: Int

    public init(scale: Double, rotationDeg: Double, translateX: Double, translateY: Double, rmsErrorM: Double, pointCount: Int) {
        self.scale = scale
        self.rotationDeg = rotationDeg
        self.translateX = translateX
        self.translateY = translateY
        self.rmsErrorM = rmsErrorM
        self.pointCount = pointCount
    }

    /// 縮放偏離 1 的容許比例(0.1%):現場校正的縮放應非常接近 1,超過通常代表已知座標與量測值不是同一批點。
    public static let scaleTolerance = 0.001
    /// 3 點以上時殘差 RMS 的容許值(公尺),超過表示可能有控制點量錯或已知座標輸入有誤。
    public static let rmsToleranceM = 0.05

    /// 縮放偏離 1 超過 `scaleTolerance`。
    public var hasScaleAnomaly: Bool { abs(scale - 1) > Self.scaleTolerance }
    /// 單點校正(One Point Localization):只平移,假設局部座標軸與 TWD97 平行、比例 1。
    public var isOnePoint: Bool { pointCount == 1 }
    /// 殘差偏大;1、2 點時殘差必為 0,無從判斷,不算。
    public var hasLargeResidual: Bool { pointCount > 2 && rmsErrorM > Self.rmsToleranceM }
    /// 縮放或殘差異常:啟用前應要求使用者再次確認。
    public var isSuspicious: Bool { hasScaleAnomaly || hasLargeResidual }

    /// 把 RTK 量測到的 WGS84 座標套用本轉換,算成局部座標(公尺)。
    /// - base: 量測值換成平面座標的方式(項目座標系統);預設 TWD97 TM2 121。
    public func apply(_ measured: LatLon, base: (LatLon) -> ProjectedPoint = defaultBase) -> ProjectedPoint {
        applyGrid(base(measured))
    }

    /// 對已換成項目平面座標的點套用本轉換。
    public func applyGrid(_ p: ProjectedPoint) -> ProjectedPoint {
        let a = scale * cos(rotationDeg * .pi / 180)
        let b = scale * sin(rotationDeg * .pi / 180)
        return ProjectedPoint(x: a * p.x - b * p.y + translateX, y: b * p.x + a * p.y + translateY, z: p.z)
    }

    public static let defaultBase: (LatLon) -> ProjectedPoint = { Twd97.fromWgs84($0) }
}

public enum LocalizationCalculator {

    /// 1 點:單點校正,只解平移(縮放 1、旋轉 0);2 點以上:2D 相似轉換。
    /// nil 代表沒有控制點或點位重合。
    /// - base: 量測值換成平面座標的方式(項目座標系統;RTCM 廣播模式含 1021/1023 修正)。
    public static func solve(_ pairs: [ControlPointPair],
                             base: (LatLon) -> ProjectedPoint = LocalizationTransform.defaultBase) -> LocalizationTransform? {
        if pairs.isEmpty { return nil }
        if pairs.count == 1 {
            let p = base(pairs[0].measured)
            return LocalizationTransform(scale: 1, rotationDeg: 0, translateX: pairs[0].known.x - p.x,
                                         translateY: pairs[0].known.y - p.y, rmsErrorM: 0, pointCount: 1)
        }
        let sources = pairs.map { base($0.measured) }
        let targets = pairs.map { $0.known }
        guard let fit = Similarity2D.solve(sources: sources, targets: targets) else { return nil }

        var transform = LocalizationTransform(scale: fit.scale, rotationDeg: fit.rotationDeg,
                                              translateX: fit.translateX, translateY: fit.translateY,
                                              rmsErrorM: 0, pointCount: pairs.count)
        var sumSq = 0.0
        for (pair, source) in zip(pairs, sources) {
            let p = transform.applyGrid(source)
            let dx = p.x - pair.known.x
            let dy = p.y - pair.known.y
            sumSq += dx * dx + dy * dy
        }
        transform.rmsErrorM = (sumSq / Double(pairs.count)).squareRoot()
        return transform
    }

    /// 單一控制點對的校正殘差(公尺),用來檢查是否某個控制點量錯。
    public static func residual(_ transform: LocalizationTransform, _ pair: ControlPointPair,
                                base: (LatLon) -> ProjectedPoint = LocalizationTransform.defaultBase) -> Double {
        let p = transform.apply(pair.measured, base: base)
        return hypot(p.x - pair.known.x, p.y - pair.known.y)
    }
}
