#!/usr/bin/env python3
"""字串目錄工具(DsMap 以繁體中文為原文,英文放在 tools/l10n_en.json)。

流程:
  1. 以 SWIFT_EMIT_LOC_STRINGS=YES **clean build** 一次(xcodebuild 不會自動更新 .xcstrings)。務必先 clean:
     增量建置只重新編譯改過的檔案,沒被重新編譯的檔案不會產生新的 .stringsdata,會被本工具誤判成「已覆蓋」
     而漏掉真正沒翻譯到的地方(踩過一次:LabeledContent(_, value: String) 這種不會被自動在地化的參數,
     只有 clean build 後才會被抓出來)。
  2. python3 tools/l10n.py <DerivedData 路徑> [--write]
     - 列出「含中文字面量、但沒被抽成可在地化字串」的行(可能漏掉的地方;dlog/log/precondition/註解已略過)
     - 列出缺英文翻譯的 key
     - --write:把抽出的 key 與 l10n_en.json 的翻譯寫進 DsMap/Resources/Localizable.xcstrings
"""
import glob, json, os, re, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APP = os.path.join(ROOT, "DsMap") + os.sep
CATALOG = os.path.join(ROOT, "DsMap/Resources/Localizable.xcstrings")
EN = os.path.join(ROOT, "tools/l10n_en.json")
CJK = re.compile(r"[一-鿿]")
LITERAL = re.compile(r'"(?:[^"\\]|\\.)*"')
IGNORE_LINE = re.compile(r"^\s*//|dlog\(|Self\.log\(|precondition\(|DEBUG")


def extracted(dd):
    keys, covered = {}, set()
    for f in glob.glob(os.path.join(dd, "**/*.stringsdata"), recursive=True):
        d = json.load(open(f))
        src = d.get("source", "")
        if not src.startswith(APP):
            continue
        for table, items in d.get("tables", {}).items():
            for it in items:
                if table != "Localizable":
                    continue
                keys.setdefault(it["key"], []).append(f'{os.path.relpath(src, ROOT)}:{it["location"]["startingLine"]}')
                covered.add((src, it["location"]["startingLine"]))
    return keys, covered


def uncovered(covered):
    out = []
    for f in sorted(glob.glob(APP + "**/*.swift", recursive=True)):
        for i, line in enumerate(open(f), 1):
            if IGNORE_LINE.search(line) or (f, i) in covered:
                continue
            if any(CJK.search(s) for s in LITERAL.findall(line)):
                out.append(f"{os.path.relpath(f, ROOT)}:{i}: {line.strip()[:150]}")
    return out


def main():
    dd = sys.argv[1]
    keys, covered = extracted(dd)
    keys = {k: v for k, v in keys.items() if CJK.search(k)}   # 純英文/數字/符號的 key 不需翻譯
    en = json.load(open(EN)) if os.path.exists(EN) else {}
    miss = uncovered(covered)
    print(f"抽出 {len(keys)} 個 key;未被抽出的中文字面量行 {len(miss)} 行")
    for m in miss:
        print("  UNCOVERED", m)
    missing = [k for k in keys if k not in en]
    print(f"缺英文翻譯 {len(missing)} 個")
    for k in missing:
        print("  NOEN", json.dumps(k, ensure_ascii=False))
    stale = [k for k in en if k not in keys]
    for k in stale:
        print("  STALE", json.dumps(k, ensure_ascii=False))
    if "--write" in sys.argv:
        if not keys:
            sys.exit("抽出 0 個 key(DerivedData 沒有 .stringsdata?請以 SWIFT_EMIT_LOC_STRINGS=YES 重新建置),拒絕覆寫目錄。")
        strings = {}
        for k in sorted(keys):
            entry = {"extractionState": "manual"}
            if k in en:
                entry["localizations"] = {"en": {"stringUnit": {"state": "translated", "value": en[k]}}}
            strings[k] = entry
        cat = {"sourceLanguage": "zh-Hant", "strings": strings, "version": "1.0"}
        with open(CATALOG, "w") as fh:
            json.dump(cat, fh, ensure_ascii=False, indent=2, sort_keys=True)
            fh.write("\n")
        print("已寫入", CATALOG)


main()
