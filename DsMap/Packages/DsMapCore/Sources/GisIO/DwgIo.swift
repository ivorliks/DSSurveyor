import CoordSys
import DwgView
import Foundation
import MapModel

/// AutoCAD DWG(R2000～R2018 以後)讀取,使用 DsCAD 核心(`Dwgviewer` 套件,自有程式碼,不依賴第三方 DWG 函式庫)。
/// 二進位 DXF 也走這裡(核心依檔案內容判斷格式)。
///
/// 核心輸出模型空間的圖元幾何(double 世界座標、圖塊展開),轉成與 `DxfIo` 相同的形狀後,
/// 沿用 DXF 的單位換算、座標範圍判斷(TM2 / 經緯度 / 項目座標系統)與圖層組成,因此兩種格式的結果與規則一致:
/// 每個 CAD 圖層一個圖層、封閉的聚合線與圓為面、帶屬性的圖塊在插入點產生一個點(點名取第一個屬性值)、
/// BYLAYER 沿用圖層顏色、關閉或凍結的圖層不匯入。
public enum DwgIo {

    public static func read(_ url: URL, crs: ShapefileCrs? = nil, system: CoordinateSystem? = nil, layerName: String) throws -> [Layer] {
        try readResult(url, crs: crs, system: system, layerName: layerName).layers
    }

    static func readResult(_ url: URL, crs: ShapefileCrs?, system: CoordinateSystem?, layerName: String) throws -> GisLoadResult {
        try CadParseCache.shared.parsed(url) { try parse(url) }.result(crs: crs, system: system, baseName: layerName)
    }

    /// 解析成與 DXF 相同的中間結果。只解析、不建繪圖場景,關閉或凍結圖層上的圖元由核心略過(同 AutoCAD 顯示規則)。
    static func parse(_ url: URL) throws -> CadParsed {
        let doc: DwgDocument
        do {
            doc = try DwgDocument.open(url: url, options: DwgOpenOptions(geometryOnly: true))
        } catch DwgError.open(let code, _) where code == DwgError.errUnsupported {
            throw GisLoadError.unsupportedDwg
        } catch {
            throw GisLoadError.unreadable
        }
        defer { doc.close() }

        let cadLayers: [DwgLayer]
        let items: [DwgGeometry]
        var output = DxfIo.Output()
        do {
            cadLayers = try doc.layers
            items = try doc.geometry(skipHiddenLayers: true)
            output.unitScale = DxfIo.unitScale(insunits: try doc.insunits)
            // 平面圖從下方看時 CAD 畫面左右鏡射,使用者看到(與量到)的是鏡射後的座標
            output.mirrorX = try doc.isViewedFromBelow
        } catch {
            throw GisLoadError.unreadable
        }

        func name(_ i: Int) -> String { cadLayers.indices.contains(i) ? cadLayers[i].name : "0" }
        for g in items {
            guard let shape = shape(g) else { continue }
            output.add(shape, layer: name(g.layer), color: g.byLayer ? 0 : argb(g.rgba))
        }
        var table: [String: DxfIo.LayerInfo] = [:]
        for l in cadLayers { table[l.name] = DxfIo.LayerInfo(color: argb(l.color), visible: l.visible) }
        return CadParsed(output: output, layerTable: table, order: cadLayers.map(\.name))
    }

    private static func shape(_ g: DwgGeometry) -> DxfIo.Shape? {
        let pts = g.points.map { DxfIo.XYZ(x: $0.x, y: $0.y, z: $0.z) }
        guard let first = pts.first else { return nil }
        switch g.kind {
        case .point:
            return .point(first, name: g.attributes.isEmpty ? nil : g.text, fields: g.attributes)
        case .line:
            return pts.count >= 2 ? .line(pts) : nil
        case .polygon:
            return pts.count >= 3 ? .polygon(pts) : nil
        case .text:
            // 地圖上單行顯示:段落換行改成空白(同 DXF 的 MTEXT)
            let text = g.text.split(whereSeparator: { $0 == "\n" || $0 == " " }).joined(separator: " ")
            return text.isEmpty ? nil : .text(first, text, g.rotation * 180 / .pi)
        }
    }

    /// 核心的 RGBA 位元組順序(記憶體中 R,G,B,A;即 0xAABBGGRR)轉成 0xAARRGGBB,不透明。
    /// 白色(ACI 7,CAD 黑底上的預設色)與 DXF 一樣改用 `DxfIo.Aci.color(7)`,否則在淺色底圖上看不見。
    static func argb(_ rgba: UInt32) -> UInt32 {
        let r = rgba & 0xFF, g = (rgba >> 8) & 0xFF, b = (rgba >> 16) & 0xFF
        let c = 0xFF00_0000 | (r << 16) | (g << 8) | b
        return c == 0xFFFF_FFFF ? DxfIo.Aci.color(7) : c
    }
}
