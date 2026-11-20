import CoordSys
import Rtcm
import SwiftUI
import UniformTypeIdentifiers

/// 座標系統設定的表單區塊(新建精靈第 2 頁、項目座標系統頁共用):來源(使用者設定 / 接受廣播)、
/// 預設系統或自訂投影、匯入 Cube-a SP。
struct CoordinateSettingsSections: View {
    @Binding var settings: ProjectCoordinateSettings
    @State private var showImporter = false
    @State private var importError: String?

    private static let customTag = "custom"

    var body: some View {
        Section {
            Picker("來源", selection: $settings.source) {
                Text("使用者設定").tag(ProjectCoordinateSettings.Source.manual)
                Text("接受廣播").tag(ProjectCoordinateSettings.Source.broadcast)
            }
            .pickerStyle(.segmented)
        } header: {
            Text("座標系統來源")
        } footer: {
            Text(settings.source == .broadcast
                 ? "使用 NTRIP 收到的 RTCM 1021–1027 參考系統。還沒收到時先用下面的系統並提示;參數變動時已存的點不重算。"
                 : "測量清單、匯出、放樣與座標顯示都使用這個座標系統。")
        }

        Section {
            Picker("座標系統", selection: presetBinding) {
                ForEach(CoordinateSystem.presets, id: \.presetID) { Text($0.name).tag($0.presetID ?? "") }
                Text("自訂").tag(Self.customTag)
            }
            if !settings.manual.isGeographic {
                NavigationLink {
                    CustomProjectionEditor(system: $settings.manual)
                } label: {
                    LabeledContent("投影參數", value: summary(settings.manual))
                }
            }
            Button { showImporter = true } label: { Label("匯入 Cube-a 座標系統檔(.SP)", systemImage: "square.and.arrow.down") }
            if let importError { Text(importError).font(.footnote).foregroundStyle(.red) }
        } header: {
            Text(settings.source == .broadcast ? "未收到廣播時使用" : "座標系統")
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.item]) { importSp($0) }
    }

    private var presetBinding: Binding<String> {
        Binding(get: { settings.manual.presetID ?? Self.customTag }, set: { id in
            if let preset = CoordinateSystem.preset(id: id) { settings.manual = preset }
            else if settings.manual.presetID != nil { settings.manual.presetID = nil; settings.manual.name = String(localized: "自訂") }
        })
    }

    private func summary(_ cs: CoordinateSystem) -> String {
        guard let tm = cs.transverseMercator else { return "" }
        var text = String(format: "TM %g° · k %.6g", tm.centralMeridianDeg, tm.scaleFactor)
        if cs.shift != nil { text += String(localized: " · 平移") }
        return text
    }

    private func importSp(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            var cs = try CubeSpFile(data: Data(contentsOf: url)).coordinateSystem()
            if cs.name.isEmpty { cs.name = url.deletingPathExtension().lastPathComponent }
            settings.manual = cs
            importError = nil
        } catch {
            importError = error.localizedDescription
        }
    }
}

/// 自訂投影參數:橢球、TM(中央經線、原點緯度、尺度比、加常數)、平移。
struct CustomProjectionEditor: View {
    @Binding var system: CoordinateSystem

    var body: some View {
        Form {
            Section {
                TextField("名稱", text: edited(\.name))
            }
            Section("橢球") {
                Picker("橢球", selection: Binding(get: { Ellipsoid.presets.contains(system.ellipsoid) ? system.ellipsoid.name : "" },
                                                set: { name in if let e = Ellipsoid.presets.first(where: { $0.name == name }) { update { $0.ellipsoid = e } } })) {
                    ForEach(Ellipsoid.presets, id: \.name) { Text($0.name).tag($0.name) }
                    Text("自訂").tag("")
                }
                number("長半軸 a(m)", edited(\.ellipsoid.a), digits: 3)
                number("扁率倒數 1/f", edited(\.ellipsoid.invF), digits: 9)
            }
            Section("橫麥卡托投影(TM)") {
                number("中央經線(°)", tm(\.centralMeridianDeg), digits: 9)
                number("原點緯度(°)", tm(\.latitudeOfOriginDeg), digits: 9)
                number("尺度比", tm(\.scaleFactor), digits: 10)
                number("東加常數(m)", tm(\.falseEasting), digits: 3)
                number("北加常數(m)", tm(\.falseNorthing), digits: 3)
            }
            Section {
                Toggle("平移", isOn: Binding(get: { system.shift != nil },
                                             set: { on in update { $0.shift = on ? GridShift(dN: 0, dE: 0, dH: 0) : nil } }))
                if system.shift != nil {
                    number("ΔN(m)", shift(\.dN), digits: 4)
                    number("ΔE(m)", shift(\.dE), digits: 4)
                    number("ΔH(m)", shift(\.dH), digits: 4)
                }
            } header: {
                Text("平面平移")
            } footer: {
                Text("在投影座標上加固定量(對應 Cube-a 的平移參數)。")
            }
            if system.planar != nil {
                Section { Text("此系統含 TWD67 四參數轉換,會一併保留。").font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("投影參數")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// 改了任何參數就不再是預設系統。
    private func update(_ change: (inout CoordinateSystem) -> Void) {
        var cs = system
        change(&cs)
        if cs != system, cs.presetID != nil {
            cs.presetID = nil
            if cs.name == system.name { cs.name = String(localized: "\(system.name)(自訂)") }
        }
        system = cs
    }

    private func edited<T>(_ path: WritableKeyPath<CoordinateSystem, T>) -> Binding<T> {
        Binding(get: { system[keyPath: path] }, set: { v in update { $0[keyPath: path] = v } })
    }

    private func tm(_ path: WritableKeyPath<TransverseMercator, Double>) -> Binding<Double> {
        Binding(get: { system.transverseMercator?[keyPath: path] ?? 0 }, set: { v in
            update { cs in
                guard var t = cs.transverseMercator else { return }
                t[keyPath: path] = v
                cs.projection = .transverseMercator(t)
            }
        })
    }

    private func shift(_ path: WritableKeyPath<GridShift, Double>) -> Binding<Double> {
        Binding(get: { system.shift?[keyPath: path] ?? 0 }, set: { v in update { $0.shift?[keyPath: path] = v } })
    }

    private func number(_ title: LocalizedStringKey, _ value: Binding<Double>, digits: Int) -> some View {
        LabeledContent(title) {
            TextField("0", value: value, format: .number.precision(.fractionLength(0...digits)).grouping(.never))
                .keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing).monospacedDigit()
        }
    }
}

/// 目前項目的座標系統頁:設定 + 廣播狀態。從系統設定、項目屬性進入。
struct ProjectCoordinateView: View {
    let model: AppModel
    @State private var settings: ProjectCoordinateSettings
    @State private var exportItem: URL?
    @State private var error: String?

    init(model: AppModel) {
        self.model = model
        _settings = State(initialValue: model.projects.current.coordinates)
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("目前使用", value: model.coordinates.displayName)
                if model.coordinates.mode == .waitingForBroadcast {
                    Label("尚未收到 RTCM 廣播座標系統", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                if model.activeTransform != nil {
                    Label("控制點校正啟用中(疊在這個座標系統之上)", systemImage: "slider.horizontal.3").font(.footnote)
                }
            }
            if settings.source == .broadcast { BroadcastStatusSection(session: model.session, coordinates: model.coordinates) }
            CoordinateSettingsSections(settings: $settings)
            if !settings.manual.isGeographic, settings.manual.planar == nil {
                Section {
                    Button { exportSp() } label: { Label("匯出成 Cube-a 座標系統檔(.SP)", systemImage: "square.and.arrow.up") }
                    if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                }
            }
        }
        .navigationTitle("座標系統")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: settings) { _, new in
            var info = model.projects.current
            info.coordinates = new
            try? model.projects.update(info)
        }
        .sheet(isPresented: Binding(get: { exportItem != nil }, set: { if !$0 { exportItem = nil } })) {
            ShareSheet(items: [exportItem as Any])
        }
    }

    private func exportSp() {
        do {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(model.projects.current.name).SP")
            try CubeSpFile(settings.manual).data().write(to: url)
            exportItem = url
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// 廣播座標系統狀態:收到哪些訊息、名稱、最後收到時間;「詳細」才列參數(比照 Cube-a)。
struct BroadcastStatusSection: View {
    let session: GnssSession
    let coordinates: CoordinateService

    var body: some View {
        Section("RTCM 廣播") {
            let counts = session.rtcmMessageCounts
            if let b = session.rtcmState {
                LabeledContent("參考系統", value: b.helmert.sourceName.isEmpty ? b.systemName : "\(b.helmert.sourceName) → \(b.systemName)")
                LabeledContent("參數代碼", value: b.fingerprint)
                if let at = session.rtcmStateReceivedAt {
                    LabeledContent("最後收到", value: at.formatted(date: .omitted, time: .standard))
                }
                if let fix = session.fix, !b.gridCovers(fix.position) {
                    Label("目前位置超出 1023 殘差網格範圍,修正量為外插", systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.orange)
                }
            } else {
                Text(session.ntripState == .receiving ? "NTRIP 已連線,但此掛載點尚未廣播座標參數" : "NTRIP 未連線")
                    .foregroundStyle(.secondary)
            }
            messageRow("1021 七參數", counts[1021])
            messageRow("1023 殘差網格", counts[1023])
            messageRow("1025 投影參數", counts[1025])
            if coordinates.mode == .broadcastDatumOnly {
                Text("沒有 1025 投影參數:套用廣播的基準修正,投影用使用者設定的系統。").font(.footnote).foregroundStyle(.secondary)
            }
            if let b = session.rtcmState {
                NavigationLink("詳細") { BroadcastDetailView(state: b) }
            }
        }
    }

    private func messageRow(_ title: LocalizedStringKey, _ count: Int?) -> some View {
        LabeledContent(title) {
            Image(systemName: count != nil ? "checkmark.circle.fill" : "circle").foregroundStyle(count != nil ? .green : .secondary)
        }
    }
}

/// 廣播參考系統的參數(唯讀)。
struct BroadcastDetailView: View {
    let state: RtcmTransformState

    var body: some View {
        let h = state.helmert
        Form {
            Section("座標系統") {
                LabeledContent("來源", value: h.sourceName.isEmpty ? "—" : h.sourceName)
                LabeledContent("目標", value: h.targetName.isEmpty ? "—" : h.targetName)
            }
            if let e = h.targetEllipsoid {
                Section("目標橢球") {
                    LabeledContent("長半軸 a", value: String(format: "%.3f m", e.a))
                    LabeledContent("扁率倒數 1/f", value: String(format: "%.9f", e.a / (e.a - e.b)))
                }
            }
            Section("投影(1025)") {
                if let p = state.projection {
                    LabeledContent("類型", value: p.isTransverseMercator ? String(localized: "橫麥卡托(TM)") : String(localized: "代碼 \(p.projectionType)(未支援)"))
                    LabeledContent("中央經線", value: String(format: "%.9f°", p.longitudeOfOriginDeg))
                    LabeledContent("原點緯度", value: String(format: "%.9f°", p.latitudeOfOriginDeg))
                    LabeledContent("尺度比", value: String(format: "%.10f", p.scaleFactor))
                    LabeledContent("東加常數", value: String(format: "%.3f m", p.falseEasting))
                    LabeledContent("北加常數", value: String(format: "%.3f m", p.falseNorthing))
                } else {
                    Text("未收到").foregroundStyle(.secondary)
                }
            }
            Section("七參數(1021)") {
                LabeledContent("ΔX / ΔY / ΔZ", value: String(format: "%.3f / %.3f / %.3f m", h.dXm, h.dYm, h.dZm))
                LabeledContent("旋轉 X / Y / Z", value: String(format: "%.5f / %.5f / %.5f″", h.rXRad * 180 / .pi * 3600,
                                                                 h.rYRad * 180 / .pi * 3600, h.rZRad * 180 / .pi * 3600))
                LabeledContent("尺度", value: String(format: "%.5f ppm", h.scalePpm))
            }
            Section("殘差網格(1023)") {
                Text(state.grid == nil ? "未收到" : "已收到").foregroundStyle(.secondary)
            }
        }
        .font(.callout.monospacedDigit())
        .navigationTitle("廣播參考系統")
        .navigationBarTitleDisplayMode(.inline)
    }
}
