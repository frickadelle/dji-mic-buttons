#!/bin/sh
# Build "DJI Mic Buttons.app" (menu bar app + helper + liblc3) and a zip to share.
set -e
cd "$(dirname "$0")"
./build.sh
APP="build/DJI Mic Buttons.app"; C="$APP/Contents"
rm -rf build; mkdir -p "$C/MacOS" "$C/Frameworks"
swiftc -O -parse-as-library App/DJIMicButtons.swift -o "$C/MacOS/DJI Mic Buttons"
cp dji-mic-buttons "$C/MacOS/"
LC3=$(otool -L dji-mic-buttons | awk '/liblc3/ {print $1}')
cp "$(brew --prefix)/lib/$(basename "$LC3")" "$C/Frameworks/"
install_name_tool -change "$LC3" "@executable_path/../Frameworks/$(basename "$LC3")" "$C/MacOS/dji-mic-buttons"
cat > "$C/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>DJI Mic Buttons</string>
  <key>CFBundleIdentifier</key><string>io.github.dji-mic-buttons</string>
  <key>CFBundleExecutable</key><string>DJI Mic Buttons</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSBluetoothAlwaysUsageDescription</key><string>Reads the button presses and audio of your DJI Mic Mini.</string>
  <key>NSMicrophoneUsageDescription</key><string>Uses the Mac microphone while the DJI is not available.</string>
</dict></plist>
PL
codesign --force --deep -s - "$APP"
ditto -c -k --keepParent "$APP" "build/DJI-Mic-Buttons.zip"
echo "Built $APP and build/DJI-Mic-Buttons.zip"
