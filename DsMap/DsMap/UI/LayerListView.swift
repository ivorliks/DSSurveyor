import GisIO
import MapModel
import SwiftUI
import UniformTypeIdentifiers

/// 圖層管理:匯入(檔案多選/資料夾/zip)、可見度、顏色、排序、縮放到圖層、移除,以及離線地圖(MBTiles)。
struct LayerListView: View {
    let model: AppModel
    var onZoom: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var showImporter = false
    @State private var importerTypes: [UTType] = [.item]
    @State private var importerAllowsMultiple = true
    @State private var summary: String?
    @State private var shareItems: [Any]?
    @State private var pendingCrs: [GisImportCandidate] = []
    @State private var offlineFiles: [String] = OfflineMaps.list()

    var body: some View {
        let repo = model.layers
        NavigationStack {
            List {
                if repo.layers.isEmpty && !repo.isLoading {
                    ContentUnavailableView("尚未匯入圖資", systemImage: "square.stack.3d.up.slash",
                                           description: Text("點右上角「＋」匯入 SHP、KML、MIF、地籍(PAR)或含這些檔案的資料夾/zip。"))
                        .listRowBackground(Color.clear)
                }

                ForEach(repo.sources.filter { s in repo.layers.contains { $0.sourceID == s.id } }) { source in
                    Section {
                        let group = repo.layers.filter { $0.sourceID == source.id }
                        ForEach(group) { layer in
                            row(layer)
                                .swipeActions(edge: .leading) {
                                    Button { export(layer) } label: { Label("匯出", systemImage: "square.and.arrow.up") }.tint(.blue)
                                }
                        }
                            .onMove { repo.move(inSource: source.id, from: $0, to: $1) }
                            .onDelete { offsets in offsets.map { group[$0].id }.forEach(model.removeOverlayLayer) }
                    } header: {
                        Text("\(source.id == LayerRepository.drawingSourceID ? String(localized: "手繪圖層") : source.name) · \(source.kind.label)")
                    }
                }

                if repo.isLoading {
                    HStack { ProgressView(); Text("載入中…").foregroundStyle(.secondary) }
                }

                offlineSection
            }
            .navigationTitle("圖層")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    HStack {
                        EditButton()
                        Menu {
                            Button { present(types: [.item], multiple: true) } label: { Label("匯入檔案(可多選)", systemImage: "doc.badge.plus") }
                            Button { present(types: [.folder], multiple: false) } label: { Label("匯入資料夾", systemImage: "folder.badge.plus") }
                        } label: { Image(systemName: "plus") }
                        .disabled(model.importer.isImporting)
                    }
                }
            }
            .overlay { if model.importer.isImporting { ProgressView("匯入中…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
        }
        .sheet(isPresented: Binding(get: { shareItems != nil }, set: { if !$0 { shareItems = nil } })) {
            ShareSheet(items: shareItems ?? [])
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: importerTypes, allowsMultipleSelection: importerAllowsMultiple) { result in
            guard case .success(let urls) = result else { return }
            Task { await runImport(urls) }
        }
        .alert("匯入結果", isPresented: Binding(get: { summary != nil }, set: { if !$0 { summary = nil } })) {
            Button("好") {}
        } message: { Text(summary ?? "") }
        .confirmationDialog(
            pendingCrs.first.map { "無法判斷「\($0.name)」的座標系統" } ?? "",
            isPresented: Binding(get: { !pendingCrs.isEmpty }, set: { if !$0 { pendingCrs.removeFirst() } }),
            titleVisibility: .visible
        ) {
            if pendingCrs.first?.kind == .dxf, !model.coordinates.isGeographic {
                Button("以項目座標系統(\(model.coordinates.system.name))匯入") { retryWithProjectSystem() }
            }
            ForEach(ShapefileCrs.allCases, id: \.self) { crs in
                Button("以 \(crs.rawValue) 匯入") { retry(with: crs) }
            }
            Button("略過", role: .cancel) {}
        } message: { Text("檔案沒有 .prj 座標系統資訊。台灣圖資多為 TWD97(2 度分帶)。") }
    }

    // MARK: 圖層列

    private func row(_ l: LoadedLayer) -> some View {
        let layer = l.layer
        let color = Binding<Color>(
            get: { Color(UIColor(argb: layer.defaultStyle.color)) },
            set: { model.layers.setColor(l.id, UIColor($0).argb); model.syncLayersToMap() }
        )
        return HStack(spacing: 10) {
            Button {
                model.layers.setVisible(l.id, !layer.visible)
                model.syncLayersToMap()
            } label: {
                Image(systemName: layer.visible ? "eye" : "eye.slash").frame(width: 28)
                    .foregroundStyle(layer.visible ? Color.accentColor : .secondary)
            }
            .buttonStyle(.plain)

            Button {
                if let b = model.layers.bounds(of: l.id) { model.zoomTo(b); onZoom(); dismiss() }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(layer.name).foregroundStyle(layer.visible ? .primary : .secondary).lineLimit(1)
                    Text(counts(layer)).font(.caption).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)

            Spacer()
            ColorPicker("圖層顏色", selection: color, supportsOpacity: false).labelsHidden()
        }
    }

    private func counts(_ l: Layer) -> String {
        [l.points.isEmpty ? nil : String(localized: "\(l.points.count) 點"), l.lines.isEmpty ? nil : String(localized: "\(l.lines.count) 線"),
         l.polygons.isEmpty ? nil : String(localized: "\(l.polygons.count) 面")].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: 離線地圖

    private var offlineSection: some View {
        Section {
            if offlineFiles.isEmpty {
                Text("尚無離線地圖。匯入 .mbtiles 檔案即可使用(僅支援點陣圖磚)。").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(offlineFiles, id: \.self) { file in
                Button {
                    model.setBaseSource(.offline(file)); onZoom(); dismiss()
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(OfflineMaps.info(file)?.name ?? file)
                            Text(file).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if model.map.baseSource == .offline(file) { Image(systemName: "checkmark").foregroundStyle(.tint) }
                    }
                }
                .foregroundStyle(.primary)
            }
            .onDelete { offsets in
                for i in offsets {
                    let f = offlineFiles[i]
                    if model.map.baseSource == .offline(f) { model.setBaseSource(.nlsc(.emap)) }
                    OfflineMaps.delete(f)
                }
                offlineFiles = OfflineMaps.list()
            }
        } header: { Text("離線地圖(MBTiles)") } footer: {
            Text("選用後底圖只顯示封裝檔內的圖磚,不會連線補圖。")
        }
    }

    // MARK: 匯出

    private func export(_ layer: LoadedLayer) {
        do {
            shareItems = [try LayerExporter.export(layer.layer)]
        } catch {
            summary = String(localized: "匯出失敗:\(error.localizedDescription)")
        }
    }

    // MARK: 匯入

    private func present(types: [UTType], multiple: Bool) {
        importerTypes = types
        importerAllowsMultiple = multiple
        showImporter = true
    }

    private func runImport(_ urls: [URL]) async {
        let report = await model.importer.importItems(urls)
        finish(report)
    }

    private func retryWithProjectSystem() {
        guard let c = pendingCrs.first else { return }
        pendingCrs.removeFirst()
        Task { finish(await model.importer.retryWithProjectSystem(c)) }
    }

    private func retry(with crs: ShapefileCrs) {
        guard let c = pendingCrs.first else { return }
        pendingCrs.removeFirst()
        Task {
            let report = await model.importer.retry(c, crs: crs)
            finish(report)
        }
    }

    private func finish(_ report: LayerImporter.Report) {
        model.syncLayersToMap()
        offlineFiles = OfflineMaps.list()
        pendingCrs.append(contentsOf: report.needsCrs)
        var lines: [String] = []
        if !report.imported.isEmpty { lines.append(String(localized: "已匯入:\n") + report.imported.map { "• \($0)" }.joined(separator: "\n")) }
        if !report.offlineMaps.isEmpty { lines.append(String(localized: "已加入離線地圖:\n") + report.offlineMaps.map { "• \($0)" }.joined(separator: "\n")) }
        if !report.failed.isEmpty { lines.append(String(localized: "失敗:\n") + report.failed.map { "• \($0)" }.joined(separator: "\n")) }
        if !lines.isEmpty { summary = lines.joined(separator: "\n\n") }
        if let b = report.bounds { model.zoomTo(b) }
    }
}
