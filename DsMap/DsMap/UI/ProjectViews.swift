import GisIO
import SwiftUI

/// 項目管理:列出所有項目(依修改時間或名稱排序、可搜尋),選取後打開/屬性/刪除,或新建項目。
struct ProjectListView: View {
    let model: AppModel
    /// 打開或新建項目後呼叫;參數為 true 表示要接著前往控制點校正。
    var onOpened: (_ gotoLocalization: Bool) -> Void
    @Environment(\.dismiss) private var dismiss

    enum SortKey: String, CaseIterable { case date, name }
    @State private var sortKey: SortKey = .date
    @State private var ascending = false
    @State private var search = ""
    @State private var selection: UUID?
    @State private var showCreate = false
    @State private var editing: ProjectInfo?
    @State private var confirmDelete: ProjectSummary?
    @State private var errorMessage: String?
    @State private var opening = false

    private var store: ProjectStore { model.projects }

    private var rows: [ProjectSummary] {
        let q = search.trimmingCharacters(in: .whitespaces)
        let filtered = q.isEmpty ? store.projects : store.projects.filter { $0.info.name.localizedCaseInsensitiveContains(q) }
        let sorted = filtered.sorted {
            switch sortKey {
            case .date: $0.modifiedAt < $1.modifiedAt
            case .name: $0.info.name.localizedStandardCompare($1.info.name) == .orderedAscending
            }
        }
        return ascending ? sorted : sorted.reversed()
    }

    private var selected: ProjectSummary? { store.projects.first { $0.id == selection } }

    var body: some View {
        NavigationStack {
            List(selection: $selection) {
                ForEach(rows) { row($0).tag($0.id) }
            }
            .overlay {
                if rows.isEmpty { ContentUnavailableView.search(text: search) }
            }
            .searchable(text: $search, prompt: "搜尋項目名稱")
            .navigationTitle("項目")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("關閉") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { sortMenu }
                ToolbarItemGroup(placement: .bottomBar) { bottomBar }
            }
            .onAppear {
                store.refresh()
                selection = store.current.id
            }
            .sheet(isPresented: $showCreate) {
                NewProjectWizard(model: model) { info, gotoLocalization in
                    showCreate = false
                    open(info.id, gotoLocalization: gotoLocalization)
                }
            }
            .sheet(item: $editing) { ProjectPropertiesView(model: model, info: $0) }
            .confirmationDialog(confirmDelete.map { String(localized: "刪除項目「\($0.info.name)」?") } ?? "",
                                isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                                titleVisibility: .visible) {
                Button("刪除", role: .destructive) { if let p = confirmDelete { delete(p) } }
            } message: {
                Text("項目內的測量點、控制點、圖層與相片都會一併刪除,無法復原。")
            }
            .alert("無法完成", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("確定", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func row(_ p: ProjectSummary) -> some View {
        HStack(spacing: 12) {
            Image(systemName: p.id == store.current.id ? "folder.fill" : "folder")
                .font(.title2).foregroundStyle(Brand.orange)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(p.info.name).font(.headline)
                    if p.id == store.current.id {
                        Text("目前").font(.caption2.weight(.semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Brand.orange, in: Capsule())
                    }
                }
                Text("\(p.pointCount) 點").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(p.modifiedAt.formatted(date: .numeric, time: .shortened))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private var sortMenu: some View {
        Menu {
            Picker("排序", selection: $sortKey) {
                Text("日期").tag(SortKey.date)
                Text("名稱").tag(SortKey.name)
            }
            Picker("順序", selection: $ascending) {
                Text("遞減").tag(false)
                Text("遞增").tag(true)
            }
        } label: {
            Label("排序", systemImage: "arrow.up.arrow.down")
        }
    }

    @ViewBuilder
    private var bottomBar: some View {
        Button { showCreate = true } label: { Label("新建", systemImage: "plus") }
        Spacer()
        Button {
            if let s = selected { open(s.id, gotoLocalization: false) }
        } label: { Label("打開", systemImage: "folder.badge.gearshape") }
            .disabled(selected == nil || selected?.id == store.current.id || opening)
        Spacer()
        Button { editing = selected?.info } label: { Label("屬性", systemImage: "info.circle") }
            .disabled(selected == nil)
        Spacer()
        Button(role: .destructive) { confirmDelete = selected } label: { Label("刪除", systemImage: "trash") }
            .disabled(selected == nil || selected?.id == store.current.id)
    }

    private func open(_ id: UUID, gotoLocalization: Bool) {
        if id != store.current.id, let reason = model.projectSwitchBlocker {
            errorMessage = reason
            return
        }
        opening = true
        Task {
            await model.openProject(id)
            opening = false
            onOpened(gotoLocalization)
        }
    }

    private func delete(_ p: ProjectSummary) {
        do {
            try store.delete(p.id)
            if selection == p.id { selection = store.current.id }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// 新建項目精靈:第 1 頁基本資料、第 2 頁座標系統。建立後直接打開新項目。
struct NewProjectWizard: View {
    let model: AppModel
    var onCreated: (_ info: ProjectInfo, _ gotoLocalization: Bool) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var info: ProjectInfo
    @State private var page = 1
    @State private var gotoLocalization = false
    @State private var errorMessage: String?
    @State private var creating = false

    init(model: AppModel, onCreated: @escaping (ProjectInfo, Bool) -> Void) {
        self.model = model
        self.onCreated = onCreated
        // 座標系統沿用目前項目的設定。
        _info = State(initialValue: ProjectInfo(id: UUID(), name: model.projects.defaultName(), createdAt: Date(),
                                                coordinates: model.projects.current.coordinates))
    }

    var body: some View {
        NavigationStack {
            Form {
                if page == 1 {
                    ProjectBasicSection(info: $info)
                } else {
                    CoordinateSettingsSections(settings: $info.coordinates)
                    Section {
                        Toggle("建立後前往控制點校正", isOn: $gotoLocalization)
                    } footer: {
                        Text("要用現地(已知點)座標工作時,建立後直接到控制點校正量測已知點。")
                    }
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red)
                }
            }
            .navigationTitle("新建項目")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if page == 1 { Button("取消") { dismiss() } } else { Button("上一步") { page = 1 } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if page == 1 {
                        Button("下一步") { next() }
                    } else {
                        Button("建立") { create() }.disabled(creating)
                    }
                }
            }
            .interactiveDismissDisabled(page == 2)
        }
    }

    private func next() {
        let name = info.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty {
            errorMessage = ProjectError.emptyName.errorDescription
        } else if model.projects.projects.contains(where: { $0.info.name.caseInsensitiveCompare(name) == .orderedSame }) {
            errorMessage = ProjectError.duplicateName.errorDescription
        } else {
            errorMessage = nil
            page = 2
        }
    }

    private func create() {
        creating = true
        do {
            onCreated(try model.projects.create(info), gotoLocalization)
        } catch {
            errorMessage = error.localizedDescription
            creating = false
        }
    }
}

/// 項目屬性(名稱、人員、說明、座標系統)。
struct ProjectPropertiesView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var info: ProjectInfo
    @State private var errorMessage: String?

    init(model: AppModel, info: ProjectInfo) {
        self.model = model
        var info = info
        if info.id == model.projects.current.id {
            info.useLocalization = model.settings.useLocalization
        }
        _info = State(initialValue: info)
    }

    private var isCurrent: Bool { info.id == model.projects.current.id }

    var body: some View {
        NavigationStack {
            Form {
                ProjectBasicSection(info: $info)
                Section {
                    if isCurrent { LabeledContent("目前使用", value: model.coordinates.displayName) }
                    LabeledContent("控制點校正", value: info.useLocalization ? String(localized: "啟用") : String(localized: "未啟用"))
                }
                CoordinateSettingsSections(settings: $info.coordinates)
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red)
                }
            }
            .navigationTitle("項目屬性")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("確定") { save() } }
            }
        }
    }

    private func save() {
        do {
            try model.projects.update(info)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// 新建精靈第 1 頁與屬性頁共用的基本資料欄位。
private struct ProjectBasicSection: View {
    @Binding var info: ProjectInfo

    var body: some View {
        Section("基本資料") {
            LabeledContent("項目名稱") {
                TextField("項目名稱", text: $info.name)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            LabeledContent("操作人員") {
                TextField("操作人員", text: $info.operatorName).multilineTextAlignment(.trailing)
            }
            LabeledContent("儀器說明") {
                TextField("儀器說明", text: $info.instrument).multilineTextAlignment(.trailing)
            }
            VStack(alignment: .leading) {
                Text("工程說明")
                TextField("工程說明", text: $info.projectDescription, axis: .vertical).lineLimit(2...5)
                    .foregroundStyle(.secondary)
            }
            LabeledContent("建立時間", value: info.createdAt.formatted(date: .numeric, time: .standard))
        }
    }
}
