import CoordSys

public struct LatLonBounds: Equatable, Sendable {
    public var minLon: Double
    public var minLat: Double
    public var maxLon: Double
    public var maxLat: Double

    public init(minLon: Double, minLat: Double, maxLon: Double, maxLat: Double) {
        self.minLon = minLon
        self.minLat = minLat
        self.maxLon = maxLon
        self.maxLat = maxLat
    }
}

extension Layer {
    /// 圖層內所有圖徵的 WGS84 包圍盒;無圖徵回傳 nil。
    public func bounds() -> LatLonBounds? {
        var b = LatLonBounds(minLon: .infinity, minLat: .infinity, maxLon: -.infinity, maxLat: -.infinity)
        var any = false
        func include(_ pt: LatLon) {
            any = true
            b.minLon = min(b.minLon, pt.lonDeg)
            b.maxLon = max(b.maxLon, pt.lonDeg)
            b.minLat = min(b.minLat, pt.latDeg)
            b.maxLat = max(b.maxLat, pt.latDeg)
        }
        points.forEach { include($0.locate) }
        lines.forEach { $0.parts.forEach { $0.forEach(include) } }
        polygons.forEach { $0.rings.forEach { $0.forEach(include) } }
        texts.forEach { include($0.locate) }
        return any ? b : nil
    }
}
