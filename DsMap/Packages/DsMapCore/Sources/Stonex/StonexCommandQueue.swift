import Foundation

/// 一條要送給接收機的指令。
public struct StonexCommand: Equatable, Sendable {
    /// 指令文字,不含 \r\n,例如 `SET,DEVICE.SYS_MODE,ROVER`。
    public var text: String
    /// 這條回 ERROR 時清空後面的佇列(Cube-a:DEVICE.REGI)。
    public var abortsQueueOnError: Bool

    public init(_ text: String, abortsQueueOnError: Bool = false) {
        self.text = text
        self.abortsQueueOnError = abortsQueueOnError
    }

    public static func get(_ key: String) -> StonexCommand { StonexCommand("GET,\(key)") }
    public static func set(_ key: String, _ params: String...) -> StonexCommand {
        StonexCommand((["SET", key] + params).joined(separator: ","), abortsQueueOnError: key == "DEVICE.REGI")
    }
    public static let getAll = StonexCommand("GETALL")
    public static let logAll = StonexCommand("LOGALL")

    /// 回覆是否就是這條指令的回覆。
    /// GETALL 沒有自己的回覆:回一連串 GET 行,最後一行是 `GET,BLUETOOTH.MODEL`。
    /// GET / SET 比對「動詞 + 鍵」:接收機回顯的參數可能被遮蔽(VERIFYPASSWD 回 `******`)。佇列一次只送一條,同鍵不會混淆。
    func isAnswered(by reply: StonexReply) -> Bool {
        if text == "GETALL" { return reply.command == "GET,BLUETOOTH.MODEL" }
        func head(_ s: String) -> String { s.split(separator: ",", maxSplits: 2, omittingEmptySubsequences: false).prefix(2).joined(separator: ",").uppercased() }
        return head(reply.command) == head(text)
    }
}

/// 指令的結果。
public enum StonexCommandResult: Equatable, Sendable {
    case ok(value: String)
    case error(code: String)
    /// 重送到上限仍沒回覆;佇列照樣繼續送下一條(比照 Cube-a)。
    case timedOut
    /// 前面有 `abortsQueueOnError` 的指令失敗,這條沒送。
    case cancelled
}

/// 序列化的指令佇列(比照 Cube-a):一次只送一條,等到對應的 `@GNSS,<指令>,OK/ERROR` 才送下一條;
/// 逾時(預設 5 秒)重送,最多送 3 次,仍沒回就跳過繼續。
///
/// 不自己計時,由呼叫端定期呼叫 `tick(now:)`,方便測試。非執行緒安全,請在同一個執行緒使用。
public final class StonexCommandQueue {
    public typealias Completion = (StonexCommand, StonexCommandResult) -> Void

    public let timeout: TimeInterval
    public let maxAttempts: Int
    private let send: (String) -> Void

    private struct Pending {
        var command: StonexCommand
        var completion: Completion?
    }

    private var queue: [Pending] = []
    private var inFlight: Pending?
    private var sentAt: Date = .distantPast
    private var attempts = 0

    /// 收到的所有 GET 回覆(含 GETALL 與主動輪詢)。鍵是 GET 的 KEY。
    public private(set) var values: [String: String] = [:]

    public init(timeout: TimeInterval = 5, maxAttempts: Int = 3, send: @escaping (String) -> Void) {
        self.timeout = timeout
        self.maxAttempts = maxAttempts
        self.send = send
    }

    public var isIdle: Bool { inFlight == nil && queue.isEmpty }
    public var pendingCount: Int { queue.count + (inFlight == nil ? 0 : 1) }
    public var current: StonexCommand? { inFlight?.command }

    public func enqueue(_ commands: [StonexCommand], now: Date = Date(), completion: Completion? = nil) {
        queue += commands.map { Pending(command: $0, completion: completion) }
        startNextIfIdle(now: now)
    }

    /// 收到接收機的一行文字;不是 `@GNSS` 回覆就忽略。
    public func handle(line: String, now: Date = Date()) {
        // 傳壞的行(有校驗碼但對不上)當作沒收到,靠逾時重送
        guard StonexChecksum.isValid(line), let reply = StonexReply.parse(line) else { return }
        if let key = reply.getKey, reply.status == .ok { values[key] = reply.value }
        guard let pending = inFlight, pending.command.isAnswered(by: reply) else { return }
        inFlight = nil
        switch reply.status {
        case .ok:
            pending.completion?(pending.command, .ok(value: reply.value))
        case .error(let code):
            pending.completion?(pending.command, .error(code: code))
            if pending.command.abortsQueueOnError { cancelAll() }
        }
        startNextIfIdle(now: now)
    }

    public func tick(now: Date = Date()) {
        guard let pending = inFlight, now.timeIntervalSince(sentAt) >= timeout else { return }
        if attempts < maxAttempts {
            transmit(now: now)
        } else {
            inFlight = nil
            pending.completion?(pending.command, .timedOut)
            startNextIfIdle(now: now)
        }
    }

    /// 斷線時呼叫:清掉所有待送指令(結果為 cancelled)。
    public func cancelAll() {
        let all = (inFlight.map { [$0] } ?? []) + queue
        inFlight = nil
        queue.removeAll()
        for p in all { p.completion?(p.command, .cancelled) }
    }

    private func startNextIfIdle(now: Date) {
        guard inFlight == nil, !queue.isEmpty else { return }
        inFlight = queue.removeFirst()
        attempts = 0
        transmit(now: now)
    }

    private func transmit(now: Date) {
        guard let pending = inFlight else { return }
        attempts += 1
        sentAt = now
        send(pending.command.text + "\r\n")
    }
}
