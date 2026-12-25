#!/bin/bash
# 构建 AtomMon.app
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
APP="$HERE/build/AtomMon.app"
SDK="$(xcrun --show-sdk-path)"

echo "== 1/6 清理 =="
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "== 2/6 图标 =="
python3 "$HERE/makeicon.py"
iconutil -c icns "$HERE/build/AppIcon.iconset" -o "$HERE/build/AppIcon.icns"

echo "== 3/6 编译 =="
# 助手版本 = helper 源码 sha（仅 helper/main.swift，App 改动不触发助手重装）
HELPER_SHA="$(shasum -a 256 "$HERE/helper/main.swift" | awk '{print $1}')"
cat > "$HERE/build/HelperVersion.swift" << HVEOF
enum HelperVersion { static let sha = "$HELPER_SHA" }
HVEOF
swiftc -O -swift-version 5 \
  -target arm64-apple-macos12.0 \
  -sdk "$SDK" \
  -framework SwiftUI -framework AppKit -framework IOKit \
  -o "$APP/Contents/MacOS/AtomMon" \
  "$HERE/src/main.swift" "$HERE/src/App.swift" "$HERE/src/Sensors.swift" "$HERE/src/Tools.swift" "$HERE/src/HelperSetup.swift" "$HERE/build/HelperVersion.swift"

echo "== 4/6 Bundle =="
cp "$HERE/Info.plist" "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"
cp "$HERE/build/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
plutil -lint "$APP/Contents/Info.plist"

# 助手源码组件随包分发（引导安装在 App 内触发，sudo 由用户本人在终端输入）
mkdir -p "$APP/Contents/Resources/helper"
cp "$HERE/helper/main.swift" "$HERE/helper/install.sh" "$HERE/helper/uninstall.sh" "$HERE/helper/verify.sh" "$HERE/helper/AUDIT.md" "$APP/Contents/Resources/helper/"
chmod +x "$APP/Contents/Resources/helper/"*.sh

echo "== 5/6 签名 =="
codesign --force --deep --sign - "$APP"
codesign --verify --verbose "$APP"

echo "== 6/6 完成 =="
du -sh "$APP"