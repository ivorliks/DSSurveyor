# DwgServer — DWG → DXF 轉換伺服器(試做)

DSSurveyor 不直接讀 DWG(封閉格式)。匯入 DWG 時,App 把檔案上傳到這台伺服器,換回 ASCII DXF,再走原本的 DXF 匯入流程。
轉換使用 [ACadSharp](https://github.com/DomCR/ACadSharp)(MIT 授權,可商用)。

## 執行

```bash
brew install dotnet
export DOTNET_ROOT=/opt/homebrew/opt/dotnet/libexec
cd DwgServer
dotnet run --no-launch-profile                # 監聽 http://0.0.0.0:5080
DWG_SERVER_API_KEY=xxxx dotnet run --no-launch-profile   # 要求 X-Api-Key 標頭
```

App:系統設定 › DWG 轉換伺服器,填 `http://<這台電腦的 IP>:5080`(與 API key),按「測試連線」。

## API

| 方法 | 路徑 | 說明 |
|---|---|---|
| GET | `/health` | `{"status":"ok","acadSharp":"3.8.0.0"}` |
| POST | `/convert` | 本文為 DWG 原始位元組;回傳 DXF。標頭 `X-Dwg-Version`(例如 AC1032)、`X-Warnings`(讀取警告數)。不是 DWG 回 415,讀不了回 422 |

## 命令列

```bash
dotnet run -- convert in.dwg out.dxf
dotnet run -- sample out.dwg [AC1018]   # 產生測試用 DWG(臺中附近 TM2 座標、中文、圖塊屬性)
```

## 試做狀態與限制

- 只用 ACadSharp 自己產生的 DWG(AC1018、AC1032)測過;**還沒用 AutoCAD 等軟體產生的真實圖檔驗證**。
- 輸出 DXF 沿用原圖版本:R2007 以後為 UTF-8,之前依字碼頁(臺灣為 Big5),App 兩種都能讀。
- 目前是 http;正式上線要放在 HTTPS 後面(反向代理),並設定 API key。圖檔會上傳到伺服器,只能用自己架設的主機。
