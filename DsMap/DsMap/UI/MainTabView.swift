import SwiftUI

/// App 主框架(比照測量手簿版型):頂部 `StatusHeader`、中間內容、底部六個分頁。
/// 「測量」分頁是地圖(`ContentView`),其餘分頁是功能格,點擊開啟既有的各功能畫面。
/// 地圖一直留在畫面階層中(只是隱藏),切換分頁不會重建地圖或中斷定位顯示。
struct MainTabView: View {
    let model: AppModel
    @State private var tab: Tab = .survey
    @State private var panel: Panel?
    @State private var showStakeout = false
    @State private var showLidar = false

    enum Tab: CaseIterable {
        case project, instrument, survey, config, calibration, tools

        var title: LocalizedStringKey {
            switch self {
            case .project: return "項目"
            case .instrument: return "儀器"
            case .survey: return "測量"
            case .config: return "配置"
            case .calibration: return "校正"
            case .tools: return "工具"
            }
        }

        var systemImage: String {
            switch self {
            case .project: return "folder"
            case .instrument: return "antenna.radiowaves.left.and.right"
            case .survey: return "mappin.and.ellipse"
            case .config: return "gearshape.2"
            case .calibration: return "slider.vertical.3"
            case .tools: return "wrench.and.screwdriver"
            }
        }
    }

    enum Panel: String, Identifiable {
        case projects, projectProperties, surveyList, cadLayers, layers, query, locate, instrument, gnssStatus, ntrip, settings, localization, cogo, stakeoutPicker, stonex
        var id: String { rawValue }
    }

    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(spacing: 0) {
            StatusHeader(model: model) { panel = .instrument }
                .background(Color(.systemBackground).ignoresSafeArea(edges: .top))
            SaveFailureBanner { model.resaveAll() }

            ZStack {
                ContentView(model: model, showStakeout: $showStakeout, showLidar: $showLidar)
                    .opacity(tab == .survey ? 1 : 0)
                    .allowsHitTesting(tab == .survey)
                    .accessibilityHidden(tab != .survey)
                if tab != .survey {
                    VStack(spacing: 0) {
                        if tab == .project { currentProjectBar }
                        FeatureGrid(tiles: tiles(for: tab))
                    }
                }
            }
            .frame(maxHeight: .infinity)

            TabBar(selection: $tab)
        }
        .sheet(item: $panel) { sheet(for: $0) }
        .onAppear { ScreenAwake.always = model.settings.keepScreenAwake }
        .onChange(of: model.settings.keepScreenAwake) { _, on in ScreenAwake.always = on }
        .onChange(of: scenePhase) { _, phase in if phase == .active { ScreenAwake.refresh() } }
        #if DEBUG
        // 除錯用:`DSMAP_DEBUG_TAB=project|instrument|…` 啟動即切到該分頁、`DSMAP_DEBUG_PANEL=gnssStatus|…` 開啟該畫面,供模擬器截圖。
        .onAppear {
            let env = ProcessInfo.processInfo.environment
            if let name = env["DSMAP_DEBUG_TAB"], let t = Tab.allCases.first(where: { "\($0)" == name }) { tab = t }
            if let name = env["DSMAP_DEBUG_PANEL"], let p = Panel(rawValue: name) {
                Task { try? await Task.sleep(for: .seconds(2)); panel = p }
            }
        }
        #endif
    }

    /// 項目分頁頂端顯示目前項目,點擊開啟項目管理。
    private var currentProjectBar: some View {
        Button { panel = .projects } label: {
            HStack {
                Image(systemName: "folder.fill").foregroundStyle(Brand.orange)
                Text("項目:\(model.projects.current.name)").font(.subheadline.weight(.semibold))
                Spacer()
                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.horizontal).padding(.vertical, 10)
            .background(Color(.secondarySystemBackground))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 功能格

    private func tiles(for tab: Tab) -> [FeatureTile] {
        let session = model.session
        switch tab {
        case .project:
            return [
                FeatureTile("項目管理", "folder", asset: "tile_file") { panel = .projects },
                FeatureTile("項目屬性", "info.circle", asset: "tile_info") { panel = .projectProperties },
                FeatureTile("測量點清單", "list.bullet.rectangle", asset: "tile_data_logger") { panel = .surveyList },
                FeatureTile("測量圖層與編碼", "tag", asset: "tile_label_point") { panel = .cadLayers },
                FeatureTile("圖層與匯入匯出", "square.stack.3d.up", asset: "tile_map") { panel = .layers },
                FeatureTile("資料查詢", "magnifyingglass", asset: "tile_label_point") { panel = .query },
                FeatureTile("座標定位", "scope", asset: "tile_point") { panel = .locate },
            ]
        case .instrument:
            var tiles = [
                FeatureTile("連接儀器", "antenna.radiowaves.left.and.right", asset: "tile_receiver") { panel = .instrument },
                FeatureTile("GNSS 狀態", "dot.scope", asset: "tile_satellite") { panel = .gnssStatus },
                FeatureTile("NTRIP 差分", "network", asset: "tile_ntrip") { panel = .ntrip },
            ]
            if session.stonex != nil {
                tiles.insert(FeatureTile("接收機設定", "slider.horizontal.below.rectangle", asset: "tile_serial_port") { panel = .stonex }, at: 2)
            }
            if session.target != nil {
                tiles.append(FeatureTile("中斷連線", "xmark.circle", role: .destructive, asset: "tile_disconnect") { session.disconnect() })
            }
            return tiles
        case .survey:
            return []
        case .config:
            return [
                FeatureTile("系統設定", "gearshape", asset: "tile_settings") { panel = .settings },
            ]
        case .calibration:
            return [
                FeatureTile("控制點校正", "slider.horizontal.3", asset: "tile_station_setup") { panel = .localization },
            ]
        case .tools:
            var tiles = [
                FeatureTile("COGO 計算", "function", asset: "tile_inverse") { panel = .cogo },
                FeatureTile("量距", "ruler", asset: "tile_units") { startDrawing(.ruler) },
                FeatureTile("量面積", "square.dashed", asset: "tile_area") { startDrawing(.area) },
                FeatureTile("手繪點", "mappin", asset: "tile_label_point") { startDrawing(.drawPoint) },
                FeatureTile("手繪線", "point.topleft.down.to.point.bottomright.curvepath", asset: "tile_ref_line") { startDrawing(.drawLine) },
                FeatureTile("手繪面", "pentagon", asset: "tile_contour") { startDrawing(.drawPolygon) },
                FeatureTile("選擇放樣目標", "flag.checkered", asset: "tile_stakeout") { panel = .stakeoutPicker },
                FeatureTile("LiDAR 打點", "scope", asset: "tile_point") { openLidar() },
            ]
            if model.stakeout.target != nil {
                tiles.append(FeatureTile("放樣導引", "location.north.line", asset: "tile_measure") { openStakeout() })
            }
            return tiles
        }
    }

    @ViewBuilder
    private func sheet(for panel: Panel) -> some View {
        switch panel {
        case .projects:
            ProjectListView(model: model) { gotoLocalization in
                self.panel = nil
                tab = .project
                guard gotoLocalization else { return }
                Task {
                    try? await Task.sleep(for: .milliseconds(450))
                    self.panel = .localization
                }
            }
        case .projectProperties: ProjectPropertiesView(model: model, info: model.projects.current)
        case .surveyList:
            SurveyListView(repository: model.repository, coordinates: model.coordinates, codes: model.codes,
                           transform: model.activeTransform,
                           onLocate: { model.map.pendingCenter = $0; tab = .survey },
                           onStakeout: { model.setStakeout(point: $0); openStakeout() })
        case .cadLayers: CadLayersView(model: model)
        case .layers: LayerListView(model: model, onZoom: { tab = .survey })
        case .query: DataQueryView(model: model, onLocated: { tab = .survey }, onStakeout: { openStakeout() })
        case .locate: PositionLocateView(model: model) { openStakeout() }
        case .instrument: InstrumentSheet(session: model.session)
        case .gnssStatus: GnssStatusPage(model: model)
        case .ntrip: NtripPanel(session: model.session)
        case .settings: SettingsView(model: model)
        case .localization: LocalizationView(model: model)
        case .cogo: CogoView(model: model)
        case .stakeoutPicker: StakeoutPickerView(model: model) { openStakeout() }
        case .stonex:
            NavigationStack {
                Group {
                    if let c = model.session.stonex { StonexReceiverView(controller: c, settings: model.settings) } else { Text("未連接 Wi-Fi 接收機") }
                }
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { self.panel = nil } } }
            }
        }
    }

    private func startDrawing(_ mode: DrawingSession.Mode) {
        model.startDrawing(mode)
        tab = .survey
    }

    /// 切到地圖分頁再開放樣導引。功能格的畫面此時可能正在收合,等收合完成才呈現全螢幕畫面,
    /// 否則 SwiftUI 會因「已有畫面呈現中」而略過。
    private func openLidar() {
        panel = nil
        tab = .survey
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            showLidar = true
        }
    }

    private func openStakeout() {
        panel = nil
        tab = .survey
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            showStakeout = true
        }
    }
}

struct FeatureTile: Identifiable {
    let title: LocalizedStringKey
    let systemImage: String
    var role: ButtonRole?
    /// 品牌功能圖示(Resources/FunctionIcons.xcassets 的 tile_*,深灰圓角底 + 橘色線條);nil 時用 SF Symbol。
    var asset: String?
    let action: () -> Void
    let id = UUID()

    init(_ title: LocalizedStringKey, _ systemImage: String, role: ButtonRole? = nil, asset: String? = nil,
         action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.role = role
        self.asset = asset
        self.action = action
    }
}

private struct FeatureGrid: View {
    let tiles: [FeatureTile]
    private let columns = [GridItem(.adaptive(minimum: 100, maximum: 140), spacing: 12)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 20) {
                ForEach(tiles) { tile in
                    Button(role: tile.role, action: tile.action) {
                        VStack(spacing: 8) {
                            if let asset = tile.asset {
                                Image(asset)
                                    .resizable()
                                    .frame(width: 64, height: 64)
                                    .accessibilityHidden(true)
                            } else {
                                Image(systemName: tile.systemImage)
                                    .font(.system(size: 28, weight: .medium))
                                    .foregroundStyle(Brand.orange)
                                    .frame(width: 64, height: 64)
                                    .background(Brand.dark, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            Text(tile.title)
                                .font(.footnote)
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
    }
}

/// 底部分頁列:品牌深灰底,選中的分頁以橘色圖示與頂端橘條強調,延伸到底部安全區。
private struct TabBar: View {
    @Binding var selection: MainTabView.Tab

    var body: some View {
        HStack(spacing: 0) {
            ForEach(MainTabView.Tab.allCases, id: \.self) { tab in
                let selected = tab == selection
                Button { selection = tab } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tab.systemImage).font(.system(size: 20)).frame(height: 26)
                        Text(tab.title).font(.caption2.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .foregroundStyle(selected ? Brand.orange : Color.white.opacity(0.75))
                    .overlay(alignment: .top) {
                        if selected { Rectangle().fill(Brand.orange).frame(height: 3) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .background(Brand.dark.ignoresSafeArea(edges: .bottom))
    }
}

/// 資料存檔失敗時的常駐警告(不會自動消失),附「重試」。存檔成功後 `SaveHealth` 清除狀態,警告隨之消失。
private struct SaveFailureBanner: View {
    var health = SaveHealth.shared
    var onRetry: () -> Void

    var body: some View {
        if let message = health.message {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                Text(message).font(.footnote.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading)
                Button("重試", action: onRetry)
                    .font(.footnote.weight(.bold))
                    .buttonStyle(.bordered)
                    .tint(.white)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Color.red)
            .accessibilityElement(children: .combine)
        }
    }
}

/// NTRIP 設定原本只從其他畫面推入,單獨開啟時補上導覽列與「完成」。
private struct NtripPanel: View {
    let session: GnssSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            NtripSettingsView(session: session)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}
