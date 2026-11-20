import XCTest
import CoordSys
@testable import Gnss

final class NmeaParserTests: XCTestCase {

    private func utcParts(_ ms: Int64) -> DateComponents {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal.dateComponents([.year, .month, .day, .hour, .minute, .second],
                                  from: Date(timeIntervalSince1970: Double(ms) / 1000))
    }

    func testParsesGga() throws {
        let gga = try XCTUnwrap(NmeaParser.parseGga("GPGGA,123519,4807.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,"))
        XCTAssertEqual(48.1173, gga.lat, accuracy: 1e-4)
        XCTAssertEqual(11.516667, gga.lon, accuracy: 1e-4)
        XCTAssertEqual(1, gga.fixQuality)
        XCTAssertEqual(8, gga.satelliteCount)
        XCTAssertEqual(0.9, gga.hdop, accuracy: 1e-9)
        XCTAssertEqual(545.4, gga.altitudeM, accuracy: 1e-9)
        XCTAssertEqual(46.9, gga.geoidalSeparationM, accuracy: 1e-9)
        XCTAssertEqual(0, gga.differentialAgeSec, accuracy: 1e-9)
        let t = utcParts(gga.utcTimeMillis)
        XCTAssertEqual(12, t.hour); XCTAssertEqual(35, t.minute); XCTAssertEqual(19, t.second)
    }

    func testGgaWithZeroCoordinatesIsRejected() {
        XCTAssertNil(NmeaParser.parseGga("GPGGA,123519,0000.000,N,00000.000,E,0,00,,,,,,,"))
    }

    func testParsesRmcIncludingMagneticVariationSign() throws {
        let rmc = try XCTUnwrap(NmeaParser.parseRmc("GPRMC,123519,A,4807.038,N,01131.000,E,022.4,084.4,070926,003.1,W"))
        XCTAssertEqual("A", rmc.status)
        XCTAssertEqual(48.1173, rmc.lat, accuracy: 1e-4)
        XCTAssertEqual(11.516667, rmc.lon, accuracy: 1e-4)
        XCTAssertEqual(22.4 * 1.853184, rmc.speedKmh, accuracy: 1e-6)
        XCTAssertEqual(84.4, rmc.headingDeg, accuracy: 1e-9)
        XCTAssertEqual(-3.1, rmc.magneticVariationDeg, accuracy: 1e-9)
        let t = utcParts(rmc.utcTimeMillis)
        XCTAssertEqual(2026, t.year); XCTAssertEqual(9, t.month); XCTAssertEqual(7, t.day)
        XCTAssertEqual(12, t.hour); XCTAssertEqual(35, t.minute); XCTAssertEqual(19, t.second)
    }

    func testParsesGsaAndClampsOutOfRangeDop() throws {
        let gsa = try XCTUnwrap(NmeaParser.parseGsa("GPGSA,A,3,04,05,,09,12,,,24,,,,,2.5,1.3,2.1"))
        XCTAssertEqual(.gps, gsa.constellation)
        XCTAssertTrue(gsa.isAutoMode)
        XCTAssertEqual(3, gsa.fixType)
        XCTAssertEqual([4, 5, 0, 9, 12, 0, 0, 24, 0, 0, 0, 0], gsa.satelliteIds)
        XCTAssertEqual(2.5, gsa.pdop, accuracy: 1e-9)
        XCTAssertEqual(1.3, gsa.hdop, accuracy: 1e-9)
        XCTAssertEqual(2.1, gsa.vdop, accuracy: 1e-9)
        XCTAssertNil(NmeaParser.parseGsa("GPGSA,A,3,04,05,,09,12,,,24,,,,,999,1.3,2.1"))
    }

    func testGnTalkerGsaFallsBackToSystemId() throws {
        XCTAssertEqual(.gps, try XCTUnwrap(NmeaParser.parseGsa("GNGSA,A,3,10,07,05,08,,,,,,,,,2.5,1.3,2.1,1")).constellation)
        XCTAssertEqual(.glonass, try XCTUnwrap(NmeaParser.parseGsa("GNGSA,A,3,70,71,,,,,,,,,,,2.5,1.3,2.1,2")).constellation)
        XCTAssertEqual(.unknown, try XCTUnwrap(NmeaParser.parseGsa("GNGSA,A,3,10,07,,,,,,,,,,,2.5,1.3,2.1")).constellation)
    }

    func testParsesGsvFullGroup() throws {
        let gsv = try XCTUnwrap(NmeaParser.parseGsv("GPGSV,3,1,11,10,63,137,17,07,61,098,15,05,59,290,20,08,54,157,30"))
        XCTAssertEqual(.gps, gsv.constellation)
        XCTAssertEqual(3, gsv.totalMessages)
        XCTAssertEqual(1, gsv.messageNumber)
        XCTAssertEqual(11, gsv.satellitesInView)
        XCTAssertEqual(4, gsv.satellites.count)
        XCTAssertEqual(10, gsv.satellites[0].prn)
        XCTAssertEqual(63, gsv.satellites[0].elevationDeg)
        XCTAssertEqual(137, gsv.satellites[0].azimuthDeg)
        XCTAssertEqual(17, gsv.satellites[0].snrDb)
    }

    func testParsesGsvLastMessageWithMissingSnr() throws {
        let gsv = try XCTUnwrap(NmeaParser.parseGsv("GPGSV,3,3,11,26,10,043,"))
        XCTAssertEqual(1, gsv.satellites.count)
        XCTAssertEqual(26, gsv.satellites[0].prn)
        XCTAssertNil(gsv.satellites[0].snrDb)
    }

    func testGsvTalkerDeterminesConstellation() throws {
        XCTAssertEqual(.glonass, try XCTUnwrap(NmeaParser.parseGsv("GLGSV,1,1,02,70,10,043,20")).constellation)
        XCTAssertEqual(.galileo, try XCTUnwrap(NmeaParser.parseGsv("GAGSV,1,1,02,02,10,043,20")).constellation)
        XCTAssertEqual(.beidou, try XCTUnwrap(NmeaParser.parseGsv("GBGSV,1,1,02,02,10,043,20")).constellation)
        XCTAssertEqual(.beidou, try XCTUnwrap(NmeaParser.parseGsv("BDGSV,1,1,02,02,10,043,20")).constellation)
    }

    func testConstellationDetectionWithLeadingDollar() throws {
        XCTAssertEqual(.gps, try XCTUnwrap(NmeaParser.parseGsv("$GPGSV,1,1,01,10,63,137,17")).constellation)
        XCTAssertEqual(.glonass, try XCTUnwrap(NmeaParser.parseGsa("$GLGSA,A,3,70,,,,,,,,,,,,2.5,1.3,2.1")).constellation)
    }

    func testParsesVtg() throws {
        let vtg = try XCTUnwrap(NmeaParser.parseVtg("GPVTG,054.7,T,034.4,M,005.5,N,010.2,K"))
        XCTAssertEqual(54.7, vtg.headingTrueDeg, accuracy: 1e-9)
        XCTAssertEqual(34.4, vtg.headingMagneticDeg, accuracy: 1e-9)
        XCTAssertEqual(5.5, vtg.speedKnots, accuracy: 1e-9)
        XCTAssertEqual(10.2, vtg.speedKmh, accuracy: 1e-9)
    }

    func testParsesZda() throws {
        let zda = try XCTUnwrap(NmeaParser.parseZda("GPZDA,201530.00,04,07,2002,00,00"))
        XCTAssertEqual(0, zda.localZoneOffsetHour)
        XCTAssertEqual(0, zda.localZoneOffsetMinute)
        let t = utcParts(zda.utcTimeMillis)
        XCTAssertEqual(2002, t.year); XCTAssertEqual(7, t.month); XCTAssertEqual(4, t.day)
        XCTAssertEqual(20, t.hour); XCTAssertEqual(15, t.minute); XCTAssertEqual(30, t.second)
    }

    func testParsesGst() throws {
        let gst = try XCTUnwrap(NmeaParser.parseGst("GPGST,172814.0,0.006,0.023,0.020,273.6,0.023,0.020,0.031"))
        XCTAssertEqual(0.006, gst.rms, accuracy: 1e-9)
        XCTAssertEqual(0.023, gst.errorSemiMajorM, accuracy: 1e-9)
        XCTAssertEqual(0.020, gst.errorSemiMinorM, accuracy: 1e-9)
        XCTAssertEqual(273.6, gst.errorOrientationDeg, accuracy: 1e-9)
        XCTAssertEqual(0.031, gst.errorHeightM, accuracy: 1e-9)
    }

    func testDispatcherRoutesToCorrectParser() {
        if case .gga = NmeaParser.parse("GPGGA,123519,4807.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,") {} else { XCTFail("expected GGA") }
        if case .vtg = NmeaParser.parse("GPVTG,054.7,T,034.4,M,005.5,N,010.2,K") {} else { XCTFail("expected VTG") }
        XCTAssertNil(NmeaParser.parse("GPXXX,unsupported,sentence"))
    }

    func testFractionalSecondsBecomeMilliseconds() throws {
        let gga = try XCTUnwrap(NmeaParser.parseGga("GPGGA,123519.50,4807.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,"))
        XCTAssertEqual(500, gga.utcTimeMillis % 1000)
    }
}

final class NmeaFormatterTests: XCTestCase {
    func testBuiltGgaRoundTripsThroughParser() throws {
        let fix = GnssFix(position: LatLon(120.6562, 24.1147, 88.4), fixQuality: 2, satelliteCount: 12, hdop: 0.9, timestampMillis: 0)
        let sentence = NmeaFormatter.buildGga(fix)
        XCTAssertTrue(sentence.hasPrefix("$GPGGA,"))
        XCTAssertTrue(sentence.contains("*"))

        let parsed = try XCTUnwrap(NmeaParser.parseGga(String(sentence.dropFirst())))
        XCTAssertEqual(fix.position.latDeg, parsed.lat, accuracy: 1e-4)
        XCTAssertEqual(fix.position.lonDeg, parsed.lon, accuracy: 1e-4)
        XCTAssertEqual(fix.fixQuality, parsed.fixQuality)
        XCTAssertEqual(fix.satelliteCount, parsed.satelliteCount)
        XCTAssertEqual(fix.hdop, parsed.hdop, accuracy: 1e-9)
        XCTAssertEqual(fix.position.altM, parsed.altitudeM, accuracy: 1e-9)
    }

    func testBuiltRmcRoundTripsThroughParser() throws {
        let fix = GnssFix(position: LatLon(121.5170, 25.0478, 5), fixQuality: 1, satelliteCount: 0, hdop: 1,
                          speedKmh: 3.7, headingDeg: 123.4, timestampMillis: 1_790_000_000_000)
        let sentence = NmeaFormatter.buildRmc(fix)
        XCTAssertTrue(sentence.hasPrefix("$GPRMC,"))
        let rmc = try XCTUnwrap(NmeaParser.parseRmc(String(sentence.dropFirst())))
        XCTAssertEqual("A", rmc.status)
        XCTAssertEqual(25.0478, rmc.lat, accuracy: 1e-4)
        XCTAssertEqual(121.5170, rmc.lon, accuracy: 1e-4)
        XCTAssertEqual(3.7, rmc.speedKmh, accuracy: 0.2)
        XCTAssertEqual(123.4, rmc.headingDeg, accuracy: 0.05)
        XCTAssertEqual(fix.timestampMillis / 1000, rmc.utcTimeMillis / 1000)
    }

    func testChecksumIsTwoDigitUppercaseHex() {
        let fix = GnssFix(position: LatLon(121.0, 25.0, 10.0), fixQuality: 1, satelliteCount: 8, hdop: 1.2, timestampMillis: 0)
        let checksum = NmeaFormatter.buildGga(fix).components(separatedBy: "*")[1]
        XCTAssertEqual(2, checksum.count)
        XCTAssertNotNil(checksum.range(of: "^[0-9A-F]{2}$", options: .regularExpression))
    }
}

final class NmeaLineSplitterTests: XCTestCase {
    private let gga = "$GPGGA,123519,4807.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,"

    func testExtractsSingleCompleteSentence() {
        let lines = NmeaLineSplitter().append(gga + "*47\r\n")
        XCTAssertEqual([gga], lines)
    }

    func testReassemblesSentenceSplitAcrossChunks() {
        let s = NmeaLineSplitter()
        XCTAssertEqual(0, s.append("$GPGGA,123519,4807.038,N,0").count)
        XCTAssertEqual(0, s.append("1131.000,E,1,08,0.9,545.4,M,46.9,M,,").count)
        XCTAssertEqual([gga], s.append("*47\r\n"))
    }

    func testExtractsMultipleSentencesAndKeepsTrailingPartial() {
        let s = NmeaLineSplitter()
        let lines = s.append(gga + "*47\r\n$GPVTG,054.7,T,034.4,M,005.5,N,010.2,K*48\r\n$GPZDA,201530.00,04,07,")
        XCTAssertEqual(2, lines.count)
        XCTAssertEqual("$GPVTG,054.7,T,034.4,M,005.5,N,010.2,K", lines[1])
        XCTAssertEqual(["$GPZDA,201530.00,04,07,2002,00,00"], s.append("2002,00,00*60\r\n"))
    }

    func testDoesNotReprocessConsumedSentence() {
        let s = NmeaLineSplitter()
        XCTAssertEqual(1, s.append("$GPVTG,054.7,T,034.4,M,005.5,N,010.2,K*48\r\n").count)
        XCTAssertEqual(0, s.append("$GPVT").count)
    }

    /// Stonex S599 Wi-Fi 9000 埠:NMEA 之間夾雜 IMU 二進位封包(可能含 `*`)。
    func testSkipsBinaryNoiseBetweenSentences() {
        let s = NmeaLineSplitter()
        var data = Data([0xAA, 0x44, 0x2A, 0x10, 0x00, 0xFF, 0x24, 0x13])
        data.append(Data((gga + "*47\r\n").utf8))
        data.append(Data([0x01, 0x2A, 0x00, 0x7F]))
        data.append(Data("$GPVTG,054.7,T,034.4,M,005.5,N,010.2,K*48\r\n".utf8))
        XCTAssertEqual([gga, "$GPVTG,054.7,T,034.4,M,005.5,N,010.2,K"], s.append(data))
    }

    func testDropsSentenceWithBadChecksum() {
        let s = NmeaLineSplitter()
        // 數字被截掉一位(漏封包)後校驗和不符,不可輸出
        XCTAssertEqual([], s.append("$GPGGA,123519,4807.03,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,*47\r\n"))
        XCTAssertEqual(1, s.droppedCount)
        XCTAssertEqual([gga], s.append(gga + "*47\r\n"), "後面正常的語句照常輸出")
    }

    func testBoundsBufferOnLongBinaryRun() {
        let s = NmeaLineSplitter()
        XCTAssertEqual(0, s.append(Data(repeating: 0x55, count: 100_000)).count)
        XCTAssertEqual([gga], s.append(gga + "*47\r\n"))
    }
}

final class NmeaTimeOfDayTests: XCTestCase {
    /// 只有時分秒的 GGA:日期取離手機時間最近的那天(UTC 午夜前後不會差 24 小時)。
    func testTimeOnlyUsesNearestDay() throws {
        let f = DateFormatter()
        f.timeZone = TimeZone(identifier: "UTC")
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HHmmss"
        for offset in [-120.0, 120.0] {
            let when = Date().addingTimeInterval(offset)
            let gga = try XCTUnwrap(NmeaParser.parseGga("$GPGGA,\(f.string(from: when)),4807.038,N,01131.000,E,1,08,0.9,545.4,M,46.9,M,,"))
            XCTAssertEqual(when.timeIntervalSince1970, Double(gga.utcTimeMillis) / 1000, accuracy: 2)
        }
    }
}
