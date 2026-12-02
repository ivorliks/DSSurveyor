import GisIO
import SwiftUI

/// 設定:座標系統、記錄參數、地圖、儀器、控制點校正、資料與關於。
/// (記錄參數在記錄對話框也能調整;這裡集中,方便事先設好。)
struct SettingsView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var settings = model.settings

        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        ProjectCoordinateView(model: model)
                    } label: {
                        LabeledContent("座標系統", value: model.coordinates.displayName)
                    }
                    NavigationLink {
                        LocalizationView(model: model)
                    } label: {
                        HStack {
                            Text("控制點校正")
                            Spacer()
                            Text(model.activeTransform.map { String(format: String(localized: "已啟用 · RMS %.3f m"), $0.rmsErrorM) }
                                 ?? (model.localization.pairs.isEmpty ? String(localized: "未設定") : String(localized: "未啟用")))
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: { Text("座標") } footer: {
                    Text(model.activeTransform != nil
                         ? "控制點校正啟用中,測量清單與匯出的座標使用校正後的局部座標。"
                         : "座標系統屬於目前項目,影響測量清單、匯出、放樣與座標顯示。")
                }

                Section {
                    Stepper("平均筆數:\(settings.sampleCount)", value: $settings.sampleCount, in: 1...30)
                    Stepper(String(format: String(localized: "平均差門檻:%.3f m"), settings.toleranceM), value: $settings.toleranceM, in: 0.005...1, step: 0.005)
                    Stepper("單點多紀錄占位:\(settings.multiDurationSec) 秒", value: $settings.multiDurationSec, in: 2...300)
                    Stepper("連續紀錄間隔:\(settings.continuousIntervalSec) 秒", value: $settings.continuousIntervalSec, in: 1...600)
                    Toggle("只接受 RTK 固定解", isOn: $settings.requireRtkFixed)
                    Toggle("App 執行中螢幕不休眠", isOn: $settings.keepScreenAwake)
                    Toggle(isOn: $settings.runInBackground) {
                        Text("外接接收機在背景繼續接收")
                        Text("接電話或切到其他 App 時,接收機連線與 NTRIP 不中斷;狀態列會顯示藍色定位指示。")
                    }
                    .onChange(of: settings.runInBackground) { _, _ in model.session.updateBackgroundKeepAlive() }
                    HStack {
                        Text("預設儀器高(m)")
                        Spacer()
                        TextField("0.0", value: $settings.defaultInstrumentHeightM, format: .number.precision(.fractionLength(0...3)))
                            .keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing).frame(maxWidth: 100)
                    }
                } header: { Text("記錄") } footer: {
                    Text("單點/連續紀錄會連續收集「平均筆數」筆定位,平均差小於門檻才算收斂。門檻預設 3 公分(RTK 固定解等級);室內或浮動解時可放寬。開啟「只接受 RTK 固定解」後,浮動/單點/DGPS 的定位不會被收進來,會顯示等待,適合需要公分級成果的作業;內建定位與未達固定解時將無法記錄。")
                }

                Section {
                    meterField("天線在手機上方", $settings.arAntennaUpM)
                    meterField("天線在手機右側", $settings.arAntennaRightM)
                    meterField("天線在手機後方", $settings.arAntennaBackM)
                    Stepper(String(format: String(localized: "到點容差:%.3f m"), settings.arToleranceM),
                            value: $settings.arToleranceM, in: 0.005...0.2, step: 0.005)
                } header: { Text("AR 放樣(夾具)") } footer: {
                    Text("iPhone 以夾具固定在測桿上,量一次天線相位中心到 iPhone 後鏡頭的距離。方向以手機直拿為準:往手機頂端為上、往螢幕右側為右、往螢幕朝向你的一側為後(負值代表反方向)。桿高沿用上方「預設儀器高」。")
                }

                Section("地圖") {
                    Toggle("地圖跟隨定位", isOn: $settings.followPosition)
                        .onChange(of: settings.followPosition) { _, on in model.map.followGnss = on }
                }

                Section {
                    HStack {
                        Text("最近儀器")
                        Spacer()
                        Text(settings.lastBleName ?? String(localized: "無")).foregroundStyle(.secondary)
                    }
                    if settings.lastBleID != nil {
                        Button("忘記最近儀器(不再自動連線)", role: .destructive) {
                            settings.lastBleID = nil
                            settings.lastBleName = nil
                        }
                    }
                } header: { Text("儀器") } footer: {
                    Text("啟動 App 時會自動重連最近使用的 BLE 儀器。")
                }

                Section {
                    LabeledContent("測量點", value: "\(model.repository.points.count)")
                    LabeledContent("已載入圖層", value: "\(model.layers.layers.count)")
                    LabeledContent("離線地圖", value: "\(OfflineMaps.list().count)")
                } header: { Text("資料") } footer: {
                    Text("匯出的檔案在「檔案」App › 在我的 iPhone 上 › DSSurveyor(survey-export、layer-export)。測量點會自動存檔,不需手動儲存。")
                }

                Section("關於") {
                    LabeledContent("版本", value: Self.versionText)
                    Text("GNSS 儀器可用 BLE(低功耗藍牙)或 Wi-Fi 連線。iOS 不允許第三方 App 使用傳統藍牙(SPP)與 USB 序列埠,只有傳統藍牙的接收機(例如 Stonex S880、S599)請改用 Wi-Fi。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } } }
        }
    }

    private func meterField(_ title: LocalizedStringKey, _ value: Binding<Double>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("0.000", value: value, format: .number.precision(.fractionLength(0...3)))
                .keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing).frame(maxWidth: 100)
            Text("m").foregroundStyle(.secondary)
        }
    }

    private static var versionText: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(v)(\(b))"
    }
}
