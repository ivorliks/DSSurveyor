import CoordSys
import MapKit

/// 交給系統(Apple 地圖)導航到目的地。Android 版用 Google 地圖深層連結;iOS 一定有 Apple 地圖,不需檢查是否安裝。
enum NavigationLauncher {
    @MainActor
    static func open(to position: LatLon, name: String) {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: position.latDeg, longitude: position.lonDeg)))
        item.name = name
        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeDriving])
    }
}
