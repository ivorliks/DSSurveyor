import CoordSys
import MapModel
import XCTest
@testable import GisIO

/// DWG 讀取(DsCAD 核心):
/// - DsCAD 核心也能讀 DXF,所以同一份程式組出的 DXF 分別交給 `DxfIo` 與 `DwgIo`,兩者的圖層、顏色、點名、文字與座標應一致。
/// - `Fixtures/dwg/own_2018.dwg`(DsCAD repo 的自製測試圖,局部座標)驗證真實 DWG 的讀取與座標系統流程。
final class DwgIoTests: XCTestCase {
    private let x0 = 217_000.0, y0 = 2_670_000.0

    /// 與 AutoCAD 輸出的 DXF 一樣帶版本標頭(R2007 以後為 UTF-8)與圖層表(預設只有 0 層,ACI 7)。
    private func dxf(header: [(Int, Any)] = [], layers: [(Int, Any)] = [(0, "LAYER"), (2, "0"), (62, 7), (70, 0)],
                     viewDir: (Double, Double, Double)? = nil,
                     blocks: [(Int, Any)] = [], entities: [(Int, Any)]) -> String {
        var vport: [(Int, Any)] = []
        if let d = viewDir {
            vport = [(0, "TABLE"), (2, "VPORT"), (0, "VPORT"), (2, "*ACTIVE"), (70, 0),
                     (16, d.0), (26, d.1), (36, d.2), (0, "ENDTAB")]
        }
        let list: [(Int, Any)] = [(0, "SECTION"), (2, "HEADER"), (9, "$ACADVER"), (1, "AC1021")] + header + [(0, "ENDSEC"),
            (0, "SECTION"), (2, "TABLES")] + vport + [(0, "TABLE"), (2, "LAYER")] + layers + [(0, "ENDTAB"), (0, "ENDSEC"),
            (0, "SECTION"), (2, "BLOCKS")] + blocks + [(0, "ENDSEC"),
            (0, "SECTION"), (2, "ENTITIES")] + entities + [(0, "ENDSEC"), (0, "EOF")]
        return list.map { "\($0.0)\n\($0.1)\n" }.joined()
    }

    private func write(_ text: String) throws -> URL {
        let url = try tempDir().appendingPathComponent("plan.dxf")
        try Data(text.utf8).write(to: url)
        return url
    }

    private func ll(_ dx: Double, _ dy: Double) -> LatLon { ShapefileCrs.twd97.toWgs84(x0 + dx, y0 + dy) }

    private func near(_ a: LatLon?, _ b: LatLon?, _ tol: Double = 1e-8, _ what: String,
                      file: StaticString = #filePath, line: UInt = #line) {
        guard let a, let b else { return XCTFail("\(what):nil", file: file, line: line) }
        XCTAssertEqual(a.lonDeg, b.lonDeg, accuracy: tol, what, file: file, line: line)
        XCTAssertEqual(a.latDeg, b.latDeg, accuracy: tol, what, file: file, line: line)
        XCTAssertEqual(a.altM ?? 0, b.altM ?? 0, accuracy: 1e-6, what, file: file, line: line)
    }

    /// DxfIo 與 DwgIo 讀同一份 DXF 的結果一致(弧線細分方式不同,只比端點與範圍)。
    private func assertSame(_ url: URL, crs: ShapefileCrs? = .twd97, file: StaticString = #filePath, line: UInt = #line) throws {
        let a = try DxfIo.read(url, crs: crs, layerName: "p")
        let b = try DwgIo.read(url, crs: crs, layerName: "p")
        XCTAssertEqual(a.map(\.name), b.map(\.name), "圖層", file: file, line: line)
        for (x, y) in zip(a, b) {
            let w = x.name
            XCTAssertEqual(x.visible, y.visible, "\(w) 顯示", file: file, line: line)
            XCTAssertEqual(x.defaultStyle.color, y.defaultStyle.color, "\(w) 圖層顏色", file: file, line: line)
            XCTAssertEqual(x.points.count, y.points.count, "\(w) 點數", file: file, line: line)
            XCTAssertEqual(x.lines.count, y.lines.count, "\(w) 線數", file: file, line: line)
            XCTAssertEqual(x.polygons.count, y.polygons.count, "\(w) 面數", file: file, line: line)
            XCTAssertEqual(x.texts.map(\.text), y.texts.map(\.text), "\(w) 文字", file: file, line: line)
            for (p, q) in zip(x.points, y.points) {
                XCTAssertEqual(p.key, q.key, "\(w) 點名", file: file, line: line)
                XCTAssertEqual(p.fields, q.fields, "\(w) 屬性", file: file, line: line)
                XCTAssertEqual(p.style.color, q.style.color, "\(w) 點顏色", file: file, line: line)
                near(p.locate, q.locate, 1e-8, "\(w) 點位", file: file, line: line)
            }
            for (p, q) in zip(x.texts, y.texts) {
                XCTAssertEqual(p.rotateDeg, q.rotateDeg, accuracy: 1e-9, "\(w) 文字角度", file: file, line: line)
                near(p.locate, q.locate, 1e-8, "\(w) 文字位置", file: file, line: line)
            }
            for (p, q) in zip(x.lines, y.lines) {
                XCTAssertEqual(p.style.color, q.style.color, "\(w) 線顏色", file: file, line: line)
                let s = p.parts[0], t = q.parts[0]
                near(s.first, t.first, 1e-8, "\(w) 線起點", file: file, line: line)
                near(s.last, t.last, 1e-8, "\(w) 線終點", file: file, line: line)
                if s.count == 2 { XCTAssertEqual(2, t.count, "\(w) 直線兩點", file: file, line: line) }
            }
            for (p, q) in zip(x.polygons, y.polygons) {
                XCTAssertEqual(p.style.color, q.style.color, "\(w) 面顏色", file: file, line: line)
                let s = p.rings[0], t = q.rings[0]
                XCTAssertEqual(t.first, t.last, "\(w) 面要閉合", file: file, line: line)
                XCTAssertEqual(s.map(\.lonDeg).min()!, t.map(\.lonDeg).min()!, accuracy: 2e-7, "\(w) 面範圍", file: file, line: line)
                XCTAssertEqual(s.map(\.latDeg).max()!, t.map(\.latDeg).max()!, accuracy: 2e-7, "\(w) 面範圍", file: file, line: line)
            }
        }
    }

    // MARK: - 與 DxfIo 一致

    func testLayersColorsAndVisibilityMatchDxfIo() throws {
        try assertSame(write(dxf(
            layers: [(0, "LAYER"), (2, "道路"), (62, 1), (70, 0), (0, "LAYER"), (2, "建物"), (62, -3), (70, 0)],
            entities: [(0, "LINE"), (8, "道路"), (10, x0), (20, y0), (30, 0), (11, x0 + 10), (21, y0), (31, 0),
                       (0, "LINE"), (8, "建物"), (62, 5), (10, x0), (20, y0 + 5), (30, 0), (11, x0 + 10), (21, y0 + 5), (31, 0)])))
    }

    func testPolylinesCirclesAndArcsMatchDxfIo() throws {
        try assertSame(write(dxf(entities: [
            (0, "LWPOLYLINE"), (8, "0"), (90, 4), (70, 1),
            (10, x0), (20, y0), (10, x0 + 10), (20, y0), (10, x0 + 10), (20, y0 + 10), (10, x0), (20, y0 + 10), (42, 1),
            (0, "LWPOLYLINE"), (8, "0"), (90, 3), (70, 0), (10, x0), (20, y0 + 20), (10, x0 + 5), (20, y0 + 25), (10, x0 + 9), (20, y0 + 20),
            (0, "CIRCLE"), (8, "0"), (10, x0 + 30), (20, y0), (30, 0), (40, 4),
            (0, "ARC"), (8, "0"), (10, x0 + 50), (20, y0), (30, 0), (40, 3), (50, 0), (51, 90),
            (0, "POINT"), (8, "0"), (10, x0 + 60), (20, y0), (30, 12.5),
        ])))
    }

    func testBlockInsertAttributesAndTextMatchDxfIo() throws {
        let url = try write(dxf(
            layers: [(0, "LAYER"), (2, "0"), (62, 7), (70, 0), (0, "LAYER"), (2, "樁位"), (62, 3), (70, 0),
                     (0, "LAYER"), (2, "註記"), (62, 2), (70, 0)],
            blocks: [(0, "BLOCK"), (2, "樁"), (8, "0"), (10, 0), (20, 0), (30, 0), (70, 2),
                     (0, "LINE"), (8, "0"), (10, 0), (20, 0), (30, 0), (11, 1), (21, 0), (31, 0),
                     (0, "ENDBLK")],
            entities: [(0, "INSERT"), (8, "樁位"), (66, 1), (2, "樁"), (10, x0 + 100), (20, y0 + 50), (30, 0),
                       (41, 2), (42, 2), (50, 90),
                       (0, "ATTRIB"), (8, "樁位"), (10, x0 + 101), (20, y0 + 50), (1, "K12"), (2, "NAME"), (70, 0),
                       (0, "SEQEND"),
                       (0, "TEXT"), (8, "註記"), (10, x0), (20, y0), (40, 2), (1, "界址點%%d"), (50, 30),
                       (0, "MTEXT"), (8, "註記"), (10, x0 + 5), (20, y0), (1, "{\\fArial|b1;第一行}\\P\\H2.5x;第二行")]))
        try assertSame(url)
        let layers = try DwgIo.read(url, crs: .twd97, layerName: "p")
        let pile = try XCTUnwrap(layers.first { $0.name == "p(樁位)" })
        XCTAssertEqual("K12", pile.points.first?.key, "帶屬性的圖塊在插入點產生點,點名取第一個屬性值")
        near(pile.points.first?.locate, ll(100, 50), 1e-8, "插入點")
        near(pile.lines.first?.parts[0].last, ll(100, 52), 1e-7, "長 1 放大 2 倍、轉 90° → 往北 2 m")
        let notes = try XCTUnwrap(layers.first { $0.name == "p(註記)" })
        XCTAssertEqual(["界址點°", "第一行 第二行"], notes.texts.map(\.text))
    }

    func testCrsFlowMatchesDxfIo() throws {
        let tm2 = try write(dxf(entities: [(0, "LINE"), (8, "0"), (10, x0), (20, y0), (11, x0 + 1), (21, y0)]))
        XCTAssertThrowsError(try DwgIo.read(tm2, layerName: "p")) { XCTAssertEqual(GisLoadError.crsUndetermined, $0 as? GisLoadError) }
        let local = try write(dxf(entities: [(0, "LINE"), (8, "0"), (10, 0), (20, 0), (11, 50), (21, 30)]))
        XCTAssertThrowsError(try DwgIo.read(local, layerName: "p")) { XCTAssertEqual(GisLoadError.outOfRange, $0 as? GisLoadError) }
        try assertSame(write(dxf(header: [(9, "$INSUNITS"), (70, 4)],
                                 entities: [(0, "POINT"), (8, "0"), (10, (x0 + 3) * 1000), (20, y0 * 1000), (30, 12_500)])))
    }

    /// 實務上常見:INSUNITS 標公釐,座標卻是 TWD97 公尺 → 忽略 INSUNITS。真的是公釐的圖(上一個測試)照常換算。
    func testMislabelledMillimetreUnitsAreIgnored() throws {
        let url = try write(dxf(header: [(9, "$INSUNITS"), (70, 4)],
                                entities: [(0, "POINT"), (8, "0"), (10, x0 + 3), (20, y0), (30, 12.5)]))
        try assertSame(url)
        let p = try XCTUnwrap(DwgIo.read(url, crs: .twd97, layerName: "p").first?.points.first)
        near(p.locate, { var l = ll(3, 0); l.altM = 12.5; return l }(), 1e-8, "以公尺讀")
        // 指定項目座標系統時也一樣
        let q = try XCTUnwrap(DwgIo.read(url, system: .twd97, layerName: "p").first?.points.first)
        XCTAssertEqual(q.locate.lonDeg, ll(3, 0).lonDeg, accuracy: 1e-7)
    }

    /// 模型空間視圖從下方看(視線 -Z):CAD 畫面左右鏡射,WCS 是 (-x, y),使用者看到的是 (x, y)。
    func testViewFromBelowMirrorsX() throws {
        let url = try write(dxf(viewDir: (0, 0, -1), entities: [
            (0, "LINE"), (8, "0"), (10, -x0), (20, y0), (30, 0), (11, -(x0 + 10)), (21, y0 + 5), (31, 0),
            (0, "TEXT"), (8, "0"), (10, -x0), (20, y0), (40, 2), (1, "A"), (50, 30),
        ]))
        try assertSame(url)
        let layer = try XCTUnwrap(DwgIo.read(url, crs: .twd97, layerName: "p").first)
        near(layer.lines.first?.parts[0].last, ll(10, 5), 1e-8, "鏡射後的終點")
        XCTAssertEqual(layer.texts.first?.rotateDeg ?? 0, -150, accuracy: 1e-9, "文字角度 30° 鏡射成 150°")
        // 從上方看(一般平面圖)不翻轉
        let normal = try write(dxf(viewDir: (0, 0, 1), entities: [(0, "LINE"), (8, "0"), (10, x0), (20, y0), (11, x0 + 1), (21, y0)]))
        near(try DwgIo.read(normal, crs: .twd97, layerName: "p").first?.lines.first?.parts[0].first, ll(0, 0), 1e-8, "不翻轉")
        try assertSame(normal)
        // 略為傾斜(約 1.3°,實際圖檔 60-SK-A-01 的視圖)仍視為從下方看
        let tilted = try write(dxf(viewDir: (-19.2, -1.46, -849.4), entities: [(0, "LINE"), (8, "0"), (10, -x0), (20, y0), (11, -x0 - 1), (21, y0)]))
        near(try DwgIo.read(tilted, crs: .twd97, layerName: "p").first?.lines.first?.parts[0].first, ll(0, 0), 1e-8, "略斜仍翻轉")
        try assertSame(tilted)
    }

    /// 關閉/凍結圖層不匯入,圖塊依 AutoCAD 規則(凍結 → 整個不顯示;關閉 → 只隱藏沿用插入圖層的 0 層圖元、屬性與插入點)。
    func testHiddenLayersSkippedLikeAutoCad() throws {
        let url = try write(dxf(
            layers: [(0, "LAYER"), (2, "0"), (62, 7), (70, 0), (0, "LAYER"), (2, "SHOW"), (62, 1), (70, 0),
                     (0, "LAYER"), (2, "OFF"), (62, -2), (70, 0), (0, "LAYER"), (2, "FROZEN"), (62, 3), (70, 1)],
            blocks: [(0, "BLOCK"), (2, "B"), (8, "0"), (10, 0), (20, 0), (30, 0), (70, 2),
                     (0, "LINE"), (8, "0"), (10, 0), (20, 0), (30, 0), (11, 1), (21, 0), (31, 0),
                     (0, "LINE"), (8, "SHOW"), (10, 0), (20, 1), (30, 0), (11, 1), (21, 1), (31, 0),
                     (0, "ENDBLK")],
            entities: [(0, "LINE"), (8, "SHOW"), (10, x0), (20, y0), (11, x0 + 5), (21, y0),
                       (0, "LINE"), (8, "OFF"), (10, x0), (20, y0), (11, x0 + 5), (21, y0),
                       (0, "INSERT"), (8, "OFF"), (66, 1), (2, "B"), (10, x0 + 10), (20, y0), (30, 0),
                       (0, "ATTRIB"), (8, "OFF"), (10, x0 + 10), (20, y0), (40, 1), (1, "K1"), (2, "NAME"), (70, 0),
                       (0, "SEQEND"),
                       (0, "INSERT"), (8, "FROZEN"), (2, "B"), (10, x0 + 20), (20, y0), (30, 0),
                       (0, "INSERT"), (8, "SHOW"), (2, "B"), (10, x0 + 30), (20, y0), (30, 0)]))
        try assertSame(url)
        let result = try DwgIo.readResult(url, crs: .twd97, system: nil, layerName: "p")
        XCTAssertEqual(["OFF", "FROZEN"], result.skippedHiddenLayers)
        let layer = try XCTUnwrap(result.layers.first)
        XCTAssertEqual(1, result.layers.count, "只剩 SHOW")
        XCTAssertTrue(layer.points.isEmpty && layer.texts.isEmpty, "關閉圖層上插入的屬性與插入點不匯入")
        let starts = layer.lines.map { $0.parts[0][0] }
        XCTAssertEqual(4, starts.count, "模型空間 1 條 + OFF 插入裡固定在 SHOW 的 1 條 + SHOW 插入 2 條")
        for (dx, dy) in [(0.0, 0.0), (10, 1), (30, 0), (30, 1)] {
            XCTAssert(starts.contains { abs($0.lonDeg - ll(dx, dy).lonDeg) < 1e-8 && abs($0.latDeg - ll(dx, dy).latDeg) < 1e-8 }, "(\(dx),\(dy))")
        }
    }

    /// TM2 的圖先讀一次(詢問座標系統),選定後重讀時沿用解析結果;檔案改過就重新解析。
    func testReReadReusesParse() throws {
        let url = try write(dxf(entities: [(0, "LINE"), (8, "0"), (10, x0), (20, y0), (11, x0 + 1), (21, y0)]))
        var parses = 0
        let parse = { () throws -> CadParsed in parses += 1; return try DwgIo.parse(url) }
        _ = try CadParseCache.shared.parsed(url, parse: parse)
        _ = try CadParseCache.shared.parsed(url, parse: parse)
        XCTAssertEqual(1, parses)
        // App 重試時檔案已複製或搬到別的資料夾(保留修改時間):仍沿用
        let copy = try tempDir().appendingPathComponent(url.lastPathComponent)
        try FileManager.default.copyItem(at: url, to: copy)
        _ = try CadParseCache.shared.parsed(copy, parse: parse)
        let moved = try tempDir().appendingPathComponent(url.lastPathComponent)
        try FileManager.default.moveItem(at: copy, to: moved)
        _ = try CadParseCache.shared.parsed(moved, parse: parse)
        XCTAssertEqual(1, parses, "複製或搬移後沿用")
        try Data(dxf(entities: [(0, "LINE"), (8, "0"), (10, x0), (20, y0), (11, x0 + 22), (21, y0)]).utf8).write(to: url)
        _ = try CadParseCache.shared.parsed(url, parse: parse)
        XCTAssertEqual(2, parses, "內容改了要重新解析")
        // 經 GisLayerLoader 的兩段式流程結果正確
        let c = GisImportCandidate(name: "p", kind: .dxf, primary: url)
        XCTAssertThrowsError(try GisLayerLoader.load(c)) { XCTAssertEqual(GisLoadError.crsUndetermined, $0 as? GisLoadError) }
        near(try GisLayerLoader.load(c, crs: .twd97).first?.lines.first?.parts[0].last, ll(22, 0), 1e-8, "重讀結果")
    }

    func testNotADrawingIsUnreadable() throws {
        let url = try tempDir().appendingPathComponent("bad.dwg")
        try Data("not a drawing".utf8).write(to: url)
        XCTAssertThrowsError(try DwgIo.read(url, crs: .twd97, layerName: "p")) { XCTAssertEqual(GisLoadError.unreadable, $0 as? GisLoadError) }
    }

    // MARK: - 真實 DWG

    func testRealDwgLocalDrawingNeedsProjectSystem() throws {
        let dir = try copyFixtures("dwg", base: "own_2018", extensions: ["dwg"])
        let url = dir.appendingPathComponent("own_2018.dwg")
        XCTAssertThrowsError(try DwgIo.read(url, crs: .twd97, layerName: "own")) { XCTAssertEqual(GisLoadError.outOfRange, $0 as? GisLoadError) }

        let layers = try DwgIo.read(url, system: .twd97, layerName: "own")
        XCTAssertGreaterThan(layers.count, 1, "依 CAD 圖層分成多個圖層")
        XCTAssert(layers.allSatisfy { $0.name.hasPrefix("own(") })
        let features = layers.reduce(0) { $0 + $1.points.count + $1.lines.count + $1.polygons.count + $1.texts.count }
        XCTAssertGreaterThan(features, 10)
        // 經 GisLayerLoader(App 匯入的路徑)結果相同
        let viaLoader = try GisLayerLoader.load(GisImportCandidate(name: "own", kind: .dwg, primary: url), system: .twd97)
        XCTAssertEqual(viaLoader.map(\.name), layers.map(\.name))
    }
}
