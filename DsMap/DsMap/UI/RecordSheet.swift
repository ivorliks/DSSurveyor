import SwiftUI

/// 記錄測量點對話框:同一個 sheet 依狀態切換三個畫面(選模式 → 收集中 → 填中繼資料)。
struct RecordSheet: View {
    @Bindable var recorder: RecordingCoordinator
    @Bindable var settings: AppSettings
    /// Wi-Fi Stonex 接收機:顯示傾斜狀態。
    var stonex: StonexController?
    @State private var showCamera = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Group {
                switch recorder.stage {
                case .choosingMode: modePage
                case .collecting: collectingPage
                case .metadata: metadataPage
                case .idle: Color.clear
                }
            }
            .navigationTitle("記錄測量點")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { recorder.cancel() } }
            }
        }
        .presentationDetents([.large])
        .interactiveDismissDisabled(recorder.stage == .collecting)
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { image in
                PhotoStore.delete(recorder.photoPath)
                recorder.photoPath = try? PhotoStore.save(image)
            }
            .ignoresSafeArea()
        }
        .alert("無法存檔", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好") {}
        } message: { Text(errorMessage ?? "") }
    }

    // MARK: 選模式

    private var modePage: some View {
        Form {
            Section {
                ForEach(RecordMode.allCases) { mode in
                    Button { recorder.mode = mode } label: {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(mode.title).foregroundStyle(.primary)
                                Text(mode.detail).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if recorder.mode == mode { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }
                    }
                }
            }

            Section("記錄參數") {
                Stepper("平均筆數:\(settings.sampleCount)", value: $settings.sampleCount, in: 1...30)
                Stepper(String(format: String(localized: "平均差門檻:%.3f m"), settings.toleranceM), value: $settings.toleranceM, in: 0.005...1, step: 0.005)
                Stepper("占位時間:\(settings.multiDurationSec) 秒", value: $settings.multiDurationSec, in: 2...300)
            }

            Section {
                Button {
                    recorder.next()
                } label: {
                    Text(recorder.mode == .continuous ? "下一步" : "開始收集").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    // MARK: 收集中

    private var collectingPage: some View {
        VStack(spacing: 20) {
            Spacer()
            ProgressView().controlSize(.large)
            Text(recorder.statusText).font(.headline).multilineTextAlignment(.center)
            if let stonex, stonex.tiltCompensating {
                Text("傾斜量測中:桿尖保持不動").font(.subheadline).foregroundStyle(.secondary)
            } else {
                Text("請保持儀器穩定").font(.subheadline).foregroundStyle(.secondary)
            }
            if let stonex { TiltBadge(controller: stonex) }
            Spacer()
        }
        .padding()
    }

    // MARK: 中繼資料

    private var metadataPage: some View {
        Form {
            if !recorder.fixInfoText.isEmpty {
                Section { Text(recorder.fixInfoText).font(.footnote.monospacedDigit()) }
            }
            if let stonex, stonex.tiltState != nil, recorder.mode == .continuous {
                Section { TiltBadge(controller: stonex) }.listRowBackground(Color.clear)
            }

            Section {
                TextField(recorder.mode == .continuous ? "點名前綴" : (recorder.mode == .singleMulti ? "點名前綴(後接 -序號)" : "點名"), text: $recorder.name)
                    .autocorrectionDisabled()
                HStack {
                    TextField("代碼", text: $recorder.code).autocorrectionDisabled()
                    Menu {
                        ForEach(recorder.suggestedCodes, id: \.self) { code in
                            Button(code) { recorder.code = code }
                        }
                    } label: {
                        Image(systemName: "chevron.up.chevron.down").foregroundStyle(.secondary)
                    }
                }
                TextField("備註", text: $recorder.memo)
                HStack {
                    Text("儀器高(m)")
                    Spacer()
                    TextField("0.0", text: $recorder.instrumentHeightText)
                        .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(maxWidth: 100)
                }
                if let warning = recorder.tiltAntennaWarning {
                    Text(warning).font(.footnote).foregroundStyle(.orange)
                    if let apply = recorder.applyReceiverAntennaHeight, let h = Double(recorder.instrumentHeightText) {
                        Button(String(format: String(localized: "把接收機天線高設為 %.3f m"), h)) { apply(h) }
                    }
                }
                if recorder.mode == .continuous {
                    HStack {
                        Text("間隔秒數")
                        Spacer()
                        TextField("5", text: $recorder.intervalText)
                            .keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(maxWidth: 100)
                    }
                }
            }

            if recorder.mode != .continuous {
                Section {
                    if let path = recorder.photoPath, let url = PhotoStore.url(for: path), let image = UIImage(contentsOfFile: url.path) {
                        Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 180).clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    Button {
                        showCamera = true
                    } label: {
                        Label(recorder.photoPath == nil ? "拍照" : "重拍", systemImage: "camera")
                    }
                    .disabled(!CameraPicker.isAvailable)
                } footer: {
                    if !CameraPicker.isAvailable { Text("此裝置沒有相機。") }
                }
            }

            Section {
                Button {
                    errorMessage = recorder.confirm()
                } label: {
                    Text(recorder.mode == .continuous ? "開始" : "確定").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }
}
