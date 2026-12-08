#!/bin/sh
# Build "DJI Mic Buttons.app" (menu bar app + helper + liblc3) and a zip to share.
set -e
cd "$(dirname "$0")"
./build.sh
APP="build/DJI Mic Buttons.app"; C="$APP/Contents"
rm -rf build; mkdir -p "$C/MacOS" "$C/Frameworks" "$C/Resources"
swiftc -O -parse-as-library App/DJIMicButtons.swift -o "$C/MacOS/DJI Mic Buttons"
cp dji-mic-buttons "$C/MacOS/"
LC3=$(otool -L dji-mic-buttons | awk '/liblc3/ {print $1}')
cp "$(brew --prefix)/lib/$(basename "$LC3")" "$C/Frameworks/"
install_name_tool -change "$LC3" "@executable_path/../Frameworks/$(basename "$LC3")" "$C/MacOS/dji-mic-buttons"
if [ -f App/icon.png ]; then
  I=build/AppIcon.iconset; mkdir -p "$I"
  for s in 16 32 128 256 512; do
    sips -z $s $s App/icon.png --out "$I/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) App/icon.png --out "$I/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$I" -o "$C/Resources/AppIcon.icns"
fi
cat > "$C/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>DJI Mic Buttons</string>
  <key>CFBundleIdentifier</key><string>io.github.dji-mic-buttons</string>
  <key>CFBundleExecutable</key><string>DJI Mic Buttons</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSBluetoothAlwaysUsageDescription</key><string>Reads the button presses and audio of your DJI Mic Mini.</string>
  <key>NSMicrophoneUsageDescription</key><string>Uses the Mac microphone while the DJI is not available.</string>
</dict></plist>
PL
# A real identity keeps the Accessibility grant across rebuilds; ad-hoc (-) loses it every build.
ID=${SIGN_ID:-$(security find-identity -p codesigning -v | awk -F'"' '/Apple Development|Developer ID/ {print $2; exit}')}
codesign --force --deep -s "${ID:--}" "$APP"
ditto -c -k --keepParent "$APP" "build/DJI-Mic-Buttons.zip"
echo "Built $APP and build/DJI-Mic-Buttons.zip"
