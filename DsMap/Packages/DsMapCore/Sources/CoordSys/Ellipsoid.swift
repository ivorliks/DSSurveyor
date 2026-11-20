import Foundation

/// 參考橢球。以長半軸 a 與扁率倒數 1/f 定義(與 Cube-a SP 檔 `EllipsoidParameter` 相同)。
public struct Ellipsoid: Codable, Equatable, Hashable, Sendable {
    public var name: String
    /// 長半軸(公尺)。
    public var a: Double
    /// 扁率倒數 1/f。
    public var invF: Double

    public init(name: String, a: Double, invF: Double) {
        self.name = name
        self.a = a
        self.invF = invF
    }

    /// 由長、短半軸建立(RTCM 1021 以 a、b 廣播)。
    public init(name: String, a: Double, b: Double) {
        self.init(name: name, a: a, invF: a / (a - b))
    }

    public var f: Double { 1 / invF }
    public var b: Double { a * (1 - f) }
    /// 第一偏心率平方。
    public var e2: Double { f * (2 - f) }

    public static let grs80 = Ellipsoid(name: "GRS80", a: 6_378_137, invF: 298.257222101)
    public static let wgs84 = Ellipsoid(name: "WGS84", a: 6_378_137, invF: 298.257223563)
    /// TWD67 使用的 GRS67(Geodetic Reference System 1967)。
    public static let grs67 = Ellipsoid(name: "GRS67", a: 6_378_160, invF: 298.247167427)

    public static let presets: [Ellipsoid] = [.grs80, .wgs84, .grs67]

    // MARK: - 大地座標 ↔ 地心直角座標

    public func ecef(latDeg: Double, lonDeg: Double, h: Double) -> (x: Double, y: Double, z: Double) {
        let lat = latDeg * .pi / 180, lon = lonDeg * .pi / 180
        let n = a / (1 - e2 * sin(lat) * sin(lat)).squareRoot()
        return ((n + h) * cos(lat) * cos(lon), (n + h) * cos(lat) * sin(lon), (n * (1 - e2) + h) * sin(lat))
    }

    /// Bowring 迭代,公分級以下的精度只需數次。
    public func geodetic(x: Double, y: Double, z: Double) -> (latDeg: Double, lonDeg: Double, h: Double) {
        let p = hypot(x, y)
        let lon = atan2(y, x)
        var lat = atan2(z, p * (1 - e2))
        var h = 0.0
        for _ in 0..<8 {
            let n = a / (1 - e2 * sin(lat) * sin(lat)).squareRoot()
            h = p / cos(lat) - n
            let next = atan2(z, p * (1 - e2 * n / (n + h)))
            if abs(next - lat) < 1e-14 { lat = next; break }
            lat = next
        }
        return (lat * 180 / .pi, lon * 180 / .pi, h)
    }
}
