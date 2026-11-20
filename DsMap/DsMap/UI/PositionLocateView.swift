import CoordSys
import GisIO
import MapModel
import SwiftUI

/// 座標定位:輸入座標(項目座標系統或 WGS84 經緯度)直接移到該處,可放樣或導航。定位後地圖會留一個地標。
struct PositionLocateView: View {
    let model: AppModel
    var onStakeout: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var useLatLon = false
    @State private var xText = ""
    @State private var yText = ""
    @State private var widthKmText = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if !model.coordinates.isGeographic {
                        Picker("座標系統", selection: $useLatLon) {
                            Text(model.coordinates.displayName).tag(false)
                            Text("WGS84 經緯度").tag(true)
                        }
                        .pickerStyle(.segmented)
                    }
                    field(isLatLon ? String(localized: "X(經度)") : String(localized: "X(東,公尺)"), $xText)
                    field(isLatLon ? String(localized: "Y(緯度)") : String(localized: "Y(北,公尺)"), $yText)
                    field(String(localized: "地圖寬度(km)"), $widthKmText, placeholder: String(localized: "留空"))
                } footer: {
                    Text("地圖寬度留空時只移動中心、維持目前縮放。")
                }

                if let fix = model.session.fix, model.session.isConnected {
                    Section("目前定位") {
                        Text(String(format: "%.7f, %.7f  ·  %@", fix.position.lonDeg, fix.position.latDeg, FixQuality.label(fix.fixQuality)))
                            .font(.footnote.monospacedDigit())
                        Button { useCurrentFix(fix.position) } label: { Label("帶入目前定位的座標", systemImage: "location.viewfinder") }
                    }
                }

                Section {
                    Button { locate() } label: { Label("定位", systemImage: "scope") }
                    Button { stakeout() } label: { Label("設為放樣目標", systemImage: "flag.checkered") }
                    Button { navigate() } label: { Label("導航(Apple 地圖)", systemImage: "car") }
                    if model.map.locateMarker != nil {
                        Button(role: .destructive) { model.map.locateMarker = nil } label: { Label("清除地標", systemImage: "mappin.slash") }
                    }
                }

                if let error { Section { Text(error).foregroundStyle(.red) } }
            }
            .navigationTitle("座標定位")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } } }
        }
    }

    private var isLatLon: Bool { useLatLon || model.coordinates.isGeographic }

    private func field(_ title: String, _ text: Binding<String>, placeholder: String = "0") -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField(placeholder, text: text).keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing).frame(maxWidth: 170)
        }
    }

    /// 解析輸入為 WGS84;格式錯誤回傳 nil 並顯示訊息。
    private func parsed() -> LatLon? {
        guard let x = Double(xText.trimmingCharacters(in: .whitespaces)), let y = Double(yText.trimmingCharacters(in: .whitespaces)) else {
            error = String(localized: "請輸入正確的 X/Y 座標")
            return nil
        }
        let p = isLatLon ? LatLon(lonDeg: x, latDeg: y) : model.coordinates.latLon(GridPoint(n: y, e: x))
        guard (-90...90).contains(p.latDeg), (-180...180).contains(p.lonDeg) else {
            error = String(localized: "座標超出範圍,請確認座標系統是否選對")
            return nil
        }
        error = nil
        return p
    }

    private func useCurrentFix(_ p: LatLon) {
        if !isLatLon, let g = model.coordinates.grid(p) {
            xText = String(format: "%.3f", g.e); yText = String(format: "%.3f", g.n)
        } else {
            xText = String(format: "%.7f", p.lonDeg); yText = String(format: "%.7f", p.latDeg)
        }
    }

    private func locate() {
        guard let p = parsed() else { return }
        model.map.locateMarker = p
        if let km = Double(widthKmText.trimmingCharacters(in: .whitespaces)), km > 0 {
            let latSpan = km * 1000 / 110_540
            let lonSpan = km * 1000 / (111_320 * max(cos(p.latDeg * .pi / 180), 0.01))
            model.zoomTo(LatLonBounds(minLon: p.lonDeg - lonSpan / 2, minLat: p.latDeg - latSpan / 2,
                                      maxLon: p.lonDeg + lonSpan / 2, maxLat: p.latDeg + latSpan / 2))
        } else {
            model.map.pendingCenterKeepZoom = p
        }
        dismiss()
    }

    private func stakeout() {
        guard let p = parsed() else { return }
        model.stakeout.setPoint(name: String(localized: "地標"), at: p)
        model.syncStakeoutToMap()
        dismiss()
        onStakeout()
    }

    private func navigate() {
        guard let p = parsed() else { return }
        NavigationLauncher.open(to: p, name: String(localized: "地標"))
    }
}
