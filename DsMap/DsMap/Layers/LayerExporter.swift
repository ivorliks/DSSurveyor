import Foundation
import GisIO
import MapModel

/// 單一圖層匯出:KML(混合點/線/面都能存)+ Shapefile(一個檔案只能存一種幾何型別,
/// 所以點/線/面各自拆成獨立檔案,沒有的型別就不寫),打包成 zip 放在 Documents/layer-export。
enum LayerExporter {
    static func export(_ layer: Layer, root: URL = PhotoStore.documents) throws -> URL {
        let stamp: String = {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyyMMdd_HHmmss"
            return f.string(from: Date())
        }()
        let base = safeName(layer.name) + "_" + stamp

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("layer-export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        try KmlIo.write(layer, to: tmp.appendingPathComponent("\(base).kml"))
        if !layer.points.isEmpty { try ShapefileIo.write(Layer(name: layer.name, points: layer.points), outputBase: tmp.appendingPathComponent("\(base)_point")) }
        if !layer.lines.isEmpty { try ShapefileIo.write(Layer(name: layer.name, lines: layer.lines), outputBase: tmp.appendingPathComponent("\(base)_line")) }
        if !layer.polygons.isEmpty { try ShapefileIo.write(Layer(name: layer.name, polygons: layer.polygons), outputBase: tmp.appendingPathComponent("\(base)_polygon")) }

        let entries = try FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { ZipArchive.Entry(name: $0.lastPathComponent, data: try Data(contentsOf: $0)) }

        let dir = root.appendingPathComponent("layer-export")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let zip = dir.appendingPathComponent("\(base).zip")
        try ZipArchive.create(entries).write(to: zip)
        return zip
    }

    /// 檔名不可含路徑分隔字元等。
    static func safeName(_ name: String) -> String {
        let cleaned = name.components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|")).joined(separator: "_")
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "layer" : cleaned
    }
}
