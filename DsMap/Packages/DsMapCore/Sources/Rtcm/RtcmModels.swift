/// RTCM 1021(Helmert/Abridged Molodensky)七參數。rX/rY/rZ 已是弧度,dX/dY/dZ 公尺,scalePpm 為 ppm。
public struct HelmertParams: Equatable, Sendable {
    /// 0=近似(線性)七參數, 1=嚴密七參數, 2=Molodensky-abridged, 3=Molodensky-Badekas。
    public var transformIndicator: Int
    /// 0=幾何高, 1/2=物理高(需搭配 1023 網格)。
    public var heightIndicator: Int
    public var dXm: Double
    public var dYm: Double
    public var dZm: Double
    public var rXRad: Double
    public var rYRad: Double
    public var rZRad: Double
    public var scalePpm: Double
    /// 來源、目標座標系統名稱(例如 "ITRF2014"、"TWD97");Cube-a 在座標系統頁顯示這個名稱。
    public var sourceName: String = ""
    public var targetName: String = ""
    /// 來源、目標橢球的長短半軸(公尺);訊息長度不足時為 nil。
    public var sourceEllipsoid: (a: Double, b: Double)?
    public var targetEllipsoid: (a: Double, b: Double)?

    public init(transformIndicator: Int, heightIndicator: Int, dXm: Double, dYm: Double, dZm: Double,
                rXRad: Double, rYRad: Double, rZRad: Double, scalePpm: Double) {
        self.transformIndicator = transformIndicator
        self.heightIndicator = heightIndicator
        self.dXm = dXm; self.dYm = dYm; self.dZm = dZm
        self.rXRad = rXRad; self.rYRad = rYRad; self.rZRad = rZRad
        self.scalePpm = scalePpm
    }
}

/// 4x4 殘差網格上的一個格點:水平殘差(度),高程殘差(公尺)。
extension HelmertParams {
    public static func == (l: HelmertParams, r: HelmertParams) -> Bool {
        l.transformIndicator == r.transformIndicator && l.heightIndicator == r.heightIndicator
            && l.dXm == r.dXm && l.dYm == r.dYm && l.dZm == r.dZm && l.rXRad == r.rXRad && l.rYRad == r.rYRad
            && l.rZRad == r.rZRad && l.scalePpm == r.scalePpm && l.sourceName == r.sourceName && l.targetName == r.targetName
            && l.sourceEllipsoid?.a == r.sourceEllipsoid?.a && l.sourceEllipsoid?.b == r.sourceEllipsoid?.b
            && l.targetEllipsoid?.a == r.targetEllipsoid?.a && l.targetEllipsoid?.b == r.targetEllipsoid?.b
    }
}

/// RTCM 1025 投影參數(LCC2SP、OM 以外的投影)。
public struct RtcmProjection: Equatable, Sendable {
    /// 1=TM、2=南向 TM、3=LCC1SP、5=LCC 西向、6=Cassini、8=斜軸立體、9=Mercator、10=極立體、11=雙立體。
    public var projectionType: Int
    public var latitudeOfOriginDeg: Double
    public var longitudeOfOriginDeg: Double
    public var scaleFactor: Double
    public var falseEasting: Double
    public var falseNorthing: Double

    public init(projectionType: Int, latitudeOfOriginDeg: Double, longitudeOfOriginDeg: Double, scaleFactor: Double,
                falseEasting: Double, falseNorthing: Double) {
        self.projectionType = projectionType
        self.latitudeOfOriginDeg = latitudeOfOriginDeg
        self.longitudeOfOriginDeg = longitudeOfOriginDeg
        self.scaleFactor = scaleFactor
        self.falseEasting = falseEasting
        self.falseNorthing = falseNorthing
    }

    public var isTransverseMercator: Bool { projectionType == 1 }
}

public struct ResidualGridPoint: Equatable, Sendable {
    public var dLonDeg: Double
    public var dLatDeg: Double
    public var dHeightM: Double

    public init(dLonDeg: Double, dLatDeg: Double, dHeightM: Double) {
        self.dLonDeg = dLonDeg
        self.dLatDeg = dLatDeg
        self.dHeightM = dHeightM
    }
}

/// RTCM 1023(Residuals, Ellipsoidal Grid Representation)解出的 4x4 殘差網格。
public struct ResidualGrid: Equatable, Sendable {
    public var horizontalIndicator: Int
    public var verticalIndicator: Int
    public var originLatDeg: Double
    public var originLonDeg: Double
    public var deltaNsDeg: Double
    public var deltaEwDeg: Double
    public var meanLatDeg: Double
    public var meanLonDeg: Double
    public var meanHeightM: Double
    /// 16 個格點,列優先:0~3 為最北一列,12~15 為最南一列,每列由西到東。
    public var residualPts: [ResidualGridPoint]
    public var interpolationHorizontal: Int
    public var interpolationVertical: Int

    public init(horizontalIndicator: Int, verticalIndicator: Int, originLatDeg: Double, originLonDeg: Double,
                deltaNsDeg: Double, deltaEwDeg: Double, meanLatDeg: Double, meanLonDeg: Double, meanHeightM: Double,
                residualPts: [ResidualGridPoint], interpolationHorizontal: Int, interpolationVertical: Int) {
        self.horizontalIndicator = horizontalIndicator
        self.verticalIndicator = verticalIndicator
        self.originLatDeg = originLatDeg
        self.originLonDeg = originLonDeg
        self.deltaNsDeg = deltaNsDeg
        self.deltaEwDeg = deltaEwDeg
        self.meanLatDeg = meanLatDeg
        self.meanLonDeg = meanLonDeg
        self.meanHeightM = meanHeightM
        self.residualPts = residualPts
        self.interpolationHorizontal = interpolationHorizontal
        self.interpolationVertical = interpolationVertical
    }
}
