import Combine
import CoreLocation
import CoordSys
import Foundation
import Gnss

/// 手機內建定位當儀器來源。CoreLocation 沒有衛星/NMEA 資料,所以把每筆 `CLLocation`
/// 合成成 NMEA GGA+RMC 餵進同一條解析管線(沿用 Android 版的設計)。
/// 手機晶片為消費級單頻,fixQuality 固定 1(單點);衛星數與星空圖無資料。
final class LocationReceiverLink: NSObject, ReceiverLink, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private let stateSubject = CurrentValueSubject<LinkState, Never>(.disconnected)
    private let incomingSubject = PassthroughSubject<Data, Never>()

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.activityType = .otherNavigation
    }

    var state: LinkState { stateSubject.value }
    var statePublisher: AnyPublisher<LinkState, Never> { stateSubject.eraseToAnyPublisher() }
    var incoming: AnyPublisher<Data, Never> { incomingSubject.eraseToAnyPublisher() }

    func connect() async {
        await MainActor.run {
            stateSubject.send(.connecting)
            switch manager.authorizationStatus {
            case .notDetermined:
                manager.requestWhenInUseAuthorization()
            case .authorizedWhenInUse, .authorizedAlways:
                manager.startUpdatingLocation()
            default:
                stateSubject.send(.failed)
            }
        }
    }

    /// 內建定位是唯讀來源,無法注入 RTCM。
    func write(_ data: Data) {}

    func disconnect() {
        manager.stopUpdatingLocation()
        stateSubject.send(.disconnected)
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard stateSubject.value == .connecting else { return }
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways: manager.startUpdatingLocation()
        case .denied, .restricted: stateSubject.send(.failed)
        default: break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last, loc.horizontalAccuracy >= 0 else { return }
        stateSubject.send(.receiving)
        let fix = GnssFix(
            position: LatLon(lonDeg: loc.coordinate.longitude, latDeg: loc.coordinate.latitude, altM: loc.verticalAccuracy >= 0 ? loc.altitude : 0),
            fixQuality: 1,
            satelliteCount: 0,
            hdop: 1.0,
            speedKmh: max(0, loc.speed) * 3.6,
            headingDeg: loc.course >= 0 ? loc.course : 0,
            timestampMillis: Int64(loc.timestamp.timeIntervalSince1970 * 1000)
        )
        let text = NmeaFormatter.buildGga(fix) + "\r\n" + NmeaFormatter.buildRmc(fix) + "\r\n"
        incomingSubject.send(Data(text.utf8))
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        dlog("LOC", "定位錯誤 \(error.localizedDescription)")
    }
}
