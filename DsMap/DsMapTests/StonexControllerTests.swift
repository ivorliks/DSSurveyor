import Combine
import Foundation
import Gnss
import XCTest
@testable import DsMap

/// 假的 Stonex 接收機:收到指令(`GET,…`/`SET,…`/`GETALL`)就照 `answer` 回 `@GNSS` 行,並記下收到的指令。
private final class FakeStonexLink: ReceiverLink {
    let stateSubject = CurrentValueSubject<LinkState, Never>(.disconnected)
    let incomingSubject = PassthroughSubject<Data, Never>()
    private(set) var sent: [String] = []
    /// 指令 → 回覆行(不含 `@GNSS,`);回空陣列代表不回(模擬沒收到)。
    var answer: (String) -> [String] = { _ in [] }

    var state: LinkState { stateSubject.value }
    var statePublisher: AnyPublisher<LinkState, Never> { stateSubject.eraseToAnyPublisher() }
    var incoming: AnyPublisher<Data, Never> { incomingSubject.eraseToAnyPublisher() }

    func connect() async { stateSubject.send(.receiving) }
    func disconnect() { stateSubject.send(.disconnected) }

    func write(_ data: Data) {
        let command = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        sent.append(command)
        let lines = answer(command)
        guard !lines.isEmpty else { return }
        let text = lines.map { "@GNSS,\($0)\r\n" }.joined()
        // 真實連線的回覆是非同步到達的
        DispatchQueue.main.async { self.incomingSubject.send(Data(text.utf8)) }
    }

    func send(_ raw: Data) { incomingSubject.send(raw) }
}

/// 模擬 S880 的回覆:讀密碼回 `password`(可設遮蔽的 ******)、驗證只接受 `accept`、其餘 GET 回固定值。
private func s880(password: String = "8888", accept: String = "8888") -> (String) -> [String] {
    let values = ["DEVICE.AVAILABLE_DATALINK": "BLUE|WIFI", "DEVICE.INFO.MODEL": "S880",
                  "DEVICE.INFO.SERIAL": "S8804A2500838", "GPS.INFO.MODEL": "UM980"]
    return { command in
        if command == "GET,DEVICE.TCPLINK.PASSWORD" { return ["GET,DEVICE.TCPLINK.PASSWORD,OK,\(password)"] }
        if command.hasPrefix("SET,DEVICE.TCPLINK.VERIFYPASSWD,") {
            let given = String(command.dropFirst("SET,DEVICE.TCPLINK.VERIFYPASSWD,".count))
            return [given == accept ? "SET,DEVICE.TCPLINK.VERIFYPASSWD,******,OK" : "SET,DEVICE.TCPLINK.VERIFYPASSWD,******,ERROR,5"]
        }
        if command == "GETALL" {
            return ["GET,DEVICE.SYS_MODE,OK,ROVER", "GET,GPS.ELE_MASK,OK,10", "GET,BLUETOOTH.MODEL,OK,BT"]
        }
        if command.hasPrefix("GET,") {
            let key = String(command.dropFirst(4))
            return ["GET,\(key),OK,\(values[key] ?? "")"]
        }
        return []
    }
}

/// Stonex 握手流程:密碼驗證、讀型號序號、GETALL、斷線重連後重新握手、@GERTCM 轉送。
@MainActor
final class StonexControllerTests: XCTestCase {
    private func makeController(_ link: FakeStonexLink, userPassword: String = "") -> StonexController {
        let c = StonexController(link: link)
        c.userPassword = { userPassword }
        return c
    }

    func testHandshakeReadsFactoryPasswordVerifiesAndLoadsInfo() async {
        let link = FakeStonexLink()
        link.answer = s880()
        let c = makeController(link)
        link.stateSubject.send(.receiving)
        await pump(until: { c.phase == .ready })
        XCTAssertEqual(true, c.passwordVerified)
        XCTAssertEqual("S880", c.info.model)
        XCTAssertEqual("S8804A2500838", c.info.serial)
        XCTAssertEqual("ROVER", c.info.sysMode)
        XCTAssertEqual("GET,DEVICE.TCPLINK.PASSWORD", link.sent.first)
        XCTAssertTrue(link.sent.contains("SET,DEVICE.TCPLINK.VERIFYPASSWD,8888"))
        XCTAssertEqual("GETALL", link.sent.last)
        XCTAssertFalse(c.busy)
    }

    /// 韌體回遮蔽的 ******:不能拿來驗證,略過驗證直接讀資訊。
    func testMaskedFactoryPasswordSkipsVerification() async {
        let link = FakeStonexLink()
        link.answer = s880(password: "******")
        let c = makeController(link)
        link.stateSubject.send(.receiving)
        await pump(until: { c.phase == .ready })
        XCTAssertNil(c.passwordVerified)
        XCTAssertFalse(link.sent.contains { $0.hasPrefix("SET,DEVICE.TCPLINK.VERIFYPASSWD") })
        XCTAssertEqual("S880", c.info.model)
    }

    /// 使用者設定的密碼錯誤:驗證失敗,但仍完成握手(讀得到資訊)。
    func testWrongUserPasswordReportsFailure() async {
        let link = FakeStonexLink()
        link.answer = s880(accept: "8888")
        let c = makeController(link, userPassword: "0000")
        link.stateSubject.send(.receiving)
        await pump(until: { c.phase == .ready })
        XCTAssertEqual(false, c.passwordVerified)
        XCTAssertFalse(link.sent.contains("GET,DEVICE.TCPLINK.PASSWORD"), "有設定密碼就不讀出廠密碼")
    }

    /// TCP 自動重連只送 .connecting:要重設狀態,連上後重新握手、重新驗證(驗證以連線為單位)。
    func testReconnectRepeatsHandshake() async {
        let link = FakeStonexLink()
        link.answer = s880()
        let c = makeController(link)
        link.stateSubject.send(.receiving)
        await pump(until: { c.phase == .ready })
        link.stateSubject.send(.connecting)
        await pump(until: { c.phase == .idle })
        XCTAssertNil(c.passwordVerified)
        link.stateSubject.send(.receiving)
        await pump(until: { c.phase == .ready })
        XCTAssertEqual(2, link.sent.filter { $0.hasPrefix("SET,DEVICE.TCPLINK.VERIFYPASSWD") }.count)
        XCTAssertEqual(true, c.passwordVerified)
    }

    /// 接收機轉送的 @GERTCM(二進位 RTCM 夾在文字流中)交給 onForwardedRtcm;NMEA 不影響。
    func testForwardedRtcmIsDelivered() async {
        let link = FakeStonexLink()
        let c = makeController(link)
        var received: [Data] = []
        c.onForwardedRtcm = { received.append($0) }
        let rtcm: [UInt8] = [0xD3, 0x00, 0x04, 0x3F, 0xD0, 0x0A, 0x0D, 0x11, 0x22, 0x33]
        var stream = Data("$GNGGA,1*00\r\n@GERTCM1021,\(rtcm.count),".utf8)
        stream.append(contentsOf: rtcm)
        stream.append(Data("\r\n".utf8))
        link.send(stream)
        await pump(until: { !received.isEmpty })
        XCTAssertEqual([Data(rtcm)], received)
        XCTAssertEqual(1, c.forwardedRtcmCount)
    }
}
