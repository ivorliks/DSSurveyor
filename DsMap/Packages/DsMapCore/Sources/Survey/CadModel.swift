import CoordSys
import Foundation

/// 線型(比照 Cube-a CADLayers.LnTypeID 的常用三種)。
public enum CadLineType: String, Codable, CaseIterable, Sendable {
    case solid, dashed, dotted
}

/// 測量圖層(比照 Cube-a 的 CADLayers):每個項目一份,點、線、面都屬於一個圖層。
/// 以名稱辨識(不分大小寫),與 DXF 圖層名、雲端 `attrs.layer` 對應。
public struct CadLayer: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    /// ARGB(0xAARRGGBB)。
    public var colorARGB: UInt32
    public var lineType: CadLineType
    public var visible: Bool
    /// 鎖定的圖層不能新增或修改圖徵(比照 Cube-a)。
    public var locked: Bool
    public var updatedAtMillis: Int64

    public init(id: UUID = UUID(), name: String, colorARGB: UInt32, lineType: CadLineType = .solid,
                visible: Bool = true, locked: Bool = false, updatedAtMillis: Int64) {
        self.id = id
        self.name = name
        self.colorARGB = colorARGB
        self.lineType = lineType
        self.visible = visible
        self.locked = locked
        self.updatedAtMillis = updatedAtMillis
    }
}

public enum CadLayers {
    /// 預設圖層(Cube-a 與 DXF 都叫「0」)。
    public static let defaultName = "0"
    /// LiDAR 打點沒有指定編碼圖層時放這裡。
    public static let lidarName = "LIDAR"

    /// 新圖層依序取用的顏色。
    public static let palette: [UInt32] = [
        0xFFFF3B30, 0xFF34C759, 0xFF0A84FF, 0xFFFFD60A, 0xFFAF52DE, 0xFFFF9500, 0xFF5AC8FA, 0xFFFF2D55,
    ]

    public static func defaults(now: Int64) -> [CadLayer] {
        [CadLayer(name: defaultName, colorARGB: 0xFFFFFFFF, updatedAtMillis: now),
         CadLayer(name: lidarName, colorARGB: 0xFF00C7BE, updatedAtMillis: now)]
    }

    /// 圖層名稱正規化:去頭尾空白;空字串視為預設圖層。
    public static func normalized(_ name: String) -> String {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty ? defaultName : n
    }

    public static func index(of name: String, in layers: [CadLayer]) -> Int? {
        let n = normalized(name)
        return layers.firstIndex { $0.name.caseInsensitiveCompare(n) == .orderedSame }
    }

    /// 記錄點時決定圖層:編碼庫有定義就用編碼的圖層;否則 LiDAR 點放 LIDAR,其他放預設圖層。
    public static func layer(forCode code: String, library: [SurveyCodeDefinition], isLidar: Bool) -> String {
        if let d = SurveyCodeDefinition.find(code, in: library) { return normalized(d.layer) }
        return isLidar ? lidarName : defaultName
    }
}

/// 編碼的圖徵種類:點編碼只記點;線、面編碼記錄時會接到該編碼正在畫的線(Cube-a 的編碼連線)。
public enum SurveyCodeKind: String, Codable, CaseIterable, Sendable {
    case point, line, polygon
}

/// 編碼庫的一筆(比照 Cube-a 的編碼庫 SLX):編碼 → 種類、圖層、說明。
public struct SurveyCodeDefinition: Codable, Equatable, Identifiable, Sendable {
    public var code: String
    public var kind: SurveyCodeKind
    public var layer: String
    public var description: String

    public var id: String { code.lowercased() }

    public init(code: String, kind: SurveyCodeKind = .point, layer: String, description: String = "") {
        self.code = code
        self.kind = kind
        self.layer = layer
        self.description = description
    }

    public static func find(_ code: String, in library: [SurveyCodeDefinition]) -> SurveyCodeDefinition? {
        let c = code.trimmingCharacters(in: .whitespaces)
        guard !c.isEmpty else { return nil }
        return library.first { $0.code.caseInsensitiveCompare(c) == .orderedSame }
    }
}

/// 線、面的頂點。由測量點組成時記 `pointID`(比照 Cube-a CADEntityVertices.PointID),點改了線跟著更新;
/// `position` 是建立時的座標,點被刪除或手繪頂點時使用。
public struct CadVertex: Codable, Equatable, Sendable {
    public var pointID: UUID?
    public var position: LatLon

    public init(pointID: UUID? = nil, position: LatLon) {
        self.pointID = pointID
        self.position = position
    }
}

/// 項目裡的點、線、面圖徵(手繪與編碼連線產生的),有自己的 id,可同步、可依圖層匯出。
/// 面不重複存閉合點。
public struct CadFeature: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var kind: SurveyCodeKind
    public var name: String
    public var code: String
    public var layer: String
    public var vertices: [CadVertex]
    public var memo: String
    public var createdAtMillis: Int64
    public var updatedAtMillis: Int64

    public init(id: UUID = UUID(), kind: SurveyCodeKind, name: String, code: String = "", layer: String = CadLayers.defaultName,
                vertices: [CadVertex], memo: String = "", createdAtMillis: Int64, updatedAtMillis: Int64? = nil) {
        self.id = id
        self.kind = kind
        self.name = name
        self.code = code
        self.layer = layer
        self.vertices = vertices
        self.memo = memo
        self.createdAtMillis = createdAtMillis
        self.updatedAtMillis = updatedAtMillis ?? createdAtMillis
    }

    /// 頂點座標:由點組成的頂點用點目前的位置(地面點),找不到點就用建立時的座標。
    public func resolvedPositions(points: [UUID: SurveyPoint]) -> [LatLon] {
        vertices.map { v in v.pointID.flatMap { points[$0]?.groundPosition } ?? v.position }
    }
}

/// 已刪除資料的記錄(雲端同步要把刪除送出去;本機清單不再顯示)。
public struct Tombstone: Codable, Equatable, Sendable {
    public var id: UUID
    public var deletedAtMillis: Int64

    public init(id: UUID, deletedAtMillis: Int64) {
        self.id = id
        self.deletedAtMillis = deletedAtMillis
    }
}
