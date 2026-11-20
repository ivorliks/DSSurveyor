import Foundation

/// 放樣導引「牛眼」圖的幾何運算(與繪圖分離,方便測試)。
/// 對應原 dtMap `StakeOut.drawGoaldir` 的分段邏輯:依距離自動換檔顯示不同的環刻度。
public enum BullseyeGeometry {
    public struct Scale: Equatable, Sendable {
        /// 圓盤半徑代表的實際距離(公尺)。
        public var outerRangeM: Double
        /// 要畫的環(公尺)。
        public var ringsM: [Double]
    }

    /// 距離 > 10 m 只畫指向目標的箭頭(回傳 nil);5~10 m 顯示 2.5/5/7.5/10 m 環;
    /// 1~5 m 顯示 1/3/5 m 環;≤ 1 m 顯示 0.25/0.5/0.75/1.0 m 環。
    public static func scale(forDistanceM d: Double) -> Scale? {
        if d > 10 { return nil }
        if d > 5 { return Scale(outerRangeM: 10, ringsM: [2.5, 5, 7.5, 10]) }
        if d > 1 { return Scale(outerRangeM: 5, ringsM: [1, 3, 5]) }
        return Scale(outerRangeM: 1, ringsM: [0.25, 0.5, 0.75, 1.0])
    }

    /// 把「相對正北的真方位角」換算成「螢幕上從正上方順時針算的角度」。
    /// `headingDeg` 為 nil = 北上固定;非 nil = 前方朝上(圖依行進方向旋轉)。
    public static func screenAngleDeg(trueBearingDeg: Double, headingDeg: Double?) -> Double {
        guard let headingDeg else { return trueBearingDeg }
        return trueBearingDeg - headingDeg
    }

    /// 目標點在圓盤上的位置,單位為「圓盤半徑」(x 向右、y 向下,原點在圓心)。
    /// 超出圓盤時夾在邊緣。
    public static func targetPosition(eastM: Double, northM: Double, scale: Scale, headingDeg: Double?) -> (x: Double, y: Double) {
        let trueBearing = atan2(eastM, northM) * 180 / .pi
        let magnitude = hypot(eastM, northM) / scale.outerRangeM
        let rad = screenAngleDeg(trueBearingDeg: trueBearing, headingDeg: headingDeg) * .pi / 180
        var x = magnitude * sin(rad)
        var y = -magnitude * cos(rad)
        let mag = hypot(x, y)
        if mag > 1 { x /= mag; y /= mag }
        return (x, y)
    }

    /// 接近提示音間隔(毫秒):1 m 內才響,越近越密(約 1 m→每秒一聲,<5 cm 近乎連續)。距離 > 1 m 回傳 nil。
    public static func beepIntervalMs(distanceM: Double) -> Int? {
        guard distanceM <= 1.0 else { return nil }
        return min(max(Int(distanceM * 900), 60), 1000)
    }

    /// 環標籤:< 1 m 以公分表示(0.25→"25"),其餘為公尺(2.5→"2.5"、5→"5")。
    public static func ringLabel(_ r: Double) -> String {
        if r < 1 { return String(Int(r * 100)) }
        return r == r.rounded() ? String(Int(r)) : String(r)
    }
}
