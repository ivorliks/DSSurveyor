import XCTest
@testable import Survey

final class ArAlignmentTests: XCTestCase {
    /// 測量側 = 把 AR 點旋轉 yaw、平移 t。
    private func station(_ ax: Double, _ ay: Double, yawDeg: Double, t: Planar, arHeight: Double = 1.2, height: Double = 15.0) -> ArStation {
        let r = yawDeg * .pi / 180
        let en = Planar(cos(r) * ax - sin(r) * ay + t.x, sin(r) * ax + cos(r) * ay + t.y)
        return ArStation(ar: Planar(ax, ay), arHeight: arHeight, en: en, height: height, sampleCount: 3)
    }

    func testRecoversYawTranslationAndHeightOffset() throws {
        let t = Planar(12.5, -3.25)
        let stations = [station(0, 0, yawDeg: 37, t: t), station(6, 1, yawDeg: 37, t: t), station(3, 7, yawDeg: 37, t: t)]
        let a = try XCTUnwrap(ArAlignment.solve(stations))
        XCTAssertEqual(37, a.yawDeg, accuracy: 1e-9)
        XCTAssertEqual(t.x, a.translation.x, accuracy: 1e-9)
        XCTAssertEqual(t.y, a.translation.y, accuracy: 1e-9)
        XCTAssertEqual(13.8, a.heightOffset, accuracy: 1e-9)
        XCTAssertEqual(0, a.rmsM, accuracy: 1e-9)
        XCTAssertEqual(hypot(3, 7), a.spreadM, accuracy: 1e-9) // 最遠兩站:(0,0)–(3,7)
        XCTAssertTrue(a.isUsable)
    }

    func testToArIsInverseOfToSurvey() throws {
        let t = Planar(100, 200)
        let a = try XCTUnwrap(ArAlignment.solve([station(0, 0, yawDeg: -120, t: t), station(5, 5, yawDeg: -120, t: t)]))
        let p = Planar(3.3, -7.7)
        let back = a.toAr(a.toSurvey(p))
        XCTAssertEqual(p.x, back.x, accuracy: 1e-9)
        XCTAssertEqual(p.y, back.y, accuracy: 1e-9)
    }

    func testNotUsableWithTooFewStationsTooShortOrNoisy() throws {
        let t = Planar(0, 0)
        XCTAssertFalse(try XCTUnwrap(ArAlignment.solve([station(0, 0, yawDeg: 10, t: t), station(8, 0, yawDeg: 10, t: t)])).isUsable)
        XCTAssertFalse(try XCTUnwrap(ArAlignment.solve([station(0, 0, yawDeg: 10, t: t), station(2, 0, yawDeg: 10, t: t), station(1, 2, yawDeg: 10, t: t)])).isUsable)
        var noisy = [station(0, 0, yawDeg: 10, t: t), station(8, 0, yawDeg: 10, t: t), station(4, 6, yawDeg: 10, t: t)]
        noisy[2].en.x += 0.3
        let a = try XCTUnwrap(ArAlignment.solve(noisy))
        XCTAssertGreaterThan(a.rmsM, ArAlignment.maxRmsM)
        XCTAssertFalse(a.isUsable)
    }

    /// AR 世界的點 (x, y, z) → 測量座標:平面用 (x, -z),高程 = y + heightOffset;誤差隨離站中心距離放大。
    func testLidarPointUsesAlignmentAndGrowsSigmaWithLever() throws {
        let t = Planar(12.5, -3.25)
        var stations = [station(0, 0, yawDeg: 37, t: t), station(6, 1, yawDeg: 37, t: t), station(3, 7, yawDeg: 37, t: t)]
        stations[2].en.x += 0.02
        let a = try XCTUnwrap(ArAlignment.solve(stations))
        let near = LidarPoint(alignment: a, arX: 3, arY: 0.2, arZ: -2.7, rangeM: 2)
        let expected = a.toSurvey(Planar(3, 2.7))
        XCTAssertEqual(expected.x, near.en.x, accuracy: 1e-9)
        XCTAssertEqual(expected.y, near.en.y, accuracy: 1e-9)
        XCTAssertEqual(0.2 + a.heightOffset, near.height, accuracy: 1e-9)
        let far = LidarPoint(alignment: a, arX: 23, arY: 0.2, arZ: -2.7, rangeM: 2)
        XCTAssertGreaterThan(far.leverM, near.leverM)
        XCTAssertGreaterThan(far.sigmaM, near.sigmaM)
        XCTAssertGreaterThan(near.sigmaM, LidarPoint.rtkSigmaM)
    }

    func testLidarPointSigmaIncludesWalkDrift() throws {
        let t = Planar(12.5, -3.25)
        let a = try XCTUnwrap(ArAlignment.solve([station(0, 0, yawDeg: 37, t: t), station(6, 1, yawDeg: 37, t: t), station(3, 7, yawDeg: 37, t: t)]))
        let still = LidarPoint(alignment: a, arX: 3, arY: 0, arZ: -2.7, rangeM: 2)
        let walked = LidarPoint(alignment: a, arX: 3, arY: 0, arZ: -2.7, rangeM: 2, walkedM: 20)
        XCTAssertEqual(still.en.x, walked.en.x, accuracy: 1e-12)
        XCTAssertEqual(0, still.walkedM)
        // 20 m × 1% = 20 cm,與其他誤差平方和開根號
        XCTAssertEqual(walked.sigmaM, (pow(still.sigmaM, 2) + pow(0.2, 2)).squareRoot(), accuracy: 1e-12)
    }

    func testCoincidentStationsCannotBeSolved() {
        XCTAssertNil(ArAlignment.solve([station(1, 1, yawDeg: 0, t: Planar(0, 0)), station(1, 1, yawDeg: 0, t: Planar(0, 0))]))
        XCTAssertNil(ArAlignment.solve([station(1, 1, yawDeg: 0, t: Planar(0, 0))]))
    }
}

final class ArAlignmentCollectorTests: XCTestCase {
    private let yawDeg = 25.0
    private let originX = 302_000.0, originY = 2_771_000.0
    private let offset = Planar(40, -15)

    /// AR (x, -z) → TWD97 平面座標。
    private func survey(_ ax: Double, _ ay: Double) -> (x: Double, y: Double) {
        let r = yawDeg * .pi / 180
        return (originX + offset.x + cos(r) * ax - sin(r) * ay, originY + offset.y + sin(r) * ax + cos(r) * ay)
    }

    /// 在 AR 位置 (ax, ay) 停 `stopSec` 秒(AR 30 Hz、RTK 1 Hz),然後走到下一點(中途 RTK 照送,應被忽略)。
    private func stop(_ c: ArAlignmentCollector, at ax: Double, _ ay: Double, t: inout Double, stopSec: Double = 3, fixed: Bool = true) {
        var nextRtk = t
        let end = t + stopSec
        while t < end {
            c.feedAr(time: t, x: ax, y: 1.3, z: -ay)
            if t >= nextRtk {
                let p = survey(ax, ay)
                c.feedRtk(x: p.x, y: p.y, height: 20.0, isFixed: fixed)
                nextRtk += 1
            }
            t += 1.0 / 30
        }
    }

    private func walk(_ c: ArAlignmentCollector, from a: Planar, to b: Planar, t: inout Double) {
        let steps = 60
        for i in 1...steps {
            let k = Double(i) / Double(steps)
            let p = a + (b - a).scaled(k)
            c.feedAr(time: t, x: p.x, y: 1.3, z: -p.y)
            if i % 30 == 0 {
                // 走動中送 RTK,且故意給錯位置(模擬延遲):不應被採用
                let wrong = survey(p.x + 0.5, p.y)
                c.feedRtk(x: wrong.x, y: wrong.y, height: 20.0, isFixed: true)
            }
            t += 1.0 / 30
        }
    }

    func testStopAndGoProducesStationsAndAccurateAlignment() throws {
        let c = ArAlignmentCollector(originX: originX, originY: originY)
        var t = 0.0
        let pts = [Planar(0, 0), Planar(6, 0), Planar(6, 5)]
        for (i, p) in pts.enumerated() {
            stop(c, at: p.x, p.y, t: &t)
            walk(c, from: p, to: i + 1 < pts.count ? pts[i + 1] : Planar(7, 7), t: &t)
        }
        XCTAssertEqual(3, c.stations.count)
        let a = try XCTUnwrap(c.alignment)
        XCTAssertEqual(yawDeg, a.yawDeg, accuracy: 1e-6)
        XCTAssertEqual(offset.x, a.translation.x, accuracy: 1e-6)
        XCTAssertEqual(offset.y, a.translation.y, accuracy: 1e-6)
        XCTAssertEqual(18.7, a.heightOffset, accuracy: 1e-9)
        XCTAssertTrue(a.isUsable)
    }

    func testStopWithoutFixedSolutionMakesNoStation() {
        let c = ArAlignmentCollector(originX: originX, originY: originY)
        var t = 0.0
        stop(c, at: 0, 0, t: &t, fixed: false)
        walk(c, from: Planar(0, 0), to: Planar(5, 0), t: &t)
        XCTAssertTrue(c.stations.isEmpty)
    }

    func testManualFinishWhileStill() {
        let c = ArAlignmentCollector(originX: originX, originY: originY)
        var t = 0.0
        stop(c, at: 1, 1, t: &t)
        XCTAssertTrue(c.isStill)
        XCTAssertTrue(c.finishStation())
        XCTAssertEqual(1, c.stations.count)
    }

    func testKeepsOnlyRecentStations() {
        let c = ArAlignmentCollector(originX: originX, originY: originY)
        c.maxStations = 2
        var t = 0.0
        for i in 0..<4 {
            stop(c, at: Double(i) * 3, 0, t: &t)
            walk(c, from: Planar(Double(i) * 3, 0), to: Planar(Double(i + 1) * 3, 0), t: &t)
        }
        XCTAssertEqual(2, c.stations.count)
        XCTAssertEqual(6, c.stations[0].ar.x, accuracy: 1e-9)
    }
}
