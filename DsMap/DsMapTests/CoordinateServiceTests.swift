import CoordSys
import Survey
import XCTest
@testable import DsMap

/// 項目座標系統:舊版設定轉換、作用中系統的模式、記錄點時存平面座標、項目資料夾的 SP 檔。
@MainActor
final class CoordinateServiceTests: XCTestCase {
    private var base: URL!
    private var settings: AppSettings!
    private var projects: ProjectStore!
    private var session: GnssSession!
    private var service: CoordinateService!

    override func setUp() async throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("dsmap-cs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        settings = makeSettings()
        projects = ProjectStore(settings: settings, baseDirectory: base, documentsRoot: base,
                                defaults: UserDefaults(suiteName: "dsmap-cs-\(UUID().uuidString)")!)
        session = GnssSession(settings: settings)
        service = CoordinateService(projects: projects, session: session)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: base) }

    private func setCoordinates(_ c: ProjectCoordinateSettings) throws {
        var info = projects.current
        info.coordinates = c
        try projects.update(info)
    }

    func testLegacyProjectJsonDecodesOldCrs() throws {
        let json = #"{"id":"\#(UUID().uuidString)","name":"舊項目","createdAt":0,"coordSystem":"TWD67","useLocalization":true}"#
        let info = try JSONDecoder().decode(ProjectInfo.self, from: Data(json.utf8))
        XCTAssertEqual("twd67-tm2-121", info.coordinates.manual.presetID)
        XCTAssertEqual(.manual, info.coordinates.source)
        XCTAssertTrue(info.useLocalization)
        XCTAssertEqual(info, try JSONDecoder().decode(ProjectInfo.self, from: JSONEncoder().encode(info)))
    }

    func testManualModeUsesProjectSystem() throws {
        XCTAssertEqual(.manual, service.mode)
        let g = try XCTUnwrap(service.grid(testOrigin))
        let legacy = Twd97.fromWgs84(testOrigin)
        XCTAssertEqual(g.e, legacy.x, accuracy: 0.002)
        XCTAssertEqual(g.n, legacy.y, accuracy: 0.002)
        let back = service.latLon(g)
        XCTAssertEqual(back.latDeg, testOrigin.latDeg, accuracy: 1e-9)

        try setCoordinates(ProjectCoordinateSettings(manual: .wgs84Geographic))
        XCTAssertTrue(service.isGeographic)
        XCTAssertNil(service.grid(testOrigin))
    }

    func testBroadcastWithoutMessagesFallsBackToManual() throws {
        try setCoordinates(ProjectCoordinateSettings(source: .broadcast, manual: .twd97TM2(centralMeridian: 119)))
        XCTAssertEqual(.waitingForBroadcast, service.mode)
        XCTAssertEqual("TWD97 / TM2 119", service.system.name)
        XCTAssertTrue(service.displayName.contains("等待廣播"))
    }

    func testSnapshotIncludesLocalization() throws {
        let t = LocalizationTransform(scale: 1, rotationDeg: 0, translateX: 10, translateY: -5, rmsErrorM: 0, pointCount: 1)
        let plain = try XCTUnwrap(service.snapshot(testOrigin, transform: nil))
        let local = try XCTUnwrap(service.snapshot(testOrigin, transform: t))
        XCTAssertEqual(local.grid.e - plain.grid.e, 10, accuracy: 1e-6)
        XCTAssertEqual(local.grid.n - plain.grid.n, -5, accuracy: 1e-6)
        XCTAssertTrue(local.system.contains("控制點校正"))
    }

    func testProjectFolderGetsCubeSpFile() throws {
        var custom = CoordinateSystem.twd97
        custom.presetID = nil
        custom.shift = GridShift(dN: 1, dE: 2, dH: 3)
        try setCoordinates(ProjectCoordinateSettings(manual: custom))
        let sp = projects.fileURL("\(projects.current.name).SP")
        let read = try CubeSpFile(data: Data(contentsOf: sp)).coordinateSystem()
        XCTAssertEqual(GridShift(dN: 1, dE: 2, dH: 3), read.shift)
        XCTAssertEqual(projects.current.name, read.name)

        var info = projects.current
        info.name = "改名"
        try projects.update(info)
        XCTAssertTrue(FileManager.default.fileExists(atPath: projects.fileURL("改名.SP").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sp.path), "舊名稱的 SP 檔移除")
    }

    func testRecordedPointStoresGridSnapshot() async throws {
        let repo = SurveyRepository(fileURL: tempFile("rec.json"))
        let recorder = RecordingCoordinator(session: session, settings: settings, repository: repo,
                                            codes: SurveyCodeStore(store: UserDefaults(suiteName: "dsmap-cs-\(UUID().uuidString)")!))
        recorder.gridSnapshot = { [service] ll in service!.snapshot(ll, transform: nil) }
        settings.sampleCount = 2
        recorder.begin()
        recorder.mode = .single
        recorder.next()
        await pump(tick: { self.session.fixEvents.send(makeFix(testOrigin)) }, until: { recorder.stage == .metadata })
        XCTAssertNil(recorder.confirm())
        let p = try XCTUnwrap(repo.points.first)
        XCTAssertEqual("TWD97 / TM2 121", p.gridSystem)
        XCTAssertEqual(p.grid?.e ?? 0, Twd97.fromWgs84(testOrigin).x, accuracy: 0.002)
    }

    /// 舊資料(沒存平面座標)顯示時也扣儀器高與相位中心偏移:畫面高程是地面高。
    func testDisplayedHeightIsGroundHeight() {
        let p = SurveyPoint(name: "P", position: LatLon(lonDeg: 121, latDeg: 24.5, altM: 100), timestampMillis: 0,
                            antennaHeightM: 2.0, phaseCenterOffsetM: 0.0514)
        XCTAssertEqual("97.949", SurveyCoordinateText.triple(point: p, service, transform: nil).z)
        var legacy = p
        legacy.phaseCenterOffsetM = nil
        XCTAssertEqual("98.000", SurveyCoordinateText.triple(point: legacy, service, transform: nil).z)
    }
}
