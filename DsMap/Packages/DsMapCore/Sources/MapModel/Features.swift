import CoordSys

/// 圖徵通用樣式。color 為 ARGB(0xAARRGGBB),0 代表未設定,沿用圖層預設。
public struct FeatureStyle: Equatable, Sendable {
    public var style: Int
    public var color: UInt32
    public var sizePx: Float

    public init(style: Int = 0, color: UInt32 = 0, sizePx: Float = 0) {
        self.style = style
        self.color = color
        self.sizePx = sizePx
    }

    /// 色彩與大小皆為 0 視為「未設定」,以 fallback 補上。
    public func resolved(fallback: FeatureStyle) -> FeatureStyle {
        (color == 0 && sizePx == 0) ? fallback : self
    }
}

public struct PointFeature: Equatable, Sendable {
    public var locate: LatLon
    public var key: String?
    public var fields: [String]
    public var style: FeatureStyle

    public init(locate: LatLon, key: String? = nil, fields: [String] = [], style: FeatureStyle = FeatureStyle()) {
        self.locate = locate
        self.key = key
        self.fields = fields
        self.style = style
    }
}

/// 線圖徵。parts 允許一個物件含多條不相連線段(Shapefile PolyLine 多 part)。
public struct LineFeature: Equatable, Sendable {
    public var parts: [[LatLon]]
    public var key: String?
    public var fields: [String]
    public var style: FeatureStyle

    public init(parts: [[LatLon]], key: String? = nil, fields: [String] = [], style: FeatureStyle = FeatureStyle()) {
        self.parts = parts
        self.key = key
        self.fields = fields
        self.style = style
    }
}

/// 多邊形圖徵。rings 第一環為外環,其餘為洞。
public struct PolygonFeature: Equatable, Sendable {
    public var rings: [[LatLon]]
    public var labelPoint: LatLon?
    public var key: String?
    public var fields: [String]
    public var style: FeatureStyle
    public var outerStyle: FeatureStyle?
    /// 預設只畫邊線,避免大面積圖資蓋住底圖。
    public var filled: Bool

    public init(
        rings: [[LatLon]], labelPoint: LatLon? = nil, key: String? = nil, fields: [String] = [],
        style: FeatureStyle = FeatureStyle(), outerStyle: FeatureStyle? = nil, filled: Bool = false
    ) {
        self.rings = rings
        self.labelPoint = labelPoint
        self.key = key
        self.fields = fields
        self.style = style
        self.outerStyle = outerStyle
        self.filled = filled
    }
}

public struct TextFeature: Equatable, Sendable {
    public var locate: LatLon
    public var text: String
    /// 度,順時針為正。
    public var rotateDeg: Double
    public var style: FeatureStyle

    public init(locate: LatLon, text: String, rotateDeg: Double = 0, style: FeatureStyle = FeatureStyle()) {
        self.locate = locate
        self.text = text
        self.rotateDeg = rotateDeg
        self.style = style
    }
}
