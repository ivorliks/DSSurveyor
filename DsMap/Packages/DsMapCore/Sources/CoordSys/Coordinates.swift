import Foundation

/// WGS84 經緯度(度),橢球高(公尺)。
public struct LatLon: Equatable, Hashable, Sendable {
    public var lonDeg: Double
    public var latDeg: Double
    public var altM: Double

    public init(lonDeg: Double, latDeg: Double, altM: Double = 0) {
        self.lonDeg = lonDeg
        self.latDeg = latDeg
        self.altM = altM
    }

    /// 位置參數簡寫:`LatLon(lon, lat)`。
    public init(_ lonDeg: Double, _ latDeg: Double, _ altM: Double = 0) {
        self.init(lonDeg: lonDeg, latDeg: latDeg, altM: altM)
    }
}

/// 投影(平面直角)座標,單位公尺。
public struct ProjectedPoint: Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var z: Double

    public init(x: Double, y: Double, z: Double = 0) {
        self.x = x
        self.y = y
        self.z = z
    }
}

@inline(__always) func toRadians(_ deg: Double) -> Double { deg * .pi / 180 }
@inline(__always) func toDegrees(_ rad: Double) -> Double { rad * 180 / .pi }
