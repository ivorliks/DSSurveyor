import Survey
import SwiftUI

extension CadLineType {
    var label: String {
        switch self {
        case .solid: String(localized: "實線")
        case .dashed: String(localized: "虛線")
        case .dotted: String(localized: "點線")
        }
    }
}

extension SurveyCodeKind {
    var label: String {
        switch self {
        case .point: String(localized: "點")
        case .line: String(localized: "線")
        case .polygon: String(localized: "面")
        }
    }
}

/// 測量圖層與編碼庫(比照 Cube-a):圖層的顏色、線型、顯示、鎖定;編碼 → 點/線/面與圖層。
/// 圖層屬於目前項目;編碼庫跨項目共用。
struct CadLayersView: View {
    let model: AppModel

    @Environment(\.dismiss) private var dismiss
    @State private var library: [SurveyCodeDefinition] = []
    @State private var editingCode: SurveyCodeDefinition?
    @State private var addingLayer = false
    @State private var newLayerName = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(model.cadLayers.layers) { layer in
                        NavigationLink {
                            CadLayerEditView(model: model, layer: layer, usage: usage(of: layer.name))
                        } label: { layerRow(layer) }
                    }
                } header: {
                    Text("圖層(\(model.projects.current.name))")
                } footer: {
                    Text("記錄點時依編碼放進圖層;沒有編碼庫定義的點放「0」,LiDAR 點放「LIDAR」。隱藏的圖層在地圖上不顯示。")
                }

                Section {
                    if library.isEmpty {
                        Text("尚未定義編碼").foregroundStyle(.secondary)
                    }
                    ForEach(library) { d in
                        Button { editingCode = d } label: { codeRow(d) }.tint(.primary)
                    }
                    .onDelete { offsets in
                        offsets.map { library[$0].code }.forEach(model.codes.removeDefinition)
                        library = model.codes.library()
                    }
                } header: {
                    Text("編碼庫(所有項目共用)")
                } footer: {
                    Text("線、面編碼之後會用來自動連線:用同一個線編碼記錄的點依序接成一條線。")
                }
            }
            .navigationTitle("測量圖層與編碼")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button { newLayerName = ""; addingLayer = true } label: { Label("新增圖層", systemImage: "square.stack.3d.up") }
                        Button {
                            editingCode = SurveyCodeDefinition(code: "", layer: CadLayers.defaultName)
                        } label: { Label("新增編碼", systemImage: "tag") }
                    } label: { Image(systemName: "plus") }
                }
            }
            .alert("新增圖層", isPresented: $addingLayer) {
                TextField("圖層名稱", text: $newLayerName)
                Button("新增") { model.cadLayers.ensure(newLayerName) }
                Button("取消", role: .cancel) {}
            }
            .sheet(item: $editingCode) { d in
                SurveyCodeEditView(model: model, original: d) { library = model.codes.library() }
            }
            .onAppear { library = model.codes.library() }
        }
    }

    private func usage(of layer: String) -> (points: Int, features: Int) {
        let n = layer.lowercased()
        return (model.repository.points.filter { $0.layerName.lowercased() == n }.count,
                model.features.features.filter { $0.layer.lowercased() == n }.count)
    }

    private func layerRow(_ layer: CadLayer) -> some View {
        let u = usage(of: layer.name)
        return HStack(spacing: 10) {
            Circle().fill(Color(UIColor(argb: layer.colorARGB))).frame(width: 14, height: 14)
                .overlay(Circle().stroke(.secondary.opacity(0.5), lineWidth: 0.5))
            VStack(alignment: .leading, spacing: 2) {
                Text(layer.name)
                Text("\(u.points) 點 · \(u.features) 圖徵 · \(layer.lineType.label)").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if layer.locked { Image(systemName: "lock.fill").foregroundStyle(.secondary) }
            if !layer.visible { Image(systemName: "eye.slash").foregroundStyle(.secondary) }
        }
    }

    private func codeRow(_ d: SurveyCodeDefinition) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(d.code)
                if !d.description.isEmpty { Text(d.description).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Text("\(d.kind.label) · \(d.layer)").font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct CadLayerEditView: View {
    let model: AppModel
    @State var layer: CadLayer
    let usage: (points: Int, features: Int)
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section {
                LabeledContent("名稱", value: layer.name)
                ColorPicker("顏色", selection: Binding(
                    get: { Color(UIColor(argb: layer.colorARGB)) },
                    set: { layer.colorARGB = UIColor($0).argb; save() }), supportsOpacity: false)
                Picker("線型", selection: Binding(get: { layer.lineType }, set: { layer.lineType = $0; save() })) {
                    ForEach(CadLineType.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Toggle("顯示", isOn: Binding(get: { layer.visible }, set: { layer.visible = $0; save() }))
                Toggle("鎖定", isOn: Binding(get: { layer.locked }, set: { layer.locked = $0; save() }))
            } footer: {
                Text("鎖定的圖層不能新增或修改圖徵。")
            }
            if layer.name != CadLayers.defaultName {
                Section {
                    Button("刪除圖層", role: .destructive) {
                        model.cadLayers.remove(layer.id)
                        dismiss()
                    }
                    .disabled(usage.points + usage.features > 0)
                } footer: {
                    if usage.points + usage.features > 0 { Text("圖層裡還有 \(usage.points) 點、\(usage.features) 個圖徵,不能刪除。") }
                }
            }
        }
        .navigationTitle(layer.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func save() { model.cadLayers.update(layer) }
}

struct SurveyCodeEditView: View {
    let model: AppModel
    let original: SurveyCodeDefinition
    var onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var kind = SurveyCodeKind.point
    @State private var layer = CadLayers.defaultName
    @State private var description = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("編碼", text: $code).autocorrectionDisabled().textInputAutocapitalization(.characters)
                    Picker("種類", selection: $kind) {
                        ForEach(SurveyCodeKind.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    TextField("說明", text: $description)
                }
                Section {
                    TextField("圖層", text: $layer).autocorrectionDisabled()
                    ForEach(model.cadLayers.layers) { l in
                        Button { layer = l.name } label: {
                            HStack {
                                Circle().fill(Color(UIColor(argb: l.colorARGB))).frame(width: 10, height: 10)
                                Text(l.name)
                                Spacer()
                                if l.name.caseInsensitiveCompare(layer) == .orderedSame { Image(systemName: "checkmark") }
                            }
                        }
                        .tint(.primary)
                    }
                } header: {
                    Text("圖層")
                } footer: {
                    Text("輸入新名稱會在項目裡自動建立圖層。")
                }
            }
            .navigationTitle(original.code.isEmpty ? "新增編碼" : "編輯編碼")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("儲存") {
                        if !original.code.isEmpty, original.code.caseInsensitiveCompare(code.trimmingCharacters(in: .whitespaces)) != .orderedSame {
                            model.codes.removeDefinition(original.code)
                        }
                        let name = model.cadLayers.ensure(layer)
                        model.codes.setDefinition(SurveyCodeDefinition(code: code, kind: kind, layer: name, description: description))
                        onSaved()
                        dismiss()
                    }
                    .disabled(code.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                code = original.code
                kind = original.kind
                layer = original.layer
                description = original.description
            }
        }
    }
}
