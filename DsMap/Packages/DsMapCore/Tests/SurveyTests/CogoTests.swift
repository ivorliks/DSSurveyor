import XCTest
import CoordSys
@testable import Survey

final class AngleFormatTests: XCTestCase {
    func testPlainDecimalDegrees() {
        XCTAssertEqual(125.5, try XCTUnwrap(AngleFormat.parse("125.5")), accuracy: 1e-9)
        XCTAssertEqual(-30.25, try XCTUnwrap(AngleFormat.parse("-30.25")), accuracy: 1e-9)
    }
    func testDegreesMinutes() {
        XCTAssertEqual(125.5, try XCTUnwrap(AngleFormat.parse("125 30")), accuracy: 1e-9)
    }
    func testDegreesMinutesSeconds() {
        XCTAssertEqual(125.505556, try XCTUnwrap(AngleFormat.parse("125 30 20")), accuracy: 1e-5)
    }
    func testNegativeDegreesKeepsSign() {
        XCTAssertEqual(-125.505556, try XCTUnwrap(AngleFormat.parse("-125 30 20")), accuracy: 1e-5)
    }
    func testInvalidInputReturnsNil() {
        XCTAssertNil(AngleFormat.parse(""))
        XCTAssertNil(AngleFormat.parse("abc"))
        XCTAssertNil(AngleFormat.parse("125 -30 20"))
        XCTAssertNil(AngleFormat.parse("1 2 3 4"))
    }
}

final class CogoRadiationTests: XCTestCase {
    func testBacksightDueNorthAngle90TargetDueEast() {
        let target = CogoRadiationCalculator.calculate(station: testOrigin, backsight: offsetMeters(0, 100), observedAngleDeg: 90, distanceM: 50)
        let s = Twd97.fromWgs84(testOrigin), t = Twd97.fromWgs84(target)
        XCTAssertEqual(50, t.x - s.x, accuracy: 0.01)
        XCTAssertEqual(0, t.y - s.y, accuracy: 0.01)
    }
    func testZeroAnglePointsAtBacksight() {
        let target = CogoRadiationCalculator.calculate(station: testOrigin, backsight: offsetMeters(30, 40), observedAngleDeg: 0, distanceM: 25)
        let s = Twd97.fromWgs84(testOrigin), t = Twd97.fromWgs84(target)
        XCTAssertEqual(15, t.x - s.x, accuracy: 0.01)
        XCTAssertEqual(20, t.y - s.y, accuracy: 0.01)
    }
}

final class CogoIntersectionTests: XCTestCase {
    func testDistanceDistanceReturnsTwoSymmetricCandidates() {
        let p2 = offsetMeters(100, 0)
        let d = (50.0 * 50.0 + 30.0 * 30.0).squareRoot()
        let results = CogoIntersectionCalculator.byDistances(testOrigin, p2, d, d)
        XCTAssertEqual(2, results.count)
        let base = Twd97.fromWgs84(testOrigin)
        let c = results.map { Twd97.fromWgs84($0) }
        let ys = c.map { $0.y - base.y }.sorted(by: >)
        XCTAssertEqual(30, ys[0], accuracy: 0.05)
        XCTAssertEqual(-30, ys[1], accuracy: 0.05)
        c.forEach { XCTAssertEqual(50, $0.x - base.x, accuracy: 0.05) }
    }
    func testDistanceViolatingTriangleInequalityIsEmpty() {
        XCTAssertTrue(CogoIntersectionCalculator.byDistances(testOrigin, offsetMeters(100, 0), 10, 10).isEmpty)
    }
    func testAngleAngleZeroOr180ReturnsNil() {
        let p2 = offsetMeters(100, 0)
        XCTAssertNil(CogoIntersectionCalculator.byAngles(testOrigin, p2, 0, 45))
        XCTAssertNil(CogoIntersectionCalculator.byAngles(testOrigin, p2, 180, 45))
    }
    func testAngleAngleContradictoryRangeReturnsNil() {
        XCTAssertNil(CogoIntersectionCalculator.byAngles(testOrigin, offsetMeters(100, 0), 30, 200))
    }
    func testAngleAngleValidCaseReturnsPoint() {
        XCTAssertNotNil(CogoIntersectionCalculator.byAngles(testOrigin, offsetMeters(100, 0), 60, 250))
    }
}

final class CogoLineSubdivisionTests: XCTestCase {
    func testByCountDividesLineIntoEqualParts() {
        let pts = CogoLineSubdivisionCalculator.byCount(testOrigin, offsetMeters(90, 0), count: 3)
        XCTAssertEqual(2, pts.count)
        let base = Twd97.fromWgs84(testOrigin)
        let xs = pts.map { Twd97.fromWgs84($0).x - base.x }
        XCTAssertEqual(30, xs[0], accuracy: 0.01)
        XCTAssertEqual(60, xs[1], accuracy: 0.01)
    }
    func testByCountLessThanTwoIsEmpty() {
        XCTAssertTrue(CogoLineSubdivisionCalculator.byCount(testOrigin, offsetMeters(10, 0), count: 1).isEmpty)
    }
    func testByIntervalStepsAlongLine() {
        let pts = CogoLineSubdivisionCalculator.byInterval(testOrigin, offsetMeters(45, 0), intervalM: 10)
        XCTAssertEqual(4, pts.count)
        let base = Twd97.fromWgs84(testOrigin)
        XCTAssertEqual([10, 20, 30, 40], pts.map { (Twd97.fromWgs84($0).x - base.x).rounded() })
    }
}

final class CogoFreeStationTests: XCTestCase {
    private func observe(station: ProjectedPoint, orientationDeg: Double, known: ProjectedPoint) -> FreeStationObservation {
        let dx = known.x - station.x, dy = known.y - station.y
        var bearing = atan2(dx, dy) * 180 / .pi
        if bearing < 0 { bearing += 360 }
        let hz = ((bearing - orientationDeg).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        return FreeStationObservation(knownPoint: Twd97.toWgs84(known), horizontalAngleDeg: hz, verticalAngleDeg: 0, slopeDistanceM: hypot(dx, dy))
    }

    func testTwoObservationsRecoverExactStationAndOrientation() throws {
        let base = Twd97.fromWgs84(testOrigin)
        let station = ProjectedPoint(x: base.x + 20, y: base.y + 10)
        let obs = [
            observe(station: station, orientationDeg: 37, known: ProjectedPoint(x: base.x + 100, y: base.y)),
            observe(station: station, orientationDeg: 37, known: ProjectedPoint(x: base.x, y: base.y + 100)),
        ]
        let r = try XCTUnwrap(CogoFreeStationCalculator.solve(obs))
        let solved = Twd97.fromWgs84(r.stationPosition)
        XCTAssertEqual(station.x, solved.x, accuracy: 0.01)
        XCTAssertEqual(station.y, solved.y, accuracy: 0.01)
        XCTAssertEqual(37, r.orientationDeg, accuracy: 0.01)
        XCTAssertLessThan(r.rmsErrorM, 0.01)
        XCTAssertEqual(2, r.pointCount)
    }

    func testThirdConsistentObservationKeepsRmsNearZero() throws {
        let base = Twd97.fromWgs84(testOrigin)
        let station = ProjectedPoint(x: base.x - 15, y: base.y + 40)
        let obs = [
            ProjectedPoint(x: base.x + 100, y: base.y),
            ProjectedPoint(x: base.x, y: base.y + 120),
            ProjectedPoint(x: base.x + 80, y: base.y + 90),
        ].map { observe(station: station, orientationDeg: 200, known: $0) }
        let r = try XCTUnwrap(CogoFreeStationCalculator.solve(obs))
        XCTAssertLessThan(r.rmsErrorM, 0.01)
        XCTAssertEqual(3, r.pointCount)
    }

    func testOutlierRaisesRms() throws {
        let base = Twd97.fromWgs84(testOrigin)
        let station = ProjectedPoint(x: base.x, y: base.y)
        var obs = [
            ProjectedPoint(x: base.x + 100, y: base.y),
            ProjectedPoint(x: base.x, y: base.y + 100),
            ProjectedPoint(x: base.x + 80, y: base.y + 60),
        ].map { observe(station: station, orientationDeg: 10, known: $0) }
        XCTAssertLessThan(try XCTUnwrap(CogoFreeStationCalculator.solve(obs)).rmsErrorM, 0.01)
        obs[2].slopeDistanceM += 5
        XCTAssertGreaterThan(try XCTUnwrap(CogoFreeStationCalculator.solve(obs)).rmsErrorM, 0.5)
    }

    func testFewerThanTwoObservationsReturnsNil() {
        XCTAssertNil(CogoFreeStationCalculator.solve([FreeStationObservation(knownPoint: testOrigin, horizontalAngleDeg: 0, slopeDistanceM: 10)]))
    }
}
