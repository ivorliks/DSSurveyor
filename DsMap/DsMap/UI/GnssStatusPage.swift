import Charts
import CoordSys
import Gnss
import SwiftUI

/// GNSS 狀態頁(比照手簿「儀器 › GNSS狀態」):詳細、星空圖、星表、訊噪比四個子頁。
struct GnssStatusPage: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var tab: Tab = {
        #if DEBUG
        // 除錯用:`DSMAP_DEBUG_GNSS_TAB=skyplot|list|snr` 直接開該子頁。
        if let name = ProcessInfo.processInfo.environment["DSMAP_DEBUG_GNSS_TAB"],
           let t = Tab.allCases.first(where: { "\($0)" == name }) { return t }
        #endif
        return .detail
    }()

    enum Tab: CaseIterable {
        case detail, skyplot, list, snr

        var title: LocalizedStringKey {
            switch self {
            case .detail: return "詳細"
            case .skyplot: return "星空圖"
            case .list: return "星表"
            case .snr: return "訊噪比"
            }
        }
    }

    var body: some View {
        let session = model.session
        let summary = SatelliteSummary(session.satellites)
        NavigationStack {
            VStack(spacing: 0) {
                Picker("子頁", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

                switch tab {
                case .detail: GnssDetailList(model: model, summary: summary)
                case .skyplot: SkyplotPanel(satellites: session.satellites, summary: summary, hasGsa: session.hasGsaData)
                case .list: SatelliteTable(satellites: session.satellites)
                case .snr: SnrPanel(satellites: session.satellites, summary: summary)
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("GNSS 狀態")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}

// MARK: - 星系配色

/// 星系的識別色(分類色,固定順序,不輪替)。星空圖與訊噪比圖同一套;
/// 每個點/柱旁都有 G12、R05 這類編號文字,不只靠顏色辨識。
enum ConstellationStyle {
    static func color(_ c: Constellation) -> Color {
        switch c {
        case .gps: return dynamic(0x2a78d6, 0x3987e5)      // 藍
        case .glonass: return dynamic(0xeb6834, 0xd95926)  // 橘
        case .galileo: return dynamic(0x1baf7a, 0x199e70)  // 青綠
        case .beidou: return dynamic(0xeda100, 0xc98500)   // 黃
        case .qzss: return dynamic(0xe87ba4, 0xd55181)     // 洋紅
        case .sbas: return dynamic(0x008300, 0x008300)     // 綠
        case .navic: return dynamic(0x4a3aa7, 0x9085e9)    // 紫
        case .unknown: return .gray
        }
    }

    static func name(_ c: Constellation) -> LocalizedStringKey {
        switch c {
        case .gps: return "GPS"
        case .glonass: return "GLONASS"
        case .galileo: return "Galileo"
        case .beidou: return "北斗"
        case .qzss: return "QZSS"
        case .sbas: return "SBAS"
        case .navic: return "NavIC"
        case .unknown: return "其他"
        }
    }

    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
}

private extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                  blue: CGFloat(hex & 0xff) / 255, alpha: 1)
    }
}

private func satLabel(_ s: SatelliteSignal) -> String {
    s.constellation.code + String(format: "%02d", s.prn)
}

/// 圖例:星系色點 + 名稱 + 已用/可見。
private struct ConstellationLegend: View {
    let summary: SatelliteSummary

    var body: some View {
        FlowRow {
            ForEach(summary.groups, id: \.constellation) { g in
                HStack(spacing: 5) {
                    Circle().fill(ConstellationStyle.color(g.constellation)).frame(width: 9, height: 9)
                    Text(ConstellationStyle.name(g.constellation))
                    Text("\(g.used)/\(g.visible)").monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.caption)
            }
        }
    }
}

/// 簡單的換行排列(圖例項目多時自動換行)。
private struct FlowRow: Layout {
    var spacing: CGFloat = 14

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { x = 0; y += lineHeight + 6; lineHeight = 0 }
            x += s.width + spacing
            lineHeight = max(lineHeight, s.height)
        }
        return CGSize(width: width.isFinite ? width : x, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, lineHeight: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX, x + s.width > bounds.maxX { x = bounds.minX; y += lineHeight + 6; lineHeight = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            lineHeight = max(lineHeight, s.height)
        }
    }
}

private struct EmptySatellites: View {
    var body: some View {
        ContentUnavailableView("沒有衛星資料", systemImage: "antenna.radiowaves.left.and.right.slash",
                               description: Text("接收機需輸出 GSV(可見衛星)語句;手機內建定位不提供衛星資料。"))
    }
}

// MARK: - 詳細

private struct GnssDetailList: View {
    let model: AppModel
    let summary: SatelliteSummary

    var body: some View {
        let session = model.session
        let fix = session.isConnected ? session.fix : nil
        List {
            Section("解算") {
                LabeledContent("解算狀態", value: FixQuality.label(fix?.fixQuality))
                LabeledContent("HRMS / VRMS", value: pair(fix?.horizontalErrorM, fix?.verticalErrorM, "%.3f m"))
                LabeledContent("PDOP / HDOP / VDOP",
                               value: [fix?.pdop, fix.map(\.hdop), fix?.vdop].map { v in v.map { String(format: "%.2f", $0) } ?? "--" }.joined(separator: " / "))
                LabeledContent("差分齡期", value: fix.map { String(format: "%.1f s", $0.differentialAgeSec) } ?? "--")
                LabeledContent("UTC 時間", value: fix.map { utcText($0.timestampMillis) } ?? "--")
            }
            Section("衛星") {
                LabeledContent("已用 / 可見", value: summary.visible > 0 ? "\(summary.used) / \(summary.visible)" : "\(fix?.satelliteCount ?? 0) / --")
                if !summary.usedBreakdown.isEmpty {
                    LabeledContent("已用分項", value: summary.usedBreakdown).monospacedDigit()
                }
            }
            Section("位置") {
                if let p = fix?.position {
                    let (n, e) = SurveyCoordinateText.pair(p, model.coordinates, transform: model.activeTransform)
                    LabeledContent("N", value: n).monospacedDigit()
                    LabeledContent("E", value: e).monospacedDigit()
                    LabeledContent("緯度", value: String(format: "%.8f°", p.latDeg)).monospacedDigit()
                    LabeledContent("經度", value: String(format: "%.8f°", p.lonDeg)).monospacedDigit()
                    LabeledContent("正高", value: String(format: "%.3f m", p.altM)).monospacedDigit()
                    LabeledContent("橢球高", value: String(format: "%.3f m", p.altM + (fix?.geoidSeparationM ?? 0))).monospacedDigit()
                    LabeledContent("大地起伏", value: String(format: "%.3f m", fix?.geoidSeparationM ?? 0)).monospacedDigit()
                } else {
                    Text("尚無定位").foregroundStyle(.secondary)
                }
            }
            Section("移動") {
                LabeledContent("速度", value: fix.map { String(format: "%.2f km/h", $0.speedKmh) } ?? "--")
                LabeledContent("航向", value: fix.map { String(format: "%.1f°", $0.headingDeg) } ?? "--")
            }
            Section("資料鏈") {
                LabeledContent("儀器", value: session.target?.label ?? String(localized: "未連接"))
                LabeledContent("接收位元組", value: "\(session.bytesReceived)")
                LabeledContent("NTRIP 改正數", value: "\(session.rtcmBytesReceived) B")
            }
            if let stonex = session.stonex {
                NavigationLink {
                    StonexReceiverView(controller: stonex, settings: model.settings)
                } label: {
                    LabeledContent("接收機設定", value: stonex.info.model ?? stonex.phase.label)
                }
            }
            Section {
                if session.isRecordingRaw {
                    LabeledContent("錄製中", value: ByteCountFormatter.string(fromByteCount: Int64(session.rawRecordedBytes), countStyle: .file))
                        .monospacedDigit()
                    Button("停止錄製", role: .destructive) { session.stopRawRecording() }
                } else {
                    Button {
                        session.startRawRecording()
                    } label: {
                        Label("錄製原始資料", systemImage: "record.circle")
                    }
                    .disabled(!session.isConnected)
                }
                if let url = session.lastRawRecording, !session.isRecordingRaw {
                    ShareLink(item: url) {
                        Label("分享 \(url.lastPathComponent)", systemImage: "square.and.arrow.up")
                    }
                }
            } header: {
                Text("原始資料")
            } footer: {
                Text("把儀器送來的資料原封不動存檔(含 IMU 封包),錄完用 AirDrop 傳出供分析。")
            }
            Section {
                if session.isRecordingNtrip {
                    LabeledContent("錄製中", value: ByteCountFormatter.string(fromByteCount: Int64(session.ntripRecordedBytes), countStyle: .file))
                        .monospacedDigit()
                    Button("停止錄製", role: .destructive) { session.stopNtripRecording() }
                } else {
                    Button {
                        session.startNtripRecording()
                    } label: {
                        Label("錄製 NTRIP 改正數", systemImage: "record.circle")
                    }
                    .disabled(session.ntripState != .receiving)
                }
                if !session.lastNtripRecording.isEmpty, !session.isRecordingNtrip {
                    ShareLink(items: session.lastNtripRecording) {
                        Label("分享 \(session.lastNtripRecording.count) 個檔案", systemImage: "square.and.arrow.up")
                    }
                }
            } header: {
                Text("NTRIP 改正數")
            } footer: {
                Text("存下 caster 送來的 RTCM(.rtcm),另附 .csv 記錄每次回報位置與廣播參數改變的時間、位置與參數。可邊走邊錄,看廣播參數怎麼隨位置變。也可在「檔案」App 的 DS量測幫手/RawLogs 取得。")
            }
        }
    }

    private func pair(_ a: Double?, _ b: Double?, _ format: String) -> String {
        [a, b].map { v in v.map { String(format: format, $0) } ?? "--" }.joined(separator: " / ")
    }

    private func utcText(_ millis: Int64) -> String {
        let s = millis / 1000
        return String(format: "%02d:%02d:%02d", (s / 3600) % 24, (s / 60) % 60, s % 60)
    }
}

// MARK: - 星空圖

private struct SkyplotPanel: View {
    let satellites: [TrackedSatellite]
    let summary: SatelliteSummary
    let hasGsa: Bool

    var body: some View {
        if satellites.isEmpty {
            EmptySatellites()
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Skyplot(satellites: satellites)
                        .aspectRatio(1, contentMode: .fit)
                        .padding(8)
                    ConstellationLegend(summary: summary)
                    Text(hasGsa ? "實心=參與解算,空心=可見未使用。圓心為天頂,外圈為地平線,內圈依序為仰角 30°、60°。"
                                : "接收機未送 GSA,無法判斷哪些衛星參與解算。圓心為天頂,外圈為地平線。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(16)
            }
        }
    }
}

/// 星空圖:極座標,方位角 0°=北、順時針;半徑 = (90 - 仰角)/90。
private struct Skyplot: View {
    let satellites: [TrackedSatellite]

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let r = size / 2 - 18
            let c = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            ZStack {
                Canvas { ctx, _ in
                    let grid = GraphicsContext.Shading.color(.secondary.opacity(0.35))
                    for frac in [1.0, 2.0 / 3, 1.0 / 3] {
                        let rr = r * frac
                        ctx.stroke(Path(ellipseIn: CGRect(x: c.x - rr, y: c.y - rr, width: rr * 2, height: rr * 2)), with: grid, lineWidth: 1)
                    }
                    var cross = Path()
                    cross.move(to: CGPoint(x: c.x - r, y: c.y)); cross.addLine(to: CGPoint(x: c.x + r, y: c.y))
                    cross.move(to: CGPoint(x: c.x, y: c.y - r)); cross.addLine(to: CGPoint(x: c.x, y: c.y + r))
                    ctx.stroke(cross, with: grid, lineWidth: 1)
                }
                ForEach(Array(zip(["N", "E", "S", "W"], [0.0, 90, 180, 270])), id: \.0) { label, az in
                    Text(label)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .position(point(az: az, el: 0, c: c, r: r + 11))
                }
                ForEach(satellites, id: \.signal.id) { sat in
                    let color = ConstellationStyle.color(sat.signal.constellation)
                    let p = point(az: Double(sat.signal.azimuthDeg), el: Double(sat.signal.elevationDeg), c: c, r: r)
                    ZStack {
                        Circle()
                            .fill(sat.inUse ? color : Color(.systemBackground))
                            .overlay(Circle().stroke(color, lineWidth: 2))
                            .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 2).padding(-2))
                            .frame(width: 12, height: 12)
                        Text(satLabel(sat.signal))
                            .font(.system(size: 9, weight: .medium).monospacedDigit())
                            .foregroundStyle(.primary)
                            .offset(y: -12)
                    }
                    .position(p)
                    .accessibilityLabel(sat.inUse
                        ? Text("\(satLabel(sat.signal)),仰角 \(sat.signal.elevationDeg) 度,方位 \(sat.signal.azimuthDeg) 度,參與解算")
                        : Text("\(satLabel(sat.signal)),仰角 \(sat.signal.elevationDeg) 度,方位 \(sat.signal.azimuthDeg) 度"))
                }
            }
        }
    }

    private func point(az: Double, el: Double, c: CGPoint, r: CGFloat) -> CGPoint {
        let rr = r * CGFloat(max(0, min(90, 90 - el)) / 90)
        let a = az * .pi / 180
        return CGPoint(x: c.x + rr * CGFloat(sin(a)), y: c.y - rr * CGFloat(cos(a)))
    }
}

// MARK: - 星表

private struct SatelliteTable: View {
    let satellites: [TrackedSatellite]

    var body: some View {
        if satellites.isEmpty {
            EmptySatellites()
        } else {
            List {
                Section {
                    ForEach(sorted(satellites), id: \.signal.id) { sat in
                        HStack {
                            Circle().fill(ConstellationStyle.color(sat.signal.constellation)).frame(width: 8, height: 8)
                            Text(satLabel(sat.signal)).frame(width: 44, alignment: .leading)
                            Text("\(sat.signal.elevationDeg)°").frame(maxWidth: .infinity, alignment: .trailing)
                            Text("\(sat.signal.azimuthDeg)°").frame(maxWidth: .infinity, alignment: .trailing)
                            Text(sat.signal.snrDb.map(String.init) ?? "--").frame(maxWidth: .infinity, alignment: .trailing)
                            Image(systemName: sat.inUse ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(sat.inUse ? Color.green : Color.secondary)
                                .frame(width: 36)
                                .accessibilityLabel(sat.inUse ? "參與解算" : "未使用")
                        }
                        .font(.subheadline.monospacedDigit())
                    }
                } header: {
                    HStack {
                        Text("衛星").frame(width: 60, alignment: .leading)
                        Text("仰角").frame(maxWidth: .infinity, alignment: .trailing)
                        Text("方位").frame(maxWidth: .infinity, alignment: .trailing)
                        Text("SNR").frame(maxWidth: .infinity, alignment: .trailing)
                        Text("使用").frame(width: 36)
                    }
                }
            }
        }
    }
}

// MARK: - 訊噪比

private struct SnrPanel: View {
    let satellites: [TrackedSatellite]
    let summary: SatelliteSummary
    @State private var selected: String?

    var body: some View {
        let tracked = sorted(satellites).filter { $0.signal.snrDb != nil }
        if tracked.isEmpty {
            EmptySatellites()
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("訊噪比 C/N0(dB-Hz)")
                        .font(.subheadline.weight(.semibold))
                    ScrollView(.horizontal) {
                        Chart(tracked, id: \.signal.id) { sat in
                            BarMark(x: .value("衛星", satLabel(sat.signal)), y: .value("SNR", sat.signal.snrDb ?? 0), width: 14)
                                .foregroundStyle(ConstellationStyle.color(sat.signal.constellation).opacity(sat.inUse ? 1 : 0.35))
                                .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4))
                            if selected == satLabel(sat.signal) {
                                RuleMark(x: .value("衛星", satLabel(sat.signal)))
                                    .foregroundStyle(.secondary.opacity(0.3))
                                    .annotation(position: .top, overflowResolution: .init(x: .fit, y: .disabled)) {
                                        Text("\(satLabel(sat.signal))  \(sat.signal.snrDb ?? 0) dB-Hz\(sat.inUse ? " · 使用中" : "")")
                                            .font(.caption.monospacedDigit())
                                            .padding(.horizontal, 6).padding(.vertical, 3)
                                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                                    }
                            }
                        }
                        .chartYScale(domain: 0...60)
                        .chartYAxis {
                            AxisMarks(position: .leading, values: [0, 20, 40, 60]) {
                                AxisGridLine().foregroundStyle(.secondary.opacity(0.25))
                                AxisValueLabel()
                            }
                        }
                        .chartXAxis {
                            AxisMarks { AxisValueLabel(orientation: .verticalReversed).font(.system(size: 9).monospacedDigit()) }
                        }
                        .chartXSelection(value: $selected)
                        .frame(width: max(320, CGFloat(tracked.count) * 22), height: 260)
                        .padding(.top, 24)
                    }
                    ConstellationLegend(summary: summary)
                    Text("深色柱=參與解算,淡色柱=可見未使用。點選長條可看數值。一般 40 dB-Hz 以上訊號良好,30 以下易受遮蔽或多路徑影響。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(16)
            }
        }
    }
}

private func sorted(_ sats: [TrackedSatellite]) -> [TrackedSatellite] {
    let order = Dictionary(uniqueKeysWithValues: Constellation.allCases.enumerated().map { ($1, $0) })
    return sats.sorted {
        let a = order[$0.signal.constellation] ?? 0, b = order[$1.signal.constellation] ?? 0
        return a != b ? a < b : $0.signal.prn < $1.signal.prn
    }
}

private extension SatelliteSignal {
    var id: String { constellation.code + String(prn) }
}
