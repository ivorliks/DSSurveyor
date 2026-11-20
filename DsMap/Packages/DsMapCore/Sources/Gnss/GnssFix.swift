import CoordSys

/// 目前 GNSS 定位結果,由多句 NMEA 彙整(座標/品質/衛星數/HDOP 來自 GGA,航向速度來自 RMC 或 VTG)。
public struct GnssFix: Equatable, Sendable {
    public var position: LatLon
    public var fixQuality: Int
    public var satelliteCount: Int
    public var hdop: Double
    public var speedKmh: Double
    public var headingDeg: Double
    /// 差分修正資料的年齡(秒),來源 GGA 第 13 欄。
    public var differentialAgeSec: Double
    public var timestampMillis: Int64
    /// 水平/垂直定位誤差(1 sigma,公尺),來源 GST;接收機沒送 GST 為 nil。
    public var horizontalErrorM: Double?
    public var verticalErrorM: Double?
    /// 最近一句 GSA 的 PDOP/VDOP;接收機沒送 GSA 為 nil。
    public var pdop: Double?
    public var vdop: Double?
    /// 大地起伏(GGA 第 11 欄):橢球高 = `position.altM`(正高)+ 此值。
    public var geoidSeparationM: Double
    /// 接收機傾斜補償中的桿子傾角(度);沒有補償為 nil。
    /// 補償時 `position` 換成「接收機算好的桿尖點、垂直往上 l1Height」的虛擬天線位置,
    /// 下游照常扣儀器高 + 相位中心偏移就得到桿尖(地面點)。
    public var tiltDeg: Double? = nil

    public init(
        position: LatLon, fixQuality: Int, satelliteCount: Int, hdop: Double,
        speedKmh: Double = 0, headingDeg: Double = 0, differentialAgeSec: Double = 0,
        timestampMillis: Int64, horizontalErrorM: Double? = nil, verticalErrorM: Double? = nil,
        pdop: Double? = nil, vdop: Double? = nil, geoidSeparationM: Double = 0
    ) {
        self.position = position
        self.fixQuality = fixQuality
        self.satelliteCount = satelliteCount
        self.hdop = hdop
        self.speedKmh = speedKmh
        self.headingDeg = headingDeg
        self.differentialAgeSec = differentialAgeSec
        self.timestampMillis = timestampMillis
        self.horizontalErrorM = horizontalErrorM
        self.verticalErrorM = verticalErrorM
        self.pdop = pdop
        self.vdop = vdop
        self.geoidSeparationM = geoidSeparationM
    }
}
