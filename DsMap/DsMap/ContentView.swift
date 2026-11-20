import SwiftUI
import CoordSys
import Survey

struct ContentView: View {
    let model: AppModel
    /// 全螢幕放樣導引;由外層 `MainTabView` 持有,功能格也能開啟。
    @Binding var showStakeout: Bool
    /// LiDAR 打點全螢幕畫面;功能格也能開啟。
    @Binding var showLidar: Bool
    @State private var showInstrument = false
    @State private var showSurveyList = false
    @State private var showLayers = false
    @State private var showStakeoutPicker = false
    @State private var showLocalization = false
    @State private var showCogo = false
    @State private var showQuery = false
    @State private var showLocate = false
    @State private var showSettings = false
    @State private var showReceiver = false
    @State private var measureResult: String?
    @State private var drawnKind: DrawnFeature.Kind?

    #if DEBUG
    /// 除錯用:`DSMAP_DEBUG_SHEET=settings|cogo|layers|...` 啟動即開啟該畫面,供模擬器截圖檢查(深色模式、iPad)。
    private func debugOpen() {
        switch ProcessInfo.processInfo.environment["DSMAP_DEBUG_SHEET"] {
        case "settings": showSettings = true
        case "cogo": showCogo = true
        case "layers": showLayers = true
        case "localization": showLocalization = true
        case "query": showQuery = true
        case "locate": showLocate = true
        case "instrument": showInstrument = true
        case "list": showSurveyList = true
        case "stakeout": showStakeout = true
        case "lidar": showLidar = true
        case "picker": showStakeoutPicker = true
        case "record": model.recorder.begin()
        default: break
        }
    }
    #endif

    var body: some View {
        let session = model.session
        let map = model.map
        let settings = model.settings
        let recorder = model.recorder
        @Bindable var mapBinding = model.map

        ZStack {
            MapViewRepresentable(controller: map)
                .ignoresSafeArea()
                .overlay { if showCenter { CenterCrosshair().allowsHitTesting(false) } }

            VStack {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        if let t = model.activeTransform {
                            Button { showLocalization = true } label: {
                                Label(String(format: String(localized: "校正 RMS %.3f m"), t.rmsErrorM), systemImage: "slider.horizontal.3")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 10).padding(.vertical, 5)
                                    .background(.regularMaterial, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Spacer()
                    VStack(spacing: 12) {
                        Menu {
                            Picker("底圖", selection: Binding(get: { map.baseSource }, set: { model.setBaseSource($0) })) {
                                ForEach(NlscLayer.allCases) { Text($0.title).tag(BaseSource.nlsc($0)) }
                                ForEach(OfflineMaps.entries(), id: \.file) { m in
                                    Text("離線:\(m.name)").tag(BaseSource.offline(m.file))
                                }
                            }
                        } label: {
                            MapButtonLabel(systemName: "map")
                        }
                        Button { showLayers = true } label: {
                            MapButtonLabel(systemName: "square.stack.3d.up")
                        }
                        .accessibilityLabel("圖層")
                        Button { recenter() } label: {
                            MapButtonLabel(systemName: session.isConnected ? "scope" : "location")
                        }
                        .accessibilityLabel("回到目前位置")
                        Menu {
                            Menu {
                                Button { model.startDrawing(.ruler) } label: { Label("量距", systemImage: "ruler") }
                                Button { model.startDrawing(.area) } label: { Label("量面積", systemImage: "square.dashed") }
                                Divider()
                                Button { model.startDrawing(.drawPoint) } label: { Label("手繪點", systemImage: "mappin") }
                                Button { model.startDrawing(.drawLine) } label: { Label("手繪線", systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
                                Button { model.startDrawing(.drawPolygon) } label: { Label("手繪面", systemImage: "pentagon") }
                            } label: { Label("量測與繪圖", systemImage: "pencil.and.ruler") }
                            Button { showQuery = true } label: { Label("資料查詢", systemImage: "magnifyingglass") }
                            Button { showLocate = true } label: { Label("座標定位", systemImage: "mappin.and.ellipse") }
                            Toggle(isOn: Binding(get: { settings.showMapCenter }, set: { settings.showMapCenter = $0 })) {
                                Label("顯示畫面中心座標", systemImage: "plus.viewfinder")
                            }
                            Divider()
                            Button { showSettings = true } label: { Label("設定", systemImage: "gearshape") }
                            Button { showCogo = true } label: { Label("COGO 計算", systemImage: "function") }
                            Button { showLocalization = true } label: { Label("控制點校正", systemImage: "slider.horizontal.3") }
                            Button { showStakeoutPicker = true } label: { Label("選擇放樣點/線/面", systemImage: "flag.checkered") }
                            Button { showLidar = true } label: { Label("LiDAR 打點", systemImage: "scope") }
                            if model.stakeout.target != nil {
                                Button(role: .destructive) { model.clearStakeout() } label: { Label("清除放樣目標", systemImage: "xmark.circle") }
                            }
                        } label: {
                            MapButtonLabel(systemName: "ellipsis")
                        }
                        .accessibilityLabel("更多")
                        if session.isConnected {
                            Button {
                                settings.followPosition.toggle()
                                map.followGnss = settings.followPosition
                            } label: {
                                MapButtonLabel(systemName: settings.followPosition ? "location.fill.viewfinder" : "location.slash")
                            }
                            .accessibilityLabel("跟隨定位")
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                Spacer()

                if model.drawing.isActive {
                    DrawingBar(drawing: model.drawing, canAddFix: session.isConnected && session.fix != nil,
                               onAddFix: { if let f = session.fix { model.drawing.add(f.position); model.syncDrawingToMap() } },
                               onFinish: finishDrawing, onCancel: { model.endDrawing() })
                        .padding(.bottom, 8)
                }

                if !model.drawing.isActive, let stonex = session.stonex {
                    TiltBadge(controller: stonex) { showReceiver = true }
                        .padding(.horizontal).padding(.bottom, 8)
                }

                if !model.drawing.isActive, let target = model.stakeout.target {
                    StakeoutChip(target: target, session: session) { showStakeout = true } onClear: { model.clearStakeout() }
                        .padding(.bottom, 8)
                }

                if !model.drawing.isActive {
                    RecordBar(recorder: recorder, session: session, count: model.repository.points.count) { showSurveyList = true }
                        .padding(.bottom, 8)
                }

                if showCenter {
                    CenterReadout(map: map, coordinates: model.coordinates, transform: model.activeTransform)
                        .padding(.bottom, 8)
                }
            }
        }
        #if DEBUG
        .task { try? await Task.sleep(nanoseconds: 1_500_000_000); debugOpen() }
        #endif
        .sheet(isPresented: $showInstrument) { InstrumentSheet(session: session) }
        .sheet(isPresented: $showSurveyList) {
            SurveyListView(repository: model.repository, coordinates: model.coordinates, codes: model.codes,
                           transform: model.activeTransform,
                           onLocate: { map.pendingCenter = $0 },
                           onStakeout: { model.setStakeout(point: $0); showStakeout = true })
        }
        .sheet(isPresented: $showLocalization) { LocalizationView(model: model) }
        .sheet(isPresented: $showSettings) { SettingsView(model: model) }
        .sheet(isPresented: $showCogo) { CogoView(model: model) }
        .sheet(isPresented: $showQuery) { DataQueryView(model: model, onLocated: {}, onStakeout: { showStakeout = true }) }
        .sheet(isPresented: $showLocate) { PositionLocateView(model: model) { showStakeout = true } }
        .sheet(item: Binding(get: { drawnKind.map(DrawnSheetItem.init) }, set: { drawnKind = $0?.kind })) { item in
            DrawnFeatureSheet(label: model.drawing.mode?.label ?? String(localized: "手繪"),
                              defaultName: model.repository.nextAutoName(prefix: "D"),
                              onSave: { name, memo in model.saveDrawn(kind: item.kind, name: name, memo: memo); drawnKind = nil },
                              onCancel: { drawnKind = nil })
        }
        .alert("量測結果", isPresented: Binding(get: { measureResult != nil }, set: { if !$0 { measureResult = nil } })) {
            Button("好") {}
        } message: { Text(measureResult ?? "") }
        .sheet(isPresented: $showLayers) { LayerListView(model: model, onZoom: {}) }
        .sheet(isPresented: $showStakeoutPicker) { StakeoutPickerView(model: model) { showStakeout = true } }
        .fullScreenCover(isPresented: $showStakeout) { StakeoutView(model: model) }
        .fullScreenCover(isPresented: $showLidar) { ArLidarView(model: model) }
        .sheet(isPresented: Binding(get: { recorder.stage != .idle }, set: { if !$0 { recorder.cancel() } })) {
            RecordSheet(recorder: recorder, settings: settings, stonex: session.stonex)
        }
        .overlay(alignment: .top) { NoticeBanner(recorder: recorder) }
        .modifier(TiltTransitionAlert(controller: session.stonex) { recorder.notice = $0 })
        .sheet(isPresented: $showReceiver) {
            NavigationStack {
                Group {
                    if let c = session.stonex { StonexReceiverView(controller: c, settings: settings) } else { Text("未連接 Wi-Fi 接收機") }
                }
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showReceiver = false } } }
            }
        }
        .onChange(of: model.repository.points) { _, _ in model.syncSurveyPointsToMap() }
        .onChange(of: model.cadLayers.layers) { _, _ in model.syncSurveyPointsToMap() }
        .onChange(of: keepAwake) { _, on in ScreenAwake.hold("recording", on) }
        .onChange(of: model.layers.revision) { _, _ in model.syncLayersToMap() }
        .onChange(of: model.stakeout.target) { _, _ in model.syncStakeoutToMap() }
        .background(GnssMapSync(session: session, map: map))
    }

    /// 畫面中心十字與座標:繪圖時隱藏,頂點取的是點擊位置,不是十字。
    private var showCenter: Bool { model.settings.showMapCenter && !model.drawing.isActive }

    /// 收集定位或連續紀錄進行中時不讓螢幕自動鎖定(鎖屏會讓 App 進入背景,NTRIP 連線與定位收集中斷)。
    private var keepAwake: Bool { model.recorder.stage == .collecting || model.recorder.continuousActive }

    private func finishDrawing() {
        guard let mode = model.drawing.mode, model.drawing.canFinish else { return }
        if mode.isMeasurement {
            measureResult = model.drawing.measurementResult()
            model.endDrawing()
            return
        }
        switch mode {
        case .drawPoint: drawnKind = .point
        case .drawLine: drawnKind = .line
        case .drawPolygon: drawnKind = .polygon
        default: break
        }
    }

    private func recenter() {
        if model.session.isConnected, model.session.fix != nil {
            model.map.pendingGnssRecenter = true
        } else {
            model.map.requestLocation()
        }
    }
}

private struct MapButtonLabel: View {
    let systemName: String

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 18, weight: .semibold))
            .frame(width: 44, height: 44)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// 把定位轉給地圖。獨立成小 View:在 ContentView 的 body 裡讀 `session.fix`,整個地圖頁(選單、十幾個 sheet)
/// 會跟著每筆定位重算。
private struct GnssMapSync: View {
    let session: GnssSession
    let map: MapController

    var body: some View {
        Color.clear
            .onChange(of: session.fix) { _, fix in
                map.gnssPosition = session.isConnected ? fix?.position : nil
                map.gnssQuality = fix?.fixQuality
            }
            .onChange(of: session.linkState) { _, _ in
                if !session.isConnected { map.gnssPosition = nil }
            }
    }
}

/// 畫面中心十字(對應底部的中心座標)。
private struct CenterCrosshair: View {
    var body: some View {
        ZStack {
            Rectangle().frame(width: 22, height: 1.5)
            Rectangle().frame(width: 1.5, height: 22)
        }
        .foregroundStyle(Brand.orange)
        .shadow(color: .black.opacity(0.6), radius: 0.5)
        .accessibilityHidden(true)
    }
}

/// 畫面中心(十字)座標:與頂部的目前位置用同一個項目座標系統與控制點校正,另附經緯度與縮放層級。
/// 自己讀 `map.center`:平移時每一幀都會更新,只重繪這一小塊。
private struct CenterReadout: View {
    let map: MapController
    let coordinates: CoordinateService
    let transform: LocalizationTransform?

    var body: some View {
        let center = map.center
        let (n, e) = SurveyCoordinateText.pair(center, coordinates, transform: transform)
        VStack(spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "plus.viewfinder").font(.caption2.weight(.bold)).foregroundStyle(Brand.orange)
                Text("E \(e)   N \(n)")
                    .font(.system(.footnote, design: .monospaced).weight(.semibold))
            }
            Text(String(format: "%.6f°E  %.6f°N  ·  Z%.1f", center.lonDeg, center.latDeg, map.zoomLevel))
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(localized: "畫面中心 E \(e) N \(n)"))
    }
}

/// 底部記錄列:測量清單入口 + 記錄按鈕(連續紀錄進行中變成紅色「停止」)。
private struct RecordBar: View {
    let recorder: RecordingCoordinator
    let session: GnssSession
    let count: Int
    var onList: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onList) {
                HStack(spacing: 6) {
                    Image(systemName: "list.bullet")
                    Text("\(count)").monospacedDigit()
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14).frame(height: 48)
                .background(.regularMaterial, in: Capsule())
            }
            .accessibilityLabel("測量清單,\(count) 點")

            Button { recorder.recordButtonTapped() } label: {
                HStack(spacing: 8) {
                    Image(systemName: recorder.continuousActive ? "stop.fill" : "mappin.and.ellipse")
                    Text(recorder.continuousActive ? "停止連續(\(recorder.continuousSavedCount))" : "記錄點")
                }
                .font(.headline)
                .foregroundStyle(.white)
                .padding(.horizontal, 24).frame(height: 48)
                .background(recorder.continuousActive ? Color.red : Color.accentColor, in: Capsule())
            }
            .disabled(!recorder.continuousActive && !(session.isConnected && session.fix != nil))
            .opacity(!recorder.continuousActive && !(session.isConnected && session.fix != nil) ? 0.45 : 1)
        }
    }
}

/// 短暫提示(記錄結果等),數秒後自動消失。
private struct NoticeBanner: View {
    let recorder: RecordingCoordinator

    var body: some View {
        if let text = recorder.notice {
            Text(text)
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.thinMaterial, in: Capsule())
                .padding(.top, 60)
                .transition(.move(edge: .top).combined(with: .opacity))
                .task(id: text) {
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    recorder.notice = nil
                }
        }
    }
}

/// 主畫面放樣狀態列:目標名稱、距離與方位角;點擊開啟導引畫面,長按可清除目標。
private struct StakeoutChip: View {
    let target: StakeoutTarget
    let session: GnssSession
    var onOpen: () -> Void
    var onClear: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 8) {
                Image(systemName: "flag.checkered")
                Text(text).font(.footnote.weight(.semibold)).monospacedDigit()
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(role: .destructive, action: onClear) { Label("清除放樣目標", systemImage: "xmark.circle") }
        }
    }

    private var text: String {
        var parts = [String(localized: "放樣:\(target.name)")]
        if let p = target.progressText { parts.append(p) }
        if let fix = session.fix {
            let r = StakeOutCalculator.calculate(current: fix.position, target: target.current)
            parts.append(String(format: "%.1f m", r.distanceM))
            parts.append(String(format: "%.0f°", r.bearingDeg))
        } else {
            parts.append("--")
        }
        return parts.joined(separator: " · ")
    }
}

/// `.sheet(item:)` 需要 Identifiable。
private struct DrawnSheetItem: Identifiable {
    let kind: DrawnFeature.Kind
    var id: String { "\(kind)" }
}
