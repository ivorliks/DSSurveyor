import Combine
import XCTest
import CoordSys
@testable import Gnss

final class SatelliteTrackerTests: XCTestCase {
    private func sat(_ prn: Int, _ c: Constellation = .gps) -> SatelliteSignal {
        SatelliteSignal(constellation: c, prn: prn, elevationDeg: 45, azimuthDeg: 90, snrDb: 30)
    }
    private func gsv(_ c: Constellation, total: Int, number: Int, _ sats: [SatelliteSignal]) -> Gsv {
        Gsv(constellation: c, totalMessages: total, messageNumber: number, satellitesInView: sats.count, satellites: sats, raw: "")
    }
    private func prns(_ t: SatelliteTracker) -> Set<Int> { Set(t.satellites.map { $0.signal.prn }) }

    func testEmitsNothingUntilFullGsvGroupReceived() {
        let t = SatelliteTracker()
        t.handle(gsv(.gps, total: 2, number: 1, [sat(1), sat(2)]))
        XCTAssertTrue(t.satellites.isEmpty)
        t.handle(gsv(.gps, total: 2, number: 2, [sat(3)]))
        XCTAssertEqual([1, 2, 3], prns(t))
    }

    func testMissingSatelliteHeldWithinGracePeriod() {
        var now: Int64 = 0
        let t = SatelliteTracker(clock: { now })
        t.handle(gsv(.gps, total: 1, number: 1, [sat(1), sat(2)]))
        XCTAssertEqual([1, 2], prns(t))

        now += 1_000
        t.handle(gsv(.gps, total: 1, number: 1, [sat(1)]))
        XCTAssertEqual([1, 2], prns(t))

        now += 10_000
        t.handle(gsv(.gps, total: 1, number: 1, [sat(1)]))
        XCTAssertEqual([1], prns(t))
    }

    func testConstellationsTrackedIndependently() {
        let t = SatelliteTracker()
        t.handle(gsv(.gps, total: 1, number: 1, [sat(5, .gps)]))
        t.handle(gsv(.glonass, total: 1, number: 1, [sat(70, .glonass)]))
        XCTAssertEqual(2, t.satellites.count)
        XCTAssertTrue(t.satellites.contains { $0.signal.constellation == .gps && $0.signal.prn == 5 })
        XCTAssertTrue(t.satellites.contains { $0.signal.constellation == .glonass && $0.signal.prn == 70 })
    }

    func testGsaMarksMatchingSatellitesInUse() {
        let t = SatelliteTracker()
        t.handle(gsv(.gps, total: 1, number: 1, [sat(1), sat(2), sat(3)]))
        t.handle(Gsa(constellation: .gps, isAutoMode: true, fixType: 3, satelliteIds: [1, 3], pdop: 2, hdop: 1, vdop: 1, raw: ""))
        let byPrn = Dictionary(uniqueKeysWithValues: t.satellites.map { ($0.signal.prn, $0) })
        XCTAssertTrue(byPrn[1]!.inUse)
        XCTAssertFalse(byPrn[2]!.inUse)
        XCTAssertTrue(byPrn[3]!.inUse)
    }
}

private final class FakeLink: ReceiverLink {
    let incomingSubject = PassthroughSubject<Data, Never>()
    let stateSubject = CurrentValueSubject<LinkState, Never>(.receiving)
    var state: LinkState { stateSubject.value }
    var statePublisher: AnyPublisher<LinkState, Never> { stateSubject.eraseToAnyPublisher() }
    var incoming: AnyPublisher<Data, Never> { incomingSubject.eraseToAnyPublisher() }
    func connect() async {}
    func write(_ data: Data) {}
    func disconnect() {}
    /// 測試資料以 `*00` 佔位,送出前換成正確的 NMEA 校驗和(splitter 會丟棄校驗和不符的語句)。
    func emit(_ s: String) { incomingSubject.send(Data(Self.withChecksums(s).utf8)) }
    /// 原封不動送出(測試校驗和錯誤)。
    func emitRaw(_ s: String) { incomingSubject.send(Data(s.utf8)) }

    static func withChecksums(_ s: String) -> String {
        guard s.contains("*00") else { return s }
        var out = ""
        var rest = Substring(s)
        while let star = rest.range(of: "*00") {
            let body = rest[..<star.lowerBound]
            let start = body.lastIndex(of: "$").map { body.index(after: $0) } ?? body.startIndex
            let x = body[start...].utf8.reduce(UInt8(0), ^)
            out += body + "*" + String(format: "%02X", x)
            rest = rest[star.upperBound...]
        }
        return out + rest
    }
}

final class SatelliteSummaryTests: XCTestCase {
    private func sat(_ c: Constellation, _ prn: Int, inUse: Bool) -> TrackedSatellite {
        TrackedSatellite(signal: SatelliteSignal(constellation: c, prn: prn, elevationDeg: 30, azimuthDeg: 0, snrDb: 40), inUse: inUse)
    }

    func testCountsUsedAndVisiblePerConstellationInFixedOrder() {
        let summary = SatelliteSummary([
            sat(.beidou, 1, inUse: true), sat(.gps, 1, inUse: true), sat(.gps, 2, inUse: false),
            sat(.glonass, 3, inUse: false), sat(.gps, 5, inUse: true),
        ])
        XCTAssertEqual(3, summary.used)
        XCTAssertEqual(5, summary.visible)
        XCTAssertEqual([.gps, .glonass, .beidou], summary.groups.map(\.constellation))
        XCTAssertEqual("G2+C1", summary.usedBreakdown)
    }

    func testEmptyListHasNoGroups() {
        let summary = SatelliteSummary([])
        XCTAssertEqual(0, summary.visible)
        XCTAssertEqual("", summary.usedBreakdown)
    }
}

final class GnssPositionTrackerTests: XCTestCase {
    func testGgaProducesFixAndRmcSuppliesHeadingAndSpeed() throws {
        let link = FakeLink()
        let tracker = GnssPositionTracker(link: link)
        tracker.start()
        link.emit("$GPRMC,123519,A,4807.038,N,01131.000,E,022.4,084.4,070926,003.1,W*00\r\n")
        link.emit("$GPGGA,123519,4807.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,*00\r\n")

        let fix = try XCTUnwrap(tracker.fix)
        XCTAssertEqual(48.1173, fix.position.latDeg, accuracy: 1e-4)
        XCTAssertEqual(11.516667, fix.position.lonDeg, accuracy: 1e-4)
        XCTAssertEqual(1, fix.fixQuality)
        XCTAssertEqual(8, fix.satelliteCount)
        XCTAssertEqual(84.4, fix.headingDeg, accuracy: 1e-9)
        XCTAssertEqual(22.4 * 1.853184, fix.speedKmh, accuracy: 1e-6)
        tracker.stop()
    }

    func testRejectsGgaWithBadChecksum() {
        let link = FakeLink()
        let tracker = GnssPositionTracker(link: link)
        tracker.start()
        link.emitRaw("$GPGGA,123519,4807.038,N,01131.000,E,4,08,0.9,545.4,M,46.9,M,,*00\r\n")
        XCTAssertNil(tracker.fix)
        tracker.stop()
    }

    func testSentenceSplitAcrossChunksStillProducesFix() {
        let link = FakeLink()
        let tracker = GnssPositionTracker(link: link)
        tracker.start()
        // 先算好整句的校驗和再切兩段送
        let full = FakeLink.withChecksums("$GPGGA,123519,4807.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,*00\r\n")
        link.emitRaw(String(full.prefix(26)))
        link.emitRaw(String(full.dropFirst(26)))
        XCTAssertNotNil(tracker.fix)
        tracker.stop()
    }

    func testGstSuppliesHorizontalAndVerticalError() throws {
        let link = FakeLink()
        let tracker = GnssPositionTracker(link: link)
        tracker.start()
        link.emit("$GPGGA,123519,4807.038,N,01131.000,E,4,08,0.9,545.4,M,46.9,M,,*00\r\n")
        XCTAssertNil(try XCTUnwrap(tracker.fix).horizontalErrorM)

        link.emit("$GPGST,123520.0,0.006,0.023,0.020,273.6,0.003,0.004,0.012*00\r\n")
        link.emit("$GPGGA,123520,4807.038,N,01131.000,E,4,08,0.9,545.4,M,46.9,M,,*00\r\n")
        let fix = try XCTUnwrap(tracker.fix)
        XCTAssertEqual(0.005, try XCTUnwrap(fix.horizontalErrorM), accuracy: 1e-9)
        XCTAssertEqual(0.012, try XCTUnwrap(fix.verticalErrorM), accuracy: 1e-9)

        // 接收機停送 GST 後,舊精度不再沿用
        link.emit("$GPGGA,123530,4807.038,N,01131.000,E,4,08,0.9,545.4,M,46.9,M,,*00\r\n")
        XCTAssertNil(try XCTUnwrap(tracker.fix).horizontalErrorM)
        tracker.stop()
    }

    func testGsaDopAndGeoidSeparationAreCarriedIntoFix() throws {
        let link = FakeLink()
        let tracker = GnssPositionTracker(link: link)
        tracker.start()
        link.emit("$GNGSA,A,3,01,02,03,04,,,,,,,,,0.9,0.6,0.7*00\r\n")
        link.emit("$GPGGA,123519,4807.038,N,01131.000,E,4,08,0.6,545.4,M,46.9,M,,*00\r\n")
        let fix = try XCTUnwrap(tracker.fix)
        XCTAssertEqual(0.9, try XCTUnwrap(fix.pdop), accuracy: 1e-9)
        XCTAssertEqual(0.7, try XCTUnwrap(fix.vdop), accuracy: 1e-9)
        XCTAssertEqual(46.9, fix.geoidSeparationM, accuracy: 1e-9)
        tracker.stop()
    }

    func testStopCancelsCollection() {
        let link = FakeLink()
        let tracker = GnssPositionTracker(link: link)
        tracker.start()
        tracker.stop()
        link.emit("$GPGGA,123519,4807.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,*00\r\n")
        XCTAssertNil(tracker.fix)
    }
}
