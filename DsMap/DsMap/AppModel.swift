import Foundation
import GisIO
import MapModel
import CoordSys
import Observation
import Survey

/// App 全域狀態,於 `DsMapApp` 建立**一次**。
/// (先前在 `ContentView.body` 內延遲建立工作階段,body 重算時會建出多個 `GnssSession`,
/// 各自重連同一台儀器、並可能以同一組帳密重複登入 NTRIP。)
@MainActor
@Observable
final class AppModel {
    let settings: AppSettings
    let projects: ProjectStore
    let session: GnssSession
    let coordinates: CoordinateService
    let repository: SurveyRepository
    let codes: SurveyCodeStore
    let recorder: RecordingCoordinator
    let map: MapController
    let stakeout: StakeoutStore
    let layers: LayerRepository
    let importer: LayerImporter
    let localization: LocalizationStore
    let drawing: DrawingSession
    let cadLayers: CadLayerStore
    let features: FeatureStore

    init() {
        let settings = AppSettings()
        let projects = ProjectStore(settings: settings)
        let session = GnssSession(settings: settings)
        let repository = SurveyRepository(fileURL: projects.fileURL(ProjectStore.surveyFile))
        let codes = SurveyCodeStore()
        self.settings = settings
        self.projects = projects
        let coordinates = CoordinateService(projects: projects, session: session)
        self.coordinates = coordinates
        self.session = session
        self.repository = repository
        self.codes = codes
        self.recorder = RecordingCoordinator(session: session, settings: settings, repository: repository, codes: codes)
        self.map = MapController()
        self.stakeout = StakeoutStore()
        let layers = LayerRepository(stateURL: projects.fileURL(ProjectStore.layersFile))
        self.layers = layers
        let importer = LayerImporter(repository: layers)
        importer.projectSystem = { coordinates.system }
        self.importer = importer
        self.localization = LocalizationStore(fileURL: projects.fileURL(ProjectStore.localizationFile))
        self.drawing = DrawingSession()
        self.cadLayers = CadLayerStore(fileURL: projects.fileURL(ProjectStore.cadLayersFile))
        self.features = FeatureStore(fileURL: projects.fileURL(ProjectStore.featuresFile))
        // 新點的圖層:編碼庫的圖層 → LiDAR 點放 LIDAR → 預設圖層;用到的圖層自動加進項目的圖層表。
        repository.layerResolver = { [weak self] p in
            MainActor.assumeIsolated {
                guard let self else { return CadLayers.defaultName }
                let name = CadLayers.layer(forCode: p.code, library: self.codes.library(), isLidar: p.lidar != nil)
                return self.cadLayers.ensure(name)
            }
        }

        // 底圖:還原上次選擇;離線檔已不存在時退回線上電子地圖
        if let saved = BaseSource(storageKey: settings.baseMapKey) {
            if case .offline(let f) = saved, !OfflineMaps.list().contains(f) { map.baseSource = .nlsc(.emap) } else { map.baseSource = saved }
        }
        map.initialView = settings.lastMapView
        map.onViewSettled = { [weak settings] c, zoom in settings?.lastMapView = (c.latDeg, c.lonDeg, zoom) }
        map.onStakeoutPoint = { [weak self] id in self?.setStakeout(pointID: id) }
        map.onMapTap = { [weak self] c in self?.drawing.add(c); self?.syncDrawingToMap() }
        syncStakeoutToMap()
        map.followGnss = settings.followPosition
        syncSurveyPointsToMap()
        session.reconnectLastInstrument()

        // 舊版的全域座標系統轉成目前項目的設定(其他項目在 project.json 裡已有自己的值)
        if !settings.coordinatesMigrated {
            var info = projects.current
            info.coordinates = ProjectCoordinateSettings(legacy: settings.legacyCoordSystem)
            try? projects.update(info)
            settings.coordinatesMigrated = true
        }
        recorder.phaseCenterOffset = { [weak self] in self?.session.phaseCenterOffsetM }
        recorder.tiltAntennaMismatch = { [weak self] h in
            guard let stonex = self?.session.stonex, stonex.tiltCompensating else { return nil }
            return stonex.antennaHeightMismatchM(userHeightM: h)
        }
        recorder.applyReceiverAntennaHeight = { [weak self] h in self?.session.stonex?.applyAntennaHeight(verticalM: h) }
        recorder.tiltBlockReason = { [weak self] in self?.session.stonex?.tiltBlockReason() }
        recorder.coordinateSystemName = { [weak self] in self?.coordinates.displayName ?? "" }
        recorder.gridSnapshot = { [weak self] ll in
            guard let self else { return nil }
            if !self.coordinates.broadcastCovers(ll) {
                self.recorder.notice = String(localized: "目前位置超出廣播殘差網格範圍,修正量為外插;請等待依新位置更新的參數")
            }
            return self.coordinates.snapshot(ll, transform: self.activeTransform)
        }
        observeCoordinateMode()
        // 在 App 裡改了目前項目的名稱 → 資料夾跟著改名,各資料庫改用新路徑(內容不變)。
        projects.onWillMoveCurrentDirectory = { [weak self] in
            self?.repository.flush()
            self?.localization.flush()
            self?.layers.flush()
            self?.cadLayers.flush()
            self?.features.flush()
        }
        projects.onCurrentDirectoryMoved = { [weak self] in
            guard let self else { return }
            self.repository.load(from: self.projects.fileURL(ProjectStore.surveyFile))
            self.localization.load(from: self.projects.fileURL(ProjectStore.localizationFile))
            self.layers.retarget(stateURL: self.projects.fileURL(ProjectStore.layersFile))
            self.cadLayers.load(from: self.projects.fileURL(ProjectStore.cadLayersFile))
            self.features.load(from: self.projects.fileURL(ProjectStore.featuresFile))
            self.reportQuarantinedFiles()
        }

        Task { [weak self] in
            await self?.layers.restore()
            self?.migrateDrawing()
            self?.syncLayersToMap()
            self?.reportQuarantinedFiles()
            #if DEBUG
            await self?.debugImportIfRequested()
            self?.debugDrawIfRequested()
            self?.debugSeedIfRequested()
            if ProcessInfo.processInfo.environment["DSMAP_DEBUG_DEMO"] != nil { self?.session.connect(.demo) }
            #endif
        }
    }

    /// 啟用中的控制點校正轉換;未啟用或控制點不足為 nil。測量清單顯示與 CSV 匯出以此為準。
    var activeTransform: LocalizationTransform? {
        settings.useLocalization ? localization.transform(base: coordinates.base) : nil
    }

    // MARK: - 項目

    /// 不能切換項目的原因(記錄中、繪圖中、圖層載入中);可以切換為 nil。
    var projectSwitchBlocker: String? {
        if recorder.stage != .idle { return String(localized: "正在記錄測量點,請先完成或取消。") }
        if recorder.continuousActive { return String(localized: "連續紀錄進行中,請先停止。") }
        if drawing.isActive { return String(localized: "正在繪圖,請先結束繪圖。") }
        if layers.isLoading { return String(localized: "圖層載入中,請稍候。") }
        return nil
    }

    /// 打開另一個項目:先把目前項目的座標系統與校正開關寫回,再載入新項目的測量點、控制點與圖層。
    func openProject(_ id: UUID) async {
        guard id != projects.current.id, projectSwitchBlocker == nil,
              let next = projects.projects.first(where: { $0.id == id })?.info else { return }
        saveCurrentProjectSettings()
        projects.setCurrent(id)
        settings.useLocalization = next.useLocalization
        repository.load(from: projects.fileURL(ProjectStore.surveyFile))
        localization.load(from: projects.fileURL(ProjectStore.localizationFile))
        cadLayers.load(from: projects.fileURL(ProjectStore.cadLayersFile))
        features.load(from: projects.fileURL(ProjectStore.featuresFile))
        stakeout.clear()
        syncStakeoutToMap()
        syncSurveyPointsToMap()
        await layers.switchTo(stateURL: projects.fileURL(ProjectStore.layersFile))
        migrateDrawing()
        syncLayersToMap()
        projects.refresh()
        reportQuarantinedFiles()
        dlog("PROJECT", "已打開 \(next.name)")
    }

    /// 有資料檔讀不進來(已改名備份,見 `ProjectFileGuard`)時提醒使用者。
    private func reportQuarantinedFiles() {
        let names = ProjectFileGuard.takeQuarantined()
        guard !names.isEmpty else { return }
        recorder.notice = String(localized: "有資料檔無法讀取,已另存備份:\(names.joined(separator: "、"))")
    }

    /// 存檔失敗後的「重試」:目前項目的所有資料檔各重寫一次,結果由 `SaveHealth` 更新。
    func resaveAll() {
        projects.resaveCurrent()
        repository.resave()
        localization.resave()
        layers.resave()
        cadLayers.resave()
        features.resave()
    }

    /// 目前項目的校正開關平常存在 AppSettings,寫回 project.json。
    func saveCurrentProjectSettings() {
        var info = projects.current
        info.useLocalization = settings.useLocalization
        if info != projects.current { try? projects.update(info) }
    }

    // MARK: - 座標系統

    @ObservationIgnored private var lastCoordinateKey: String?

    /// 廣播座標系統套用、參數變動、中斷時提示使用者(規則 1、2)。
    private func observeCoordinateMode() {
        let key = withObservationTracking {
            "\(coordinates.mode)|\(coordinates.system)|\(coordinates.broadcastFingerprint ?? "")"
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeCoordinateMode() }
        }
        defer { lastCoordinateKey = key }
        guard let previous = lastCoordinateKey, previous != key, coordinates.settings.source == .broadcast else { return }
        let previousMode = previous.components(separatedBy: "|").first
        switch coordinates.mode {
        case .broadcast, .broadcastDatumOnly:
            recorder.notice = previousMode == "\(coordinates.mode)"
                ? String(localized: "廣播座標參數已更新(可能因位置改變),之後記錄的點使用新參數")
                : String(localized: "已套用 RTCM 廣播座標系統:\(coordinates.displayName)")
        case .waitingForBroadcast:
            recorder.notice = String(localized: "未收到廣播座標系統,暫用 \(coordinates.settings.manual.name)")
        case .manual:
            break
        }
    }

    // MARK: - 量測與繪圖

    func startDrawing(_ mode: DrawingSession.Mode) {
        drawing.start(mode)
        syncDrawingToMap()
    }

    func endDrawing() {
        drawing.cancel()
        syncDrawingToMap()
    }

    /// 把繪圖頂點與狀態交給地圖預覽。
    func syncDrawingToMap() {
        map.drawingActive = drawing.isActive
        map.drawingVertices = drawing.vertices
        map.drawingClosed = drawing.mode?.isClosedShape ?? false
    }

    /// 手繪完成後存成圖徵(預設圖層),重建手繪圖層疊圖,完成後結束繪圖。
    func saveDrawn(kind: DrawnFeature.Kind, name: String, memo: String) {
        let vertices = drawing.vertices
        endDrawing()
        guard !vertices.isEmpty else { return }
        let cadKind: SurveyCodeKind = switch kind {
        case .point: .point
        case .line: .line
        case .polygon: .polygon
        }
        let now = CadLayerStore.nowMillis()
        features.add(CadFeature(kind: cadKind, name: name, layer: cadLayers.ensure(CadLayers.defaultName),
                                vertices: (kind == .point ? Array(vertices.prefix(1)) : vertices).map { CadVertex(position: $0) },
                                memo: memo, createdAtMillis: now))
        Task { [weak self] in
            await self?.refreshDrawing()
            self?.recorder.notice = String(localized: "已存入手繪圖層:\(name)")
        }
    }

    /// 依圖徵檔重建手繪圖層疊圖。
    func refreshDrawing() async {
        await layers.refreshDrawing(features.features, points: Dictionary(repository.points.map { ($0.id, $0) }) { a, _ in a })
        syncLayersToMap()
    }

    /// 舊版項目的手繪圖徵只存在 KML:第一次打開時轉成圖徵檔。
    private func migrateDrawing() {
        features.migrate(fromDrawing: layers.drawingLayer)
    }

    /// 在圖層清單刪除手繪圖層:圖徵一併刪除(否則下次重建又長回來)。
    func removeOverlayLayer(_ id: UUID) {
        if layers.layers.first(where: { $0.id == id })?.sourceID == LayerRepository.drawingSourceID {
            features.remove(ids: Set(features.features.map(\.id)))
        }
        layers.remove(id)
        syncLayersToMap()
    }

    /// 移除整個匯入來源(圖層清單「移除此檔案」);手繪圖層一併清掉手繪圖形。
    func removeOverlaySource(_ sourceID: UUID) {
        if sourceID == LayerRepository.drawingSourceID {
            features.remove(ids: Set(features.features.map(\.id)))
        }
        layers.removeSource(sourceID)
        syncLayersToMap()
    }

    /// 測量點交給地圖:隱藏圖層的點不顯示。
    func syncSurveyPointsToMap() {
        let hidden = Set(cadLayers.layers.filter { !$0.visible }.map { $0.name.lowercased() })
        map.surveyPoints = hidden.isEmpty ? repository.points : repository.points.filter { !hidden.contains($0.layerName.lowercased()) }
        map.surveyCodes = codes.codes()
    }

    // MARK: - COGO 結果存檔

    /// 把 COGO 計算出的點存進測量清單。`asPrefix` 為 true 時名稱當前綴,存成「前綴-1、前綴-2…」。
    func addComputedPoints(_ positions: [LatLon], name: String, asPrefix: Bool, code: String, memo: String, groupId: String?) {
        let trimmedCode = code.trimmingCharacters(in: .whitespaces)
        if !trimmedCode.isEmpty { codes.remember(trimmedCode) }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let base = name.isEmpty ? repository.nextAutoName(prefix: "C") : name
        let points = positions.enumerated().map { i, position in
            SurveyPoint(name: asPrefix ? "\(base)-\(i + 1)" : base, position: position, timestampMillis: now,
                        code: trimmedCode, memo: memo, groupId: groupId)
        }
        repository.add(contentsOf: points)
        recorder.notice = points.count > 1 ? String(localized: "已存 \(points.count) 筆") : String(localized: "已存檔:\(points[0].name)")
    }

    // MARK: - 圖層與底圖

    /// 把「可見」圖層依疊圖順序交給地圖。
    func syncLayersToMap() {
        map.layerOverlays = layers.layers.filter { $0.layer.visible }.map {
            LayerOverlaySpec(id: $0.id, prepared: $0.prepared, colorARGB: $0.layer.defaultStyle.color,
                             lineWidth: CGFloat(max($0.layer.defaultStyle.sizePx, 1)))
        }
    }

    func zoomTo(_ bounds: LatLonBounds) { map.pendingBounds = bounds }

    func setBaseSource(_ source: BaseSource) {
        map.baseSource = source
        settings.baseMapKey = source.storageKey
        if case .offline(let file) = source, let c = OfflineMaps.info(file)?.center {
            map.pendingCenterZoom = (c.lon, c.lat, c.zoom)
        }
    }

    #if DEBUG
    /// 除錯用:`DSMAP_DEBUG_SEED=1` 加入幾個測量點與控制點(僅在清單為空時),讓截圖看到有資料的畫面。
    private func debugSeedIfRequested() {
        guard ProcessInfo.processInfo.environment["DSMAP_DEBUG_SEED"] != nil, repository.points.isEmpty else { return }
        let base = Twd97.fromWgs84(LatLon(lonDeg: 120.6591, latDeg: 24.2867))
        let specs: [(String, Double, Double, Int, String)] = [
            ("P1", 0, 0, 4, "界址點"), ("P2", 25, 8, 4, "界址點"), ("P3", 48, -12, 5, "電桿"),
            ("P4", 70, 30, 2, "地形點"), ("C1", 12, 45, 4, ""), ("C2", 33, 52, 1, "水溝"),
        ]
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        for (i, sp) in specs.enumerated() {
            let ll = Twd97.toWgs84(ProjectedPoint(x: base.x + sp.1, y: base.y + sp.2, z: 132 + Double(i) * 0.4))
            repository.add(SurveyPoint(name: sp.0, position: ll, timestampMillis: now - Int64(i) * 60_000, satelliteCount: 14,
                                       accuracyM: 0.8, antennaHeightM: 1.8, fixQuality: sp.3, code: sp.4,
                                       memo: i == 0 ? "東北角樁" : nil, sampleCount: sp.3 == 4 ? 3 : nil, deviationM: sp.3 == 4 ? 0.009 : nil))
        }
        for (i, (dx, dy)) in [(0.0, 0.0), (80.0, 5.0), (30.0, 70.0)].enumerated() {
            let m = Twd97.toWgs84(ProjectedPoint(x: base.x + dx, y: base.y + dy))
            localization.add(ControlPointPair(label: "K\(i + 1)", measured: m,
                                              known: ProjectedPoint(x: base.x + dx + 1000 + (i == 2 ? 0.06 : 0), y: base.y + dy + 2000)))
        }
        syncSurveyPointsToMap()
        if let p3 = repository.points.first(where: { $0.name == "P3" }) {
            setStakeout(point: p3)
        }
    }

    /// 除錯用:`DSMAP_DEBUG_DRAW=ruler|area|line|polygon` 預先放入頂點並移到臺中測試區,`DSMAP_DEBUG_LOCATE=1` 放一個地標,
    /// 方便在模擬器(無法點擊)截圖檢查預覽與標記的繪製。
    private func debugDrawIfRequested() {
        let env = ProcessInfo.processInfo.environment
        let center = LatLon(lonDeg: 120.6591, latDeg: 24.2867)
        if let m = env["DSMAP_DEBUG_DRAW"] {
            let mode: DrawingSession.Mode = ["ruler": .ruler, "area": .area, "line": .drawLine, "polygon": .drawPolygon][m] ?? .ruler
            startDrawing(mode)
            for (dx, dy) in [(-60.0, -40.0), (50.0, -55.0), (70.0, 30.0), (-20.0, 60.0)] {
                let b = Twd97.fromWgs84(center)
                drawing.add(Twd97.toWgs84(ProjectedPoint(x: b.x + dx, y: b.y + dy)))
            }
            syncDrawingToMap()
            map.pendingCenterZoom = (center.lonDeg, center.latDeg, 18)
        }
        if env["DSMAP_DEBUG_LOCATE"] != nil {
            map.locateMarker = center
            if env["DSMAP_DEBUG_DRAW"] == nil { map.pendingCenterZoom = (center.lonDeg, center.latDeg, 17) }
        }
    }

    /// 除錯用:以環境變數 `DSMAP_DEBUG_IMPORT`(檔案/資料夾路徑)在啟動時匯入圖資,並可用
    /// `DSMAP_DEBUG_ZOOM` 指定縮放層級,方便在模擬器截圖檢查繪製結果。
    private func debugImportIfRequested() async {
        guard let path = ProcessInfo.processInfo.environment["DSMAP_DEBUG_IMPORT"] else { return }
        var report = await importer.importItems([URL(fileURLWithPath: path)])
        // `DSMAP_DEBUG_CRS=TWD97`:需要指定座標系統的檔案直接以該座標系統重試(例如 DXF)。
        if let crs = ProcessInfo.processInfo.environment["DSMAP_DEBUG_CRS"].flatMap(ShapefileCrs.init(rawValue:)) {
            for c in report.needsCrs {
                let r = await importer.retry(c, crs: crs)
                report.imported += r.imported; report.failed += r.failed; report.bounds = r.bounds ?? report.bounds
            }
        }
        dlog("DEBUG", "匯入 \(report.imported) 失敗 \(report.failed) 需座標系 \(report.needsCrs.count)")
        syncLayersToMap()
        guard let b = report.bounds else { return }
        if let z = ProcessInfo.processInfo.environment["DSMAP_DEBUG_ZOOM"].flatMap(Int.init) {
            map.pendingCenterZoom = ((b.minLon + b.maxLon) / 2, (b.minLat + b.maxLat) / 2, z)
        } else {
            zoomTo(b)
        }
    }
    #endif

    /// 目前定位的天線相位中心到地面點的垂直距離:儀器高 + 相位中心偏移(放樣挖填用)。
    var groundOffsetM: Double { settings.defaultInstrumentHeightM + (session.phaseCenterOffsetM ?? 0) }

    /// 把測量點設為單點放樣目標。
    func setStakeout(point: SurveyPoint) {
        // 測量點存的是天線相位中心高程,扣掉當時儀器高與相位中心偏移才是地面設計高。
        stakeout.setPoint(name: point.name, at: point.position, pointID: point.id,
                          designHeightM: point.groundPosition.altM)
        syncStakeoutToMap()
        recorder.notice = String(localized: "已設定放樣目標:\(point.name)")
    }

    /// 點庫中相鄰的測量點(依清單順序);目前目標不是點庫的點時為 nil。放樣記錄點本身不列入。
    func stakeoutNeighbor(_ delta: Int) -> SurveyPoint? {
        guard let id = stakeout.target?.pointID else { return nil }
        let candidates = repository.points.filter { $0.stakeout == nil }
        guard let i = candidates.firstIndex(where: { $0.id == id }) else { return nil }
        let j = i + delta
        return candidates.indices.contains(j) ? candidates[j] : nil
    }

    /// 記錄 LiDAR 打點:`ground` 是打到的點(WGS84 + 正高),不扣儀器高。回傳點名。
    @discardableResult
    func recordLidarPoint(ground: LatLon, measurement m: LidarMeasurement, code: String) -> String {
        let snapshot = recorder.gridSnapshot(ground)
        var memo = String(format: String(localized: "LiDAR 打點:射程 %.2f m,估計誤差 %.3f m"), m.rangeM, m.sigmaM)
        if let w = m.walkedM, w >= ArLidarController.showWalkM {
            memo += String(format: String(localized: ",離對齊站 %.1f m"), w)
        }
        // LiDAR 點的精度看 `lidar.sigmaM`,這裡只記當時的 HDOP 與大地起伏(高程基準跟著接收機)
        let q = session.fix.map { RecordingCoordinator.quality($0, builtIn: session.target == .builtIn) }
        let point = SurveyPoint(
            name: repository.nextAutoName(prefix: "L"), position: ground,
            timestampMillis: Int64(Date().timeIntervalSince1970 * 1000),
            satelliteCount: session.fix?.satelliteCount ?? 0, hdop: q?.hdop, geoidSeparationM: q?.geoidSeparationM, antennaHeightM: 0,
            fixQuality: session.fix?.fixQuality ?? 0, code: code, memo: memo,
            rtcmCorrection: session.correction(for: ground),
            grid: snapshot?.grid, gridSystem: snapshot?.system, lidar: m)
        repository.add(point)
        return point.name
    }

    /// 以目前定位記錄放樣點(含相對設計點的偏差),回傳記錄結果文字;無法記錄時回傳原因。
    @discardableResult
    func recordStakeout() -> String {
        guard let target = stakeout.target else { return String(localized: "沒有放樣目標") }
        guard session.isConnected, let fix = session.fix else { return String(localized: "尚無定位,無法記錄") }
        if settings.requireRtkFixed, fix.fixQuality != 4 {
            return String(localized: "目前為\(FixQuality.label(fix.fixQuality)),已設定只接受 RTK 固定解")
        }
        if let reason = session.stonex?.tiltBlockReason() { return reason }
        let pole = settings.defaultInstrumentHeightM
        let pco = session.phaseCenterOffsetM
        let d = StakeOutCalculator.deviation(measured: fix.position, poleHeightM: pole + (pco ?? 0), target: target)
        var memo = String(format: String(localized: "放樣 %@:ΔN %+.3f ΔE %+.3f m"), d.targetName, d.northM, d.eastM)
        if let cf = d.cutFillM { memo += String(format: String(localized: " 挖填 %+.3f m"), cf) }
        // 跟一般測量點一樣,存記錄當下以項目座標系統算好的地面點平面座標
        let ground = LatLon(lonDeg: fix.position.lonDeg, latDeg: fix.position.latDeg, altM: fix.position.altM - pole - (pco ?? 0))
        let snapshot = recorder.gridSnapshot(ground)
        let q = RecordingCoordinator.quality(fix, builtIn: session.target == .builtIn)
        let point = SurveyPoint(
            name: repository.nextAutoName(prefix: "S"), position: fix.position,
            timestampMillis: fix.timestampMillis > 0 ? fix.timestampMillis : Int64(Date().timeIntervalSince1970 * 1000),
            satelliteCount: fix.satelliteCount, accuracyM: q.accuracyM, hdop: q.hdop, geoidSeparationM: q.geoidSeparationM,
            antennaHeightM: Float(pole),
            fixQuality: fix.fixQuality, code: String(localized: "放樣"), memo: memo,
            rtcmCorrection: session.correction(for: fix.position), stakeout: d,
            grid: snapshot?.grid, gridSystem: snapshot?.system,
            phaseCenterOffsetM: pco.map { Float($0) }, tiltDeg: fix.tiltDeg.map { Float($0) })
        repository.add(point)
        return String(localized: "已記錄 \(point.name)") + "  " + memo
    }

    func setStakeout(pointID: UUID) {
        guard let p = repository.points.first(where: { $0.id == pointID }) else { return }
        setStakeout(point: p)
    }

    func clearStakeout() {
        stakeout.clear()
        syncStakeoutToMap()
        recorder.notice = String(localized: "已清除放樣目標")
    }

    /// 放樣目標變動(設定/清除/前進後退)後,同步地圖上的目標標記與路線。
    func syncStakeoutToMap() {
        guard let t = stakeout.target else {
            map.stakeoutTarget = nil
            map.stakeoutRoute = []
            return
        }
        map.stakeoutTarget = t.current
        map.stakeoutRoute = t.hasMultipleVertices ? t.vertices : []
        map.stakeoutClosed = t.mode == .polygon
    }
}
