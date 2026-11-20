#!/bin/bash
# 日常開發:建置並安裝到接上的 iPhone,可選擇附帶 console。
#
# 專案預設使用公司團隊 + com.datasurpass.dsmap(給 TestFlight),但手機 UDID 尚未註冊到公司開發者帳號,
# 無法產生開發描述檔;所以日常開發改以命令列覆寫成個人團隊 + 舊 Bundle ID(手機上既有的測試資料也保留在那個 App)。
# 用法: tools/dev-install.sh [--ipad] [--console]   (--ipad 改裝到 iPad mini,個人團隊會自動註冊該裝置)
set -euo pipefail
cd "$(dirname "$0")/.."
DEVICE_UDID=00008020-00095DDE21F0002E          # xcodebuild 用的硬體 UDID
DEVICE_CORE_ID=328EFBDE-5D7F-5A35-972A-E52B0652425B   # devicectl 用的 CoreDevice ID
DD=/private/tmp/dsmap-dd                        # 建置輸出必須在 Documents 之外(Finder 擴充屬性會讓 codesign 失敗)
DEV_BUNDLE_ID=com.dsmap.DsMap
if [ "${1:-}" = "--ipad" ]; then
  DEVICE_UDID=00008130-00042C541120001C; DEVICE_CORE_ID=$DEVICE_UDID   # iPad mini (A17 Pro);devicectl 也接受 UDID
  shift
fi

xattr -cr DsMap Packages/DsMapCore/Sources 2>/dev/null || true
xcodebuild -project DsMap.xcodeproj -scheme DsMap -destination "id=$DEVICE_UDID" -derivedDataPath "$DD" \
  -allowProvisioningUpdates DEVELOPMENT_TEAM=9NQQ58NDNV PRODUCT_BUNDLE_IDENTIFIER=$DEV_BUNDLE_ID build | tail -3
xcrun devicectl device install app --device "$DEVICE_CORE_ID" "$DD/Build/Products/Debug-iphoneos/DsMap.app"
if [ "${1:-}" = "--console" ]; then
  xcrun devicectl device process launch --device "$DEVICE_CORE_ID" --terminate-existing --console "$DEV_BUNDLE_ID"
else
  xcrun devicectl device process launch --device "$DEVICE_CORE_ID" --terminate-existing "$DEV_BUNDLE_ID"
fi
