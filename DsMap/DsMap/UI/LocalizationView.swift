import CoordSys
import Survey
import SwiftUI

/// 控制點校正:管理「現場量測值 ↔ 已知局部座標」控制點,即時解算 2D 相似轉換(縮放+旋轉+平移),
/// 啟用後測量清單顯示與 CSV 匯出改用校正後座標。1 點為單點校正(只平移),2 點以上解相似轉換,建議 3 點以上才有殘差可檢查。
struct LocalizationView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var editor: Editor?
    @State private var confirmEnable = false

    private enum Editor: Identifiable {
        case add
        case edit(Int)
        var id: String {
            switch self {
            case .add: return "add"
            case .edit(let i): return "edit-\(i)"
            }
        }
    }

    var body: some View {
        @Bindable var settings = model.settings
        let store = model.localization
        let transform = store.transform(base: model.coordinates.base)

        NavigationStack {
            List {
                summarySection(transform: transform, enabled: settings.useLocalization)

                Section {
                    Toggle("啟用控制點校正", isOn: enableBinding(settings: settings, transform: transform))
                        .disabled(transform == nil && !settings.useLocalization)
                } footer: {
                    Text("啟用後,測量清單與匯出的 CSV 會使用校正後的局部座標,取代「座標系統」設定。原始量測值不會被改動。")
                }

                Section {
                    if store.pairs.isEmpty {
                        Text("尚無控制點。按右上角「＋」新增:輸入已知座標,並抓取目前定位或選一個已記錄的點當量測值。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(Array(store.pairs.enumerated()), id: \.offset) { index, pair in
                        Button { editor = .edit(index) } label: { row(pair, transform: transform) }
                            .foregroundStyle(.primary)
                    }
                    .onDelete { store.remove(atOffsets: $0); if store.transform(base: model.coordinates.base) == nil { settings.useLocalization = false } }
                } header: { Text("控制點(\(store.pairs.count))") }
            }
            .navigationTitle("控制點校正")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { Button { editor = .add } label: { Image(systemName: "plus") } }
            }
        }
        .confirmationDialog("校正結果看起來不正常", isPresented: $confirmEnable, titleVisibility: .visible) {
            Button("仍要啟用", role: .destructive) { model.settings.useLocalization = true }
            Button("取消", role: .cancel) {}
        } message: {
            Text(suspicionText(store.transform(base: model.coordinates.base)))
        }
        .sheet(item: $editor) { e in
            ControlPointEditor(model: model, editIndex: { if case .edit(let i) = e { return i } else { return nil } }())
        }
    }

    /// 開啟時若解算結果異常(縮放偏離或殘差過大),先跳確認,避免拿錯的已知座標把整批測量座標轉歪。
    private func enableBinding(settings: AppSettings, transform: LocalizationTransform?) -> Binding<Bool> {
        Binding(
            get: { settings.useLocalization },
            set: { on in
                if on, let t = transform, t.isSuspicious { confirmEnable = true } else { settings.useLocalization = on }
            }
        )
    }

    private func suspicionText(_ t: LocalizationTransform?) -> String {
        guard let t else { return "" }
        var lines: [String] = []
        if t.hasScaleAnomaly { lines.append(String(format: String(localized: "縮放 %.6f 偏離 1 超過 0.1%%,已知座標與量測值可能不是同一批點。"), t.scale)) }
        if t.hasLargeResidual { lines.append(String(format: String(localized: "殘差 RMS %.3f m 超過 5 cm,可能有控制點量錯或已知座標輸入有誤。"), t.rmsErrorM)) }
        lines.append(String(localized: "啟用後,測量清單與匯出的座標都會被轉換。"))
        return lines.joined(separator: "\n")
    }

    // MARK: 摘要

    @ViewBuilder
    private func summarySection(transform: LocalizationTransform?, enabled: Bool) -> some View {
        Section("解算結果") {
            if let t = transform {
                LabeledContent("控制點數", value: "\(t.pointCount)")
                LabeledContent("縮放", value: String(format: "%.6f", t.scale))
                LabeledContent("旋轉", value: String(format: "%.4f°", t.rotationDeg))
                LabeledContent("殘差 RMS") {
                    Text(String(format: "%.3f m", t.rmsErrorM)).foregroundStyle(residualColor(t.rmsErrorM))
                }
                LabeledContent("狀態", value: enabled ? String(localized: "已啟用") : String(localized: "未啟用"))

                if t.isOnePoint {
                    warning(String(localized: "單點校正:只做平移,假設工地座標軸與 TWD97 平行、比例為 1。若工地座標有旋轉,請再加一個控制點。"))
                }
                if t.pointCount == 2 {
                    warning(String(localized: "目前只有 2 個控制點,剛好解出 4 個參數,沒有多餘觀測值可檢查誤差(殘差必為 0)。建議至少 3 點。"))
                }
                if t.hasScaleAnomaly {
                    warning(String(localized: "縮放偏離 1 超過 0.1%(正常現場校正應非常接近 1)。請檢查已知座標與量測值是否對應到同一個點。"))
                }
                if t.hasLargeResidual {
                    warning(String(localized: "殘差偏大(> 5 cm),可能有控制點量錯或已知座標輸入有誤,看下方各點殘差找出離群者。"))
                }
            } else {
                Text(model.localization.pairs.isEmpty ? "尚未加入控制點" : "控制點位置重合,無法解算")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.footnote).foregroundStyle(.orange)
    }

    private func row(_ pair: ControlPointPair, transform: LocalizationTransform?) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(pair.label).font(.body.weight(.semibold))
                Text(String(format: String(localized: "已知 X %.3f  Y %.3f"), pair.known.x, pair.known.y)).font(.caption.monospacedDigit())
                Text(String(format: String(localized: "量測 %.7f, %.7f"), pair.measured.lonDeg, pair.measured.latDeg))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer()
            if let t = transform {
                let r = LocalizationCalculator.residual(t, pair, base: model.coordinates.base)
                VStack(alignment: .trailing) {
                    Text("殘差").font(.caption2).foregroundStyle(.secondary)
                    Text(String(format: "%.3f m", r)).font(.footnote.monospacedDigit().weight(.semibold)).foregroundStyle(residualColor(r))
                }
            }
        }
    }

    private func residualColor(_ m: Double) -> Color {
        m < 0.03 ? .green : (m < 0.1 ? .orange : .red)
    }
}

/// 新增/編輯控制點:點名、已知座標,以及量測值(抓取目前定位,或選一個已記錄的點)。
private struct ControlPointEditor: View {
    let model: AppModel
    let editIndex: Int?
    @Environment(\.dismiss) private var dismiss

    @State private var label = ""
    @State private var knownX = ""
    @State private var knownY = ""
    @State private var measured: LatLon?
    @State private var measuredNote = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("點名") { TextField("K1", text: $label).autocorrectionDisabled() }

                Section {
                    field(String(localized: "已知 X(東)"), $knownX)
                    field(String(localized: "已知 Y(北)"), $knownY)
                } header: { Text("已知座標(工地/業主提供,公尺)") }

                Section {
                    if let m = measured {
                        Text(String(format: "%.7f, %.7f", m.lonDeg, m.latDeg)).font(.callout.monospacedDigit())
                        if !measuredNote.isEmpty { Text(measuredNote).font(.caption).foregroundStyle(.secondary) }
                    } else {
                        Text("尚未取得量測值").foregroundStyle(.secondary)
                    }
                    Button {
                        if let fix = model.session.fix, model.session.isConnected {
                            measured = fix.position
                            measuredNote = String(localized: "目前定位 · \(FixQuality.label(fix.fixQuality)) · HDOP \(String(format: "%.1f", fix.hdop))")
                        } else {
                            error = String(localized: "尚無定位,請先連接儀器")
                        }
                    } label: { Label("抓取目前定位", systemImage: "location.viewfinder") }

                    Menu {
                        if model.repository.points.isEmpty { Text("測量清單是空的") }
                        ForEach(model.repository.points.reversed().prefix(60)) { p in
                            Button("\(p.name)  ·  \(FixQuality.label(p.fixQuality))") {
                                measured = p.position
                                measuredNote = String(localized: "測量點 \(p.name)") + (p.sampleCount.map { String(localized: "(\($0) 筆平均)") } ?? "")
                            }
                        }
                    } label: { Label("選用已記錄的點", systemImage: "list.bullet") }
                } header: { Text("量測值(RTK)") } footer: {
                    Text("建議在控制點上用「單點紀錄」平均後再選用,比抓取瞬間定位更準。")
                }

                if let error { Section { Text(error).foregroundStyle(.red) } }
            }
            .navigationTitle(editIndex == nil ? "新增控制點" : "編輯控制點")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(editIndex == nil ? "新增" : "儲存") { save() } }
            }
            .onAppear(perform: load)
        }
    }

    private func field(_ title: String, _ text: Binding<String>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("0.000", text: text).keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing).frame(maxWidth: 160)
        }
    }

    private func load() {
        if let i = editIndex, model.localization.pairs.indices.contains(i) {
            let p = model.localization.pairs[i]
            label = p.label
            knownX = String(format: "%.3f", p.known.x)
            knownY = String(format: "%.3f", p.known.y)
            measured = p.measured
        } else {
            label = model.localization.nextLabel()
        }
    }

    private func save() {
        guard let x = Double(knownX.trimmingCharacters(in: .whitespaces)), let y = Double(knownY.trimmingCharacters(in: .whitespaces)) else {
            error = String(localized: "已知 X/Y 必須是數字")
            return
        }
        guard let measured else {
            error = String(localized: "請先取得量測值")
            return
        }
        let name = label.trimmingCharacters(in: .whitespaces).isEmpty ? model.localization.nextLabel() : label.trimmingCharacters(in: .whitespaces)
        let pair = ControlPointPair(label: name, measured: measured, known: ProjectedPoint(x: x, y: y))
        if let i = editIndex { model.localization.update(at: i, pair) } else { model.localization.add(pair) }
        dismiss()
    }
}
