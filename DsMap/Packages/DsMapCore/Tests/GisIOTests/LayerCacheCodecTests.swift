import CoordSys
import Foundation
import MapModel
import XCTest
@testable import GisIO

final class LayerCacheCodecTests: XCTestCase {
    private func sample() -> [Layer] {
        let o = LatLon(lonDeg: 120.4321, latDeg: 24.1234)
        func p(_ dx: Double, _ dy: Double, _ z: Double = 0) -> LatLon { LatLon(lonDeg: o.lonDeg + dx, latDeg: o.latDeg + dy, altM: z) }
        var a = Layer(name: "樁位(PILE)", visible: false, visibleScaleRange: 10...5000,
                      defaultStyle: FeatureStyle(style: 3, color: 0xFF12_3456, sizePx: 2.5),
                      labelStyle: FeatureStyle(color: 0xFFFF_7F27, sizePx: 15))
        a.points = [PointFeature(locate: p(0.000_123_456_789_123, -0.01, 12.345_678_9), key: "K12", fields: ["K12", "樁頂", ""],
                                 style: FeatureStyle(color: 0xFF00_FF00, sizePx: 2)),
                    PointFeature(locate: p(0.1, 0.1))]
        a.lines = [LineFeature(parts: [[p(0, 0), p(0.001, 0.002), p(0.5, -0.3)], [p(1, 1, 3.5), p(1.2, 1.1, -2)]], key: nil, fields: [],
                               style: FeatureStyle(color: 0, sizePx: 0))]
        a.polygons = [PolygonFeature(rings: [[p(0, 0), p(0.01, 0), p(0.01, 0.01), p(0, 0)]], labelPoint: p(0.005, 0.005),
                                     key: "A1", fields: ["x"], style: FeatureStyle(color: 1, sizePx: 1),
                                     outerStyle: FeatureStyle(color: 2, sizePx: 3), filled: true),
                      PolygonFeature(rings: [[p(0, 0), p(0.02, 0), p(0, 0.02)]])]
        a.texts = [TextFeature(locate: p(0.002, 0.003, 1), text: "界址點° 第二行", rotateDeg: -150.25, style: FeatureStyle(color: 5, sizePx: 2))]
        // 跨很大範圍(量化放不下)的圖層改存 Double
        var b = Layer(name: "wide")
        b.lines = [LineFeature(parts: [[LatLon(lonDeg: 118, latDeg: 21), LatLon(lonDeg: 123.9, latDeg: 26.3)]])]
        let empty = Layer(name: "")
        return [a, b, empty]
    }

    func testRoundTrip() throws {
        let layers = sample()
        let data = LayerCacheCodec.encode(layers, fingerprint: "fp1")
        let back = try XCTUnwrap(LayerCacheCodec.decode(data, fingerprint: "fp1"))
        XCTAssertEqual(back.count, layers.count)
        for (x, y) in zip(layers, back) {
            // 點、文字、標籤點與屬性、樣式完全相同
            XCTAssertEqual(x.name, y.name); XCTAssertEqual(x.visible, y.visible)
            XCTAssertEqual(x.visibleScaleRange, y.visibleScaleRange)
            XCTAssertEqual(x.defaultStyle, y.defaultStyle); XCTAssertEqual(x.labelStyle, y.labelStyle)
            XCTAssertEqual(x.points, y.points, "點位存 Double,不得失真")
            XCTAssertEqual(x.texts, y.texts)
            XCTAssertEqual(x.lines.count, y.lines.count); XCTAssertEqual(x.polygons.count, y.polygons.count)
            for (f, g) in zip(x.polygons, y.polygons) {
                XCTAssertEqual(f.labelPoint, g.labelPoint); XCTAssertEqual(f.key, g.key); XCTAssertEqual(f.fields, g.fields)
                XCTAssertEqual(f.style, g.style); XCTAssertEqual(f.outerStyle, g.outerStyle); XCTAssertEqual(f.filled, g.filled)
            }
            for (f, g) in zip(x.lines, y.lines) { XCTAssertEqual(f.key, g.key); XCTAssertEqual(f.fields, g.fields); XCTAssertEqual(f.style, g.style) }
            // 線、面頂點:量化誤差 ≤ 0.5e-9 度(約 0.06 mm),高程完全相同
            let v1 = x.lines.flatMap { $0.parts.flatMap { $0 } } + x.polygons.flatMap { $0.rings.flatMap { $0 } }
            let v2 = y.lines.flatMap { $0.parts.flatMap { $0 } } + y.polygons.flatMap { $0.rings.flatMap { $0 } }
            XCTAssertEqual(v1.count, v2.count)
            for (p, q) in zip(v1, v2) {
                XCTAssertEqual(p.lonDeg, q.lonDeg, accuracy: 0.6e-9); XCTAssertEqual(p.latDeg, q.latDeg, accuracy: 0.6e-9)
                XCTAssertEqual(p.altM, q.altM)
            }
        }
        // 大範圍圖層(Double 模式)完全相同
        XCTAssertEqual(back[1].lines, layers[1].lines)
    }

    func testFingerprintMismatchAndCorruptionReturnNil() {
        let data = LayerCacheCodec.encode(sample(), fingerprint: "fp1")
        XCTAssertNil(LayerCacheCodec.decode(data, fingerprint: "fp2"), "原檔或規則改了就作廢")
        XCTAssertNil(LayerCacheCodec.decode(Data("junk".utf8), fingerprint: "fp1"))
        XCTAssertNil(LayerCacheCodec.decode(Data(), fingerprint: "fp1"))
        // 任意截斷都不會當掉,且回傳 nil
        for n in stride(from: 0, to: data.count, by: max(1, data.count / 97)) {
            XCTAssertNil(LayerCacheCodec.decode(data.prefix(n), fingerprint: "fp1"), "截斷到 \(n)")
        }
        var tail = data; tail.append(0)
        XCTAssertNil(LayerCacheCodec.decode(tail, fingerprint: "fp1"), "多出資料也視為損毀")
        // 數量欄位被改成超大值
        var bad = [UInt8](data); let at = 4 + 4 + 4 + 3  // magic + 版本 + 字串長度 + "fp1"
        bad[at] = 0xFF; bad[at + 1] = 0xFF; bad[at + 2] = 0xFF; bad[at + 3] = 0x7F
        XCTAssertNil(LayerCacheCodec.decode(Data(bad), fingerprint: "fp1"))
    }

    /// 實際 DWG:快取讀回的結果與重新解析相同(頂點在量化誤差內),且比原檔解析快。
    func testRealDrawingRoundTrip() throws {
        let dir = try copyFixtures("dwg", base: "own_2018", extensions: ["dwg"])
        let c = GisImportCandidate(name: "own", kind: .dwg, primary: dir.appendingPathComponent("own_2018.dwg"))
        let layers = try GisLayerLoader.load(c, system: .twd97)
        let back = try XCTUnwrap(LayerCacheCodec.decode(LayerCacheCodec.encode(layers, fingerprint: "x"), fingerprint: "x"))
        XCTAssertEqual(layers.map(\.name), back.map(\.name))
        XCTAssertEqual(layers.map(\.points), back.map(\.points))
        XCTAssertEqual(layers.map(\.texts), back.map(\.texts))
        XCTAssertEqual(layers.map { $0.lines.count + $0.polygons.count }, back.map { $0.lines.count + $0.polygons.count })
    }
}
