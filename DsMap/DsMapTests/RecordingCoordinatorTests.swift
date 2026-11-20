import CoordSys
import Gnss
import Survey
import XCTest
@testable import DsMap

/// 記錄流程(單點平均 / 單點多紀錄 / 連續)以模擬的定位事件驅動,不需要接硬體。
@MainActor
final class RecordingCoordinatorTests: XCTestCase {
    private var settings: AppSettings!
    private var session: GnssSession!
    private var repo: SurveyRepository!
    private var recorder: RecordingCoordinator!

    override func setUp() async throws {
        settings = makeSettings()
        settings.sampleCount = 3
        settings.toleranceM = 0.03
        session = GnssSession(settings: settings)
        repo = SurveyRepository(fileURL: tempFile("rec.json"))
        recorder = RecordingCoordinator(session: session, settings: settings, repository: repo,
                                        codes: SurveyCodeStore(store: UserDefaults(suiteName: "dsmap-rc-\(UUID().uuidString)")!))
    }

    private func send(_ p: LatLon = testOrigin, quality: Int = 4) { session.fixEvents.send(makeFix(p, quality: quality)) }

    func testSingleModeAveragesThenSavesOnConfirm() async throws {
        recorder.begin()
        recorder.mode = .single
        recorder.next()
        XCTAssertEqual(.collecting, recorder.stage)
        await pump(tick: { send() }, until: { recorder.stage == .metadata })

        XCTAssertEqual("P1", recorder.name, "點名預填自動編號")
        recorder.code = "界址點"
        recorder.memo = "  備註  "
        recorder.instrumentHeightText = "1.8"
        XCTAssertNil(recorder.confirm())

        XCTAssertEqual(.idle, recorder.stage)
        let p = try XCTUnwrap(repo.points.first)
        XCTAssertEqual("P1", p.name)
        XCTAssertEqual("界址點", p.code)
        XCTAssertEqual("備註", p.memo)
        XCTAssertEqual(1.8, Double(p.antennaHeightM), accuracy: 1e-6)
        XCTAssertEqual(3, p.sampleCount)
        XCTAssertNotNil(p.deviationM)
        XCTAssertEqual(4, p.fixQuality)
        XCTAssertNil(p.groupId)
    }

    func testSingleModeKeepsCollectingWhileSamplesAreScattered() async {
        recorder.begin(); recorder.mode = .single; recorder.next()
        // 三筆相距 5 m,平均差遠大於 3 cm 門檻 → 不收斂
        let pts = [offsetMeters(0, 0), offsetMeters(5, 0), offsetMeters(-5, 0)]
        for p in pts { send(p); try? await Task.sleep(nanoseconds: 30_000_000) }
        XCTAssertEqual(.collecting, recorder.stage)
        recorder.cancel()
        XCTAssertEqual(.idle, recorder.stage)
        XCTAssertTrue(repo.points.isEmpty)
    }

    func testFixesWithoutQualityAreIgnored() async {
        recorder.begin(); recorder.mode = .single; recorder.next()
        for _ in 0..<10 { send(quality: 0); try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(.collecting, recorder.stage, "fixQuality 0 的定位不可拿去平均")
        recorder.cancel()
    }

    func testRequireRtkFixedSkipsFloatAndDgpsUntilFixedArrives() async throws {
        settings.requireRtkFixed = true
        recorder.begin(); recorder.mode = .single; recorder.next()
        for q in [5, 2, 1, 5, 5, 2, 1, 5] { send(quality: q); try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(.collecting, recorder.stage, "只收固定解時,浮動/DGPS/單點不可被平均")
        XCTAssertEqual(String(localized: "等待 RTK 固定解…目前為\(FixQuality.label(5))"), recorder.statusText, "提示文字隨系統語言在地化")

        await pump(tick: { send(quality: 4) }, until: { recorder.stage == .metadata })
        XCTAssertNil(recorder.confirm())
        XCTAssertEqual(4, try XCTUnwrap(repo.points.first).fixQuality)
    }

    func testRequireRtkFixedAppliesToMultiMode() async throws {
        settings.requireRtkFixed = true
        settings.multiDurationSec = 1
        recorder.begin(); recorder.mode = .singleMulti; recorder.next()
        await pump(timeout: 6, tick: { send(quality: 5); send(quality: 4) }, until: { recorder.stage == .metadata })
        XCTAssertNil(recorder.confirm())
        XCTAssertFalse(repo.points.isEmpty)
        XCTAssertTrue(repo.points.allSatisfy { $0.fixQuality == 4 }, "占位模式也不可混入浮動解")
    }

    func testFloatFixesAreAcceptedWhenRtkFixedIsNotRequired() async throws {
        XCTAssertFalse(settings.requireRtkFixed, "預設不限制,維持原行為")
        recorder.begin(); recorder.mode = .single; recorder.next()
        await pump(tick: { send(quality: 5) }, until: { recorder.stage == .metadata })
        XCTAssertNil(recorder.confirm())
        XCTAssertEqual(5, try XCTUnwrap(repo.points.first).fixQuality)
    }

    func testMultiModeSavesEachFixWithSharedGroupAndNumberedNames() async throws {
        settings.multiDurationSec = 1
        recorder.begin(); recorder.mode = .singleMulti; recorder.next()
        await pump(timeout: 6, tick: { send() }, until: { recorder.stage == .metadata })

        XCTAssertNil(recorder.confirm())
        XCTAssertGreaterThanOrEqual(repo.points.count, 2)
        XCTAssertEqual("P1-1", repo.points[0].name)
        XCTAssertEqual("P1-2", repo.points[1].name)
        let groups = Set(repo.points.map(\.groupId))
        XCTAssertEqual(1, groups.count)
        XCTAssertNotNil(groups.first ?? nil)
        XCTAssertNil(repo.points[0].sampleCount, "多紀錄不平均")
    }

    func testContinuousModeSavesPeriodicallyAndStopsOnRequest() async throws {
        recorder.begin(); recorder.mode = .continuous; recorder.next()
        XCTAssertEqual(.metadata, recorder.stage)
        recorder.name = "C"
        recorder.intervalText = "1"
        XCTAssertNil(recorder.confirm())
        XCTAssertTrue(recorder.continuousActive)

        await pump(timeout: 8, tick: { send() }, until: { repo.points.count >= 2 })
        recorder.stopContinuous()
        XCTAssertFalse(recorder.continuousActive)
        XCTAssertEqual(["C1", "C2"], repo.points.prefix(2).map(\.name))
        XCTAssertEqual(1, Set(repo.points.map(\.groupId)).count)

        let saved = repo.points.count
        for _ in 0..<10 { send(); try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(saved, repo.points.count, "停止後不可再存")
    }

    func testContinuousRejectsInvalidInterval() {
        recorder.begin(); recorder.mode = .continuous; recorder.next()
        recorder.intervalText = "0"
        XCTAssertNotNil(recorder.confirm())
        XCTAssertEqual(.metadata, recorder.stage)
        recorder.intervalText = "abc"
        XCTAssertNotNil(recorder.confirm())
        recorder.cancel()
    }

    func testCancelDeletesTheUnsavedPhoto() throws {
        let dir = PhotoStore.documents.appendingPathComponent(PhotoStore.folder)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = "test_cancel_\(UUID().uuidString).jpg"
        try Data([1]).write(to: dir.appendingPathComponent(name))
        let rel = "\(PhotoStore.folder)/\(name)"

        recorder.begin()
        recorder.photoPath = rel
        recorder.cancel()
        XCTAssertNil(PhotoStore.url(for: rel), "取消時未存檔的相片要刪除")
        recorder.cancel() // 重複呼叫是空操作
    }

    func testSavedPointKeepsItsPhotoAfterTheSheetDismisses() async throws {
        let dir = PhotoStore.documents.appendingPathComponent(PhotoStore.folder)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = "test_keep_\(UUID().uuidString).jpg"
        try Data([1]).write(to: dir.appendingPathComponent(name))
        defer { try? FileManager.default.removeItem(at: dir.appendingPathComponent(name)) }
        let rel = "\(PhotoStore.folder)/\(name)"

        recorder.begin(); recorder.mode = .single; recorder.next()
        await pump(tick: { send() }, until: { recorder.stage == .metadata })
        recorder.photoPath = rel
        XCTAssertNil(recorder.confirm())
        recorder.cancel() // sheet 關閉動畫會再呼叫一次 cancel:不可刪掉剛存的點的相片
        XCTAssertNotNil(PhotoStore.url(for: rel))
        XCTAssertEqual(rel, repo.points.first?.photoPath)
    }
}
