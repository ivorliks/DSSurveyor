import CoordSys
import Survey
import XCTest
@testable import DsMap

@MainActor
final class CogoStateTests: XCTestCase {
    private let station = knownPoint("S", testOrigin)

    func testRadiationEastOfStationWhenBacksightIsNorthAndAngleIs90() throws {
        let s = CogoState()
        s.radStation = station
        s.radBacksight = knownPoint("B", offsetMeters(0, 100))
        s.radAngle = "90"
        s.radDistance = "50"
        s.calculateRadiation(nextName: "C1")
        XCTAssertNil(s.error)
        let r = Twd97.fromWgs84(try XCTUnwrap(s.radResult)), o = Twd97.fromWgs84(testOrigin)
        XCTAssertEqual(50, r.x - o.x, accuracy: 0.01)
        XCTAssertEqual(0, r.y - o.y, accuracy: 0.01)
        XCTAssertEqual("C1", s.saveName)
    }

    func testRadiationAcceptsDegreesMinutesSecondsInput() throws {
        let s = CogoState()
        s.radStation = station
        s.radBacksight = knownPoint("B", offsetMeters(0, 100))
        s.radAngle = "90 0 0"
        s.radDistance = "10"
        s.calculateRadiation(nextName: "C1")
        XCTAssertNotNil(s.radResult)
    }

    func testRadiationReportsEachMissingOrInvalidInput() {
        let s = CogoState()
        s.calculateRadiation(nextName: "C1")
        XCTAssertEqual("請先選站點", s.error)
        s.radStation = station
        s.calculateRadiation(nextName: "C1")
        XCTAssertEqual("請先選後視點", s.error)
        s.radBacksight = knownPoint("B", offsetMeters(0, 100))
        s.radAngle = "abc"
        s.calculateRadiation(nextName: "C1")
        XCTAssertTrue(s.error?.contains("角度") == true)
        s.radAngle = "90"
        s.calculateRadiation(nextName: "C1")
        XCTAssertEqual("請輸入水平距", s.error)
        s.radDistance = "-5"
        s.calculateRadiation(nextName: "C1")
        XCTAssertEqual("請輸入水平距", s.error)
        XCTAssertNil(s.radResult)
    }

    func testRadiationRejectsStationEqualToBacksight() {
        let s = CogoState()
        s.radStation = station
        s.radBacksight = knownPoint("B", testOrigin)
        s.radAngle = "10"; s.radDistance = "5"
        s.calculateRadiation(nextName: "C1")
        XCTAssertNotNil(s.error)
        XCTAssertNil(s.radResult)
    }

    func testIntersectionByDistancesGivesTwoCandidates() {
        let s = CogoState()
        s.isecP1 = station
        s.isecP2 = knownPoint("B", offsetMeters(100, 0))
        s.isecV1 = "58.3095"; s.isecV2 = "58.3095" // sqrt(50²+30²)
        s.calculateIntersection(nextName: "C2")
        XCTAssertNil(s.error)
        XCTAssertEqual(2, s.isecResults.count)
    }

    func testIntersectionViolatingTriangleInequalityReportsError() {
        let s = CogoState()
        s.isecP1 = station
        s.isecP2 = knownPoint("B", offsetMeters(100, 0))
        s.isecV1 = "10"; s.isecV2 = "10"
        s.calculateIntersection(nextName: "C2")
        XCTAssertNotNil(s.error)
        XCTAssertTrue(s.isecResults.isEmpty)
    }

    func testIntersectionByAnglesGivesOneCandidateAndRejectsBadRange() {
        let s = CogoState()
        s.isecByDistance = false
        s.isecP1 = station
        s.isecP2 = knownPoint("B", offsetMeters(100, 0))
        s.isecV1 = "60"; s.isecV2 = "250"
        s.calculateIntersection(nextName: "C2")
        XCTAssertEqual(1, s.isecResults.count)
        s.isecV1 = "30"; s.isecV2 = "200" // 範圍矛盾
        s.calculateIntersection(nextName: "C2")
        XCTAssertNotNil(s.error)
        XCTAssertTrue(s.isecResults.isEmpty)
    }

    func testLineSubdivisionByCountAndInterval() {
        let s = CogoState()
        s.lineP1 = station
        s.lineP2 = knownPoint("B", offsetMeters(90, 0))
        s.lineValue = "3"
        s.calculateLine(nextName: "C3")
        XCTAssertEqual(2, s.lineResults.count)

        s.lineByCount = false
        s.lineValue = "25"
        s.calculateLine(nextName: "C3")
        XCTAssertEqual(3, s.lineResults.count) // 25, 50, 75(< 90)
    }

    func testLineSubdivisionRejectsCountBelowTwo() {
        let s = CogoState()
        s.lineP1 = station
        s.lineP2 = knownPoint("B", offsetMeters(90, 0))
        s.lineValue = "1"
        s.calculateLine(nextName: "C3")
        XCTAssertNotNil(s.error)
        XCTAssertTrue(s.lineResults.isEmpty)
    }

    // MARK: 自由設站

    /// 對已知點的觀測(垂直角 0):由真實站點與儀器方位反推水平角與距離。
    private func observation(from st: ProjectedPoint, orientation: Double, to known: ProjectedPoint) -> (name: String, hz: String, dist: String, p: KnownPoint) {
        let dx = known.x - st.x, dy = known.y - st.y
        var bearing = atan2(dx, dy) * 180 / .pi
        if bearing < 0 { bearing += 360 }
        let hz = ((bearing - orientation).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        let ll = Twd97.toWgs84(known)
        return ("K", String(hz), String(hypot(dx, dy)), knownPoint("K", ll))
    }

    func testFreeStationRecoversStationFromTwoAndThreeObservations() throws {
        let base = Twd97.fromWgs84(testOrigin)
        let truth = ProjectedPoint(x: base.x + 20, y: base.y + 10)
        let s = CogoState()
        for (dx, dy) in [(100.0, 0.0), (0.0, 100.0), (80.0, 90.0)] {
            let o = observation(from: truth, orientation: 37, to: ProjectedPoint(x: base.x + dx, y: base.y + dy))
            s.fsPending = o.p; s.fsHz = o.hz; s.fsDistance = o.dist
            s.addFreeStationObservation()
            XCTAssertNil(s.error)
        }
        XCTAssertEqual(3, s.fsObservations.count)
        s.calculateFreeStation(nextName: "S1")
        let r = try XCTUnwrap(s.fsResult)
        let st = Twd97.fromWgs84(r.stationPosition)
        XCTAssertEqual(truth.x, st.x, accuracy: 0.01)
        XCTAssertEqual(truth.y, st.y, accuracy: 0.01)
        XCTAssertEqual(37, r.orientationDeg, accuracy: 0.01)
    }

    func testFreeStationNeedsTwoObservationsAndUndoInvalidatesResult() throws {
        let base = Twd97.fromWgs84(testOrigin)
        let truth = ProjectedPoint(x: base.x, y: base.y)
        let s = CogoState()
        s.calculateFreeStation(nextName: "S1")
        XCTAssertEqual("至少需要 2 筆觀測", s.error)

        for (dx, dy) in [(100.0, 0.0), (0.0, 100.0)] {
            let o = observation(from: truth, orientation: 0, to: ProjectedPoint(x: base.x + dx, y: base.y + dy))
            s.fsPending = o.p; s.fsHz = o.hz; s.fsDistance = o.dist
            s.addFreeStationObservation()
        }
        s.calculateFreeStation(nextName: "S1")
        XCTAssertNotNil(s.fsResult)
        s.undoFreeStationObservation()
        XCTAssertNil(s.fsResult, "復原觀測後舊結果不再有效")
        XCTAssertEqual(1, s.fsObservations.count)
    }

    func testFreeStationValidatesFields() {
        let s = CogoState()
        s.addFreeStationObservation()
        XCTAssertEqual("請先選已知點", s.error)
        s.fsPending = station
        s.addFreeStationObservation()
        XCTAssertTrue(s.error?.contains("水平角") == true)
        s.fsHz = "10"; s.fsVa = "x"
        s.addFreeStationObservation()
        XCTAssertTrue(s.error?.contains("垂直角") == true)
        s.fsVa = ""; s.fsDistance = "0"
        s.addFreeStationObservation()
        XCTAssertEqual("請輸入斜距", s.error)
        s.fsDistance = "12.5"
        s.addFreeStationObservation() // 垂直角可留空
        XCTAssertNil(s.error)
        XCTAssertEqual(1, s.fsObservations.count)
        XCTAssertNil(s.fsPending, "加入後應清空輸入,準備下一筆")
    }
}
