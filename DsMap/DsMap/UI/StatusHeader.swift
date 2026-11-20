import SwiftUI
import CoordSys
import Gnss
import Stonex

/// 主畫面頂部狀態列(比照測量手簿版型):左側精度色塊(H/V,底色為定位品質)、中間解算狀態與衛星數、
/// 右側儀器與 NTRIP 連線;下方一列為目前位置座標。點擊開啟儀器選擇。
struct StatusHeader: View {
    let model: AppModel
    var onTap: () -> Void

    var body: some View {
        let session = model.session
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let stale = session.fixReceivedAt.map { context.date.timeIntervalSince($0) > 3 } ?? true
            let fix = (session.isConnected && !stale) ? session.fix : nil
            Button(action: onTap) {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        precisionBlock(fix)
                        Divider()
                        solutionBlock(fix)
                        Divider()
                        linkBlock(session)
                    }
                    .frame(height: 58)
                    .background(Color(.systemBackground))
                    coordinateRow(fix)
                }
            }
            .buttonStyle(.plain)
        }
    }

    private func precisionBlock(_ fix: GnssFix?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("H: " + meters(fix?.horizontalErrorM))
            Text("V: " + meters(fix?.verticalErrorM))
        }
        .font(.system(.title3, design: .monospaced).weight(.semibold))
        .foregroundStyle(fix == nil ? Color.primary : Color.white)
        .padding(.horizontal, 10)
        .frame(maxHeight: .infinity, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(fix == nil ? Color(.secondarySystemBackground) : FixQuality.color(fix?.fixQuality), ignoresSafeAreaEdges: [])
        .accessibilityElement(children: .combine)
        .accessibilityLabel("水平精度 \(meters(fix?.horizontalErrorM)),垂直精度 \(meters(fix?.verticalErrorM))")
    }

    private func solutionBlock(_ fix: GnssFix?) -> some View {
        VStack(spacing: 3) {
            Text(FixQuality.label(fix?.fixQuality))
                .font(.subheadline.weight(.bold))
            Label(satelliteText(fix), systemImage: "antenna.radiowaves.left.and.right")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            if let fix, fix.differentialAgeSec > 0 {
                Text(String(format: String(localized: "齡期 %.0fs"), fix.differentialAgeSec))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(width: 96)
    }

    private func linkBlock(_ session: GnssSession) -> some View {
        VStack(spacing: 3) {
            Image(systemName: session.isConnected ? "dot.radiowaves.left.and.right" : "wifi.slash")
                .font(.title3)
                .foregroundStyle(session.isConnected ? Color.accentColor : Color.red)
            Text(linkText(session))
                .font(.caption2.weight(.semibold))
            Text("NTRIP " + ntripText(session.ntripState))
                .font(.caption2)
                .foregroundStyle(session.ntripState == .receiving ? Color.green : Color.secondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(width: 96)
    }

    private func coordinateRow(_ fix: GnssFix?) -> some View {
        Text(coordinateText(fix))
            .font(.system(.footnote, design: .monospaced).weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .foregroundStyle(Brand.orange)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(Brand.dark)
    }

    private func coordinateText(_ fix: GnssFix?) -> String {
        guard let p = fix?.position else { return "E ?   N ?   Z ?" }
        let (n, e) = SurveyCoordinateText.pair(p, model.coordinates, transform: model.activeTransform)
        var tilt = fix?.tiltDeg.map { "   " + String(format: String(localized: "傾斜 %.0f°"), $0) } ?? ""
        // 接收機有 IMU 資料但不能補償:提示一下(詳細原因在接收機設定)
        if tilt.isEmpty, let state = model.session.stonex?.tiltState, state != .compensating { tilt = "   " + String(localized: "IMU 未就緒") }
        return "E \(e)   N \(n)   Z " + String(format: "%.3f", p.altM) + tilt
    }

    /// 有 GSV 衛星清單時顯示「已用/可見」(接收機沒送 GSA 時已用改取 GGA 衛星數),否則只顯示 GGA 衛星數。
    private func satelliteText(_ fix: GnssFix?) -> String {
        guard let fix else { return "0" }
        let summary = SatelliteSummary(model.session.satellites)
        guard summary.visible > 0 else { return "\(fix.satelliteCount)" }
        let used = model.session.hasGsaData ? summary.used : fix.satelliteCount
        return "\(used)/\(summary.visible)"
    }

    private func meters(_ v: Double?) -> String {
        v.map { String(format: "%.3f", $0) } ?? "--"
    }

    private func linkText(_ session: GnssSession) -> String {
        switch session.linkState {
        case .connecting: return String(localized: "連線中…")
        case .failed: return String(localized: "連線失敗")
        case .disconnected: return String(localized: "未連接")
        default: return session.target?.label ?? String(localized: "已連接")
        }
    }

    private func ntripText(_ state: LinkState) -> String {
        switch state {
        case .receiving, .sending: return String(localized: "接收中")
        case .connecting: return String(localized: "連線中")
        case .failed: return String(localized: "失敗")
        case .disconnected: return String(localized: "關閉")
        }
    }
}
