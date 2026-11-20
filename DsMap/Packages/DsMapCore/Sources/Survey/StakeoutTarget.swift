import CoordSys
import Foundation

/// 放樣目標種類,決定要逐點放樣幾個頂點:
/// - point: 單一目標點。
/// - line: 一整條線的所有頂點,依序放樣。
/// - polygon: 一個面的邊界頂點,依序放樣。
public enum StakeoutMode: String, Codable, Sendable {
    case point, line, polygon
}

/// 目前的放樣目標。單點只有 1 個頂點;線/面逐一放樣每個頂點,目前放樣到第幾個看 `currentIndex`
/// (手動前進/後退,夾在範圍內,不會自動循環)。
public struct StakeoutTarget: Codable, Equatable, Sendable {
    public var name: String
    public var mode: StakeoutMode
    public var vertices: [LatLon]
    public private(set) var currentIndex: Int
    /// 來源測量點(從點庫選的單點放樣);供「上一點/下一點」在點庫中切換。其他來源為 nil。
    public var pointID: UUID?
    /// 目標的設計地面高程(正高,公尺),用來算挖填;不知道時為 nil(只放樣平面位置)。
    public var designHeightM: Double?

    /// 頂點為空時回傳 nil。
    public init?(name: String, mode: StakeoutMode, vertices: [LatLon], currentIndex: Int = 0,
                 pointID: UUID? = nil, designHeightM: Double? = nil) {
        guard !vertices.isEmpty else { return nil }
        self.name = name
        self.mode = mode
        self.vertices = vertices
        self.currentIndex = min(max(currentIndex, 0), vertices.count - 1)
        self.pointID = pointID
        self.designHeightM = designHeightM
    }

    public static func point(name: String, at position: LatLon, pointID: UUID? = nil, designHeightM: Double? = nil) -> StakeoutTarget {
        StakeoutTarget(name: name, mode: .point, vertices: [position], pointID: pointID, designHeightM: designHeightM)!
    }

    /// 目前應該放樣的那個頂點。
    public var current: LatLon { vertices[currentIndex] }

    public var hasMultipleVertices: Bool { vertices.count > 1 }
    public var canGoPrevious: Bool { currentIndex > 0 }
    public var canGoNext: Bool { currentIndex < vertices.count - 1 }

    /// 目前是第幾點/共幾點(從 1 起算);單點放樣回傳 nil。顯示文字由 App 層在地化。
    public var progress: (index: Int, count: Int)? {
        hasMultipleVertices ? (currentIndex + 1, vertices.count) : nil
    }

    /// 手動前進(+1)/後退(-1),夾在頂點範圍內。
    public mutating func advance(by delta: Int) {
        currentIndex = min(max(currentIndex + delta, 0), vertices.count - 1)
    }
}
