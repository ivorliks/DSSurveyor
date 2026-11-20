import SQLite3
import XCTest
import CoordSys
import MapModel
import Survey
@testable import GisIO

final class GisImportScannerTests: XCTestCase {
    private func urls(_ names: [String], in dir: URL) -> [URL] { names.map { dir.appendingPathComponent($0) } }

    func testGroupsSidecarsWithTheirPrimaryFileCaseInsensitively() throws {
        let dir = try tempDir()
        let files = urls(["Roads.SHP", "roads.dbf", "ROADS.prj", "roads.cpg", "other.kml", "readme.txt"], in: dir)
        let cands = GisImportScanner.candidates(from: files)
        XCTAssertEqual(2, cands.count)
        let shp = try XCTUnwrap(cands.first { $0.kind == .shapefile })
        XCTAssertEqual("Roads", shp.name)
        XCTAssertEqual(3, shp.sidecars.count)
        XCTAssertEqual(.kml, cands.first { $0.name == "other" }?.kind)
    }

    func testSidecarsWithoutPrimaryAreIgnored() throws {
        let dir = try tempDir()
        XCTAssertTrue(GisImportScanner.candidates(from: urls(["a.dbf", "a.prj", "b.mid"], in: dir)).isEmpty)
    }

    func testSameBaseNameInDifferentFoldersStaysSeparate() throws {
        let a = try tempDir(), b = try tempDir()
        let cands = GisImportScanner.candidates(from: urls(["x.shp", "x.dbf"], in: a) + urls(["x.shp"], in: b))
        XCTAssertEqual(2, cands.count)
        XCTAssertEqual([1, 0], cands.map(\.sidecars.count).sorted(by: >))
    }

    func testParAndMifRequireTheirSidecars() throws {
        let dir = try tempDir()
        let cands = GisImportScanner.candidates(from: urls(["p.par", "p.coa", "m.mif"], in: dir))
        XCTAssertEqual(["bnp"], cands.first { $0.kind == .par }?.missingRequired)
        XCTAssertEqual(["mid"], cands.first { $0.kind == .mif }?.missingRequired)
        XCTAssertThrowsError(try GisLayerLoader.load(cands.first { $0.kind == .mif }!)) {
            XCTAssertEqual($0 as? GisLoadError, .missingSidecar(["mid"]))
        }
    }

    func testFilesInDirectoryRecursesIntoSubfolders() throws {
        let dir = try tempDir()
        let sub = dir.appendingPathComponent("BD3304")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data().write(to: sub.appendingPathComponent("a.par"))
        try Data().write(to: dir.appendingPathComponent("b.kml"))
        XCTAssertEqual(["a.par", "b.kml"], GisImportScanner.files(in: dir).map(\.lastPathComponent).sorted())
    }

    func testCopiedLowercasesNamesAndKeepsAllFiles() throws {
        let src = try tempDir(), dst = try tempDir()
        for n in ["Town.MIF", "Town.MID"] { try Data([1]).write(to: src.appendingPathComponent(n)) }
        let c = try XCTUnwrap(GisImportScanner.candidates(from: urls(["Town.MIF", "Town.MID"], in: src)).first)
        let copy = try c.copied(to: dst)
        XCTAssertEqual("town.mif", copy.primary.lastPathComponent)
        XCTAssertEqual(["town.mid"], copy.sidecars.map(\.lastPathComponent))
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.primary.path))
    }
}

final class GisLayerLoaderTests: XCTestCase {
    func testLoadsShapefileWithBig5AttributesAutoDetected() throws {
        let dir = try tempDir()
        let base = dir.appendingPathComponent("towns")
        let layer = Layer(name: "towns", points: [PointFeature(locate: LatLon(121.5, 25.0), fields: ["臺北市"])])
        try ShapefileIo.write(layer, outputBase: base, dbfCharset: .big5)
        try FileManager.default.removeItem(at: base.appendingPathExtension("prj")) // 寫出時無 .cpg,靠位元組判斷
        let c = try XCTUnwrap(GisImportScanner.candidates(from: GisImportScanner.files(in: dir)).first)
        let loaded = try GisLayerLoader.load(c, crs: .wgs84)
        XCTAssertEqual("臺北市", loaded[0].points[0].key)
    }

    func testCpgDeclaresEncoding() throws {
        let dir = try tempDir()
        let base = dir.appendingPathComponent("cpgtest")
        try ShapefileIo.write(Layer(name: "x", points: [PointFeature(locate: LatLon(121.5, 25.0), fields: ["a"])]), outputBase: base)
        try "BIG5".write(to: base.appendingPathExtension("cpg"), atomically: true, encoding: .utf8)
        XCTAssertEqual(.big5, DbfIo.cpgEncoding(beside: base.appendingPathExtension("shp")))
    }

    func testUndeterminedCrsIsReportedSoTheCallerCanAsk() throws {
        let dir = try tempDir()
        let base = dir.appendingPathComponent("nocrs")
        try ShapefileIo.write(Layer(name: "x", points: [PointFeature(locate: LatLon(121.0, 25.0))]), outputBase: base)
        try FileManager.default.removeItem(at: base.appendingPathExtension("prj"))
        var bytes = [UInt8](try Data(contentsOf: base.appendingPathExtension("shp")))
        func put(_ o: Int, _ v: Double) { for i in 0..<8 { bytes[o + i] = UInt8((v.bitPattern >> UInt64(i * 8)) & 0xFF) } }
        put(36, 5000); put(44, 500)
        try Data(bytes).write(to: base.appendingPathExtension("shp"))
        let c = try XCTUnwrap(GisImportScanner.candidates(from: GisImportScanner.files(in: dir)).first)
        XCTAssertThrowsError(try GisLayerLoader.load(c)) { XCTAssertEqual($0 as? GisLoadError, .crsUndetermined) }
    }

    func testParLoadsParcelAndBoundaryLayers() throws {
        let dir = try copyFixtures("xmap-cadastral/BD3304", base: "BD3304", extensions: ["PAR", "COA", "BNP", "CTL", "UPN"])
        let c = try XCTUnwrap(GisImportScanner.candidates(from: GisImportScanner.files(in: dir)).first { $0.kind == .par })
        let layers = try GisLayerLoader.load(c)
        XCTAssertEqual(["BD3304(宗地)", "BD3304(界址點)", "BD3304(控制點)"], layers.map(\.name).filter { !$0.contains("都計") })
        XCTAssertFalse(layers[0].polygons.isEmpty)
    }
}

final class MBTilesReaderTests: XCTestCase {
    /// 建一個含一張圖磚的 mbtiles:XYZ 座標 (z=3, x=5, y=2) 在 TMS 中 tile_row = 2^3-1-2 = 5。
    private func makeMBTiles(at url: URL, withTables: Bool = true) throws {
        var db: OpaquePointer?
        XCTAssertEqual(SQLITE_OK, sqlite3_open(url.path, &db))
        defer { sqlite3_close(db) }
        func exec(_ sql: String) { XCTAssertEqual(SQLITE_OK, sqlite3_exec(db, sql, nil, nil, nil), sql) }
        guard withTables else { exec("CREATE TABLE other (a)"); return }
        exec("CREATE TABLE metadata (name TEXT, value TEXT)")
        exec("CREATE TABLE tiles (zoom_level INTEGER, tile_column INTEGER, tile_row INTEGER, tile_data BLOB)")
        exec("INSERT INTO metadata VALUES ('name','測試底圖'),('format','png'),('minzoom','0'),('maxzoom','14'),('center','120.65,24.15,12'),('bounds','120.0,23.5,121.0,24.5')")
        exec("INSERT INTO tiles VALUES (3, 5, 5, x'89504E47')")
    }

    func testReadsTileWithTmsRowFlipAndMetadata() throws {
        let url = try tempDir().appendingPathComponent("t.mbtiles")
        try makeMBTiles(at: url)
        let r = try XCTUnwrap(MBTilesReader(url: url))
        XCTAssertEqual(Data([0x89, 0x50, 0x4E, 0x47]), r.tile(z: 3, x: 5, y: 2))
        XCTAssertNil(r.tile(z: 3, x: 5, y: 5)) // 未翻轉的 y 不應命中
        XCTAssertNil(r.tile(z: 4, x: 0, y: 0))
        XCTAssertEqual("測試底圖", r.name)
        XCTAssertEqual(14, r.maxZoom)
        XCTAssertTrue(r.isRasterFormat)
        let c = try XCTUnwrap(r.center)
        XCTAssertEqual(120.65, c.lon, accuracy: 1e-9)
        XCTAssertEqual(24.15, c.lat, accuracy: 1e-9)
        XCTAssertEqual(12, c.zoom)
        XCTAssertEqual(24.5, try XCTUnwrap(r.bounds).north, accuracy: 1e-9)
    }

    func testRejectsMissingFileNonSqliteAndFilesWithoutTilesTable() throws {
        let dir = try tempDir()
        XCTAssertNil(MBTilesReader(url: dir.appendingPathComponent("nope.mbtiles")))
        let junk = dir.appendingPathComponent("junk.mbtiles")
        try Data("not sqlite".utf8).write(to: junk)
        XCTAssertNil(MBTilesReader(url: junk))
        let other = dir.appendingPathComponent("other.mbtiles")
        try makeMBTiles(at: other, withTables: false)
        XCTAssertNil(MBTilesReader(url: other))
    }
}

final class DbfEncodingDetectionTests: XCTestCase {
    private func table(_ text: String, _ enc: String.Encoding) -> [UInt8] {
        DbfIo.build([DbfField(name: "N", type: "C", length: 254)], [[text]], enc)
    }

    func testBinaryHeaderDoesNotConfuseDetection() {
        // 欄位長度 254(0xFE)在檔頭內,不是合法 UTF-8;偵測不可被它誤導。
        XCTAssertEqual(.utf8, DbfIo.detectEncoding(table("台北車站", .utf8)))
        XCTAssertEqual(.utf8, DbfIo.detectEncoding(table("plain ascii", .utf8)))
    }

    func testBig5DataIsDetected() {
        XCTAssertEqual(.big5, DbfIo.detectEncoding(table("臺中市西屯區", .big5)))
    }
}

/// 控制點校正 → CSV 匯出的整合檢查:啟用校正時寫出的 X/Y 必須等於各控制點的已知座標。
final class LocalizedCsvExportTests: XCTestCase {
    func testLocalizedCsvReproducesTheKnownCoordinatesOfTheControlPoints() throws {
        let base = Twd97.fromWgs84(LatLon(121.5170, 25.0478))
        // 合成:已知座標 = 旋轉 12.5°、縮放 1.0003、平移 (+1000, +2000) 之後的 TWD97
        let rad = 12.5 * Double.pi / 180
        func known(_ p: ProjectedPoint) -> ProjectedPoint {
            let a = 1.0003 * cos(rad), b = 1.0003 * sin(rad)
            return ProjectedPoint(x: a * p.x - b * p.y + 1000, y: b * p.x + a * p.y + 2000)
        }
        let offsets: [(Double, Double)] = [(0, 0), (60, 5), (10, 70), (-40, 30)]
        let pairs = offsets.map { dx, dy -> ControlPointPair in
            let p = ProjectedPoint(x: base.x + dx, y: base.y + dy)
            return ControlPointPair(label: "K", measured: Twd97.toWgs84(p), known: known(p))
        }
        let t = try XCTUnwrap(LocalizationCalculator.solve(pairs))
        XCTAssertLessThan(t.rmsErrorM, 0.01)

        let points = pairs.enumerated().map { i, p in
            SurveyPoint(name: "P\(i)", position: p.measured, timestampMillis: 0)
        }
        let file = try tempDir().appendingPathComponent("local.csv")
        try CsvIo.write(points, to: file, precisionDigits: 3, projector: { t.apply($0) })

        let rows = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\r\n").filter { !$0.isEmpty }.dropFirst()
        XCTAssertEqual(4, rows.count)
        for (row, pair) in zip(rows, pairs) {
            let cols = row.components(separatedBy: ",")
            XCTAssertEqual(pair.known.x, try XCTUnwrap(Double(cols[2])), accuracy: 0.02)
            XCTAssertEqual(pair.known.y, try XCTUnwrap(Double(cols[3])), accuracy: 0.02)
        }
    }
}
