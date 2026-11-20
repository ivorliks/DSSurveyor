import CoordSys
import Foundation

/// [SurveyPoint.position] 到修正後座標的差值(度/度/公尺),來源見 Rtcm 的 `DatumDelta`。
public struct RtcmCorrection: Equatable, Codable, Sendable {
    public var deltaLonDeg: Double
    public var deltaLatDeg: Double
    public var deltaHeightM: Double

    public init(deltaLonDeg: Double, deltaLatDeg: Double, deltaHeightM: Double) {
        self.deltaLonDeg = deltaLonDeg
        self.deltaLatDeg = deltaLatDeg
        self.deltaHeightM = deltaHeightM
    }
}

/// LiDAR 打點的量測資訊(點本身是 LiDAR 打到的位置,不是天線位置)。
public struct LidarMeasurement: Equatable, Codable, Sendable {
    public var rangeM: Double
    /// 估計水平誤差(1 sigma)。
    public var sigmaM: Double
    public var alignmentRmsM: Double
    public var stationCount: Int
    /// 離最後一個對齊站後走過的距離(遮蔽區續測);舊資料沒有這個欄位。
    public var walkedM: Double?

    public init(rangeM: Double, sigmaM: Double, alignmentRmsM: Double, stationCount: Int, walkedM: Double? = nil) {
        self.rangeM = rangeM
        self.sigmaM = sigmaM
        self.alignmentRmsM = alignmentRmsM
        self.stationCount = stationCount
        self.walkedM = walkedM
    }
}

/// 已記錄的測量點(GNSS RTK 情境)。
public struct SurveyPoint: Equatable, Sendable, Codable, Identifiable {
    /// 穩定識別碼(清單顯示、刪除、地圖標記對應用);Android 版沒有此欄位。
    public var id: UUID
    public var name: String
    /// 未經 RTCM 1021/1023 殘差修正的原始座標;高程是天線相位中心(接收機 GGA 輸出)的高程,沒扣儀器高。
    public var position: LatLon
    public var timestampMillis: Int64
    public var satelliteCount: Int
    public var accuracyM: Double
    /// 儀器高(桿高,使用者輸入,量到天線底座的垂直高)。
    public var antennaHeightM: Float
    /// 天線相位中心相對量測基準的偏移(S880 約 0.0514 m);地面高 = 天線相位中心高 − 儀器高 − 此值。舊資料為 nil(視為 0)。
    public var phaseCenterOffsetM: Float?
    /// 記錄時接收機傾斜補償的平均傾角(度);桿子垂直(沒補償)為 nil。
    public var tiltDeg: Float?
    /// LiDAR 打點的點才有;此時儀器高與相位中心偏移為 0,`position` 就是打到的點。
    public var lidar: LidarMeasurement?
    /// 定位品質,對應 NMEA GGA fixQuality。
    public var fixQuality: Int
    /// 點位分類代碼(CSV `lyrCode` 欄),空字串代表未指定。
    public var code: String
    public var memo: String?
    /// 隨附相片檔案路徑(CSV `Photo` 欄)。
    public var photoPath: String?
    public var rtcmCorrection: RtcmCorrection?
    /// 同一次「單點多紀錄」或「連續紀錄」場次的關聯 id;單點紀錄為 nil。
    public var groupId: String?
    /// 收斂時實際用了幾筆定位平均。
    public var sampleCount: Int?
    /// 收斂時的平均差(公尺)。
    public var deviationM: Double?
    /// 放樣記錄的點:相對設計點的偏差;一般測量點為 nil。
    public var stakeout: StakeoutDeviation?
    /// 記錄當下以項目座標系統(含校正)算好的平面座標,之後換座標系統也不重算(比照 Cube-a 的 Point.North/East/Height)。
    /// 舊資料沒有,顯示時才即時換算。
    public var grid: GridPoint?
    /// 算 `grid` 時用的座標系統名稱(例如 "TWD97 / TM2 121"、"RTCM:TWD97")。
    public var gridSystem: String?
    /// 測量圖層名稱(比照 Cube-a Point.LayerID);舊資料為 nil,視為預設圖層。
    public var layer: String?
    /// 最後修改時間(毫秒,雲端同步判斷新舊用);舊資料為 nil,以 `timestampMillis` 代替。
    public var updatedAtMillis: Int64?

    public init(
        id: UUID = UUID(),
        name: String, position: LatLon, timestampMillis: Int64, satelliteCount: Int = 0,
        accuracyM: Double = 0, antennaHeightM: Float = 0, fixQuality: Int = 0, code: String = "",
        memo: String? = nil, photoPath: String? = nil, rtcmCorrection: RtcmCorrection? = nil,
        groupId: String? = nil, sampleCount: Int? = nil, deviationM: Double? = nil,
        stakeout: StakeoutDeviation? = nil, grid: GridPoint? = nil, gridSystem: String? = nil,
        phaseCenterOffsetM: Float? = nil, tiltDeg: Float? = nil, lidar: LidarMeasurement? = nil,
        layer: String? = nil, updatedAtMillis: Int64? = nil
    ) {
        self.id = id
        self.name = name
        self.position = position
        self.timestampMillis = timestampMillis
        self.satelliteCount = satelliteCount
        self.accuracyM = accuracyM
        self.antennaHeightM = antennaHeightM
        self.fixQuality = fixQuality
        self.code = code
        self.memo = memo
        self.photoPath = photoPath
        self.rtcmCorrection = rtcmCorrection
        self.groupId = groupId
        self.sampleCount = sampleCount
        self.deviationM = deviationM
        self.stakeout = stakeout
        self.grid = grid
        self.gridSystem = gridSystem
        self.phaseCenterOffsetM = phaseCenterOffsetM
        self.tiltDeg = tiltDeg
        self.lidar = lidar
        self.layer = layer
        self.updatedAtMillis = updatedAtMillis
    }

    /// 所屬圖層(舊資料沒有就是預設圖層)。
    public var layerName: String { layer.map(CadLayers.normalized) ?? CadLayers.defaultName }

    /// 天線相位中心到地面點的垂直距離:儀器高 + 相位中心偏移。
    public var groundOffsetM: Double { Double(antennaHeightM) + Double(phaseCenterOffsetM ?? 0) }

    /// 地面點座標(高程已扣 `groundOffsetM`),畫面顯示與匯出都用這個。
    public var groundPosition: LatLon {
        LatLon(lonDeg: position.lonDeg, latDeg: position.latDeg, altM: position.altM - groundOffsetM)
    }

    /// 地面點套用 `rtcmCorrection` 後的座標;沒有修正資訊時回傳 nil。
    public func correctedPosition() -> LatLon? {
        guard let c = rtcmCorrection else { return nil }
        let g = groundPosition
        return LatLon(lonDeg: g.lonDeg + c.deltaLonDeg,
                      latDeg: g.latDeg + c.deltaLatDeg,
                      altM: g.altM + c.deltaHeightM)
    }
}

extension LatLon: Codable {
    enum CodingKeys: String, CodingKey { case lonDeg, latDeg, altM }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(lonDeg: try c.decode(Double.self, forKey: .lonDeg),
                  latDeg: try c.decode(Double.self, forKey: .latDeg),
                  altM: try c.decodeIfPresent(Double.self, forKey: .altM) ?? 0)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(lonDeg, forKey: .lonDeg)
        try c.encode(latDeg, forKey: .latDeg)
        try c.encode(altM, forKey: .altM)
    }
}
