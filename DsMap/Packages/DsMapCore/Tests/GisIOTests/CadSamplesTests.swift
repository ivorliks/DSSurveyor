import CoordSys
import Foundation
import MapModel
import XCTest
@testable import GisIO

/// 實際工程圖檔的批次讀取報告(預設略過)。指定資料夾才執行,走 App 匯入同一條路(`GisLayerLoader`):
///
///     CAD_SAMPLES_DIR=~/Documents/ClaudeAI/Map/DWG swift test --filter CadSamplesTests
///
/// 每個 DWG / DXF 先自動判斷座標(TM2 時以 TWD97 匯入);局部座標等超出範圍的圖改用項目座標系統(TWD97)讀,
/// 確認至少能解析。輸出以 `CADSAMPLE` 開頭的一行一檔報告。
final class CadSamplesTests: XCTestCase {

    func testReportSamples() throws {
        guard let dir = ProcessInfo.processInfo.environment["CAD_SAMPLES_DIR"], !dir.isEmpty else {
            throw XCTSkip("未設定 CAD_SAMPLES_DIR")
        }
        let root = URL(fileURLWithPath: (dir as NSString).expandingTildeInPath)
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { ["dwg", "dxf"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        XCTAssertFalse(files.isEmpty, "資料夾裡沒有 DWG / DXF")
        var failed: [String] = []
        for url in files {
            let kind: GisImportKind = url.pathExtension.lowercased() == "dwg" ? .dwg : .dxf
            let c = GisImportCandidate(name: url.deletingPathExtension().lastPathComponent, kind: kind, primary: url)
            let t0 = Date()
            var mode = "TWD97"
            var layers: [Layer] = []
            do {
                do {
                    layers = try GisLayerLoader.load(c, crs: .twd97)
                } catch GisLoadError.outOfRange {
                    mode = "超出TM2→項目座標"
                    layers = try GisLayerLoader.load(c, crs: .twd97, system: .twd97)
                }
            } catch {
                failed.append(url.lastPathComponent)
                print("CADSAMPLE ✗ \(url.lastPathComponent) 錯誤 \(error)")
                continue
            }
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            let pts = layers.reduce(0) { $0 + $1.points.count }
            let named = layers.reduce(0) { $0 + $1.points.filter { $0.key != nil }.count }
            let lines = layers.reduce(0) { $0 + $1.lines.count }
            let polys = layers.reduce(0) { $0 + $1.polygons.count }
            let texts = layers.reduce(0) { $0 + $1.texts.count }
            let hidden = layers.filter { !$0.visible }.count
            var lon = (Double.infinity, -Double.infinity), lat = (Double.infinity, -Double.infinity)
            for l in layers { if let b = l.bounds() { lon = (min(lon.0, b.minLon), max(lon.1, b.maxLon)); lat = (min(lat.0, b.minLat), max(lat.1, b.maxLat)) } }
            let range = lon.0.isFinite ? String(format: "經 %.4f～%.4f 緯 %.4f～%.4f", lon.0, lon.1, lat.0, lat.1) : "無範圍"
            print("CADSAMPLE ✓ \(url.lastPathComponent) | \(kind.rawValue) \(mode) \(ms)ms | 圖層 \(layers.count)(隱藏 \(hidden)) | 點 \(pts)(具名 \(named)) 線 \(lines) 面 \(polys) 文字 \(texts) | \(range)")
        }
        XCTAssert(failed.isEmpty, "讀取失敗:\(failed)")
    }
}
