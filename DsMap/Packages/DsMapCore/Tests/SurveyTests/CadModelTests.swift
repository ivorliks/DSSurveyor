import CoordSys
import XCTest
@testable import Survey

final class CadModelTests: XCTestCase {
    private let library = [
        SurveyCodeDefinition(code: "WALL", kind: .line, layer: "建物"),
        SurveyCodeDefinition(code: "MH", kind: .point, layer: " 人孔 "),
    ]

    func testLayerForCodeUsesLibraryThenLidarThenDefault() {
        XCTAssertEqual(CadLayers.layer(forCode: "wall", library: library, isLidar: true), "建物")
        XCTAssertEqual(CadLayers.layer(forCode: "MH", library: library, isLidar: false), "人孔")
        XCTAssertEqual(CadLayers.layer(forCode: "未定義", library: library, isLidar: true), CadLayers.lidarName)
        XCTAssertEqual(CadLayers.layer(forCode: "", library: library, isLidar: false), CadLayers.defaultName)
    }

    func testLayerLookupIsCaseInsensitiveAndBlankIsDefault() {
        let layers = CadLayers.defaults(now: 0)
        XCTAssertEqual(CadLayers.index(of: "lidar", in: layers), 1)
        XCTAssertEqual(CadLayers.index(of: "  ", in: layers), 0)
        XCTAssertNil(CadLayers.index(of: "建物", in: layers))
    }

    func testOldPointJsonDecodesWithDefaultLayer() throws {
        let json = #"{"id":"6F1E0000-0000-4000-8000-000000000001","name":"P1","position":{"lonDeg":120.6,"latDeg":24.1,"altM":80},"timestampMillis":1,"satelliteCount":0,"accuracyM":0,"antennaHeightM":2,"fixQuality":4,"code":""}"#
        let p = try JSONDecoder().decode(SurveyPoint.self, from: Data(json.utf8))
        XCTAssertNil(p.layer)
        XCTAssertNil(p.updatedAtMillis)
        XCTAssertEqual(p.layerName, CadLayers.defaultName)
    }

    func testFeatureVerticesFollowPoints() {
        let a = SurveyPoint(name: "A", position: LatLon(lonDeg: 120, latDeg: 24, altM: 12), timestampMillis: 0, antennaHeightM: 2)
        let feature = CadFeature(kind: .line, name: "L1", vertices: [
            CadVertex(pointID: a.id, position: LatLon(lonDeg: 0, latDeg: 0)),
            CadVertex(position: LatLon(lonDeg: 121, latDeg: 25)),
            CadVertex(pointID: UUID(), position: LatLon(lonDeg: 122, latDeg: 26)),
        ], createdAtMillis: 5)
        let positions = feature.resolvedPositions(points: [a.id: a])
        XCTAssertEqual(positions[0].altM, 10, accuracy: 1e-9)  // 地面點:扣掉儀器高
        XCTAssertEqual(positions[1].lonDeg, 121)
        XCTAssertEqual(positions[2].lonDeg, 122)  // 點已刪除:用建立時的座標
        XCTAssertEqual(feature.updatedAtMillis, 5)
    }
}
