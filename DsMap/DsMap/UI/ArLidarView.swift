import ARKit
import CoordSys
import Gnss
import RealityKit
import Survey
import SwiftUI

/// LiDAR 打點(iPhone 相機 + LiDAR + ARKit + RTK):
/// 1. 對齊:與 AR 放樣相同,拿著測桿走 5–10 m、每段停 2 秒,固定解時自動取樣。
/// 2. 打點:準心對準 5 m 內的牆角、屋角、電桿等,穩定後按記錄。點的高程就是打到的位置,不扣儀器高。
struct ArLidarView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var controller: ArLidarController
    @State private var code = ""
    @State private var recordMessage: String?

    init(model: AppModel) {
        self.model = model
        _controller = State(initialValue: ArLidarController(model: model))
    }

    var body: some View {
        ZStack {
            #if targetEnvironment(simulator)
            Color.black.ignoresSafeArea()
            Text("模擬器沒有相機與 LiDAR,LiDAR 打點請在 iPhone 實機測試。")
                .foregroundStyle(.white).padding()
            #else
            LidarArViewContainer(controller: controller).ignoresSafeArea()
            #endif

            Crosshair(color: crosshairColor).allowsHitTesting(false)

            VStack(spacing: 10) {
                topBar
                if let msg = controller.trackingMessage { banner(msg) }
                if controller.showsWalk { walkBanner }
                if let stonex = model.session.stonex { TiltBadge(controller: stonex, compact: true) }
                Spacer()
                if !controller.isAligned { alignmentCard }
                bottomPanel
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .preferredColorScheme(.dark)
        .onAppear { ScreenAwake.hold("arLidar", true) }
        .onDisappear {
            ScreenAwake.hold("arLidar", false)
            controller.detach()
        }
    }

    private var crosshairColor: Color {
        if controller.rangeM == nil { return .white.opacity(0.6) }
        return controller.blockReason == nil ? .green : .orange
    }

    // MARK: - 版面

    private var topBar: some View {
        HStack(spacing: 8) {
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.headline).frame(width: 40, height: 40)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .accessibilityLabel("關閉 LiDAR 打點")
            VStack(alignment: .leading, spacing: 1) {
                Text("LiDAR 打點").font(.headline)
                Text(fixLine).font(.caption.monospacedDigit()).foregroundStyle(model.session.fix?.fixQuality == 4 ? .green : .orange)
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

    /// 遮蔽區續測:離最後一個對齊站走了多遠、漂移多少;太遠時提醒回開闊處更新對齊。
    private var walkBanner: some View {
        let text = String(format: String(localized: "離對齊站已走 %.1f m · 漂移約 ±%.0f cm"),
                          controller.walkedSinceStationM, controller.driftSigmaM * 100)
        return VStack(spacing: 2) {
            Label(text, systemImage: "figure.walk").font(.footnote.weight(.semibold).monospacedDigit())
            if controller.needsRealign {
                Text("請回到有 RTK 固定解的開闊處,桿子立直停 2 秒更新對齊").font(.caption)
            }
        }
        .foregroundStyle(controller.needsRealign ? .orange : .white)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var alignmentCard: some View {
        let a = controller.alignment
        let fixed = model.session.fix?.fixQuality == 4
        return VStack(alignment: .leading, spacing: 8) {
            Text("先做 AR 對齊").font(.headline)
            Text("在要打點的區域旁,拿著測桿走 5–10 公尺,每走一段停 2 秒、桿子立直。需要 RTK 固定解,停住時會自動取樣。")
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
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var bottomPanel: some View {
        let coords = previewCoordinates
        return VStack(spacing: 10) {
            HStack(spacing: 0) {
                readout(String(localized: "射程"), controller.rangeM.map { String(format: "%.2f m", $0) })
                readout(String(localized: "估計誤差"), controller.target.map { String(format: "±%.3f", $0.sigmaM) })
                readout("N", coords?.n)
                readout("E", coords?.e)
                readout("H", controller.target.map { String(format: "%.3f", $0.height) })
            }
            if let reason = controller.blockReason {
                Label(reason, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 10) {
                TextField("代碼", text: $code)
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 110)
                    .autocorrectionDisabled()
                Button {
                    record()
                } label: {
                    Label("記錄 LiDAR 點", systemImage: "scope").font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(controller.blockReason == nil ? .green : .gray)
                .disabled(controller.currentGround() == nil)
            }
            if let recordMessage {
                Text(recordMessage).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .task(id: recordMessage) { try? await Task.sleep(for: .seconds(5)); self.recordMessage = nil }
            }
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    /// 準心打到的點,以項目座標系統顯示(記錄前預覽)。
    private var previewCoordinates: (n: String, e: String)? {
        guard let g = controller.previewGround() else { return nil }
        return SurveyCoordinateText.pair(g, model.coordinates, transform: model.activeTransform)
    }

    private func record() {
        guard let r = controller.currentGround() else { return }
        let trimmed = code.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { model.codes.remember(trimmed) }
        let name = model.recordLidarPoint(ground: r.ground, measurement: r.measurement, code: trimmed)
        recordMessage = String(format: String(localized: "已記錄 %@(±%.3f m)"), name, r.measurement.sigmaM)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    // MARK: - 小元件

    private func readout(_ title: String, _ value: String?) -> some View {
        VStack(spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value ?? "--").font(.system(.footnote, design: .monospaced).weight(.semibold))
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

    private func banner(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.footnote.weight(.semibold)).foregroundStyle(.orange)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
    }

    private var fixLine: String {
        guard let fix = model.session.fix, model.session.isConnected else { return String(localized: "未連接儀器") }
        var s = FixQuality.label(fix.fixQuality)
        if let h = fix.horizontalErrorM, let v = fix.verticalErrorM { s += String(format: " · H %.3f V %.3f", h, v) }
        return s
    }
}

/// 畫面中心準心。
private struct Crosshair: View {
    let color: Color

    var body: some View {
        ZStack {
            Circle().stroke(color, lineWidth: 2).frame(width: 44, height: 44)
            Rectangle().fill(color).frame(width: 2, height: 18).offset(y: -31)
            Rectangle().fill(color).frame(width: 2, height: 18).offset(y: 31)
            Rectangle().fill(color).frame(width: 18, height: 2).offset(x: -31)
            Rectangle().fill(color).frame(width: 18, height: 2).offset(x: 31)
            Circle().fill(color).frame(width: 4, height: 4)
        }
        .shadow(color: .black.opacity(0.6), radius: 2)
    }
}

#if !targetEnvironment(simulator)
private struct LidarArViewContainer: UIViewRepresentable {
    let controller: ArLidarController

    func makeUIView(context: Context) -> ARView {
        let view = ARView(frame: .zero, cameraMode: .ar, automaticallyConfigureSession: false)
        controller.attach(view)
        return view
    }

    func updateUIView(_ uiView: ARView, context: Context) {}
}
#endif
