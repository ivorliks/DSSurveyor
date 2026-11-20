import Foundation
import XCTest
@testable import Stonex

final class StonexReplyTests: XCTestCase {
    func testParsesSetGetAndError() {
        XCTAssertEqual(StonexReply(command: "SET,DEVICE.SYS_MODE,ROVER", status: .ok, value: ""),
                       StonexReply.parse("@GNSS,SET,DEVICE.SYS_MODE,ROVER,OK*B1\r\n"))
        let get = StonexReply.parse("@GNSS,GET,DEVICE.INFO.SERIAL,OK,S9144A2640016*3C")
        XCTAssertEqual("S9144A2640016", get?.value)
        XCTAssertEqual("DEVICE.INFO.SERIAL", get?.getKey)
        XCTAssertEqual(.error(code: "3"), StonexReply.parse("@GNSS,SET,GPS.ELE_MASK,99,ERROR,3*12")?.status)
        // 多值參數與含逗號的值
        XCTAssertEqual("SET,NETWORK.MOUNTPOINTUSERPASS,user|pass", StonexReply.parse("@GNSS,SET,NETWORK.MOUNTPOINTUSERPASS,user|pass,OK*00")?.command)
        XCTAssertEqual("MP1|MP2", StonexReply.parse("@GNSS,GET,NETWORK.MOUNTPOINTLIST,OK,MP1|MP2*7F")?.value)
        XCTAssertNil(StonexReply.parse("$GNGGA,123519,2429.6,N,12047.4,E,4,12,0.9,188.5,M,19.8,M,1.0,0001*47"))
        XCTAssertNil(StonexReply.parse("@GEINS,1,2,3*00"))
    }
}

final class StonexStreamDemuxTests: XCTestCase {
    func testSplitsLinesAndExtractsBinaryGeRtcmAcrossChunks() {
        let rtcm: [UInt8] = [0xD3, 0x00, 0x04, 0x3F, 0xD0, 0x0A, 0x0D, 0x11, 0x22, 0x33]  // 含 \n \r
        var stream = Data("$GNGGA,1*00\r\n@GNSS,GET,A,OK,1*00\r\n@GERTCM1021,\(rtcm.count),".utf8)
        stream.append(contentsOf: rtcm)
        stream.append(Data("\r\n@GEINS,1*00\r\n".utf8))

        let d = StonexStreamDemux()
        var events: [StonexStreamDemux.Event] = []
        for i in stride(from: 0, to: stream.count, by: 7) {  // 逐小段餵,模擬 TCP 切塊
            events += d.feed(stream.subdata(in: i..<min(i + 7, stream.count)))
        }
        XCTAssertEqual([
            .line("$GNGGA,1*00"),
            .line("@GNSS,GET,A,OK,1*00"),
            .geRtcm(type: 1021, payload: Data(rtcm)),
            .line("@GEINS,1*00"),
        ], events)
    }

    func testMalformedGeRtcmFallsBackToText() {
        let d = StonexStreamDemux()
        XCTAssertEqual([.line("@GERTCMX,abc")], d.feed(Data("@GERTCMX,abc\r\n".utf8)))
    }
}

final class StonexCommandQueueTests: XCTestCase {
    private var sent: [String] = []
    private var results: [(String, StonexCommandResult)] = []
    private let t0 = Date(timeIntervalSince1970: 0)

    private func makeQueue() -> StonexCommandQueue {
        StonexCommandQueue { [unowned self] in self.sent.append($0) }
    }

    func testSendsOneAtATimeAndAdvancesOnMatchingReply() {
        let q = makeQueue()
        q.enqueue([.set("DEVICE.SYS_MODE", "ROVER"), .get("GPS.ELE_MASK")], now: t0) { self.results.append(($0.text, $1)) }
        XCTAssertEqual(["SET,DEVICE.SYS_MODE,ROVER\r\n"], sent)
        q.handle(line: "@GNSS,GET,OTHER.KEY,OK,1", now: t0)  // 主動輪詢的回覆不算
        XCTAssertEqual(1, sent.count)
        q.handle(line: "@GNSS,SET,DEVICE.SYS_MODE,ROVER,OK*B1", now: t0)
        XCTAssertEqual("GET,GPS.ELE_MASK\r\n", sent.last)
        q.handle(line: "@GNSS,GET,GPS.ELE_MASK,OK,5", now: t0)
        XCTAssertTrue(q.isIdle)
        XCTAssertEqual(.ok(value: "5"), results.last?.1)
        XCTAssertEqual(["OTHER.KEY": "1", "GPS.ELE_MASK": "5"], q.values)
    }

    func testRetriesThreeTimesThenSkips() {
        let q = makeQueue()
        q.enqueue([.get("A"), .get("B")], now: t0) { self.results.append(($0.text, $1)) }
        q.tick(now: t0.addingTimeInterval(4))
        XCTAssertEqual(1, sent.count)
        q.tick(now: t0.addingTimeInterval(5))
        q.tick(now: t0.addingTimeInterval(10))
        XCTAssertEqual(["GET,A\r\n", "GET,A\r\n", "GET,A\r\n"], sent)
        q.tick(now: t0.addingTimeInterval(15))
        XCTAssertEqual(.timedOut, results.first?.1)
        XCTAssertEqual("GET,B\r\n", sent.last, "逾時後繼續送下一條")
    }

    func testGetAllCompletesOnBluetoothModelAndRegiErrorAbortsQueue() {
        let q = makeQueue()
        q.enqueue([.getAll, .set("DEVICE.REGI", "X"), .get("C")], now: t0) { self.results.append(($0.text, $1)) }
        q.handle(line: "@GNSS,GET,GPS.INFO.MODEL,OK,UM980", now: t0)
        XCTAssertEqual(1, sent.count)
        q.handle(line: "@GNSS,GET,BLUETOOTH.MODEL,OK,BT", now: t0)
        XCTAssertEqual("SET,DEVICE.REGI,X\r\n", sent.last)
        q.handle(line: "@GNSS,SET,DEVICE.REGI,X,ERROR,1", now: t0)
        XCTAssertEqual([.ok(value: "BT"), .error(code: "1"), .cancelled], results.map(\.1))
        XCTAssertTrue(q.isIdle)
        XCTAssertEqual("UM980", StonexReceiverInfo(values: q.values).gnssBoard)
    }

    func testRoverCommandsUseMillimetreAntennaHeight() {
        let texts = StonexCommands.roverWithAppNtrip(antennaVerticalM: 2.0, elevationMaskDeg: 5).map(\.text)
        XCTAssertTrue(texts.contains("SET,DEVICE.ANT_MEASURE,4"))
        XCTAssertEqual(texts.firstIndex(of: "SET,DEVICE.ANT_MEASURE,4")! + 1, texts.firstIndex(of: "SET,DEVICE.ANT_HEIGHT,2000"))
        XCTAssertTrue(texts.contains("SET,DEVICE.CUR_DATALINK,BLUE"))
        XCTAssertTrue(texts.contains("SET,GPS.ELE_MASK,5"))
        XCTAssertFalse(StonexCommands.roverWithAppNtrip(antennaVerticalM: nil, elevationMaskDeg: 5).contains { $0.text.contains("ANT_") })
        XCTAssertEqual(2.071, StonexReceiverInfo(values: ["DEVICE.ANT_HEIGHT": "2071"]).antennaHeightM)
    }
}

final class StonexRealCaptureTests: XCTestCase {
    /// S880(UM980)實機擷取的回覆行(2026-10-18,p1g3)。
    func testChecksumsOfRealLines() {
        for line in ["@GNSS,SET,DEVICE.SYS_MODE,ROVER,OK*B1", "@GNSS,SET,DEVICE.ANT_HEIGHT,2000,OK*6E",
                     "@GNSS,GET,DEVICE.RECORD.STATUS,OK,0501*5F", "@GNSS,SET,LASER.MEAS.ENABLE,NO,ERROR,2*9C",
                     "@GEDOP,1.145,0.588,0.000,1.701,28*7C", "@GEREF,24.1312082879,120.6631048075,97.3781,3915*44"] {
            XCTAssertTrue(StonexChecksum.isValid(line), line)
        }
        XCTAssertEqual(0xD0, StonexChecksum.crc8(Array("123456789".utf8)))
        XCTAssertFalse(StonexChecksum.isValid("@GNSS,SET,DEVICE.SYS_MODE,ROVEX,OK*B1"))
        XCTAssertEqual("INCORRECT_PATH", StonexCode.describe("2"))
    }

    func testMaskedVerifyPasswordEchoAnswersCommand() {
        var sent: [String] = [], result: StonexCommandResult?
        let q = StonexCommandQueue { sent.append($0) }
        q.enqueue([StonexCommands.verifyPassword("secret")]) { result = $1 }
        q.handle(line: "@GNSS,SET,DEVICE.TCPLINK.VERIFYPASSWD,******,OK")
        XCTAssertEqual(.ok(value: ""), result)
    }

    func testRealGeRtcmFramesDemuxToPayloads() {
        func bytes(_ hex: String) -> Data { Data(hex.split(separator: " ").map { UInt8($0, radix: 16)! }) }
        let f1021 = bytes("40 47 45 52 54 43 4d 31 30 32 31 2c 37 31 2c 3f d6 32 96 a3 a7 29 a9 ad 99 18 19 1a ae 9d 51 5d 10 e4 dd 7d 20 02 01 38 a2 94 f0 d4 b2 1c 20 38 40 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 07 c2 92 83 38 41 d3 e1 49 41 9c 20 e8 00 2a 42 46 0d 0a")
        let f1023 = bytes("40 47 45 52 54 43 4d 31 30 32 33 2c 37 33 2c 3f f0 0c 54 d4 46 a0 d1 01 e0 1e 04 7a 07 ae fa fd 71 ff 3f c7 33 e3 fc 04 fb c0 25 5f 9f e7 21 f2 fe f3 fe 00 00 5f b8 08 52 f9 7e f2 ff 1f ff 63 e0 03 06 fb 80 e5 ff 8f f7 41 f0 00 fd 3d e0 51 5f b8 12 7a 00 3b 5e c0 2a 42 30 0d 0a")
        let d = StonexStreamDemux()
        let events = d.feed(Data("$GNGGA,x*00\r\n".utf8) + f1021 + f1023 + Data("@GEINS,1*00\r\n".utf8))
        XCTAssertEqual(4, events.count)
        guard case .geRtcm(1021, let p1) = events[1], case .geRtcm(1023, let p3) = events[2] else { return XCTFail("\(events)") }
        XCTAssertEqual(71, p1.count)
        XCTAssertEqual(73, p3.count)
        XCTAssertEqual(0x3F, p1.first)
        XCTAssertEqual(.line("@GEINS,1*00"), events[3])
        // XOR 校驗涵蓋 "GERTCM1021,71," + 二進位內容
        XCTAssertEqual(0xBF, StonexChecksum.xor(f1021.dropFirst().prefix(f1021.count - 6)))
    }

    func testGeinsL1HeightFromRealLine() {
        let line = "@GEINS,042651.20,24.131248228,120.663100651,84.652395142,0.000000,0.000000,0.000000,0.475021,-1.041424,0.000000,0.000000,0.000000,0.000000,0.000000,0.000000,0.000000,0.000000,0.000000,0.000000,1025,2.051400*8C"
        XCTAssertTrue(StonexChecksum.isValid(line))
        XCTAssertEqual(2.0514, StonexAntenna.l1Height(fromGeins: line)!, accuracy: 1e-9)
        XCTAssertNil(StonexAntenna.l1Height(fromGeins: "@GEDOP,1.145,0.588,0.000,1.701,28*7C"))
        XCTAssertEqual(0.0514, StonexAntenna.knownPhaseCenterOffsetM["S880"])
    }
}

final class StonexGeinsTests: XCTestCase {
    /// S880 實機傾斜錄製(2026-10-19):向北傾約 30°、補償可用。
    func testParsesCompensatingTiltLine() throws {
        let line = "@GEINS,075120.40,24.131168075,120.662152005,80.951641555,0.037652,0.053454,0.014771,-22.962672,18.880434,-37.026546,0.017453,0.038419,0.035142,0.001208,0.001773,0.001521,0.019474,0.007732,0.147822,2,2.051400*0C"
        XCTAssertTrue(StonexChecksum.isValid(line))
        let g = try XCTUnwrap(StonexGeins.parse(line))
        XCTAssertTrue(g.isCompensating)
        XCTAssertEqual(24.131168075, g.tipLatDeg)
        XCTAssertEqual(120.662152005, g.tipLonDeg)
        XCTAssertEqual(80.951641555, g.tipHeightM)
        XCTAssertEqual(-37.026546, g.headingDeg)
        XCTAssertEqual(2.0514, g.l1HeightM)
        XCTAssertEqual(29.4, g.tiltDeg, accuracy: 0.1)
    }

    func testUninitializedImuIsNotCompensating() throws {
        let line = "@GEINS,042651.20,24.131248228,120.663100651,84.652395142,0.000000,0.000000,0.000000,0.475021,-1.041424,0.000000,0.000000,0.000000,0.000000,0.000000,0.000000,0.000000,0.000000,0.000000,0.000000,1025,2.051400*8C"
        let g = try XCTUnwrap(StonexGeins.parse(line))
        XCTAssertFalse(g.isCompensating)
        XCTAssertEqual(1.14, g.tiltDeg, accuracy: 0.01)
        XCTAssertNil(StonexGeins.parse("@GEINS,1,2,3*00"))
        XCTAssertNil(StonexGeins.parse("@GEDOP,1.145,0.588,0.000,1.701,28*7C"))
    }

    /// 狀態位元判斷比照 Cube-a 7.2 AtGEINS.i()。
    func testTiltStateFollowsCubeStatusBits() {
        func g(_ status: Int, l1: Double = 2.0514) -> StonexGeins {
            StonexGeins(utcTime: "", tipLatDeg: 24, tipLonDeg: 120, tipHeightM: 80, tilt1Deg: 0, tilt2Deg: 0, headingDeg: 0, status: status, l1HeightM: l1)
        }
        XCTAssertEqual(.compensating, g(2).tiltState)
        XCTAssertEqual(.compensating, g(2 | 64).tiltState)
        XCTAssertEqual(.bubbleOnly, g(1025).tiltState)
        XCTAssertEqual(.bubbleOnly, g(2 | 1024).tiltState)
        XCTAssertEqual(.bubbleOnly, g(2 | 16).tiltState)
        XCTAssertEqual(.unavailable, g(2 | 128).tiltState)
        XCTAssertEqual(.unavailable, g(0).tiltState)
        XCTAssertEqual(.unavailable, g(2, l1: 0).tiltState)
        XCTAssertTrue(g(2 | 1024).isInitialized)
        XCTAssertFalse(g(1025).isInitialized)
        let nan = StonexGeins.parse("@GEINS,075120.40,nan,nan,nan,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,2,2.051400*00")
        XCTAssertEqual(.unavailable, nan?.tiltState)
    }
}
