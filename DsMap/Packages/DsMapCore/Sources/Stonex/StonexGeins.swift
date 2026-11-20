import Foundation

/// Stonex `@GEINS`(IMU 傾斜量測,5 Hz)。欄位依 S880 實機傾斜錄製判讀(2026-10-19,桿尖固定、四個方向各傾約 30°):
///
/// `@GEINS,時間,桿尖緯度,桿尖經度,桿尖高,…,傾角1,傾角2,航向,…,狀態,l1Height*hh`
/// - 桿尖座標已由接收機用天線高與姿態補償好:天線水平移動約 1 m 時桿尖只動 2–8 cm。
/// - 兩個傾角是接收機機身座標的角度,合成傾角 = acos(cos 傾角1 · cos 傾角2)。
/// - 第 20 欄是狀態位元(Cube-a 7.2 `AtGEINS.StatusBits`):2 = 可用;1025 = 未初始化 + 磁場環境改變。判斷見 `tiltState`。
public struct StonexGeins: Equatable, Sendable {
    public var utcTime: String
    public var tipLatDeg: Double
    public var tipLonDeg: Double
    /// 桿尖高程;S880 與 GGA 高程同一基準(GGA 大地起伏 0,為橢球高)。
    public var tipHeightM: Double
    public var tilt1Deg: Double
    public var tilt2Deg: Double
    public var headingDeg: Double
    public var status: Int
    /// 地面點到 L1 相位中心的垂直距離(接收機天線高 + 相位中心偏移)。
    public var l1HeightM: Double
    /// 整句出現 "nan"(Cube-a 視為 IMU 需要重置)。
    public var containsNaN = false

    public init(utcTime: String, tipLatDeg: Double, tipLonDeg: Double, tipHeightM: Double, tilt1Deg: Double, tilt2Deg: Double,
                headingDeg: Double, status: Int, l1HeightM: Double) {
        self.utcTime = utcTime
        self.tipLatDeg = tipLatDeg
        self.tipLonDeg = tipLonDeg
        self.tipHeightM = tipHeightM
        self.tilt1Deg = tilt1Deg
        self.tilt2Deg = tilt2Deg
        self.headingDeg = headingDeg
        self.status = status
        self.l1HeightM = l1HeightM
    }

    /// 狀態位元(Cube-a 7.2 `AtGEINS.StatusBits`)。
    public struct Flags: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let notInitialized = Flags(rawValue: 1)
        public static let ready = Flags(rawValue: 2)
        public static let inaccurate = Flags(rawValue: 4)
        public static let tiltRejected = Flags(rawValue: 8)
        public static let gnssRejected = Flags(rawValue: 16)
        public static let gyroOverrange = Flags(rawValue: 32)
        public static let needMoving = Flags(rawValue: 64)
        public static let gnssLost = Flags(rawValue: 128)
        public static let accOverrange = Flags(rawValue: 256)
        public static let memsOnly = Flags(rawValue: 512)
        public static let magneticChanged = Flags(rawValue: 1024)
    }

    public enum TiltState: Equatable, Sendable {
        /// 可以傾斜補償(用桿尖座標)。
        case compensating
        /// 只能當電子氣泡(桿子要立直)。
        case bubbleOnly
        case unavailable
    }

    public var flags: Flags { Flags(rawValue: status) }

    /// 依 Cube-a 7.2 `AtGEINS.i()` 的順序判斷(前面先成立的優先)。
    public var tiltState: TiltState {
        let f = flags
        if hasNaN || l1HeightM <= 0 { return .unavailable }
        if f.contains(.notInitialized) { return .bubbleOnly }
        if !f.isDisjoint(with: [.gyroOverrange, .gnssLost, .accOverrange]) { return .unavailable }
        if !f.isDisjoint(with: [.tiltRejected, .gnssRejected, .inaccurate]) { return .bubbleOnly }
        if !f.contains(.ready) { return .unavailable }
        if f.contains(.magneticChanged) { return .bubbleOnly }
        return .compensating
    }

    public var isCompensating: Bool { tiltState == .compensating }

    /// 初始化完成(Cube-a:沒有 nan 且 flags & 71 == 2)。
    public var isInitialized: Bool { !hasNaN && status & 71 == 2 }

    /// 整句有 nan:Cube-a 視為 IMU 需要重置。
    public var hasNaN: Bool { containsNaN || [tipLatDeg, tipLonDeg, tipHeightM, tilt1Deg, tilt2Deg, headingDeg].contains { $0.isNaN } }

    /// 桿子相對鉛垂的合成傾角(度)。
    public var tiltDeg: Double {
        let r = Double.pi / 180
        return acos(min(1, cos(tilt1Deg * r) * cos(tilt2Deg * r))) / r
    }

    public static func parse(_ line: String) -> StonexGeins? {
        guard line.hasPrefix("@GEINS,") else { return nil }
        let body = line.split(separator: "*", maxSplits: 1).first ?? ""
        let f = body.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard f.count >= 22,
              let lat = Double(f[2]), let lon = Double(f[3]), let h = Double(f[4]),
              let t1 = Double(f[8]), let t2 = Double(f[9]), let heading = Double(f[10]),
              let status = Int(f[20]), let l1 = Double(f[21]), l1 < 10,
              !(abs(lat) > 90), !(abs(lon) > 180) else { return nil }
        var g = StonexGeins(utcTime: f[1], tipLatDeg: lat, tipLonDeg: lon, tipHeightM: h, tilt1Deg: t1, tilt2Deg: t2,
                            headingDeg: heading, status: status, l1HeightM: l1)
        g.containsNaN = body.lowercased().contains("nan")
        return g
    }
}
