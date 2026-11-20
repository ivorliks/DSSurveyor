import CoordSys
import Foundation

/// 修正後 − 修正前的經緯度/橢球高差值(度/度/公尺),套用到任一 WGS84 座標即得修正後座標。
public struct DatumDelta: Equatable, Sendable {
    public var deltaLonDeg: Double
    public var deltaLatDeg: Double
    public var deltaHeightM: Double
}

private struct Ecef { var x: Double, y: Double, z: Double }

/// 用 RTCM 1021(七參數 Helmert)+ 選用的 1023(4x4 殘差網格)算出「這個 WGS84 座標要修正多少」
/// (對應原 dtMap `RtcmObj.Transfer.transfer_Delta()`)。回傳差值而非絕對座標,原始資料不被覆寫。
public enum DatumTransformCalculator {
    private static let semiMajorAxisM = 6378137.0
    private static let flattening = 1.0 / 298.257223563

    public static func computeDelta(measured: LatLon, helmert: HelmertParams, grid: ResidualGrid? = nil) -> DatumDelta {
        let source = toEcef(measured)
        let target: Ecef
        switch helmert.transformIndicator {
        case 0: target = applyLinearHelmert(source, helmert)
        case 1: target = applyStrictHelmert(source, helmert)
        // 2=Molodensky-abridged, 3=Molodensky-Badekas:原版 switch 也沒有這兩個 case,維持原座標(只靠 1023)。
        default: target = source
        }
        let t = toLatLon(target)
        var lon = t.lonDeg, lat = t.latDeg, height = t.altM

        if let grid, grid.deltaEwDeg > 0, grid.deltaNsDeg > 0 {
            let residual = interpolateGrid(grid, lon: lon, lat: lat)
            if grid.horizontalIndicator == 1 { lon += grid.meanLonDeg + residual.dLonDeg }
            if grid.verticalIndicator == 1 { lat += grid.meanLatDeg + residual.dLatDeg }
            switch helmert.heightIndicator {
            case 1: height -= grid.meanHeightM + residual.dHeightM
            case 2: height += grid.meanHeightM + residual.dHeightM
            default: break
            }
        }
        return DatumDelta(deltaLonDeg: lon - measured.lonDeg, deltaLatDeg: lat - measured.latDeg, deltaHeightM: height - measured.altM)
    }

    private static func toEcef(_ ll: LatLon) -> Ecef {
        let phi = ll.latDeg * .pi / 180
        let lambda = ll.lonDeg * .pi / 180
        let h = ll.altM
        let a = semiMajorAxisM
        let b = a * (1 - flattening)
        let e2 = 1 - pow(b / a, 2)
        let n = a / sqrt(1 - e2 * pow(sin(phi), 2))
        return Ecef(x: (n + h) * cos(phi) * cos(lambda),
                    y: (n + h) * cos(phi) * sin(lambda),
                    z: (n * pow(b / a, 2) + h) * sin(phi))
    }

    private static func toLatLon(_ e: Ecef) -> LatLon {
        let a = semiMajorAxisM
        let e2 = 1 - pow(1 - flattening, 2)
        let p = sqrt(e.x * e.x + e.y * e.y)
        // 原版用 atan(y/x) 再依 x 符號補 π/2π,僅在 x<0,y>0(含台灣)正確;atan2 於各象限皆正確且台灣結果相同。
        let lambda = atan2(e.y, e.x)
        var phi = atan(e.z / ((1 - e2) * p))
        let var1 = e.z / p
        let var2 = e2 * a / p
        for _ in 0..<10 { phi = atan(var1 + var2 * sin(phi) / sqrt(1 - e2 * pow(sin(phi), 2))) }
        let nt = a / sqrt(1 - e2 * pow(sin(phi), 2))
        let height = p / cos(phi) - nt
        return LatLon(lonDeg: lambda * 180 / .pi, latDeg: phi * 180 / .pi, altM: height)
    }

    /// 線性(近似)七參數轉換(小角度近似)。
    private static func applyLinearHelmert(_ p: Ecef, _ h: HelmertParams) -> Ecef {
        let m = 1 + h.scalePpm / 1_000_000
        return Ecef(x: h.dXm + m * (p.x + p.y * h.rZRad - p.z * h.rYRad),
                    y: h.dYm + m * (-p.x * h.rZRad + p.y + p.z * h.rXRad),
                    z: h.dZm + m * (p.x * h.rYRad - p.y * h.rXRad + p.z))
    }

    /// 嚴密七參數轉換(完整 Rz·Ry·Rx 旋轉矩陣)。
    private static func applyStrictHelmert(_ p: Ecef, _ h: HelmertParams) -> Ecef {
        let sinRx = sin(h.rXRad), cosRx = cos(h.rXRad)
        let sinRy = sin(h.rYRad), cosRy = cos(h.rYRad)
        let sinRz = sin(h.rZRad), cosRz = cos(h.rZRad)
        let m = 1 + h.scalePpm / 1_000_000
        let x = h.dXm + m * (p.x * cosRz * cosRy
            + p.y * (sinRz * cosRx + cosRz * sinRy * sinRx)
            + p.z * (sinRz * sinRx - cosRz * sinRy * cosRx))
        let y = h.dYm + m * (-p.x * sinRz * cosRy
            + p.y * (cosRz * cosRx - sinRz * sinRy * sinRx)
            + p.z * (cosRz * sinRx + sinRz * sinRy * cosRx))
        let z = h.dZm + m * (p.x * sinRy - p.y * cosRy * sinRx + p.z * cosRy * cosRx)
        return Ecef(x: x, y: y, z: z)
    }

    /// 4x4 殘差網格的雙線性內插:先依目標點相對網格原點的偏移判斷落在哪個 2x2 子網格(9 種),再內插。
    /// 網格點編號(列優先,0=西北角):00 01 02 03 / 04 05 06 07 / 08 09 10 11 / 12 13 14 15
    private static func interpolateGrid(_ grid: ResidualGrid, lon: Double, lat: Double) -> ResidualGridPoint {
        let dx = (lon - grid.originLonDeg) / grid.deltaEwDeg
        let dy = -(lat - grid.originLatDeg) / grid.deltaNsDeg
        let pts = grid.residualPts

        let rx: Double, ry: Double, idx: [Int]
        if abs(dx) <= 0.5 && abs(dy) <= 0.5 { (rx, ry, idx) = (dx + 0.5, dy + 0.5, [5, 6, 9, 10]) }
        else if abs(dx) <= 0.5 && dy > 0.5 { (rx, ry, idx) = (dx + 0.5, dy + 1.5, [1, 2, 5, 6]) }
        else if abs(dx) <= 0.5 { (rx, ry, idx) = (dx + 0.5, dy - 0.5, [9, 10, 13, 14]) }
        else if dx > 0.5 && abs(dy) <= 0.5 { (rx, ry, idx) = (dx - 0.5, dy + 0.5, [6, 7, 10, 11]) }
        else if dx > 0.5 && dy > 0.5 { (rx, ry, idx) = (dx - 0.5, dy + 1.5, [2, 3, 6, 7]) }
        else if dx > 0.5 { (rx, ry, idx) = (dx - 0.5, dy - 0.5, [10, 11, 14, 15]) }
        else if abs(dy) <= 0.5 { (rx, ry, idx) = (dx + 1.5, dy + 0.5, [4, 5, 8, 9]) }
        else if dy > 0.5 { (rx, ry, idx) = (dx + 1.5, dy + 1.5, [0, 1, 4, 5]) }
        else { (rx, ry, idx) = (dx + 1.5, dy - 0.5, [8, 9, 12, 13]) }

        let p0 = pts[idx[0]], p1 = pts[idx[1]], p2 = pts[idx[2]], p3 = pts[idx[3]]

        func lerp2(_ a0: Double, _ a1: Double, _ a2: Double, _ a3: Double) -> Double {
            let top = rx * a1 + (1 - rx) * a0
            let bottom = rx * a3 + (1 - rx) * a2
            return ry * bottom + (1 - ry) * top
        }

        return ResidualGridPoint(
            dLonDeg: lerp2(p0.dLonDeg, p1.dLonDeg, p2.dLonDeg, p3.dLonDeg),
            dLatDeg: lerp2(p0.dLatDeg, p1.dLatDeg, p2.dLatDeg, p3.dLatDeg),
            dHeightM: lerp2(p0.dHeightM, p1.dHeightM, p2.dHeightM, p3.dHeightM)
        )
    }
}
