import ARKit
import Combine
import CoordSys
import Gnss
import Observation
import RealityKit
import Survey
import UIKit

/// LiDAR 打點:沿用 AR 放樣的對齊(停留取樣 → AR 世界對齊到 TWD97),
/// 對齊可用後取畫面中心的 LiDAR 深度,換成測量座標並估計誤差。規則見「DSSurveyor LiDAR 測量方案」。
@MainActor
@Observable
final class ArLidarController: NSObject, ARSessionDelegate {
    /// 射程上限(公尺)、估計誤差上限、穩定判定(0.5 秒內各次量測與平均差 ≤ 1 cm)。
    static let maxRangeM = 5.0
    static let maxSigmaM = 0.10
    static let stableWindowSec = 0.5
    static let stableToleranceM = 0.01
    /// 遮蔽區續測:離最後一個對齊站走超過這個距離就顯示漂移;超過 `realignWalkM`(漂移約 5 cm)提醒回開闊處更新對齊。
    static let showWalkM = 2.0
    static let realignWalkM = 5.0
    /// 行走距離只累計超過這個步長的移動,避免手持晃動累積。
    static let walkStepM = 0.05

    @ObservationIgnored let model: AppModel
    @ObservationIgnored private let collector: ArAlignmentCollector

    private(set) var alignment: ArAlignment?
    private(set) var stationCount = 0
    private(set) var isStill = false
    private(set) var pendingSamples = 0
    private(set) var trackingMessage: String?
    /// 準心目前打到的點(對齊後才有)。
    private(set) var target: LidarPoint?
    /// 準心的射程(公尺);讀不到深度為 nil。對齊前也會更新,方便使用者先試瞄。
    private(set) var rangeM: Double?
    private(set) var isStable = false
    /// 不能記錄的原因;可以記錄為 nil。
    private(set) var blockReason: String?
    /// 離最後一個對齊站後走過的水平距離(公尺)。對齊站更新時歸零。
    private(set) var walkedSinceStationM = 0.0

    var isAligned: Bool { alignment?.isUsable == true }

    @ObservationIgnored private weak var arView: ARView?
    @ObservationIgnored private var fixCancellable: AnyCancellable?
    @ObservationIgnored private var recent: [(t: TimeInterval, p: SIMD3<Double>, range: Double)] = []
    @ObservationIgnored private var walkAnchor: SIMD2<Double>?

    init(model: AppModel) {
        self.model = model
        let origin = model.session.fix.map { Twd97.fromWgs84($0.position) } ?? ProjectedPoint(x: 250_000, y: 2_700_000)
        collector = ArAlignmentCollector(originX: origin.x, originY: origin.y)
        super.init()
    }

    func attach(_ view: ARView) {
        arView = view
        view.session.delegate = self
        view.renderOptions.insert(.disableMotionBlur)
        let config = ARWorldTrackingConfiguration()
        config.worldAlignment = .gravity
        config.planeDetection = [.horizontal, .vertical]
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) { config.frameSemantics.insert(.sceneDepth) }
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.smoothedSceneDepth) { config.frameSemantics.insert(.smoothedSceneDepth) }
        view.session.run(config)
        fixCancellable = model.session.fixEvents
            .receive(on: DispatchQueue.main)
            .sink { [weak self] fix in self?.handleFix(fix) }
    }

    func detach() {
        fixCancellable = nil
        arView?.session.pause()
    }

    func resetAlignment() {
        collector.reset()
        alignment = nil
        stationCount = 0
        target = nil
        walkedSinceStationM = 0
        walkAnchor = nil
    }

    /// ARKit 漂移估計(1 sigma,公尺)。
    var driftSigmaM: Double { LidarPoint.driftSigmaM(walkedM: walkedSinceStationM) }
    var showsWalk: Bool { isAligned && walkedSinceStationM >= Self.showWalkM }
    var needsRealign: Bool { isAligned && walkedSinceStationM >= Self.realignWalkM }

    func finishStationNow() {
        if collector.finishStation() { stationsChanged() }
    }

    /// 目前打到的點換成 WGS84(含正高);不能記錄時回傳 nil。
    func currentGround() -> (ground: LatLon, measurement: LidarMeasurement)? {
        guard blockReason == nil, let p = target, let a = alignment, let g = previewGround() else { return nil }
        return (g, LidarMeasurement(rangeM: p.rangeM, sigmaM: p.sigmaM, alignmentRmsM: a.rmsM, stationCount: a.stationCount,
                                    walkedM: p.walkedM))
    }

    /// 準心打到的點(不論能否記錄),供畫面預覽座標。
    func previewGround() -> LatLon? {
        guard let p = target else { return nil }
        let ll = Twd97.toWgs84(ProjectedPoint(x: collector.origin.x + p.en.x, y: collector.origin.y + p.en.y))
        return LatLon(lonDeg: ll.lonDeg, latDeg: ll.latDeg, altM: p.height)
    }

    // MARK: - ARSessionDelegate

    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let t = frame.timestamp
        let cam = frame.camera.transform
        let state = frame.camera.trackingState
        let hit = Self.centerHit(frame)
        MainActor.assumeIsolated { handleFrame(time: t, camera: cam, tracking: state, hit: hit) }
    }

    /// 畫面中心(= 影像中心)5×5 像素、高可信度深度的中位數 → 相機座標的點與射程。
    nonisolated private static func centerHit(_ frame: ARFrame) -> (world: SIMD3<Float>, range: Float)? {
        guard let depth = frame.smoothedSceneDepth ?? frame.sceneDepth else { return nil }
        let map = depth.depthMap
        CVPixelBufferLockBaseAddress(map, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        let w = CVPixelBufferGetWidth(map), h = CVPixelBufferGetHeight(map)
        guard let base = CVPixelBufferGetBaseAddress(map) else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRow(map)
        var conf: UnsafeMutableRawPointer?
        var confRowBytes = 0
        if let c = depth.confidenceMap {
            CVPixelBufferLockBaseAddress(c, .readOnly)
            conf = CVPixelBufferGetBaseAddress(c)
            confRowBytes = CVPixelBufferGetBytesPerRow(c)
        }
        defer { if let c = depth.confidenceMap { CVPixelBufferUnlockBaseAddress(c, .readOnly) } }
        var values: [Float] = []
        for dy in -2...2 {
            for dx in -2...2 {
                let x = w / 2 + dx, y = h / 2 + dy
                if let conf, conf.load(fromByteOffset: y * confRowBytes + x, as: UInt8.self) < ARConfidenceLevel.high.rawValue { continue }
                let d = base.load(fromByteOffset: y * rowBytes + x * MemoryLayout<Float32>.size, as: Float32.self)
                if d.isFinite, d > 0.1 { values.append(d) }
            }
        }
        guard values.count >= 5 else { return nil }
        let z = values.sorted()[values.count / 2]
        // 影像中心像素的視線(ARKit 相機座標:x 右、y 上、-z 前;影像 v 往下)
        let k = frame.camera.intrinsics
        let res = frame.camera.imageResolution
        let u = Float(res.width) / 2, v = Float(res.height) / 2
        let local = SIMD3<Float>((u - k[2][0]) / k[0][0] * z, -(v - k[2][1]) / k[1][1] * z, -z)
        let world = frame.camera.transform * SIMD4<Float>(local, 1)
        return (SIMD3(world.x, world.y, world.z), simd_length(local))
    }

    private func handleFrame(time t: TimeInterval, camera cam: simd_float4x4, tracking: ARCamera.TrackingState,
                             hit: (world: SIMD3<Float>, range: Float)?) {
        switch tracking {
        case .normal: trackingMessage = nil
        case .notAvailable:
            trackingMessage = String(localized: "AR 追蹤無法使用")
            updateTarget(nil, time: t)
            return
        case .limited(let reason):
            switch reason {
            case .excessiveMotion: trackingMessage = String(localized: "移動太快,請放慢")
            case .insufficientFeatures: trackingMessage = String(localized: "畫面特徵不足,請對準有紋理的地面")
            case .initializing, .relocalizing: trackingMessage = String(localized: "AR 初始化中,請緩慢移動手機")
            @unknown default: trackingMessage = String(localized: "AR 追蹤受限")
            }
            updateTarget(nil, time: t)
            return
        }
        // 天線位置 = 相機位姿 × 槓桿臂(與 AR 放樣相同)
        let s = model.settings
        let antenna = cam * SIMD4<Float>(Float(-s.arAntennaUpM), Float(s.arAntennaRightM), Float(s.arAntennaBackM), 1)
        trackWalk(SIMD2(Double(antenna.x), Double(antenna.z)))
        if collector.feedAr(time: t, x: Double(antenna.x), y: Double(antenna.y), z: Double(antenna.z)) { stationsChanged() }
        isStill = collector.isStill
        pendingSamples = collector.pendingSampleCount
        updateTarget(hit, time: t)
    }

    private func updateTarget(_ hit: (world: SIMD3<Float>, range: Float)?, time t: TimeInterval) {
        guard let hit else {
            recent.removeAll()
            rangeM = nil
            target = nil
            isStable = false
            blockReason = isAligned ? String(localized: "LiDAR 讀不到:對準實體表面,避開玻璃、水面與邊緣") : String(localized: "請先在開闊處完成 AR 對齊")
            return
        }
        recent.append((t, SIMD3<Double>(Double(hit.world.x), Double(hit.world.y), Double(hit.world.z)), Double(hit.range)))
        recent.removeAll { t - $0.t > Self.stableWindowSec }
        let n = Double(recent.count)
        let mean = recent.reduce(SIMD3<Double>(repeating: 0)) { $0 + $1.p } / n
        let range = recent.reduce(0) { $0 + $1.range } / n
        isStable = recent.count >= 5 && recent.allSatisfy { simd_distance($0.p, mean) <= Self.stableToleranceM }
        rangeM = range
        if let a = alignment, a.isUsable {
            target = LidarPoint(alignment: a, arX: mean.x, arY: mean.y, arZ: mean.z, rangeM: range, walkedM: walkedSinceStationM)
        } else {
            target = nil
        }
        blockReason = reason(range: range)
    }

    private func reason(range: Double) -> String? {
        guard isAligned else { return String(localized: "請先在開闊處完成 AR 對齊") }
        if range > Self.maxRangeM { return String(format: String(localized: "太遠了(%.1f m),請靠近到 %.0f m 內"), range, Self.maxRangeM) }
        if !isStable { return String(localized: "請拿穩手機") }
        if let p = target, p.sigmaM > Self.maxSigmaM {
            if driftSigmaM >= p.sigmaM / 2 {
                return String(format: String(localized: "離對齊站太遠(已走 %.0f m),請回開闊處停留 2 秒更新對齊"), walkedSinceStationM)
            }
            return String(format: String(localized: "估計誤差 %.0f cm 太大,請靠近對齊過的區域或重新對齊"), p.sigmaM * 100)
        }
        return nil
    }

    private func handleFix(_ fix: GnssFix) {
        // 傾斜補償時定位是「桿尖上方」的虛擬天線,桿子傾斜時與手機上的實際天線不一致:只用立直時的定位對齊
        if let tilt = fix.tiltDeg, tilt > 3 { return }
        let p = Twd97.fromWgs84(fix.position)
        collector.feedRtk(x: p.x, y: p.y, height: fix.position.altM, isFixed: fix.fixQuality == 4)
        pendingSamples = collector.pendingSampleCount
    }

    /// 累計天線的水平移動距離(遮蔽區續測的漂移估計)。
    private func trackWalk(_ p: SIMD2<Double>) {
        guard let a = walkAnchor else { walkAnchor = p; return }
        let d = simd_distance(p, a)
        guard d >= Self.walkStepM else { return }
        walkedSinceStationM += d
        walkAnchor = p
    }

    private func stationsChanged() {
        walkedSinceStationM = 0
        stationCount = collector.stations.count
        let wasAligned = isAligned
        alignment = collector.alignment
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if !wasAligned, isAligned { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    }
}
