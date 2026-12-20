#!/usr/bin/env python3
"""把建好的 .app 從「拾音」改成「隨口」（docs/dictation.md §0）。

只改顯示用的文字與 Info.plist，不碰程式碼裡的 key：
- Info.plist：bundle id、名稱、執行檔名、URL scheme、資料夾名；拿掉統計與更新網址
- 各語言的 Localizable.strings / .stringsdict / InfoPlist.strings：只換「值」，key 照舊（程式靠 key 查字）
- Credits.html（「關於」視窗）：授權那一行改成「隨口改自拾音」，保留原版原始碼的連結（AGPL 要保留原作者的聲明）

「拾音雲端」「拾音伺服器」是原作者的服務，照原名顯示，不換。
用法：rebrand.py <App 路徑> <bundle id>
"""
import os
import plistlib
import re
import sys
from pathlib import Path

# Sparkle 更新檔簽章的公鑰（公開的）；私鑰只在發佈用那台 Mac 的鑰匙圈（generate_keys --account suikou）
SPARKLE_PUBLIC_KEY = "ZurTuvhGSzfKe2570X6JPNFt8HUZcyaqjgWqABgltOk="

app = Path(sys.argv[1])
bundle_id = sys.argv[2]
res = app / "Contents" / "Resources"

# 各語言：(原名, 新名, 不換的詞)
BRANDS = {
    "zh-Hant": ("拾音", "隨口", ["拾音雲端", "拾音伺服器"]),
    "zh-Hans": ("拾音", "随口", ["拾音云端", "拾音服务器", "拾音雲端"]),
    "en": ("Shiyin", "Suikou", ["Shiyin Cloud", "Shiyin cloud", "Shiyin Server", "Shiyin server"]),
}
# 中文介面裡也可能夾英文名
EXTRA_EN = ("Shiyin", "Suikou", ["Shiyin Cloud", "Shiyin cloud", "Shiyin Server", "Shiyin server"])

counts = {}


def swap(text, brand, lang):
    old, new, keep = brand
    holders = {}
    for i, k in enumerate(sorted(keep, key=len, reverse=True)):
        h = f"\u0000{i}\u0000"
        holders[h] = k
        text = text.replace(k, h)
    n = text.count(old)
    text = text.replace(old, new)
    for h, k in holders.items():
        text = text.replace(h, k)
    counts[lang] = counts.get(lang, 0) + n
    return text


def swap_all(text, lang):
    text = swap(text, BRANDS[lang], lang)
    if lang != "en":
        text = swap(text, EXTRA_EN, lang)
    return text


def walk(value, lang):
    if isinstance(value, str):
        return swap_all(value, lang)
    if isinstance(value, list):
        return [walk(v, lang) for v in value]
    if isinstance(value, dict):
        return {k: walk(v, lang) for k, v in value.items()}
    return value


# 1. Info.plist
info_path = app / "Contents" / "Info.plist"
info = plistlib.loads(info_path.read_bytes())
info["CFBundleIdentifier"] = bundle_id
info["CFBundleName"] = "Suikou"
info["CFBundleDisplayName"] = "Suikou"
info["CFBundleExecutable"] = "Suikou"
info["SuikouHomeFolder"] = "Suikou"
# 隨口自帶的字體（標題用 jf open 粉圓，docs/dictation.md §12），放在 Contents/Resources/Fonts
info["ATSApplicationFontsPath"] = "Fonts"
for k in ("ShiyinUpdateURL", "ShiyinUsageURL"):
    info.pop(k, None)
# 隨口自己的版本與 Sparkle 自動更新（docs/dictation.md §13）
if os.environ.get("SUIKOU_VERSION"):
    info["CFBundleShortVersionString"] = os.environ["SUIKOU_VERSION"]
if os.environ.get("SUIKOU_BUILD"):
    info["CFBundleVersion"] = os.environ["SUIKOU_BUILD"]
info["SUFeedURL"] = "https://github.com/chung223/Suikou/releases/latest/download/appcast.xml"
# 更新檔的 EdDSA 公鑰；私鑰在發佈用那台 Mac 的鑰匙圈（generate_keys --account suikou）
info["SUPublicEDKey"] = SPARKLE_PUBLIC_KEY
info["SUEnableAutomaticChecks"] = True
info["SUVerifyUpdateBeforeExtraction"] = True
# 錄音豆（soundcore Work）走藍牙，設定打開「使用錄音豆」時系統才會問（docs/dictation.md §14）
info["NSBluetoothAlwaysUsageDescription"] = "用藍牙連 soundcore Work 錄音豆，把它當成麥克風。"
for url_type in info.get("CFBundleURLTypes", []):
    url_type["CFBundleURLSchemes"] = ["suikou" if s == "shiyin" else s for s in url_type.get("CFBundleURLSchemes", [])]
    if "CFBundleURLName" in url_type:
        url_type["CFBundleURLName"] = bundle_id


def info_walk(value):
    # 只換看得到的文字；像 com.weiwei.shiyin.meeting 這種識別字（有點、沒空白）不換
    if isinstance(value, str):
        if " " not in value and "." in value:
            return value
        return swap(value, BRANDS["en"], "Info.plist")
    if isinstance(value, list):
        return [info_walk(v) for v in value]
    if isinstance(value, dict):
        return {k: info_walk(v) for k, v in value.items()}
    return value


skip = {"CFBundleIdentifier", "CFBundleExecutable", "SuikouHomeFolder", "CFBundleURLTypes"}
info = {k: (v if k in skip else info_walk(v)) for k, v in info.items()}
info_path.write_bytes(plistlib.dumps(info))

# 2. 各語言的字串檔
LINE = re.compile(r'^(\s*"(?:[^"\\]|\\.)*"\s*=\s*")((?:[^"\\]|\\.)*)("\s*;.*)$')
for lproj in sorted(res.glob("*.lproj")):
    lang = lproj.name[:-len(".lproj")]
    if lang not in BRANDS:
        lang = "en" if lang.startswith("en") else ("zh-Hans" if "Hans" in lang else "zh-Hant")
    for f in sorted(lproj.iterdir()):
        if f.suffix not in (".strings", ".stringsdict"):
            continue
        raw = f.read_bytes()
        if raw.startswith(b"<?xml") or raw.startswith(b"bplist"):
            data = plistlib.loads(raw)
            fmt = plistlib.FMT_BINARY if raw.startswith(b"bplist") else plistlib.FMT_XML
            f.write_bytes(plistlib.dumps(walk(data, lang), fmt=fmt))
        else:
            out = []
            for line in raw.decode("utf-8").splitlines(keepends=True):
                m = LINE.match(line.rstrip("\n"))
                if m:
                    line = m.group(1) + swap_all(m.group(2), lang) + m.group(3) + ("\n" if line.endswith("\n") else "")
                out.append(line)
            f.write_text("".join(out), encoding="utf-8")

# 3. 「關於」視窗的授權那一行
repo = "https://github.com/juinwei7/Shiyin"
ABOUT = {
    "zh-Hant": f"隨口是以<a href=\"{repo}\">拾音（Shiyin）</a>為基礎修改的版本，以 <a href=\"{repo}/blob/main/LICENSE\">GNU AGPL-3.0</a> 授權，不提供任何保證。說話膠囊的邊框光改自 <a href=\"https://github.com/ismnoiet/border-beam-ios\">BorderBeam</a>（ismnoiet，MIT 授權）。",
    "zh-Hans": f"随口是以<a href=\"{repo}\">拾音（Shiyin）</a>为基础修改的版本，以 <a href=\"{repo}/blob/main/LICENSE\">GNU AGPL-3.0</a> 授权，不提供任何保证。说话胶囊的边框光改自 <a href=\"https://github.com/ismnoiet/border-beam-ios\">BorderBeam</a>（ismnoiet，MIT 授权）。",
    "en": f"Suikou is a modified version of <a href=\"{repo}\">Shiyin</a>, released under the <a href=\"{repo}/blob/main/LICENSE\">GNU AGPL-3.0</a> with no warranty. The dictation capsule's border light is adapted from <a href=\"https://github.com/ismnoiet/border-beam-ios\">BorderBeam</a> by ismnoiet (MIT).",
}
P = re.compile(r'(<p style="[^"]*">)(.*?)(</p>)', re.S)
for lang, line in ABOUT.items():
    f = res / f"{lang}.lproj" / "Credits.html"
    if f.exists():
        text = f.read_text(encoding="utf-8")
        f.write_text(P.sub(lambda m: m.group(1) + line + m.group(3), text, count=1), encoding="utf-8")

print("改名：" + "、".join(f"{k} {v} 處" for k, v in counts.items()))
