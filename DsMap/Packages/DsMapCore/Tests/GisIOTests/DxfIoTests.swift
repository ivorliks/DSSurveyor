import CoordSys
import MapModel
import XCTest
@testable import GisIO

/// DXF 讀取:圖元轉換、圖層與顏色、圖塊展開、文字編碼、單位與座標範圍判斷。測試檔以程式組出。
final class DxfIoTests: XCTestCase {
    /// TM2 範圍內的基準點(臺中附近),測試圖元以此為原點偏移。
    private let x0 = 217_000.0, y0 = 2_670_000.0

    private func pairs(_ list: [(Int, Any)]) -> String {
        list.map { "\($0.0)\n\($0.1)\n" }.joined()
    }

    private func dxf(header: [(Int, Any)] = [], layers: [(Int, Any)] = [], blocks: [(Int, Any)] = [],
                     entities: [(Int, Any)]) -> String {
        pairs([(0, "SECTION"), (2, "HEADER")] + header + [(0, "ENDSEC"),
               (0, "SECTION"), (2, "TABLES"), (0, "TABLE"), (2, "LAYER")] + layers + [(0, "ENDTAB"), (0, "ENDSEC"),
               (0, "SECTION"), (2, "BLOCKS")] + blocks + [(0, "ENDSEC"),
               (0, "SECTION"), (2, "ENTITIES")] + entities + [(0, "ENDSEC"), (0, "EOF")])
    }

    private func write(_ text: String, encoding: String.Encoding = .utf8) throws -> URL {
        let url = try tempDir().appendingPathComponent("plan.dxf")
        try XCTUnwrap(text.data(using: encoding)).write(to: url)
        return url
    }

    private func ll(_ dx: Double, _ dy: Double) -> LatLon { ShapefileCrs.twd97.toWgs84(x0 + dx, y0 + dy) }

    private func assertNear(_ a: LatLon?, _ b: LatLon, _ tol: Double = 1e-7, file: StaticString = #filePath, line: UInt = #line) {
        guard let a else { return XCTFail("nil", file: file, line: line) }
        XCTAssertEqual(a.lonDeg, b.lonDeg, accuracy: tol, file: file, line: line)
        XCTAssertEqual(a.latDeg, b.latDeg, accuracy: tol, file: file, line: line)
    }

    private func line(_ layer: String, _ ax: Double, _ ay: Double, _ bx: Double, _ by: Double) -> [(Int, Any)] {
        [(0, "LINE"), (8, layer), (10, x0 + ax), (20, y0 + ay), (30, 0), (11, x0 + bx), (21, y0 + by), (31, 0)]
    }

    // MARK: -

    func testTm2DrawingNeedsCrsThenSplitsByLayerWithColors() throws {
        let url = try write(dxf(
            layers: [(0, "LAYER"), (2, "道路"), (62, 1), (70, 0), (0, "LAYER"), (2, "建物"), (62, 3), (70, 0),
                     (0, "LAYER"), (2, "拆除"), (62, -3), (70, 0), (0, "LAYER"), (2, "舊圖"), (62, 4), (70, 1)],
            entities: line("道路", 0, 0, 10, 0) + line("建物", 0, 5, 10, 5) + [(62, 5)]
                + line("拆除", 0, 9, 10, 9) + line("舊圖", 0, 9, 10, 9)))
        XCTAssertThrowsError(try DxfIo.read(url, layerName: "plan")) { XCTAssertEqual(GisLoadError.crsUndetermined, $0 as? GisLoadError) }

        let result = try DxfIo.readResult(url, crs: .twd97, system: nil, layerName: "plan")
        let layers = result.layers
        XCTAssertEqual(["plan(道路)", "plan(建物)"], layers.map(\.name), "關閉(顏色負值)與凍結的圖層不匯入")
        XCTAssertEqual(["拆除", "舊圖"], result.skippedHiddenLayers)
        XCTAssertEqual(0xFFFF_0000, layers[0].defaultStyle.color, "ACI 1 = 紅")
        XCTAssertTrue(layers.allSatisfy(\.visible))
        XCTAssertEqual(0xFF00_00FF, layers[1].lines[0].style.color, "圖元自己的顏色 ACI 5 = 藍")
        XCTAssertEqual(0, layers[0].lines[0].style.color, "BYLAYER 沿用圖層顏色")
        assertNear(layers[0].lines[0].parts[0][1], ll(10, 0))
    }

    func testClosedPolylineBecomesPolygonAndBulgeBecomesArc() throws {
        // 10 m 方形,最後一邊為半圓(凸度 1)
        let url = try write(dxf(entities: [(0, "LWPOLYLINE"), (8, "0"), (90, 4), (70, 1),
            (10, x0), (20, y0), (10, x0 + 10), (20, y0), (10, x0 + 10), (20, y0 + 10), (10, x0), (20, y0 + 10), (42, 1)]))
        let layer = try XCTUnwrap(DxfIo.read(url, crs: .twd97, layerName: "p").first)
        XCTAssertTrue(layer.lines.isEmpty)
        let ring = try XCTUnwrap(layer.polygons.first?.rings.first)
        XCTAssertGreaterThan(ring.count, 10, "半圓要取樣成多個點")
        XCTAssertEqual(ring.first, ring.last, "面要閉合")
        // 半圓從 (0,10) 逆時針繞到 (0,0),圓心 (0,5)、半徑 5,最遠點在 x = -5
        let minLon = ring.map(\.lonDeg).min()!
        XCTAssertEqual(minLon, ll(-5, 5).lonDeg, accuracy: 1e-6)
    }

    func testBlockInsertIsScaledRotatedAndAttributesMakeANamedPoint() throws {
        let url = try write(dxf(
            blocks: [(0, "BLOCK"), (2, "樁"), (8, "0"), (10, 0), (20, 0), (30, 0), (70, 2),
                     (0, "LINE"), (8, "0"), (10, 0), (20, 0), (30, 0), (11, 1), (21, 0), (31, 0),
                     (0, "ENDBLK")],
            entities: [(0, "INSERT"), (8, "樁位"), (66, 1), (2, "樁"), (10, x0 + 100), (20, y0 + 50), (30, 0),
                       (41, 2), (42, 2), (50, 90),
                       (0, "ATTRIB"), (8, "樁位"), (10, x0 + 101), (20, y0 + 50), (1, "K12"), (2, "NAME"), (70, 0),
                       (0, "SEQEND")]))
        let layer = try XCTUnwrap(DxfIo.read(url, crs: .twd97, layerName: "p").first)
        XCTAssertEqual("p", layer.name, "只有一個圖層時用檔名")
        let seg = try XCTUnwrap(layer.lines.first?.parts.first)
        assertNear(seg[0], ll(100, 50))
        assertNear(seg[1], ll(100, 52), 1e-6)  // 長 1 放大 2 倍、轉 90° → 往北 2 m
        XCTAssertEqual("K12", layer.points.first?.key)
        assertNear(layer.points.first?.locate, ll(100, 50))
        XCTAssertEqual(["K12"], layer.texts.map(\.text))
    }

    func testBig5TextAndMTextFormattingAreCleaned() throws {
        let url = try write(dxf(
            header: [(9, "$ACADVER"), (1, "AC1018"), (9, "$DWGCODEPAGE"), (3, "ANSI_950")],
            entities: [(0, "TEXT"), (8, "註記"), (10, x0), (20, y0), (40, 2), (1, "界址點%%d"), (50, 30),
                       (0, "MTEXT"), (8, "註記"), (10, x0 + 5), (20, y0), (1, "{\\fArial|b1;第一行}\\P\\H2.5x;第二行")]),
            encoding: .big5)
        let layer = try XCTUnwrap(DxfIo.read(url, crs: .twd97, layerName: "p").first)
        XCTAssertEqual(["界址點°", "第一行 第二行"], layer.texts.map(\.text))
        XCTAssertEqual(-30, layer.texts[0].rotateDeg, accuracy: 1e-9, "CAD 逆時針 30° = 地圖順時針 -30°")
    }

    func testMillimetreUnitsAndStrayOriginEntitiesAreDropped() throws {
        let url = try write(dxf(
            header: [(9, "$INSUNITS"), (70, 4)],
            entities: [(0, "POINT"), (8, "0"), (10, (x0 + 3) * 1000), (20, y0 * 1000), (30, 12_500),
                       (0, "POINT"), (8, "0"), (10, (x0 + 4) * 1000), (20, y0 * 1000), (30, 0),
                       (0, "POINT"), (8, "0"), (10, 0), (20, 0), (30, 0)]))
        let layer = try XCTUnwrap(DxfIo.read(url, crs: .twd97, layerName: "p").first)
        XCTAssertEqual(2, layer.points.count, "原點的零散圖元捨棄")
        assertNear(layer.points[0].locate, ll(3, 0))
        XCTAssertEqual(12.5, layer.points[0].locate.altM, accuracy: 1e-9)
    }

    func testLocalCoordinatesAreRejectedAndLonLatIsWgs84() throws {
        let local = try write(dxf(entities: [(0, "LINE"), (8, "0"), (10, 0), (20, 0), (11, 50), (21, 30)]))
        XCTAssertThrowsError(try DxfIo.read(local, layerName: "p")) { XCTAssertEqual(GisLoadError.outOfRange, $0 as? GisLoadError) }

        let wgs = try write(dxf(entities: [(0, "LINE"), (8, "0"), (10, 120.65), (20, 24.28), (11, 120.66), (21, 24.29)]))
        let layer = try XCTUnwrap(DxfIo.read(wgs, layerName: "p").first)
        XCTAssertEqual(120.66, layer.lines[0].parts[0][1].lonDeg, accuracy: 1e-12)
    }

    /// 非台灣 TM2 的圖(例如南海離島工程)可指定項目座標系統;遠離圖面主體的零散圖元捨棄。
    func testProjectSystemConvertsOutOfRangeDrawing() throws {
        let url = try write(dxf(entities: [
            (0, "LINE"), (8, "碼頭"), (10, 180_000), (20, 1_146_900), (11, 180_050), (21, 1_146_900),
            (0, "POINT"), (8, "碼頭"), (10, 0), (20, 0),
        ]))
        XCTAssertThrowsError(try DxfIo.read(url, crs: .twd97, layerName: "p")) { XCTAssertEqual(GisLoadError.outOfRange, $0 as? GisLoadError) }
        let cs = CoordinateSystem(name: "自訂 TM 115", ellipsoid: .grs80, projection: .transverseMercator(
            TransverseMercator(centralMeridianDeg: 115, scaleFactor: 0.9999, falseEasting: 250_000)))
        let layer = try XCTUnwrap(DxfIo.read(url, system: cs, layerName: "p").first)
        XCTAssertTrue(layer.points.isEmpty, "原點的零散點捨棄")
        let a = try XCTUnwrap(layer.lines.first?.parts.first?.first)
        let back = try XCTUnwrap(cs.grid(from: a))
        XCTAssertEqual(back.e, 180_000, accuracy: 1e-4)
        XCTAssertEqual(back.n, 1_146_900, accuracy: 1e-4)
        XCTAssertEqual(a.latDeg, 10.37, accuracy: 0.01)
    }

    func testArcCircleAndPaperSpace() throws {
        let url = try write(dxf(entities: [
            (0, "CIRCLE"), (8, "0"), (10, x0), (20, y0), (40, 2),
            (0, "ARC"), (8, "0"), (10, x0), (20, y0), (40, 3), (50, 0), (51, 90),
            (0, "LINE"), (8, "0"), (67, 1), (10, x0), (20, y0), (11, x0 + 1), (21, y0),
        ]))
        let layer = try XCTUnwrap(DxfIo.read(url, crs: .twd97, layerName: "p").first)
        XCTAssertEqual(1, layer.polygons.count, "圓轉成面")
        XCTAssertEqual(1, layer.lines.count, "圖紙空間的線略過")
        let arc = layer.lines[0].parts[0]
        assertNear(arc.first, ll(3, 0), 1e-6)
        assertNear(arc.last, ll(0, 3), 1e-6)
    }

    func testScannerRecognizesDxfAndDwg() throws {
        let dir = try tempDir()
        let cands = GisImportScanner.candidates(from: ["a.DXF", "b.dwg"].map { dir.appendingPathComponent($0) })
        XCTAssertEqual([.dxf, .dwg], cands.map(\.kind))
        // DWG 由 DwgIo 讀取(DwgIoTests);這裡的檔案不存在,回報無法讀取
        XCTAssertThrowsError(try GisLayerLoader.load(cands[1])) { XCTAssertEqual(GisLoadError.unreadable, $0 as? GisLoadError) }
    }

    func testAciPalette() {
        XCTAssertEqual(0xFFFF_0000, DxfIo.Aci.color(1))
        XCTAssertEqual(0xFFFF_7F7F, DxfIo.Aci.color(11))
        XCTAssertEqual(0xFFCC_0000, DxfIo.Aci.color(12))
        XCTAssertEqual(0xFF33_3333, DxfIo.Aci.color(7), "白色在淺色底圖上看不見,改深灰")
    }
}
