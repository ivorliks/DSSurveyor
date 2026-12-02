# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

DSSurveyor(顯示名「DS量測幫手」)是 DsMap(iOS)的 fork,加上 Stonex 接收機(Wi-Fi、傾斜補償、@GERTCM)、AR 放樣與 LiDAR 打點、
CAD(DXF/DWG)匯入、自訂座標系統與 Cube-a `.SP`、RTCM 1025 廣播座標、專案管理。Swift + SwiftUI,iOS 17+,iPhone only(需要 ARKit)。
回覆與說明以繁體中文為主;UI 原文是繁體中文,英文是翻譯。

資料夾與 target 仍叫 `DsMap`(沿用 fork 前的名稱),實際專案在 `DsMap/` 底下。

## 指令

`~/Documents` 的檔案帶擴充屬性,建置輸出放在這裡會讓 codesign 或 `swift test` 失敗,一律放到 Documents 之外。

```bash
cd DsMap

# 核心套件測試(macOS,不需模擬器)
cd Packages/DsMapCore && swift test --scratch-path /private/tmp/dssurveyor-core
#   CAD 批次報告(預設略過):CAD_SAMPLES_DIR=<DWG/DXF 資料夾> swift test ... --filter CadSamplesTests

# App 測試(iOS 模擬器)
xcodebuild test -project DsMap.xcodeproj -scheme DsMap \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro' -derivedDataPath /private/tmp/dssurveyor-sim-dd

# 裝到實機(自動選已連線的那台;個人團隊 9NQQ58NDNV、Bundle ID com.formosatrend.measure.dev)
tools/dev-install.sh [--device <名稱|UDID>] [--console] [--list]
```

- 正式設定:公司團隊 `HB99UB4Q3G`、`com.formosatrend.measure`。Bundle ID 不得與 DsMap 相同或相關。
- **`project.pbxproj` 是手動維護的**(`project.yml` 只當參考,和 pbxproj 不保證一致,不要用 xcodegen 重新產生)。
  新增 .swift 檔要自己加進 pbxproj 的 PBXBuildFile、PBXFileReference、群組與 Sources 四處,放在同資料夾既有檔案旁邊。
- **DWG 解析核心 Dwgviewer** 由 `Packages/DsMapCore/Package.swift` 從 GitHub 固定 commit 引用
  (`git@github.com:ivorliks/Dwgviewer.git`,目前是 `geometry-api` 分支 f9905dc,標籤 `geometry-api-1`)。
  第一次編譯需要網路與 GitHub SSH 金鑰。要邊改 Dwgviewer 邊測時,暫時換回 `.package(path:)`,推上去後再更新 commit。

### 在地化

1. 以 `SWIFT_EMIT_LOC_STRINGS=YES` 做一次 **clean** build(增量建置會漏抓沒重新編譯的檔案)。
2. 新字串的英文加進 `tools/l10n_en.json`,再 `python3 tools/l10n.py <DerivedData> --write` 寫進 `DsMap/Resources/Localizable.xcstrings`。
   `--write` 不會覆寫已存在的翻譯;要改既有翻譯就直接改 xcstrings。
3. 英文格式符必須與中文 key 一致,不可用 `%1$@` 這種位置參數(`LocalizationTests` 會擋)。
- `Info.plist` 的權限說明翻譯在 `DsMap/Resources/InfoPlist.xcstrings`;改 Info.plist 時 `project.yml` 一併改。

## 架構

- **`Packages/DsMapCore`**:純邏輯 SwiftPM 套件,可在 macOS 測試。target:`CoordSys`(含自訂系統、`.SP`)、`Gnss`、`Survey`、
  `Rtcm`(1021/1023/1025)、`Ntrip`、`GisIO`(CSV/SHP/KML/MIF/PAR/DXF/DWG)、`Stonex`(指令佇列、`@GEINS`、`@GERTCM` 解多工)、
  `RtcmDump`(開發用,解析錄下的 .rtcm)。
- **`DsMap/`**:App 層。`AppModel` 只在 `DsMapApp` 建立一次,持有所有 store;`GnssSession` 管儀器連線(BLE / Wi-Fi TCP /
  內建 / Demo)、NTRIP 與廣播座標;`RecordingCoordinator` 管記錄流程;`StonexController` 在 Wi-Fi 連線時負責握手與傾斜補償。
- 執行緒:`@Observable` 狀態只在主執行緒;NTRIP、TCP、Stonex 解析各有背景序列佇列,結果送回主執行緒。
  `RtcmTransformTracker` 有鎖,可跨執行緒。
- 專案資料在 `Documents/Projects/<項目名>/`,每個資料庫一個 JSON。存檔一律經過 `SaveHealth.write`
  (`Support/SaveHealth.swift`):失敗時主畫面常駐紅色警告並可重試。不要再用 `try? data.write`。
  讀檔用 `ProjectFileGuard.decode`:解不開就先改名 `.corrupt-<時間>` 備份,避免被空清單覆蓋。
- 外接接收機連線時,`BackgroundKeepAlive` 以最低精度背景定位讓 App 在背景繼續執行(設定可關;Info.plist 已宣告 `location` 背景模式)。

## 約定

- CAD 匯入:關閉或凍結的圖層一律不匯入(DXF 與 DWG 一致)。**改變匯入結果的修改要遞增 `GisLayerLoader.rulesVersion`**,否則圖層快取會沿用舊結果。
- CSV 欄位:前 12 欄對照 dtMap/xMap 格式,之後是本 App 附加的選填欄位(`CorrX…Tilt,CoordSys`)。新欄位只能加在最後,讀取以欄名對應。
- 原始碼與測試不得寫死主機、帳號或密碼;NTRIP 與接收機密碼存 Keychain。
- 除錯記錄用 `dlog(...)`。Swift 5 語言模式。

## 與 DsMap 的關係(2026-12 決定:正式分家,暫不合併)

DsMap(`ivorliks/DsMap_IOS`)與本 repo 各有一份 `DsMapCore`,已分岔,**不要整檔互相複製**。修正共用邏輯(NMEA、NTRIP、RTCM、
座標、CSV、平均、放樣)時,兩邊各自檢查是否也需要修。2026-12-02 比對結果:

- 只在 DsMap:`CloudSync` target、`Ntrip/NtripProblem.swift`、`Survey/SurveyPhoto.swift`
- 只在 DSSurveyor:`Stonex`、`RtcmDump`、`CoordSys` 的自訂座標系統(`CoordinateSystem`、`Ellipsoid`、`TransverseMercator`、`CubeSpFile`)、
  `Rtcm1025Decoder`、`BroadcastParamLog`、`Survey/ArAlignment`、`Survey/CadModel`
- 兩邊都有但內容不同(23 檔):`Twd97`、`CsvIo`、`DxfIo`、`DwgIo`、`CadParse`、`GisImport`、`GnssFix`、`GnssPositionTracker`、
  NMEA 解析、`SatelliteTracker`、`NtripClient`、`NtripConfig`、RTCM 解碼與 `RtcmTransformTracker`、`LocalizationCalculator`、
  `PointAverager`、放樣計算、`SurveyPoint`
