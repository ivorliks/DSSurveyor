import Combine
import Foundation

/// 一顆衛星的星空圖資料:訊號 + 是否被目前定位解算採用(來自同星系 GSA)。
public struct TrackedSatellite: Equatable, Sendable {
    public var signal: SatelliteSignal
    public var inUse: Bool
}

/// 彙整 GSV(可見衛星)+ GSA(採用衛星)成可直接畫 Skyplot 的清單。
///
/// GSV 單句最多 4 顆,累積到 `messageNumber == totalMessages` 才算該星系這一輪收完。
/// 每顆衛星記住最後一次被回報的時間,超過 `gracePeriodMs` 未被回報才移除——
/// 蓋過真實接收器偶發的單輪 GSV 漏報造成的畫面閃爍(2026-09-17 實機回報)。
/// 內部以鎖保護,可由任意執行緒呼叫。
public final class SatelliteTracker {
    private struct Key: Hashable { let constellation: Constellation; let prn: Int }
    private struct Remembered { var signal: SatelliteSignal; var inUse: Bool; var lastSeenMillis: Int64 }

    private static let gracePeriodMs: Int64 = 5_000

    private let clock: () -> Int64
    private let lock = NSLock()
    private var inProgress: [Constellation: [SatelliteSignal]] = [:]
    private var remembered: [Key: Remembered] = [:]
    private var inUseIds: [Constellation: Set<Int>] = [:]

    private let subject = CurrentValueSubject<[TrackedSatellite], Never>([])
    public var satellites: [TrackedSatellite] { subject.value }
    public var satellitesPublisher: AnyPublisher<[TrackedSatellite], Never> { subject.eraseToAnyPublisher() }

    /// 收到過至少一句能判斷出具體星系的 GSA 才是 true。
    public private(set) var hasGsaData = false

    public init(clock: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) {
        self.clock = clock
    }

    public func handle(_ gsv: Gsv) {
        lock.lock(); defer { lock.unlock() }
        if gsv.messageNumber <= 1 { inProgress[gsv.constellation] = [] }
        inProgress[gsv.constellation, default: []].append(contentsOf: gsv.satellites)
        guard gsv.messageNumber >= gsv.totalMessages else { return }
        let completed = inProgress.removeValue(forKey: gsv.constellation) ?? []
        let now = clock()
        let inUse = inUseIds[gsv.constellation] ?? []
        for signal in completed {
            remembered[Key(constellation: gsv.constellation, prn: signal.prn)] =
                Remembered(signal: signal, inUse: inUse.contains(signal.prn), lastSeenMillis: now)
        }
        publish()
    }

    public func handle(_ gsa: Gsa) {
        lock.lock(); defer { lock.unlock() }
        if gsa.constellation != .unknown { hasGsaData = true }
        let ids = Set(gsa.satelliteIds.filter { $0 > 0 })
        inUseIds[gsa.constellation] = ids
        // 已記住的衛星立刻更新 in-use 標記,不用等下一輪 GSV。
        for (key, entry) in remembered where key.constellation == gsa.constellation {
            remembered[key]?.inUse = ids.contains(entry.signal.prn)
        }
        publish()
    }

    private static func order(_ c: Constellation) -> Int { Constellation.allCases.firstIndex(of: c) ?? 0 }

    private func publish() {
        let now = clock()
        remembered = remembered.filter { now - $0.value.lastSeenMillis <= Self.gracePeriodMs }
        // 固定排序(星系、PRN):字典順序不固定,內容沒變也會被當成「不同」而觸發畫面更新。
        let list = remembered.map { (key: $0.key, sat: TrackedSatellite(signal: $0.value.signal, inUse: $0.value.inUse)) }
            .sorted { (Self.order($0.key.constellation), $0.key.prn) < (Self.order($1.key.constellation), $1.key.prn) }
            .map(\.sat)
        if list != subject.value { subject.send(list) }
    }
}

/// 衛星數統計(手簿常見的「已用/可見」與各星系分項,例如 G8+R5+C15+E8)。
public struct SatelliteSummary: Equatable, Sendable {
    public struct Group: Equatable, Sendable {
        public var constellation: Constellation
        public var used: Int
        public var visible: Int
    }

    public var used: Int
    public var visible: Int
    /// 依 `Constellation.allCases` 順序,只含有可見衛星的星系。
    public var groups: [Group]

    public init(_ satellites: [TrackedSatellite]) {
        groups = Constellation.allCases.compactMap { c in
            let sats = satellites.filter { $0.signal.constellation == c }
            return sats.isEmpty ? nil : Group(constellation: c, used: sats.filter(\.inUse).count, visible: sats.count)
        }
        used = groups.reduce(0) { $0 + $1.used }
        visible = groups.reduce(0) { $0 + $1.visible }
    }

    /// 已用衛星的星系分項,例如 "G8+R5+C15+E8";沒有已用衛星回傳空字串。
    public var usedBreakdown: String {
        groups.filter { $0.used > 0 }.map { "\($0.constellation.code)\($0.used)" }.joined(separator: "+")
    }
}
