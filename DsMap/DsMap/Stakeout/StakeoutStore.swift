import CoordSys
import Foundation
import Observation
import Survey

/// 目前的放樣目標,存 UserDefaults(重開 App 後保留)。沒有設定時為 nil——
/// 不放任何示範用預設目標(Android 版曾預設台北 101,導致模式徽章一直卡在放樣)。
@Observable
final class StakeoutStore {
    private static let key = "stakeout_target"
    @ObservationIgnored private let defaults: UserDefaults

    private(set) var target: StakeoutTarget?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key) {
            target = try? JSONDecoder().decode(StakeoutTarget.self, from: data)
        }
    }

    func setPoint(name: String, at position: LatLon, pointID: UUID? = nil, designHeightM: Double? = nil) {
        set(StakeoutTarget.point(name: name, at: position, pointID: pointID, designHeightM: designHeightM))
    }

    /// 線/面放樣:頂點不足(線 < 2、面 < 3)不設定。
    func setRoute(name: String, vertices: [LatLon], mode: StakeoutMode) {
        let minimum = mode == .polygon ? 3 : 2
        guard vertices.count >= minimum else { return }
        set(StakeoutTarget(name: name, mode: mode, vertices: vertices))
    }

    func advance(by delta: Int) {
        guard var t = target else { return }
        t.advance(by: delta)
        set(t)
    }

    func clear() { set(nil) }

    private func set(_ t: StakeoutTarget?) {
        target = t
        if let t, let data = try? JSONEncoder().encode(t) {
            defaults.set(data, forKey: Self.key)
        } else {
            defaults.removeObject(forKey: Self.key)
        }
    }
}
