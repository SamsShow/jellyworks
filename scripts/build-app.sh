#!/bin/bash
# Builds Jellyworks.app into ./build with ad hoc signing. No Apple Developer account needed.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
source scripts/flags.sh

BIN="build/Jellyworks-bin"
APP="build/Jellyworks.app"
ICONS="build/Jellyworks.iconset"
rm -rf "$APP" "$ICONS"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$ICONS"

echo "Compiling. This takes a minute or more and says nothing meanwhile."
swiftc -O -whole-module-optimization "${FLAGS[@]}" \
  Sources/Core/*.swift Sources/Core/*/*.swift Sources/App/*.swift Sources/App/*/*.swift Sources/App/Stage/Maths/*.swift -o "$BIN"
cp "$BIN" "$APP/Contents/MacOS/Jellyworks"
strip -x "$APP/Contents/MacOS/Jellyworks"

# the icon is one of the crew, drawn by the app itself
"$BIN" --icon build/icon-1024.png
for size in 16 32 128 256 512; do
  sips -z $size $size build/icon-1024.png --out "$ICONS/icon_${size}x${size}.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) build/icon-1024.png --out "$ICONS/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONS" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Jellyworks</string>
  <key>CFBundleDisplayName</key><string>Jellyworks</string>
  <key>CFBundleIdentifier</key><string>local.jellyworks.app</string>
  <key>CFBundleExecutable</key><string>Jellyworks</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"
echo "Built $APP"
