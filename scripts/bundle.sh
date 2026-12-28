#!/bin/zsh
# 把 SwiftPM 产物打成可双击的 西窗Docket.app（ad-hoc 签名，无需开发者账号）。
# 用法：scripts/bundle.sh [debug|release]，默认 debug。
set -euo pipefail

CONFIG="${1:-debug}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

echo "==> swift build -c $CONFIG"
swift build -c "$CONFIG"

BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
BIN="$BIN_DIR/DocketApp"
if [[ ! -x "$BIN" ]]; then
  echo "找不到可执行文件：$BIN" >&2
  exit 1
fi

APP="$ROOT/build/西窗Docket.app"
echo "==> 组装 $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN" "$APP/Contents/MacOS/Docket"
cp "$ROOT/scripts/Info.plist" "$APP/Contents/Info.plist"

# 若后续放了图标：scripts/AppIcon.icns
if [[ -f "$ROOT/scripts/AppIcon.icns" ]]; then
  cp "$ROOT/scripts/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist" 2>/dev/null || true
fi

echo "==> ad-hoc 签名"
codesign --force --sign - "$APP" 2>/dev/null || {
  echo "ad-hoc 签名失败（不影响本地直接运行二进制）" >&2
}

echo "==> 完成：$APP"
