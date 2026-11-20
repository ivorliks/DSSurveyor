import XCTest
import CoordSys
import Gnss
@testable import Survey

final class LocalizationCalculatorTests: XCTestCase {
    private func forward(_ p: ProjectedPoint, scale: Double, rotationDeg: Double, tx: Double, ty: Double) -> ProjectedPoint {
        let rad = rotationDeg * .pi / 180
        let a = scale * cos(rad), b = scale * sin(rad)
        return ProjectedPoint(x: a * p.x - b * p.y + tx, y: b * p.x + a * p.y + ty)
    }

    func testNoPairsReturnsNil() {
        XCTAssertNil(LocalizationCalculator.solve([]))
    }

    func testOnePointLocalizationIsPureTranslation() throws {
        let known = ProjectedPoint(x: 1000.0, y: 2000.0)
        let pair = ControlPointPair(label: "A", measured: testOrigin, known: known)
        let t = try XCTUnwrap(LocalizationCalculator.solve([pair]))
        XCTAssertTrue(t.isOnePoint)
        XCTAssertEqual(1, t.scale)
        XCTAssertEqual(0, t.rotationDeg)
        XCTAssertFalse(t.isSuspicious)
        let p = t.apply(testOrigin)
        XCTAssertEqual(known.x, p.x, accuracy: 1e-6)
        XCTAssertEqual(known.y, p.y, accuracy: 1e-6)
        // 另一點保持與 TWD97 相同的相對位置(東 10 m)
        let east = Twd97.toWgs84(ProjectedPoint(x: Twd97.fromWgs84(testOrigin).x + 10, y: Twd97.fromWgs84(testOrigin).y))
        XCTAssertEqual(known.x + 10, t.apply(east).x, accuracy: 1e-3)
    }

    func testConsistentControlPointsAreNotSuspicious() throws {
        let base = Twd97.fromWgs84(testOrigin)
        let k1 = ControlPointPair(label: "K1", measured: offsetMeters(0, 0), known: ProjectedPoint(x: base.x + 1000, y: base.y + 2000))
        let k2 = ControlPointPair(label: "K2", measured: offsetMeters(50, 0), known: ProjectedPoint(x: base.x + 1050, y: base.y + 2000))
        let t = try XCTUnwrap(LocalizationCalculator.solve([k1, k2]))
        XCTAssertFalse(t.hasScaleAnomaly)
        XCTAssertFalse(t.hasLargeResidual, "2 點殘差必為 0,不能當成殘差異常")
        XCTAssertFalse(t.isSuspicious)
    }

    func testKnownCoordinatesThatDoNotMatchTheMeasuredSpacingAreSuspicious() throws {
        let base = Twd97.fromWgs84(testOrigin)
        // 實測相距 50 m,已知座標卻相距 ~164 m(縮放約 3.28)→ 不是同一批點
        let k1 = ControlPointPair(label: "K1", measured: offsetMeters(0, 0), known: ProjectedPoint(x: base.x, y: base.y))
        let k2 = ControlPointPair(label: "K2", measured: offsetMeters(50, 0), known: ProjectedPoint(x: base.x + 164, y: base.y))
        let t = try XCTUnwrap(LocalizationCalculator.solve([k1, k2]))
        XCTAssertTrue(t.hasScaleAnomaly)
        XCTAssertTrue(t.isSuspicious)
    }

    func testLargeResidualWithThreeOrMorePointsIsSuspicious() throws {
        let base = Twd97.fromWgs84(testOrigin)
        let pts: [(Double, Double)] = [(0, 0), (60, 0), (0, 60), (60, 60)]
        var pairs = pts.enumerated().map { i, p in
            ControlPointPair(label: "K\(i)", measured: offsetMeters(p.0, p.1), known: ProjectedPoint(x: base.x + p.0, y: base.y + p.1))
        }
        XCTAssertFalse(try XCTUnwrap(LocalizationCalculator.solve(pairs)).hasLargeResidual)
        pairs[3].known = ProjectedPoint(x: base.x + 60.5, y: base.y + 60.5)   // 一個控制點錯 ~0.7 m
        let t = try XCTUnwrap(LocalizationCalculator.solve(pairs))
        XCTAssertTrue(t.hasLargeResidual)
        XCTAssertTrue(t.isSuspicious)
    }

    func testPureTranslationTwoPoints() throws {
        let base = Twd97.fromWgs84(testOrigin)
        let k1 = ControlPointPair(label: "K1", measured: offsetMeters(0, 0), known: ProjectedPoint(x: base.x + 1000, y: base.y + 2000))
        let k2 = ControlPointPair(label: "K2", measured: offsetMeters(50, 0), known: ProjectedPoint(x: base.x + 1050, y: base.y + 2000))
        let t = try XCTUnwrap(LocalizationCalculator.solve([k1, k2]))
        XCTAssertEqual(1.0, t.scale, accuracy: 1e-3)
        XCTAssertEqual(0.0, t.rotationDeg, accuracy: 0.02)
        XCTAssertLessThan(t.rmsErrorM, 0.01)
        XCTAssertLessThan(LocalizationCalculator.residual(t, k1), 0.01)
        XCTAssertLessThan(LocalizationCalculator.residual(t, k2), 0.01)
    }

    func testKnownScaleRotationTranslationRecovered() throws {
        let base = Twd97.fromWgs84(testOrigin)
        let pairs = [(0.0, 0.0), (80.0, 0.0), (0.0, 60.0)].map { (dx, dy) -> ControlPointPair in
            let m = ProjectedPoint(x: base.x + dx, y: base.y + dy)
            return ControlPointPair(label: "K", measured: Twd97.toWgs84(m),
                                    known: forward(m, scale: 1.0002, rotationDeg: 3.5, tx: 500_000, ty: 2_600_000))
        }
        let t = try XCTUnwrap(LocalizationCalculator.solve(pairs))
        XCTAssertEqual(1.0002, t.scale, accuracy: 1e-3)
        XCTAssertEqual(3.5, t.rotationDeg, accuracy: 0.02)
        XCTAssertLessThan(t.rmsErrorM, 0.01)
        pairs.forEach { XCTAssertLessThan(LocalizationCalculator.residual(t, $0), 0.01) }
        XCTAssertEqual(3, t.pointCount)
    }

    func testOutlierRaisesRmsAndOwnResidual() throws {
        let base = Twd97.fromWgs84(testOrigin)
        let good = [(0.0, 0.0), (100.0, 0.0), (0.0, 100.0)].map { (dx, dy) -> ControlPointPair in
            let m = ProjectedPoint(x: base.x + dx, y: base.y + dy)
            return ControlPointPair(label: "G", measured: Twd97.toWgs84(m), known: ProjectedPoint(x: m.x, y: m.y))
        }
        let o = ProjectedPoint(x: base.x + 50, y: base.y + 50)
        let outlier = ControlPointPair(label: "BAD", measured: Twd97.toWgs84(o), known: ProjectedPoint(x: o.x + 5, y: o.y + 5))
        let t = try XCTUnwrap(LocalizationCalculator.solve(good + [outlier]))
        XCTAssertGreaterThan(t.rmsErrorM, 0.5)
        XCTAssertGreaterThan(LocalizationCalculator.residual(t, outlier), LocalizationCalculator.residual(t, good[0]))
    }
}

final class MeasureCalculatorTests: XCTestCase {
    func testLineDistanceFewerThanTwoPointsIsZero() {
        XCTAssertEqual(0, MeasureCalculator.lineDistanceM([testOrigin]), accuracy: 1e-9)
        XCTAssertEqual(0, MeasureCalculator.lineDistanceM([]), accuracy: 1e-9)
    }
    func testLineDistanceSumsSegments() {
        XCTAssertEqual(70, MeasureCalculator.lineDistanceM([testOrigin, offsetMeters(30, 0), offsetMeters(30, 40)]), accuracy: 0.05)
    }
    func testLineDistanceCollinear() {
        XCTAssertEqual(120, MeasureCalculator.lineDistanceM([testOrigin, offsetMeters(0, 50), offsetMeters(0, 120)]), accuracy: 0.05)
    }
    func testPolygonAreaFewerThanThreePointsIsZero() {
        XCTAssertEqual(0, MeasureCalculator.polygonAreaM2([testOrigin, offsetMeters(10, 0)]), accuracy: 1e-9)
    }
    func testPolygonAreaOfSquare() {
        XCTAssertEqual(400, MeasureCalculator.polygonAreaM2([testOrigin, offsetMeters(20, 0), offsetMeters(20, 20), offsetMeters(0, 20)]), accuracy: 0.5)
    }
    func testPolygonAreaTriangleNoRepeatedFirstPoint() {
        XCTAssertEqual(50, MeasureCalculator.polygonAreaM2([testOrigin, offsetMeters(10, 0), offsetMeters(0, 10)]), accuracy: 0.5)
    }
    func testPolygonAreaIndependentOfWinding() {
        let a = [testOrigin, offsetMeters(20, 0), offsetMeters(20, 20), offsetMeters(0, 20)]
        XCTAssertEqual(MeasureCalculator.polygonAreaM2(a), MeasureCalculator.polygonAreaM2(a.reversed()), accuracy: 0.05)
    }
}

final class PointAveragerTests: XCTestCase {
    private func fix(_ lon: Double, _ lat: Double, ts: Int64 = 0) -> GnssFix {
        GnssFix(position: LatLon(lon, lat, 20), fixQuality: 4, satelliteCount: 12, hdop: 0.8, timestampMillis: ts)
    }

    func testKeepsGeoidAndPrecisionFromWindow() throws {
        let a = PointAverager(sampleCount: 2, toleranceM: 0.03)
        var f1 = fix(121.5170, 25.0478, ts: 1000); f1.geoidSeparationM = 20; f1.horizontalErrorM = 0.01; f1.differentialAgeSec = 1
        var f2 = fix(121.5170, 25.0478, ts: 2000); f2.geoidSeparationM = 22; f2.horizontalErrorM = 0.03; f2.differentialAgeSec = 2
        _ = a.offer(f1)
        guard case .converged(let avg, _, _) = a.offer(f2) else { return XCTFail("應收斂") }
        XCTAssertEqual(21, avg.geoidSeparationM, accuracy: 1e-9)
        XCTAssertEqual(0.02, try XCTUnwrap(avg.horizontalErrorM), accuracy: 1e-9)
        XCTAssertEqual(2, avg.differentialAgeSec, "其餘欄位沿用最新一筆")
    }

    func testRestartsWindowAfterTimeGapOrReset() {
        let a = PointAverager(sampleCount: 3, toleranceM: 0.03)
        _ = a.offer(fix(121.5170, 25.0478, ts: 1000))
        _ = a.offer(fix(121.5170, 25.0478, ts: 2000))
        XCTAssertEqual(.collecting(samplesSoFar: 1), a.offer(fix(121.5170, 25.0478, ts: 9000)), "隔 7 秒重新收集")
        a.reset()
        XCTAssertEqual(.collecting(samplesSoFar: 1), a.offer(fix(121.5170, 25.0478, ts: 10000)))
    }

    func testStaysCollectingUntilWindowFills() {
        let a = PointAverager(sampleCount: 3, toleranceM: 0.03)
        XCTAssertEqual(.collecting(samplesSoFar: 1), a.offer(fix(121.5170, 25.0478)))
        XCTAssertEqual(.collecting(samplesSoFar: 2), a.offer(fix(121.5170, 25.0478)))
    }

    func testConvergesOnConsistentSamples() throws {
        let a = PointAverager(sampleCount: 3, toleranceM: 0.03)
        _ = a.offer(fix(121.517, 25.0478, ts: 1))
        _ = a.offer(fix(121.517, 25.0478, ts: 2))
        guard case .converged(let f, let n, let dev) = a.offer(fix(121.517, 25.0478, ts: 3)) else { return XCTFail("expected converged") }
        XCTAssertEqual(3, n)
        XCTAssertLessThan(dev, 1e-6)
        XCTAssertEqual(121.517, f.position.lonDeg, accuracy: 1e-6)
        XCTAssertEqual(25.0478, f.position.latDeg, accuracy: 1e-6)
        XCTAssertEqual(3, f.timestampMillis)
    }

    func testNoisySamplesSlideUntilBelowTolerance() {
        let a = PointAverager(sampleCount: 3, toleranceM: 0.03)
        let base = Twd97.fromWgs84(LatLon(121.5170, 25.0478))
        func at(_ dx: Double, _ dy: Double, _ ts: Int64) -> GnssFix {
            let ll = Twd97.toWgs84(ProjectedPoint(x: base.x + dx, y: base.y + dy))
            return fix(ll.lonDeg, ll.latDeg, ts: ts)
        }
        if case .converged = a.offer(at(0, 0, 1)) { XCTFail() }
        if case .converged = a.offer(at(5, 0, 2)) { XCTFail() }
        if case .converged = a.offer(at(-5, 0, 3)) { XCTFail("large spread should not converge") }
        _ = a.offer(at(0.001, 0, 4))
        _ = a.offer(at(0, 0.001, 5))
        guard case .converged(let f, _, let dev) = a.offer(at(0, 0, 6)) else { return XCTFail("expected converged") }
        XCTAssertEqual(6, f.timestampMillis)
        XCTAssertLessThan(dev, 0.03)
    }

    func testResetsAfterConverging() {
        let a = PointAverager(sampleCount: 2, toleranceM: 0.03)
        _ = a.offer(fix(121.517, 25.0478, ts: 1))
        guard case .converged = a.offer(fix(121.517, 25.0478, ts: 2)) else { return XCTFail() }
        XCTAssertEqual(.collecting(samplesSoFar: 1), a.offer(fix(121.517, 25.0478, ts: 3)))
    }
}

final class StakeOutCalculatorTests: XCTestCase {
    func testDueNorth() {
        let r = StakeOutCalculator.calculate(current: testOrigin, target: offsetMeters(0, 100))
        XCTAssertEqual(100, r.distanceM, accuracy: 0.01)
        XCTAssertEqual(0, min(r.bearingDeg, 360 - r.bearingDeg), accuracy: 0.5) // 正北可能是 0° 或 359.999…°
        XCTAssertEqual(100, r.northOffsetM, accuracy: 0.05)
        XCTAssertEqual(0, r.eastOffsetM, accuracy: 0.05)
    }
    func testDueEast() {
        let r = StakeOutCalculator.calculate(current: testOrigin, target: offsetMeters(100, 0))
        XCTAssertEqual(90, r.bearingDeg, accuracy: 0.5)
        XCTAssertEqual(100, r.eastOffsetM, accuracy: 0.05)
    }
    func testSignedOffsets() {
        let r = StakeOutCalculator.calculate(current: testOrigin, target: offsetMeters(-30, -40))
        XCTAssertEqual(50, r.distanceM, accuracy: 0.05)
        XCTAssertEqual(-30, r.eastOffsetM, accuracy: 0.05)
        XCTAssertEqual(-40, r.northOffsetM, accuracy: 0.05)
    }
    func testDueSouthAndWest() {
        XCTAssertEqual(180, StakeOutCalculator.calculate(current: testOrigin, target: offsetMeters(0, -100)).bearingDeg, accuracy: 0.5)
        XCTAssertEqual(270, StakeOutCalculator.calculate(current: testOrigin, target: offsetMeters(-100, 0)).bearingDeg, accuracy: 0.5)
    }
    func testSamePointZeroDistance() {
        XCTAssertEqual(0, StakeOutCalculator.calculate(current: testOrigin, target: testOrigin).distanceM, accuracy: 0.01)
    }
}

final class SurveyPointStoreTests: XCTestCase {
    private func point(_ name: String) -> SurveyPoint {
        SurveyPoint(name: name, position: LatLon(121.5, 25.0), timestampMillis: 0)
    }
    func testAddAppendsInOrder() {
        let s = SurveyPointStore(); s.add(point("P1")); s.add(point("P2"))
        XCTAssertEqual(["P1", "P2"], s.points.map(\.name))
    }
    func testRemoveAt() {
        let s = SurveyPointStore(); ["P1", "P2", "P3"].forEach { s.add(point($0)) }
        s.removeAt(1)
        XCTAssertEqual(["P1", "P3"], s.points.map(\.name))
    }
    func testRemoveAtOutOfRangeIsNoOp() {
        let s = SurveyPointStore(); s.add(point("P1")); s.removeAt(5)
        XCTAssertEqual(1, s.points.count)
    }
    func testClear() {
        let s = SurveyPointStore(); s.add(point("P1")); s.clear()
        XCTAssertTrue(s.points.isEmpty)
    }
    func testCodableRoundTrip() throws {
        var p = point("P1"); p.code = "界址點"; p.rtcmCorrection = RtcmCorrection(deltaLonDeg: 1e-6, deltaLatDeg: -2e-6, deltaHeightM: 0.1)
        let back = try JSONDecoder().decode(SurveyPoint.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(p, back)
    }
}
