#!/bin/sh
# Install dji-mic-buttons: dependencies, build, a LaunchAgent that starts it at login, and Hex settings.
# Arguments are passed to the tool, e.g. ./install.sh --key fn for Wispr Flow or FluidVoice.
set -e
cd "$(dirname "$0")"
DEST="$HOME/Library/Application Support/dji-mic-buttons"
PLIST="$HOME/Library/LaunchAgents/com.github.dji-mic-buttons.plist"

command -v brew >/dev/null || { echo "Homebrew is required: https://brew.sh"; exit 1; }
brew list liblc3 >/dev/null 2>&1 || brew install liblc3
if [ ! -d /Library/Audio/Plug-Ins/HAL/BlackHole2ch.driver ]; then
  brew install --cask blackhole-2ch       # asks for your password
  sudo killall coreaudiod                 # load the new device without a reboot
fi

./build.sh
ARGS=""; for a in "$@"; do ARGS="$ARGS<string>$a</string>"; done   # e.g. ./install.sh --key fn
mkdir -p "$DEST" "$HOME/Library/LaunchAgents"
cp dji-mic-buttons "$DEST/"

cat > "$PLIST" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>com.github.dji-mic-buttons</string>
  <key>ProgramArguments</key><array><string>$DEST/dji-mic-buttons</string>$ARGS</array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>$DEST/dji-mic-buttons.log</string>
  <key>StandardErrorPath</key><string>$DEST/dji-mic-buttons.log</string>
</dict></plist>
PL
launchctl bootout "gui/$(id -u)" "$PLIST" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"

if command -v hex >/dev/null && [ "$*" = "${*#*--key}" ]; then   # Hex uses Option, the default key
  hex settings set microphone "BlackHole 2ch"
  hex settings set sound_effects false     # a chime played to the DJI would mute the buttons
  hex restart
fi

cat <<MSG

Installed. Two one-time permissions (System Settings > Privacy & Security):
  1. Bluetooth:     allow "dji-mic-buttons" when macOS asks.
  2. Accessibility: add "$DEST/dji-mic-buttons" (needed to press keys).
Then: launchctl kickstart -k gui/$(id -u)/com.github.dji-mic-buttons
Log:  tail -f "$DEST/dji-mic-buttons.log"
MSG
