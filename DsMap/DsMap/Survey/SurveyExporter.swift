import CoordSys
import Foundation
import GisIO
import MapModel
import Survey

/// 測量資料匯出/匯入。匯出檔一律寫進 Documents/survey-export(「檔案」App 可見),並回傳供分享的檔案。
enum SurveyExporter {
    enum ExportError: LocalizedError {
        case noPoints
        case unreadable
        var errorDescription: String? {
            switch self {
            case .noPoints: return String(localized: "尚未記錄任何點")
            case .unreadable: return String(localized: "讀取失敗,CSV/zip 格式不符")
            }
        }
    }

    private static var exportDir: URL {
        let dir = PhotoStore.documents.appendingPathComponent("survey-export")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func stamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd_HHmmss"
        return f.string(from: Date())
    }

    /// CSV 匯出。有附相片的點打包成 zip(CSV 放根目錄,CSV 內以相對路徑 `photos/xxx.jpg` 指向相片),
    /// 沒有相片就維持單一 CSV。換機或搬到別台裝置時複製這一個檔案即可。
    /// - coordinates: 項目座標系統;nil 或經緯度系統時寫 WGS84 經緯度。點有記錄當下存的平面座標就用它。
    /// - transform: 啟用控制點校正時傳入,沒有存平面座標的點寫出校正後的局部座標。
    /// - Returns: `systems` 是檔案中出現的座標系統(不分廣播參數代碼);超過一種時呼叫端應提醒使用者。
    ///   每列的系統寫在 CoordSys 欄:有存平面座標的點用記錄當下的系統,其餘用目前的系統。
    @MainActor
    static func exportCSV(_ points: [SurveyPoint], coordinates: CoordinateService?,
                          transform: LocalizationTransform? = nil) throws -> (url: URL, photoCount: Int, systems: [String]) {
        guard !points.isEmpty else { throw ExportError.noPoints }
        let stamp = stamp()
        let projected = coordinates.map { !$0.isGeographic } ?? false
        let current = projected ? coordinates!.systemLabel(transform: transform) : ShapefileCrs.wgs84.rawValue
        /// 有存平面座標但沒記系統的舊點,系統不明,留空。
        func systemName(_ p: SurveyPoint) -> String {
            guard projected else { return current }
            return p.grid == nil ? current : (p.gridSystem ?? "")
        }
        func writeCSV(_ pts: [SurveyPoint], to url: URL) throws {
            guard projected, let coordinates else {
                try CsvIo.write(pts, to: url, crs: .wgs84)
                return
            }
            func project(_ ll: LatLon) -> ProjectedPoint {
                let g = coordinates.displayGrid(ll, transform: transform) ?? GridPoint(n: ll.latDeg, e: ll.lonDeg, h: ll.altM)
                return ProjectedPoint(x: g.e, y: g.n, z: g.h)
            }
            try CsvIo.write(pts, to: url, precisionDigits: 3, pointProjector: { p in
                p.grid.map { ProjectedPoint(x: $0.e, y: $0.n, z: $0.h) } ?? project(p.groundPosition)
            }, projector: project, systemName: systemName)
        }
        var seen: [String] = []
        for p in points {
            let base = CoordinateService.baseSystemName(systemName(p))
            if !base.isEmpty, !seen.contains(base) { seen.append(base) }
        }

        var photoFiles: [(name: String, url: URL)] = []
        let bundled = points.map { p -> SurveyPoint in
            guard let url = PhotoStore.url(for: p.photoPath) else { return p }
            if !photoFiles.contains(where: { $0.name == url.lastPathComponent }) { photoFiles.append((url.lastPathComponent, url)) }
            var q = p
            q.photoPath = "photos/\(url.lastPathComponent)"
            return q
        }

        let csvName = "survey_\(stamp).csv"
        if photoFiles.isEmpty {
            let file = exportDir.appendingPathComponent(csvName)
            try writeCSV(points.map(strippedPhoto), to: file)
            return (file, 0, seen)
        }

        let staging = FileManager.default.temporaryDirectory.appendingPathComponent(csvName)
        defer { try? FileManager.default.removeItem(at: staging) }
        try writeCSV(bundled, to: staging)
        var entries = [ZipArchive.Entry(name: csvName, data: try Data(contentsOf: staging))]
        for photo in photoFiles { entries.append(.init(name: "photos/\(photo.name)", data: try Data(contentsOf: photo.url))) }
        let zip = exportDir.appendingPathComponent("survey_\(stamp).zip")
        try ZipArchive.create(entries).write(to: zip)
        return (zip, photoFiles.count, seen)
    }

    /// 沒有相片時,不把已失效的相片路徑寫進 CSV。
    private static func strippedPhoto(_ p: SurveyPoint) -> SurveyPoint {
        guard p.photoPath != nil, PhotoStore.url(for: p.photoPath) == nil else { return p }
        var q = p
        q.photoPath = nil
        return q
    }

    /// Shapefile + KML 匯出(固定 WGS84),打包成一個 zip 供分享;個別檔案也留在 survey-export 資料夾。
    static func exportShpKml(_ points: [SurveyPoint]) throws -> URL {
        guard !points.isEmpty else { throw ExportError.noPoints }
        let stamp = stamp()
        let layer = Layer(name: "survey_points", points: points.map { sp in
            let c = sp.correctedPosition()
            return PointFeature(locate: sp.groundPosition, key: sp.name, fields: [
                sp.name, sp.code, String(sp.fixQuality), String(sp.satelliteCount),
                sp.hdop.map { String(format: "%.1f", $0) } ?? "", String(sp.timestampMillis), String(sp.antennaHeightM),
                c.map { String(format: "%.7f", $0.lonDeg) } ?? "",
                c.map { String(format: "%.7f", $0.latDeg) } ?? "",
                c.map { String(format: "%.3f", $0.altM) } ?? "",
            ])
        })
        let dir = exportDir.appendingPathComponent("survey_\(stamp)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try ShapefileIo.write(layer, outputBase: dir.appendingPathComponent("survey_\(stamp)"))
        try KmlIo.write(layer, to: dir.appendingPathComponent("survey_\(stamp).kml"))

        let entries = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .map { ZipArchive.Entry(name: $0.lastPathComponent, data: try Data(contentsOf: $0)) }
        let zip = exportDir.appendingPathComponent("survey_\(stamp)_gis.zip")
        try ZipArchive.create(entries).write(to: zip)
        return zip
    }

    /// 匯入 CSV 或本 App 匯出的 zip(含相片)。回傳讀到的點(呼叫端決定如何合併進清單)。
    static func importPoints(from url: URL) throws -> [SurveyPoint] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)

        if ZipArchive.isZip(data) {
            let relative = "survey-import/\(stamp())"
            let dir = PhotoStore.documents.appendingPathComponent(relative)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let files = try ZipArchive.extract(data, to: dir)
            guard let csv = files.first(where: { $0.pathExtension.lowercased() == "csv" }),
                  let points = CsvIo.read(csv) else { throw ExportError.unreadable }
            return points.map { p in
                var q = p
                if let photo = p.photoPath, !photo.hasPrefix("/"), FileManager.default.fileExists(atPath: dir.appendingPathComponent(photo).path) {
                    q.photoPath = "\(relative)/\(photo)"
                } else {
                    q.photoPath = nil
                }
                return q
            }
        }

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("survey-import-\(UUID().uuidString).csv")
        try data.write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard let points = CsvIo.read(tmp) else { throw ExportError.unreadable }
        // 來自其他裝置的相片路徑(例如 Android 絕對路徑)在這裡不存在,一律清掉。
        return points.map { p in
            var q = p
            if PhotoStore.url(for: p.photoPath) == nil { q.photoPath = nil }
            return q
        }
    }
}
