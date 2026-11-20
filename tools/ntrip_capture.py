#!/usr/bin/env python3
"""錄製 NTRIP 改正數(驗證 RTCM 廣播座標參數 1021/1023/1025 用)。

依序對多個指定位置各開一次連線、定期回報 GGA,把 caster 送來的 RTCM 原封不動存成
<位置>.rtcm,並列出各訊息型別次數。帳號密碼只從環境變數或互動輸入取得,不寫進任何檔案。

用法(在「終端機」執行):
    python3 ntrip_capture.py --host <caster 主機> [--port 2101] [--mount GNSS_TWD97]
                             [--seconds 120] [--only 苗栗,金門] [--out <資料夾>]
帳號密碼:環境變數 NTRIP_USER / NTRIP_PASS,沒設就互動詢問(密碼不顯示)。
只需 Python 3 標準函式庫。
"""
import argparse
import base64
import datetime as dt
import getpass
import json
import os
import socket
import sys
import time
from pathlib import Path

# 回報給 caster 的位置(名稱, 緯度, 經度, 橢球高)。金門、澎湖用來看 TM2 119 分帶的情形。
LOCATIONS = [
    ("苗栗", 24.493603, 120.790193, 188.0),  # Cube 樣本 20260430_97 的位置
    ("台北", 25.033000, 121.565400, 30.0),
    ("台中", 24.147700, 120.673600, 90.0),
    ("花蓮", 23.987200, 121.601500, 40.0),
    ("高雄", 22.627300, 120.301400, 30.0),
    ("澎湖", 23.565500, 119.579300, 40.0),
    ("金門", 24.432100, 118.317100, 40.0),
]

GGA_INTERVAL = 5


def gga(lat, lon, h, now):
    def dm(v, deg_digits):
        a = abs(v)
        d = int(a)
        return f"{d:0{deg_digits}d}{(a - d) * 60:08.5f}"
    body = (f"GPGGA,{now:%H%M%S}.00,{dm(lat, 2)},{'N' if lat >= 0 else 'S'},{dm(lon, 3)},{'E' if lon >= 0 else 'W'},"
            f"1,12,1.0,{h - 20:.1f},M,20.0,M,,")
    cs = 0
    for c in body.encode():
        cs ^= c
    return f"${body}*{cs:02X}\r\n".encode()


def crc24q(data):
    crc = 0
    for b in data:
        crc ^= b << 16
        for _ in range(8):
            crc <<= 1
            if crc & 0x1000000:
                crc ^= 0x1864CFB
    return crc & 0xFFFFFF


def frames(buf):
    """從 buf 取出 CRC 正確的 RTCM3 訊框,回傳 (訊框清單, 剩餘位元組)。"""
    out = []
    i = 0
    while True:
        j = buf.find(b"\xd3", i)
        if j < 0:
            return out, b""
        if len(buf) - j < 6:
            return out, buf[j:]
        length = ((buf[j + 1] & 0x03) << 8) | buf[j + 2]
        end = j + 3 + length + 3
        if len(buf) < end:
            return out, buf[j:]
        frame = buf[j:end]
        if crc24q(frame[:-3]) == int.from_bytes(frame[-3:], "big"):
            out.append(frame)
            i = end
        else:
            i = j + 1


def msg_type(frame):
    return (frame[3] << 4) | (frame[4] >> 4)


def connect(host, port, mount, user, password, timeout=15):
    s = socket.create_connection((host, port), timeout=timeout)
    auth = base64.b64encode(f"{user}:{password}".encode()).decode()
    req = (f"GET /{mount} HTTP/1.0\r\nUser-Agent: NTRIP DSSurveyor-capture/1.0\r\n"
           f"Authorization: Basic {auth}\r\nAccept: */*\r\nConnection: close\r\n\r\n")
    s.sendall(req.encode())
    head = b""
    while b"\r\n" not in head:
        chunk = s.recv(1024)
        if not chunk:
            raise RuntimeError("caster 未回應就關閉連線")
        head += chunk
    status = head.split(b"\r\n", 1)[0].decode(errors="replace")
    if "200" not in status:
        s.close()
        raise RuntimeError(f"caster 回應:{status}(帳密或掛載點錯誤?)")
    # 剩下的部分(若有表頭則跳過到空行)就是 RTCM
    rest = head.split(b"\r\n", 1)[1]
    if rest.startswith(b"\r\n"):
        rest = rest[2:]
    elif b"\r\n\r\n" in rest:
        rest = rest.split(b"\r\n\r\n", 1)[1]
    return s, rest


def capture(args, user, password, name, lat, lon, h, out_dir):
    print(f"\n== {name}({lat:.6f}, {lon:.6f})錄 {args.seconds} 秒 ==")
    s, data = connect(args.host, args.port, args.mount, user, password)
    s.settimeout(1.0)
    raw = bytearray(data)
    started = time.time()
    last_gga = 0.0
    while time.time() - started < args.seconds:
        if time.time() - last_gga >= GGA_INTERVAL:
            s.sendall(gga(lat, lon, h, dt.datetime.now(dt.timezone.utc)))
            last_gga = time.time()
        try:
            chunk = s.recv(4096)
        except socket.timeout:
            continue
        if not chunk:
            print("  caster 關閉連線")
            break
        raw += chunk
        print(f"\r  {time.time() - started:5.0f} s  {len(raw):8d} B", end="", flush=True)
    s.close()
    print()
    (out_dir / f"{name}.rtcm").write_bytes(raw)
    found, _ = frames(bytes(raw))
    counts = {}
    for f in found:
        t = msg_type(f)
        counts[t] = counts.get(t, 0) + 1
    summary = " ".join(f"{t}×{n}" for t, n in sorted(counts.items()))
    print(f"  訊息型別:{summary or '(無)'}")
    params = [t for t in counts if 1021 <= t <= 1027]
    print(f"  座標轉換訊息:{', '.join(map(str, sorted(params))) or '沒有收到 1021–1027'}")
    return {"name": name, "lat": lat, "lon": lon, "h": h, "bytes": len(raw),
            "counts": {str(k): v for k, v in sorted(counts.items())}}


def main():
    p = argparse.ArgumentParser(description="錄製 NTRIP 改正數")
    p.add_argument("--host", required=True)
    p.add_argument("--port", type=int, default=2101)
    p.add_argument("--mount", default="GNSS_TWD97")
    p.add_argument("--seconds", type=int, default=120)
    p.add_argument("--only", help="只錄這些位置,逗號分隔,例如 苗栗,金門")
    p.add_argument("--out", help="輸出資料夾(預設 ../reference/ntrip-captures/<時間>)")
    args = p.parse_args()

    user = os.environ.get("NTRIP_USER") or input("NTRIP 帳號:")
    password = os.environ.get("NTRIP_PASS") or getpass.getpass("NTRIP 密碼(不顯示):")

    locs = LOCATIONS
    if args.only:
        wanted = [w.strip() for w in args.only.split(",")]
        locs = [l for l in LOCATIONS if l[0] in wanted]
        if not locs:
            sys.exit(f"--only 沒有符合的位置;可用:{', '.join(l[0] for l in LOCATIONS)}")

    stamp = dt.datetime.now().strftime("%Y%m%d-%H%M%S")
    out_dir = Path(args.out) if args.out else Path(__file__).resolve().parent.parent / "reference" / "ntrip-captures" / stamp
    out_dir.mkdir(parents=True, exist_ok=True)
    print(f"輸出到 {out_dir}")

    results = []
    for name, lat, lon, h in locs:
        try:
            results.append(capture(args, user, password, name, lat, lon, h, out_dir))
        except Exception as e:  # 單一位置失敗不影響其他位置
            print(f"  失敗:{e}")
            results.append({"name": name, "lat": lat, "lon": lon, "h": h, "error": str(e)})
            if "帳密" in str(e):
                break
    # 只存位置與統計,不存帳號密碼
    (out_dir / "capture.json").write_text(json.dumps(
        {"host": args.host, "port": args.port, "mount": args.mount, "seconds": args.seconds,
         "started": stamp, "locations": results}, ensure_ascii=False, indent=2))
    print(f"\n完成。檔案在 {out_dir}")


if __name__ == "__main__":
    main()
