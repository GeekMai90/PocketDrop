#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
TARGET_ARCH="${TARGET_ARCH:-$(uname -m)}"
export TARGET_ARCH
swift build -c release --arch "$TARGET_ARCH"
BIN_PATH="$(swift build -c release --arch "$TARGET_ARCH" --show-bin-path)/PocketDrop"
app=.build/PocketDrop.app
rm -rf "$app"
mkdir -p "$app/Contents/"{MacOS,Resources} .build/PocketDrop.iconset
swift Scripts/Icon.swift .build/PocketDrop.iconset
iconutil -c icns .build/PocketDrop.iconset -o "$app/Contents/Resources/PocketDrop.icns"
cp Sources/PocketDrop/Resources/*.png "$app/Contents/Resources/"
cp "$BIN_PATH" "$app/Contents/MacOS/PocketDrop"
strip -x "$app/Contents/MacOS/PocketDrop"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>app.pocketdrop.mac</string>
<key>CFBundleName</key><string>PocketDrop</string>
<key>CFBundleDisplayName</key><string>PocketDrop</string>
<key>CFBundleExecutable</key><string>PocketDrop</string>
<key>CFBundleIconFile</key><string>PocketDrop</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>4</string>
<key>CFBundleShortVersionString</key><string>1.2.1</string>
<key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
<key>CFBundleLocalizations</key><array><string>zh_CN</string></array>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>NSLocalNetworkUsageDescription</key><string>连接你的 3DS FTPD，浏览 SD 卡并传输文件。</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
SIGN_IDENTITY="${SIGN_IDENTITY:-F0567A5781CBC16064B94B0F714B2E495BF90D8A}"
export SIGN_IDENTITY
Scripts/build-switch.sh
codesign --force --sign "$SIGN_IDENTITY" "$app"
codesign --verify --deep --strict "$app"
echo "$app"
