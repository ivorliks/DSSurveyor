import CoordSys
import GisIO
import MapModel
import Survey
import XCTest
@testable import DsMap

@MainActor
final class DrawingSessionTests: XCTestCase {
    func testVerticesAccumulateUndoAndCancel() {
        let d = DrawingSession()
        XCTAssertFalse(d.isActive)
        d.add(testOrigin) // 未啟動時忽略
        XCTAssertTrue(d.vertices.isEmpty)

        d.start(.ruler)
        d.add(offsetMeters(0, 0)); d.add(offsetMeters(30, 0)); d.add(offsetMeters(30, 40))
        XCTAssertEqual(3, d.vertices.count)
        d.undo()
        XCTAssertEqual(2, d.vertices.count)
        d.cancel()
        XCTAssertFalse(d.isActive)
        XCTAssertTrue(d.vertices.isEmpty)
    }

    func testMinimumVerticesPerMode() {
        let cases: [(DrawingSession.Mode, Int)] = [(.ruler, 2), (.area, 3), (.drawPoint, 1), (.drawLine, 2), (.drawPolygon, 3)]
        for (mode, n) in cases {
            let d = DrawingSession()
            d.start(mode)
            XCTAssertFalse(d.canFinish, "\(mode) 沒有頂點不可完成")
            XCTAssertEqual(n, mode.minVertices)
            for i in 0..<n {
                XCTAssertFalse(d.canFinish && i < n, "\(mode) 頂點不足 \(n) 個時不可完成(目前 \(i))")
                d.add(offsetMeters(Double(i) * 10, Double(i % 2) * 5))
            }
            XCTAssertTrue(d.canFinish, "\(mode) 湊滿 \(n) 個頂點後可完成")
        }
    }

    func testDrawPointKeepsOnlyTheLatestTap() {
        let d = DrawingSession()
        d.start(.drawPoint)
        d.add(offsetMeters(0, 0)); d.add(offsetMeters(5, 5))
        XCTAssertEqual(1, d.vertices.count)
        XCTAssertEqual(offsetMeters(5, 5), d.vertices[0])
    }

    func testRulerSumsSegmentsAndAreaIsWindingIndependent() {
        let d = DrawingSession()
        d.start(.ruler)
        d.add(offsetMeters(0, 0)); d.add(offsetMeters(30, 0)); d.add(offsetMeters(30, 40))
        XCTAssertTrue(d.statusText.contains("70.00 m"), d.statusText) // 30 + 40,不是直線 50
        XCTAssertEqual("總距離:70.00 m", d.measurementResult())

        let a = DrawingSession()
        a.start(.area)
        a.add(offsetMeters(0, 0)); a.add(offsetMeters(20, 0))
        XCTAssertTrue(a.statusText.contains("至少 3 點"))
        a.add(offsetMeters(20, 20)); a.add(offsetMeters(0, 20))
        XCTAssertTrue(a.statusText.contains("400.00 m²"), a.statusText)
        let result = a.measurementResult() ?? ""
        XCTAssertTrue(result.contains("121.0 坪"), result) // 400 / 3.3058 = 121.0
    }

    func testDrawingModesHaveNoMeasurementResult() {
        let d = DrawingSession()
        d.start(.drawLine)
        d.add(testOrigin); d.add(offsetMeters(10, 0))
        XCTAssertNil(d.measurementResult())
    }
}

final class MeasureFormatTests: XCTestCase {
    func testDistanceSwitchesToKilometers() {
        XCTAssertEqual("0.50 m", MeasureFormat.distance(0.5))
        XCTAssertEqual("999.99 m", MeasureFormat.distance(999.99))
        XCTAssertEqual("1.500 km", MeasureFormat.distance(1500))
    }

    func testAreaTiers() {
        XCTAssertEqual("400.00 m²", MeasureFormat.area(400))
        XCTAssertEqual("9999.00 m²", MeasureFormat.area(9999))
        XCTAssertEqual("1.000 公頃", MeasureFormat.area(10_000))
        XCTAssertEqual("2.500 km²", MeasureFormat.area(2_500_000))
    }

    /// 1 坪 = 400/121 m² ≈ 3.3058;1 甲 = 9699.17 m²。
    func testTaiwanUnits() {
        XCTAssertEqual("121.0 坪 · 0.0412 甲", MeasureFormat.areaTaiwanUnits(400))
        XCTAssertEqual("2934.0 坪 · 1.0000 甲", MeasureFormat.areaTaiwanUnits(9699.17))
    }
}

final class FeatureIndexTests: XCTestCase {
    private func layer() -> Layer {
        let ring = [LatLon(121.0, 25.0), LatLon(121.01, 25.0), LatLon(121.01, 25.01), LatLon(121.0, 25.0)] // 閉合(首尾相同)
        return Layer(
            name: "測試圖層",
            points: [PointFeature(locate: LatLon(121.5, 25.5), key: "控制點A", fields: ["控制點A", "TWD97", ""])],
            lines: [LineFeature(parts: [[LatLon(121.0, 25.0), LatLon(121.002, 25.0)]], key: "道路1", fields: ["道路1"]),
                    LineFeature(parts: [[LatLon(121.0, 25.0)]], key: "壞線")], // 只有 1 點,不成線
            polygons: [PolygonFeature(rings: [ring], labelPoint: LatLon(121.004, 25.003), key: "64-7", fields: ["64-7", "建", "18040.6"]),
                       PolygonFeature(rings: [[LatLon(121, 25), LatLon(121.1, 25)]], key: "壞面")]
        )
    }

    func testBuildsCandidatesAndSkipsDegenerateGeometry() {
        let c = FeatureIndex.build([layer()])
        XCTAssertEqual(3, c.count)
        XCTAssertEqual([.point, .line, .polygon], c.map(\.kind))
    }

    func testClosedRingLosesDuplicateEndPointSoItIsNotStakedOutTwice() throws {
        let poly = try XCTUnwrap(FeatureIndex.build([layer()]).first { $0.kind == .polygon })
        XCTAssertEqual(3, poly.vertices.count)
        XCTAssertEqual(.polygon, poly.stakeoutMode)
    }

    func testNavigationTargetPrefersLabelPointForPolygonsAndCenterForLines() throws {
        let c = FeatureIndex.build([layer()])
        XCTAssertEqual(LatLon(121.004, 25.003), c.first { $0.kind == .polygon }?.naviTarget)
        XCTAssertEqual(121.001, try XCTUnwrap(c.first { $0.kind == .line }).naviTarget.lonDeg, accuracy: 1e-9)
        XCTAssertEqual(LatLon(121.5, 25.5), c.first { $0.kind == .point }?.naviTarget)
    }

    func testLocateBoundsHaveAMinimumSpanForPointsAndShortLines() throws {
        let c = FeatureIndex.build([layer()])
        for f in c where f.kind != .polygon {
            XCTAssertGreaterThanOrEqual(f.locateBounds.maxLon - f.locateBounds.minLon, FeatureIndex.minLocateSpanDeg - 1e-12)
            XCTAssertGreaterThanOrEqual(f.locateBounds.maxLat - f.locateBounds.minLat, FeatureIndex.minLocateSpanDeg - 1e-12)
        }
        let p = try XCTUnwrap(c.first { $0.kind == .point })
        XCTAssertEqual(121.5, (p.locateBounds.minLon + p.locateBounds.maxLon) / 2, accuracy: 1e-9)
    }

    func testMatchingCoversNameLayerAndAttributesCaseInsensitively() throws {
        let c = FeatureIndex.build([layer()])
        let poly = try XCTUnwrap(c.first { $0.kind == .polygon })
        XCTAssertTrue(FeatureIndex.matches(poly, query: "64-7"))
        XCTAssertTrue(FeatureIndex.matches(poly, query: "  建  "), "屬性欄位也要能搜到")
        XCTAssertTrue(FeatureIndex.matches(poly, query: "測試"), "圖層名稱")
        XCTAssertFalse(FeatureIndex.matches(poly, query: "不存在"))
        XCTAssertTrue(FeatureIndex.matches(poly, query: ""))
        let pt = try XCTUnwrap(c.first { $0.kind == .point })
        XCTAssertTrue(FeatureIndex.matches(pt, query: "twd97"))
    }

    func testAttributeSummarySkipsEmptyAndDuplicateOfName() throws {
        let pt = try XCTUnwrap(FeatureIndex.build([layer()]).first { $0.kind == .point })
        XCTAssertEqual("TWD97", pt.attributeSummary)
    }

    func testCandidatesAreCapped() {
        let big = Layer(name: "big", points: (0..<(FeatureIndex.maxCandidates + 500)).map { PointFeature(locate: LatLon(121, 25 + Double($0) * 1e-6)) })
        XCTAssertEqual(FeatureIndex.maxCandidates, FeatureIndex.build([big]).count)
    }
}

@MainActor
final class DrawnLayerPersistenceTests: XCTestCase {
    private var root: URL!
    private var stateURL: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("dsmap-root-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        stateURL = root.appendingPathComponent("layers.json")
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func repo() -> LayerRepository { LayerRepository(stateURL: stateURL, documentsRoot: root) }

    /// 手繪的正本是 FeatureStore 的圖徵;這裡累積圖徵後重建手繪圖層,同 App 存檔流程。
    private var drawn: [CadFeature] = []
    private func draw(_ r: LayerRepository, _ kind: SurveyCodeKind, _ name: String, _ memo: String, _ vertices: [LatLon]) async {
        drawn.append(CadFeature(kind: kind, name: name, vertices: vertices.map { CadVertex(position: $0) }, memo: memo, createdAtMillis: 0))
        await r.refreshDrawing(drawn, points: [:])
    }

    func testAppendCreatesOneSharedDrawingLayerAndKmlFile() async throws {
        let r = repo()
        await draw(r, .point, "D1", "備註", [LatLon(121.5, 25.0)])
        await draw(r, .line, "D2", "", [LatLon(121.5, 25.0), LatLon(121.6, 25.1)])
        await draw(r, .polygon, "D3", "", [LatLon(121.5, 25.0), LatLon(121.6, 25.0), LatLon(121.6, 25.1)])

        XCTAssertEqual(1, r.layers.count, "所有手繪圖徵都在同一個手繪圖層")
        let l = try XCTUnwrap(r.layers.first?.layer)
        XCTAssertEqual(LayerRepository.drawingLayerName, l.name)
        XCTAssertEqual(1, l.points.count); XCTAssertEqual(1, l.lines.count); XCTAssertEqual(1, l.polygons.count)
        XCTAssertEqual(4, l.polygons[0].rings[0].count, "手繪面要自動閉合(補上首點)")
        let dir = try XCTUnwrap(r.sources.first { $0.id == LayerRepository.drawingSourceID }?.directory)
        XCTAssertTrue(dir.hasPrefix("imports/drawing-"), "每個項目各有一個手繪圖層資料夾")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("\(dir)/drawing.kml").path))
    }

    func testDrawingsSurviveRelaunchWithNamesMemosAndLayerState() async throws {
        let r1 = repo()
        await draw(r1, .point, "樁位", "東北角", [LatLon(121.5, 25.0)])
        r1.setVisible(r1.layers[0].id, false)
        r1.setColor(r1.layers[0].id, 0xFF112233)
        // 等背景存檔落地
        await pump(until: { (try? Data(contentsOf: self.stateURL)) != nil })
        try await Task.sleep(nanoseconds: 300_000_000)

        let r2 = repo()
        await r2.restore()
        XCTAssertEqual(1, r2.layers.count)
        let l = try XCTUnwrap(r2.layers.first?.layer)
        XCTAssertEqual(LayerRepository.drawingLayerName, l.name, "還原後名稱不可變成檔名 drawing")
        XCTAssertEqual(["樁位", "東北角"], l.points[0].fields)
        XCTAssertFalse(l.visible)
        XCTAssertEqual(0xFF112233, l.defaultStyle.color)

        // 還原後繼續追加,仍然是同一個圖層
        await draw(r2, .point, "第二點", "", [LatLon(121.6, 25.1)])
        XCTAssertEqual(1, r2.layers.count)
        XCTAssertEqual(2, r2.layers[0].layer.points.count)
        XCTAssertFalse(r2.layers[0].layer.visible, "追加後保留使用者設定的隱藏狀態")
    }

    func testRefreshWithNoFeaturesRemovesTheDrawingLayer() async throws {
        let r = repo()
        await draw(r, .point, "D", "", [LatLon(121.5, 25.0)])
        await r.refreshDrawing([], points: [:])
        XCTAssertTrue(r.layers.isEmpty)
    }

    func testOldDrawingLayerMigratesToFeaturesOnce() throws {
        let url = root.appendingPathComponent("features.json")
        let store = FeatureStore(fileURL: url)
        let layer = Layer(name: LayerRepository.drawingLayerName,
                          points: [PointFeature(locate: LatLon(121.5, 25.0), key: "樁", fields: ["樁", "東北角"])],
                          polygons: [PolygonFeature(rings: [[LatLon(121.5, 25.0), LatLon(121.6, 25.0), LatLon(121.6, 25.1), LatLon(121.5, 25.0)]],
                                                    key: "面", fields: ["面"])])
        store.migrate(fromDrawing: layer)
        XCTAssertEqual([.point, .polygon], store.features.map(\.kind))
        XCTAssertEqual("東北角", store.features[0].memo)
        XCTAssertEqual(3, store.features[1].vertices.count, "面不重複存閉合點")
        XCTAssertEqual(CadLayers.defaultName, store.features[0].layer)
        store.flush()
        store.migrate(fromDrawing: Layer(name: "x", points: [PointFeature(locate: LatLon(0, 0))]))
        XCTAssertEqual(2, store.features.count, "已有圖徵檔就不再轉換")
    }

    func testRemovingTheDrawingLayerDeletesItsFiles() async throws {
        let r = repo()
        await draw(r, .point, "D", "", [LatLon(121.5, 25.0)])
        r.remove(r.layers[0].id)
        XCTAssertTrue(r.layers.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("imports/drawing").path))
    }

    func testLayerExportZipContainsKmlAndOneShapefileSetPerGeometryType() async throws {
        let layer = Layer(name: "手繪/圖層:1",
                          points: [PointFeature(locate: LatLon(121.5, 25.0), key: "P", fields: ["P"])],
                          lines: [LineFeature(parts: [[LatLon(121.5, 25.0), LatLon(121.6, 25.1)]], key: "L", fields: ["L"])])
        let zip = try LayerExporter.export(layer, root: root)
        XCTAssertFalse(zip.lastPathComponent.contains("/") || zip.lastPathComponent.contains(":"))
        let names = Set(try ZipArchive.entries(from: Data(contentsOf: zip)).map(\.name))
        XCTAssertTrue(names.contains { $0.hasSuffix(".kml") })
        for ext in ["shp", "shx", "dbf", "prj"] {
            XCTAssertTrue(names.contains { $0.hasSuffix("_point.\(ext)") }, "缺 _point.\(ext)")
            XCTAssertTrue(names.contains { $0.hasSuffix("_line.\(ext)") }, "缺 _line.\(ext)")
        }
        XCTAssertFalse(names.contains { $0.contains("_polygon") }, "沒有面就不該有面的 shapefile")
    }
}


@MainActor
final class ImportedLayerPersistenceTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("dsmap-imp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    /// 建立一個「已匯入」的 KML 來源(檔名小寫,名稱含大寫,如同真實匯入後的狀態)。
    private func makeImportedSource(_ repo: LayerRepository, name: String) async throws -> ImportRecord {
        let id = UUID()
        let relative = "imports/\(id.uuidString)"
        let dir = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let layer = Layer(name: name, points: [PointFeature(locate: LatLon(121.5, 25.0), key: "A", fields: ["A"])])
        try KmlIo.write(layer, to: dir.appendingPathComponent("\(name.lowercased()).kml"))
        let record = ImportRecord(id: id, name: name, kind: .kml, directory: relative, primaryFile: "\(name.lowercased()).kml", crs: nil)
        await repo.add(record: record, layers: [layer])
        return record
    }

    /// 回歸:還原後圖層名稱不可變成小寫檔名(圖層狀態以名稱對應,名稱一變顏色/顯示狀態就丟了)。
    func testRestoredLayerKeepsItsOriginalNameAndUserSettings() async throws {
        let state = root.appendingPathComponent("layers.json")
        let r1 = LayerRepository(stateURL: state, documentsRoot: root)
        _ = try await makeImportedSource(r1, name: "BD3304")
        r1.setColor(r1.layers[0].id, 0xFF445566)
        r1.setVisible(r1.layers[0].id, false)
        await pump(until: { (try? Data(contentsOf: state)) != nil })
        try await Task.sleep(nanoseconds: 300_000_000)

        let r2 = LayerRepository(stateURL: state, documentsRoot: root)
        await r2.restore()
        XCTAssertEqual(["BD3304"], r2.layers.map(\.layer.name), "名稱要沿用匯入當下的大小寫")
        XCTAssertEqual(0xFF445566, r2.layers.first?.layer.defaultStyle.color, "使用者改過的顏色要還原")
        XCTAssertEqual(false, r2.layers.first?.layer.visible)
    }

    func testExistingSourceLookupIgnoresCaseAndSkipsTheDrawingLayer() async throws {
        let r = LayerRepository(stateURL: root.appendingPathComponent("layers.json"), documentsRoot: root)
        let rec = try await makeImportedSource(r, name: "Town")
        XCTAssertEqual(rec.id, r.existingSource(named: "TOWN", kind: .kml)?.id)
        XCTAssertNil(r.existingSource(named: "Town", kind: .shapefile), "類型不同不算同一個來源")
        await r.refreshDrawing([CadFeature(kind: .point, name: "x", vertices: [CadVertex(position: LatLon(121, 25))], createdAtMillis: 0)],
                               points: [:])
        XCTAssertNil(r.existingSource(named: LayerRepository.drawingLayerName, kind: .kml), "手繪圖層不參與取代")
    }

    func testRemoveSourceDeletesLayersRecordAndFiles() async throws {
        let r = LayerRepository(stateURL: root.appendingPathComponent("layers.json"), documentsRoot: root)
        let rec = try await makeImportedSource(r, name: "Old")
        _ = try await makeImportedSource(r, name: "Keep")
        r.removeSource(rec.id)
        XCTAssertEqual(["Keep"], r.layers.map(\.layer.name))
        XCTAssertFalse(r.sources.contains { $0.id == rec.id })
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(rec.directory).path))
    }
}
