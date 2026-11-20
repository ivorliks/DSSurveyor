import CoordSys
import Foundation
import MapModel

/// 可匯入的圖資種類。
public enum GisImportKind: String, Codable, Sendable {
    case shapefile, kml, mif, par, mbtiles, dxf, dwg

    /// 這種格式的主檔與側車檔副檔名(主檔在第一個)。
    var extensions: [String] {
        switch self {
        case .shapefile: return ["shp", "shx", "dbf", "prj", "cpg", "qpj"]
        case .kml: return ["kml"]
        case .mif: return ["mif", "mid"]
        case .par: return ["par", "coa", "bnp", "ctl", "upn"]
        case .mbtiles: return ["mbtiles"]
        case .dxf: return ["dxf"]
        case .dwg: return ["dwg"]
        }
    }

    var primaryExtension: String { extensions[0] }

    /// CAD 圖(DXF、DWG):圖層有自己的顏色;座標超出 TM2 時可選擇以項目座標系統匯入。
    public var isCad: Bool { self == .dxf || self == .dwg }

    /// 缺少就無法讀取的側車檔。
    var requiredSidecars: [String] {
        switch self {
        case .mif: return ["mid"]
        case .par: return ["coa", "bnp"]
        default: return []
        }
    }
}

/// 一組可匯入的檔案:主檔 + 同名的側車檔(例如 .shp + .dbf + .prj)。
public struct GisImportCandidate: Equatable, Sendable {
    public var name: String
    public var kind: GisImportKind
    public var primary: URL
    public var sidecars: [URL]

    public init(name: String, kind: GisImportKind, primary: URL, sidecars: [URL] = []) {
        self.name = name
        self.kind = kind
        self.primary = primary
        self.sidecars = sidecars
    }

    /// 缺少的必要側車檔副檔名(例如 MIF 缺 .mid)。
    public var missingRequired: [String] {
        let have = Set(sidecars.map { $0.pathExtension.lowercased() })
        return kind.requiredSidecars.filter { !have.contains($0) }
    }

    /// 複製主檔與側車檔到 `directory`,檔名一律轉小寫(繞開讀取器對副檔名大小寫的假設),回傳指向副本的候選。
    public func copied(to directory: URL) throws -> GisImportCandidate {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        func copy(_ url: URL) throws -> URL {
            let dest = directory.appendingPathComponent(url.lastPathComponent.lowercased())
            if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
            try FileManager.default.copyItem(at: url, to: dest)
            return dest
        }
        return GisImportCandidate(name: name, kind: kind, primary: try copy(primary), sidecars: try sidecars.map(copy))
    }
}

public enum GisImportScanner {
    /// 把一批檔案(使用者多選,或資料夾遞迴展開後的所有檔案)依「同資料夾、同主檔名」分組成候選。
    public static func candidates(from files: [URL]) -> [GisImportCandidate] {
        struct Key: Hashable { let dir: String; let base: String; let kind: GisImportKind }
        var groups: [Key: (primary: URL?, sidecars: [URL])] = [:]

        func kindsUsing(_ ext: String) -> [GisImportKind] {
            [GisImportKind.shapefile, .kml, .mif, .par, .mbtiles, .dxf, .dwg].filter { $0.extensions.contains(ext) }
        }

        for file in files {
            let ext = file.pathExtension.lowercased()
            let base = file.deletingPathExtension().lastPathComponent.lowercased()
            let dir = file.deletingLastPathComponent().standardizedFileURL.path
            for kind in kindsUsing(ext) {
                let key = Key(dir: dir, base: base, kind: kind)
                var entry = groups[key] ?? (nil, [])
                if ext == kind.primaryExtension { entry.primary = file } else { entry.sidecars.append(file) }
                groups[key] = entry
            }
        }

        return groups.compactMap { key, value in
            guard let primary = value.primary else { return nil } // 只有側車檔沒有主檔:忽略
            return GisImportCandidate(name: primary.deletingPathExtension().lastPathComponent, kind: key.kind,
                                      primary: primary, sidecars: value.sidecars.sorted { $0.path < $1.path })
        }
        .sorted { ($0.name.lowercased(), $0.kind.rawValue) < ($1.name.lowercased(), $1.kind.rawValue) }
    }

    /// 遞迴列出資料夾底下所有檔案(真實圖資常為巢狀子目錄,例如地籍三件套各自一個資料夾)。
    public static func files(in directory: URL) -> [URL] {
        guard let e = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey],
                                                     options: [.skipsHiddenFiles]) else { return [] }
        return e.compactMap { $0 as? URL }.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
    }
}

public enum GisLoadError: Error, Equatable {
    /// 無法判斷座標系統,需使用者指定。
    case crsUndetermined
    case unreadable
    case missingSidecar([String])
    /// 座標不在臺灣 TM2 或經緯度範圍(例如未套座標的局部座標 CAD 圖)。
    case outOfRange
    /// 不支援的 DWG 版本(R14 以前),請另存為 2000 以後的 DWG 或 DXF。
    case unsupportedDwg
}

public enum GisLayerLoader {
    /// 匯入規則版本:同一個檔案讀出的圖層會因程式修改而不同時遞增(例如 2:CAD 隱藏圖層不匯入、
    /// INSUNITS 誤標、下方視圖鏡射),使舊的匯入快取(`LayerCacheCodec` 的 fingerprint)失效。
    public static let rulesVersion = 2

    /// 讀取候選為圖層。地籍(PAR)一次得到宗地、界址點(與選用的控制點、都計樁)多個圖層。
    /// - crs: 強制指定座標系統;nil 時自動判斷,判斷不出來拋 `.crsUndetermined`(讓呼叫端詢問使用者)。
    /// - system: 圖面座標所在的項目座標系統(目前只有 DXF、DWG 支援)。
    public static func load(_ c: GisImportCandidate, crs: ShapefileCrs? = nil, system: CoordinateSystem? = nil) throws -> [Layer] {
        try loadResult(c, crs: crs, system: system).layers
    }

    /// 同 `load`,另外回傳附帶資訊(CAD 略過的隱藏圖層)。
    public static func loadResult(_ c: GisImportCandidate, crs: ShapefileCrs? = nil, system: CoordinateSystem? = nil) throws -> GisLoadResult {
        switch c.kind {
        case .dxf:
            guard c.missingRequired.isEmpty else { throw GisLoadError.missingSidecar(c.missingRequired) }
            return try DxfIo.readResult(c.primary, crs: crs, system: system, layerName: c.name)
        case .dwg:
            guard c.missingRequired.isEmpty else { throw GisLoadError.missingSidecar(c.missingRequired) }
            return try DwgIo.readResult(c.primary, crs: crs, system: system, layerName: c.name)
        default:
            return GisLoadResult(layers: try loadLayers(c, crs: crs, system: system))
        }
    }

    private static func loadLayers(_ c: GisImportCandidate, crs: ShapefileCrs?, system: CoordinateSystem?) throws -> [Layer] {
        let missing = c.missingRequired
        guard missing.isEmpty else { throw GisLoadError.missingSidecar(missing) }

        switch c.kind {
        case .shapefile:
            guard let layer = ShapefileIo.read(c.primary, crs: crs, layerName: c.name) else {
                throw crs == nil ? GisLoadError.crsUndetermined : GisLoadError.unreadable
            }
            return [layer]
        case .kml:
            guard let layer = KmlIo.read(c.primary, layerName: c.name) else { throw GisLoadError.unreadable }
            return [layer]
        case .mif:
            guard let layer = MifIo.read(c.primary, crs: crs, layerName: c.name) else {
                throw crs == nil ? GisLoadError.crsUndetermined : GisLoadError.unreadable
            }
            return [layer]
        case .par:
            guard let r = ParIo.read(c.primary, crs: crs) else { throw GisLoadError.unreadable }
            var layers = [rename(r.parcels, "\(c.name)(宗地)"), rename(r.boundaryPoints, "\(c.name)(界址點)")]
            if let ctl = r.controlPoints { layers.append(rename(ctl, "\(c.name)(控制點)")) }
            if let upn = r.urbanStakes { layers.append(rename(upn, "\(c.name)(都計樁)")) }
            return layers
        case .mbtiles:
            throw GisLoadError.unreadable // 離線地圖不是向量圖層,由 MBTilesReader 處理
        case .dxf:
            return try DxfIo.read(c.primary, crs: crs, system: system, layerName: c.name)
        case .dwg:
            return try DwgIo.read(c.primary, crs: crs, system: system, layerName: c.name)
        }
    }

    private static func rename(_ layer: Layer, _ name: String) -> Layer {
        var l = layer
        l.name = name
        return l
    }
}
