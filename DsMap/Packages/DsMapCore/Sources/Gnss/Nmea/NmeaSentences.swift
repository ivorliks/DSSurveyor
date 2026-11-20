/// GGA — 定位資訊。fixQuality: 0 無效 1 單點 2 DGPS 4 RTK Fixed 5 RTK Float(依接收器)。
public struct Gga: Equatable, Sendable {
    public var utcTimeMillis: Int64
    public var lat: Double
    public var lon: Double
    public var fixQuality: Int
    public var satelliteCount: Int
    public var hdop: Double
    public var altitudeM: Double
    public var geoidalSeparationM: Double
    public var differentialAgeSec: Float
    public var raw: String
}

/// RMC — 建議最小定位資訊。status: 'A' 有效, 'V' 無效。
public struct Rmc: Equatable, Sendable {
    public var utcTimeMillis: Int64
    public var status: Character
    public var lat: Double
    public var lon: Double
    public var speedKmh: Double
    public var headingDeg: Double
    public var magneticVariationDeg: Double
    public var raw: String
}

/// GSA — 定位模式與 DOP。fixType: 1 未定位 2 2D 3 3D。
public struct Gsa: Equatable, Sendable {
    public var constellation: Constellation
    public var isAutoMode: Bool
    public var fixType: Int
    public var satelliteIds: [Int]
    public var pdop: Double
    public var hdop: Double
    public var vdop: Double
    public var raw: String

    public init(constellation: Constellation, isAutoMode: Bool, fixType: Int, satelliteIds: [Int],
                pdop: Double, hdop: Double, vdop: Double, raw: String) {
        self.constellation = constellation
        self.isAutoMode = isAutoMode
        self.fixType = fixType
        self.satelliteIds = satelliteIds
        self.pdop = pdop
        self.hdop = hdop
        self.vdop = vdop
        self.raw = raw
    }
}

/// GSV 單句裡的一顆衛星。
public struct SatelliteSignal: Equatable, Sendable {
    public var constellation: Constellation
    /// 衛星編號,同星系內唯一。
    public var prn: Int
    /// 0~90 度。
    public var elevationDeg: Int
    /// 0~359 度,0=正北順時針。
    public var azimuthDeg: Int
    /// 0~99 dB-Hz;nil 代表沒追蹤到訊號。
    public var snrDb: Int?

    public init(constellation: Constellation, prn: Int, elevationDeg: Int, azimuthDeg: Int, snrDb: Int?) {
        self.constellation = constellation
        self.prn = prn
        self.elevationDeg = elevationDeg
        self.azimuthDeg = azimuthDeg
        self.snrDb = snrDb
    }
}

/// GSV — 可見衛星。同一星系需跨多句(每句 ≤4 顆),messageNumber == totalMessages 為該輪最後一句。
public struct Gsv: Equatable, Sendable {
    public var constellation: Constellation
    public var totalMessages: Int
    public var messageNumber: Int
    public var satellitesInView: Int
    public var satellites: [SatelliteSignal]
    public var raw: String

    public init(constellation: Constellation, totalMessages: Int, messageNumber: Int,
                satellitesInView: Int, satellites: [SatelliteSignal], raw: String) {
        self.constellation = constellation
        self.totalMessages = totalMessages
        self.messageNumber = messageNumber
        self.satellitesInView = satellitesInView
        self.satellites = satellites
        self.raw = raw
    }
}

/// VTG — 對地航向與速度。
public struct Vtg: Equatable, Sendable {
    public var headingTrueDeg: Double
    public var headingMagneticDeg: Double
    public var speedKnots: Double
    public var speedKmh: Double
    public var raw: String
}

/// ZDA — UTC 日期時間與時區偏移。
public struct Zda: Equatable, Sendable {
    public var utcTimeMillis: Int64
    public var localZoneOffsetHour: Int
    public var localZoneOffsetMinute: Int
    public var raw: String
}

/// GST — 定位誤差統計(1 sigma)。
public struct Gst: Equatable, Sendable {
    public var utcTimeMillis: Int64
    public var rms: Double
    public var errorSemiMajorM: Double
    public var errorSemiMinorM: Double
    public var errorOrientationDeg: Double
    public var errorLatM: Double
    public var errorLonM: Double
    public var errorHeightM: Double
    public var raw: String
}

/// `NmeaParser.parse` 的分派結果。
public enum NmeaSentence: Equatable, Sendable {
    case gga(Gga), rmc(Rmc), gsa(Gsa), gsv(Gsv), vtg(Vtg), zda(Zda), gst(Gst)
}
