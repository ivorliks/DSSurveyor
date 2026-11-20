import CoordSys
import SwiftUI

/// 資料查詢:在已載入的圖層裡依關鍵字(名稱、圖層名、任一屬性欄位)找圖徵,可定位、設為放樣目標或導航。
struct DataQueryView: View {
    let model: AppModel
    var onLocated: () -> Void
    var onStakeout: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var all: [FeatureCandidate] = []
    @State private var loaded = false
    @State private var layerFilter: String?   // nil = 所有圖層
    @State private var query = ""
    @State private var selected: FeatureCandidate?

    var body: some View {
        NavigationStack {
            let results = filtered
            List {
                if !loaded {
                    HStack { ProgressView(); Text("整理圖徵…").foregroundStyle(.secondary) }
                } else if all.isEmpty {
                    ContentUnavailableView("沒有可查詢的圖徵", systemImage: "magnifyingglass",
                                           description: Text("目前可見的圖層裡沒有點、線或面。請先在圖層清單匯入圖資,或用手繪工具建立。"))
                } else {
                    Section {
                        Picker("圖層", selection: $layerFilter) {
                            Text("所有圖層").tag(String?.none)
                            ForEach(layerNames, id: \.self) { Text($0).tag(String?.some($0)) }
                        }
                    } footer: {
                        Text(query.trimmingCharacters(in: .whitespaces).isEmpty ? "輸入關鍵字開始搜尋。" : "共 \(results.count) 筆符合「\(query)」")
                    }

                    if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                        ForEach(results.prefix(300)) { c in
                            Button { selected = c } label: {
                                HStack(alignment: .top) {
                                    Image(systemName: icon(c.kind)).frame(width: 24)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(c.label)
                                        Text(c.layerName).font(.caption).foregroundStyle(.secondary)
                                        if !c.attributeSummary.isEmpty {
                                            Text(c.attributeSummary).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                                        }
                                    }
                                }
                            }
                            .foregroundStyle(.primary)
                        }
                        if results.count > 300 { Text("僅顯示前 300 筆,請輸入更精確的關鍵字。").font(.footnote).foregroundStyle(.secondary) }
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "關鍵字(名稱或屬性)")
            .navigationTitle("資料查詢")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } } }
            .confirmationDialog(selected?.label ?? "", isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } }),
                                titleVisibility: .visible, presenting: selected) { c in
                Button("在地圖上定位") { model.zoomTo(c.locateBounds); dismiss(); onLocated() }
                Button("設為放樣目標") {
                    if c.kind == .point, let p = c.vertices.first { model.stakeout.setPoint(name: c.label, at: p) }
                    else { model.stakeout.setRoute(name: c.label, vertices: c.vertices, mode: c.stakeoutMode) }
                    model.syncStakeoutToMap()
                    dismiss(); onStakeout()
                }
                Button("導航(Apple 地圖)") { NavigationLauncher.open(to: c.naviTarget, name: c.label) }
                Button("取消", role: .cancel) {}
            } message: { c in Text("\(c.layerName) · \(c.vertices.count) 個頂點") }
        }
        .task { await load() }
    }

    private var layerNames: [String] { Array(Set(all.map(\.layerName))).sorted() }

    private var filtered: [FeatureCandidate] {
        all.filter { (layerFilter == nil || $0.layerName == layerFilter) && FeatureIndex.matches($0, query: query) }
    }

    private func icon(_ k: FeatureCandidate.Kind) -> String {
        switch k {
        case .point: return "mappin"
        case .line: return "point.topleft.down.to.point.bottomright.curvepath"
        case .polygon: return "pentagon"
        }
    }

    private func load() async {
        let layers = model.layers.layers.filter { $0.layer.visible }.map(\.layer)
        all = await Task.detached(priority: .userInitiated) { FeatureIndex.build(layers) }.value
        loaded = true
    }
}
