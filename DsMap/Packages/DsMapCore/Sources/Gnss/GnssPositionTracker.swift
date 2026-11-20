import Combine
import CoordSys
import Foundation

/// 串接 `ReceiverLink` 原始位元組與 NMEA 解析,產出 `GnssFix`。
/// 座標/品質以最新 GGA 為準;航向速度優先取最新 RMC,接收器不送 RMC 時退回 VTG。
public final class GnssPositionTracker {
    private let link: ReceiverLink
    private let splitter = NmeaLineSplitter()
    private let lock = NSLock()
    private var cancellable: AnyCancellable?
    private var stateCancellable: AnyCancellable?

    private var lastSpeedKmh = 0.0
    private var lastHeadingDeg = 0.0
    private var lastGst: Gst?
    private var lastGsa: Gsa?
    /// GST 與 GGA 的 UTC 時間相差超過此值就不採用(接收機停送 GST 時不沿用舊精度)。
    private static let gstMaxAgeMillis: Int64 = 2_000

    private let fixSubject = CurrentValueSubject<GnssFix?, Never>(nil)
    public var fix: GnssFix? { fixSubject.value }
    public var fixPublisher: AnyPublisher<GnssFix?, Never> { fixSubject.eraseToAnyPublisher() }

    /// 星空圖資料(GSV+GSA),與 `fix` 獨立;接收器沒送 GSV 就一直是空清單。
    public let satelliteTracker = SatelliteTracker()
    public var satellites: [TrackedSatellite] { satelliteTracker.satellites }
    public var hasGsaData: Bool { satelliteTracker.hasGsaData }

    public init(link: ReceiverLink) {
        self.link = link
    }

    public func start() {
        guard cancellable == nil else { return }
        cancellable = link.incoming.sink { [weak self] data in
            self?.ingest(data)
        }
        // 自動重連:丟掉上一條連線殘留的半句,不讓它接上新連線的資料。
        stateCancellable = link.statePublisher.sink { [weak self] state in
            guard let self, state == .connecting else { return }
            self.lock.lock(); defer { self.lock.unlock() }
            self.splitter.reset()
        }
    }

    public func stop() {
        cancellable?.cancel()
        cancellable = nil
        stateCancellable?.cancel()
        stateCancellable = nil
        lock.lock(); defer { lock.unlock() }
        splitter.reset()
    }

    private func ingest(_ data: Data) {
        lock.lock()
        let lines = splitter.append(data)
        lock.unlock()
        for line in lines {
            if let sentence = NmeaParser.parse(line) { handle(sentence) }
        }
    }

    private func handle(_ sentence: NmeaSentence) {
        switch sentence {
        case .rmc(let s):
            lastSpeedKmh = s.speedKmh
            lastHeadingDeg = s.headingDeg
        case .vtg(let s):
            lastSpeedKmh = s.speedKmh
            lastHeadingDeg = s.headingTrueDeg
        case .gst(let s):
            lastGst = s
        case .gga(let s):
            let gst = lastGst.flatMap { abs($0.utcTimeMillis - s.utcTimeMillis) <= Self.gstMaxAgeMillis ? $0 : nil }
            fixSubject.send(GnssFix(
                position: LatLon(lonDeg: s.lon, latDeg: s.lat, altM: s.altitudeM),
                fixQuality: s.fixQuality,
                satelliteCount: s.satelliteCount,
                hdop: s.hdop,
                speedKmh: lastSpeedKmh,
                headingDeg: lastHeadingDeg,
                differentialAgeSec: Double(s.differentialAgeSec),
                timestampMillis: s.utcTimeMillis,
                horizontalErrorM: gst.map { ($0.errorLatM * $0.errorLatM + $0.errorLonM * $0.errorLonM).squareRoot() },
                verticalErrorM: gst?.errorHeightM,
                pdop: lastGsa?.pdop,
                vdop: lastGsa?.vdop,
                geoidSeparationM: s.geoidalSeparationM
            ))
        case .gsv(let s): satelliteTracker.handle(s)
        case .gsa(let s):
            if s.pdop > 0 { lastGsa = s }
            satelliteTracker.handle(s)
        case .zda: break
        }
    }
}
