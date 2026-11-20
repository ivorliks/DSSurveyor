import SwiftUI
import Gnss

/// NTRIP 差分修正設定。密碼存 Keychain。所有欄位預設為空,需由使用者自行輸入。
/// 上方為已儲存的設定表,點一列即套用;目前欄位可另存成一列。
struct NtripSettingsView: View {
    let session: GnssSession
    @State private var portText = ""
    @State private var showPassword = false
    @State private var showSaveAlert = false
    @State private var profileName = ""

    var body: some View {
        @Bindable var settings = session.settings
        Form {
            profilesSection(settings)
            Section("Caster") {
                TextField("主機", text: $settings.ntripHost)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                TextField("埠號", text: $portText)
                    .keyboardType(.numberPad)
                    .onChange(of: portText) { _, new in if let p = Int(new) { settings.ntripPort = p } }
                TextField("掛載點", text: $settings.ntripMountpoint)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            Section("帳號") {
                TextField("使用者名稱", text: $settings.ntripUsername)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                HStack {
                    Group {
                        if showPassword {
                            TextField("密碼", text: $settings.ntripPassword)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                        } else {
                            SecureField("密碼", text: $settings.ntripPassword)
                        }
                    }
                    Button {
                        showPassword.toggle()
                    } label: {
                        Image(systemName: showPassword ? "eye.slash" : "eye")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .tint(.secondary)
                    .accessibilityLabel(showPassword ? Text("隱藏密碼") : Text("顯示密碼"))
                }
            }
            if !session.rtcmMessageCounts.isEmpty {
                rtcmSection(session.rtcmMessageCounts)
            }
            Section {
                Toggle("連上儀器後自動啟動", isOn: $settings.ntripAutoStart)
                LabeledContent("狀態", value: stateText)
                if session.ntripState == .receiving || session.ntripState == .connecting {
                    Button("停止", role: .destructive) { session.stopNtrip() }
                } else {
                    Button("啟動") { session.startNtrip() }
                        .disabled(!settings.isNtripConfigured)
                }
            } footer: {
                Text(footer)
            }
        }
        .navigationTitle("NTRIP")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { portText = String(settings.ntripPort) }
        .onChange(of: settings.ntripPort) { _, new in if Int(portText) != new { portText = String(new) } }
        .alert("儲存 NTRIP 設定", isPresented: $showSaveAlert) {
            TextField("名稱", text: $profileName)
            Button("儲存") {
                let name = profileName.trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { settings.saveNtripProfile(named: name) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("同名的設定會被覆寫。")
        }
    }

    /// 已儲存的設定表:名稱/主機:埠號/掛載點/帳號,目前套用中的列打勾。
    private func profilesSection(_ settings: AppSettings) -> some View {
        Section {
            let active = settings.activeNtripProfileID
            ForEach(settings.ntripProfiles) { profile in
                Button {
                    settings.applyNtripProfile(profile)
                } label: {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(profile.name).font(.body.weight(.semibold)).foregroundStyle(.primary)
                            Text(verbatim: "\(profile.host):\(profile.port) / \(profile.mountpoint)")
                                .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                            if !profile.username.isEmpty {
                                HStack(spacing: 4) {
                                    Image(systemName: "person")
                                    Text(verbatim: profile.username)
                                }
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        Spacer()
                        if profile.id == active {
                            Image(systemName: "checkmark").foregroundStyle(.tint)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .onDelete { settings.deleteNtripProfiles(at: $0) }
            Button {
                profileName = settings.ntripProfiles.first { $0.id == active }?.name ?? settings.ntripMountpoint
                showSaveAlert = true
            } label: {
                Label("儲存目前設定", systemImage: "square.and.arrow.down")
            }
            .disabled(!settings.isNtripConfigured)
        } header: {
            Text("已儲存的設定")
        } footer: {
            if settings.ntripProfiles.isEmpty {
                Text("填好下方欄位後按「儲存目前設定」,之後點一下即可切換。")
            } else {
                Text("點一列套用;向左滑可刪除。")
            }
        }
    }

    /// 收到的 RTCM 訊息型別。特別標出 1021/1023(座標轉換參數):有收到,測量點才會帶 RTCM 修正(清單的 Δ)。
    private func rtcmSection(_ counts: [Int: Int]) -> some View {
        Section {
            ForEach(counts.sorted { $0.key < $1.key }, id: \.key) { type, n in
                HStack {
                    Text(String(type)).font(.body.monospacedDigit())
                    Text(Self.messageName(type)).foregroundStyle(.secondary)
                    Spacer()
                    Text("×\(n)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            let hasTransform = counts[1021] != nil
            Label(hasTransform ? (counts[1023] != nil ? String(localized: "已收到座標轉換參數(1021/1023)") : String(localized: "已收到座標轉換參數(1021),無 1023 殘差網格"))
                             : String(localized: "未收到座標轉換參數(1021/1023):此掛載點沒有廣播,測量點不會帶 RTCM 修正"),
                  systemImage: hasTransform ? "checkmark.circle.fill" : "info.circle")
                .font(.footnote).foregroundStyle(hasTransform ? .green : .secondary)
        } header: { Text("收到的 RTCM 訊息") }
    }

    private static func messageName(_ type: Int) -> String {
        switch type {
        case 1004, 1012: return String(localized: "GPS/GLONASS 觀測量(L1/L2)")
        case 1005, 1006: return String(localized: "參考站座標")
        case 1007, 1008: return String(localized: "天線描述")
        case 1019: return String(localized: "GPS 星曆")
        case 1020: return String(localized: "GLONASS 星曆")
        case 1021: return String(localized: "座標轉換參數(七參數)")
        case 1023: return String(localized: "座標轉換殘差網格")
        case 1033: return String(localized: "接收機與天線描述")
        case 1074, 1075, 1077: return "GPS MSM"
        case 1084, 1085, 1087: return "GLONASS MSM"
        case 1094, 1095, 1097: return "Galileo MSM"
        case 1114, 1115, 1117: return "QZSS MSM"
        case 1124, 1125, 1127: return String(localized: "北斗 MSM")
        case 1230: return String(localized: "GLONASS 碼相位偏差")
        default: return String(localized: "訊息")
        }
    }

    private var stateText: String {
        switch session.ntripState {
        case .receiving: return String(localized: "串流中 · \(ByteCountFormatter.string(fromByteCount: Int64(session.rtcmBytesReceived), countStyle: .file))")
        case .connecting: return String(localized: "連線中…")
        case .failed: return String(localized: "連線失敗")
        default: return String(localized: "已停止")
        }
    }

    private var footer: String {
        if case .builtIn? = session.target { return String(localized: "手機內建定位無法接收差分資料;請連接外接 GNSS 儀器。") }
        if session.target == nil { return String(localized: "請先連接 GNSS 儀器,差分資料才會轉送給接收機。") }
        return String(localized: "密碼儲存於 iOS Keychain,不會寫入專案或設定檔。")
    }
}
