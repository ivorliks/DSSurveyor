import SwiftUI

/// 定位品質的文字與燈號顏色(沿用 Android 版慣例):
/// 0/其他=灰(無定位),1=紅(單點),2=橘(DGPS),5=黃(RTK Float),4=綠(RTK Fixed)。
enum FixQuality {
    static func label(_ q: Int?) -> String {
        switch q {
        case 4: return String(localized: "RTK 固定")
        case 5: return String(localized: "RTK 浮動")
        case 2: return "DGPS"
        case 1: return String(localized: "單點")
        default: return String(localized: "無定位")
        }
    }

    static func color(_ q: Int?) -> Color {
        switch q {
        case 4: return .green
        case 5: return .yellow
        case 2: return .orange
        case 1: return .red
        default: return .gray
        }
    }
}
