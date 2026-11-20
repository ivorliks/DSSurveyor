import CoordSys
import Gnss
import XCTest
@testable import DsMap

/// 記錄點的品質欄位:外接接收機存 GST 精度、HDOP 與大地起伏;內建定位(HDOP 是假值)一律不存。
final class PointQualityTests: XCTestCase {
    private func fix(hdop: Double, sigma: Double?, geoid: Double) -> GnssFix {
        GnssFix(position: LatLon(lonDeg: 121, latDeg: 25, altM: 30), fixQuality: 4, satelliteCount: 20, hdop: hdop,
                timestampMillis: 1, horizontalErrorM: sigma, geoidSeparationM: geoid)
    }

    func testExternalReceiver() {
        let q = RecordingCoordinator.quality(fix(hdop: 0.7, sigma: 0.012, geoid: 0), builtIn: false)
        XCTAssertEqual(q.accuracyM, 0.012)
        XCTAssertEqual(q.hdop, 0.7)
        XCTAssertEqual(q.geoidSeparationM, 0, "S880:大地起伏 0 → 高程是橢球高")
        let noGst = RecordingCoordinator.quality(fix(hdop: 0, sigma: nil, geoid: 19.8), builtIn: false)
        XCTAssertNil(noGst.accuracyM, "沒有 GST 不要拿 HDOP 充數")
        XCTAssertNil(noGst.hdop, "GGA 的 HDOP 欄空白(0)存 nil")
        XCTAssertEqual(noGst.geoidSeparationM, 19.8)
    }

    func testBuiltInLocationStoresNothing() {
        let q = RecordingCoordinator.quality(fix(hdop: 1.0, sigma: nil, geoid: 0), builtIn: true)
        XCTAssertNil(q.accuracyM)
        XCTAssertNil(q.hdop)
        XCTAssertNil(q.geoidSeparationM)
    }
}
