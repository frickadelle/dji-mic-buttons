#!/bin/sh
# Remove the LaunchAgent and the installed binary. BlackHole and liblc3 stay; remove them with brew if you like.
PLIST="$HOME/Library/LaunchAgents/com.github.dji-mic-buttons.plist"
launchctl bootout "gui/$(id -u)" "$PLIST" 2>/dev/null
rm -f "$PLIST"; rm -rf "$HOME/Library/Application Support/dji-mic-buttons"
command -v hex >/dev/null && echo 'Hex still records from "BlackHole 2ch": pick your mic again in Hex settings.'
echo "Removed dji-mic-buttons."
