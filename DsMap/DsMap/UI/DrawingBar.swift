import SwiftUI

/// 量測/繪圖進行中的底部工具列:即時狀態、復原、加入目前定位、完成、取消。
struct DrawingBar: View {
    let drawing: DrawingSession
    let canAddFix: Bool
    var onAddFix: () -> Void
    var onFinish: () -> Void
    var onCancel: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "pencil.and.ruler")
                Text(drawing.mode?.label ?? "").font(.footnote.weight(.bold))
                Text(drawing.statusText).font(.footnote.monospacedDigit()).lineLimit(2)
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                Button { drawing.undo() } label: { Label("復原", systemImage: "arrow.uturn.backward") }
                    .disabled(drawing.vertices.isEmpty)
                if canAddFix {
                    Button(action: onAddFix) { Label("加入目前定位", systemImage: "location.fill") }
                }
                Spacer(minLength: 0)
                Button("取消", role: .cancel, action: onCancel)
                Button("完成", action: onFinish)
                    .buttonStyle(.borderedProminent)
                    .disabled(!drawing.canFinish)
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .font(.subheadline)
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 12)
    }
}

/// 手繪完成後輸入名稱與備註,存入手繪圖層。
struct DrawnFeatureSheet: View {
    let label: String
    let defaultName: String
    var onSave: (_ name: String, _ memo: String) -> Void
    var onCancel: () -> Void

    @State private var name = ""
    @State private var memo = ""

    var body: some View {
        NavigationStack {
            Form {
                Section { TextField("名稱", text: $name).autocorrectionDisabled() }
                Section("備註") { TextField("備註(可留空)", text: $memo, axis: .vertical).lineLimit(1...4) }
            }
            .navigationTitle(label)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: onCancel) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("存入手繪圖層") {
                        onSave(name.trimmingCharacters(in: .whitespaces).isEmpty ? defaultName : name.trimmingCharacters(in: .whitespaces),
                               memo.trimmingCharacters(in: .whitespaces))
                    }
                }
            }
            .onAppear { name = defaultName }
        }
        .presentationDetents([.medium])
    }
}
