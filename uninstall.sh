#!/bin/bash
# Removes Pineapple Bug Capture. Asks before deleting recordings.
set -uo pipefail
HOME_DIR="$HOME/.pineapple-bug-capture"
BUILD="$HOME/.pineapple-bug-capture-build"
APP="/Applications/Pineapple Bug Capture.app"
ID="io.github.sarmortez.pineapplebugcapture"
for l in "$ID" "$ID.cleanup" "$ID.night"; do
  launchctl bootout "gui/$UID/$l" 2>/dev/null
  rm -f "$HOME/Library/LaunchAgents/$l.plist"
done
pkill -TERM -U "$UID" -f "^$APP/Contents/MacOS/SpokenBugCapture"   # a copy macOS reopened itself
rm -f "$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts/io.github.sarmortez.pineapplebugcapture.json"
[ ! -d "$APP" ] || rm -r "$APP"
[ ! -d "$BUILD" ] || rm -r "$BUILD"
[ ! -f "$HOME_DIR/signing.keychain-db" ] || security delete-keychain "$HOME_DIR/signing.keychain-db"
rm -f "$HOME_DIR/signing.password"
[ ! -d "$HOME/pineapple-bug-capture-work" ] || rm -rf "$HOME/pineapple-bug-capture-work"   # the tool's own copies of the projects' code
for d in extension venv run report; do [ ! -d "$HOME_DIR/$d" ] || rm -r "${HOME_DIR:?}/$d"; done
if [ -d "$HOME_DIR" ]; then
  n=$(find "$HOME_DIR/moments" "$HOME_DIR"/projects/*/moments -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l | tr -d ' ')
  printf 'Delete all recordings, %s saved moments and your settings too? Type yes to delete: ' "$n"
  read -r answer || answer=""
  if [ "$answer" = yes ]; then rm -r "$HOME_DIR"; echo "Deleted."; else echo "Kept in $HOME_DIR"; fi
fi
echo "Removed. In Chrome, remove \"Pineapple Bug Capture\" at chrome://extensions. In System Settings, Privacy & Security, you can also remove its Screen Recording and Microphone entries."
echo "The transcription model (3 GB) stays in ~/.cache/huggingface, because other tools may use it."
