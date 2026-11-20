import Combine
import Foundation
import Network
import XCTest
import Gnss
@testable import Ntrip

final class NtripHelperTests: XCTestCase {
    private let config = NtripConfig(host: "caster.example", port: 2101, mountpoint: "MP01", username: "user", password: "pass")

    func testBuildRequestContainsMountpointHostAndBasicAuth() {
        let request = buildRequest(config)
        XCTAssertTrue(request.hasPrefix("GET /MP01 HTTP/1.1\r\n"))
        XCTAssertTrue(request.contains("Host: caster.example:2101\r\n"))
        XCTAssertTrue(request.contains("Ntrip-Version: Ntrip/2.0\r\n"))
        XCTAssertTrue(request.hasSuffix("\r\n\r\n"))
        let auth = Data("user:pass".utf8).base64EncodedString()
        XCTAssertTrue(request.contains("Authorization: Basic \(auth)\r\n"))
    }

    func testIsSuccessResponseAcceptsIcy() {
        XCTAssertTrue(isSuccessResponse("ICY 200 OK\r\n\r\n"))
    }

    func testIsSuccessResponseAcceptsStandardHttp() {
        XCTAssertTrue(isSuccessResponse("HTTP/1.1 200 OK\r\nServer: foo\r\n\r\n"))
        XCTAssertTrue(isSuccessResponse("HTTP/1.0 200 OK\r\n\r\n"))
    }

    func testIsSuccessResponseRejectsSourcetableAndErrors() {
        XCTAssertFalse(isSuccessResponse("SOURCETABLE 200 OK\r\nContent-Length: 10\r\n\r\n"))
        XCTAssertFalse(isSuccessResponse("HTTP/1.1 401 Unauthorized\r\n\r\n"))
        XCTAssertFalse(isSuccessResponse(""))
    }

    func testHeaderEndFindsBlankLine() {
        XCTAssertEqual(14, NtripClient.headerEnd(in: Data("ICY 200 OK\r\n\r\nXYZ".utf8)))
        XCTAssertEqual(4, NtripClient.headerEnd(in: Data("OK\n\nXYZ".utf8)))
        XCTAssertNil(NtripClient.headerEnd(in: Data("ICY 200 OK\r\n".utf8)))
    }
}

/// 以本機 NWListener 模擬 caster,驗證交握、表頭後緊跟的 RTCM 位元組不遺失、GGA 回送與失敗路徑。
final class NtripClientLoopbackTests: XCTestCase {
    private var listener: NWListener!
    private var serverConn: NWConnection?
    private let queue = DispatchQueue(label: "test.caster")
    private var receivedByServer = Data()
    private var receivedExpectation: XCTestExpectation?

    /// - Returns: 監聽埠。`reply` 在收到請求後回送給 client 的位元組。
    private func startServer(reply: Data) throws -> UInt16 {
        listener = try NWListener(using: .tcp, on: .any)
        let ready = expectation(description: "listener ready")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.newConnectionHandler = { [weak self] conn in
            guard let self else { return }
            self.serverConn = conn
            conn.start(queue: self.queue)
            var sentReply = false
            func loop() {
                conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, done, err in
                    if let data, !data.isEmpty {
                        self.receivedByServer.append(data)
                        if !sentReply {
                            sentReply = true
                            conn.send(content: reply, completion: .contentProcessed { _ in })
                        }
                        self.receivedExpectation?.fulfill()
                    }
                    if !done && err == nil { loop() }
                }
            }
            loop()
        }
        listener.start(queue: queue)
        wait(for: [ready], timeout: 5)
        return listener.port!.rawValue
    }

    override func tearDown() {
        listener?.cancel()
        serverConn?.cancel()
    }

    private func waitForState(_ client: NtripClient, _ target: LinkState, timeout: TimeInterval = 5) {
        let e = expectation(description: "state \(target)")
        var bag = Set<AnyCancellable>()
        client.statePublisher.sink { if $0 == target { e.fulfill() } }.store(in: &bag)
        wait(for: [e], timeout: timeout)
    }

    func testHandshakeSucceedsAndRtcmAfterHeaderIsNotLost() throws {
        let rtcmPrefix: [UInt8] = [0xD3, 0x00, 0x13]
        let port = try startServer(reply: Data("ICY 200 OK\r\n\r\n".utf8) + Data(rtcmPrefix))
        let client = NtripClient()
        var got = Data()
        var bag = Set<AnyCancellable>()
        let rtcm = expectation(description: "rtcm")
        client.rtcmData.sink { got.append($0); if got.count >= 3 { rtcm.fulfill() } }.store(in: &bag)

        client.connect(NtripConfig(host: "127.0.0.1", port: Int(port), mountpoint: "MP", username: "u", password: "p"))
        waitForState(client, .receiving)
        wait(for: [rtcm], timeout: 5)
        XCTAssertEqual(Data(rtcmPrefix), got)
        XCTAssertTrue(String(decoding: receivedByServer, as: UTF8.self).hasPrefix("GET /MP HTTP/1.1"))
        client.disconnect()
        waitForState(client, .disconnected)
    }

    func testSendGggIsDeliveredToCaster() throws {
        let port = try startServer(reply: Data("ICY 200 OK\r\n\r\n".utf8))
        let client = NtripClient()
        client.connect(NtripConfig(host: "127.0.0.1", port: Int(port), mountpoint: "MP", username: "u", password: "p"))
        waitForState(client, .receiving)

        receivedExpectation = expectation(description: "gga received")
        receivedExpectation?.assertForOverFulfill = false
        client.sendGga("$GPGGA,000000.00,2503.0000,N,12130.0000,E,1,08,1.0,10.0,M,0.0,M,,*00")
        wait(for: [receivedExpectation!], timeout: 5)
        XCTAssertTrue(String(decoding: receivedByServer, as: UTF8.self).contains("$GPGGA,"))
        client.disconnect()
    }

    func testSourcetableResponseFails() throws {
        let port = try startServer(reply: Data("SOURCETABLE 200 OK\r\nContent-Length: 0\r\n\r\n".utf8))
        let client = NtripClient()
        client.connect(NtripConfig(host: "127.0.0.1", port: Int(port), mountpoint: "WRONG", username: "u", password: "p"))
        waitForState(client, .failed)
    }

    func testReconnectsAutomaticallyAfterCasterDrops() throws {
        let port = try startServer(reply: Data("ICY 200 OK\r\n\r\n".utf8))
        let client = NtripClient(reconnectBaseDelay: 0.3)
        client.connect(NtripConfig(host: "127.0.0.1", port: Int(port), mountpoint: "MP", username: "u", password: "p"))
        waitForState(client, .receiving)
        let first = serverConn

        serverConn?.cancel()
        waitForState(client, .connecting)
        waitForState(client, .receiving)
        XCTAssertFalse(first === serverConn, "應該是 caster 收到的新連線")
        client.disconnect()
        waitForState(client, .disconnected)
    }

    func testDisconnectDuringReconnectWaitStopsRetrying() throws {
        let port = try startServer(reply: Data("ICY 200 OK\r\n\r\n".utf8))
        let client = NtripClient(reconnectBaseDelay: 0.3)
        client.connect(NtripConfig(host: "127.0.0.1", port: Int(port), mountpoint: "MP", username: "u", password: "p"))
        waitForState(client, .receiving)
        let first = serverConn

        serverConn?.cancel()
        waitForState(client, .connecting)
        client.disconnect()
        waitForState(client, .disconnected)

        let settle = expectation(description: "settle")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { settle.fulfill() }
        wait(for: [settle], timeout: 2)
        XCTAssertEqual(.disconnected, client.state)
        XCTAssertTrue(first === serverConn, "使用者中斷後不應再重連")
    }

    func testConnectionRefusedFails() {
        let client = NtripClient()
        // 保留埠 1 通常無人監聽。
        client.connect(NtripConfig(host: "127.0.0.1", port: 1, mountpoint: "MP", username: "u", password: "p"))
        waitForState(client, .failed, timeout: 10)
    }
}

final class ChunkedDecoderTests: XCTestCase {
    func testDecodesChunksSplitAnywhere() {
        let payload = Data((0..<300).map { UInt8($0 % 256) })
        var wire = Data("12c\r\n".utf8) // 300
        wire.append(payload)
        wire.append(Data("\r\n5;ext=1\r\nABCDE\r\n0\r\n\r\n".utf8))
        var expected = payload
        expected.append(Data("ABCDE".utf8))
        // 每次只餵 1～7 個位元組,長度行與結尾 CRLF 都會被切開
        var d = ChunkedDecoder()
        var out = Data()
        var i = 0, step = 1
        while i < wire.count {
            let end = min(i + step, wire.count)
            out.append(d.feed(wire.subdata(in: i..<end)))
            i = end
            step = step % 7 + 1
        }
        XCTAssertFalse(d.failed)
        XCTAssertEqual(expected, out)
    }

    func testFlagsMalformedSize() {
        var d = ChunkedDecoder()
        _ = d.feed(Data("zz\r\n".utf8))
        XCTAssertTrue(d.failed)
    }

    func testDetectsChunkedHeader() {
        XCTAssertTrue(NtripClient.isChunked("HTTP/1.1 200 OK\r\nNtrip-Version: Ntrip/2.0\r\nTransfer-Encoding: chunked\r\n\r\n"))
        XCTAssertFalse(NtripClient.isChunked("ICY 200 OK\r\n\r\n"))
    }
}
