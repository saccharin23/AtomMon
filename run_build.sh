#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
APP="$HERE/build/AtomMon.app"
SDK="$(xcrun --show-sdk-path)"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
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
cp "$HERE/Info.plist" "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"
cp "$HERE/build/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
plutil -lint "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources/helper"
cp "$HERE/helper/main.swift" "$HERE/helper/install.sh" "$HERE/helper/uninstall.sh" "$HERE/helper/verify.sh" "$HERE/helper/AUDIT.md" "$APP/Contents/Resources/helper/"
chmod +x "$APP/Contents/Resources/helper/"*.sh
codesign --force --deep --sign - "$APP"
codesign --verify --verbose "$APP"
du -sh "$APP"
