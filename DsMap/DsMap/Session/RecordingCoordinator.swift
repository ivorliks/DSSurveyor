import Combine
import CoordSys
import Foundation
import Gnss
import Observation
import Survey

/// 記錄點流程(選模式 → 收集 → 填中繼資料 → 存檔),以及連續紀錄的背景迴圈。
/// 收集邏輯共用同一個 `collectUntilConverged`,單點紀錄與連續紀錄不各自維護一份狀態機。
@MainActor
@Observable
final class RecordingCoordinator {
    enum Stage: Equatable { case idle, choosingMode, collecting, metadata }

    private(set) var stage: Stage = .idle
    private(set) var statusText = ""
    private(set) var fixInfoText = ""
    private(set) var continuousActive = false
    private(set) var continuousSavedCount = 0
    /// 最近一次操作的提示訊息(畫面以 toast 顯示)。
    var notice: String?
    /// 記錄點時算出要存的平面座標(項目座標系統 + 控制點校正);由 AppModel 設定。
    @ObservationIgnored var gridSnapshot: (LatLon) -> (grid: GridPoint, system: String)? = { _ in nil }
    /// 目前接收機的天線相位中心偏移(公尺);不知道時 nil。
    @ObservationIgnored var phaseCenterOffset: () -> Double? = { nil }
    /// 傾斜補償中時:接收機天線高 − 輸入的儀器高(公尺);沒在補償或不知道時 nil。由 AppModel 設定。
    @ObservationIgnored var tiltAntennaMismatch: (Double) -> Double? = { _ in nil }
    /// 把接收機天線高設成指定值(傾斜補償用);由 AppModel 設定,非 Stonex 接收機為 nil。
    @ObservationIgnored var applyReceiverAntennaHeight: ((Double) -> Void)?
    /// 桿子傾斜但沒有傾斜補償時的阻擋訊息;這時不收這筆定位。由 AppModel 設定。
    @ObservationIgnored var tiltBlockReason: () -> String? = { nil }
    /// 目前作用中的座標系統名稱(含廣播/等待廣播);由 AppModel 設定。用來發現「收集完到按確定之間」系統變了
    /// (例如 NTRIP 斷線,廣播模式暫時退回手動系統),避免同一項目悄悄混用兩種基準。
    @ObservationIgnored var coordinateSystemName: () -> String = { "" }

    var mode: RecordMode { didSet { settings.lastRecordMode = mode } }
    var name = ""
    var code = ""
    var memo = ""
    var instrumentHeightText = ""
    var intervalText = ""
    var photoPath: String?

    @ObservationIgnored private let session: GnssSession
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let repository: SurveyRepository
    @ObservationIgnored private let codes: SurveyCodeStore
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var singleResult: (fix: GnssFix, sampleCount: Int, deviationM: Double)?
    @ObservationIgnored private var multiCollected: [GnssFix] = []
    /// 收集完成當下的座標系統名稱與(單點)RTCM 修正量。
    @ObservationIgnored private var systemAtCollect: String?
    @ObservationIgnored private var correctionAtCollect: RtcmCorrection?

    init(session: GnssSession, settings: AppSettings, repository: SurveyRepository, codes: SurveyCodeStore) {
        self.session = session
        self.settings = settings
        self.repository = repository
        self.codes = codes
        mode = settings.lastRecordMode
    }

    var suggestedCodes: [String] { codes.codes() }

    /// 傾斜補償中、接收機天線高和輸入的儀器高差超過 1 cm 時的提醒。
    var tiltAntennaWarning: String? {
        let h = Double(instrumentHeightText) ?? settings.defaultInstrumentHeightM
        guard let d = tiltAntennaMismatch(h), abs(d) > 0.01 else { return nil }
        return String(format: String(localized: "傾斜補償用的是接收機天線高 %.3f m,和儀器高 %.3f m 不同,傾斜時桿尖會偏。"), h + d, h)
    }

    // MARK: - 對話框流程

    /// 記錄按鈕:連續紀錄進行中則停止,否則開啟記錄對話框。
    func recordButtonTapped() {
        if continuousActive { stopContinuous() } else { begin() }
    }

    func begin() {
        dlog("RECORD", "開啟記錄對話框 mode=\(mode.rawValue)")
        resetInputs()
        stage = .choosingMode
    }

    func next() {
        settings.lastRecordMode = mode
        switch mode {
        case .single: startSingleCollecting()
        case .singleMulti: startMultiCollecting()
        case .continuous:
            prepareMetadata(namePrefill: "C")
            intervalText = String(settings.continuousIntervalSec)
            stage = .metadata
        }
    }

    /// 取消/關閉對話框。已存檔或已在 idle 時不做任何事(避免關閉動畫觸發的重複呼叫刪掉相片)。
    func cancel() {
        guard stage != .idle else { return }
        task?.cancel()
        task = nil
        PhotoStore.delete(photoPath)
        resetInputs()
        stage = .idle
    }

    private func resetInputs() {
        name = ""; code = ""; memo = ""; photoPath = nil
        instrumentHeightText = ""; intervalText = ""
        singleResult = nil; multiCollected = []
        systemAtCollect = nil; correctionAtCollect = nil
        statusText = ""; fixInfoText = ""
    }

    private func prepareMetadata(namePrefill: String) {
        name = namePrefill
        instrumentHeightText = Self.format(settings.defaultInstrumentHeightM)
    }

    private func startSingleCollecting() {
        let n = settings.sampleCount
        statusText = String(localized: "收集中…第 0/\(n) 筆")
        stage = .collecting
        task = Task { [weak self] in
            guard let self else { return }
            let averager = PointAverager(sampleCount: n, toleranceM: settings.toleranceM)
            guard let r = await collectUntilConverged(averager, onProgress: { self.statusText = String(localized: "收集中…第 \($0)/\(n) 筆") }) else { return }
            dlog("RECORD", String(format: "單點收斂 %d 筆 平均差 %.4f m", r.sampleCount, r.deviationM))
            singleResult = (r.fix, r.sampleCount, r.deviationM)
            systemAtCollect = coordinateSystemName()
            correctionAtCollect = session.correction(for: r.fix.position)
            fixInfoText = String(format: String(localized: "Fix=%@  衛星=%d  HDOP=%.1f  平均差=%.3f m(%d 筆)"),
                                 FixQuality.label(r.fix.fixQuality), r.fix.satelliteCount, r.fix.hdop, r.deviationM, r.sampleCount)
            if let t = r.fix.tiltDeg { fixInfoText += "\n" + String(format: String(localized: "傾斜補償 %.1f°"), t) }
            prepareMetadata(namePrefill: repository.nextAutoName())
            stage = .metadata
        }
    }

    private func startMultiCollecting() {
        let duration = settings.multiDurationSec
        multiCollected = []
        statusText = String(localized: "占位中…還剩 \(duration) 秒")
        stage = .collecting
        task = Task { [weak self] in
            guard let self else { return }
            let collector = session.fixEvents.sink { [weak self] fix in
                guard let self, self.accepts(fix) else { return }
                if let reason = self.tiltBlockReason() { self.statusText = reason; return }
                self.multiCollected.append(fix)
            }
            defer { collector.cancel() }
            for remaining in stride(from: duration, through: 1, by: -1) {
                statusText = String(localized: "占位中…還剩 \(remaining) 秒(已收 \(multiCollected.count) 筆)")
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
            }
            dlog("RECORD", "占位結束,共 \(multiCollected.count) 筆")
            systemAtCollect = coordinateSystemName()
            fixInfoText = String(localized: "共收到 \(multiCollected.count) 筆定位")
            prepareMetadata(namePrefill: repository.nextAutoName())
            stage = .metadata
        }
    }

    /// 確認存檔。回傳錯誤訊息(nil 代表成功)。
    func confirm() -> String? {
        let heightM = Double(instrumentHeightText) ?? settings.defaultInstrumentHeightM
        let trimmedCode = code.trimmingCharacters(in: .whitespaces)
        let trimmedMemo = memo.trimmingCharacters(in: .whitespaces)
        let memoValue = trimmedMemo.isEmpty ? nil : trimmedMemo
        let nameValue = name.trimmingCharacters(in: .whitespaces)
        if mode != .continuous, let before = systemAtCollect, before != coordinateSystemName() {
            return String(localized: "收集後座標系統變了(\(before) → \(coordinateSystemName())),例如 NTRIP 中斷。請取消後重新記錄。")
        }
        if !trimmedCode.isEmpty { codes.remember(trimmedCode) }

        switch mode {
        case .single:
            guard let r = singleResult else { return String(localized: "尚未收集完成") }
            repository.add(makePoint(r.fix, name: nameValue.isEmpty ? repository.nextAutoName() : nameValue,
                                     code: trimmedCode, memo: memoValue, heightM: heightM, photo: photoPath,
                                     sampleCount: r.sampleCount, deviationM: r.deviationM, correction: correctionAtCollect))
            finish(notice: nil)
        case .singleMulti:
            guard !multiCollected.isEmpty else { return String(localized: "這段時間沒有收到任何定位") }
            let prefix = nameValue.isEmpty ? repository.nextAutoName() : nameValue
            let group = "G\(Int(Date().timeIntervalSince1970 * 1000))"
            let points = multiCollected.enumerated().map { i, fix in
                makePoint(fix, name: "\(prefix)-\(i + 1)", code: trimmedCode, memo: memoValue, heightM: heightM,
                          photo: photoPath, groupId: group)
            }
            repository.add(contentsOf: points)
            finish(notice: String(localized: "已存 \(points.count) 筆"))
        case .continuous:
            guard let interval = Int(intervalText), interval >= 1 else { return String(localized: "間隔秒數必須是至少 1 的整數") }
            settings.continuousIntervalSec = interval
            let prefix = nameValue.isEmpty ? "C" : nameValue
            finish(notice: String(localized: "已開始連續紀錄"))
            startContinuous(prefix: prefix, code: trimmedCode, memo: memoValue, heightM: heightM, intervalSec: interval)
        }
        return nil
    }

    private func finish(notice: String?) {
        photoPath = nil // 相片已隨點存檔,不可被 cancel() 刪掉
        task = nil
        stage = .idle
        resetInputs()
        self.notice = notice
    }

    // MARK: - 連續紀錄

    private func startContinuous(prefix: String, code: String, memo: String?, heightM: Double, intervalSec: Int) {
        dlog("RECORD", "連續紀錄開始 間隔 \(intervalSec)s")
        continuousActive = true
        continuousSavedCount = 0
        let group = "G\(Int(Date().timeIntervalSince1970 * 1000))"
        task = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let averager = PointAverager(sampleCount: settings.sampleCount, toleranceM: settings.toleranceM)
                guard let r = await collectUntilConverged(averager) else { break }
                continuousSavedCount += 1
                repository.add(makePoint(r.fix, name: "\(prefix)\(continuousSavedCount)", code: code, memo: memo, heightM: heightM,
                                         photo: nil, groupId: group, sampleCount: r.sampleCount, deviationM: r.deviationM))
                try? await Task.sleep(nanoseconds: UInt64(intervalSec) * 1_000_000_000)
            }
        }
    }

    func stopContinuous() {
        task?.cancel()
        task = nil
        dlog("RECORD", "連續紀錄停止,共 \(continuousSavedCount) 點")
        continuousActive = false
        notice = String(localized: "已停止連續紀錄,共存 \(continuousSavedCount) 點")
    }

    // MARK: - 共用

    /// 這筆定位可不可以拿來記錄:必須有定位;若設定「只接受 RTK 固定解」,還必須是固定解。
    func accepts(_ fix: GnssFix) -> Bool {
        settings.requireRtkFixed ? fix.fixQuality == 4 : fix.fixQuality > 0
    }

    /// 訂閱定位事件餵給 `averager`,收斂就回傳;被取消回傳 nil。`onProgress` 讓對話框即時顯示進度。
    private func collectUntilConverged(
        _ averager: PointAverager, onProgress: (Int) -> Void = { _ in }
    ) async -> (fix: GnssFix, sampleCount: Int, deviationM: Double)? {
        for await fix in session.fixEvents.values {
            if Task.isCancelled { return nil }
            guard accepts(fix) else {
                averager.reset()
                if stage == .collecting, fix.fixQuality > 0 { statusText = String(localized: "等待 RTK 固定解…目前為\(FixQuality.label(fix.fixQuality))") }
                continue
            }
            if let reason = tiltBlockReason() {
                averager.reset()
                if stage == .collecting { statusText = reason }
                continue
            }
            switch averager.offer(fix) {
            case .collecting(let n): onProgress(n)
            case .converged(let averaged, let count, let deviation): return (averaged, count, deviation)
            }
        }
        return nil
    }

    private func makePoint(
        _ fix: GnssFix, name: String, code: String, memo: String?, heightM: Double, photo: String?,
        groupId: String? = nil, sampleCount: Int? = nil, deviationM: Double? = nil, correction: RtcmCorrection? = nil
    ) -> SurveyPoint {
        let pco = phaseCenterOffset()
        // 存的平面座標用地面點:天線相位中心高 − 儀器高 − 相位中心偏移
        let ground = LatLon(lonDeg: fix.position.lonDeg, latDeg: fix.position.latDeg, altM: fix.position.altM - heightM - (pco ?? 0))
        let snapshot = gridSnapshot(ground)
        let q = Self.quality(fix, builtIn: session.target == .builtIn)
        return SurveyPoint(
            name: name, position: fix.position, timestampMillis: fix.timestampMillis > 0 ? fix.timestampMillis : Int64(Date().timeIntervalSince1970 * 1000),
            satelliteCount: fix.satelliteCount, accuracyM: q.accuracyM, hdop: q.hdop, geoidSeparationM: q.geoidSeparationM,
            antennaHeightM: Float(heightM),
            fixQuality: fix.fixQuality, code: code, memo: memo, photoPath: photo,
            rtcmCorrection: correction ?? session.correction(for: fix.position),
            groupId: groupId, sampleCount: sampleCount, deviationM: deviationM,
            grid: snapshot?.grid, gridSystem: snapshot?.system,
            phaseCenterOffsetM: pco.map { Float($0) },
            tiltDeg: fix.tiltDeg.map { Float($0) }
        )
    }

    /// 記錄點的品質欄位。內建定位的 HDOP 是合成的假值(固定 1.0),也沒有 GST 與大地起伏,一律不存。
    nonisolated static func quality(_ fix: GnssFix, builtIn: Bool) -> (accuracyM: Double?, hdop: Double?, geoidSeparationM: Double?) {
        if builtIn { return (nil, nil, nil) }
        return (fix.horizontalErrorM, fix.hdop > 0 ? fix.hdop : nil, fix.geoidSeparationM)
    }

    private static func format(_ v: Double) -> String { v == v.rounded() ? String(format: "%.1f", v) : String(v) }
}
