import XCTest
@testable import CoordSys

/// 通用 TM 投影與項目座標系統:對照舊版 TWD97 公式、Cube-a 實測樣本,並驗證正反算來回一致。
final class CoordinateSystemTests: XCTestCase {
    private let taipei = LatLon(lonDeg: 121.5170, latDeg: 25.0478, altM: 12)
    private let kinmen = LatLon(lonDeg: 118.3186, latDeg: 24.4321)

    func testTwd97PresetMatchesLegacyFormula() throws {
        for (ll, cm) in [(taipei, 121.0), (LatLon(lonDeg: 120.0, latDeg: 22.0), 121.0), (kinmen, 119.0)] {
            let legacy = Twd97.fromWgs84(ll, centralMeridianDeg: cm)
            let g = try XCTUnwrap(CoordinateSystem.twd97TM2(centralMeridian: cm).grid(from: ll))
            XCTAssertEqual(g.e, legacy.x, accuracy: 0.002)
            XCTAssertEqual(g.n, legacy.y, accuracy: 0.002)
        }
    }

    func testTwd67PresetMatchesLegacyFourParameters() throws {
        let legacy = Twd97.toTwd67(Twd97.fromWgs84(taipei))
        let g = try XCTUnwrap(CoordinateSystem.twd67TM2(centralMeridian: 121).grid(from: taipei))
        XCTAssertEqual(g.e, legacy.x, accuracy: 0.002)
        XCTAssertEqual(g.n, legacy.y, accuracy: 0.002)
    }

    /// Cube-a 項目 20260430_97 點 1:RTCM 廣播參考系統(TM 121、尺度 0.99999、東加 250000)下的 N/E。
    func testMatchesCubeSampleWithBroadcastScale() throws {
        var cs = CoordinateSystem.twd97
        cs.projection = .transverseMercator(TransverseMercator(centralMeridianDeg: 121, scaleFactor: 0.99999, falseEasting: 250_000))
        let g = try XCTUnwrap(cs.grid(from: LatLon(lonDeg: 120.79019273466666, latDeg: 24.493602878666668)))
        XCTAssertEqual(g.n, 2_709_950.040853, accuracy: 0.0005)
        XCTAssertEqual(g.e, 228_734.135376, accuracy: 0.0005)
    }

    func testRoundTripWithShiftOriginLatitudeAndPlanar() throws {
        let tm = TransverseMercator(centralMeridianDeg: 115, latitudeOfOriginDeg: 10, scaleFactor: 0.9996,
                                    falseEasting: 500_000, falseNorthing: 1_000_000)
        for cs in CoordinateSystem.presets + [
            CoordinateSystem(name: "自訂", ellipsoid: .wgs84, projection: .transverseMercator(tm),
                             shift: GridShift(dN: 244.09, dE: -1.38, dH: -19.57)),
        ] {
            for ll in [taipei, kinmen, LatLon(lonDeg: 114.36, latDeg: 10.37, altM: 3)] {
                let back = cs.latLon(from: cs.grid(from: ll) ?? GridPoint(n: ll.latDeg, e: ll.lonDeg, h: ll.altM))
                XCTAssertEqual(back.latDeg, ll.latDeg, accuracy: 1e-9, cs.name)
                XCTAssertEqual(back.lonDeg, ll.lonDeg, accuracy: 1e-9, cs.name)
                XCTAssertEqual(back.altM, ll.altM, accuracy: 1e-9, cs.name)
            }
        }
    }

    func testOriginLatitudeShiftsNorthingToZeroAtOrigin() throws {
        let tm = TransverseMercator(centralMeridianDeg: 115, latitudeOfOriginDeg: 10, scaleFactor: 1, falseEasting: 0)
        let p = tm.forward(latDeg: 10, lonDeg: 115, on: .grs80)
        XCTAssertEqual(p.n, 0, accuracy: 1e-6)
        XCTAssertEqual(p.e, 0, accuracy: 1e-6)
    }

    func testUtmZone51MatchesKnownValue() {
        // 臺北 101 附近,UTM 51N 已知約值(E 354,000、N 2,770,600 量級),與舊版 Utm 實作比對
        let tm = TransverseMercator(centralMeridianDeg: 123, scaleFactor: 0.9996, falseEasting: 500_000)
        let p = tm.forward(latDeg: taipei.latDeg, lonDeg: taipei.lonDeg, on: .wgs84)
        let legacy = Utm.fromWgs84(taipei, zone: 51)
        XCTAssertEqual(p.e, legacy.x, accuracy: 0.01)
        XCTAssertEqual(p.n, legacy.y, accuracy: 0.01)
    }

    func testGeographicSystemHasNoGrid() {
        XCTAssertNil(CoordinateSystem.wgs84Geographic.grid(from: taipei))
        XCTAssertEqual(CoordinateSystem.preset(id: "twd97-tm2-121"), .twd97)
    }

    func testEcefRoundTrip() {
        let el = Ellipsoid.grs80
        let x = el.ecef(latDeg: 24.5, lonDeg: 120.8, h: 190.6)
        let back = el.geodetic(x: x.x, y: x.y, z: x.z)
        XCTAssertEqual(back.latDeg, 24.5, accuracy: 1e-11)
        XCTAssertEqual(back.lonDeg, 120.8, accuracy: 1e-11)
        XCTAssertEqual(back.h, 190.6, accuracy: 1e-6)
        XCTAssertEqual(298.257220143, Ellipsoid(name: "TWD97_H", a: 6_378_137, b: 6_356_752.314).invF, accuracy: 1e-8,
                       "RTCM 1021 以公釐解析度廣播 a、b,換算的 1/f 與 Cube-a 顯示一致")
    }
}
