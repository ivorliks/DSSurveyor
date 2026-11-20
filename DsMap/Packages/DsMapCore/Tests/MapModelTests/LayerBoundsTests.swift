import XCTest
import CoordSys
@testable import MapModel

final class LayerBoundsTests: XCTestCase {
    func testEmptyLayerHasNoBounds() {
        XCTAssertNil(Layer(name: "empty").bounds())
    }

    func testBoundsCoversPointsLinesAndPolygons() throws {
        let layer = Layer(
            name: "test",
            points: [PointFeature(locate: LatLon(121.0, 24.0))],
            lines: [LineFeature(parts: [[LatLon(122.0, 25.0), LatLon(121.5, 23.5)]])],
            polygons: [PolygonFeature(rings: [[LatLon(120.5, 24.5), LatLon(121.2, 24.2), LatLon(120.8, 25.5)]])]
        )
        let b = try XCTUnwrap(layer.bounds())
        XCTAssertEqual(120.5, b.minLon, accuracy: 1e-9)
        XCTAssertEqual(23.5, b.minLat, accuracy: 1e-9)
        XCTAssertEqual(122.0, b.maxLon, accuracy: 1e-9)
        XCTAssertEqual(25.5, b.maxLat, accuracy: 1e-9)
    }
}
