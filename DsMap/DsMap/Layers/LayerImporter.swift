import CoordSys
import Foundation
import GisIO
import MapModel
import Observation

/// 圖資匯入:使用者多選檔案、選資料夾或 zip → 分組成候選 → 複製進 App(Documents/imports)→ 背景解析 → 加入圖層。
@MainActor
@Observable
final class LayerImporter {
    struct Report {
        var imported: [String] = []
        var failed: [String] = []
        /// 無法自動判斷座標系統,需使用者指定後重試。
        var needsCrs: [GisImportCandidate] = []
        var offlineMaps: [String] = []
        var bounds: LatLonBounds?

        var isEmpty: Bool { imported.isEmpty && failed.isEmpty && needsCrs.isEmpty && offlineMaps.isEmpty }
    }

    private let repository: LayerRepository
    private(set) var isImporting = false
    /// 目前項目的座標系統(DXF 可選擇「以項目座標系統匯入」)。
    @ObservationIgnored var projectSystem: () -> CoordinateSystem = { .twd97 }

    /// 等使用者選座標系統的副本放這裡。重試時原檔可能已經讀不到(其他 App 資料夾的 security-scoped 存取已結束、
    /// zip 的解壓暫存已刪),所以重試一律讀副本。
    static var pendingRoot: URL { FileManager.default.temporaryDirectory.appendingPathComponent("import-pending", isDirectory: true) }

    init(repository: LayerRepository) {
        self.repository = repository
        // 上次執行時使用者按「略過」留下的副本
        try? FileManager.default.removeItem(at: Self.pendingRoot)
    }

    static func isPending(_ c: GisImportCandidate) -> Bool {
        let root = pendingRoot.resolvingSymlinksInPath().path + "/"
        return c.primary.resolvingSymlinksInPath().path.hasPrefix(root)
    }

    /// 把剛複製的資料夾移到 `pendingRoot`,回傳指向它的候選;失敗時刪掉資料夾、回傳 nil。
    private func park(_ copy: GisImportCandidate, from dir: URL) -> GisImportCandidate? {
        let dest = Self.pendingRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: Self.pendingRoot, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: dir, to: dest)
        } catch {
            try? FileManager.default.removeItem(at: dir)
            return nil
        }
        func moved(_ url: URL) -> URL { dest.appendingPathComponent(url.lastPathComponent) }
        return GisImportCandidate(name: copy.name, kind: copy.kind, primary: moved(copy.primary), sidecars: copy.sidecars.map(moved))
    }

    /// 匯入 picker 回傳的檔案/資料夾(含 security-scoped 存取)。
    func importItems(_ urls: [URL]) async -> Report {
        isImporting = true
        defer { isImporting = false }

        var scoped: [URL] = []
        defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }
        var files: [URL] = []
        var extractDirs: [URL] = []
        defer { extractDirs.forEach { try? FileManager.default.removeItem(at: $0) } }

        for url in urls {
            if url.startAccessingSecurityScopedResource() { scoped.append(url) }
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            if isDir.boolValue {
                files += GisImportScanner.files(in: url)
            } else if url.pathExtension.lowercased() == "zip", let data = try? Data(contentsOf: url), ZipArchive.isZip(data) {
                // shapefile 常以 zip 散布:先解壓到暫存資料夾再分組
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("import-\(UUID().uuidString)")
                if let extracted = try? ZipArchive.extract(data, to: tmp) { files += extracted; extractDirs.append(tmp) }
            } else {
                files.append(url)
            }
        }

        var report = Report()
        let candidates = GisImportScanner.candidates(from: files)
        if candidates.isEmpty { report.failed.append(String(localized: "找不到可匯入的檔案(支援 .shp / .kml / .mif / .par / .dxf / .dwg / .mbtiles,或含這些檔案的資料夾、zip)")) }
        for c in candidates { await importCandidate(c, crs: nil, into: &report) }
        return report
    }

    /// 使用者指定座標系統後重試。
    func retry(_ candidate: GisImportCandidate, crs: ShapefileCrs) async -> Report {
        isImporting = true
        defer { isImporting = false }
        var report = Report()
        await importCandidate(candidate, crs: crs, into: &report)
        return report
    }

    /// 以目前項目的座標系統重試(圖面座標不是台灣 TM2 時,例如離島工程的自訂投影)。
    func retryWithProjectSystem(_ candidate: GisImportCandidate) async -> Report {
        isImporting = true
        defer { isImporting = false }
        var report = Report()
        await importCandidate(candidate, crs: nil, system: projectSystem(), into: &report)
        return report
    }

    private func importCandidate(_ c: GisImportCandidate, crs: ShapefileCrs?, system: CoordinateSystem? = nil,
                                 into report: inout Report) async {
        if c.kind == .mbtiles {
            do {
                let dest = OfflineMaps.url(for: c.primary.lastPathComponent)
                if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
                try FileManager.default.copyItem(at: c.primary, to: dest)
                OfflineMaps.invalidate()
                if MBTilesReader(url: dest) == nil {
                    try? FileManager.default.removeItem(at: dest)
                    report.failed.append(String(localized: "\(c.name):不是有效的 MBTiles 檔案"))
                } else {
                    report.offlineMaps.append(dest.lastPathComponent)
                }
            } catch {
                report.failed.append("\(c.name):\(error.localizedDescription)")
            }
            return
        }

        // 重試的是等待中的副本:這次處理完(成功、失敗或又要選座標系統,後者會另存新副本)就刪掉
        defer { if Self.isPending(c) { try? FileManager.default.removeItem(at: c.primary.deletingLastPathComponent()) } }
        let id = UUID()
        let relative = "imports/\(id.uuidString)"
        let dir = PhotoStore.documents.appendingPathComponent(relative)
        var copied: GisImportCandidate?
        do {
            let copy = try c.copied(to: dir)
            copied = copy
            let started = Date()
            let result = try await Task.detached(priority: .userInitiated) { try GisLayerLoader.loadResult(copy, crs: crs, system: system) }.value
            let seconds = Date().timeIntervalSince(started)
            let layers = result.layers
            dlog("IMPORT", String(format: "%@:讀取 %.2f 秒,%d 個圖層,略過隱藏圖層 %d 個%@", c.name, seconds, layers.count,
                                  result.skippedHiddenLayers.count, Self.isPending(c) ? "(重試)" : ""))
            guard layers.contains(where: { !$0.points.isEmpty || !$0.lines.isEmpty || !$0.polygons.isEmpty || !$0.texts.isEmpty }) else {
                try? FileManager.default.removeItem(at: dir)
                report.failed.append(String(localized: "\(c.name):檔案沒有可顯示的圖徵"))
                return
            }
            let record = ImportRecord(id: id, name: c.name, kind: c.kind, directory: relative,
                                      primaryFile: copy.primary.lastPathComponent, crs: crs, system: system)
            // 重複匯入同名檔案:取代舊版(否則同一份圖資會疊出好幾層)
            let replaced = repository.existingSource(named: c.name, kind: c.kind)
            if let replaced { repository.removeSource(replaced.id) }
            await repository.add(record: record, layers: layers)
            repository.storeCache(layers, record: record, primary: copy.primary, seconds: seconds)
            let featureCount = layers.reduce(0) { $0 + $1.points.count + $1.lines.count + $1.polygons.count }
            var summary = String(localized: "\(c.name)(\(c.kind.label),\(featureCount) 筆)")
            if replaced != nil { summary += String(localized: " — 已取代舊版") }
            // CAD 中關閉或凍結的圖層不匯入(同 CAD 開檔時看到的)
            let skipped = result.skippedHiddenLayers.count
            if skipped > 0 { summary += String(localized: ",未匯入 CAD 中關閉或凍結的 \(skipped) 個圖層") }
            report.imported.append(summary)
            for l in layers { if let b = l.bounds() { report.bounds = report.bounds.map { union($0, b) } ?? b } }
        } catch let e as GisLoadError {
            let asksCrs: Bool
            switch e {
            case .crsUndetermined: asksCrs = true
            case .outOfRange: asksCrs = c.kind.isCad && system == nil
            default: asksCrs = false
            }
            if asksCrs { dlog("IMPORT", "\(c.name):需要選座標系統(\(e))") }
            if asksCrs, let copied, let pending = park(copied, from: dir) {
                report.needsCrs.append(pending)
                return
            }
            try? FileManager.default.removeItem(at: dir)
            switch e {
            case .crsUndetermined: report.needsCrs.append(c)
            case .unreadable: report.failed.append(String(localized: "\(c.name):讀取失敗,格式不符或檔案損毀"))
            // DXF / DWG 不在台灣 TM2 範圍:讓使用者選「以項目座標系統匯入」
            case .outOfRange where c.kind.isCad && system == nil: report.needsCrs.append(c)
            case .outOfRange: report.failed.append(String(localized: "\(c.name):座標不在臺灣 TM2 或經緯度範圍,可能是未套座標的局部座標圖"))
            case .unsupportedDwg: report.failed.append(String(localized: "\(c.name):不支援 R14 以前的 DWG,請在 CAD 軟體另存成 2000 以後的 DWG 或 DXF 後再匯入"))
            case .missingSidecar(let exts): report.failed.append(String(localized: "\(c.name):缺少必要檔案(\(exts.map { "." + $0 }.joined(separator: "、")))"))
            }
        } catch {
            try? FileManager.default.removeItem(at: dir)
            report.failed.append("\(c.name):\(error.localizedDescription)")
        }
    }

    private func union(_ a: LatLonBounds, _ b: LatLonBounds) -> LatLonBounds {
        LatLonBounds(minLon: min(a.minLon, b.minLon), minLat: min(a.minLat, b.minLat),
                     maxLon: max(a.maxLon, b.maxLon), maxLat: max(a.maxLat, b.maxLat))
    }
}
