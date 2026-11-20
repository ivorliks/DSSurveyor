import CoordSys
import Survey
import SwiftUI

/// COGO 計算:極坐標法、交會法、直線截點法、自由設站。已知點從測量清單或已匯入圖層的點選取,
/// 算出的新點存回測量清單。數學細節與公式來源見 core `Survey` 模組的四個 Calculator。
struct CogoView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var state = CogoState()
    @State private var mode: Mode = .radiation

    private enum Mode: String, CaseIterable, Identifiable {
        case radiation, intersection, line, freeStation
        var id: String { rawValue }
        var title: LocalizedStringKey {
            switch self {
            case .radiation: return "極坐標法"
            case .intersection: return "交會法"
            case .line: return "直線截點"
            case .freeStation: return "自由設站"
            }
        }
    }

    var body: some View {
        @Bindable var s = state
        NavigationStack {
            VStack(spacing: 0) {
                Picker("模式", selection: $mode) { ForEach(Mode.allCases) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented)
                    .padding([.horizontal, .top])

                Form {
                    switch mode {
                    case .radiation: radiationForm(s)
                    case .intersection: intersectionForm(s)
                    case .line: lineForm(s)
                    case .freeStation: freeStationForm(s)
                    }
                    if let error = state.error {
                        Section { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
                    }
                }
            }
            .navigationTitle("COGO 計算")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } } }
            .onChange(of: mode) { _, _ in state.error = nil }
        }
    }

    // MARK: 極坐標法

    @ViewBuilder
    private func radiationForm(_ s: CogoState) -> some View {
        @Bindable var s = s
        Section {
            PointPickButton(title: String(localized: "站點"), point: $s.radStation, model: model)
            PointPickButton(title: String(localized: "後視點"), point: $s.radBacksight, model: model)
            numberRow(String(localized: "觀測水平角"), String(localized: "度 或 度 分 秒"), $s.radAngle)
            numberRow(String(localized: "水平距(m)"), "0.000", $s.radDistance)
            Button("計算") { s.calculateRadiation(nextName: model.repository.nextAutoName(prefix: "C")) }
        } header: { Text("站點 + 後視點 + 角度 + 距離") } footer: {
            Text("水平角是從後視方向順時針轉到目標的夾角,順時針為正。")
        }

        if let r = s.radResult {
            resultSection(title: String(localized: "目標點"), positions: [r], memo: String(localized: "COGO極坐標法"), saveLabel: String(localized: "存檔")) { s.radResult = nil }
        }
    }

    // MARK: 交會法

    @ViewBuilder
    private func intersectionForm(_ s: CogoState) -> some View {
        @Bindable var s = s
        Section {
            Picker("方式", selection: $s.isecByDistance) {
                Text("距離-距離").tag(true)
                Text("角度-角度").tag(false)
            }
            .pickerStyle(.segmented)
            PointPickButton(title: String(localized: "點1"), point: $s.isecP1, model: model)
            PointPickButton(title: String(localized: "點2"), point: $s.isecP2, model: model)
            numberRow(s.isecByDistance ? String(localized: "點1 到目標距離(m)") : String(localized: "點1 觀測角"), s.isecByDistance ? "0.000" : String(localized: "度 或 度 分 秒"), $s.isecV1)
            numberRow(s.isecByDistance ? String(localized: "點2 到目標距離(m)") : String(localized: "點2 觀測角"), s.isecByDistance ? "0.000" : String(localized: "度 或 度 分 秒"), $s.isecV2)
            Button("計算") { s.calculateIntersection(nextName: model.repository.nextAutoName(prefix: "C")) }
        } header: { Text("兩已知點交會目標點") } footer: {
            Text(s.isecByDistance ? "距離交會會有兩個候選點,請依現場位置判斷取哪一個。" : "角度為相對兩已知點連線基線的觀測角。")
        }

        if !s.isecResults.isEmpty {
            resultSection(title: s.isecResults.count > 1 ? String(localized: "候選點") : String(localized: "目標點"), positions: s.isecResults,
                          memo: String(localized: "COGO交會法"), saveLabel: nil) { s.isecResults = [] }
        }
    }

    // MARK: 直線截點法

    @ViewBuilder
    private func lineForm(_ s: CogoState) -> some View {
        @Bindable var s = s
        Section {
            Picker("方式", selection: $s.lineByCount) {
                Text("等分 N 份").tag(true)
                Text("等距(公尺)").tag(false)
            }
            .pickerStyle(.segmented)
            PointPickButton(title: String(localized: "點1"), point: $s.lineP1, model: model)
            PointPickButton(title: String(localized: "點2"), point: $s.lineP2, model: model)
            numberRow(s.lineByCount ? String(localized: "份數") : String(localized: "間距(m)"), s.lineByCount ? String(localized: "例如 3") : "0.000", $s.lineValue)
            Button("計算") { s.calculateLine(nextName: model.repository.nextAutoName(prefix: "C")) }
        } header: { Text("在兩點連線上取中間點") }

        if !s.lineResults.isEmpty {
            resultSection(title: String(localized: "共 \(s.lineResults.count) 個點"), positions: s.lineResults, memo: String(localized: "COGO直線截點法"),
                          saveLabel: String(localized: "全部存檔"), namePrefixMode: true) { s.lineResults = [] }
        }
    }

    // MARK: 自由設站

    @ViewBuilder
    private func freeStationForm(_ s: CogoState) -> some View {
        @Bindable var s = s
        Section {
            PointPickButton(title: String(localized: "已知點"), point: $s.fsPending, model: model)
            numberRow(String(localized: "水平角讀數"), String(localized: "度 或 度 分 秒"), $s.fsHz)
            numberRow(String(localized: "垂直角(可留空)"), String(localized: "水平視線=0"), $s.fsVa)
            numberRow(String(localized: "斜距(m)"), "0.000", $s.fsDistance)
            Button("加入這筆觀測") { s.addFreeStationObservation() }
        } header: { Text("1. 對每個已知點加入觀測") } footer: {
            Text("水平角以儀器任意歸零起算即可,不需要對真北。至少 2 個已知點,越多越能檢查誤差。")
        }

        Section {
            if s.fsObservations.isEmpty { Text("尚未加入觀測").foregroundStyle(.secondary) }
            ForEach(s.fsObservations) { o in
                HStack {
                    Text(o.pointName).font(.body.weight(.semibold))
                    Spacer()
                    Text(String(format: "Hz %.4f°  D %.3f", o.value.horizontalAngleDeg, o.value.slopeDistanceM))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .onDelete { s.fsObservations.remove(atOffsets: $0); s.fsResult = nil }
            if !s.fsObservations.isEmpty { Button("復原最後一筆", role: .destructive) { s.undoFreeStationObservation() } }
            Button("2. 計算設站點") { s.calculateFreeStation(nextName: model.repository.nextAutoName(prefix: "S")) }
                .disabled(s.fsObservations.count < 2)
        } header: { Text("已加入 \(s.fsObservations.count) 筆觀測") }

        if let r = s.fsResult {
            Section("解算結果") {
                LabeledContent("方位角(儀器零方向)", value: String(format: "%.4f°", r.orientationDeg))
                LabeledContent("RMS 殘差") {
                    Text(String(format: "%.3f m", r.rmsErrorM))
                        .foregroundStyle(r.pointCount == 2 ? Color.secondary : (r.rmsErrorM < 0.03 ? .green : (r.rmsErrorM < 0.1 ? .orange : .red)))
                }
                LabeledContent("觀測數", value: "\(r.pointCount)")
                if r.pointCount == 2 { Text("僅 2 筆觀測沒有多餘觀測值,殘差必為 0,無法檢查誤差。").font(.footnote).foregroundStyle(.orange) }
            }
            resultSection(title: String(localized: "設站點"), positions: [r.stationPosition], memo: String(localized: "COGO自由設站"), saveLabel: String(localized: "存檔")) { s.fsResult = nil }
        }
    }

    // MARK: 共用元件

    private func numberRow(_ title: String, _ placeholder: String, _ text: Binding<String>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField(placeholder, text: text)
                .keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing).frame(maxWidth: 170)
        }
    }

    /// 結果顯示(經緯度 + 目前座標系統的 N/E)與存檔。`saveLabel` 為 nil 表示逐一存候選點。
    @ViewBuilder
    private func resultSection(title: String, positions: [LatLon], memo: String, saveLabel: String?,
                               namePrefixMode: Bool = false, onSaved: @escaping () -> Void) -> some View {
        @Bindable var s = state
        Section(title) {
            ForEach(Array(positions.enumerated()), id: \.offset) { i, p in
                let (n, e) = SurveyCoordinateText.pair(p, model.coordinates, transform: model.activeTransform)
                VStack(alignment: .leading, spacing: 2) {
                    if positions.count > 1 && !namePrefixMode { Text("候選 \(i == 0 ? "A" : "B")").font(.caption.weight(.semibold)) }
                    Text(String(format: "%.7f, %.7f", p.lonDeg, p.latDeg)).font(.callout.monospacedDigit())
                    Text("N \(n)   E \(e)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            TextField(namePrefixMode ? "名稱前綴(存成 前綴-1、前綴-2…)" : "名稱", text: $s.saveName).autocorrectionDisabled()
            TextField("代碼(可留空)", text: $s.saveCode).autocorrectionDisabled()

            if let saveLabel {
                Button(saveLabel) { save(positions, prefix: namePrefixMode, memo: memo); onSaved() }
            } else {
                ForEach(Array(positions.enumerated()), id: \.offset) { i, p in
                    Button("存候選點 \(i == 0 ? "A" : "B")") { save([p], prefix: false, memo: memo); onSaved() }
                }
            }
        }
    }

    private func save(_ positions: [LatLon], prefix: Bool, memo: String) {
        let name = state.saveName.trimmingCharacters(in: .whitespaces)
        let group = positions.count > 1 ? "COGO\(Int(Date().timeIntervalSince1970 * 1000))" : nil
        model.addComputedPoints(positions, name: name, asPrefix: prefix, code: state.saveCode, memo: memo, groupId: group)
        state.error = nil
    }
}

/// 已知點選取列:點擊開啟選取清單。
private struct PointPickButton: View {
    let title: String
    @Binding var point: KnownPoint?
    let model: AppModel
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: {
            HStack {
                Text(title).foregroundStyle(.primary)
                Spacer()
                Text(point?.name ?? String(localized: "選擇…")).foregroundStyle(point == nil ? .secondary : Color.accentColor)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .sheet(isPresented: $showing) {
            PointPickerSheet(model: model, title: title) { point = $0 }
        }
    }
}

/// 從測量清單與已匯入圖層的點圖徵挑一個已知點(可搜尋)。
private struct PointPickerSheet: View {
    let model: AppModel
    let title: String
    var onPick: (KnownPoint) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var candidates: [KnownPoint] = []
    @State private var query = ""

    /// 圖層點圖徵的上限(避免超大點圖層拖慢清單)。
    private static let maxLayerPoints = 5000

    var body: some View {
        NavigationStack {
            let shown = filtered
            List {
                if candidates.isEmpty {
                    ContentUnavailableView("沒有可選的點", systemImage: "mappin.slash",
                                           description: Text("請先記錄測量點,或匯入含點圖徵的圖層(例如地籍的控制點)。"))
                }
                ForEach(shown.prefix(300)) { p in
                    Button { onPick(p); dismiss() } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name)
                            Text("\(p.source) · \(String(format: "%.7f, %.7f", p.position.lonDeg, p.position.latDeg))")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(.primary)
                }
                if shown.count > 300 { Text("僅顯示前 300 筆,請用搜尋縮小範圍。").font(.footnote).foregroundStyle(.secondary) }
            }
            .searchable(text: $query, prompt: "搜尋點名或來源")
            .navigationTitle("選\(title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
        .onAppear(perform: load)
    }

    private var filtered: [KnownPoint] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return candidates }
        return candidates.filter { $0.name.localizedCaseInsensitiveContains(q) || $0.source.localizedCaseInsensitiveContains(q) }
    }

    private func load() {
        var list = model.repository.points.reversed().map { KnownPoint(name: $0.name, position: $0.position, source: String(localized: "測量點")) }
        var layerCount = 0
        for l in model.layers.layers where l.layer.visible {
            for (i, p) in l.layer.points.enumerated() where layerCount < Self.maxLayerPoints {
                list.append(KnownPoint(name: p.key ?? "\(l.layer.name)#\(i + 1)", position: p.locate, source: l.layer.name))
                layerCount += 1
            }
        }
        candidates = list
    }
}
