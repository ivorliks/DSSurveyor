import Foundation

/// 平面座標(北、東、高程,公尺)。
public struct GridPoint: Codable, Equatable, Hashable, Sendable {
    public var n: Double
    public var e: Double
    public var h: Double

    public init(n: Double, e: Double, h: Double = 0) {
        self.n = n
        self.e = e
        self.h = h
    }
}

/// 平面平移(Cube-a SP `CorrectParameter` / PD `LocalOffsets`):在投影座標上加 dN、dE、dH。
public struct GridShift: Codable, Equatable, Hashable, Sendable {
    public var dN: Double
    public var dE: Double
    public var dH: Double

    public init(dN: Double, dE: Double, dH: Double) {
        self.dN = dN
        self.dE = dE
        self.dH = dH
    }
}

/// 平面仿射轉換:e' = m11·e + m12·n + tE、n' = m21·e + m22·n + tN。
/// TWD67 ↔ TWD97 的公告四參數就是這種形式(含非正交項,不是單純的相似轉換)。
public struct PlanarAffine: Codable, Equatable, Hashable, Sendable {
    public var m11, m12, m21, m22, tE, tN: Double

    public init(m11: Double, m12: Double, m21: Double, m22: Double, tE: Double, tN: Double) {
        self.m11 = m11; self.m12 = m12; self.m21 = m21; self.m22 = m22; self.tE = tE; self.tN = tN
    }

    public func apply(e: Double, n: Double) -> (e: Double, n: Double) {
        (m11 * e + m12 * n + tE, m21 * e + m22 * n + tN)
    }

    public var inverted: PlanarAffine {
        let det = m11 * m22 - m12 * m21
        let i11 = m22 / det, i12 = -m12 / det, i21 = -m21 / det, i22 = m11 / det
        return PlanarAffine(m11: i11, m12: i12, m21: i21, m22: i22,
                            tE: -(i11 * tE + i12 * tN), tN: -(i21 * tE + i22 * tN))
    }
}

public enum Projection: Codable, Equatable, Hashable, Sendable {
    /// 不投影,直接用經緯度。
    case geographic
    case transverseMercator(TransverseMercator)
}

/// 項目的座標系統:WGS84 經緯度 →(投影)→(平面仿射)→(平移)→ 平面座標。
/// 結構對應 Cube-a 的 SP 檔;目前支援橢球、TM 投影、平面仿射(TWD67 用)與平移,
/// 七參數、四參數、高程擬合、大地起伏等區塊之後再加。
/// 經緯度視為已在目標基準上(TWD97 與 WGS84 在台灣實務上視為一致;RTCM 廣播模式由呼叫端先套 1021/1023 修正)。
public struct CoordinateSystem: Codable, Equatable, Hashable, Sendable {
    /// 預設系統的固定識別碼(例如 "twd97-tm2-121");自訂或匯入的為 nil。
    public var presetID: String?
    public var name: String
    public var ellipsoid: Ellipsoid
    public var projection: Projection
    public var planar: PlanarAffine?
    public var shift: GridShift?

    public init(presetID: String? = nil, name: String, ellipsoid: Ellipsoid, projection: Projection,
                planar: PlanarAffine? = nil, shift: GridShift? = nil) {
        self.presetID = presetID
        self.name = name
        self.ellipsoid = ellipsoid
        self.projection = projection
        self.planar = planar
        self.shift = shift
    }

    public var isGeographic: Bool { projection == .geographic }

    public var transverseMercator: TransverseMercator? {
        if case .transverseMercator(let tm) = projection { return tm }
        return nil
    }

    /// WGS84 經緯度 → 平面座標;經緯度系統回傳 nil(由呼叫端直接顯示經緯度)。
    public func grid(from ll: LatLon) -> GridPoint? {
        guard case .transverseMercator(let tm) = projection else { return nil }
        var (e, n) = tm.forward(latDeg: ll.latDeg, lonDeg: ll.lonDeg, on: ellipsoid)
        if let planar { (e, n) = planar.apply(e: e, n: n) }
        var h = ll.altM
        if let shift { n += shift.dN; e += shift.dE; h += shift.dH }
        return GridPoint(n: n, e: e, h: h)
    }

    /// 平面座標 → WGS84 經緯度(`grid(from:)` 的反運算)。經緯度系統把 n、e 當成緯度、經度。
    public func latLon(from g: GridPoint) -> LatLon {
        guard case .transverseMercator(let tm) = projection else { return LatLon(lonDeg: g.e, latDeg: g.n, altM: g.h) }
        var n = g.n, e = g.e, h = g.h
        if let shift { n -= shift.dN; e -= shift.dE; h -= shift.dH }
        if let planar { (e, n) = planar.inverted.apply(e: e, n: n) }
        let (lat, lon) = tm.inverse(e: e, n: n, on: ellipsoid)
        return LatLon(lonDeg: lon, latDeg: lat, altM: h)
    }

    // MARK: - 預設系統

    public static func twd97TM2(centralMeridian: Double) -> CoordinateSystem {
        CoordinateSystem(presetID: "twd97-tm2-\(Int(centralMeridian))", name: "TWD97 / TM2 \(Int(centralMeridian))",
                         ellipsoid: .grs80,
                         projection: .transverseMercator(TransverseMercator(centralMeridianDeg: centralMeridian, scaleFactor: 0.9999,
                                                                           falseEasting: 250_000)))
    }

    /// TWD67 TM2:以 TWD97 TM2 加上公告四參數(TWD67 → TWD97 的反向)得到,與舊版 `Twd97.toTwd67` 一致。
    public static func twd67TM2(centralMeridian: Double) -> CoordinateSystem {
        var cs = twd97TM2(centralMeridian: centralMeridian)
        cs.presetID = "twd67-tm2-\(Int(centralMeridian))"
        cs.name = "TWD67 / TM2 \(Int(centralMeridian))"
        cs.planar = Twd97.twd67ToTwd97Affine.inverted
        return cs
    }

    public static let wgs84Geographic = CoordinateSystem(presetID: "wgs84-geographic", name: "WGS84 經緯度",
                                                         ellipsoid: .wgs84, projection: .geographic)

    public static let twd97 = twd97TM2(centralMeridian: 121)

    /// 台灣常用的預設系統(選單順序)。
    public static let presets: [CoordinateSystem] = [
        twd97, twd97TM2(centralMeridian: 119), twd67TM2(centralMeridian: 121), twd67TM2(centralMeridian: 119), wgs84Geographic,
    ]

    public static func preset(id: String) -> CoordinateSystem? { presets.first { $0.presetID == id } }
}
