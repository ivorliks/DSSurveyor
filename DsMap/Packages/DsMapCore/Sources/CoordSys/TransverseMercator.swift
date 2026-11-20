import Foundation

/// 橫麥卡托(TM)投影,Krüger 級數(展開到 n⁶,全分帶誤差在 0.1 mm 以下),任意橢球、原點緯度。
/// TWD97 TM2(中央經線 121°/119°、尺度 0.9999、東加 250000)與 UTM 都是它的特例。
public struct TransverseMercator: Codable, Equatable, Hashable, Sendable {
    public var centralMeridianDeg: Double
    /// 原點緯度(TWD97、UTM 為 0)。
    public var latitudeOfOriginDeg: Double
    public var scaleFactor: Double
    public var falseEasting: Double
    public var falseNorthing: Double

    public init(centralMeridianDeg: Double, latitudeOfOriginDeg: Double = 0, scaleFactor: Double,
                falseEasting: Double, falseNorthing: Double = 0) {
        self.centralMeridianDeg = centralMeridianDeg
        self.latitudeOfOriginDeg = latitudeOfOriginDeg
        self.scaleFactor = scaleFactor
        self.falseEasting = falseEasting
        self.falseNorthing = falseNorthing
    }

    /// 大地座標(度)→ 平面座標 (東, 北)。
    public func forward(latDeg: Double, lonDeg: Double, on ellipsoid: Ellipsoid) -> (e: Double, n: Double) {
        let s = Series(ellipsoid)
        let (xi, eta) = s.xiEta(latDeg * .pi / 180, (lonDeg - centralMeridianDeg) * .pi / 180)
        let n0 = scaleFactor * s.rectifyingRadius * s.xiEta(latitudeOfOriginDeg * .pi / 180, 0).xi
        return (falseEasting + scaleFactor * s.rectifyingRadius * eta,
                falseNorthing + scaleFactor * s.rectifyingRadius * xi - n0)
    }

    /// 平面座標 → 大地座標(度)。
    public func inverse(e: Double, n: Double, on ellipsoid: Ellipsoid) -> (latDeg: Double, lonDeg: Double) {
        let s = Series(ellipsoid)
        let n0 = scaleFactor * s.rectifyingRadius * s.xiEta(latitudeOfOriginDeg * .pi / 180, 0).xi
        let xi = (n - falseNorthing + n0) / (scaleFactor * s.rectifyingRadius)
        let eta = (e - falseEasting) / (scaleFactor * s.rectifyingRadius)
        let (lat, dLon) = s.latDLon(xi, eta)
        return (lat * 180 / .pi, centralMeridianDeg + dLon * 180 / .pi)
    }

    /// Krüger 級數係數(Karney 2011 的 n 展開)。
    private struct Series {
        let rectifyingRadius: Double
        let alpha: [Double]
        let beta: [Double]
        let e: Double

        init(_ el: Ellipsoid) {
            let n = el.f / (2 - el.f)
            let n2 = n * n, n3 = n2 * n, n4 = n3 * n, n5 = n4 * n, n6 = n5 * n
            rectifyingRadius = el.a / (1 + n) * (1 + n2 / 4 + n4 / 64 + n6 / 256)
            alpha = [
                n / 2 - 2 * n2 / 3 + 5 * n3 / 16 + 41 * n4 / 180 - 127 * n5 / 288 + 7891 * n6 / 37800,
                13 * n2 / 48 - 3 * n3 / 5 + 557 * n4 / 1440 + 281 * n5 / 630 - 1983433 * n6 / 1935360,
                61 * n3 / 240 - 103 * n4 / 140 + 15061 * n5 / 26880 + 167603 * n6 / 181440,
                49561 * n4 / 161280 - 179 * n5 / 168 + 6601661 * n6 / 7257600,
                34729 * n5 / 80640 - 3418889 * n6 / 1995840,
                212378941 * n6 / 319334400,
            ]
            beta = [
                n / 2 - 2 * n2 / 3 + 37 * n3 / 96 - n4 / 360 - 81 * n5 / 512 + 96199 * n6 / 604800,
                n2 / 48 + n3 / 15 - 437 * n4 / 1440 + 46 * n5 / 105 - 1118711 * n6 / 3870720,
                17 * n3 / 480 - 37 * n4 / 840 - 209 * n5 / 4480 + 5569 * n6 / 90720,
                4397 * n4 / 161280 - 11 * n5 / 504 - 830251 * n6 / 7257600,
                4583 * n5 / 161280 - 108847 * n6 / 3991680,
                20648693 * n6 / 638668800,
            ]
            e = el.e2.squareRoot()
        }

        func xiEta(_ lat: Double, _ dLon: Double) -> (xi: Double, eta: Double) {
            let t = sinh(atanh(sin(lat)) - e * atanh(e * sin(lat)))
            let xiP = atan2(t, cos(dLon))
            let etaP = atanh(sin(dLon) / (1 + t * t).squareRoot())
            var xi = xiP, eta = etaP
            for (j, a) in alpha.enumerated() {
                let k = Double(2 * (j + 1))
                xi += a * sin(k * xiP) * cosh(k * etaP)
                eta += a * cos(k * xiP) * sinh(k * etaP)
            }
            return (xi, eta)
        }

        func latDLon(_ xi: Double, _ eta: Double) -> (lat: Double, dLon: Double) {
            var xiP = xi, etaP = eta
            for (j, b) in beta.enumerated() {
                let k = Double(2 * (j + 1))
                xiP -= b * sin(k * xi) * cosh(k * eta)
                etaP -= b * cos(k * xi) * sinh(k * eta)
            }
            let tau0 = sin(xiP) / (sinh(etaP) * sinh(etaP) + cos(xiP) * cos(xiP)).squareRoot()
            // 由保角緯度的 tan 迭代回大地緯度的 tan(Karney 2011 式 19–21)
            var tau = tau0
            for _ in 0..<6 {
                let sigma = sinh(e * atanh(e * tau / (1 + tau * tau).squareRoot()))
                let tauP = tau * (1 + sigma * sigma).squareRoot() - sigma * (1 + tau * tau).squareRoot()
                let dTau = (tau0 - tauP) / (1 + tauP * tauP).squareRoot()
                    * (1 + (1 - e * e) * tau * tau) / ((1 - e * e) * (1 + tau * tau).squareRoot())
                tau += dTau
                if abs(dTau) < 1e-14 { break }
            }
            return (atan(tau), atan2(sinh(etaP), cos(xiP)))
        }
    }
}
