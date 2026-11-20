import CoordSys
import GisIO
import MapKit
import MapModel
import XCTest
@testable import DsMap

/// 匯入結果快取(`LayerCache`):還原時優先用快取、原檔改了就作廢、大圖自動建立、刪除來源時一併刪除。
@MainActor
final class LayerCacheTests: XCTestCase {
    private var root: URL!
    private var state: URL { root.appendingPathComponent("layers.json") }
    private var cacheRoot: URL { root.appendingPathComponent("Caches/LayerCache") }

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("dsmap-cache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func repo() -> LayerRepository { LayerRepository(stateURL: state, documentsRoot: root) }

    private func kmlLayer(_ name: String, points n: Int, key: String = "A") -> Layer {
        Layer(name: name, points: (0..<n).map { i in
            PointFeature(locate: LatLon(lonDeg: 121.5 + Double(i) * 1e-5, latDeg: 25.0), key: i == 0 ? key : "P\(i)", fields: [])
        })
    }

    private func importKml(_ r: LayerRepository, name: String, points: Int) async throws -> (ImportRecord, URL) {
        let id = UUID()
        let relative = "imports/\(id.uuidString)"
        let dir = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("\(name.lowercased()).kml")
        let layer = kmlLayer(name, points: points)
        try KmlIo.write(layer, to: file)
        let record = ImportRecord(id: id, name: name, kind: .kml, directory: relative, primaryFile: file.lastPathComponent, crs: nil)
        await r.add(record: record, layers: [layer])
        return (record, file)
    }

    private func waitSaved() async {
        await pump(until: { (try? Data(contentsOf: state)) != nil })
        try? await Task.sleep(nanoseconds: 300_000_000)
    }

    func testRestoreUsesCacheUntilSourceChanges() async throws {
        let r1 = repo()
        let (record, file) = try await importKml(r1, name: "Plan", points: 1)
        await waitSaved()
        // 手動放一份內容不同的快取:還原結果來自快取,證明沒有重讀原檔
        LayerCache.save([kmlLayer("Plan", points: 1, key: "FROM-CACHE")], record: record, primary: file, root: cacheRoot)
        let r2 = repo()
        await r2.restore()
        XCTAssertEqual("FROM-CACHE", r2.layers.first?.layer.points.first?.key)

        // 原檔改了(大小/修改時間不同)→ 快取作廢,改讀原檔;小圖不重建快取
        try await Task.sleep(nanoseconds: 50_000_000)
        try KmlIo.write(kmlLayer("Plan", points: 2, key: "NEW"), to: file)
        let r3 = repo()
        await r3.restore()
        XCTAssertEqual("NEW", r3.layers.first?.layer.points.first?.key)
        XCTAssertFalse(FileManager.default.fileExists(atPath: LayerCache.file(forDirectory: record.directory, root: cacheRoot).path),
                       "過期的快取要刪除")
    }

    func testBigSourceIsCachedOnImportAndRestoreAndRemovedWithSource() async throws {
        let r1 = repo()
        let (record, file) = try await importKml(r1, name: "Big", points: LayerCache.minVertices)
        let cache = LayerCache.file(forDirectory: record.directory, root: cacheRoot)
        r1.storeCache(r1.layers.map(\.layer), record: record, primary: file, seconds: 0)
        await pump(until: { FileManager.default.fileExists(atPath: cache.path) })
        await waitSaved()

        // 快取被清掉(系統清 Caches)時,還原照常讀原檔並重建
        try FileManager.default.removeItem(at: cache)
        let r2 = repo()
        await r2.restore()
        XCTAssertEqual(LayerCache.minVertices, r2.layers.first?.layer.points.count)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cache.path), "大圖還原後要建快取")

        // 由快取還原的結果與原檔相同
        let r3 = repo()
        await r3.restore()
        XCTAssertEqual(r2.layers.map(\.layer.points), r3.layers.map(\.layer.points))

        r3.removeSource(record.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path), "刪除來源時一併刪除快取")
    }

    func testSmallSourceIsNotCached() async throws {
        let r = repo()
        let (record, file) = try await importKml(r, name: "Small", points: 3)
        r.storeCache(r.layers.map(\.layer), record: record, primary: file, seconds: 0.01)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertFalse(FileManager.default.fileExists(atPath: LayerCache.file(forDirectory: record.directory, root: cacheRoot).path))
    }

    func testFingerprintCoversImportSettings() throws {
        let file = root.appendingPathComponent("a.dxf")
        try Data("x".utf8).write(to: file)
        let base = ImportRecord(id: UUID(), name: "A", kind: .dxf, directory: "imports/x", primaryFile: "a.dxf", crs: .twd97)
        let fp = try XCTUnwrap(LayerCache.fingerprint(base, primary: file))
        var other = base; other.crs = .twd67
        XCTAssertNotEqual(fp, LayerCache.fingerprint(other, primary: file), "座標系統")
        other = base; other.system = CoordinateSystem.presets.first
        XCTAssertNotEqual(fp, LayerCache.fingerprint(other, primary: file), "項目座標系統")
        other = base; other.name = "B"
        XCTAssertNotEqual(fp, LayerCache.fingerprint(other, primary: file), "名稱(決定圖層名稱)")
        XCTAssertEqual(fp, LayerCache.fingerprint(base, primary: file), "相同設定相同結果")
        XCTAssertTrue(fp.contains("\"rules\":\(GisLayerLoader.rulesVersion)"), "含匯入規則版本")
        XCTAssertNil(LayerCache.fingerprint(base, primary: root.appendingPathComponent("missing.dxf")))
    }

    func testSetVisibleForWholeSource() async throws {
        let r = repo()
        let (a, _) = try await importKml(r, name: "A", points: 2)
        let (b, _) = try await importKml(r, name: "B", points: 2)
        r.setVisible(source: a.id, false)
        XCTAssertTrue(r.layers.filter { $0.sourceID == a.id }.allSatisfy { !$0.layer.visible })
        XCTAssertTrue(r.layers.filter { $0.sourceID == b.id }.allSatisfy { $0.layer.visible }, "其他檔案不受影響")
        r.setVisible(source: a.id, true)
        XCTAssertTrue(r.layers.allSatisfy { $0.layer.visible })
    }
}

final class GridIndexTests: XCTestCase {
    /// 網格查詢結果要和逐一比對完全相同(含跨很多格的大圖徵、零面積附近的點)。
    func testGridQueryMatchesLinearScan() {
        var rng = SystemRandomNumberGenerator()
        var rects: [MKMapRect] = []
        for i in 0..<3000 {
            let x = Double.random(in: 0..<100_000, using: &rng), y = Double.random(in: 0..<100_000, using: &rng)
            let w = i % 100 == 0 ? 60_000 : Double.random(in: 0.002..<500, using: &rng)
            rects.append(MKMapRect(x: x, y: y, width: w, height: w / 2))
        }
        let bounds = rects.reduce(MKMapRect.null) { $0.union($1) }
        let index = GridIndex(rects: rects, bounds: bounds)
        for _ in 0..<200 {
            let q = MKMapRect(x: Double.random(in: -1000..<100_000, using: &rng), y: Double.random(in: -1000..<100_000, using: &rng),
                              width: Double.random(in: 1..<8000, using: &rng), height: Double.random(in: 1..<8000, using: &rng))
            XCTAssertEqual(rects.indices.filter { rects[$0].intersects(q) }, index.query(q))
        }
    }
}

final class LineSplitTests: XCTestCase {
    func testSplitKeepsEveryPointAndSharesEndpoints() {
        let pts = (0..<300).map { MKMapPoint(x: Double($0), y: 0) }
        let pieces = PreparedLayer.split(pts)
        XCTAssertTrue(pieces.allSatisfy { $0.count <= PreparedLayer.maxPiecePoints })
        for (a, b) in zip(pieces, pieces.dropFirst()) { XCTAssertEqual(a.last?.x, b.first?.x, "相鄰段共用端點") }
        XCTAssertEqual(pts.map(\.x), pieces.enumerated().flatMap { i, p in i == 0 ? p : Array(p.dropFirst()) }.map(\.x))
        XCTAssertEqual(1, PreparedLayer.split(Array(pts.prefix(50))).count)
    }
}
