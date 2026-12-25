#!/bin/bash
# 建置「隨口」（docs/dictation.md §0）：先跑原版 scripts/build-app.sh，再把建好的 .app 改成隨口的身分與名稱、重新簽章。
# 原版的腳本和介面文字都不改，原作者更新時合併比較不會衝突。
# 用法：scripts/suikou/build.sh [--debug | --install]
#   --debug    DEBUG 版（含 shiyinctl 控制通道）
#   --install  建 release 版並裝到 ~/Applications/Suikou.app
# 不送匿名統計、不檢查原作者的更新：建置時刻意不帶 SHIYIN_USAGE_URL、SHIYIN_UPDATE_URL。
set -euo pipefail
cd "$(dirname "$0")/../.."
ROOT="$(pwd)"
BUNDLE_ID="men.chung.suikou"
SCRATCH="${SHIYIN_SCRATCH:-$HOME/Library/Caches/SuikouBuild}"
CONFIG_ARG=""
INSTALL=0
for arg in "$@"; do
  case "$arg" in
    --debug) CONFIG_ARG="--debug" ;;
    --install) INSTALL=1 ;;
    *) echo "不認得的參數：$arg" >&2; exit 2 ;;
  esac
done
if [ -n "$CONFIG_ARG" ] && [ "$INSTALL" = 1 ]; then echo "--debug 不能和 --install 一起用" >&2; exit 2; fi

unset SHIYIN_UPDATE_URL SHIYIN_USAGE_URL SHIYIN_DEVELOPER_ID SHIYIN_ICLOUD
SHIYIN_SCRATCH="$SCRATCH" "$ROOT/scripts/build-app.sh" $CONFIG_ARG

CONFIG_NAME=$([ -n "$CONFIG_ARG" ] && echo debug || echo release)
BIN_DIR="$(swift build -c "$CONFIG_NAME" --arch arm64 --disable-keychain --scratch-path "$SCRATCH" --show-bin-path)"
# 隨口自己的版本號（scripts/suikou/VERSION）；build 編號用 git 的 commit 數，一定遞增，Sparkle 靠它判斷新舊
export SUIKOU_VERSION="$(tr -d '[:space:]' < "$ROOT/scripts/suikou/VERSION")"
export SUIKOU_BUILD="$(git -C "$ROOT" rev-list --count HEAD)"
SRC="$SCRATCH/app/Shiyin.app"
APP="$SCRATCH/app/Suikou.app"
# 先結束從這個路徑啟動的隨口（同 build-app.sh 的理由：LaunchServices 會把重建的 bundle 當成另一個 app）
if pgrep -f "$APP/Contents/MacOS/Suikou" >/dev/null; then
  pkill -TERM -f "$APP/Contents/MacOS/Suikou" || true
  for _ in $(seq 1 20); do pgrep -f "$APP/Contents/MacOS/Suikou" >/dev/null || break; sleep 0.5; done
  pkill -KILL -f "$APP/Contents/MacOS/Suikou" || true
fi
rm -rf "$APP"
mv "$SRC" "$APP"
mv "$APP/Contents/MacOS/Shiyin" "$APP/Contents/MacOS/Suikou"
/usr/bin/python3 -I "$ROOT/scripts/suikou/rebrand.py" "$APP" "$BUNDLE_ID"
# 改名之後的圖示（有的話）
if [ -f "$ROOT/Resources/Suikou/AppIcon.icns" ]; then
  cp "$ROOT/Resources/Suikou/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi
# 標題字體 jf open 粉圓（OFL）＋第三方授權附在原本的 ThirdPartyLicenses.txt 後面
mkdir -p "$APP/Contents/Resources/Fonts"
cp "$ROOT/Resources/Suikou/Fonts/"*.ttf "$APP/Contents/Resources/Fonts/"
# 語音輸入英文詞校正用的英文單字表（EnglishTermFix，SCOWL）
cp "$ROOT/Resources/Suikou/English/english-words.txt" "$APP/Contents/Resources/english-words.txt"
{
  printf '\n\n==== 隨口另外使用的第三方元件 ====\n\n---- jf open 粉圓（jf open huninn）2.1 · https://github.com/justfont/open-huninn-font ----\n\n'
  cat "$ROOT/Resources/Suikou/Fonts/jf-openhuninn-LICENSE.txt"
  printf '\n\n---- BorderBeam 1.0.0 · https://github.com/ismnoiet/border-beam-ios ----\n\n'
  cat "$ROOT/Sources/Shiyin/Vendor/BorderBeam/LICENSE.txt"
  printf '\n\n---- SwiftUI-Motion-Library（挑用四個效果）· https://github.com/BigTsung/SwiftUI-Motion-Library ----\n\n'
  cat "$ROOT/Sources/Shiyin/Vendor/SwiftUIMotion/LICENSE.txt"
  printf '\n\n---- SCOWL 英文詞表（語音輸入英文詞校正）· http://wordlist.aspell.net/ ----\n\n'
  cat "$ROOT/Resources/Suikou/English/LICENSE-SCOWL.txt"
} >> "$APP/Contents/Resources/ThirdPartyLicenses.txt"
# 隨口膠囊邊框光的著色器（BorderBeam，見 Sources/Shiyin/Vendor/BorderBeam）：用 xcrun 編（不能加 -sdk macosx，加了會找不到 Metal 工具鏈）
# 沒裝 Metal 工具鏈的電腦：SUIKOU_METALLIB 指到編好的那份（例如已安裝的隨口裡的 SuikouBeam.metallib；shaders/ 沒改過才能用）
if [ -n "${SUIKOU_METALLIB:-}" ]; then
  cp "$SUIKOU_METALLIB" "$APP/Contents/Resources/SuikouBeam.metallib"
else
  SHADER_TMP="$(mktemp -d)"
  xcrun metal -c -target air64-apple-macos26.0 "$ROOT/scripts/suikou/shaders/BorderBeam.metal" -o "$SHADER_TMP/BorderBeam.air"
  xcrun metallib "$SHADER_TMP/BorderBeam.air" -o "$APP/Contents/Resources/SuikouBeam.metallib"
  rm -rf "$SHADER_TMP"
fi
# Sparkle（隨口的自動更新，docs/dictation.md §13）：動態 framework，裡面有 Autoupdate、Updater.app、XPC 服務；ditto 保留符號連結
ditto "$BIN_DIR/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
# 錄音豆程式庫 OpenBeanKit（Apache-2.0，docs/dictation.md §14）
{ printf '\n\n---- OpenBeanKit（openbean／beanmic，Apache-2.0） ----\n\n'; cat Sources/OpenBeanKit/NOTICE.txt; printf '\n'; cat Sources/OpenBeanKit/LICENSE.txt; } >> "$APP/Contents/Resources/ThirdPartyLicenses.txt"
printf '\n\n---- Sparkle 2 · https://sparkle-project.org ----\n\n' >> "$APP/Contents/Resources/ThirdPartyLicenses.txt"
cat "$SCRATCH/checkouts/Sparkle/LICENSE" >> "$APP/Contents/Resources/ThirdPartyLicenses.txt" 2>/dev/null \
  || find "$SCRATCH/artifacts" -path '*Sparkle*' -name LICENSE -print -quit | xargs cat >> "$APP/Contents/Resources/ThirdPartyLicenses.txt"
xattr -cr "$APP"

# 重新簽章：有信任的自簽憑證（Suikou Self-Signed）就用，不然 ad-hoc，designated requirement 只看 bundle id
SIGN_DIR="$HOME/Library/Application Support/SuikouSigning"
SIGN_KC="$SIGN_DIR/suikou-signing.keychain-db"
IDENTITY=""
if [ -f "$SIGN_KC" ] && [ -f "$SIGN_DIR/password" ]; then
  security unlock-keychain -p "$(cat "$SIGN_DIR/password")" "$SIGN_KC" 2>/dev/null || true
  IDENTITY="$(security find-identity -v -p codesigning "$SIGN_KC" 2>/dev/null | awk '/Suikou Self-Signed/ {print $2; exit}')"
fi
if [ -n "$IDENTITY" ]; then
  ORIG_KCS=()
  while IFS= read -r kc; do ORIG_KCS+=("$kc"); done < <(security list-keychains -d user | sed -e 's/^[[:space:]]*"//' -e 's/"$//')
  restore_keychains() { security list-keychains -d user -s ${ORIG_KCS[@]+"${ORIG_KCS[@]}"}; }
  trap restore_keychains EXIT
  security list-keychains -d user -s "$SIGN_KC" ${ORIG_KCS[@]+"${ORIG_KCS[@]}"}
  codesign --force --sign "$IDENTITY" --keychain "$SIGN_KC" --timestamp=none --identifier "$BUNDLE_ID" "$APP"
  restore_keychains
  trap - EXIT
  echo "簽章：Suikou Self-Signed"
else
  codesign --force --sign - --identifier "$BUNDLE_ID" -r="designated => identifier \"$BUNDLE_ID\"" "$APP"
  echo "簽章：ad-hoc（每次重建後，輔助使用權限可能要重新允許）"
fi
codesign --verify --strict --deep "$APP"
echo "已建置隨口：$APP"

if [ "$INSTALL" = 1 ]; then
  if pgrep -xq Suikou; then
    echo "結束執行中的隨口…"
    osascript -e "tell application id \"$BUNDLE_ID\" to quit" || true
    for _ in $(seq 1 60); do pgrep -xq Suikou || break; sleep 0.5; done
    pgrep -xq Suikou && { echo "隨口沒有結束（可能在錄音或工作中，請手動結束後再試）"; exit 1; }
  fi
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/Suikou.app"
  cp -R "$APP" "$HOME/Applications/Suikou.app"
  echo "已安裝：$HOME/Applications/Suikou.app"
fi
