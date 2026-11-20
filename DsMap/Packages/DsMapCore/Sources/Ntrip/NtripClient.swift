import Combine
import Foundation
import Gnss
import Network

/// NTRIP(Networked Transport of RTCM via Internet Protocol)client,向 caster 索取 RTCM 差分改正資料。
///
/// 協定行為已對照真實 caster(Geo++ GNSMART)實測:
/// 1. 送出 `GET /{mountpoint} HTTP/1.1` 帶 Basic 認證。
/// 2. 成功回應是 NTRIP1 風格的 `ICY 200 OK\r\n\r\n`(非標準 HTTP 狀態列)。
/// 3. VRS 掛載點在收到 rover 的 GGA 前不送 RTCM,連線後須呼叫 `sendGga` 並定期重送。
///
/// 自動重連:成功收過資料後若連線意外中斷(caster 斷線、網路切換等),會以指數退避自動重連
/// (預設 2、4、8、16 秒,之後每 30 秒),期間狀態為 `.connecting`,直到呼叫 `disconnect()`。
/// 首次連線就失敗(帳密/掛載點錯誤、連不上)不重試,直接回報 `.failed`。
///
/// NTRIP 2.0 caster 若回 `Transfer-Encoding: chunked`,資料流先解 chunk 才是 RTCM(見 `ChunkedDecoder`)。
/// 交握後超過 `stallTimeout` 秒沒收到任何資料(4G 死角、NAT 逾時,socket 卻沒斷)視為中斷並自動重連。
///
/// 所有狀態於內部序列佇列處理;`rtcmData`/`statePublisher` 於該佇列送出。
public final class NtripClient {
    private static let handshakeTimeout: TimeInterval = 8
    private let stallTimeout: TimeInterval
    private let reconnectBaseDelay: TimeInterval
    private let reconnectMaxDelay: TimeInterval

    private let queue = DispatchQueue(label: "dsmap.ntrip")
    private let stateSubject = CurrentValueSubject<LinkState, Never>(.disconnected)
    private let rtcmSubject = PassthroughSubject<Data, Never>()

    private var connection: NWConnection?
    private var handshakeBuffer = Data()
    private var handshakeDone = false
    private var timeoutWork: DispatchWorkItem?
    /// 每次 connect 遞增,舊連線的殘留回呼以此判斷是否已過期。
    private var generation = 0
    /// 最近一次 `connect` 的設定,自動重連沿用。
    private var config: NtripConfig?
    /// 本次連線曾交握成功;之後的中斷才自動重連。
    private var autoReconnect = false
    private var reconnectAttempt = 0
    private var reconnectWork: DispatchWorkItem?
    /// 回應為 chunked 時的解碼器;nil 代表資料直接是 RTCM。
    private var chunked: ChunkedDecoder?
    private var lastDataAt = Date.distantPast

    public init(reconnectBaseDelay: TimeInterval = 2, reconnectMaxDelay: TimeInterval = 30, stallTimeout: TimeInterval = 15) {
        self.reconnectBaseDelay = reconnectBaseDelay
        self.reconnectMaxDelay = reconnectMaxDelay
        self.stallTimeout = stallTimeout
    }

    public var state: LinkState { stateSubject.value }
    public var statePublisher: AnyPublisher<LinkState, Never> { stateSubject.eraseToAnyPublisher() }
    /// 交握完成後收到的原始 RTCM 位元組(多播)。
    public var rtcmData: AnyPublisher<Data, Never> { rtcmSubject.eraseToAnyPublisher() }

    /// 開始連線;結果由 `state` 反映(`.connecting` → `.receiving` 或 `.failed`)。
    public func connect(_ config: NtripConfig) {
        queue.async { [self] in
            // 等待自動重連中:改用新設定立即重連。
            if reconnectWork != nil {
                cancelReconnect()
                autoReconnect = false
            } else if stateSubject.value == .connecting || stateSubject.value == .receiving {
                return
            }
            self.config = config
            reconnectAttempt = 0
            open(config)
        }
    }

    private func open(_ config: NtripConfig) {
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: config.port)) else {
            stateSubject.send(.failed)
            return
        }
        generation += 1
        let gen = generation
        handshakeBuffer = Data()
        handshakeDone = false
        stateSubject.send(.connecting)

        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        let params = NWParameters(tls: nil, tcp: tcp)
        if config.avoidWifi { params.prohibitedInterfaceTypes = [.wifi] }
        let conn = NWConnection(host: NWEndpoint.Host(config.host), port: port, using: params)
        connection = conn
        conn.stateUpdateHandler = { [weak self] newState in
            self?.queue.async { self?.handleConnectionState(newState, gen: gen, config: config) }
        }
        conn.start(queue: queue)

        let work = DispatchWorkItem { [weak self] in
            guard let self, gen == self.generation, !self.handshakeDone else { return }
            Self.log("connect 失敗:交握逾時")
            self.fail()
        }
        timeoutWork = work
        queue.asyncAfter(deadline: .now() + Self.handshakeTimeout, execute: work)
    }

    /// 送出目前概略位置(GGA);VRS 掛載點需要定期呼叫才會持續收到修正資料。
    public func sendGga(_ ggaSentence: String) {
        queue.async { [self] in
            guard let conn = connection, handshakeDone else { return }
            let line = ggaSentence.hasSuffix("\r\n") ? ggaSentence : ggaSentence + "\r\n"
            conn.send(content: Data(line.utf8), completion: .contentProcessed { [weak self] error in
                if let error {
                    Self.log("送出 GGA 失敗:\(error)")
                    self?.queue.async { self?.connectionLost(.disconnected) }
                }
            })
        }
    }

    public func disconnect() {
        queue.async { [self] in
            autoReconnect = false
            cancelReconnect()
            disconnectLocked(newState: .disconnected)
        }
    }

    // MARK: - private (皆在 queue 上執行)

    private func handleConnectionState(_ newState: NWConnection.State, gen: Int, config: NtripConfig) {
        guard gen == generation else { return }
        switch newState {
        case .ready:
            let request = Data(buildRequest(config).utf8)
            connection?.send(content: request, completion: .contentProcessed { [weak self] error in
                if let error {
                    Self.log("connect 失敗:送出請求 - \(error)")
                    self?.queue.async { if gen == self?.generation { self?.fail() } }
                }
            })
            receiveLoop(gen: gen)
        case .failed(let error):
            Self.log("connect 失敗:\(error)")
            fail()
        case .waiting(let error):
            // 連線被拒/無網路時 NWConnection 進入 waiting 並持續重試;此處視為失敗(曾連上過則由自動重連接手)。
            Self.log("connect 失敗:\(error)")
            fail()
        default:
            break
        }
    }

    private func receiveLoop(gen: Int) {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, isComplete, error in
            self?.queue.async {
                guard let self, gen == self.generation else { return }
                if let data, !data.isEmpty { self.handleIncoming(data) }
                if error != nil || isComplete {
                    if !self.handshakeDone { self.fail() } else { self.connectionLost(.disconnected) }
                    return
                }
                guard self.connection != nil else { return }
                self.receiveLoop(gen: gen)
            }
        }
    }

    private func handleIncoming(_ data: Data) {
        lastDataAt = Date()
        if handshakeDone {
            emit(data)
            return
        }
        // 交握階段:累積到表頭結束(\r\n\r\n 或 \n\n)才判斷,表頭之後的位元組屬於 RTCM,不可丟棄。
        handshakeBuffer.append(data)
        guard let end = Self.headerEnd(in: handshakeBuffer) else {
            if handshakeBuffer.count >= 4096 { fail() }
            return
        }
        let header = String(decoding: handshakeBuffer[0..<end], as: UTF8.self)
        let rest = handshakeBuffer[end...]
        handshakeBuffer = Data()
        guard isSuccessResponse(header) else {
            Self.log("connect 失敗:caster 回應非成功狀態 - \(header.split(whereSeparator: \.isNewline).first ?? "")")
            fail()
            return
        }
        handshakeDone = true
        autoReconnect = true
        reconnectAttempt = 0
        timeoutWork?.cancel()
        chunked = Self.isChunked(header) ? ChunkedDecoder() : nil
        if chunked != nil { Self.log("caster 使用 chunked 傳輸") }
        stateSubject.send(.receiving)
        scheduleStallCheck(gen: generation)
        if !rest.isEmpty { emit(Data(rest)) }
    }

    private func emit(_ data: Data) {
        guard var decoder = chunked else { rtcmSubject.send(data); return }
        let payload = decoder.feed(data)
        chunked = decoder
        if decoder.failed {
            Self.log("chunked 格式錯誤,重新連線")
            connectionLost(.disconnected)
            return
        }
        if !payload.isEmpty { rtcmSubject.send(payload) }
    }

    /// 每 5 秒檢查一次;超過 `stallTimeout` 沒資料就當作中斷。
    private func scheduleStallCheck(gen: Int) {
        queue.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, gen == self.generation, self.handshakeDone else { return }
            if Date().timeIntervalSince(self.lastDataAt) > self.stallTimeout {
                Self.log("超過 \(Int(self.stallTimeout)) 秒沒有資料,重新連線")
                self.connectionLost(.disconnected)
                return
            }
            self.scheduleStallCheck(gen: gen)
        }
    }

    static func isChunked(_ header: String) -> Bool {
        header.split(whereSeparator: \.isNewline).contains { line in
            let parts = line.split(separator: ":", maxSplits: 1)
            return parts.count == 2 && parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "transfer-encoding"
                && parts[1].lowercased().contains("chunked")
        }
    }

    /// 表頭結束位置(含結尾空行之後的索引);找不到回傳 nil。
    static func headerEnd(in data: Data) -> Int? {
        let bytes = [UInt8](data)
        let crlf2: [UInt8] = [13, 10, 13, 10]
        let lf2: [UInt8] = [10, 10]
        var best: Int?
        for pattern in [crlf2, lf2] {
            guard bytes.count >= pattern.count else { continue }
            for i in 0...(bytes.count - pattern.count) where Array(bytes[i..<(i + pattern.count)]) == pattern {
                let e = i + pattern.count
                if best == nil || e < best! { best = e }
                break
            }
        }
        return best
    }

    private func fail() {
        connectionLost(.failed)
    }

    /// 連線意外結束:曾交握成功就排程重連(狀態維持 `.connecting`),否則以 `newState` 結束。
    private func connectionLost(_ newState: LinkState) {
        guard autoReconnect, let config else {
            disconnectLocked(newState: newState)
            return
        }
        disconnectLocked(newState: .connecting)
        let delay = min(reconnectMaxDelay, reconnectBaseDelay * pow(2, Double(reconnectAttempt)))
        reconnectAttempt += 1
        Self.log("連線中斷,\(delay) 秒後第 \(reconnectAttempt) 次重連")
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.reconnectWork != nil else { return }
            self.reconnectWork = nil
            self.open(config)
        }
        reconnectWork = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cancelReconnect() {
        reconnectWork?.cancel()
        reconnectWork = nil
    }

    private func disconnectLocked(newState: LinkState) {
        timeoutWork?.cancel()
        timeoutWork = nil
        generation += 1
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        handshakeDone = false
        handshakeBuffer = Data()
        chunked = nil
        stateSubject.send(newState)
    }

    private static func log(_ message: String) {
        FileHandle.standardError.write(Data("[NtripClient] \(message)\n".utf8))
    }
}

/// 組出 NTRIP v2 請求(含 Basic 認證表頭);純函式方便單元測試。
func buildRequest(_ config: NtripConfig) -> String {
    let credentials = Data("\(config.username):\(config.password)".utf8).base64EncodedString()
    return "GET /\(config.mountpoint) HTTP/1.1\r\n" +
        "Host: \(config.host):\(config.port)\r\n" +
        "User-Agent: \(config.userAgent)\r\n" +
        "Authorization: Basic \(credentials)\r\n" +
        "Accept: */*\r\n" +
        "Ntrip-Version: Ntrip/2.0\r\n" +
        "\r\n"
}

/// 判斷 caster 回應是否成功:接受 `ICY 200`(NTRIP1)與 `HTTP/1.x 200`;
/// `SOURCETABLE 200 OK`(掛載點名稱錯誤)視為失敗。
func isSuccessResponse(_ header: String) -> Bool {
    guard let first = header.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).first else { return false }
    let firstLine = first.trimmingCharacters(in: .whitespaces)
    return firstLine.hasPrefix("ICY 200") || firstLine.hasPrefix("HTTP/1.1 200") || firstLine.hasPrefix("HTTP/1.0 200")
}

/// HTTP/1.1 chunked 傳輸解碼(NTRIP 2.0):`<長度 16 進位>[;擴充]\r\n<資料>\r\n` 重複,長度 0 結束。
/// 可分段餵入,chunk 長度行、資料、結尾 CRLF 都可能被切在兩次接收之間。
struct ChunkedDecoder {
    private enum Phase { case size, data(remaining: Int), dataEnd, done }
    private var phase = Phase.size
    private var line: [UInt8] = []
    /// 格式錯誤(長度不是 16 進位、長度行過長、資料後不是 CRLF)。
    private(set) var failed = false

    mutating func feed(_ data: Data) -> Data {
        var out = Data()
        var i = data.startIndex
        while i < data.endIndex, !failed {
            switch phase {
            case .size:
                let b = data[i]; i += 1
                if b == 10 {
                    let text = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    line.removeAll()
                    if text.isEmpty { continue } // 容忍多出的空行
                    guard let n = Int(text.split(separator: ";").first.map(String.init) ?? "", radix: 16), n >= 0 else { failed = true; break }
                    phase = n == 0 ? .done : .data(remaining: n)
                } else {
                    line.append(b)
                    if line.count > 64 { failed = true }
                }
            case .data(let remaining):
                let take = min(remaining, data.endIndex - i)
                out.append(data[i..<(i + take)])
                i += take
                phase = remaining - take == 0 ? .dataEnd : .data(remaining: remaining - take)
            case .dataEnd:
                let b = data[i]; i += 1
                if b == 13 { continue }
                if b == 10 { phase = .size } else { failed = true }
            case .done:
                i = data.endIndex
            }
        }
        return out
    }
}
