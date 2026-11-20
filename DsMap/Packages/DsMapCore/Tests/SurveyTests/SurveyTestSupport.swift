import CoordSys

let testOrigin = LatLon(121.5170, 25.0478) // 台北車站附近

/// 以 TWD97 平面公尺偏移量從 `origin` 推算一個 WGS84 點。
func offsetMeters(_ dx: Double, _ dy: Double, from origin: LatLon = testOrigin) -> LatLon {
    let base = Twd97.fromWgs84(origin)
    return Twd97.toWgs84(ProjectedPoint(x: base.x + dx, y: base.y + dy, z: base.z))
}
