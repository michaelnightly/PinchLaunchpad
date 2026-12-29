#!/bin/bash
# 编译并组装 PinchLaunchpad.app；加 --install 时同时装到 /Applications。
# 只需要 Xcode 命令行工具（xcode-select --install），不需要完整的 Xcode。
set -euo pipefail
cd "$(dirname "$0")/.."

NAME=PinchLaunchpad
BUNDLE_ID=io.github.michaelnightly.PinchLaunchpad

mkdir -p build
BIN=build/$NAME
/bin/rm -f "$BIN"
swiftc -O -swift-version 5 -target arm64-apple-macosx14.0 -module-name $NAME \
    Sources/$NAME/*.swift -lsqlite3 -o "$BIN" 2>&1 | grep -E 'error|warning: var|warning: imm' || true
[ -x "$BIN" ] || { echo "build failed"; exit 1; }

APP=build/$NAME.app
if [ -d "$APP" ]; then /bin/rm -r "$APP"; fi
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$NAME"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp -R Resources/zh-Hans.lproj Resources/en.lproj "$APP/Contents/Resources/"
if [ -f Resources/AppIcon.icns ]; then cp Resources/AppIcon.icns "$APP/Contents/Resources/"; fi
# 默认用临时签名。想用自己的证书（签名固定后，重新编译不用重新授权），
# 可以设置 SIGN_IDENTITY，或把证书名写进项目根目录的 .signing-identity 文件（不纳入版本管理）。
IDENTITY="${SIGN_IDENTITY:-$(cat .signing-identity 2>/dev/null || echo -)}"
codesign --force --sign "$IDENTITY" --identifier $BUNDLE_ID "$APP" 2>&1 | grep -v 'replacing existing signature' || true
codesign --verify --strict "$APP" || { echo "signing failed"; exit 1; }
echo "built $APP"

if [ "${1:-}" = "--install" ]; then
    DEST=/Applications/$NAME.app
    pkill -x $NAME 2>/dev/null || true
    sleep 0.3
    if [ -d "$DEST" ]; then /bin/rm -r "$DEST"; fi
    cp -R "$APP" "$DEST"
    echo "installed $DEST"
fi
