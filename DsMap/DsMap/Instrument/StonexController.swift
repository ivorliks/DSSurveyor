import Combine
import Foundation
import Gnss
import Observation
import Stonex

/// Stonex 接收機的指令控制(Wi-Fi TCP 192.168.10.1:9000,S880/S599 等)。
///
/// - 連上後自動握手:讀出出廠 Wi-Fi 密碼並驗證(SET 指令要先驗證)、讀型號序號、GETALL。握手只送 GET 與密碼驗證,不改接收機設定。
/// - 「設為移動站」等會改設定的指令,只在使用者按下時才送。
/// - 接收機轉送的 `@GERTCM1021/1023`(接收機自己連 CORS 時)交給 `onForwardedRtcm`,接進廣播座標。
/// 須在主執行緒使用。
@MainActor
@Observable
final class StonexController {
    enum Phase: Equatable {
        case idle
        case handshaking
        case ready
        /// 握手沒有任何回覆:多半不是 Stonex 接收機。
        case noResponse
    }

    struct LogEntry: Identifiable, Equatable {
        let id = UUID()
        let at: Date
        let text: String
        let isError: Bool
    }

    private(set) var phase: Phase = .idle
    private(set) var info = StonexReceiverInfo(values: [:])
    private(set) var passwordVerified: Bool?
    private(set) var busy = false
    /// 最近的指令結果(最新在前,最多 40 筆)。
    private(set) var log: [LogEntry] = []
    private(set) var forwardedRtcmCount = 0
    /// 最近一筆 @GEINS 的 l1Height(地面到 L1 相位中心)與收到時間。
    private(set) var l1Height: Double?
    @ObservationIgnored private var l1HeightAt: Date = .distantPast
    /// 最近一筆 @GEINS 與收到時間(5 Hz,不觸發畫面更新)。
    @ObservationIgnored private var geins: StonexGeins?
    @ObservationIgnored private var geinsAt: Date = .distantPast
    /// 最近 @GEINS 的傾斜狀態(4 秒內沒收到為 nil,比照 Cube-a);只在改變時更新。
    private(set) var tiltState: StonexGeins.TiltState?
    /// 傾斜不可用時給使用者的提示(比照 Cube-a SensorStateUtils)。
    private(set) var tiltHint: String?
    /// 最近 @GEINS 的狀態碼(診斷用,只在改變時更新)。
    private(set) var tiltStatusCode: Int?
    var tiltCompensating: Bool { tiltState == .compensating }
    /// 最近 @GEINS 的桿子傾角(整數度,不論能否補償);沒有 IMU 資料為 nil。只在整數度改變時更新。
    private(set) var poleTiltDeg: Int?

    /// 桿子傾斜但接收機不能補償時的阻擋訊息(比照 Cube-a 擋下傾斜記錄);可以記錄回傳 nil。
    /// 補償中但 @GEINS 超過 1 秒沒更新(Wi-Fi 抖動)時也擋下:這時定位已退回天線位置,不能當桿尖存。
    func tiltBlockReason(maxUncompensatedDeg: Int = 3, now: Date = Date()) -> String? {
        guard let state = tiltState else { return nil }
        if state == .compensating {
            return activeTilt(now: now) == nil ? String(localized: "傾斜資料中斷,等待接收機恢復…") : nil
        }
        guard let t = poleTiltDeg, t > maxUncompensatedDeg else { return nil }
        return String(localized: "桿子傾斜 \(t)° 但沒有傾斜補償,請把桿子立直")
    }

    /// 傾斜補償中的最新 @GEINS;太舊(> 1 秒)或補償不可用回傳 nil。
    func activeTilt(now: Date = Date()) -> StonexGeins? {
        guard let g = geins, g.isCompensating, now.timeIntervalSince(geinsAt) < 1 else { return nil }
        return g
    }

    /// 接收機天線高 − App 儀器高(公尺)。傾斜補償用接收機的天線高算桿尖,兩者不同時桿尖會偏。不知道時回傳 nil。
    func antennaHeightMismatchM(userHeightM: Double) -> Double? {
        if let g = geins, Date().timeIntervalSince(geinsAt) < 5, let pco = info.model.flatMap({ StonexAntenna.knownPhaseCenterOffsetM[$0] }) {
            return g.l1HeightM - pco - userHeightM
        }
        return info.antennaHeightM.map { $0 - userHeightM }
    }

    /// 天線相位中心偏移(公尺):優先用接收機即時回報的 l1Height − 接收機天線高;沒有就查已知型號;都沒有回傳 nil。
    var phaseCenterOffsetM: Double? {
        if let l1 = l1Height, Date().timeIntervalSince(l1HeightAt) < 5, let ant = info.antennaHeightM {
            let pco = l1 - ant
            if (-0.05...0.3).contains(pco) { return pco }
        }
        return info.model.flatMap { StonexAntenna.knownPhaseCenterOffsetM[$0] }
    }

    @ObservationIgnored var onForwardedRtcm: ((Data) -> Void)?
    /// 使用者設定的 Wi-Fi 指令密碼;空白時先向接收機讀出廠密碼。
    @ObservationIgnored var userPassword: () -> String = { "" }

    @ObservationIgnored private let link: ReceiverLink
    /// 解多工與 @GEINS 解析在背景佇列做(整條原始串流逐位元組處理),只把結果送回主執行緒;`demux` 只在此佇列存取。
    @ObservationIgnored private let demux = StonexStreamDemux()
    @ObservationIgnored private let parseQueue = DispatchQueue(label: "dsmap.stonex.parse")
    @ObservationIgnored private var queue: StonexCommandQueue!
    @ObservationIgnored private var bag = Set<AnyCancellable>()
    @ObservationIgnored private var anyReply = false

    init(link: ReceiverLink) {
        self.link = link
        queue = StonexCommandQueue { [weak link] text in link?.write(Data(text.utf8)) }
        link.incoming
            .receive(on: parseQueue)
            .compactMap { [demux] data in Self.parse(data, demux: demux) }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] parsed in self?.ingest(parsed) }
            .store(in: &bag)
        link.statePublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self else { return }
                if state == .receiving, self.phase == .idle { self.handshake() }
                // TCP 自動重連時只會送 .connecting:也要重設,連上後重新握手、驗證密碼(驗證以連線為單位)。
                if state == .disconnected || state == .failed || state == .connecting {
                    self.queue.cancelAll()
                    self.parseQueue.async { [demux = self.demux] in demux.reset() }
                    self.phase = .idle
                    self.passwordVerified = nil
                    self.busy = false
                    self.geins = nil
                    self.tiltState = nil
                    self.tiltHint = nil
                    self.poleTiltDeg = nil
                }
            }
            .store(in: &bag)
        Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()
            .sink { [weak self] now in self?.tick(now) }
            .store(in: &bag)
    }

    /// 握手:密碼驗證(使用者設定的,或先讀出廠密碼)→ 型號、序號、可用資料鏈 → GETALL。
    func handshake() {
        guard queue.isIdle else { return }
        phase = .handshaking
        anyReply = false
        busy = true
        passwordVerified = nil
        let password = userPassword()
        if !password.isEmpty {
            verify(password)
            enqueueInfo()
            return
        }
        queue.enqueue([StonexCommands.readTcpPassword]) { [weak self] cmd, result in
            guard let self else { return }
            self.record(cmd, result, hideValue: true)
            // 有些韌體回遮蔽的 ******,不能拿來驗證
            if case .ok(let pw) = result, !pw.isEmpty, pw.contains(where: { $0 != "*" }) { self.verify(pw) }
            self.enqueueInfo()
        }
    }

    private func verify(_ password: String) {
        queue.enqueue([StonexCommands.verifyPassword(password)]) { [weak self] cmd, result in
            self?.record(cmd, result, mask: true)
            if case .ok = result { self?.passwordVerified = true } else { self?.passwordVerified = false }
        }
    }

    private func enqueueInfo() {
        queue.enqueue(StonexCommands.handshake) { [weak self] cmd, result in
            guard let self else { return }
            self.record(cmd, result)
            if cmd == .getAll { self.finishBatch(handshake: true) }
        }
    }

    /// 設為移動站、資料鏈用 App 的 NTRIP(手簿網絡)。
    func applyRover(antennaVerticalM: Double?, elevationMaskDeg: Int) {
        run(StonexCommands.roverWithAppNtrip(antennaVerticalM: antennaVerticalM, elevationMaskDeg: elevationMaskDeg))
    }

    func refresh() { run([.getAll]) }

    /// 開啟傾斜補償:IMU 5 Hz + 天線高(比照 Cube-a)。
    func enableTilt(antennaVerticalM: Double) {
        run(StonexCommands.enableTilt(antennaVerticalM: antennaVerticalM))
    }

    /// 只設定接收機天線高(傾斜補償用),送完讀回確認。
    func applyAntennaHeight(verticalM: Double) {
        run(StonexCommands.antennaHeight(verticalM: verticalM) + [.get("DEVICE.ANT_HEIGHT")])
    }

    private func run(_ commands: [StonexCommand]) {
        guard queue.isIdle else { return }
        busy = true
        let last = commands.last
        queue.enqueue(commands) { [weak self] cmd, result in
            guard let self else { return }
            self.record(cmd, result)
            if cmd == last { self.finishBatch(handshake: false) }
        }
    }

    private func finishBatch(handshake: Bool) {
        busy = false
        info = StonexReceiverInfo(values: queue.values)
        if handshake { phase = anyReply ? .ready : .noResponse }
    }

    /// 背景解析的結果:NMEA 等其他語句已丟掉(定位由 GnssPositionTracker 另外解析)。
    struct Parsed {
        var replies: [String] = []
        var geins: StonexGeins?
        var forwardedRtcm: [Data] = []
    }

    /// 在 `parseQueue` 上執行。沒有需要主執行緒處理的內容時回傳 nil(大多數封包只有 NMEA)。
    nonisolated private static func parse(_ data: Data, demux: StonexStreamDemux) -> Parsed? {
        var out = Parsed()
        for event in demux.feed(data) {
            switch event {
            case .line(let line):
                if line.hasPrefix("@GNSS,") { out.replies.append(line) }
                else if let g = StonexGeins.parse(line) { out.geins = g } // 同一封包有多筆時只需要最新一筆
            case .geRtcm(_, let payload):
                out.forwardedRtcm.append(payload)
            }
        }
        return out.replies.isEmpty && out.geins == nil && out.forwardedRtcm.isEmpty ? nil : out
    }

    private func ingest(_ parsed: Parsed) {
        if let g = parsed.geins {
            let now = Date()
            geins = g
            geinsAt = now
            if g.l1HeightM > 0 {
                if l1Height != g.l1HeightM { l1Height = g.l1HeightM }
                l1HeightAt = now
            }
            updateTilt(g)
        }
        for line in parsed.replies {
            anyReply = true
            queue.handle(line: line)
        }
        for payload in parsed.forwardedRtcm {
            forwardedRtcmCount += 1
            onForwardedRtcm?(payload)
        }
    }

    private func updateTilt(_ g: StonexGeins) {
        let state = g.tiltState
        if tiltState != state { tiltState = state }
        if tiltStatusCode != g.status { tiltStatusCode = g.status }
        let t = g.hasNaN ? nil : Int(g.tiltDeg.rounded())
        if poleTiltDeg != t { poleTiltDeg = t }
        let hint = state == .compensating ? nil : Self.hint(for: g)
        if tiltHint != hint { tiltHint = hint }
    }

    /// 比照 Cube-a SensorStateUtils 的提示順序。
    private static func hint(for g: StonexGeins) -> String {
        let f = g.flags
        if g.l1HeightM <= 0 { return String(localized: "接收機沒有天線高,請按「開啟傾斜補償」") }
        if g.hasNaN { return String(localized: "IMU 需要重置,請重新開機接收機") }
        if f.contains(.gnssLost) { return String(localized: "沒有 GNSS 定位") }
        if f.contains(.gnssRejected) { return String(localized: "IMU 暫不採用 GNSS:要固定解且精度夠好,並晃動、傾斜桿子") }
        if f.contains(.notInitialized) || !g.isInitialized { return String(localized: "IMU 未初始化:在固定解下晃動、傾斜桿子") }
        if f.contains(.magneticChanged) { return String(localized: "需要磁場初始化:慢慢轉動桿子") }
        if f.contains(.inaccurate) { return String(localized: "傾斜補償不精確,請晃動桿子") }
        return String(localized: "傾斜補償不可用")
    }

    /// 狀態碼各位元的說明(Cube-a 7.2 AtGEINS.StatusBits),供畫面顯示。
    static func describeStatus(_ code: Int) -> String {
        let names: [(Int, String)] = [
            (1, String(localized: "未初始化")), (2, String(localized: "就緒")), (4, String(localized: "不精確")),
            (8, String(localized: "傾斜被拒")), (16, String(localized: "GNSS 被拒")), (32, String(localized: "陀螺儀超量程")),
            (64, String(localized: "需要移動")), (128, String(localized: "沒有 GNSS")), (256, String(localized: "加速度計超量程")),
            (512, String(localized: "僅慣性")), (1024, String(localized: "磁場環境改變")),
        ]
        let parts = names.filter { code & $0.0 != 0 }.map(\.1)
        return parts.isEmpty ? "\(code)" : "\(code):" + parts.joined(separator: "、")
    }

    private func tick(_ now: Date) {
        queue.tick(now: now)
        if tiltState != nil, now.timeIntervalSince(geinsAt) > 4 { tiltState = nil; tiltHint = nil; poleTiltDeg = nil; tiltStatusCode = nil }
        // 握手第一條就逾時重送到底、整批沒有任何回覆
        if phase == .handshaking, queue.isIdle, busy { finishBatch(handshake: true) }
    }

    private func record(_ cmd: StonexCommand, _ result: StonexCommandResult, mask: Bool = false, hideValue: Bool = false) {
        let text = mask ? cmd.text.components(separatedBy: ",").prefix(2).joined(separator: ",") + ",••••" : cmd.text
        let entry: LogEntry
        switch result {
        case .ok(let value):
            entry = LogEntry(at: Date(), text: "\(text) → OK\(value.isEmpty || mask || hideValue ? "" : " \(value.prefix(40))")", isError: false)
        case .error(let code):
            entry = LogEntry(at: Date(), text: "\(text) → ERROR \(code)\(StonexCode.describe(code).map { " \($0)" } ?? "")", isError: true)
        case .timedOut:
            entry = LogEntry(at: Date(), text: String(localized: "\(text) → 沒有回應"), isError: true)
        case .cancelled:
            return
        }
        log.insert(entry, at: 0)
        if log.count > 40 { log.removeLast(log.count - 40) }
    }
}
