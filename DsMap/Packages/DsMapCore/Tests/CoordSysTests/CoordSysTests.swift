import XCTest
@testable import CoordSys

final class Twd97Tests: XCTestCase {
    private let samplePoints = [
        LatLon(lonDeg: 121.5170, latDeg: 25.0478), // 台北車站附近
        LatLon(lonDeg: 120.3014, latDeg: 22.6295), // 高雄車站附近
        LatLon(lonDeg: 121.6739, latDeg: 24.1477), // 花蓮市附近
    ]

    func testWgs84ToTwd97RoundTripWithinCentimeter() {
        for ll in samplePoints {
            let back = Twd97.toWgs84(Twd97.fromWgs84(ll))
            XCTAssertEqual(ll.lonDeg, back.lonDeg, accuracy: 1e-7)
            XCTAssertEqual(ll.latDeg, back.latDeg, accuracy: 1e-7)
        }
    }

    /// 參考值:PROJ 9(pyproj,EPSG:4326 → EPSG:3826)。
    private let projReference: [(LatLon, Double, Double)] = [
        (LatLon(lonDeg: 121.5170, latDeg: 25.0478), 302166.2269, 2771171.6411),
        (LatLon(lonDeg: 120.3014, latDeg: 22.6295), 178189.6962, 2503425.9808),
        (LatLon(lonDeg: 121.6739, latDeg: 24.1477), 318486.2421, 2671545.4060),
        (LatLon(lonDeg: 120.0, latDeg: 23.5), 147865.6180, 2600006.7746),
        (LatLon(lonDeg: 122.0, latDeg: 24.5), 351348.0477, 2710765.3026),
    ]

    func testForwardMatchesProjWithinMillimeter() {
        for (ll, x, y) in projReference {
            let p = Twd97.fromWgs84(ll)
            XCTAssertEqual(x, p.x, accuracy: 0.001)
            XCTAssertEqual(y, p.y, accuracy: 0.001)
        }
    }

    func testInverseMatchesProjWithinMillimeterAcrossTheZone() {
        // 含分帶邊緣(120°、122°)——c1 公式錯誤時這裡差 2.5 公分
        for (ll, x, y) in projReference {
            let back = Twd97.fromWgs84(Twd97.toWgs84(ProjectedPoint(x: x, y: y)))
            XCTAssertEqual(x, back.x, accuracy: 0.001)
            XCTAssertEqual(y, back.y, accuracy: 0.001)
        }
    }

    func testTwd97Twd67FourParameterShiftRoundTrip() {
        for ll in samplePoints {
            let pt97 = Twd97.fromWgs84(ll)
            let pt67 = Twd97.toTwd67(pt97)
            let back97 = Twd97.fromTwd67(pt67)
            XCTAssertEqual(pt97.x, back97.x, accuracy: 1e-6)
            XCTAssertEqual(pt97.y, back97.y, accuracy: 1e-6)
            // 臺灣本島範圍內,TWD67 坐標 X 約比 TWD97 小 828 公尺、Y 約大 205 公尺
            XCTAssertEqual(pt97.x - pt67.x, 828, accuracy: 10)
            XCTAssertEqual(pt97.y - pt67.y, -205, accuracy: 10)
        }
    }

    func testOutlyingCentralMeridianDiffersFromMain() {
        let ll = LatLon(lonDeg: 119.6, latDeg: 23.5)
        let main = Twd97.fromWgs84(ll, centralMeridianDeg: Twd97.centralMeridianMain)
        let outlying = Twd97.fromWgs84(ll, centralMeridianDeg: Twd97.centralMeridianOutlying)
        XCTAssertGreaterThan(abs(main.x - outlying.x), 1.0)
    }
}

final class UtmTests: XCTestCase {
    private let samplePoints = [
        LatLon(lonDeg: 121.5170, latDeg: 25.0478),
        LatLon(lonDeg: 120.3014, latDeg: 22.6295),
        LatLon(lonDeg: 2.3522, latDeg: 48.8566),
    ]

    func testWgs84ToUtmRoundTripWithinCentimeter() {
        for ll in samplePoints {
            let r = Utm.fromWgs84(ll)
            let back = Utm.toWgs84(r.point, zone: r.zone)
            XCTAssertEqual(ll.lonDeg, back.lonDeg, accuracy: 1e-7)
            XCTAssertEqual(ll.latDeg, back.latDeg, accuracy: 1e-7)
        }
    }

    func testTaiwanPointsFallInZone51() {
        XCTAssertEqual(51, Utm.fromWgs84(LatLon(lonDeg: 121.5170, latDeg: 25.0478)).zone)
        XCTAssertEqual(51, Utm.fromWgs84(LatLon(lonDeg: 120.3014, latDeg: 22.6295)).zone)
    }
}
