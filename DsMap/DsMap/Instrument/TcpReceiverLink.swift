import Combine
import Foundation
import Gnss
import Network

/// Wi-Fi(TCP)GNSS 接收機連線:手機連上接收機的 Wi-Fi 熱點(或同一區網),以 TCP 收 NMEA、送 RTCM。
/// 用於只有傳統藍牙 SPP、沒有 BLE 的接收機(例如 Stonex S599)。
///
/// - 非使用者主動中斷時自動重連(指數退避,上限 10 秒)。
/// - 所有 Network 回呼與內部狀態皆在專屬序列佇列;`incoming`/`statePublisher` 於該佇列送出。
final class TcpReceiverLink: ReceiverLink {
    private static let tag = "TCP"
    /// 送出中尚未完成的位元組上限;超過時丟棄新資料(過期的 RTCM 無意義)。
    private static let maxPendingBytes = 64 * 1024

    private let host: String
    private let port: UInt16
    private let queue = DispatchQueue(label: "dsmap.tcp.link")

    private var connection: NWConnection?
    private var wantConnected = false
    private var reconnectAttempt = 0
    private var reconnectWork: DispatchWorkItem?
    private var pendingBytes = 0

    private let stateSubject = CurrentValueSubject<LinkState, Never>(.disconnected)
    private let incomingSubject = PassthroughSubject<Data, Never>()

    init(host: String, port: UInt16) {
        self.host = host
        self.port = port
    }

    var state: LinkState { stateSubject.value }
    var statePublisher: AnyPublisher<LinkState, Never> { stateSubject.eraseToAnyPublisher() }
    var incoming: AnyPublisher<Data, Never> { incomingSubject.eraseToAnyPublisher() }

    // MARK: - ReceiverLink

    func connect() async {
        queue.async { [self] in
            wantConnected = true
            reconnectAttempt = 0
            beginConnect()
        }
    }

    func write(_ data: Data) {
        queue.async { [self] in
            guard let connection, state == .receiving || state == .sending else { return }
            guard pendingBytes + data.count <= Self.maxPendingBytes else {
                dlog(Self.tag, "送出佇列過長,丟棄 \(data.count) bytes")
                return
            }
            pendingBytes += data.count
            connection.send(content: data, completion: .contentProcessed { [weak self] error in
                guard let self else { return }
                self.pendingBytes -= data.count
                if let error { dlog(Self.tag, "寫入失敗: \(error)") }
            })
        }
    }

    func disconnect() {
        queue.async { [self] in
            wantConnected = false
            reconnectWork?.cancel(); reconnectWork = nil
            teardown()
            stateSubject.send(.disconnected)
        }
    }

    // MARK: - 連線

    private func beginConnect() {
        guard wantConnected, let nwPort = NWEndpoint.Port(rawValue: port) else {
            stateSubject.send(.failed)
            return
        }
        teardown()
        stateSubject.send(.connecting)
        dlog(Self.tag, "連線 \(host):\(port)")

        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 8
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        let params = NWParameters(tls: nil, tcp: tcp)
        // 接收機熱點通常沒有網際網路,限定走 Wi-Fi,避免系統改走行動網路。
        params.requiredInterfaceType = .wifi
        #if DEBUG
        // 模擬器測試用:連本機的假接收機(loopback 不是 Wi-Fi 介面)
        if host == "127.0.0.1" { params.requiredInterfaceType = .loopback }
        #endif

        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        connection = conn
        conn.stateUpdateHandler = { [weak self, weak conn] newState in
            guard let self, let conn, conn === self.connection else { return }
            switch newState {
            case .ready:
                dlog(Self.tag, "已連線")
                self.reconnectAttempt = 0
                self.stateSubject.send(.receiving)
                self.receive(on: conn)
            case .waiting(let error):
                self.handleLost("等待中: \(error)")
            case .failed(let error):
                self.handleLost("失敗: \(error)")
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    private func receive(on conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self, weak conn] data, _, isComplete, error in
            guard let self, let conn, conn === self.connection else { return }
            if let data, !data.isEmpty { self.incomingSubject.send(data) }
            if let error {
                self.handleLost("接收錯誤: \(error)")
            } else if isComplete {
                self.handleLost("對方關閉連線")
            } else {
                self.receive(on: conn)
            }
        }
    }

    private func teardown() {
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        pendingBytes = 0
    }

    private func handleLost(_ reason: String) {
        dlog(Self.tag, reason)
        teardown()
        guard wantConnected else { stateSubject.send(.disconnected); return }
        scheduleReconnect()
    }

    private func scheduleReconnect() {
        reconnectWork?.cancel()
        stateSubject.send(.connecting)
        let delay = min(2.0 * pow(2.0, Double(reconnectAttempt)), 10)
        reconnectAttempt += 1
        dlog(Self.tag, "\(delay)s 後重連(第 \(reconnectAttempt) 次)")
        let work = DispatchWorkItem { [weak self] in self?.beginConnect() }
        reconnectWork = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }
}
