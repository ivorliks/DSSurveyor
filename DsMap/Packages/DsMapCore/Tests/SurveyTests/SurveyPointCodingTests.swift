import CoordSys
import Foundation
import XCTest
@testable import Survey

/// 2026-10-29 起 `accuracyM` 是 GST 水平精度(公尺),另存 `hdop`、`geoidSeparationM`;舊資料的 "accuracyM" 是 HDOP。
final class SurveyPointCodingTests: XCTestCase {
    private func decode(_ json: String) throws -> SurveyPoint {
        try JSONDecoder().decode(SurveyPoint.self, from: Data(json.utf8))
    }

    private let head = #""id":"6F1E0000-0000-4000-8000-000000000001","name":"P1","position":{"lonDeg":120.6,"latDeg":24.1,"altM":80},"timestampMillis":1"#

    func testLegacyAccuracyIsMovedToHdop() throws {
        let p = try decode("{\(head),\"satelliteCount\":12,\"accuracyM\":0.7,\"antennaHeightM\":2,\"fixQuality\":4,\"code\":\"\"}")
        XCTAssertEqual(p.hdop, 0.7)
        XCTAssertNil(p.accuracyM, "舊資料沒有真的公尺精度")
        XCTAssertNil(p.geoidSeparationM)
        XCTAssertEqual(p.satelliteCount, 12)
        XCTAssertEqual(p.antennaHeightM, 2)

        let zero = try decode("{\(head),\"satelliteCount\":0,\"accuracyM\":0,\"antennaHeightM\":0,\"fixQuality\":0,\"code\":\"\"}")
        XCTAssertNil(zero.hdop, "匯入、計算的點舊資料存 0,代表沒有")
    }

    func testRoundTripKeepsNewFieldsAndIsNotMisreadAsLegacy() throws {
        let p = SurveyPoint(name: "P", position: LatLon(lonDeg: 121, latDeg: 25, altM: 10), timestampMillis: 5,
                            satelliteCount: 20, accuracyM: 0.012, hdop: 0.6, geoidSeparationM: 0, antennaHeightM: 1.8,
                            fixQuality: 4, grid: GridPoint(n: 2_700_000, e: 300_000, h: 8.2), gridSystem: "TWD97 / TM2 121")
        let data = try JSONEncoder().encode(p)
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(json.contains("\"accuracyM\""), "新資料不再寫舊鍵名")
        XCTAssertEqual(try JSONDecoder().decode(SurveyPoint.self, from: data), p)

        // 只有公尺精度、沒有 HDOP 的新點,重讀後不能被當成舊資料
        var noHdop = p
        noHdop.hdop = nil
        XCTAssertEqual(try JSONDecoder().decode(SurveyPoint.self, from: JSONEncoder().encode(noHdop)), noHdop)
        var nothing = p
        nothing.hdop = nil
        nothing.accuracyM = nil
        XCTAssertEqual(try JSONDecoder().decode(SurveyPoint.self, from: JSONEncoder().encode(nothing)), nothing)
    }
}
