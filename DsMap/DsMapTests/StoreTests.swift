import CoordSys
import Survey
import XCTest
@testable import DsMap

@MainActor
final class LocalizationStoreTests: XCTestCase {
    private func pair(_ label: String, dx: Double, dy: Double) -> ControlPointPair {
        let m = offsetMeters(dx, dy)
        let p = Twd97.fromWgs84(m)
        return ControlPointPair(label: label, measured: m, known: ProjectedPoint(x: p.x + 1000, y: p.y + 2000))
    }

    func testOnePointThenTwoPointsShiftCoordinates() throws {
        let store = LocalizationStore(fileURL: tempFile("loc.json"))
        XCTAssertNil(store.transform(base: LocalizationTransform.defaultBase))
        store.add(pair("K1", dx: 0, dy: 0))
        XCTAssertEqual(true, store.transform(base: LocalizationTransform.defaultBase)?.isOnePoint) // 單點校正:只平移
        store.add(pair("K2", dx: 50, dy: 30))
        let t = try XCTUnwrap(store.transform(base: LocalizationTransform.defaultBase))
        XCTAssertEqual(1, t.scale, accuracy: 1e-4)
        XCTAssertEqual(0, t.rotationDeg, accuracy: 0.01)
        let local = t.apply(offsetMeters(10, 10))
        let raw = Twd97.fromWgs84(offsetMeters(10, 10))
        XCTAssertEqual(raw.x + 1000, local.x, accuracy: 0.02)
        XCTAssertEqual(raw.y + 2000, local.y, accuracy: 0.02)
    }

    func testPersistsAcrossInstances() async throws {
        let url = tempFile("loc.json")
        let a = LocalizationStore(fileURL: url)
        a.add(pair("K1", dx: 0, dy: 0)); a.add(pair("K2", dx: 10, dy: 0))
        // 連續兩次存檔必須依序落地:最後檔案內容要是「兩個點」,不能被較早的快照蓋掉
        await pump(until: { (try? JSONDecoder().decode([ControlPointPair].self, from: Data(contentsOf: url)))?.count == 2 })
        XCTAssertEqual(["K1", "K2"], LocalizationStore(fileURL: url).pairs.map(\.label))
    }

    func testNextLabelAvoidsExistingNamesAndUpdateRemove() {
        let store = LocalizationStore(fileURL: tempFile("loc.json"))
        store.add(pair("K2", dx: 0, dy: 0))
        XCTAssertEqual("K3", store.nextLabel()) // pairs.count+1 = 2 已存在 → 往後找
        store.update(at: 0, pair("A", dx: 5, dy: 5))
        XCTAssertEqual(["A"], store.pairs.map(\.label))
        store.update(at: 9, pair("X", dx: 0, dy: 0)) // 越界忽略
        XCTAssertEqual(1, store.pairs.count)
        store.remove(atOffsets: [0])
        XCTAssertTrue(store.pairs.isEmpty)
    }
}

@MainActor
final class StakeoutStoreTests: XCTestCase {
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "dsmap-stake-\(UUID().uuidString)")! }

    func testSetPointPersistsAndReloads() {
        let d = defaults()
        let a = StakeoutStore(defaults: d)
        XCTAssertNil(a.target)
        a.setPoint(name: "P1", at: LatLon(121.5, 25.0))
        let b = StakeoutStore(defaults: d)
        XCTAssertEqual("P1", b.target?.name)
        XCTAssertEqual(LatLon(121.5, 25.0), b.target?.current)
    }

    func testRouteNeedsEnoughVerticesAndAdvancePersistsProgress() {
        let d = defaults()
        let s = StakeoutStore(defaults: d)
        let v = [LatLon(121.0, 25.0), LatLon(121.1, 25.0), LatLon(121.1, 25.1)]
        s.setRoute(name: "line", vertices: [v[0]], mode: .line)
        XCTAssertNil(s.target, "線至少 2 個頂點")
        s.setRoute(name: "poly", vertices: Array(v.prefix(2)), mode: .polygon)
        XCTAssertNil(s.target, "面至少 3 個頂點")
        s.setRoute(name: "poly", vertices: v, mode: .polygon)
        s.advance(by: 1)
        s.advance(by: 5) // 夾在範圍內
        XCTAssertEqual(v[2], StakeoutStore(defaults: d).target?.current)
    }

    func testClearRemovesPersistedTarget() {
        let d = defaults()
        let s = StakeoutStore(defaults: d)
        s.setPoint(name: "P", at: LatLon(121, 25))
        s.clear()
        XCTAssertNil(s.target)
        XCTAssertNil(StakeoutStore(defaults: d).target)
    }
}

@MainActor
final class SurveyRepositoryTests: XCTestCase {
    private func point(_ name: String, photo: String? = nil) -> SurveyPoint {
        SurveyPoint(name: name, position: LatLon(121.5, 25.0), timestampMillis: 0, photoPath: photo)
    }

    func testAddStampsLayerAndUpdatedAtAndRemoveRecordsTombstones() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dsmap-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("survey-points.json")
        let r = SurveyRepository(fileURL: url)
        r.layerResolver = { $0.code == "WALL" ? "建物" : CadLayers.defaultName }
        var wall = point("A"); wall.code = "WALL"
        var fixed = point("B"); fixed.layer = "指定"
        r.add(wall)
        r.add(contentsOf: [fixed, point("C")])
        XCTAssertEqual(["建物", "指定", "0"], r.points.map(\.layerName))
        XCTAssertTrue(r.points.allSatisfy { $0.updatedAtMillis != nil })

        let removed = r.points[0].id
        r.remove(ids: [removed])
        XCTAssertEqual([removed], r.deleted.map(\.id))
        r.flush()
        XCTAssertEqual([removed], SurveyRepository(fileURL: url).deleted.map(\.id), "刪除記錄要存檔")
    }

    func testNextAutoNameSkipsExistingNames() {
        let r = SurveyRepository(fileURL: tempFile("s.json"))
        XCTAssertEqual("P1", r.nextAutoName())
        r.add(point("P2"))
        XCTAssertEqual("P3", r.nextAutoName()) // count+1 = 2 已存在 → 3
        XCTAssertEqual("C2", r.nextAutoName(prefix: "C")) // 只有 P2 存在,C2 可用
    }

    func testPersistsAcrossInstances() async {
        let url = tempFile("s.json")
        let a = SurveyRepository(fileURL: url)
        a.add(point("A")); a.add(point("B"))
        await pump(until: { (try? JSONDecoder().decode([SurveyPoint].self, from: Data(contentsOf: url)))?.count == 2 })
        XCTAssertEqual(["A", "B"], SurveyRepository(fileURL: url).points.map(\.name))
    }

    /// 單點多紀錄的多個點共用同一張相片:只要還有點在用就不能刪,最後一個被刪才清掉。
    func testSharedPhotoIsKeptUntilTheLastPointUsingItIsRemoved() throws {
        let dir = PhotoStore.documents.appendingPathComponent(PhotoStore.folder)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = "test_shared_\(UUID().uuidString).jpg"
        let rel = "\(PhotoStore.folder)/\(name)"
        try Data([0xFF, 0xD8, 0xFF]).write(to: dir.appendingPathComponent(name))
        defer { try? FileManager.default.removeItem(at: dir.appendingPathComponent(name)) }

        let r = SurveyRepository(fileURL: tempFile("s.json"))
        let a = point("A", photo: rel), b = point("B", photo: rel)
        r.add(contentsOf: [a, b])

        r.remove(ids: [a.id])
        XCTAssertNotNil(PhotoStore.url(for: rel), "B 還在用,相片不可刪")
        r.remove(ids: [b.id])
        XCTAssertNil(PhotoStore.url(for: rel), "沒有點使用後相片應被清掉")
    }

    func testClearRemovesUnreferencedPhotosToo() throws {
        let dir = PhotoStore.documents.appendingPathComponent(PhotoStore.folder)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = "test_clear_\(UUID().uuidString).jpg"
        let rel = "\(PhotoStore.folder)/\(name)"
        try Data([1]).write(to: dir.appendingPathComponent(name))
        let r = SurveyRepository(fileURL: tempFile("s.json"))
        r.add(point("A", photo: rel))
        r.clear()
        XCTAssertNil(PhotoStore.url(for: rel))
    }
}

@MainActor
final class SurveyCodeStoreTests: XCTestCase {
    func testRememberMovesToFrontCaseInsensitivelyAndRemoves() {
        let store = SurveyCodeStore(store: UserDefaults(suiteName: "dsmap-code-\(UUID().uuidString)")!)
        XCTAssertTrue(store.codes().contains("界址點"))
        store.remember("電桿")
        XCTAssertEqual("電桿", store.codes().first)
        store.remember("NEW")
        store.remember("new")
        XCTAssertEqual(["new"], store.codes().filter { $0.lowercased() == "new" })
        store.remove("NEW")
        XCTAssertFalse(store.codes().contains { $0.lowercased() == "new" })
    }
}

@MainActor
final class ProjectFileGuardTests: XCTestCase {
    /// 點檔讀不進來時:原檔改名備份、清單為空;之後存檔不會蓋掉備份。
    func testCorruptSurveyFileIsKeptAsBackup() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("guard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("survey-points.json")
        try Data("[{\"broken\":".utf8).write(to: url)
        _ = ProjectFileGuard.takeQuarantined()

        let r = SurveyRepository(fileURL: url)
        XCTAssertTrue(r.points.isEmpty)
        let backups = ProjectFileGuard.takeQuarantined()
        XCTAssertEqual(1, backups.count)
        XCTAssertTrue(backups[0].hasPrefix("survey-points.json.corrupt-"))
        XCTAssertEqual("[{\"broken\":", try String(contentsOf: dir.appendingPathComponent(backups[0]), encoding: .utf8))
    }

    func testMissingFileIsNotQuarantined() {
        _ = ProjectFileGuard.takeQuarantined()
        _ = SurveyRepository(fileURL: tempFile("none.json"))
        XCTAssertTrue(ProjectFileGuard.takeQuarantined().isEmpty)
    }
}
