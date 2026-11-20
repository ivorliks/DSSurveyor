import ARKit
import Combine
import CoordSys
import Gnss
import Observation
import RealityKit
import Survey
import UIKit

/// AR 放樣的狀態與場景:把 ARKit 相機位姿換算成天線位置餵給 `ArAlignmentCollector`,
/// 對齊可用後在目標處放樁位、地面畫導引線。公分級判定仍以 RTK 讀數為準,AR 只負責帶路。
@MainActor
@Observable
final class ArStakeoutController: NSObject, ARSessionDelegate {
    @ObservationIgnored let model: AppModel
    @ObservationIgnored private let collector: ArAlignmentCollector

    private(set) var alignment: ArAlignment?
    private(set) var stationCount = 0
    private(set) var isStill = false
    private(set) var pendingSamples = 0
    /// ARKit 追蹤狀態不佳時的提示;正常為 nil。
    private(set) var trackingMessage: String?
    /// 樁位在畫面上的位置;不在畫面內為 nil(此時看 `offscreenAngleRad`)。
    private(set) var stakeScreenPoint: CGPoint?
    /// 目標在畫面外時,指向目標的方向(弧度,0 = 畫面正上方,順時針為正)。
    private(set) var offscreenAngleRad: Double?
    /// 相機前方在測量座標的方位角(度,北 = 0 順時針);對齊後才有。
    private(set) var cameraHeadingDeg: Double?

    var isAligned: Bool { alignment?.isUsable == true }

    @ObservationIgnored private weak var arView: ARView?
    @ObservationIgnored private let anchor = AnchorEntity(world: .zero)
    @ObservationIgnored private var stake = Entity()
    @ObservationIgnored private var line = ModelEntity()
    @ObservationIgnored private var fixCancellable: AnyCancellable?
    @ObservationIgnored private var lastAntenna: SIMD3<Float>?
    @ObservationIgnored private var snappedGround: (target: SIMD2<Float>, y: Float)?
    @ObservationIgnored private var frameCount = 0

    init(model: AppModel) {
        self.model = model
        let origin = model.stakeout.target.map { Twd97.fromWgs84($0.current) } ?? ProjectedPoint(x: 250_000, y: 2_700_000)
        collector = ArAlignmentCollector(originX: origin.x, originY: origin.y)
        super.init()
    }

    // MARK: - 啟動/結束

    func attach(_ view: ARView) {
        arView = view
        view.session.delegate = self
        view.renderOptions.insert(.disableMotionBlur)
        buildScene(in: view)

        let config = ARWorldTrackingConfiguration()
        config.worldAlignment = .gravity
        config.planeDetection = [.horizontal]
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) { config.sceneReconstruction = .mesh }
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) { config.frameSemantics.insert(.sceneDepth) }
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
        snappedGround = nil
        stake.isEnabled = false
        line.isEnabled = false
    }

    /// 使用者手動結束目前停留站(不必等到走動)。
    func finishStationNow() {
        if collector.finishStation() { stationsChanged() }
    }

    // MARK: - ARSessionDelegate

    nonisolated func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let t = frame.timestamp
        let cam = frame.camera.transform
        let state = frame.camera.trackingState
        MainActor.assumeIsolated { handleFrame(time: t, camera: cam, tracking: state) }
    }

    private func handleFrame(time t: TimeInterval, camera cam: simd_float4x4, tracking: ARCamera.TrackingState) {
        switch tracking {
        case .normal: trackingMessage = nil
        case .notAvailable: trackingMessage = String(localized: "AR 追蹤無法使用"); return
        case .limited(let reason):
            switch reason {
            case .excessiveMotion: trackingMessage = String(localized: "移動太快,請放慢")
            case .insufficientFeatures: trackingMessage = String(localized: "畫面特徵不足,請對準有紋理的地面")
            case .initializing, .relocalizing: trackingMessage = String(localized: "AR 初始化中,請緩慢移動手機")
            @unknown default: trackingMessage = String(localized: "AR 追蹤受限")
            }
            return
        }

        // 天線位置 = 相機位姿 × 槓桿臂。ARKit 相機座標:x = 手機頂端的反方向、y = 螢幕右側、z = 朝使用者。
        let s = model.settings
        let antenna4 = cam * SIMD4<Float>(Float(-s.arAntennaUpM), Float(s.arAntennaRightM), Float(s.arAntennaBackM), 1)
        let antenna = SIMD3<Float>(antenna4.x, antenna4.y, antenna4.z)
        lastAntenna = antenna

        if collector.feedAr(time: t, x: Double(antenna.x), y: Double(antenna.y), z: Double(antenna.z)) { stationsChanged() }
        isStill = collector.isStill
        pendingSamples = collector.pendingSampleCount

        if let a = alignment {
            // 相機前方(-z)投影到水平面,轉成測量座標方位角
            let fwd = Planar(Double(-cam.columns.2.x), Double(cam.columns.2.z))
            if fwd.length > 1e-3 {
                let r = a.yawDeg * .pi / 180
                let e = cos(r) * fwd.x - sin(r) * fwd.y, n = sin(r) * fwd.x + cos(r) * fwd.y
                var h = atan2(e, n) * 180 / .pi
                if h < 0 { h += 360 }
                cameraHeadingDeg = h
            }
        }

        frameCount += 1
        updateScene(camera: cam, antenna: antenna)
    }

    private func handleFix(_ fix: GnssFix) {
        // 傾斜補償時定位是「桿尖上方」的虛擬天線,桿子傾斜時與手機上的實際天線不一致:只用立直時的定位對齊
        if let tilt = fix.tiltDeg, tilt > 3 { return }
        let p = Twd97.fromWgs84(fix.position)
        collector.feedRtk(x: p.x, y: p.y, height: fix.position.altM, isFixed: fix.fixQuality == 4)
        pendingSamples = collector.pendingSampleCount
    }

    private func stationsChanged() {
        stationCount = collector.stations.count
        let wasAligned = isAligned
        alignment = collector.alignment
        snappedGround = nil
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if !wasAligned, isAligned { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    }

    // MARK: - 場景

    private func buildScene(in view: ARView) {
        let orange = SimpleMaterial(color: .systemOrange, isMetallic: false)
        let pole = ModelEntity(mesh: .generateBox(width: 0.03, height: 1.2, depth: 0.03), materials: [orange])
        pole.position.y = 0.6
        let head = ModelEntity(mesh: .generateSphere(radius: 0.06), materials: [orange])
        head.position.y = 1.2
        let disc = ModelEntity(mesh: .generatePlane(width: 0.4, depth: 0.4, cornerRadius: 0.2),
                               materials: [UnlitMaterial(color: UIColor.systemOrange.withAlphaComponent(0.45))])
        disc.position.y = 0.003
        stake.addChild(pole); stake.addChild(head); stake.addChild(disc)
        stake.isEnabled = false

        line = ModelEntity(mesh: .generateBox(width: 0.03, height: 0.004, depth: 1),
                           materials: [UnlitMaterial(color: UIColor.systemBlue.withAlphaComponent(0.85))])
        line.isEnabled = false

        anchor.addChild(stake)
        anchor.addChild(line)
        view.scene.addAnchor(anchor)
    }

    private func updateScene(camera cam: simd_float4x4, antenna: SIMD3<Float>) {
        guard let a = alignment, a.isUsable, let target = model.stakeout.target else {
            stake.isEnabled = false; line.isEnabled = false
            stakeScreenPoint = nil; offscreenAngleRad = nil
            return
        }
        let p = Twd97.fromWgs84(target.current)
        let ar = a.toAr(Planar(p.x - collector.origin.x, p.y - collector.origin.y))
        let xz = SIMD2<Float>(Float(ar.x), Float(-ar.y))

        // 樁位高度:有設計高用設計高,否則用使用者目前腳下的高度;LiDAR 偵測到地面時貼齊實際地面。
        let pole = Float(model.groundOffsetM)
        let userGroundY = antenna.y - pole
        let guessY = target.designHeightM.map { Float($0 - a.heightOffset) } ?? userGroundY
        if frameCount % 15 == 0 { snapToGround(xz: xz, guessY: guessY) }
        let groundY = snappedGround.flatMap { simd_distance($0.target, xz) < 0.05 ? $0.y : nil } ?? guessY

        let stakePos = SIMD3<Float>(xz.x, groundY, xz.y)
        stake.position = stakePos
        stake.isEnabled = true

        let from = SIMD3<Float>(antenna.x, userGroundY, antenna.z)
        let length = simd_distance(SIMD2(from.x, from.z), xz)
        if length > 0.05 {
            line.isEnabled = true
            line.position = (from + SIMD3(stakePos.x, userGroundY, stakePos.z)) / 2
            line.scale = SIMD3(1, 1, length)
            line.look(at: SIMD3(stakePos.x, userGroundY, stakePos.z), from: line.position, relativeTo: nil)
        } else {
            line.isEnabled = false
        }

        updateScreenPosition(world: stakePos + SIMD3(0, 0.6, 0), camera: cam)
    }

    /// 從目標上方往下打一條射線,命中 LiDAR/平面估計的地面就用它的高度(與預估差超過 1 m 視為誤判)。
    private func snapToGround(xz: SIMD2<Float>, guessY: Float) {
        guard let session = arView?.session else { return }
        let query = ARRaycastQuery(origin: SIMD3(xz.x, guessY + 1.5, xz.y), direction: SIMD3(0, -1, 0),
                                   allowing: .estimatedPlane, alignment: .horizontal)
        if let hit = session.raycast(query).first {
            let y = hit.worldTransform.columns.3.y
            if abs(y - guessY) < 1 { snappedGround = (xz, y) }
        }
    }

    private func updateScreenPosition(world: SIMD3<Float>, camera cam: simd_float4x4) {
        guard let view = arView else { return }
        let local = cam.inverse * SIMD4<Float>(world, 1)
        let inFront = local.z < 0
        if inFront, let pt = view.project(world), view.bounds.insetBy(dx: 24, dy: 24).contains(pt) {
            stakeScreenPoint = pt
            offscreenAngleRad = nil
        } else {
            stakeScreenPoint = nil
            // 直拿時:畫面右 = 相機 +y、畫面上 = 相機 -x
            offscreenAngleRad = atan2(Double(local.y), Double(-local.x))
        }
    }
}
