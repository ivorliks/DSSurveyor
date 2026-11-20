import Stonex
import SwiftUI

extension StonexController.Phase {
    var label: String {
        switch self {
        case .idle: String(localized: "未連線")
        case .handshaking: String(localized: "讀取中…")
        case .ready: String(localized: "已連線")
        case .noResponse: String(localized: "沒有回應")
        }
    }
}

/// Stonex 接收機的狀態與設定(Wi-Fi 連線時)。會改接收機設定的動作都要使用者確認。
struct StonexReceiverView: View {
    let controller: StonexController
    let settings: AppSettings
    @State private var elevationMask = 10
    @State private var sendAntenna = true
    @State private var confirmRover = false
    @State private var confirmTilt = false
    @State private var poleText = ""
    @State private var password = ""

    var body: some View {
        let info = controller.info
        List {
            Section {
                LabeledContent("狀態", value: controller.phase.label)
                if let v = controller.passwordVerified {
                    LabeledContent("Wi-Fi 密碼驗證", value: v ? String(localized: "通過") : String(localized: "失敗"))
                }
                LabeledContent("型號", value: [info.model, info.gnssBoard].compactMap { $0 }.removingDuplicates().joined(separator: " / ").nilIfEmpty ?? "--")
                LabeledContent("序號", value: info.serial ?? "--")
                LabeledContent("工作模式", value: info.sysMode ?? "--")
                LabeledContent("資料鏈", value: info.dataLink.map(Self.dataLinkLabel) ?? "--")
                LabeledContent("截止角", value: info.elevationMask.map { "\($0)°" } ?? "--")
                LabeledContent("天線高", value: info.antennaHeightM.map { String(format: "%.3f m", $0) } ?? "--")
                if let pco = controller.phaseCenterOffsetM {
                    LabeledContent("相位中心偏移", value: String(format: "%.4f m", pco))
                }
                if controller.forwardedRtcmCount > 0 {
                    LabeledContent("接收機轉送座標參數", value: "\(controller.forwardedRtcmCount)")
                }
                Button("重新讀取") { controller.refresh() }
                    .disabled(controller.busy || controller.phase == .idle)
            } header: {
                Text("接收機")
            } footer: {
                if controller.phase == .noResponse {
                    Text("接收機沒有回應指令。這台可能不是 Stonex 接收機,或不支援 Wi-Fi 指令。")
                }
            }

            Section {
                LabeledContent("狀態", value: Self.tiltLabel(controller.tiltState))
                if let hint = controller.tiltHint {
                    Text(hint).font(.footnote).foregroundStyle(.orange)
                }
                if let code = controller.tiltStatusCode {
                    LabeledContent("狀態碼", value: StonexController.describeStatus(code))
                }
                if let t = controller.poleTiltDeg { LabeledContent("目前傾角", value: "\(t)°") }
                if let m = info.sensorModel { LabeledContent("IMU", value: m) }
                HStack {
                    Text("桿高(m)")
                    Spacer()
                    TextField("2.000", text: $poleText)
                        .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(maxWidth: 100)
                }
                if poleHeight == nil {
                    Text("傾斜補償要用實際桿高(0.1–5 m),接收機靠它從天線推算桿尖。").font(.footnote).foregroundStyle(.orange)
                }
                Button("開啟傾斜補償") { confirmTilt = true }
                    .disabled(controller.busy || controller.phase != .ready || poleHeight == nil)
            } header: {
                Text("傾斜補償")
            } footer: {
                Text("會設定接收機 IMU 輸出與天線高。接收機在固定解下晃動、傾斜桿子就會自己完成初始化,狀態變成「補償中」後記點與放樣改用桿尖座標。")
            }

            Section {
                Stepper("截止角 \(elevationMask)°", value: $elevationMask, in: 0...30)
                Toggle("同時設定接收機天線高(\(String(format: "%.3f m", settings.defaultInstrumentHeightM)))", isOn: $sendAntenna)
                Button("設為移動站") { confirmRover = true }
                    .disabled(controller.busy || controller.phase != .ready)
                if controller.busy { ProgressView() }
            } header: {
                Text("移動站(差分由 App 的 NTRIP 提供)")
            } footer: {
                Text("會改接收機設定:工作模式、資料鏈、輸出語句、截止角。天線高給接收機做傾斜補償用,要和 App 的儀器高一致。傾斜補償中 App 直接用接收機算好的桿尖;沒補償時照常用天線位置扣儀器高。")
            }

            Section {
                SecureField("空白 = 使用出廠密碼", text: $password)
                    .textContentType(.password)
                    .onSubmit { settings.stonexTcpPassword = password }
                Button("儲存並重新連線驗證") {
                    settings.stonexTcpPassword = password
                    controller.handshake()
                }
                .disabled(controller.busy || controller.phase == .idle)
            } header: {
                Text("Wi-Fi 指令密碼")
            } footer: {
                Text("改設定的指令要先驗證密碼。沒改過密碼就留空白。密碼存在 iPhone 鑰匙圈。")
            }

            if !controller.log.isEmpty {
                Section("最近的指令") {
                    ForEach(controller.log) { e in
                        Text(e.text).font(.caption.monospaced()).foregroundStyle(e.isError ? .red : .primary)
                    }
                }
            }
        }
        .navigationTitle("接收機設定")
        .onChange(of: info.elevationMask) { _, v in if let m = v.flatMap(Int.init) { elevationMask = m } }
        .onAppear {
            if let m = info.elevationMask.flatMap(Int.init) { elevationMask = m }
            password = settings.stonexTcpPassword
            let h = settings.defaultInstrumentHeightM > 0 ? settings.defaultInstrumentHeightM : (info.antennaHeightM ?? 0)
            poleText = h > 0 ? String(format: "%.3f", h) : ""
        }
        #if DEBUG
        // 模擬器測試:`DSMAP_DEBUG_STONEX_ROVER=1` 握手完成後自動送「設為移動站」
        .task(id: controller.phase) {
            if ProcessInfo.processInfo.environment["DSMAP_DEBUG_STONEX_ROVER"] == "1", controller.phase == .ready, !controller.busy {
                controller.applyRover(antennaVerticalM: nil, elevationMaskDeg: 15)
            }
        }
        #endif
        .confirmationDialog("把接收機設為移動站?", isPresented: $confirmRover, titleVisibility: .visible) {
            Button("設定") {
                controller.applyRover(antennaVerticalM: sendAntenna ? settings.defaultInstrumentHeightM : nil, elevationMaskDeg: elevationMask)
            }
        } message: {
            Text("資料鏈改為手簿網絡(App 提供 NTRIP),截止角 \(elevationMask)°。")
        }
        .confirmationDialog("開啟傾斜補償?", isPresented: $confirmTilt, titleVisibility: .visible) {
            Button("開啟") {
                guard let h = poleHeight else { return }
                // App 的儀器高與接收機天線高要一致,一起改
                settings.defaultInstrumentHeightM = h
                controller.enableTilt(antennaVerticalM: h)
            }
        } message: {
            Text(String(format: String(localized: "IMU 輸出 5 Hz,接收機天線高與 App 的預設儀器高都設為 %.3f m。"), poleHeight ?? 0))
        }
    }

    /// 輸入的桿高;不合理(< 0.1 m 或 > 5 m)為 nil。
    private var poleHeight: Double? {
        Double(poleText.trimmingCharacters(in: .whitespaces)).flatMap { (0.1...5).contains($0) ? $0 : nil }
    }

    private static func tiltLabel(_ s: StonexGeins.TiltState?) -> String {
        switch s {
        case .compensating: String(localized: "補償中")
        case .bubbleOnly: String(localized: "只能當氣泡(桿子要立直)")
        case .unavailable: String(localized: "不可用")
        case nil: String(localized: "沒有 IMU 資料")
        }
    }

    private static func dataLinkLabel(_ v: String) -> String {
        switch v {
        case "BLUE": String(localized: "手簿網絡")
        case "NETWORK": String(localized: "內部網絡")
        case "UHF": String(localized: "內置電台")
        case "EXT": String(localized: "外接電台")
        case "NO_DATALINK": String(localized: "無")
        default: v
        }
    }
}

private extension Array where Element == String {
    func removingDuplicates() -> [String] { reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
