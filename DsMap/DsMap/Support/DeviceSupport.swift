import ARKit
import SwiftUI

/// 只支援具 LiDAR 的 iPhone(iPhone 12 Pro 以後的 Pro 系列):AR 放樣以 LiDAR 場景深度把樁位貼合地面。
/// App Store 無法以 LiDAR 篩選機型(`UIRequiredDeviceCapabilities` 只到 `arkit`),所以啟動時再檢查一次。
enum DeviceSupport {
    static var hasLidar: Bool {
        #if targetEnvironment(simulator)
        return true // 模擬器沒有 ARKit,開發時放行
        #else
        return ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh)
        #endif
    }
}

/// 不支援的機型顯示說明,不進入主畫面。
struct UnsupportedDeviceView: View {
    var body: some View {
        ContentUnavailableView {
            Label("不支援此裝置", systemImage: "iphone.slash")
        } description: {
            Text("DSSurveyor 需要具備 LiDAR 光達的 iPhone(iPhone 12 Pro、12 Pro Max 及之後的 Pro 系列)。")
        }
    }
}
