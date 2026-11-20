import XCTest
import CoordSys
@testable import Survey

final class StakeoutTargetTests: XCTestCase {
    private let verts = [LatLon(121.0, 25.0), LatLon(121.1, 25.0), LatLon(121.1, 25.1)]

    func testEmptyVerticesRejected() {
        XCTAssertNil(StakeoutTarget(name: "x", mode: .line, vertices: []))
    }

    func testSinglePointHasNoProgress() {
        let t = StakeoutTarget.point(name: "P1", at: LatLon(121.5, 25.0))
        XCTAssertNil(t.progress)
        XCTAssertFalse(t.canGoNext)
        XCTAssertFalse(t.canGoPrevious)
        XCTAssertEqual(LatLon(121.5, 25.0), t.current)
    }

    func testAdvanceClampsAtBothEndsWithoutWrapping() throws {
        var t = try XCTUnwrap(StakeoutTarget(name: "L", mode: .line, vertices: verts))
        XCTAssertEqual(1, t.progress?.index); XCTAssertEqual(3, t.progress?.count)
        t.advance(by: -1)
        XCTAssertEqual(verts[0], t.current)
        t.advance(by: 1); t.advance(by: 1)
        XCTAssertEqual(verts[2], t.current)
        XCTAssertFalse(t.canGoNext)
        t.advance(by: 1)
        XCTAssertEqual(verts[2], t.current)
        XCTAssertEqual(3, t.progress?.index); XCTAssertEqual(3, t.progress?.count)
        XCTAssertTrue(t.canGoPrevious)
    }

    func testInitialIndexIsClamped() throws {
        XCTAssertEqual(verts[2], try XCTUnwrap(StakeoutTarget(name: "L", mode: .line, vertices: verts, currentIndex: 99)).current)
        XCTAssertEqual(verts[0], try XCTUnwrap(StakeoutTarget(name: "L", mode: .line, vertices: verts, currentIndex: -5)).current)
    }

    func testCodableRoundTripKeepsProgress() throws {
        var t = try XCTUnwrap(StakeoutTarget(name: "面", mode: .polygon, vertices: verts))
        t.advance(by: 1)
        let back = try JSONDecoder().decode(StakeoutTarget.self, from: JSONEncoder().encode(t))
        XCTAssertEqual(t, back)
        XCTAssertEqual(verts[1], back.current)
    }
}

final class StakeoutDeviationTests: XCTestCase {
    func testOldSavedTargetWithoutNewFieldsStillDecodes() throws {
        let json = #"{"name":"P1","mode":"point","vertices":[{"lonDeg":121.5,"latDeg":25,"altM":0}],"currentIndex":0}"#
        let t = try JSONDecoder().decode(StakeoutTarget.self, from: Data(json.utf8))
        XCTAssertNil(t.pointID)
        XCTAssertNil(t.designHeightM)
    }

    func testCutFillIsDesignMinusGround() {
        // 天線 12.000 m、桿高 1.800 m → 地面 10.200 m;設計 10.500 m → 填 0.300 m
        XCTAssertEqual(0.3, try XCTUnwrap(StakeOutCalculator.cutFill(antennaAltM: 12.0, poleHeightM: 1.8, designHeightM: 10.5)), accuracy: 1e-9)
        XCTAssertEqual(-0.2, try XCTUnwrap(StakeOutCalculator.cutFill(antennaAltM: 12.0, poleHeightM: 1.8, designHeightM: 10.0)), accuracy: 1e-9)
        XCTAssertNil(StakeOutCalculator.cutFill(antennaAltM: 12.0, poleHeightM: 1.8, designHeightM: nil))
    }

    func testDeviationIsMeasuredMinusDesign() throws {
        let design = LatLon(lonDeg: 121.5, latDeg: 25.0, altM: 0)
        let p97 = Twd97.fromWgs84(design)
        // 實測點在設計點東 0.030 m、北 -0.040 m
        let measured = Twd97.toWgs84(ProjectedPoint(x: p97.x + 0.03, y: p97.y - 0.04, z: 11.0))
        let target = StakeoutTarget.point(name: "P7", at: design, designHeightM: 9.0)
        let d = StakeOutCalculator.deviation(measured: measured, poleHeightM: 2.0, target: target)
        XCTAssertEqual("P7", d.targetName)
        XCTAssertEqual(0.03, d.eastM, accuracy: 1e-3)
        XCTAssertEqual(-0.04, d.northM, accuracy: 1e-3)
        XCTAssertEqual(0.05, d.horizontalM, accuracy: 1e-3)
        XCTAssertEqual(0.0, try XCTUnwrap(d.cutFillM), accuracy: 1e-6)
    }

    func testDeviationNamesTheVertexForLines() throws {
        var t = try XCTUnwrap(StakeoutTarget(name: "道路中線", mode: .line, vertices: [LatLon(121.0, 25.0), LatLon(121.001, 25.0)]))
        t.advance(by: 1)
        XCTAssertEqual("道路中線 #2", StakeOutCalculator.deviation(measured: LatLon(121.001, 25.0), poleHeightM: 0, target: t).targetName)
    }
}

final class BullseyeGeometryTests: XCTestCase {
    func testScaleSelectionByDistance() {
        XCTAssertNil(BullseyeGeometry.scale(forDistanceM: 10.01))
        XCTAssertEqual(10, BullseyeGeometry.scale(forDistanceM: 10)?.outerRangeM)
        XCTAssertEqual([2.5, 5, 7.5, 10], BullseyeGeometry.scale(forDistanceM: 7)?.ringsM)
        XCTAssertEqual(10, BullseyeGeometry.scale(forDistanceM: 5.01)?.outerRangeM)
        XCTAssertEqual(5, BullseyeGeometry.scale(forDistanceM: 5)?.outerRangeM)
        XCTAssertEqual([1, 3, 5], BullseyeGeometry.scale(forDistanceM: 2)?.ringsM)
        XCTAssertEqual(1, BullseyeGeometry.scale(forDistanceM: 1)?.outerRangeM)
        XCTAssertEqual([0.25, 0.5, 0.75, 1.0], BullseyeGeometry.scale(forDistanceM: 0.3)?.ringsM)
    }

    func testNorthUpTargetDueNorthIsAtTop() throws {
        let s = try XCTUnwrap(BullseyeGeometry.scale(forDistanceM: 5))
        let p = BullseyeGeometry.targetPosition(eastM: 0, northM: 2.5, scale: s, headingDeg: nil)
        XCTAssertEqual(0, p.x, accuracy: 1e-9)
        XCTAssertEqual(-0.5, p.y, accuracy: 1e-9) // 5 m 檔:2.5 m = 半徑一半,y 向上為負
    }

    func testNorthUpTargetDueEastIsAtRight() throws {
        let s = try XCTUnwrap(BullseyeGeometry.scale(forDistanceM: 5))
        let p = BullseyeGeometry.targetPosition(eastM: 5, northM: 0, scale: s, headingDeg: nil)
        XCTAssertEqual(1, p.x, accuracy: 1e-9)
        XCTAssertEqual(0, p.y, accuracy: 1e-9)
    }

    func testHeadingUpRotatesTheView() throws {
        let s = try XCTUnwrap(BullseyeGeometry.scale(forDistanceM: 5))
        // 面向東(heading 90),目標在正東 → 在前方(正上方)。
        let ahead = BullseyeGeometry.targetPosition(eastM: 2.5, northM: 0, scale: s, headingDeg: 90)
        XCTAssertEqual(0, ahead.x, accuracy: 1e-9)
        XCTAssertEqual(-0.5, ahead.y, accuracy: 1e-9)
        // 面向東,目標在正北 → 在左方。
        let left = BullseyeGeometry.targetPosition(eastM: 0, northM: 2.5, scale: s, headingDeg: 90)
        XCTAssertEqual(-0.5, left.x, accuracy: 1e-9)
        XCTAssertEqual(0, left.y, accuracy: 1e-9)
    }

    func testTargetBeyondTheDiscIsClampedToTheEdge() throws {
        let s = try XCTUnwrap(BullseyeGeometry.scale(forDistanceM: 1))
        let p = BullseyeGeometry.targetPosition(eastM: 30, northM: 40, scale: s, headingDeg: nil)
        XCTAssertEqual(1, hypot(p.x, p.y), accuracy: 1e-9)
        XCTAssertEqual(0.6, p.x, accuracy: 1e-9)
    }

    func testTargetOnTopOfUserIsAtCenter() throws {
        let s = try XCTUnwrap(BullseyeGeometry.scale(forDistanceM: 0))
        let p = BullseyeGeometry.targetPosition(eastM: 0, northM: 0, scale: s, headingDeg: 123)
        XCTAssertEqual(0, p.x, accuracy: 1e-9)
        XCTAssertEqual(0, p.y, accuracy: 1e-9)
    }

    func testBeepInterval() {
        XCTAssertNil(BullseyeGeometry.beepIntervalMs(distanceM: 1.01))
        XCTAssertEqual(900, BullseyeGeometry.beepIntervalMs(distanceM: 1.0))
        XCTAssertEqual(450, BullseyeGeometry.beepIntervalMs(distanceM: 0.5))
        XCTAssertEqual(60, BullseyeGeometry.beepIntervalMs(distanceM: 0.01))
    }

    func testRingLabels() {
        XCTAssertEqual("25", BullseyeGeometry.ringLabel(0.25))
        XCTAssertEqual("75", BullseyeGeometry.ringLabel(0.75))
        XCTAssertEqual("1", BullseyeGeometry.ringLabel(1.0))
        XCTAssertEqual("2.5", BullseyeGeometry.ringLabel(2.5))
        XCTAssertEqual("10", BullseyeGeometry.ringLabel(10))
    }
}
