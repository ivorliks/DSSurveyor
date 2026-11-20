import XCTest
import CoordSys
import MapModel
@testable import GisIO

final class ShapefileCrsTests: XCTestCase {
    func testPrjKeywordDetection() {
        XCTAssertEqual(.twd97, ShapefileCrs.fromPrjWkt("...DATUM[\"D_TWD_1997\",SPHEROID[\"GRS_1980\"...]]"))
        XCTAssertEqual(.twd97, ShapefileCrs.fromPrjWkt(
            "PROJCS[\"_MI_0\",GEOGCS[\"North_American_Datum_1983\",DATUM[\"D_North_American_1983\"," +
            "SPHEROID[\"Geodetic_Reference_System_of_1980\",6378137,298.2572221009113]]..."))
        XCTAssertEqual(.twd67, ShapefileCrs.fromPrjWkt("...SPHEROID[\"GRS_1967\"...Hu_Tzu_Shan..."))
        XCTAssertEqual(.wgs84, ShapefileCrs.fromPrjWkt("GEOGCS[\"GCS_WGS_1984\",DATUM[\"D_WGS_1984\"...]]"))
        XCTAssertNil(ShapefileCrs.fromPrjWkt("GEOGCS[\"unknown_datum\"]"))
    }

    func testCoordinateMagnitudeHeuristic() {
        XCTAssertEqual(.wgs84, ShapefileCrs.fromCoordinateMagnitude(121.5, 25.0))
        XCTAssertEqual(.twd97, ShapefileCrs.fromCoordinateMagnitude(302000, 2770000))
        XCTAssertNil(ShapefileCrs.fromCoordinateMagnitude(50000, 50))
    }

    func testWgs84RoundTripIsIdentity() {
        let ll = LatLon(121.5170, 25.0478)
        let pt = ShapefileCrs.wgs84.fromWgs84(ll)
        let back = ShapefileCrs.wgs84.toWgs84(pt.x, pt.y)
        XCTAssertEqual(ll.lonDeg, back.lonDeg, accuracy: 1e-9)
        XCTAssertEqual(ll.latDeg, back.latDeg, accuracy: 1e-9)
    }

    func testTwd97RoundTripWithinCentimeter() {
        let ll = LatLon(121.5170, 25.0478)
        let pt = ShapefileCrs.twd97.fromWgs84(ll)
        let back = ShapefileCrs.twd97.toWgs84(pt.x, pt.y)
        XCTAssertEqual(ll.lonDeg, back.lonDeg, accuracy: 1e-6)
        XCTAssertEqual(ll.latDeg, back.latDeg, accuracy: 1e-6)
    }
}

final class DbfIoTests: XCTestCase {
    func testRoundTripPreservesFieldsAndRecords() throws {
        let fields = [DbfField(name: "NAME", type: "C", length: 20), DbfField(name: "CODE", type: "C", length: 6)]
        let records = [["台北車站", "TP001"], ["高雄車站", "KH002"]]
        let file = try tempDir().appendingPathComponent("test.dbf")
        try DbfIo.write(file, DbfTable(fields: fields, records: records))
        let r = try XCTUnwrap(DbfIo.read(file))
        XCTAssertEqual(fields.map(\.name), r.fields.map(\.name))
        XCTAssertEqual(records, r.records)
    }

    func testBig5RoundTrip() throws {
        let file = try tempDir().appendingPathComponent("big5.dbf")
        let table = DbfTable(fields: [DbfField(name: "NAME", type: "C", length: 12)], records: [["臺中市西屯區"]])
        try DbfIo.write(file, table, charset: .big5)
        XCTAssertEqual(table.records, try XCTUnwrap(DbfIo.read(file, charset: .big5)).records)
    }

    func testReadMissingFileReturnsNil() {
        XCTAssertNil(DbfIo.read(URL(fileURLWithPath: "/does-not-exist.dbf")))
    }

    func testEmptyTableRoundTripsAsZeroRecords() throws {
        let file = try tempDir().appendingPathComponent("empty.dbf")
        try DbfIo.write(file, DbfTable(fields: [DbfField(name: "NAME", type: "C", length: 10)], records: []))
        let r = try XCTUnwrap(DbfIo.read(file))
        XCTAssertEqual(0, r.records.count)
        XCTAssertEqual(1, r.fields.count)
    }
}

final class KmlIoTests: XCTestCase {
    func testPointLineAndPolygonRoundTrip() throws {
        let layer = Layer(
            name: "demo",
            points: [PointFeature(locate: LatLon(121.5170, 25.0478), key: "台北車站")],
            lines: [LineFeature(parts: [[LatLon(121.50, 25.00), LatLon(121.51, 25.01)]], key: "道路A")],
            polygons: [PolygonFeature(rings: [[LatLon(121.560, 25.030), LatLon(121.565, 25.030), LatLon(121.565, 25.033), LatLon(121.560, 25.033)]], key: "A地號")]
        )
        let file = try tempDir().appendingPathComponent("demo.kml")
        try KmlIo.write(layer, to: file)
        let r = try XCTUnwrap(KmlIo.read(file))

        XCTAssertEqual(1, r.points.count)
        XCTAssertEqual("台北車站", r.points[0].key)
        XCTAssertEqual(121.5170, r.points[0].locate.lonDeg, accuracy: 1e-9)
        XCTAssertEqual(1, r.lines.count)
        XCTAssertEqual(2, r.lines[0].parts[0].count)
        XCTAssertEqual("道路A", r.lines[0].key)
        XCTAssertEqual(1, r.polygons.count)
        XCTAssertEqual(4, r.polygons[0].rings[0].count)
        XCTAssertEqual("A地號", r.polygons[0].key)
    }

    func testPolygonWithHoleRoundTripsBothRings() throws {
        let outer = [LatLon(121.0, 25.0), LatLon(121.1, 25.0), LatLon(121.1, 25.1), LatLon(121.0, 25.1)]
        let hole = [LatLon(121.02, 25.02), LatLon(121.08, 25.02), LatLon(121.08, 25.08)]
        let file = try tempDir().appendingPathComponent("hole.kml")
        try KmlIo.write(Layer(name: "hole", polygons: [PolygonFeature(rings: [outer, hole])]), to: file)
        let r = try XCTUnwrap(KmlIo.read(file))
        XCTAssertEqual(2, r.polygons[0].rings.count)
        XCTAssertEqual(4, r.polygons[0].rings[0].count)
        XCTAssertEqual(3, r.polygons[0].rings[1].count)
    }

    func testNamesWithXmlSpecialCharactersRoundTrip() throws {
        let file = try tempDir().appendingPathComponent("esc.kml")
        try KmlIo.write(Layer(name: "esc", points: [PointFeature(locate: LatLon(121, 25), key: "A&B <1>")]), to: file)
        XCTAssertEqual("A&B <1>", try XCTUnwrap(KmlIo.read(file)).points[0].key)
    }

    func testReadsForeignKmlWithNamespaceAndAltitude() throws {
        let file = try tempDir().appendingPathComponent("google.kml")
        try """
        <?xml version="1.0" encoding="UTF-8"?>
        <kml xmlns="http://www.opengis.net/kml/2.2"><Document><Placemark><name>P</name>
        <Point><coordinates>
          121.5,25.0,30.5
        </coordinates></Point></Placemark></Document></kml>
        """.write(to: file, atomically: true, encoding: .utf8)
        let p = try XCTUnwrap(KmlIo.read(file)).points[0]
        XCTAssertEqual(30.5, p.locate.altM, accuracy: 1e-9)
    }

    func testMemoRoundTripsThroughDescriptionForAllGeometryTypes() throws {
        let layer = Layer(
            name: "d",
            points: [PointFeature(locate: LatLon(121.5, 25.0), key: "P", fields: ["P", "點備註 & <特殊>"])],
            lines: [LineFeature(parts: [[LatLon(121.5, 25.0), LatLon(121.6, 25.1)]], key: "L", fields: ["L", "線備註"])],
            polygons: [PolygonFeature(rings: [[LatLon(121.5, 25.0), LatLon(121.6, 25.0), LatLon(121.6, 25.1), LatLon(121.5, 25.0)]],
                                      key: "G", fields: ["G", "面備註"])]
        )
        let file = try tempDir().appendingPathComponent("memo.kml")
        try KmlIo.write(layer, to: file)
        let r = try XCTUnwrap(KmlIo.read(file))
        XCTAssertEqual(["P", "點備註 & <特殊>"], r.points[0].fields)
        XCTAssertEqual(["L", "線備註"], r.lines[0].fields)
        XCTAssertEqual(["G", "面備註"], r.polygons[0].fields)
        XCTAssertEqual("P", r.points[0].key)
    }

    func testFeatureWithoutMemoKeepsOnlyTheNameField() throws {
        let file = try tempDir().appendingPathComponent("nomemo.kml")
        try KmlIo.write(Layer(name: "d", points: [PointFeature(locate: LatLon(121.5, 25.0), key: "P", fields: ["P"])]), to: file)
        XCTAssertEqual(["P"], try XCTUnwrap(KmlIo.read(file)).points[0].fields)
    }

    func testReadMissingFileReturnsNil() {
        XCTAssertNil(KmlIo.read(URL(fileURLWithPath: "/does-not-exist.kml")))
    }
}

final class ShapefileIoTests: XCTestCase {
    private func base(_ name: String) throws -> URL { try tempDir().appendingPathComponent(name) }
    private func shp(_ base: URL) -> URL { base.appendingPathExtension("shp") }

    func testPointLayerRoundTrips() throws {
        let layer = Layer(name: "points", points: [
            PointFeature(locate: LatLon(121.5170, 25.0478), fields: ["台北車站"]),
            PointFeature(locate: LatLon(120.3014, 22.6295), fields: ["高雄車站"]),
        ])
        let b = try base("points")
        try ShapefileIo.write(layer, outputBase: b)
        let r = try XCTUnwrap(ShapefileIo.read(shp(b)))
        XCTAssertEqual(2, r.points.count)
        XCTAssertEqual(121.5170, r.points[0].locate.lonDeg, accuracy: 1e-9)
        XCTAssertEqual(25.0478, r.points[0].locate.latDeg, accuracy: 1e-9)
        XCTAssertEqual("台北車站", r.points[0].fields.first)
        XCTAssertEqual("高雄車站", r.points[1].fields.first)
    }

    func testLineLayerRoundTrips() throws {
        let layer = Layer(name: "lines", lines: [LineFeature(parts: [[LatLon(121.50, 25.00), LatLon(121.51, 25.01), LatLon(121.52, 25.00)]], fields: ["道路A"])])
        let b = try base("lines")
        try ShapefileIo.write(layer, outputBase: b)
        let r = try XCTUnwrap(ShapefileIo.read(shp(b)))
        XCTAssertEqual(1, r.lines.count)
        XCTAssertEqual(3, r.lines[0].parts[0].count)
        XCTAssertEqual(121.51, r.lines[0].parts[0][1].lonDeg, accuracy: 1e-9)
        XCTAssertEqual("道路A", r.lines[0].fields.first)
    }

    func testPolygonLayerRoundTripsWithSingleRing() throws {
        let ring = [LatLon(121.560, 25.030), LatLon(121.565, 25.030), LatLon(121.565, 25.033), LatLon(121.560, 25.033)]
        let b = try base("polys")
        try ShapefileIo.write(Layer(name: "polys", polygons: [PolygonFeature(rings: [ring], fields: ["A地號"])]), outputBase: b)
        let r = try XCTUnwrap(ShapefileIo.read(shp(b)))
        XCTAssertEqual(1, r.polygons.count)
        XCTAssertEqual(4, r.polygons[0].rings[0].count)
        XCTAssertEqual("A地號", r.polygons[0].fields.first)
    }

    func testMixedGeometryTypesCannotBeWritten() throws {
        let layer = Layer(name: "mixed",
                          points: [PointFeature(locate: LatLon(121.0, 25.0))],
                          lines: [LineFeature(parts: [[LatLon(121.0, 25.0), LatLon(121.1, 25.1)]])])
        XCTAssertThrowsError(try ShapefileIo.write(layer, outputBase: try base("mixed"))) {
            XCTAssertEqual($0 as? GisIOError, .mixedGeometryTypes(["point", "line"]))
        }
    }

    func testReadReturnsNilWhenCrsCannotBeDetermined() throws {
        let b = try base("nocrs")
        try ShapefileIo.write(Layer(name: "nocrs", points: [PointFeature(locate: LatLon(121.0, 25.0))]), outputBase: b)
        try FileManager.default.removeItem(at: b.appendingPathExtension("prj"))
        var bytes = [UInt8](try Data(contentsOf: shp(b)))
        func put(_ offset: Int, _ v: Double) { for i in 0..<8 { bytes[offset + i] = UInt8((v.bitPattern >> UInt64(i * 8)) & 0xFF) } }
        put(36, 5000.0); put(44, 500.0) // 模稜兩可的量級
        try Data(bytes).write(to: shp(b))
        XCTAssertNil(ShapefileIo.read(shp(b)))
    }

    func testTruncatedFileReturnsNilInsteadOfCrashing() throws {
        let b = try base("trunc")
        try ShapefileIo.write(Layer(name: "t", lines: [LineFeature(parts: [[LatLon(121, 25), LatLon(121.1, 25.1)]])]), outputBase: b)
        let bytes = [UInt8](try Data(contentsOf: shp(b)))
        try Data(bytes.prefix(bytes.count - 20)).write(to: shp(b))
        XCTAssertNil(ShapefileIo.read(shp(b)))
    }
}

final class MifIoTests: XCTestCase {
    private func write(_ dir: URL, _ name: String, _ content: String) throws {
        try XCTUnwrap(content.data(using: .big5)).write(to: dir.appendingPathComponent(name))
    }

    func testRegionWithCenterLabelAndMidAttributes() throws {
        let dir = try tempDir()
        try write(dir, "town.mif", """
        Version 300
        Charset "WindowsTradChinese"
        Delimiter ","
        CoordSys Earth Projection 1, 0
        Columns 1
          Name Char(20)
        Data

        Region 1
          4
        121.0 25.0
        121.1 25.0
        121.1 25.1
        121.0 25.1
        Pen (1,2,0)
        Brush (2,1,16777215)
        Center 121.05 25.05
        """)
        try write(dir, "town.mid", "\"A\"\n")
        let layer = try XCTUnwrap(MifIo.read(dir.appendingPathComponent("town.mif")))
        XCTAssertEqual(1, layer.polygons.count)
        let region = layer.polygons[0]
        XCTAssertEqual(4, region.rings[0].count)
        XCTAssertEqual("A", region.key)
        XCTAssertEqual(121.05, try XCTUnwrap(region.labelPoint).lonDeg, accuracy: 1e-9)
        XCTAssertEqual(25.05, try XCTUnwrap(region.labelPoint).latDeg, accuracy: 1e-9)
    }

    func testPointPlineAndLineGeometries() throws {
        let dir = try tempDir()
        try write(dir, "mix.mif", """
        Version 300
        CoordSys Earth Projection 1, 0
        Columns 1
          Name Char(20)
        Data

        Point 121.5 25.5

        Pline 3
        121.0 25.0
        121.01 25.01
        121.02 25.0

        Line 120.0 24.0 120.1 24.1
        """)
        try write(dir, "mix.mid", "\"P1\"\n\"L1\"\n\"S1\"\n")
        let layer = try XCTUnwrap(MifIo.read(dir.appendingPathComponent("mix.mif")))
        XCTAssertEqual(1, layer.points.count)
        XCTAssertEqual("P1", layer.points[0].key)
        XCTAssertEqual(121.5, layer.points[0].locate.lonDeg, accuracy: 1e-9)
        XCTAssertEqual(2, layer.lines.count)
        XCTAssertEqual("L1", layer.lines[0].key)
        XCTAssertEqual(3, layer.lines[0].parts[0].count)
        XCTAssertEqual("S1", layer.lines[1].key)
        XCTAssertEqual(2, layer.lines[1].parts[0].count)
    }

    func testPlineMultipleReadsEachPart() throws {
        let dir = try tempDir()
        try write(dir, "multi.mif", """
        Version 300
        CoordSys Earth Projection 1, 0
        Columns 1
          Name Char(20)
        Data
        Pline Multiple 2
        2
        121.0 25.0
        121.01 25.0
        3
        122.0 26.0
        122.01 26.0
        122.02 26.01
        """)
        try write(dir, "multi.mid", "\"M1\"\n")
        let layer = try XCTUnwrap(MifIo.read(dir.appendingPathComponent("multi.mif")))
        XCTAssertEqual(1, layer.lines.count)
        XCTAssertEqual([2, 3], layer.lines[0].parts.map(\.count))
    }

    func testBig5AttributeTextDecodes() throws {
        let dir = try tempDir()
        try write(dir, "tw.mif", "Version 300\nCoordSys Earth Projection 1, 0\nColumns 1\n  Name Char(20)\nData\nPoint 121.5 25.5\n")
        try write(dir, "tw.mid", "\"臺北市\"\n")
        XCTAssertEqual("臺北市", try XCTUnwrap(MifIo.read(dir.appendingPathComponent("tw.mif"))).points[0].key)
    }

    func testUnrecognizedCoordsysReturnsNil() throws {
        let dir = try tempDir()
        try write(dir, "unknown.mif", "Version 300\nCoordSys NonEarth Units \"m\" Bounds (0, 0) (100, 100)\nColumns 0\nData\nPoint 10 10")
        try write(dir, "unknown.mid", "\n")
        XCTAssertNil(MifIo.read(dir.appendingPathComponent("unknown.mif")))
    }

    func testMissingMidSidecarReturnsNil() throws {
        let dir = try tempDir()
        try write(dir, "lonely.mif", "Version 300\nCoordSys Earth Projection 1, 0\nColumns 0\nData\n")
        XCTAssertNil(MifIo.read(dir.appendingPathComponent("lonely.mif")))
    }
}

final class ParIoTests: XCTestCase {
    func testBD3304RealCadastralFixtureParsesIntoPlausibleTaiwanGeometry() throws {
        let dir = try copyFixtures("xmap-cadastral/BD3304", base: "BD3304", extensions: ["PAR", "COA", "BNP", "CTL", "UPN"])
        let r = try XCTUnwrap(ParIo.read(dir.appendingPathComponent("BD3304.PAR")))

        // 真實 .bnp 只涵蓋部分已數化界址的宗地,只驗證「有解出東西」而非精確筆數。
        XCTAssertFalse(r.parcels.polygons.isEmpty)
        XCTAssertFalse(r.boundaryPoints.points.isEmpty)
        XCTAssertNotNil(r.controlPoints, "BD3304 附有 CTL")
        for pg in r.parcels.polygons {
            XCTAssertGreaterThanOrEqual(pg.rings[0].count, 3)
            for pt in pg.rings[0] {
                XCTAssertTrue((118.0...123.0).contains(pt.lonDeg), "lon=\(pt.lonDeg)")
                XCTAssertTrue((21.0...26.0).contains(pt.latDeg), "lat=\(pt.latDeg)")
            }
        }
        XCTAssertTrue(r.parcels.polygons.allSatisfy { $0.key?.contains("-") == true })

        // 控制點檔有 X=0 的佔位資料,不可被當成有效點位(曾被換算到外海)。
        let control = try XCTUnwrap(r.controlPoints)
        XCTAssertFalse(control.points.isEmpty)
        for pt in control.points {
            XCTAssertTrue((118.0...123.0).contains(pt.locate.lonDeg), "控制點經度異常:\(pt.locate.lonDeg)")
            XCTAssertTrue((21.0...26.0).contains(pt.locate.latDeg))
        }
        // 圖層範圍應只涵蓋這一區(數公里),不是跨海峽
        let b = try XCTUnwrap(r.parcels.bounds())
        XCTAssertLessThan(b.maxLon - b.minLon, 0.2)
    }

    func testJD0347RealCadastralFixtureParses() throws {
        let dir = try copyFixtures("xmap-cadastral/JD0347", base: "JD0347", extensions: ["PAR", "COA", "BNP"])
        let r = try XCTUnwrap(ParIo.read(dir.appendingPathComponent("JD0347.PAR")))
        XCTAssertFalse(r.parcels.polygons.isEmpty)
        XCTAssertFalse(r.boundaryPoints.points.isEmpty)
        XCTAssertNil(r.controlPoints, "JD0347 沒有附 CTL 檔")
        for pg in r.parcels.polygons {
            for pt in pg.rings[0] {
                XCTAssertTrue((118.0...123.0).contains(pt.lonDeg))
                XCTAssertTrue((21.0...26.0).contains(pt.latDeg))
            }
        }
    }

    func testMissingSidecarFilesReturnsNil() throws {
        let file = try tempDir().appendingPathComponent("lonely.PAR")
        try "lonely 3231 99 325 708\n".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertNil(ParIo.read(file))
    }

    // MARK: 合成弧線測試(真實測試資料剛好沒有弧線界址點)

    private func fixedField(_ value: Double, _ intDigits: Int, _ decDigits: Int) -> String {
        let text = String(format: "%.\(decDigits)f", value)
        let parts = text.components(separatedBy: ".")
        let intPart = parts[0].hasPrefix("-") ? String(parts[0].dropFirst()) : parts[0]
        return String(repeating: "0", count: max(0, intDigits - intPart.count)) + intPart + "." + parts[1]
    }

    private func padStart(_ s: String, _ n: Int) -> String { String(repeating: " ", count: max(0, n - s.count)) + s }

    private func coaLine(_ id: Int, x: Double, y: Double) -> String {
        padStart(String(id), 5) + " " + fixedField(y, 7, 8) + fixedField(x, 6, 8) + "0"
    }

    private func parLine(area: Double, landM: Int, landC: Int, typeChar: Character, labelY: Double, labelX: Double) -> String {
        String(repeating: " ", count: 12) + fixedField(area, 6, 3) + padStart(String(landM), 4) + padStart(String(landC), 4)
            + String(repeating: " ", count: 10) + String(typeChar) + String(repeating: " ", count: 3)
            + fixedField(labelY, 6, 2) + fixedField(labelX, 5, 2)
    }

    private func bnpLine(landM: Int, landC: Int, seq: Int, ptCount: Int, entries: [(Bool, Int)]) -> String {
        padStart(String(landM), 4) + padStart(String(landC), 4) + padStart(String(seq), 3) + padStart(String(ptCount), 4)
            + entries.map { ($0.0 ? "+" : " ") + padStart(String($0.1), 5) }.joined()
    }

    func testArcFlaggedBoundaryPointIsInterpolatedIntoExtraVertices() throws {
        let dir = try tempDir()
        let coa = ([String(repeating: "X", count: 12) + "5",
                    coaLine(1, x: 200000, y: 2600000), coaLine(2, x: 200010, y: 2600005),
                    coaLine(3, x: 200000, y: 2600010), coaLine(4, x: 199990, y: 2600005)]).joined(separator: "\n") + "\n"
        let par = [String(repeating: "X", count: 6) + "    1",
                   parLine(area: 100, landM: 1, landC: 0, typeChar: "H", labelY: 600000, labelX: 20000)].joined(separator: "\n") + "\n"
        let bnp = ["header", bnpLine(landM: 1, landC: 0, seq: 1, ptCount: 4, entries: [(false, 1), (true, 2), (false, 3), (false, 4)])].joined(separator: "\n") + "\n"
        try coa.write(to: dir.appendingPathComponent("arctest.COA"), atomically: true, encoding: .utf8)
        try par.write(to: dir.appendingPathComponent("arctest.PAR"), atomically: true, encoding: .utf8)
        try bnp.write(to: dir.appendingPathComponent("arctest.BNP"), atomically: true, encoding: .utf8)

        let r = try XCTUnwrap(ParIo.read(dir.appendingPathComponent("arctest.PAR")))
        XCTAssertEqual(1, r.parcels.polygons.count)
        XCTAssertGreaterThan(r.parcels.polygons[0].rings[0].count, 4, "弧線插補後頂點數應增加")
    }
}
