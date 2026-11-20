import ARKit
import Gnss
import RealityKit
import Survey
import SwiftUI

/// AR 放樣(iPhone 相機 + ARKit + RTK):
/// 1. 對齊:使用者走 5–10 m,每段停 2 秒,固定解時自動取樣成站,站數與分布足夠、殘差小才算對齊。
/// 2. 導引:目標放 3D 樁位、地面藍色導引線;目標在畫面外時以邊緣箭頭指向。
/// 3. 讀數以 RTK 為準:距離、往北/往東(或前後/左右)、挖填;進入容差變綠並震動,< 1 m 顯示牛眼靶。
struct ArStakeoutView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var controller: ArStakeoutController
    @State private var relativeMode = false
    @State private var arrived = false
    @State private var recordMessage: String?

    init(model: AppModel) {
        self.model = model
        _controller = State(initialValue: ArStakeoutController(model: model))
    }

    var body: some View {
        ZStack {
            #if targetEnvironment(simulator)
            Color.black.ignoresSafeArea()
            Text("模擬器沒有相機與 ARKit,AR 放樣請在 iPhone 實機測試。")
                .foregroundStyle(.white).padding()
            #else
            ArViewContainer(controller: controller).ignoresSafeArea()
            #endif

            if let pt = controller.stakeScreenPoint, let target = model.stakeout.target {
                stakeLabel(target).position(x: pt.x, y: pt.y - 40)
            }
            if let angle = controller.offscreenAngleRad, controller.isAligned {
                EdgeArrow(angleRad: angle)
            }

            VStack(spacing: 10) {
                topBar
                if let msg = controller.trackingMessage { banner(msg, color: .orange) }
                Spacer()
                if !controller.isAligned {
                    alignmentCard
                } else if let r = rtkResult, r.distanceM < 1 {
                    BullseyeView(distanceM: r.distanceM, eastOffsetM: r.eastOffsetM, northOffsetM: r.northOffsetM,
                                 bearingDeg: r.bearingDeg, headingDeg: controller.cameraHeadingDeg)
                        .frame(width: 200, height: 200)
                }
                bottomPanel
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .preferredColorScheme(.dark)
        .onAppear { ScreenAwake.hold("arStakeout", true) }
        .onDisappear {
            ScreenAwake.hold("arStakeout", false)
            controller.detach()
        }
        .onChange(of: isWithinTolerance) { _, inside in
            arrived = inside
            if inside { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        }
    }

    // MARK: - 讀數(RTK)

    private var rtkResult: StakeOutResult? {
        guard let target = model.stakeout.target, let fix = model.session.fix, model.session.isConnected else { return nil }
        return StakeOutCalculator.calculate(current: fix.position, target: target.current)
    }

    private var isWithinTolerance: Bool {
        guard let r = rtkResult, model.session.fix?.fixQuality == 4 else { return false }
        return r.distanceM < model.settings.arToleranceM
    }

    private var cutFill: Double? {
        guard let target = model.stakeout.target, let fix = model.session.fix else { return nil }
        return StakeOutCalculator.cutFill(antennaAltM: fix.position.altM, poleHeightM: model.groundOffsetM,
                                          designHeightM: target.designHeightM)
    }

    // MARK: - 版面

    private var topBar: some View {
        HStack(spacing: 8) {
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.headline).frame(width: 40, height: 40)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .accessibilityLabel("關閉 AR")
            VStack(alignment: .leading, spacing: 1) {
                Text(model.stakeout.target.map { "目標:\($0.name)" } ?? String(localized: "沒有放樣目標")).font(.headline)
                Text(fixLine).font(.caption.monospacedDigit()).foregroundStyle(fixColor)
            }
            Spacer()
            Menu {
                Button { controller.resetAlignment() } label: { Label("重新對齊", systemImage: "arrow.counterclockwise") }
                if let a = controller.alignment {
                    Text(String(format: String(localized: "%d 站 · 站距 %.1f m · 殘差 %.3f m"), a.stationCount, a.spreadM, a.rmsM))
                }
            } label: {
                Label(controller.isAligned ? "已對齊" : "對齊中", systemImage: controller.isAligned ? "checkmark.seal.fill" : "scope")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
            }
        }
    }

    private var alignmentCard: some View {
        let a = controller.alignment
        let fixed = model.session.fix?.fixQuality == 4
        return VStack(alignment: .leading, spacing: 8) {
            Text("AR 對齊").font(.headline)
            Text("拿著測桿走 5–10 公尺,每走一段停 2 秒。需要 RTK 固定解,停住時會自動取樣。")
                .font(.footnote).foregroundStyle(.secondary)
            HStack(spacing: 16) {
                metric("站數", "\(controller.stationCount)/\(ArAlignment.minStations)", ok: controller.stationCount >= ArAlignment.minStations)
                metric("站距", String(format: "%.1f/%.0f m", a?.spreadM ?? 0, ArAlignment.minSpreadM), ok: (a?.spreadM ?? 0) >= ArAlignment.minSpreadM)
                metric("殘差", a.map { String(format: "%.3f m", $0.rmsM) } ?? "--", ok: a.map { $0.rmsM <= ArAlignment.maxRmsM } ?? false)
            }
            if !fixed {
                Label("目前不是 RTK 固定解,暫停取樣", systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.orange)
            } else if controller.isStill {
                HStack {
                    Label(String(format: String(localized: "停住中 · 已收 %d 筆"), controller.pendingSamples), systemImage: "pause.circle.fill")
                        .font(.footnote).foregroundStyle(.green)
                    Spacer()
                    Button("記錄此站") { controller.finishStationNow() }
                        .buttonStyle(.bordered).disabled(controller.pendingSamples < 2)
                }
            } else {
                Label("移動中", systemImage: "figure.walk").font(.footnote).foregroundStyle(.secondary)
            }
            if let a, a.stationCount >= ArAlignment.minStations, a.rmsM > ArAlignment.maxRmsM {
                Text("殘差偏大,可能有一站取樣時晃動。可繼續走動取樣(只保留最近 12 站),或重新對齊。")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var bottomPanel: some View {
        let r = rtkResult
        return VStack(spacing: 10) {
            HStack(spacing: 0) {
                readout(String(localized: "距離"), r.map { String(format: "%.3f", $0.distanceM) })
                if relativeMode, let r, let h = controller.cameraHeadingDeg {
                    let (fwd, right) = relative(r, headingDeg: h)
                    readout(fwd >= 0 ? String(localized: "往前") : String(localized: "往後"), String(format: "%.3f", abs(fwd)))
                    readout(right >= 0 ? String(localized: "往右") : String(localized: "往左"), String(format: "%.3f", abs(right)))
                } else {
                    readout(r.map { $0.northOffsetM >= 0 ? String(localized: "往北") : String(localized: "往南") } ?? String(localized: "南北"),
                            r.map { String(format: "%.3f", abs($0.northOffsetM)) })
                    readout(r.map { $0.eastOffsetM >= 0 ? String(localized: "往東") : String(localized: "往西") } ?? String(localized: "東西"),
                            r.map { String(format: "%.3f", abs($0.eastOffsetM)) })
                }
                if let cf = cutFill {
                    readout(cf >= 0 ? String(localized: "填") : String(localized: "挖"), String(format: "%.3f", abs(cf)))
                }
            }
            HStack(spacing: 10) {
                Toggle(isOn: $relativeMode) { Text(relativeMode ? "前後/左右" : "北/東").font(.footnote) }
                    .toggleStyle(.button)
                    .disabled(controller.cameraHeadingDeg == nil)
                Button {
                    let message = model.recordStakeout()
                    recordMessage = message
                    UINotificationFeedbackGenerator().notificationOccurred(message.hasPrefix(String(localized: "已記錄")) ? .success : .warning)
                } label: {
                    Label("REC", systemImage: "record.circle").font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(arrived ? .green : .accentColor)
                .disabled(model.session.fix == nil)
            }
            if let recordMessage {
                Text(recordMessage).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .task(id: recordMessage) { try? await Task.sleep(for: .seconds(6)); self.recordMessage = nil }
            }
        }
        .padding(12)
        .background(arrived ? AnyShapeStyle(Color.green.opacity(0.35)) : AnyShapeStyle(.ultraThinMaterial),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - 小元件

    private func stakeLabel(_ target: StakeoutTarget) -> some View {
        VStack(spacing: 2) {
            Text(target.name).font(.caption.weight(.bold))
            if let r = rtkResult { Text(String(format: "%.2f m", r.distanceM)).font(.caption2.monospacedDigit()) }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
    }

    private func readout(_ title: String, _ value: String?) -> some View {
        VStack(spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value ?? "--").font(.system(.title3, design: .monospaced).weight(.semibold))
                .lineLimit(1).minimumScaleFactor(0.5)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func metric(_ title: LocalizedStringKey, _ value: String, ok: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            HStack(spacing: 4) {
                Image(systemName: ok ? "checkmark.circle.fill" : "circle").foregroundStyle(ok ? .green : .secondary)
                Text(value).font(.footnote.monospacedDigit().weight(.semibold))
            }
        }
    }

    private func banner(_ text: String, color: Color) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.footnote.weight(.semibold)).foregroundStyle(color)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
    }

    private var fixLine: String {
        guard let fix = model.session.fix, model.session.isConnected else { return String(localized: "未連接儀器") }
        var s = FixQuality.label(fix.fixQuality)
        if let h = fix.horizontalErrorM, let v = fix.verticalErrorM { s += String(format: " · H %.3f V %.3f", h, v) }
        return s
    }

    private var fixColor: Color { model.session.fix?.fixQuality == 4 ? .green : .orange }

    /// 目標偏移(東/北)分解成相對相機朝向的前後/左右。
    private func relative(_ r: StakeOutResult, headingDeg: Double) -> (forward: Double, right: Double) {
        let h = headingDeg * .pi / 180
        let fe = sin(h), fn = cos(h)
        return (r.eastOffsetM * fe + r.northOffsetM * fn, r.eastOffsetM * fn - r.northOffsetM * fe)
    }
}

/// 目標在畫面外時,畫面邊緣的方向箭頭。
private struct EdgeArrow: View {
    let angleRad: Double

    var body: some View {
        GeometryReader { geo in
            let c = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let rx = geo.size.width / 2 - 36, ry = geo.size.height / 2 - 120
            let dx = sin(angleRad), dy = -cos(angleRad)
            let k = min(rx / max(abs(dx), 1e-6), ry / max(abs(dy), 1e-6))
            Image(systemName: "arrowtriangle.up.fill")
                .font(.system(size: 34))
                .foregroundStyle(.blue)
                .shadow(radius: 3)
                .rotationEffect(.radians(angleRad))
                .position(x: c.x + dx * k, y: c.y + dy * k)
                .accessibilityLabel("目標在畫面外")
        }
        .allowsHitTesting(false)
    }
}

#if !targetEnvironment(simulator)
private struct ArViewContainer: UIViewRepresentable {
    let controller: ArStakeoutController

    func makeUIView(context: Context) -> ARView {
        let view = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        controller.attach(view)
        return view
    }

    func updateUIView(_ uiView: ARView, context: Context) {}
}
#endif
