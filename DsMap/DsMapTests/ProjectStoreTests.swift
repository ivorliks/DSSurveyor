import Foundation
import GisIO
import Survey
import XCTest
@testable import DsMap

/// 項目:舊資料轉成第一個項目、預設名稱遞增、名稱檢查、刪除、切換時重新載入資料。
@MainActor
final class ProjectStoreTests: XCTestCase {
    private var base: URL!
    private var docs: URL!
    private var defaults: UserDefaults!
    private var settings: AppSettings!

    override func setUp() async throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("dsmap-proj-\(UUID().uuidString)")
        docs = base.appendingPathComponent("Documents")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: "dsmap-proj-\(UUID().uuidString)")!
        settings = makeSettings()
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: base) }

    private func makeStore(now: Date = Date()) -> ProjectStore {
        ProjectStore(settings: settings, baseDirectory: base, documentsRoot: docs, defaults: defaults, now: now)
    }

    private func date(_ s: String) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: s)!
    }

    private func point(_ name: String) -> SurveyPoint {
        SurveyPoint(name: name, position: testOrigin, timestampMillis: 0)
    }

    func testDefaultNameAddsIncreasingSuffix() {
        let now = date("2026-10-15 18:00")
        XCTAssertEqual("20261015", ProjectStore.defaultName(existing: [], now: now))
        XCTAssertEqual("20261015-1", ProjectStore.defaultName(existing: ["20261015"], now: now))
        XCTAssertEqual("20261015-2", ProjectStore.defaultName(existing: ["20261015", "20261015-1"], now: now))
    }

    func testFreshInstallCreatesOneProject() {
        let store = makeStore(now: date("2026-10-17 09:00"))
        XCTAssertEqual(["20261017"], store.projects.map(\.info.name))
        XCTAssertEqual(store.projects.first?.id, store.current.id)
    }

    func testLegacyDataMovesIntoFirstProject() throws {
        let legacy = SurveyRepository(fileURL: base.appendingPathComponent(ProjectStore.surveyFile))
        legacy.add(point("P1"))
        legacy.load(from: base.appendingPathComponent(ProjectStore.surveyFile))  // 等存檔寫完
        // 舊版的全域座標系統存在 UserDefaults "coord_system"
        let legacyDefaults = UserDefaults(suiteName: "dsmap-legacy-\(UUID().uuidString)")!
        legacyDefaults.set("TWD67", forKey: "coord_system")
        settings = AppSettings(defaults: legacyDefaults)

        let store = makeStore()
        XCTAssertEqual(1, store.projects.count)
        XCTAssertEqual(1, store.projects.first?.pointCount)
        XCTAssertEqual("twd67-tm2-121", store.current.coordinates.manual.presetID)
        XCTAssertFalse(FileManager.default.fileExists(atPath: base.appendingPathComponent(ProjectStore.surveyFile).path))
        XCTAssertEqual(["P1"], SurveyRepository.read(store.fileURL(ProjectStore.surveyFile)).map(\.name))

        // 第二次啟動不再轉換,仍打開同一個項目
        let again = makeStore()
        XCTAssertEqual(store.current.id, again.current.id)
        XCTAssertEqual(1, again.projects.count)
    }

    func testCreateRejectsEmptyAndDuplicateNames() throws {
        let store = makeStore()
        let existing = store.current.name
        XCTAssertThrowsError(try store.create(ProjectInfo(id: UUID(), name: "  ", createdAt: Date()))) {
            XCTAssertEqual(ProjectError.emptyName, $0 as? ProjectError)
        }
        XCTAssertThrowsError(try store.create(ProjectInfo(id: UUID(), name: existing.uppercased(), createdAt: Date()))) {
            XCTAssertEqual(ProjectError.duplicateName, $0 as? ProjectError)
        }
        let created = try store.create(ProjectInfo(id: UUID(), name: " 道路測量 ", createdAt: Date(), operatorName: "Sam"))
        XCTAssertEqual("道路測量", created.name)
        XCTAssertEqual(2, store.projects.count)
        XCTAssertEqual(existing, store.current.name, "新建不會自動切換")
    }

    func testDeleteRemovesProjectButNotCurrent() throws {
        let store = makeStore()
        XCTAssertThrowsError(try store.delete(store.current.id)) {
            XCTAssertEqual(ProjectError.deletingCurrent, $0 as? ProjectError)
        }
        let other = try store.create(ProjectInfo(id: UUID(), name: "B", createdAt: Date()))
        let importDir = docs.appendingPathComponent("imports/abc")
        try FileManager.default.createDirectory(at: importDir, withIntermediateDirectories: true)
        let layersJSON = #"{"sources":[{"id":"\#(UUID().uuidString)","name":"x","kind":"kml","directory":"imports/abc","primaryFile":"x.kml"}],"order":[],"states":{}}"#
        try Data(layersJSON.utf8).write(to: store.fileURL(ProjectStore.layersFile, of: other.id))

        try store.delete(other.id)
        XCTAssertEqual(1, store.projects.count)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.directory(of: other.id).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: importDir.path), "項目的匯入圖資一併刪除")
    }

    func testRepositoryReloadsWhenSwitchingProjects() throws {
        let store = makeStore()
        let a = store.current
        let b = try store.create(ProjectInfo(id: UUID(), name: "B", createdAt: Date()))
        let repo = SurveyRepository(fileURL: store.fileURL(ProjectStore.surveyFile))
        repo.add(point("A1"))

        store.setCurrent(b.id)
        repo.load(from: store.fileURL(ProjectStore.surveyFile))
        XCTAssertEqual([], repo.points.map(\.name))
        repo.add(point("B1"))

        store.setCurrent(a.id)
        repo.load(from: store.fileURL(ProjectStore.surveyFile))
        XCTAssertEqual(["A1"], repo.points.map(\.name))
        store.refresh()
        XCTAssertEqual([1, 1], store.projects.map(\.pointCount))
    }

    func testProjectFoldersLiveInDocumentsByName() throws {
        let store = makeStore(now: date("2026-10-17 09:00"))
        XCTAssertEqual(docs.appendingPathComponent("Projects/20261017").standardizedFileURL,
                       store.directory(of: store.current.id).standardizedFileURL)
        let b = try store.create(ProjectInfo(id: UUID(), name: "a/b:.c", createdAt: Date()))
        XCTAssertEqual("a_b_.c", store.directory(of: b.id).lastPathComponent)
        XCTAssertEqual("_x", ProjectStore.folderName(".x"))
        // 名稱被不是項目的資料夾占用 → 加 (2)
        try FileManager.default.createDirectory(at: docs.appendingPathComponent("Projects/C"), withIntermediateDirectories: true)
        let c = try store.create(ProjectInfo(id: UUID(), name: "C", createdAt: Date()))
        XCTAssertEqual("C (2)", store.directory(of: c.id).lastPathComponent)
    }

    func testRenameMovesFolderAndUserRenamedFolderStillWorks() throws {
        let store = makeStore()
        var moved = 0, willMove = 0
        store.onWillMoveCurrentDirectory = { willMove += 1 }
        store.onCurrentDirectoryMoved = { moved += 1 }
        let repo = SurveyRepository(fileURL: store.fileURL(ProjectStore.surveyFile))
        repo.add(point("P1"))
        repo.flush()

        var info = store.current
        info.name = "道路"
        try store.update(info)
        XCTAssertEqual([1, 1], [willMove, moved])
        XCTAssertEqual("道路", store.directory(of: info.id).lastPathComponent)
        XCTAssertEqual(["P1"], SurveyRepository.read(store.fileURL(ProjectStore.surveyFile)).map(\.name))
        XCTAssertEqual(["project.json", "survey-points.json", "道路.SP"].sorted(),
                       try FileManager.default.contentsOfDirectory(atPath: store.directory(of: info.id).path).sorted())

        // 只改其他欄位不搬
        info.operatorName = "Sam"
        try store.update(info)
        XCTAssertEqual(1, moved)

        // 使用者在「檔案」App 改資料夾名稱:仍以 project.json 的 id 認得
        let renamed = docs.appendingPathComponent("Projects/改過")
        try FileManager.default.moveItem(at: store.directory(of: info.id), to: renamed)
        store.refresh()
        XCTAssertEqual(renamed.standardizedFileURL, store.directory(of: info.id).standardizedFileURL)
        XCTAssertEqual(1, store.projects.first?.pointCount)
    }

    func testProjectsMoveFromApplicationSupport() throws {
        let id = UUID()
        let old = base.appendingPathComponent("Projects/\(id.uuidString)")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        try enc.encode(ProjectInfo(id: id, name: "舊項目", createdAt: Date())).write(to: old.appendingPathComponent("project.json"))
        let repo = SurveyRepository(fileURL: old.appendingPathComponent(ProjectStore.surveyFile))
        repo.add(point("P1"))
        repo.flush()
        defaults.set(id.uuidString, forKey: "current_project_id")

        let store = makeStore()
        XCTAssertEqual(["舊項目"], store.projects.map(\.info.name))
        XCTAssertEqual(id, store.current.id)
        XCTAssertEqual("舊項目", store.directory(of: id).lastPathComponent)
        XCTAssertEqual(1, store.projects.first?.pointCount)
        XCTAssertFalse(FileManager.default.fileExists(atPath: base.appendingPathComponent("Projects").path))
    }
}
