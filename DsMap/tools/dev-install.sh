#!/bin/bash
# 日常開發:建置並安裝到接上的 iPhone / iPad,可選擇附帶 console。
#
# 專案預設使用公司團隊 + com.formosatrend.measure(給 TestFlight),但測試機 UDID 尚未註冊到公司開發者帳號,
# 無法產生開發描述檔;所以日常開發改以命令列覆寫成個人團隊 + 開發用 Bundle ID。
# 開發用 ID 刻意與 DsMap 不同,兩個 App 可同時裝在同一支手機,互不覆蓋。
#
# 用法: tools/dev-install.sh [--device <名稱|UDID>] [--team <團隊 ID>] [--console] [--list]
#   --device  指定裝置:UDID、CoreDevice ID,或名稱的一部分(不分大小寫)。
#             不指定時自動選「目前已連線」的唯一一台實機;有多台連線時列出清單,請用 --device 指定。
#             名稱相同的多台裝置(例如兩支「Ivor的iPhone」)優先選已連線的那台。
#   --team    簽署團隊(預設個人團隊 9NQQ58NDNV)。
#   --console 啟動後附帶 console(看 dlog 輸出,Ctrl-C 結束)。
#   --list    只列出可用的實機。
#
# 權限(entitlements):個人團隊不支援部分權限(例如 Hotspot:App 內一鍵連接收機 Wi-Fi 熱點),
# 直接建置會無法產生描述檔。用個人團隊時會自動以「移除這些權限」的 entitlements 建置(不改專案檔),
# 該功能在開發版停用,請改從 iPhone「設定 › Wi-Fi」手動連熱點。用公司團隊時保留全部權限。
set -euo pipefail
cd "$(dirname "$0")/.."

PERSONAL_TEAM=9NQQ58NDNV
TEAM=$PERSONAL_TEAM
DD=/private/tmp/dssurveyor-dd                  # 建置輸出必須在 Documents 之外(Finder 擴充屬性會讓 codesign 失敗)
DEV_BUNDLE_ID=com.formosatrend.measure.dev
ENTITLEMENTS=DsMap/DsMap.entitlements
# 個人團隊不支援、要從開發版移除的權限
PERSONAL_UNSUPPORTED=(com.apple.developer.networking.HotspotConfiguration)

QUERY="" CONSOLE=0 LIST=0
while [ $# -gt 0 ]; do
  case "$1" in
    --device) QUERY="${2:?--device 需要裝置名稱或 UDID}"; shift 2 ;;
    --team) TEAM="${2:?--team 需要團隊 ID}"; shift 2 ;;
    --console) CONSOLE=1; shift ;;
    --list) LIST=1; shift ;;
    --ipad) QUERY="iPad"; shift ;;              # 舊參數,等同 --device iPad
    -h|--help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "不認得的參數:$1(--help 看用法)" >&2; exit 2 ;;
  esac
done

# ── 選裝置 ─────────────────────────────────────────────
JSON=$(mktemp -t devices).json
trap 'rm -f "$JSON"' EXIT
xcrun devicectl list devices --json-output "$JSON" >/dev/null 2>&1 || { echo "devicectl 無法列出裝置" >&2; exit 1; }

# 輸出:狀態碼(OK / LIST / NONE / MANY)與「UDID<TAB>CoreDevice ID<TAB>名稱<TAB>型號<TAB>連線狀態」
PICK=$(python3 - "$JSON" "$QUERY" "$LIST" <<'PY'
import json, sys
path, query, list_only = sys.argv[1], sys.argv[2].strip().lower(), sys.argv[3] == "1"
devs = []
for d in json.load(open(path))["result"]["devices"]:
    hw, conn, props = d.get("hardwareProperties", {}), d.get("connectionProperties", {}), d.get("deviceProperties", {})
    if hw.get("reality") != "physical":
        continue
    devs.append({"udid": hw.get("udid", ""), "core": d.get("identifier", ""), "name": props.get("name", ""),
                 "model": hw.get("marketingName", hw.get("deviceType", "")),
                 "connected": conn.get("tunnelState") == "connected"})
def row(d):
    return "\t".join([d["udid"], d["core"], d["name"], d["model"], "已連線" if d["connected"] else "未連線"])
if list_only:
    print("LIST"); [print(row(d)) for d in devs]; sys.exit()
if query:
    exact = [d for d in devs if query in (d["udid"].lower(), d["core"].lower())]
    cands = exact or [d for d in devs if query in d["name"].lower()]
else:
    cands = devs
connected = [d for d in cands if d["connected"]]
# 只裝到已連線的裝置(未連線的無法安裝);沒有時列出全部實機供參考
if len(connected) == 1:
    print("OK"); print(row(connected[0]))
else:
    print("NONE" if not connected else "MANY"); [print(row(d)) for d in (connected or devs)]
PY
)
STATUS=$(head -1 <<<"$PICK")
ROWS=$(tail -n +2 <<<"$PICK")
show() { awk -F'\t' '{printf "  %-26s %-38s %-14s %-24s %s\n", $1, $2, $3, $4, $5}' <<<"$1"; }
case "$STATUS" in
  LIST) echo "實機清單(UDID / CoreDevice ID / 名稱 / 型號 / 狀態):"; while IFS= read -r r; do show "$r"; done <<<"$ROWS"; exit 0 ;;
  OK) ;;
  NONE) echo "找不到${QUERY:+符合「${QUERY}」的}已連線實機。請接上並解鎖裝置;可用的實機:" >&2
        while IFS= read -r r; do [ -n "$r" ] && show "$r" >&2; done <<<"$ROWS"; exit 1 ;;
  MANY) echo "有多台符合的裝置,請用 --device <UDID> 指定:" >&2
        while IFS= read -r r; do show "$r" >&2; done <<<"$ROWS"; exit 1 ;;
  *) echo "選擇裝置失敗:$PICK" >&2; exit 1 ;;
esac
IFS=$'\t' read -r DEVICE_UDID DEVICE_CORE_ID DEVICE_NAME DEVICE_MODEL DEVICE_STATE <<<"$ROWS"
echo "== 裝置:$DEVICE_NAME($DEVICE_MODEL,$DEVICE_UDID)"

# ── 權限 ───────────────────────────────────────────────
BUILD_ENT="$PWD/$ENTITLEMENTS"
if [ "$TEAM" = "$PERSONAL_TEAM" ]; then
  mkdir -p "$DD"
  BUILD_ENT="$DD/dev.entitlements"
  cp "$ENTITLEMENTS" "$BUILD_ENT"
  # 權限名稱含「.」,plutil 會當成路徑分隔,改用 plistlib
  removed=$(python3 - "$BUILD_ENT" "${PERSONAL_UNSUPPORTED[@]}" <<'PY'
import plistlib, sys
path, keys = sys.argv[1], sys.argv[2:]
with open(path, "rb") as f: ent = plistlib.load(f)
gone = [k for k in keys if ent.pop(k, None) is not None]
with open(path, "wb") as f: plistlib.dump(ent, f)
print(" ".join(gone))
PY
)
  [ -n "$removed" ] && echo "== 個人團隊:開發版移除權限 $removed(App 內一鍵連 Wi-Fi 熱點停用)"
fi

# ── 建置、安裝、啟動 ───────────────────────────────────
# 清掉 Finder 擴充屬性(含本機路徑引用的 Dwgviewer 套件),否則 codesign 失敗
xattr -cr DsMap Packages/DsMapCore/Sources ../../Dwgviewer/core ../../Dwgviewer/mobile 2>/dev/null || true
LOG="$DD/build.log"
mkdir -p "$DD"
if ! xcodebuild -project DsMap.xcodeproj -scheme DsMap -destination "id=$DEVICE_UDID" -derivedDataPath "$DD" \
     -allowProvisioningUpdates DEVELOPMENT_TEAM="$TEAM" PRODUCT_BUNDLE_IDENTIFIER="$DEV_BUNDLE_ID" \
     CODE_SIGN_ENTITLEMENTS="$BUILD_ENT" build >"$LOG" 2>&1; then
  grep -E "error:" "$LOG" | sort -u | head -20 >&2
  echo "建置失敗,完整記錄:$LOG" >&2
  exit 1
fi
echo "== 建置完成"
xcrun devicectl device install app --device "$DEVICE_CORE_ID" "$DD/Build/Products/Debug-iphoneos/DsMap.app" | tail -1
if [ "$CONSOLE" = 1 ]; then
  xcrun devicectl device process launch --device "$DEVICE_CORE_ID" --terminate-existing --console "$DEV_BUNDLE_ID"
else
  xcrun devicectl device process launch --device "$DEVICE_CORE_ID" --terminate-existing "$DEV_BUNDLE_ID"
fi
