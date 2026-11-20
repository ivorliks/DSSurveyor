import SwiftUI

@main
struct DsMapApp: App {
    /// 不支援的機型不建立 `AppModel`(不連儀器、不連 NTRIP)。
    @State private var model: AppModel?

    init() {
        _model = State(initialValue: DeviceSupport.hasLidar ? AppModel() : nil)
    }

    var body: some Scene {
        WindowGroup {
            if let model {
                MainTabView(model: model)
            } else {
                UnsupportedDeviceView()
            }
        }
    }
}
