import Stonex
import SwiftUI
import UIKit

/// 傾斜量測的狀態與提醒(Stonex 接收機有 IMU 資料時才顯示)。
struct TiltAdvice: Equatable {
    enum Level { case ok, warning, error }
    let level: Level
    let title: String
    let detail: String?

    /// 傾角超過這個值精度明顯下降(Stonex 規格多為 60° 內,實務建議 30° 內)。
    static let recommendedMaxDeg = 30
    /// 沒有補償時,桿子傾斜超過這個角度就不給記錄。
    static let uncompensatedMaxDeg = 3

    init?(state: StonexGeins.TiltState?, tiltDeg: Int?, hint: String?) {
        guard let state else { return nil }
        let t = tiltDeg ?? 0
        switch state {
        case .compensating where t > Self.recommendedMaxDeg:
            level = .warning
            title = String(localized: "傾斜 \(t)°:角度過大")
            detail = String(localized: "精度會下降,建議傾斜在 \(Self.recommendedMaxDeg)° 以內")
        case .compensating:
            level = .ok
            title = String(localized: "傾斜補償中 \(t)°")
            detail = nil
        case .bubbleOnly, .unavailable:
            if t > Self.uncompensatedMaxDeg {
                level = .error
                title = String(localized: "桿子傾斜 \(t)°,沒有補償")
                detail = String(localized: "請把桿子立直再記錄") + (hint.map { "。" + $0 } ?? "")
            } else {
                level = .warning
                title = state == .bubbleOnly ? String(localized: "傾斜補償未就緒:桿子要立直") : String(localized: "傾斜補償不可用:桿子要立直")
                detail = hint
            }
        }
    }

    var color: Color {
        switch level {
        case .ok: .green
        case .warning: .orange
        case .error: .red
        }
    }

    var systemImage: String {
        switch level {
        case .ok: "angle"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "exclamationmark.octagon.fill"
        }
    }
}

/// 地圖、放樣、記錄畫面共用的傾斜狀態膠囊;點一下開啟接收機設定。
struct TiltBadge: View {
    let controller: StonexController
    var compact = false
    var onTap: (() -> Void)?

    var body: some View {
        if let advice = TiltAdvice(state: controller.tiltState, tiltDeg: controller.poleTiltDeg, hint: controller.tiltHint) {
            Button { onTap?() } label: {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: advice.systemImage)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(advice.title).font(.footnote.weight(.bold)).monospacedDigit()
                        if !compact, let d = advice.detail { Text(d).font(.caption) }
                    }
                }
                .foregroundStyle(advice.level == .ok ? Color.primary : Color.white)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(advice.level == .ok ? AnyShapeStyle(.regularMaterial) : AnyShapeStyle(advice.color), in: Capsule())
                .overlay(Capsule().stroke(advice.color, lineWidth: advice.level == .ok ? 2 : 0))
            }
            .buttonStyle(.plain)
            .disabled(onTap == nil)
            .accessibilityLabel(advice.title + (advice.detail.map { "," + $0 } ?? ""))
        }
    }
}

/// 傾斜補償開始/中斷時提醒一次(提示文字 + 震動)。
struct TiltTransitionAlert: ViewModifier {
    let controller: StonexController?
    var notify: (String) -> Void

    func body(content: Content) -> some View {
        content.onChange(of: controller?.tiltState) { old, new in
            guard let old, let new, old != new else { return }
            let haptic = UINotificationFeedbackGenerator()
            if new == .compensating {
                haptic.notificationOccurred(.success)
                notify(String(localized: "傾斜補償已就緒,可以傾斜量測"))
            } else if old == .compensating {
                haptic.notificationOccurred(.warning)
                notify(String(localized: "傾斜補償中斷:請立直桿子,或在固定解下晃動桿子重新初始化"))
            }
        }
    }
}
