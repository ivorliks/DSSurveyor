import CoreBluetooth
import SwiftUI

/// 儀器選擇:內建定位、掃描到的 BLE 裝置或 Wi-Fi(TCP)接收機,以及目前連線狀態。
struct InstrumentSheet: View {
    let session: GnssSession
    @State private var scanner = BleScanner()
    @State private var showNtrip = false
    @State private var tcpHost = ""
    @State private var tcpPort = ""
    @State private var wifi = WifiHotspotJoiner()
    @State private var wifiName = ""
    @State private var wifiIsPrefix = true
    @State private var wifiPassphrase = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if session.target != nil { connectedSection }

                Section("差分修正") {
                    Button { showNtrip = true } label: {
                        HStack {
                            Label("NTRIP 設定", systemImage: "network")
                            Spacer()
                            Text(ntripSummary).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(.primary)
                }

                Section("內建") {
                    Button {
                        session.connect(.builtIn)
                        dismiss()
                    } label: {
                        Label("手機內建定位", systemImage: "iphone")
                    }
                }

                Section {
                    switch scanner.bluetoothState {
                    case .poweredOff:
                        Label("藍牙已關閉,請在系統設定開啟", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    case .unauthorized:
                        Label("尚未允許藍牙權限,請至 設定 › DSSurveyor 開啟", systemImage: "hand.raised").foregroundStyle(.orange)
                    case .unsupported:
                        Label("此裝置不支援藍牙", systemImage: "xmark.octagon").foregroundStyle(.red)
                    default:
                        if scanner.devices.isEmpty {
                            HStack { ProgressView(); Text("搜尋附近的藍牙儀器…").foregroundStyle(.secondary) }
                        }
                        ForEach(scanner.devices) { device in
                            Button {
                                session.connect(.ble(id: device.id, name: device.name))
                                dismiss()
                            } label: {
                                HStack {
                                    Image(systemName: "antenna.radiowaves.left.and.right")
                                    Text(device.name)
                                    Spacer()
                                    Text("\(device.rssi) dBm").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } header: {
                    Text("藍牙 GNSS 儀器")
                } footer: {
                    Text("僅支援 BLE(低功耗藍牙)。iOS 不允許第三方 App 使用傳統藍牙(SPP)連線,只有 SPP 的接收機請改用下方 Wi-Fi。")
                }

                hotspotSection

                wifiSection
            }
            .navigationTitle("儀器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .navigationDestination(isPresented: $showNtrip) { NtripSettingsView(session: session) }
        }
        .onAppear {
            scanner.start()
            tcpHost = session.settings.tcpHost
            tcpPort = String(session.settings.tcpPort)
            Task { await wifi.refreshCurrent() }
        }
        .onDisappear { scanner.stop() }
    }

    private var wifiSection: some View {
        Section {
            LabeledContent("IP 位址") {
                TextField("192.168.10.1", text: $tcpHost)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .multilineTextAlignment(.trailing)
            }
            LabeledContent("Port") {
                TextField("9000", text: $tcpPort)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
            }
            Button {
                guard let port = tcpPortValue else { return }
                session.connect(.tcp(host: tcpHost.trimmingCharacters(in: .whitespaces), port: port))
                dismiss()
            } label: {
                Label("連線", systemImage: "wifi")
            }
            .disabled(tcpPortValue == nil || tcpHost.trimmingCharacters(in: .whitespaces).isEmpty)
        } header: {
            Text("Wi-Fi GNSS 儀器")
        } footer: {
            Text("已經連上接收機熱點時直接按連線(Stonex 預設 192.168.10.1,Port 9000)。NTRIP 會自動改走 4G/5G,請開啟行動數據。")
        }
    }

    /// 從 App 連接收機的 Wi-Fi 熱點,連上後直接連接收機(上面的 IP / Port)。
    private var hotspotSection: some View {
        Section {
            if let ssid = wifi.currentSSID {
                LabeledContent("目前 Wi-Fi", value: ssid)
            }
            ForEach(session.settings.wifiHotspots, id: \.self) { ssid in
                Button {
                    joinAndConnect(ssid, isPrefix: false, passphrase: session.settings.wifiPassphrase(for: ssid))
                } label: {
                    Label(ssid, systemImage: "wifi")
                }
            }
            // 藍牙找到的 Stonex 接收機:熱點名稱多半就是藍牙名稱,找不到再用型號開頭找
            ForEach(scanner.devices.filter { Self.looksLikeStonex($0.name) && !session.settings.wifiHotspots.contains($0.name) }) { device in
                Button {
                    joinAndConnect(device.name, isPrefix: false, passphrase: "", fallbackPrefix: String(device.name.prefix(4)))
                } label: {
                    Label("用 Wi-Fi 連 \(device.name)", systemImage: "wifi")
                }
            }
            ForEach(["S880", "S599"], id: \.self) { model in
                Button {
                    joinAndConnect(model, isPrefix: true, passphrase: "")
                } label: {
                    Label("找 Stonex \(model) 熱點", systemImage: "wifi.circle")
                }
            }
            TextField("熱點名稱", text: $wifiName)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Toggle("名稱只填開頭", isOn: $wifiIsPrefix)
            SecureField("密碼(開放網路留空白)", text: $wifiPassphrase)
            Button {
                joinAndConnect(wifiName.trimmingCharacters(in: .whitespaces), isPrefix: wifiIsPrefix, passphrase: wifiPassphrase)
            } label: {
                Label("連上熱點並連接接收機", systemImage: "wifi")
            }
            .disabled(wifiName.trimmingCharacters(in: .whitespaces).isEmpty || tcpPortValue == nil)
            switch wifi.state {
            case .joining(let name):
                HStack { ProgressView(); Text("正在連「\(name)」…").foregroundStyle(.secondary) }
            case .failed(let message):
                Text(message).font(.footnote).foregroundStyle(.red)
            default:
                EmptyView()
            }
        } header: {
            Text("接收機 Wi-Fi 熱點")
        } footer: {
            Text("iOS 不允許 App 列出附近的 Wi-Fi,所以用名稱(或名稱開頭)請系統連線,第一次會詢問是否允許。連上後會用下方的 IP 與 Port 連接收機,並記在清單上方,下次一鍵連線。")
        }
    }

    private static func looksLikeStonex(_ name: String) -> Bool {
        name.range(of: #"^S\d{3}"#, options: .regularExpression) != nil
    }

    private func joinAndConnect(_ name: String, isPrefix: Bool, passphrase: String, fallbackPrefix: String? = nil) {
        guard let port = tcpPortValue else { return }
        let host = tcpHost.trimmingCharacters(in: .whitespaces)
        Task {
            var ssid = await wifi.join(name, isPrefix: isPrefix, passphrase: passphrase)
            if ssid == nil, let prefix = fallbackPrefix { ssid = await wifi.join(prefix, isPrefix: true, passphrase: passphrase) }
            guard let ssid else { return }
            session.settings.rememberWifiHotspot(ssid, passphrase: passphrase)
            session.connect(.tcp(host: host.isEmpty ? "192.168.10.1" : host, port: port))
            dismiss()
        }
    }

    private var tcpPortValue: UInt16? {
        UInt16(tcpPort.trimmingCharacters(in: .whitespaces)).flatMap { $0 > 0 ? $0 : nil }
    }

    private var connectedSection: some View {
        Section("目前連線") {
            HStack {
                Text(session.target?.label ?? "")
                Spacer()
                Text(stateText).foregroundStyle(.secondary)
            }
            if session.isConnected {
                LabeledContent("已接收", value: ByteCountFormatter.string(fromByteCount: Int64(session.bytesReceived), countStyle: .file))
                if let fix = session.fix {
                    LabeledContent("定位", value: FixQuality.label(fix.fixQuality))
                    LabeledContent("座標", value: String(format: "%.7f, %.7f", fix.position.latDeg, fix.position.lonDeg))
                }
            }
            Button("中斷連線", role: .destructive) { session.disconnect() }
        }
    }

    private var stateText: String {
        switch session.linkState {
        case .connecting: return String(localized: "連線中…")
        case .receiving, .sending: return String(localized: "已連線")
        case .failed: return String(localized: "失敗")
        case .disconnected: return String(localized: "未連線")
        }
    }

    private var ntripSummary: String {
        switch session.ntripState {
        case .receiving: return String(localized: "串流中 · \(ByteCountFormatter.string(fromByteCount: Int64(session.rtcmBytesReceived), countStyle: .file))")
        case .connecting: return String(localized: "連線中…")
        case .failed: return String(localized: "失敗")
        default: return session.settings.isNtripConfigured ? String(localized: "已設定") : String(localized: "未設定")
        }
    }
}
