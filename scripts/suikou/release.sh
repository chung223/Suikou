#!/bin/zsh
# 發佈隨口（Mac）：release 建置 → Developer ID 重新簽章（含 Sparkle 裡的小程式）→ DMG → 公證 → Sparkle 版本清單 →（--publish）發到 chung223/Suikou 的 GitHub Releases。
# 做法照 Shot 的 scripts/release.sh；差別是隨口用 SwiftPM 建置（scripts/suikou/build.sh），沒有 Xcode 的匯出可以代簽，所以這裡由內往外自己簽。
#
# 發新版的步驟：
#   1. 改 scripts/suikou/VERSION（例如 0.2.0）
#   2. 寫 docs/suikou-releases/<版本>.md（這一版改了什麼，會顯示在 GitHub Releases 與更新視窗）
#   3. commit 後執行 scripts/suikou/release.sh --publish
#
# build 編號（CFBundleVersion）是 git 的 commit 數（build.sh 寫入），一定遞增；Sparkle 靠它判斷新舊。
#
# 需要：
#   - 登入鑰匙圈裡的「Developer ID Application: WEICHUNG LAI (52A8DH7GF9)」
#   - asc 已經登入（公證用它的 App Store Connect API 金鑰；`asc auth status --validate` 確認）
#   - Sparkle 的更新簽名私鑰在鑰匙圈（generate_keys --account suikou 產生的那把；換電腦要先匯出再匯入，弄丟就再也發不了能自動更新的版本）
#   - gh 已經登入（--publish 上傳用）
#
# 用法：
#   scripts/suikou/release.sh                  建置、公證、產生版本清單，不上傳（先自己裝起來試）
#   scripts/suikou/release.sh --publish        同上，最後發到 chung223/Suikou 並設為最新版
#   scripts/suikou/release.sh --skip-notarize  只建置、簽章、做 DMG，不公證也不上傳（只用來檢查打包）
#
# 注意：Sparkle 讀的是「最新一版」Release 的 appcast.xml。Windows 版若也發在 chung223/Suikou，
# 要跟 Mac 放在同一個 Release，或發 Windows 時不要設成最新版，不然 Mac 會找不到版本清單。
set -euo pipefail
cd "${0:A:h}/../.."

TEAM_ID=52A8DH7GF9
IDENTITY="Developer ID Application: WEICHUNG LAI ($TEAM_ID)"
REPO=chung223/Suikou
REMOTE=suikou
SPARKLE_ACCOUNT=suikou
BUNDLE_ID=men.chung.suikou
SCRATCH=${SHIYIN_SCRATCH:-$HOME/Library/Caches/SuikouBuild}
OUT=$SCRATCH/suikou-release   # 不能叫 release：那是 swift build 自己的捷徑（指到 out/Products/Release），刪掉會讓下次建置出錯
NOTARIZE=1
PUBLISH=0
case ${1:-} in
    --skip-notarize) NOTARIZE=0 ;;
    --publish) PUBLISH=1 ;;
    "") ;;
    *) print "不認得的參數：$1" >&2; exit 2 ;;
esac

step() { print -P "\n%F{blue}▸ $1%f" }
fail() { print -P "%F{red}✘ $1%f" >&2; exit 1 }

# 送公證並等結果；沒通過就印出 Apple 的錯誤紀錄（同 Shot）
notarize() {
    local file=$1 result id notary_status
    result=$(asc notarization submit --file "$file" --wait --timeout 3h --poll-interval 30s) || true
    read -r id notary_status < <(python3 -c '
import json, sys
def find(o, key):
    if isinstance(o, dict):
        if isinstance(o.get(key), str): return o[key]
        o = list(o.values())
    if isinstance(o, list):
        for v in o:
            r = find(v, key)
            if r: return r
    return ""
d = json.load(sys.stdin)
print(find(d, "id") or "-", find(d, "status") or "-")
' <<< "$result")
    if [[ $notary_status != Accepted ]]; then
        print -r -- "$result"
        [[ $id != - ]] && asc notarization log --id "$id" --output table || true
        fail "公證沒通過（$notary_status）：$file"
    fi
    print "公證通過（$id）"
}

# 公證要的三件事：Developer ID、安全時間戳記、Hardened Runtime
check_signature() {
    local target=$1 details
    details=$(codesign -dvv "$target" 2>&1)
    grep -qF "Authority=$IDENTITY" <<< "$details" || fail "不是用 Developer ID 簽的：$target"
    grep -q "Timestamp=" <<< "$details" || fail "簽章沒有安全時間戳記：$target"
    grep -q "flags=.*runtime" <<< "$details" || fail "沒有開 Hardened Runtime：$target"
}

sign() { codesign --force --sign "$IDENTITY" --options runtime --timestamp "$@" }

VERSION=$(tr -d '[:space:]' < scripts/suikou/VERSION)
BUILD=$(git rev-list --count HEAD)
TAG=suikou-v$VERSION
NOTES=docs/suikou-releases/$VERSION.md
SPARKLE_BIN=$SCRATCH/artifacts/sparkle/Sparkle/bin

step "檢查（隨口 $VERSION，build $BUILD）"
security find-identity -v -p codesigning | grep -qF "$IDENTITY" || fail "鑰匙圈裡找不到「$IDENTITY」"
if (( NOTARIZE )); then
    asc notarization list >/dev/null 2>&1 || fail "asc 無法連上公證服務，先執行 asc auth status --validate 檢查登入"
fi
if (( PUBLISH )); then
    [[ -f $NOTES ]] || fail "請先寫這一版的更新說明：$NOTES"
    [[ -z $(git status --porcelain) ]] || fail "有還沒 commit 的變更；發佈的版本要對得上 git 裡的程式碼"
    gh auth status >/dev/null 2>&1 || fail "gh 沒有登入"
    if gh release view "$TAG" --repo $REPO >/dev/null 2>&1; then
        fail "$REPO 已經有 $TAG，請先改 scripts/suikou/VERSION"
    fi
elif [[ -n $(git status --porcelain) ]]; then
    print -P "%F{yellow}注意：有還沒 commit 的變更，會一起打包進去%f"
fi

step "Release 建置"
scripts/suikou/build.sh
[[ -x $SPARKLE_BIN/sign_update ]] || fail "找不到 Sparkle 的 sign_update（$SPARKLE_BIN）"
rm -rf "$OUT"
APP=$OUT/app.noindex/Suikou.app   # .noindex：Spotlight 不會把建置出來的 App 列進「應用程式」
mkdir -p "${APP:h}"
ditto "$SCRATCH/app/Suikou.app" "$APP"
[[ $(plutil -extract CFBundleVersion raw "$APP/Contents/Info.plist") == "$BUILD" ]] || fail "build 編號沒有寫進 App"
[[ $(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist") == "$VERSION" ]] || fail "版本號沒有寫進 App"

step "用 Developer ID 簽章（由內往外）"
SPK=$APP/Contents/Frameworks/Sparkle.framework/Versions/B
# Sparkle 官方說明的順序：XPC 服務（Downloader 要保留它自己的 entitlements）→ Autoupdate → Updater.app → framework
sign "$SPK/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$SPK/XPCServices/Downloader.xpc"
sign "$SPK/Autoupdate"
sign "$SPK/Updater.app"
sign "$APP/Contents/Frameworks/Sparkle.framework"
sign "$APP/Contents/Frameworks/whisper.framework"
sign "$APP/Contents/Frameworks/llama.framework"
# 其他沒簽到的 Mach-O（例如資源 bundle 裡夾的執行檔）也簽，公證不接受漏網的
while IFS= read -r -d '' f; do
    if file -b "$f" | grep -q "Mach-O" && ! codesign -dvv "$f" 2>&1 | grep -qF "Authority=$IDENTITY"; then
        print "另外簽：${f#$APP/}"
        sign "$f"
    fi
done < <(find "$APP/Contents/Resources" -type f -perm +111 -print0)
# App 最後簽；entitlements 只有麥克風（Hardened Runtime 下收音要它）
sign --identifier $BUNDLE_ID --entitlements Resources/Shiyin.entitlements "$APP"

step "檢查簽章"
codesign --verify --strict --deep "$APP"
check_signature "$APP"
for nested in "$APP"/Contents/Frameworks/*.framework "$SPK"/{Autoupdate,Updater.app,XPCServices/*.xpc}; do
    check_signature "$nested"
done
if codesign -d --entitlements - --xml "$APP" 2>/dev/null | grep -q get-task-allow; then
    fail "簽章帶有 get-task-allow（除錯用），公證不會過"
fi
print "App、whisper、llama 與 Sparkle 的每個執行檔都是 Developer ID、有時間戳記與 Hardened Runtime"

step "製作 DMG"
DMG_NAME=Suikou-$VERSION.dmg
DMG=$OUT/$DMG_NAME
staging=$OUT/dmg.noindex
mkdir -p "$staging"
ditto "$APP" "$staging/Suikou.app"
ln -s /Applications "$staging/Applications"
hdiutil create -quiet -volname "Suikou $VERSION" -srcfolder "$staging" -fs HFS+ -format UDZO -ov "$DMG"
rm -rf "$staging"
codesign --sign "$IDENTITY" --timestamp "$DMG"

if (( ! NOTARIZE )); then
    print -P "\n%F{yellow}沒有公證：這個 DMG 只能自己檢查用，別人打開會被 Gatekeeper 擋。%f"
    print "$DMG（$(du -h "$DMG" | cut -f1)）"
    exit 0
fi

# 只送 DMG 一次：Apple 會連裡面的 App 一起檢查、登記
step "公證（通常幾分鐘）"
notarize "$DMG"
xcrun stapler staple -q "$DMG"

step "用 Gatekeeper 檢查"
spctl --assess --type open --context context:primary-signature -v "$DMG"
spctl --assess --type exec -v "$APP"

step "產生 Sparkle 版本清單"
# 簽名要在釘上公證票證之後算：釘票證會改動 DMG
signature=$("$SPARKLE_BIN/sign_update" --account $SPARKLE_ACCOUNT "$DMG")
[[ $signature == *edSignature=* ]] || fail "Sparkle 簽名失敗（私鑰不在鑰匙圈？）"
python3 - "$OUT/appcast.xml" "$VERSION" "$BUILD" "$DMG_NAME" "$signature" "$NOTES" "$REPO" "$TAG" <<'PY'
import html, os, re, sys
from email.utils import formatdate
out, version, build, dmg, signature, notes_path, repo, tag = sys.argv[1:]

def notes_html(path):
    """更新說明（Markdown 的子集）轉成更新視窗顯示的 HTML。"""
    if not os.path.exists(path):
        return ""
    parts, items = [], []
    def flush():
        if items:
            parts.append("<ul>" + "".join(f"<li>{i}</li>" for i in items) + "</ul>")
            items.clear()
    for line in open(path, encoding="utf-8").read().splitlines():
        text = html.escape(line.strip())
        text = re.sub(r"\*\*(.+?)\*\*", r"<b>\1</b>", text)
        text = re.sub(r"`(.+?)`", r"<code>\1</code>", text)
        if line.lstrip().startswith(("- ", "* ")):
            items.append(text[2:])
            continue
        flush()
        if line.startswith("#"):
            parts.append(f"<h3>{text.lstrip('#').strip()}</h3>")
        elif text:
            parts.append(f"<p>{text}</p>")
    flush()
    return "".join(parts)

url = f"https://github.com/{repo}/releases/download/{tag}/{dmg}"
xml = f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>隨口 Suikou</title>
    <link>https://github.com/{repo}</link>
    <item>
      <title>隨口 {version}</title>
      <pubDate>{formatdate(usegmt=True)}</pubDate>
      <sparkle:version>{build}</sparkle:version>
      <sparkle:shortVersionString>{version}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
      <sparkle:fullReleaseNotesLink>https://github.com/{repo}/releases</sparkle:fullReleaseNotesLink>
      <description><![CDATA[{notes_html(notes_path)}]]></description>
      <enclosure url="{url}" type="application/octet-stream" {signature.strip()} />
    </item>
  </channel>
</rss>
"""
open(out, "w", encoding="utf-8").write(xml)
PY
print "$OUT/appcast.xml"

if (( PUBLISH )); then
    step "發到 $REPO"
    # 先建成草稿、檔案都上傳完才公開：Sparkle 讀的是「最新一版」的 appcast.xml，不能有缺檔的空窗
    # 標籤先推上去，Release 才對得上這一版的程式碼
    git tag -f "$TAG" && git push -q -f $REMOTE "$TAG"
    gh release create "$TAG" --repo $REPO --draft --verify-tag \
        --title "隨口 $VERSION" --notes-file "$NOTES" "$DMG" "$OUT/appcast.xml"
    gh release edit "$TAG" --repo $REPO --draft=false --latest
    print "https://github.com/$REPO/releases/tag/$TAG"
fi
