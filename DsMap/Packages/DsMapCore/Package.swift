// swift-tools-version: 6.0
import PackageDescription

// 對應 DtMapKt 的 core:* 模組(instrument-bt/usb、wmts、map-render 屬平台相關,放在 App 內)。
let package = Package(
    name: "DsMapCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "DsMapCore", targets: ["CoordSys", "MapModel", "Gnss", "Survey", "Rtcm", "Ntrip", "GisIO", "Stonex"]),
    ],
    // DWG / DXF 解析核心(DsCAD,自有程式碼):本機路徑引用,與 DSSurveyor 同在 ClaudeAI 資料夾下。
    dependencies: [
        .package(path: "../../../../Dwgviewer"),
    ],
    targets: [
        .target(name: "CoordSys"),
        .target(name: "MapModel", dependencies: ["CoordSys"]),
        .target(name: "Gnss", dependencies: ["CoordSys"]),
        .target(name: "Survey", dependencies: ["CoordSys", "Gnss"]),
        .target(name: "Rtcm", dependencies: ["CoordSys"]),
        .target(name: "Ntrip", dependencies: ["Gnss"]),
        .target(name: "GisIO", dependencies: ["CoordSys", "MapModel", "Survey", .product(name: "DwgView", package: "Dwgviewer")]),
        // Stonex 接收機指令(GET/SET/GETALL,@GNSS 回覆,@GERTCM 轉送的座標轉換參數)
        .target(name: "Stonex"),
        // 開發用:解析錄下的 .rtcm 檔(tools/ntrip_capture.py 的輸出),不進 App。
        .executableTarget(name: "RtcmDump", dependencies: ["Rtcm", "CoordSys"]),

        .testTarget(name: "CoordSysTests", dependencies: ["CoordSys"]),
        .testTarget(name: "MapModelTests", dependencies: ["MapModel", "CoordSys"]),
        .testTarget(name: "GnssTests", dependencies: ["Gnss", "CoordSys"]),
        .testTarget(name: "SurveyTests", dependencies: ["Survey", "CoordSys", "Gnss"]),
        .testTarget(name: "RtcmTests", dependencies: ["Rtcm", "CoordSys"]),
        .testTarget(name: "NtripTests", dependencies: ["Ntrip", "Gnss"]),
        .testTarget(name: "StonexTests", dependencies: ["Stonex"]),
        .testTarget(name: "GisIOTests", dependencies: ["GisIO", "CoordSys", "MapModel", "Survey", .product(name: "DwgView", package: "Dwgviewer")],
                    resources: [.copy("Fixtures")]),
    ],
    swiftLanguageModes: [.v5]
)
