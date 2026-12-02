import CoordSys
import GisIO
import MapModel
import Survey
import SwiftUI
import UniformTypeIdentifiers

/// 測量清單:顯示已記錄/匯入的所有點,可匯出/匯入 CSV(欄位對照真實 dtMap/xMap 格式)、匯出 SHP+KML。
struct SurveyListView: View {
    let repository: SurveyRepository
    let coordinates: CoordinateService
    let codes: SurveyCodeStore
    let transform: LocalizationTransform?
    var onLocate: (LatLon) -> Void
    var onStakeout: (SurveyPoint) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var shareItems: [Any]?
    @State private var showImporter = false
    @State private var confirmClear = false
    @State private var message: String?
    /// 匯出的 CSV 混有多種座標系統:先提醒,使用者確認後才分享。
    @State private var mixedSystemsExport: (url: URL, systems: [String])?

    private static let timeFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss"
        return f
    }()

    var body: some View {
        NavigationStack {
            Group {
                if repository.points.isEmpty {
                    ContentUnavailableView("尚未記錄任何點", systemImage: "mappin.slash",
                                           description: Text("回到地圖,連接儀器後按「記錄點」。"))
                } else {
                    List {
                        header
                        ForEach(repository.points.reversed()) { point in
                            NavigationLink {
                                SurveyPointDetailView(point: point, coordinates: coordinates, transform: transform,
                                                      onLocate: { onLocate($0); dismiss() },
                                                      onStakeout: { onStakeout(point); dismiss() },
                                                      onDelete: { repository.remove(ids: [point.id]) })
                            } label: { row(point) }
                            .swipeActions(edge: .leading) {
                                Button { onStakeout(point); dismiss() } label: { Label("放樣", systemImage: "scope") }.tint(.orange)
                            }
                        }
                        .onDelete { offsets in
                            let reversed = Array(repository.points.reversed())
                            repository.remove(ids: Set(offsets.map { reversed[$0].id }))
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("測量清單(\(repository.points.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { menu }
            }
            .safeAreaInset(edge: .bottom) {
                if let message {
                    Text(message).font(.footnote).padding(10)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .padding(.horizontal).padding(.bottom, 8)
                }
            }
        }
        .sheet(isPresented: Binding(get: { shareItems != nil }, set: { if !$0 { shareItems = nil } })) {
            ShareSheet(items: shareItems ?? [])
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.commaSeparatedText, .plainText, .zip, .data]) { result in
            importFile(result)
        }
        .alert("座標系統不一致", isPresented: Binding(get: { mixedSystemsExport != nil }, set: { if !$0 { mixedSystemsExport = nil } })) {
            Button("分享") { if let url = mixedSystemsExport?.url { shareItems = [url] } }
            Button("取消", role: .cancel) {}
        } message: {
            let systems = mixedSystemsExport?.systems ?? []
            Text("檔案中的點來自 \(systems.count) 種座標系統:\(systems.joined(separator: "、"))。各點的系統寫在 CoordSys 欄,使用前請確認。")
        }
        .confirmationDialog("清除全部測量點?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清除全部(\(repository.points.count) 點)", role: .destructive) { repository.clear() }
        } message: { Text("此動作無法復原。建議先匯出。") }
    }

    private var menu: some View {
        Menu {
            Button { exportCSV(coordinates: coordinates, transform: transform) } label: {
                Label("匯出 CSV(\(coordinates.isGeographic ? "WGS84" : coordinates.displayName))", systemImage: "square.and.arrow.up")
            }
            if !coordinates.isGeographic {
                Button { exportCSV(coordinates: nil, transform: nil) } label: {
                    Label("匯出 CSV(WGS84 經緯度)", systemImage: "globe")
                }
            }
            Button { export { try SurveyExporter.exportShpKml(repository.points) } } label: {
                Label("匯出 SHP + KML", systemImage: "map")
            }
            Button { showImporter = true } label: { Label("匯入 CSV / zip", systemImage: "square.and.arrow.down") }
            Divider()
            Button(role: .destructive) { confirmClear = true } label: { Label("清除全部", systemImage: "trash") }
                .disabled(repository.points.isEmpty)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
    }

    private var header: some View {
        HStack {
            Text("點名").frame(maxWidth: .infinity, alignment: .leading)
            Text(transform != nil ? "N / E (校正)" : (coordinates.isGeographic ? "N 緯度 / E 經度" : "N / E (\(coordinates.displayName))"))
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
    }

    private func row(_ p: SurveyPoint) -> some View {
        let (n, e, z) = SurveyCoordinateText.triple(point: p, coordinates, transform: transform)
        return HStack(spacing: 10) {
            Circle().fill(FixQuality.color(p.fixQuality)).frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(p.name).font(.body.weight(.semibold))
                Text(subtitle(p)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text("N \(n)")
                Text("E \(e)")
                Text("Z \(z)").foregroundStyle(.secondary)
            }
            .font(.caption.monospacedDigit())
        }
    }

    private func subtitle(_ p: SurveyPoint) -> String {
        var parts = [Self.timeFormat.string(from: Date(timeIntervalSince1970: Double(p.timestampMillis) / 1000))]
        if !p.code.isEmpty { parts.append(p.code) }
        if p.photoPath != nil { parts.append("📷") }
        if p.rtcmCorrection != nil { parts.append("Δ") }
        return parts.joined(separator: "  ")
    }

    private func export(_ make: () throws -> URL) {
        do {
            let url = try make()
            shareItems = [url]
            message = String(localized: "已匯出:\(url.lastPathComponent)")
        } catch {
            message = error.localizedDescription
        }
    }

    private func exportCSV(coordinates: CoordinateService?, transform: LocalizationTransform?) {
        do {
            let r = try SurveyExporter.exportCSV(repository.points, coordinates: coordinates, transform: transform)
            message = String(localized: "已匯出:\(r.url.lastPathComponent)")
            if r.systems.count > 1 { mixedSystemsExport = (r.url, r.systems) } else { shareItems = [r.url] }
        } catch {
            message = error.localizedDescription
        }
    }

    private func importFile(_ result: Result<URL, Error>) {
        do {
            let points = try SurveyExporter.importPoints(from: try result.get())
            repository.add(contentsOf: points)
            message = String(localized: "已匯入 \(points.count) 筆")
        } catch {
            message = error.localizedDescription
        }
    }
}

enum SurveyCoordinateText {
    /// N/E 兩欄文字(項目座標系統)。經緯度系統顯示 7 位小數的度,投影系統顯示 3 位小數的公尺。
    /// 啟用控制點校正時(`transform` 非 nil)顯示校正後的局部座標。
    @MainActor
    static func pair(_ p: LatLon, _ coordinates: CoordinateService, transform: LocalizationTransform? = nil) -> (n: String, e: String) {
        guard let g = coordinates.displayGrid(p, transform: transform) else {
            return (String(format: "%.7f", p.latDeg), String(format: "%.7f", p.lonDeg))
        }
        return (String(format: "%.3f", g.n), String(format: "%.3f", g.e))
    }

    /// 測量點:優先用記錄當下存的平面座標(換座標系統也不重算);舊資料沒有才即時換算。
    @MainActor
    static func triple(point: SurveyPoint, _ coordinates: CoordinateService,
                       transform: LocalizationTransform?) -> (n: String, e: String, z: String) {
        if let g = point.grid { return (String(format: "%.3f", g.n), String(format: "%.3f", g.e), String(format: "%.3f", g.h)) }
        let ground = point.groundPosition
        let (n, e) = pair(ground, coordinates, transform: transform)
        return (n, e, String(format: "%.3f", coordinates.displayGrid(ground, transform: transform)?.h ?? ground.altM))
    }
}

struct SurveyPointDetailView: View {
    let point: SurveyPoint
    let coordinates: CoordinateService
    let transform: LocalizationTransform?
    var onLocate: (LatLon) -> Void
    var onStakeout: () -> Void
    var onDelete: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let (n, e, z) = SurveyCoordinateText.triple(point: point, coordinates, transform: transform)
        List {
            Section(point.gridSystem.map { String(localized: "位置(\($0))") }
                    ?? (transform != nil ? String(localized: "位置(校正)") : String(localized: "位置(\(coordinates.displayName))"))) {
                LabeledContent("N", value: n)
                LabeledContent("E", value: e)
                LabeledContent("高程", value: z + " m")
                LabeledContent("經緯度", value: String(format: "%.8f, %.8f", point.position.latDeg, point.position.lonDeg))
                    .font(.footnote)
                // 使用者設定的座標系統下,另外列出套 RTCM 1021/1023 後的座標(廣播模式已含在上面的 N/E)
                if let c = point.correctedPosition(), coordinates.mode == .manual {
                    let (cn, ce) = SurveyCoordinateText.pair(c, coordinates)
                    LabeledContent("RTCM 修正後 N", value: cn)
                    LabeledContent("RTCM 修正後 E", value: ce)
                }
            }
            Section("品質") {
                LabeledContent("定位") {
                    HStack { Circle().fill(FixQuality.color(point.fixQuality)).frame(width: 10, height: 10); Text(FixQuality.label(point.fixQuality)) }
                }
                LabeledContent("衛星數", value: String(point.satelliteCount))
                if let a = point.accuracyM { LabeledContent("水平精度", value: String(format: "±%.3f m", a)) }
                if let h = point.hdop { LabeledContent("HDOP", value: String(format: "%.1f", h)) }
                if let g = point.geoidSeparationM {
                    LabeledContent("高程基準", value: g == 0 ? String(localized: "橢球高(接收機未套大地起伏)")
                                                         : String(format: String(localized: "正高(大地起伏 %.3f m)"), g))
                }
                if let n = point.sampleCount, let d = point.deviationM {
                    LabeledContent("平均", value: String(format: "%d 筆,平均差 %.3f m", n, d))
                }
                LabeledContent("儀器高", value: String(format: "%.3f m", point.antennaHeightM))
                if let pco = point.phaseCenterOffsetM {
                    LabeledContent("相位中心偏移", value: String(format: "%.4f m", pco))
                }
                if let l = point.lidar {
                    LabeledContent("量測方式", value: String(localized: "LiDAR 打點"))
                    LabeledContent("LiDAR 射程", value: String(format: "%.2f m", l.rangeM))
                    LabeledContent("估計誤差", value: String(format: "±%.3f m", l.sigmaM))
                    LabeledContent("AR 對齊", value: String(format: String(localized: "%d 站 · 殘差 %.3f m"), l.stationCount, l.alignmentRmsM))
                    if let w = l.walkedM {
                        LabeledContent("離對齊站", value: String(format: "%.1f m", w))
                    }
                }
                if let tilt = point.tiltDeg {
                    LabeledContent("傾斜補償", value: String(format: "%.1f°", tilt))
                }
            }
            if let d = point.stakeout {
                Section("放樣偏差(實測 − 設計)") {
                    LabeledContent("目標", value: d.targetName)
                    LabeledContent("ΔN", value: String(format: "%+.3f m", d.northM)).monospacedDigit()
                    LabeledContent("ΔE", value: String(format: "%+.3f m", d.eastM)).monospacedDigit()
                    LabeledContent("平面偏差", value: String(format: "%.3f m", d.horizontalM)).monospacedDigit()
                    if let cf = d.cutFillM {
                        LabeledContent(cf >= 0 ? "填" : "挖", value: String(format: "%.3f m", abs(cf))).monospacedDigit()
                    }
                }
            }
            Section("資訊") {
                if !point.code.isEmpty { LabeledContent("代碼", value: point.code) }
                LabeledContent("圖層", value: point.layerName)
                if let memo = point.memo { LabeledContent("備註", value: memo) }
                LabeledContent("時間", value: Date(timeIntervalSince1970: Double(point.timestampMillis) / 1000).formatted(date: .abbreviated, time: .standard))
            }
            if let url = PhotoStore.url(for: point.photoPath), let image = UIImage(contentsOfFile: url.path) {
                Section("相片") { Image(uiImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 8)) }
            }
            Section {
                Button { onStakeout() } label: { Label("設為放樣目標", systemImage: "flag.checkered") }
                Button { onLocate(point.position) } label: { Label("在地圖上顯示", systemImage: "mappin.and.ellipse") }
                Button(role: .destructive) { onDelete(); dismiss() } label: { Label("刪除此點", systemImage: "trash") }
            }
        }
        .navigationTitle(point.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
