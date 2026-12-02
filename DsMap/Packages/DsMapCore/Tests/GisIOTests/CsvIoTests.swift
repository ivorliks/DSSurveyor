import XCTest
import CoordSys
import Survey
@testable import GisIO

final class CsvIoTests: XCTestCase {
    private func fixture(_ name: String) throws -> URL {
        try copyFixtures("xmap-csv", base: (name as NSString).deletingPathExtension, extensions: ["csv"])
            .appendingPathComponent(name)
    }

    func testRealT01WithWgs84Coordinates() throws {
        let points = try XCTUnwrap(CsvIo.read(try fixture("T01.csv")))
        XCTAssertEqual(4, points.count)
        XCTAssertEqual("Pt0001", points[0].name)
        XCTAssertEqual(120.66310233, points[0].position.lonDeg, accuracy: 1e-6)
        XCTAssertEqual(24.13126579, points[0].position.latDeg, accuracy: 1e-6)
        XCTAssertEqual(96.735, points[0].position.altM, accuracy: 1e-6)
        XCTAssertEqual(1, points[0].fixQuality)
        XCTAssertEqual(4, points[2].fixQuality)
    }

    func testReal888WithTwd97ProjectedCoordinates() throws {
        let points = try XCTUnwrap(CsvIo.read(try fixture("888.csv")))
        XCTAssertFalse(points.isEmpty)
        XCTAssertEqual("AK33-6_001", points[0].name)
        XCTAssertTrue((118.0...123.0).contains(points[0].position.lonDeg))
        XCTAssertTrue((21.0...26.0).contains(points[0].position.latDeg))
        XCTAssertEqual(4, points[0].fixQuality)
        XCTAssertEqual(2.0, points[0].antennaHeightM, accuracy: 1e-6)
    }

    func testWriteThenReadRoundTrips() throws {
        let original = [SurveyPoint(name: "P1", position: LatLon(121.5170, 25.0478, 12.3), timestampMillis: 1_700_000_000_000,
                                    antennaHeightM: 2.0, fixQuality: 4, code: "界址點", memo: "test,memo")]
        let file = try tempDir().appendingPathComponent("out.csv")
        try CsvIo.write(original, to: file)
        let r = try XCTUnwrap(CsvIo.read(file))
        XCTAssertEqual(1, r.count)
        XCTAssertEqual("P1", r[0].name)
        XCTAssertEqual(121.5170, r[0].position.lonDeg, accuracy: 1e-6)
        XCTAssertEqual(25.0478, r[0].position.latDeg, accuracy: 1e-6)
        XCTAssertEqual(12.3, r[0].position.altM, accuracy: 1e-6)
        XCTAssertEqual(4, r[0].fixQuality)
        XCTAssertEqual("界址點", r[0].code)
        XCTAssertEqual("test,memo", r[0].memo)
        XCTAssertEqual(1_700_000_000_000, r[0].timestampMillis)
    }

    func testBlankCodeWrittenAsDefaultReadBackBlank() throws {
        let file = try tempDir().appendingPathComponent("nocode.csv")
        try CsvIo.write([SurveyPoint(name: "P1", position: LatLon(121.5, 25.0), timestampMillis: 0)], to: file)
        let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\r\n")
        XCTAssertTrue(lines[1].contains(",Default,"))
        XCTAssertEqual("", try XCTUnwrap(CsvIo.read(file))[0].code)
    }

    func testPhotoPathRoundTrips() throws {
        let path = "/var/mobile/Containers/Data/Application/X/Documents/survey-photos/photo_1.jpg"
        let file = try tempDir().appendingPathComponent("photo.csv")
        try CsvIo.write([SurveyPoint(name: "P1", position: LatLon(121.5, 25.0), timestampMillis: 0, photoPath: path)], to: file)
        XCTAssertEqual(path, try XCTUnwrap(CsvIo.read(file))[0].photoPath)
    }

    func testWriteWithTwd97WritesProjectedMetersAndReadsBack() throws {
        let file = try tempDir().appendingPathComponent("twd97.csv")
        try CsvIo.write([SurveyPoint(name: "P1", position: LatLon(121.5170, 25.0478, 12.3), timestampMillis: 1_700_000_000_000, fixQuality: 4)],
                        to: file, crs: .twd97)
        let dataLine = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\r\n")[1]
        let x = try XCTUnwrap(Double(dataLine.components(separatedBy: ",")[2]))
        XCTAssertGreaterThan(x, 100_000)
        let r = try XCTUnwrap(CsvIo.read(file))
        XCTAssertEqual(121.5170, r[0].position.lonDeg, accuracy: 1e-3)
        XCTAssertEqual(25.0478, r[0].position.latDeg, accuracy: 1e-3)
    }

    func testUndoneRowIsSkipped() throws {
        let file = try tempDir().appendingPathComponent("undone.csv")
        try ("Time,Name,X,Y,Z,lyrCode,InstruH,Flag,Undone,Type,Memo,Photo\r\n" +
             "2022-01-01 00:00:00,Kept,121.5,25.0,10.0,Default,0.0,1,false,GPS,,\r\n" +
             "2022-01-01 00:00:01,Deleted,121.6,25.1,10.0,Default,0.0,1,true,GPS,,\r\n").write(to: file, atomically: true, encoding: .utf8)
        let r = try XCTUnwrap(CsvIo.read(file))
        XCTAssertEqual(["Kept"], r.map(\.name))
    }

    func testReadMissingFileReturnsNil() {
        XCTAssertNil(CsvIo.read(URL(fileURLWithPath: "/does-not-exist.csv")))
    }

    func testRtcmCorrectionRoundTrips() throws {
        let file = try tempDir().appendingPathComponent("corrected.csv")
        try CsvIo.write([SurveyPoint(name: "P1", position: LatLon(121.5170, 25.0478, 12.3), timestampMillis: 0,
                                     rtcmCorrection: RtcmCorrection(deltaLonDeg: 0.00001, deltaLatDeg: -0.00002, deltaHeightM: 0.05))], to: file)
        let c = try XCTUnwrap(XCTUnwrap(CsvIo.read(file))[0].correctedPosition())
        XCTAssertEqual(121.5170 + 0.00001, c.lonDeg, accuracy: 1e-6)
        XCTAssertEqual(25.0478 - 0.00002, c.latDeg, accuracy: 1e-6)
        XCTAssertEqual(12.3 + 0.05, c.altM, accuracy: 1e-3)
    }

    /// Z 寫地面高(天線高程 − 儀器高 − 相位中心偏移);讀回時還原成天線高程。沒有 AntPCO 欄的舊檔 Z 照舊當天線高程。
    func testZIsGroundHeightAndRoundTrips() throws {
        let file = try tempDir().appendingPathComponent("ground.csv")
        let p = SurveyPoint(name: "P1", position: LatLon(lonDeg: 121.5, latDeg: 25.0, altM: 100), timestampMillis: 0,
                            antennaHeightM: 2.0, phaseCenterOffsetM: 0.0514, tiltDeg: 12.5)
        XCTAssertEqual(97.9486, p.groundPosition.altM, accuracy: 1e-6)
        try CsvIo.write([p], to: file, crs: .wgs84)
        let text = try String(contentsOf: file, encoding: .utf8)
        let cols = text.components(separatedBy: "\r\n")[1].components(separatedBy: ",")
        XCTAssertEqual(97.9486, Double(cols[4])!, accuracy: 1e-6)
        let r = try XCTUnwrap(CsvIo.read(file))[0]
        XCTAssertEqual(100, r.position.altM, accuracy: 1e-4)
        XCTAssertEqual(0.0514, r.phaseCenterOffsetM!, accuracy: 1e-6)
        XCTAssertEqual(12.5, r.tiltDeg)

        let legacy = try tempDir().appendingPathComponent("legacy.csv")
        let old = text.replacingOccurrences(of: ",AntPCO,Tilt,CoordSys", with: "").replacingOccurrences(of: ",0.0514,12.5,WGS84\r\n", with: "\r\n")
        try old.write(to: legacy, atomically: true, encoding: .utf8)
        XCTAssertEqual(97.9486, try XCTUnwrap(CsvIo.read(legacy))[0].position.altM, accuracy: 1e-6)
    }

    /// CoordSys 欄逐列寫出各點的座標系統(含逗號時加引號),讀取不受影響。
    func testCoordSysColumnPerRow() throws {
        let file = try tempDir().appendingPathComponent("coordsys.csv")
        let pts = [SurveyPoint(name: "A", position: LatLon(121.5, 25.0), timestampMillis: 0),
                   SurveyPoint(name: "B", position: LatLon(121.6, 25.1), timestampMillis: 0)]
        try CsvIo.write(pts, to: file, precisionDigits: 3, projector: ShapefileCrs.twd97.fromWgs84,
                        systemName: { $0.name == "A" ? "TWD97" : "RTCM:TW, 校正" })
        let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\r\n")
        XCTAssertTrue(lines[0].hasSuffix(",Tilt,CoordSys"))
        XCTAssertEqual("TWD97", CsvIo.splitCsvLine(lines[1]).last)
        XCTAssertEqual("RTCM:TW, 校正", CsvIo.splitCsvLine(lines[2]).last)
        XCTAssertEqual(2, try XCTUnwrap(CsvIo.read(file)).count)
    }

    func testPointsWithoutCorrectionLeaveCorrColumnsBlank() throws {
        let file = try tempDir().appendingPathComponent("uncorrected.csv")
        try CsvIo.write([SurveyPoint(name: "P1", position: LatLon(121.5, 25.0), timestampMillis: 0)], to: file)
        let line = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\r\n")[1]
        XCTAssertTrue(line.hasSuffix(",,,0,,WGS84"))
        let r = try XCTUnwrap(CsvIo.read(file))
        XCTAssertNil(r[0].rtcmCorrection)
        XCTAssertNil(r[0].correctedPosition())
    }

    // MARK: 無表頭簡易點位清單

    private func assertPlausibleTaiwan(_ points: [SurveyPoint], count: Int, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(count, points.count, file: file, line: line)
        for p in points {
            XCTAssertTrue((118.0...123.0).contains(p.position.lonDeg), "lon=\(p.position.lonDeg)", file: file, line: line)
            XCTAssertTrue((21.0...26.0).contains(p.position.latDeg), "lat=\(p.position.latDeg)", file: file, line: line)
        }
    }

    func testHeaderlessLatLonZ() throws {
        let p = try XCTUnwrap(CsvIo.read(try fixture("testPt.csv")))
        assertPlausibleTaiwan(p, count: 21)
        XCTAssertEqual(24.04920341, p[0].position.latDeg, accuracy: 1e-6)
        XCTAssertEqual(120.6592462, p[0].position.lonDeg, accuracy: 1e-6)
        XCTAssertEqual(71.061, p[0].position.altM, accuracy: 1e-6)
        XCTAssertEqual("Pt1", p[0].name)
    }

    func testHeaderlessIdLatLonZUsesIdAsName() throws {
        let p = try XCTUnwrap(CsvIo.read(try fixture("testPt2.csv")))
        assertPlausibleTaiwan(p, count: 21)
        XCTAssertEqual("1", p[0].name)
        XCTAssertEqual(24.04920341, p[0].position.latDeg, accuracy: 1e-6)
        XCTAssertEqual(120.6592462, p[0].position.lonDeg, accuracy: 1e-6)
    }

    func testHeaderlessLonLatZReversedOrder() throws {
        let p = try XCTUnwrap(CsvIo.read(try fixture("testPt3.csv")))
        assertPlausibleTaiwan(p, count: 21)
        XCTAssertEqual(24.04920341, p[0].position.latDeg, accuracy: 1e-6)
        XCTAssertEqual(120.6592462, p[0].position.lonDeg, accuracy: 1e-6)
    }

    func testHeaderlessIdCodeLatLonZJoinsLeadingFieldsAsName() throws {
        let p = try XCTUnwrap(CsvIo.read(try fixture("testPt4.csv")))
        assertPlausibleTaiwan(p, count: 21)
        XCTAssertEqual("1-A", p[0].name)
        XCTAssertEqual("2-B", p[1].name)
    }
}
