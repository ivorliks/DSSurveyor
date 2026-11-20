import CoordSys

public struct Layer: Equatable, Sendable {
    public var name: String
    public var visible: Bool
    public var visibleScaleRange: ClosedRange<Float>
    public var defaultStyle: FeatureStyle
    public var labelStyle: FeatureStyle
    public var points: [PointFeature]
    public var lines: [LineFeature]
    public var polygons: [PolygonFeature]
    public var texts: [TextFeature]

    public init(
        name: String,
        visible: Bool = true,
        visibleScaleRange: ClosedRange<Float> = 1...1_000_000,
        defaultStyle: FeatureStyle = FeatureStyle(),
        labelStyle: FeatureStyle = FeatureStyle(color: 0xFFFF7F27, sizePx: 15),
        points: [PointFeature] = [],
        lines: [LineFeature] = [],
        polygons: [PolygonFeature] = [],
        texts: [TextFeature] = []
    ) {
        self.name = name
        self.visible = visible
        self.visibleScaleRange = visibleScaleRange
        self.defaultStyle = defaultStyle
        self.labelStyle = labelStyle
        self.points = points
        self.lines = lines
        self.polygons = polygons
        self.texts = texts
    }
}

public struct LayerGroup: Equatable, Sendable {
    public var name: String
    public var layers: [Layer]

    public init(name: String, layers: [Layer] = []) {
        self.name = name
        self.layers = layers
    }
}
