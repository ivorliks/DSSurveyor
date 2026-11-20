import CoordSys
import Gnss
import Survey
import SwiftUI

/// 放樣導引畫面:牛眼圖 + 距離/南北/東西偏移(+ 挖填)。線/面放樣切換頂點,點庫的點切換上一點/下一點;
/// REC 以目前定位記錄放樣點與偏差。
struct StakeoutView: View {
    let model: AppModel
    private var session: GnssSession { model.session }
    private var store: StakeoutStore { model.stakeout }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var headingUp = false
    @State private var beepEnabled = false
    @State private var beeper = BeepPlayer()
    @State private var beepTask: Task<Void, Never>?
    @State private var recordMessage: String?
    @State private var showAr = false
    @State private var showCamera = false

    private static let arriveThresholdM = 0.05

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let target = store.target {
                content(target)
            } else {
                ContentUnavailableView("沒有放樣目標", systemImage: "scope",
                                       description: Text("在測量清單或地圖標記選擇「放樣」。"))
                    .foregroundStyle(.white)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { ScreenAwake.hold("stakeout", true) }
        .onDisappear {
            ScreenAwake.hold("stakeout", false)
            stopBeeping()
        }
        .onChange(of: beepEnabled) { _, on in on ? startBeeping() : stopBeeping() }
        .fullScreenCover(isPresented: $showAr) { ArStakeoutView(model: model) }
        .fullScreenCover(isPresented: $showCamera) {
            if let host = cameraHost { ReceiverCameraView(host: host) }
        }
    }

    private func content(_ target: StakeoutTarget) -> some View {
        let result = session.fix.map { StakeOutCalculator.calculate(current: $0.position, target: target.current) }
        let arrived = (result?.distanceM ?? .infinity) < Self.arriveThresholdM

        return VStack(spacing: 14) {
            header(target)

            if target.hasMultipleVertices { progressRow(target) } else if target.pointID != nil { neighborRow() }

            BullseyeView(
                distanceM: result?.distanceM,
                eastOffsetM: result?.eastOffsetM ?? 0,
                northOffsetM: result?.northOffsetM ?? 0,
                bearingDeg: result?.bearingDeg ?? 0,
                headingDeg: headingUp ? session.fix?.headingDeg : nil
            )
            .padding(.horizontal, 8)
            .overlay(alignment: .top) {
                if arrived {
                    Text("到點").font(.title2.weight(.bold)).foregroundStyle(.black)
                        .padding(.horizontal, 16).padding(.vertical, 4)
                        .background(Color.green, in: Capsule())
                }
            }

            readouts(result)
            if let cf = cutFill(target) { cutFillRow(cf) }

            if let stonex = session.stonex { TiltBadge(controller: stonex).padding(.horizontal) }
            recordButton
            HStack {
                Text(fixText).font(.footnote).foregroundStyle(.gray)
                Spacer()
                Toggle(isOn: $headingUp) { Text(headingUp ? "前方朝上" : "北上固定").font(.footnote) }
                    .toggleStyle(.button).tint(.gray)
                Toggle(isOn: $beepEnabled) { Label("提示音", systemImage: beepEnabled ? "speaker.wave.2.fill" : "speaker.slash").font(.footnote) }
                    .toggleStyle(.button).tint(beepEnabled ? .accentColor : .gray)
            }
            .padding(.horizontal)
        }
        .padding(.vertical, 8)
    }

    private func header(_ target: StakeoutTarget) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text("目標:\(target.name)").font(sizeClass == .regular ? .title : .headline)
                Text(String(format: "%.7f, %.7f", target.current.lonDeg, target.current.latDeg))
                    .font(sizeClass == .regular ? .body.monospacedDigit() : .caption.monospacedDigit()).foregroundStyle(.gray)
            }
            Spacer()
            if cameraHost != nil {
                Button { showCamera = true } label: {
                    Label("鏡頭", systemImage: "video").font(.headline)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("接收機鏡頭")
            }
            Button { showAr = true } label: {
                Label("AR", systemImage: "arkit").font(.headline)
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("AR 放樣")
            Button { dismiss() } label: {
                Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.gray)
            }
            .accessibilityLabel("關閉")
        }
        .padding(.horizontal)
    }

    /// 以 Wi-Fi 連接的接收機(S599 等)才有鏡頭串流,與 GNSS 資料同一主機。
    private var cameraHost: String? {
        if case .tcp(let host, _) = session.target { return host }
        return nil
    }

    private func progressRow(_ target: StakeoutTarget) -> some View {
        HStack {
            Button { store.advance(by: -1) } label: { Label("上一點", systemImage: "chevron.left") }
                .disabled(!target.canGoPrevious)
            Spacer()
            Text(target.progressText ?? "").font(.headline)
            Spacer()
            Button { store.advance(by: 1) } label: {
                HStack(spacing: 4) { Text("下一點"); Image(systemName: "chevron.right") }
            }
            .disabled(!target.canGoNext)
        }
        .buttonStyle(.bordered)
        .padding(.horizontal)
    }

    /// 點庫中的上一點/下一點(依測量清單順序),按鈕上顯示點名。
    private func neighborRow() -> some View {
        let prev = model.stakeoutNeighbor(-1), next = model.stakeoutNeighbor(1)
        return HStack {
            Button { if let prev { model.setStakeout(point: prev) } } label: {
                Label(prev?.name ?? String(localized: "上一點"), systemImage: "chevron.left")
            }
            .disabled(prev == nil)
            Spacer()
            Button { if let next { model.setStakeout(point: next) } } label: {
                HStack(spacing: 4) { Text(next?.name ?? String(localized: "下一點")); Image(systemName: "chevron.right") }
            }
            .disabled(next == nil)
        }
        .buttonStyle(.bordered)
        .padding(.horizontal)
    }

    private func cutFill(_ target: StakeoutTarget) -> Double? {
        guard let fix = session.fix else { return nil }
        return StakeOutCalculator.cutFill(antennaAltM: fix.position.altM, poleHeightM: model.groundOffsetM,
                                          designHeightM: target.designHeightM)
    }

    private func cutFillRow(_ cf: Double) -> some View {
        HStack(spacing: 8) {
            Image(systemName: cf >= 0 ? "arrow.up" : "arrow.down")
            Text(cf >= 0 ? "填" : "挖")
            Text(String(format: "%.3f m", abs(cf))).font(.system(.title3, design: .monospaced).weight(.semibold))
            Text(model.session.phaseCenterOffsetM.map {
                String(format: String(localized: "(桿高 %.3f m + 相位中心 %.3f m)"), model.settings.defaultInstrumentHeightM, $0)
            } ?? String(format: String(localized: "(桿高 %.3f m)"), model.settings.defaultInstrumentHeightM))
                .font(.caption).foregroundStyle(.gray)
        }
        .accessibilityElement(children: .combine)
    }

    private var recordButton: some View {
        VStack(spacing: 6) {
            Button {
                let message = model.recordStakeout()
                recordMessage = message
                UINotificationFeedbackGenerator().notificationOccurred(message.hasPrefix(String(localized: "已記錄")) ? .success : .warning)
            } label: {
                Label("REC 記錄放樣點", systemImage: "record.circle")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 48)
            }
            .buttonStyle(.borderedProminent)
            .disabled(session.fix == nil)
            if let recordMessage {
                Text(recordMessage).font(.footnote.monospacedDigit()).foregroundStyle(.gray)
                    .multilineTextAlignment(.center)
                    .task(id: recordMessage) {
                        try? await Task.sleep(for: .seconds(6))
                        self.recordMessage = nil
                    }
            }
        }
        .padding(.horizontal)
    }

    private func readouts(_ r: StakeOutResult?) -> some View {
        HStack(spacing: 0) {
            readout(String(localized: "距離"), r.map { String(format: "%.3f m", $0.distanceM) })
            readout(r.map { $0.northOffsetM >= 0 ? String(localized: "北移") : String(localized: "南移") } ?? String(localized: "南北"), r.map { String(format: "%.3f m", abs($0.northOffsetM)) })
            readout(r.map { $0.eastOffsetM >= 0 ? String(localized: "東移") : String(localized: "西移") } ?? String(localized: "東西"), r.map { String(format: "%.3f m", abs($0.eastOffsetM)) })
        }
        .padding(.horizontal)
    }

    private func readout(_ title: String, _ value: String?) -> some View {
        VStack(spacing: 4) {
            Text(title).font(sizeClass == .regular ? .title3 : .footnote).foregroundStyle(.gray)
            Text(value ?? "--").font(sizeClass == .regular
                                     ? .system(size: 44, weight: .semibold, design: .monospaced)
                                     : .system(.title3, design: .monospaced).weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        }
        .frame(maxWidth: .infinity)
    }

    private var fixText: String {
        guard let fix = session.fix else { return "Fix --" }
        if let h = fix.horizontalErrorM, let v = fix.verticalErrorM {
            return String(format: "%@ · H %.3f V %.3f", FixQuality.label(fix.fixQuality), h, v)
        }
        return String(format: "%@ · HDOP %.1f", FixQuality.label(fix.fixQuality), fix.hdop)
    }

    // MARK: 提示音

    /// 以獨立計時迴圈依「目前距離」決定嗶聲間隔,不受定位更新頻率(約 1 Hz)限制,越近越密。
    private func startBeeping() {
        beeper.activate()
        beepTask?.cancel()
        beepTask = Task { @MainActor in
            var last = Date.distantPast
            while !Task.isCancelled {
                if let target = store.target, let fix = session.fix {
                    let d = StakeOutCalculator.calculate(current: fix.position, target: target.current).distanceM
                    if let interval = BullseyeGeometry.beepIntervalMs(distanceM: d),
                       Date().timeIntervalSince(last) * 1000 >= Double(interval) {
                        beeper.beep()
                        last = Date()
                    }
                }
                try? await Task.sleep(nanoseconds: 30_000_000)
            }
        }
    }

    private func stopBeeping() {
        beepTask?.cancel()
        beepTask = nil
        beeper.deactivate()
    }
}
