import CoordSys
import MapModel
import Survey
import SwiftUI

/// 從已載入(可見)的圖層挑一個點、線或面設為放樣目標。線/面取第一個 part/ring,逐頂點放樣。
struct StakeoutPickerView: View {
    let model: AppModel
    var onSelected: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var candidates: [FeatureCandidate] = []
    @State private var query = ""
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            let shown = filtered
            List {
                if !loaded {
                    HStack { ProgressView(); Text("整理圖徵…").foregroundStyle(.secondary) }
                } else if candidates.isEmpty {
                    ContentUnavailableView("沒有可放樣的圖徵", systemImage: "scope",
                                           description: Text("目前可見的圖層裡沒有點、線或面。可先在圖層清單匯入圖資。"))
                } else {
                    ForEach(shown.prefix(500)) { c in
                        Button { choose(c) } label: {
                            HStack {
                                Image(systemName: icon(c.kind)).frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(c.label)
                                    Text("\(c.layerName) · \(c.vertices.count) 個頂點").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                    if shown.count > 500 { Text("僅顯示前 500 筆,請用搜尋縮小範圍。").font(.footnote).foregroundStyle(.secondary) }
                }
            }
            .searchable(text: $query, prompt: "搜尋名稱或圖層")
            .navigationTitle("選擇放樣目標")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
        .task { await load() }
    }

    private var filtered: [FeatureCandidate] {
        candidates.filter { FeatureIndex.matches($0, query: query) }
    }

    private func icon(_ k: FeatureCandidate.Kind) -> String {
        switch k {
        case .point: return "mappin"
        case .line: return "point.topleft.down.to.point.bottomright.curvepath"
        case .polygon: return "pentagon"
        }
    }

    private func choose(_ c: FeatureCandidate) {
        if c.kind == .point, let p = c.vertices.first {
            model.stakeout.setPoint(name: c.label, at: p)
        } else {
            model.stakeout.setRoute(name: c.label, vertices: c.vertices, mode: c.stakeoutMode)
        }
        model.syncStakeoutToMap()
        dismiss()
        onSelected()
    }

    private func load() async {
        let layers = model.layers.layers.filter { $0.layer.visible }.map(\.layer)
        let built = await Task.detached(priority: .userInitiated) { FeatureIndex.build(layers) }.value
        candidates = built
        loaded = true
    }
}
