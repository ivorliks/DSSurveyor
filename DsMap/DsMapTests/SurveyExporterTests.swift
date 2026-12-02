import CoordSys
import GisIO
import Survey
import XCTest
@testable import DsMap

/// 成果匯出:CSV 的 X/Y 優先用記錄當下存的平面座標、CoordSys 欄逐列標示系統、混用多種系統時回報。
@MainActor
final class SurveyExporterTests: XCTestCase {
    private var base: URL!
    private var service: CoordinateService!
    private var exported: [URL] = []

    override func setUp() async throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("dsmap-exp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let settings = makeSettings()
        let projects = ProjectStore(settings: settings, baseDirectory: base, documentsRoot: base,
                                    defaults: UserDefaults(suiteName: "dsmap-exp-\(UUID().uuidString)")!)
        var info = projects.current
        info.coordinates = ProjectCoordinateSettings(manual: .twd97)
        try projects.update(info)
        service = CoordinateService(projects: projects, session: GnssSession(settings: settings))
    }

    override func tearDown() async throws {
        for url in exported { try? FileManager.default.removeItem(at: url) }
        try? FileManager.default.removeItem(at: base)
    }

    private func rows(_ url: URL) throws -> [[String]] {
        exported.append(url)
        return try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\r\n")
            .filter { !$0.isEmpty }.map(CsvIo.splitCsvLine)
    }

    func testStoredGridWinsAndCoordSysColumnPerRow() throws {
        let current = service.systemLabel(transform: nil)
        let stored = GridPoint(n: 2_771_000.123, e: 302_000.456, h: 12.345)
        let points = [
            SurveyPoint(name: "A", position: offsetMeters(0, 0), timestampMillis: 0, grid: stored, gridSystem: current),
            SurveyPoint(name: "B", position: offsetMeters(10, 0), timestampMillis: 0),
        ]
        let r = try SurveyExporter.exportCSV(points, coordinates: service)
        let csv = try rows(r.url)
        let header = csv[0]
        let x = try XCTUnwrap(header.firstIndex(of: "X")), sys = try XCTUnwrap(header.firstIndex(of: "CoordSys"))
        XCTAssertEqual("302000.456", csv[1][x], "有存平面座標的點直接用存的值,不重算")
        XCTAssertEqual(current, csv[1][sys])
        XCTAssertEqual(current, csv[2][sys], "沒存平面座標的點用目前的系統換算,標目前的系統")
        XCTAssertEqual([current], r.systems)
    }

    /// 只有廣播參數代碼不同(VRS 依位置更新參數)不算混用;不同系統才算。舊點有平面座標但沒記系統時留空、不列入。
    func testMixedSystemsAreReportedIgnoringBroadcastFingerprint() throws {
        let g = GridPoint(n: 2_771_000, e: 302_000, h: 10)
        let points = [
            SurveyPoint(name: "A", position: testOrigin, timestampMillis: 0, grid: g, gridSystem: "RTCM:TWD97 [0A1B2C3D]"),
            SurveyPoint(name: "B", position: testOrigin, timestampMillis: 0, grid: g, gridSystem: "RTCM:TWD97 [FFFF0000]"),
            SurveyPoint(name: "C", position: testOrigin, timestampMillis: 0, grid: g, gridSystem: "TWD67"),
            SurveyPoint(name: "D", position: testOrigin, timestampMillis: 0, grid: g, gridSystem: nil),
        ]
        let r = try SurveyExporter.exportCSV(points, coordinates: service)
        XCTAssertEqual(["RTCM:TWD97", "TWD67"], r.systems)
        let csv = try rows(r.url)
        let sys = try XCTUnwrap(csv[0].firstIndex(of: "CoordSys"))
        XCTAssertEqual(["RTCM:TWD97 [0A1B2C3D]", "RTCM:TWD97 [FFFF0000]", "TWD67", ""], csv[1...].map { $0[sys] })
    }

    func testWgs84ExportLabelsEveryRow() throws {
        let points = [SurveyPoint(name: "A", position: testOrigin, timestampMillis: 0,
                                  grid: GridPoint(n: 1, e: 2, h: 3), gridSystem: "TWD97")]
        let r = try SurveyExporter.exportCSV(points, coordinates: nil)
        XCTAssertEqual(["WGS84"], r.systems)
        let csv = try rows(r.url)
        let x = try XCTUnwrap(csv[0].firstIndex(of: "X"))
        XCTAssertEqual(testOrigin.lonDeg, Double(csv[1][x])!, accuracy: 1e-8, "經緯度匯出不用存的平面座標")
        XCTAssertEqual("WGS84", csv[1].last)
    }

    func testEmptyListThrows() {
        XCTAssertThrowsError(try SurveyExporter.exportCSV([], coordinates: service))
    }
}

/// 存檔失敗要被記下、成功後清除(畫面警告列依此顯示)。
@MainActor
final class SaveHealthTests: XCTestCase {
    func testFailureIsRecordedAndClearedBySuccess() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dsmap-save-\(UUID().uuidString)")
        let url = dir.appendingPathComponent("survey-points.json")
        let key = "\(dir.lastPathComponent)/survey-points.json"
        defer { try? FileManager.default.removeItem(at: dir) }

        XCTAssertFalse(SaveHealth.write(["a"], to: url), "資料夾不存在,寫入失敗")
        await pump(until: { SaveHealth.shared.failures[key] != nil })
        XCTAssertNotNil(SaveHealth.shared.message)

        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        XCTAssertTrue(SaveHealth.write(["a"], to: url))
        await pump(until: { SaveHealth.shared.failures[key] == nil })
        XCTAssertEqual(["a"], try JSONDecoder().decode([String].self, from: Data(contentsOf: url)))
    }

    func testOutOfSpaceIsDescribedPlainly() {
        let e = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)
        XCTAssertEqual(String(localized: "儲存空間不足"), SaveHealth.describe(e))
    }
}
