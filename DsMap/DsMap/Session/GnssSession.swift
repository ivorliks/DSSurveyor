import Combine
import CoordSys
import Foundation
import Gnss
import Ntrip
import Observation
import Rtcm
import Survey

/// 目前的 GNSS 工作階段:儀器來源(內建/BLE/Wi-Fi)→ NMEA 解析 → 定位/星空圖,並負責 NTRIP 差分資料的
/// 取得、轉送給接收機(RTCM)與回報概略位置(GGA)。須在主執行緒使用(Combine 已 `receive(on: main)`)。
@Observable
final class GnssSession {
    private(set) var target: InstrumentTarget?
    private(set) var linkState: LinkState = .disconnected
    private(set) var fix: GnssFix?
    /// 最近一次收到 GGA 的時間,供畫面判斷定位是否過期。
    private(set) var fixReceivedAt: Date?
    private(set) var satellites: [TrackedSatellite] = []
    private(set) var hasGsaData = false
    private(set) var ntripState: LinkState = .disconnected
    private(set) var rtcmBytesReceived = 0
    /// 從 NTRIP 收到的各種 RTCM 訊息型別與次數(診斷:掛載點有沒有廣播 1021/1023 等)。
    private(set) var rtcmMessageCounts: [Int: Int] = [:]
    /// 目前收到的 RTCM 廣播座標參數(1021 / 1023 / 1025);NTRIP 中斷即清除。
    private(set) var rtcmState: RtcmTransformState?
    /// 最近一次收到 1021 的時間。
    private(set) var rtcmStateReceivedAt: Date?
    private(set) var bytesReceived = 0
    /// 原始資料錄製(診斷用,例如分析 S599 的 IMU 封包格式):錄製中的檔案與位元組數。
    private(set) var rawRecordingURL: URL?
    private(set) var rawRecordedBytes = 0
    /// 最近一次錄完的檔案,供分享。
    private(set) var lastRawRecording: URL?
    /// NTRIP 改正數錄製(驗證廣播座標參數用):錄製中的 .rtcm 檔與位元組數。
    private(set) var ntripRecordingURL: URL?
    private(set) var ntripRecordedBytes = 0
    /// Stonex 接收機指令控制(Wi-Fi TCP 連線時)。
    private(set) var stonex: StonexController?
    /// 最近一次錄完的 .rtcm 與參數紀錄 .csv,供分享。
    private(set) var lastNtripRecording: [URL] = []

    @ObservationIgnored let settings: AppSettings
    /// 每收到一筆定位(GGA)發出一次事件,供記錄流程收集/平均(與 `fix` 屬性不同:相同座標也會發出)。
    @ObservationIgnored let fixEvents = PassthroughSubject<GnssFix, Never>()
    @ObservationIgnored private let rtcmTransform = RtcmTransformTracker()
    @ObservationIgnored private let ntrip = NtripClient()
    @ObservationIgnored private var link: ReceiverLink?
    /// `link` 的副本,供 NTRIP 背景佇列轉送 RTCM;`link` 只能在主執行緒存取,這份以 lock 保護。
    @ObservationIgnored private var rtcmLink: ReceiverLink?
    @ObservationIgnored private let rtcmLinkLock = NSLock()
    @ObservationIgnored private var tracker: GnssPositionTracker?
    @ObservationIgnored private let keepAlive = BackgroundKeepAlive()
    @ObservationIgnored private var rawHandle: FileHandle?
    @ObservationIgnored private var ntripHandle: FileHandle?
    @ObservationIgnored private var ntripLogHandle: FileHandle?
    @ObservationIgnored private var ntripLogURL: URL?
    @ObservationIgnored private var linkBag = Set<AnyCancellable>()
    @ObservationIgnored private var ntripBag = Set<AnyCancellable>()
    @ObservationIgnored private var lastGgaSent = Date.distantPast
    @ObservationIgnored private var lastLogAt = Date.distantPast
    @ObservationIgnored private var lastRtcmLogAt = Date.distantPast
    /// 收到的位元組先累加在這裡,每秒併入 `bytesReceived` 一次(每個封包都改會讓狀態頁以封包頻率重繪)。
    @ObservationIgnored private var pendingBytes = 0

    private static let ggaInterval: TimeInterval = 10
    /// 超過這個秒數沒收到 GGA 就把 `fix` 清掉(資料停了,或失鎖:沒有座標的 GGA 不會更新 `fix`),
    /// 避免記錄、抓取、放樣用到舊位置。與狀態列的過期判斷一致。
    static let fixMaxAge: TimeInterval = 3

    init(settings: AppSettings) {
        self.settings = settings
        observeNtrip()
    }

    var isConnected: Bool { linkState == .receiving || linkState == .sending }

    // MARK: - 儀器連線

    func connect(_ target: InstrumentTarget) {
        disconnect()
        dlog("SESSION", "連線到 \(target.label)")
        self.target = target

        let link: ReceiverLink
        switch target {
        case .builtIn:
            link = LocationReceiverLink()
        case .ble(let id, let name):
            link = BleReceiverLink(peripheralID: id)
            settings.lastBleID = id.uuidString
            settings.lastBleName = name
            settings.lastInstrumentKind = "ble"
        case .tcp(let host, let port):
            link = TcpReceiverLink(host: host, port: port)
            settings.tcpHost = host
            settings.tcpPort = Int(port)
            settings.lastInstrumentKind = "tcp"
        #if DEBUG
        case .demo:
            link = DemoReceiverLink()
        #endif
        }
        self.link = link
        rtcmLinkLock.withLock { rtcmLink = link }
        if case .tcp = target {
            stonex = MainActor.assumeIsolated {
                let controller = StonexController(link: link)
                controller.onForwardedRtcm = { [weak self] payload in self?.ingestForwardedRtcm(payload) }
                controller.userPassword = { [settings] in settings.stonexTcpPassword }
                return controller
            }
        }

        let tracker = GnssPositionTracker(link: link)
        self.tracker = tracker

        link.statePublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self else { return }
                dlog("SESSION", "linkState=\(state)")
                self.linkState = state
                if state == .receiving, self.settings.ntripAutoStart, self.settings.isNtripConfigured, self.ntripState == .disconnected {
                    self.startNtrip()
                }
            }
            .store(in: &linkBag)

        link.incoming
            .receive(on: DispatchQueue.main)
            .sink { [weak self] data in
                guard let self else { return }
                self.pendingBytes += data.count
                if let h = self.rawHandle {
                    h.write(data)
                    self.rawRecordedBytes += data.count
                }
            }
            .store(in: &linkBag)

        tracker.fixPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] fix in self?.handleFix(fix) }
            .store(in: &linkBag)

        // 每個星系的 GSV、每句 GSA 都會發佈(多星系 5 Hz 時每秒數十次);畫面每秒更新一次就夠。
        tracker.satelliteTracker.satellitesPublisher
            .throttle(for: .seconds(1), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] sats in
                self?.satellites = sats
                self?.hasGsaData = self?.tracker?.hasGsaData ?? false
            }
            .store(in: &linkBag)

        Timer.publish(every: 1, on: .main, in: .common).autoconnect()
            .sink { [weak self] now in
                guard let self else { return }
                if self.pendingBytes > 0 { self.bytesReceived += self.pendingBytes; self.pendingBytes = 0 }
                self.expireStaleFix(now)
            }
            .store(in: &linkBag)

        tracker.start()
        Task { await link.connect() }
        updateBackgroundKeepAlive()
    }

    /// 外接接收機(藍牙、Wi-Fi)連線中且設定開啟時,保持 App 在背景執行;其他情況關閉。
    /// 內建定位不需要:它本身就是 CoreLocation,也沒有 NTRIP 要轉送。
    func updateBackgroundKeepAlive() {
        let external: Bool
        switch target {
        case .ble, .tcp: external = true
        default: external = false
        }
        if external, settings.runInBackground { keepAlive.start() } else { keepAlive.stop() }
    }

    func disconnect() {
        stopRawRecording()
        stopNtrip()
        tracker?.stop()
        link?.disconnect()
        rtcmLinkLock.withLock { rtcmLink = nil }
        linkBag.removeAll()
        stonex = nil
        tracker = nil
        link = nil
        target = nil
        linkState = .disconnected
        fix = nil
        fixReceivedAt = nil
        satellites = []
        hasGsaData = false
        bytesReceived = 0
        pendingBytes = 0
        keepAlive.stop()
    }

    // MARK: - 原始資料錄製

    var isRecordingRaw: Bool { rawRecordingURL != nil }

    /// 把儀器送來的位元組原封不動寫進 Documents/RawLogs/raw-<時間>-<儀器>.bin。
    func startRawRecording() {
        guard rawHandle == nil, let target else { return }
        let dir = URL.documentsDirectory.appending(path: "RawLogs", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let tag: String
        switch target {
        case .tcp(_, let port): tag = "wifi\(port)"
        case .ble: tag = "ble"
        default: tag = "other"
        }
        let url = dir.appending(path: "raw-\(f.string(from: Date()))-\(tag).bin")
        guard FileManager.default.createFile(atPath: url.path, contents: nil),
              let h = try? FileHandle(forWritingTo: url) else { return }
        rawHandle = h
        rawRecordingURL = url
        rawRecordedBytes = 0
        dlog("SESSION", "開始錄製原始資料 \(url.lastPathComponent)")
    }

    func stopRawRecording() {
        guard let h = rawHandle else { return }
        try? h.close()
        rawHandle = nil
        lastRawRecording = rawRecordingURL
        rawRecordingURL = nil
    }

    // MARK: - NTRIP 改正數錄製

    var isRecordingNtrip: Bool { ntripRecordingURL != nil }

    /// 把 NTRIP 收到的 RTCM 原封不動寫進 Documents/RawLogs/ntrip-<時間>-<掛載點>.rtcm,
    /// 另寫同名 .csv:每次回報 GGA、每次廣播參數改變各一列(含當時位置),用來驗證 1021/1023/1025 解碼與參數隨位置的變化。
    func startNtripRecording() {
        guard ntripHandle == nil else { return }
        let dir = URL.documentsDirectory.appending(path: "RawLogs", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let mount = settings.ntripMountpoint.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        let base = "ntrip-\(f.string(from: Date()))-\(mount.isEmpty ? "mount" : mount)"
        let url = dir.appending(path: base + ".rtcm")
        let logURL = dir.appending(path: base + ".csv")
        guard FileManager.default.createFile(atPath: url.path, contents: nil),
              FileManager.default.createFile(atPath: logURL.path, contents: Data((BroadcastParamLog.header + "\n").utf8)),
              let h = try? FileHandle(forWritingTo: url), let lh = try? FileHandle(forWritingTo: logURL) else { return }
        lh.seekToEndOfFile()
        ntripHandle = h
        ntripLogHandle = lh
        ntripRecordingURL = url
        ntripLogURL = logURL
        ntripRecordedBytes = 0
        // 開錄當下已有的參數也記一列,當作起點。
        if rtcmState != nil { logNtrip(.params) }
        dlog("SESSION", "開始錄製 NTRIP \(url.lastPathComponent)")
    }

    func stopNtripRecording() {
        guard let h = ntripHandle else { return }
        try? h.close()
        try? ntripLogHandle?.close()
        ntripHandle = nil
        ntripLogHandle = nil
        lastNtripRecording = [ntripRecordingURL, ntripLogURL].compactMap { $0 }
        ntripRecordingURL = nil
        ntripLogURL = nil
    }

    private func logNtrip(_ event: BroadcastParamLog.Event) {
        guard let lh = ntripLogHandle else { return }
        let line = BroadcastParamLog.row(event: event, utc: Date(), position: fix?.position, fixQuality: fix?.fixQuality,
                                         state: rtcmState, messageCounts: rtcmMessageCounts)
        lh.write(Data((line + "\n").utf8))
    }

    /// App 啟動時自動重連最近使用的儀器(BLE 或 Wi-Fi)。
    func reconnectLastInstrument() {
        guard target == nil else { return }
        if settings.lastInstrumentKind == "tcp", let port = UInt16(exactly: settings.tcpPort) {
            connect(.tcp(host: settings.tcpHost, port: port))
            return
        }
        guard let idText = settings.lastBleID, let id = UUID(uuidString: idText) else { return }
        connect(.ble(id: id, name: settings.lastBleName ?? "GNSS"))
    }

    /// 對 `rawPosition` 算出目前 RTCM 1021/1023 的修正差值;沒收過 1021 就回傳 nil。
    func correction(for rawPosition: LatLon) -> RtcmCorrection? {
        rtcmTransform.correction(for: rawPosition).map {
            RtcmCorrection(deltaLonDeg: $0.deltaLonDeg, deltaLatDeg: $0.deltaLatDeg, deltaHeightM: $0.deltaHeightM)
        }
    }

    private func expireStaleFix(_ now: Date) {
        guard fix != nil, let at = fixReceivedAt, now.timeIntervalSince(at) > Self.fixMaxAge else { return }
        dlog("SESSION", "定位逾 \(Int(Self.fixMaxAge)) 秒未更新,清除")
        fix = nil
    }

    private func handleFix(_ rawFix: GnssFix?) {
        let fix = rawFix.map(applyingTilt)
        self.fix = fix
        guard let fix else { return }
        fixReceivedAt = Date()
        fixEvents.send(fix)
        #if DEBUG
        if Date().timeIntervalSince(lastLogAt) >= 5 {
            lastLogAt = Date()
            dlog("FIX", String(format: "q=%d sats=%d hdop=%.1f lat=%.7f lon=%.7f alt=%.2f age=%.0fs rx=%dB rtcm=%dB",
                               fix.fixQuality, fix.satelliteCount, fix.hdop, fix.position.latDeg, fix.position.lonDeg,
                               fix.position.altM, fix.differentialAgeSec, bytesReceived, rtcmBytesReceived))
        }
        #endif
        // VRS 掛載點需要定期回報概略位置才會持續送出修正資料。
        if ntripState == .receiving, Date().timeIntervalSince(lastGgaSent) >= Self.ggaInterval {
            lastGgaSent = Date()
            ntrip.sendGga(NmeaFormatter.buildGga(fix))
            logNtrip(.gga)
        }
    }

    // MARK: - NTRIP

    private func observeNtrip() {
        ntrip.statePublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                dlog("NTRIP", "state=\(state)")
                self?.ntripState = state
                if state == .receiving { self?.lastGgaSent = .distantPast } else {
                    self?.rtcmTransform.reset()
                    self?.rtcmState = nil
                }
            }
            .store(in: &ntripBag)

        // 在 NTRIP 背景佇列上執行,不可碰主執行緒專用的屬性。
        ntrip.rtcmData
            .sink { [weak self] data in
                guard let self else { return }
                self.rtcmLinkLock.withLock { self.rtcmLink }?.write(data)
                self.rtcmTransform.feed(data)
                let counts = self.rtcmTransform.messageCounts
                let state = self.rtcmTransform.state
                DispatchQueue.main.async {
                    self.rtcmBytesReceived += data.count
                    if let h = self.ntripHandle {
                        h.write(data)
                        self.ntripRecordedBytes += data.count
                    }
                    let paramsChanged = state?.fingerprint != self.rtcmState?.fingerprint
                    if state != self.rtcmState { self.rtcmState = state }
                    if state != nil, counts[1021] != self.rtcmMessageCounts[1021] { self.rtcmStateReceivedAt = Date() }
                    if counts != self.rtcmMessageCounts {
                        self.rtcmMessageCounts = counts
                        if paramsChanged { self.logNtrip(.params) }
                        #if DEBUG
                        if Date().timeIntervalSince(self.lastRtcmLogAt) >= 10 {
                            self.lastRtcmLogAt = Date()
                            dlog("RTCM", "訊息型別: " + counts.sorted { $0.key < $1.key }.map { "\($0.key)×\($0.value)" }.joined(separator: " "))
                        }
                        #endif
                    }
                }
            }
            .store(in: &ntripBag)
    }

    /// 接收機傾斜補償中時,把定位換成「接收機算好的桿尖、垂直往上 l1Height」(見 `GnssFix.tiltDeg`)。
    /// 往上的距離用接收機的 l1Height 而不是 App 的儀器高:兩者不一致時,桿尖誤差只剩 (差值) × 2sin(傾角/2),桿子垂直時為 0。
    private func applyingTilt(_ fix: GnssFix) -> GnssFix {
        guard let g = MainActor.assumeIsolated({ stonex?.activeTilt() }) else { return fix }
        var f = fix
        // 桿尖高與 GGA 高程同一基準只在 S880(大地起伏 0)驗證過;其他情況用 GGA 天線高程扣掉傾斜後的垂直分量
        let alt = fix.geoidSeparationM == 0
            ? g.tipHeightM + g.l1HeightM
            : fix.position.altM + g.l1HeightM * (1 - cos(g.tiltDeg * .pi / 180))
        f.position = LatLon(lonDeg: g.tipLonDeg, latDeg: g.tipLatDeg, altM: alt)
        f.tiltDeg = g.tiltDeg
        return f
    }

    /// 目前接收機的天線相位中心偏移(公尺);不知道時為 nil(當 0)。
    var phaseCenterOffsetM: Double? { MainActor.assumeIsolated { stonex?.phaseCenterOffsetM } }

    /// 接收機轉送的 1021/1023(接收機自己連 CORS 時,Stonex `@GERTCM`),和 NTRIP 收到的一樣進廣播座標。
    private func ingestForwardedRtcm(_ payload: Data) {
        rtcmTransform.feedForwarded(payload)
        let state = rtcmTransform.state
        let counts = rtcmTransform.messageCounts
        let paramsChanged = state?.fingerprint != rtcmState?.fingerprint
        if state != rtcmState { rtcmState = state }
        if state != nil, counts[1021] != rtcmMessageCounts[1021] { rtcmStateReceivedAt = Date() }
        if counts != rtcmMessageCounts {
            rtcmMessageCounts = counts
            if paramsChanged { logNtrip(.params) }
        }
    }

    func startNtrip() {
        guard settings.isNtripConfigured else { return }
        rtcmBytesReceived = 0
        rtcmMessageCounts = [:]
        var config = settings.ntripConfig()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        config.userAgent = "NTRIP DSSurveyor/\(version)"
        // 儀器走 Wi-Fi 熱點(沒有網際網路)時,NTRIP 強制走 4G/5G。
        if case .tcp = target { config.avoidWifi = true }
        ntrip.connect(config)
    }

    func stopNtrip() {
        stopNtripRecording()
        ntrip.disconnect()
        rtcmTransform.reset()
        rtcmState = nil
    }
}
