#!/bin/bash
# Builds, signs and installs the spoken bug capture tool for the person who runs it.
# Run it again to update: settings, recordings and the Mac's permissions are kept.
#   install.sh [--project "<name>" <address>] [--without-recheck] [--without-study]
#         --project: record this web app, for example --project "My shop" https://shop.example.com. Without it you add
#                          a project in the app, where Claude sets it up with you.
#         --without-study: for a colleague who only collects: no nightly study of the moments (that needs Claude Code).
#                          They send their moments with Export.
#         --without-recheck: skip the end-of-day check (1.5 GB, plus a 3 GB model if it is not on this Mac yet)
set -euo pipefail
OWN_PATH="$PATH"
export PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

SRC="$(cd "$(dirname "$0")" && pwd)"
HOME_DIR="$HOME/.pineapple-bug-capture"
BUILD="$HOME/.pineapple-bug-capture-build"
APP="/Applications/Pineapple Bug Capture.app"
ID="io.github.sarmortez.pineapplebugcapture"
AGENTS="$HOME/Library/LaunchAgents"
HOSTS="$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts"
CERT="Pineapple Bug Capture (this Mac)"   # keep this name and the ID: the Mac ties the permissions to them
KEYS="$HOME_DIR/signing.keychain-db"
say() { printf '%s\n' "$*"; }
stop() { say "Not installed: $*" >&2; exit 1; }

[ "$(uname -s)" = Darwin ] || stop "this tool works only on a Mac."
[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 26 ] || stop "macOS 26 or later is needed (this Mac has $(sw_vers -productVersion))."
[ "$(uname -m)" = arm64 ] || stop "a Mac with Apple silicon is needed."
xcrun --find swift >/dev/null 2>&1 || stop "Xcode or its command line tools are needed. Run: xcode-select --install"
[ -d "/Applications/Google Chrome.app" ] || say "Note: Google Chrome is not in Applications. The recorder needs it."

PROJECT=""; ADDRESS=""
for ((i = 1; i <= $#; i++)); do
  if [ "${!i}" = --project ]; then a=$((i + 1)); b=$((i + 2)); PROJECT="${!a:-}"; ADDRESS="${!b:-}"; ADDRESS="${ADDRESS%/}"
    [ -n "$PROJECT" ] && [[ "$ADDRESS" =~ ^https?://[A-Za-z0-9.-]+(:[0-9]+)?$ ]] || stop "--project needs a name and an address without a path: --project \"My shop\" https://shop.example.com"
  fi
done
if [ -d "$APP" ] && [ "$(plutil -extract CFBundleIdentifier raw "$APP/Contents/Info.plist" 2>/dev/null)" != "$ID" ]; then
  stop "another app is already at $APP. Remove it first; the two cannot run side by side."
fi

umask 077
mkdir -p "$HOME_DIR/run" "$BUILD" "$AGENTS" "$HOSTS"
chmod 700 "$HOME_DIR"
tmutil addexclusion "$HOME_DIR" "$BUILD" >/dev/null 2>&1 || say "Note: could not exclude the recordings from Time Machine. Please exclude $HOME_DIR yourself."

say "Building (about a minute the first time)..."
swift build -c release --package-path "$SRC/recorder" --scratch-path "$BUILD" >"$BUILD/build.log" 2>&1 || { tail -20 "$BUILD/build.log"; stop "the build failed. Full log: $BUILD/build.log"; }

# One certificate per Mac, in a keychain of its own. The Mac ties the permissions to it, so they survive updates.
if [ ! -f "$KEYS" ] || [ ! -f "$HOME_DIR/signing.password" ]; then
  T="$(mktemp -d "$HOME_DIR/run/cert.XXXXXX")"
  openssl rand -hex 24 >"$HOME_DIR/signing.password"
  P="$(cat "$HOME_DIR/signing.password")"
  printf '[req]\ndistinguished_name=d\nx509_extensions=v\nprompt=no\n[d]\nCN=%s\n[v]\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=critical,codeSigning\nbasicConstraints=critical,CA:false\n' "$CERT" >"$T/c.cnf"
  openssl req -x509 -newkey rsa:2048 -nodes -keyout "$T/k.pem" -out "$T/c.pem" -days 7300 -config "$T/c.cnf" 2>/dev/null
  openssl pkcs12 -export -inkey "$T/k.pem" -in "$T/c.pem" -out "$T/i.p12" -passout "pass:$P"
  [ ! -f "$KEYS" ] || security delete-keychain "$KEYS"
  security create-keychain -p "$P" "$KEYS"
  security unlock-keychain -p "$P" "$KEYS"
  security import "$T/i.p12" -k "$KEYS" -P "$P" -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple: -s -k "$P" "$KEYS" >/dev/null 2>&1
  rm -f "$T/c.cnf" "$T/k.pem" "$T/c.pem" "$T/i.p12"; rmdir "$T"
fi
P="$(cat "$HOME_DIR/signing.password")"
security unlock-keychain -p "$P" "$KEYS"

VERSION="$(plutil -extract version raw "$SRC/extension/manifest.json")"
NEW="$BUILD/Pineapple Bug Capture.app"
[ ! -d "$NEW" ] || rm -r "$NEW"
mkdir -p "$NEW/Contents/MacOS" "$NEW/Contents/Resources"
cp "$BUILD/release/SpokenBugCapture" "$BUILD/release/sbc-relay" "$NEW/Contents/MacOS/"
cp "$SRC/settings.default.json" "$SRC/recheck/transcribe.py" "$SRC/logo/pineapple.icns" "$NEW/Contents/Resources/"
cat >"$NEW/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$ID</string>
<key>CFBundleName</key><string>Pineapple Bug Capture</string>
<key>CFBundleIconFile</key><string>pineapple</string>
<key>CFBundleExecutable</key><string>SpokenBugCapture</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$VERSION</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSUIElement</key><true/>
<key>NSMicrophoneUsageDescription</key><string>Hears your trigger word while the web app is in front. The sound stays on this Mac.</string>
<key>NSSpeechRecognitionUsageDescription</key><string>Recognises the spoken phrases on this Mac.</string>
</dict></plist>
P
chmod -R u=rwX,go=rX "$NEW"
codesign --force --keychain "$KEYS" --identifier "$ID.relay" -s "$CERT" "$NEW/Contents/MacOS/sbc-relay" 2>/dev/null
codesign --force --keychain "$KEYS" --identifier "$ID" -s "$CERT" "$NEW" 2>/dev/null
codesign --verify --strict "$NEW" || stop "the app could not be signed."

# Replace the running copy.
launchctl bootout "gui/$UID/$ID" 2>/dev/null || true
# macOS itself reopens the app after a permission is given; that copy does not belong to launchd.
RUNNING="^/Applications/Pineapple Bug Capture.app/Contents/MacOS/SpokenBugCapture"
pkill -TERM -U "$UID" -f "$RUNNING" || true
for _ in {1..50}; do pgrep -qf "$RUNNING" || break; sleep 0.5; done
! pgrep -qf "$RUNNING" || stop "the running copy does not close. Choose Quit in its menu and run this again."
[ ! -d "$APP" ] || rm -r "$APP"
cp -R "$NEW" "$APP"

if [ -n "$PROJECT" ]; then
  /usr/bin/python3 - "$HOME_DIR/settings.json" "$PROJECT" "$ADDRESS" <<'PY'
import json, os, sys
f, name, address = sys.argv[1:]
s = json.load(open(f)) if os.path.exists(f) else {}
s.update(projectName=name[:40], addresses=[address], currentProject="")
json.dump(s, open(f, "w"), indent=2, ensure_ascii=False)
PY
fi

# The add-on's installed copy, for the addresses of every project.
EXT="$HOME_DIR/extension"
mkdir -p "$EXT"
cp "$SRC/extension/"* "$EXT/"
mkdir -p "$HOME_DIR/report"
cp "$SRC/report/moments.py" "$SRC/report/projects.py" "$SRC/settings.default.json" "$SRC/report/project.md" "$SRC/report/project-readme.md" "$HOME_DIR/report/"
/usr/bin/python3 "$HOME_DIR/report/projects.py" addon
cat >"$HOSTS/io.github.sarmortez.pineapplebugcapture.json" <<P
{
  "name": "io.github.sarmortez.pineapplebugcapture",
  "description": "Connects the Pineapple Bug Capture add-on to the recorder on this Mac",
  "path": "$APP/Contents/MacOS/sbc-relay",
  "type": "stdio",
  "allowed_origins": ["chrome-extension://$(cat "$SRC/extension/extension-id.txt")/"]
}
P

# The speech model of macOS, then the more accurate one for the end-of-day check.
"$APP/Contents/MacOS/SpokenBugCapture" --speech-model || say "Note: the live phrases need the Mac's speech model. Run the installer again when you are online."
if [[ " $* " != *" --without-recheck "* ]]; then
  PY=""
  for c in python3.13 python3.12 python3.11 python3.10 python3 /opt/homebrew/bin/python3.13 /opt/homebrew/bin/python3.12 /opt/homebrew/bin/python3.11; do
    p="$(command -v "$c" || true)"
    if [ -n "$p" ] && "$p" -c 'import sys,platform; sys.exit(not ((3,10)<=sys.version_info[:2]<=(3,13) and platform.machine()=="arm64"))' 2>/dev/null; then PY="$p"; break; fi
  done
  if [ -z "$PY" ]; then
    say "Note: the end-of-day check needs Python 3.10 to 3.13. Install one (brew install python@3.13) and run this again. Everything else works."
  else
    [ -x "$HOME_DIR/venv/bin/python" ] || { say "Setting up the end-of-day check..."; "$PY" -m venv "$HOME_DIR/venv"; }
    "$HOME_DIR/venv/bin/python" -c 'import mlx_whisper' 2>/dev/null || "$HOME_DIR/venv/bin/pip" install -q --disable-pip-version-check mlx-whisper==0.4.3
    MODEL="$(plutil -extract recheckModel raw "$SRC/settings.default.json")"
    "$HOME_DIR/venv/bin/python" - "$MODEL" <<'PY' || say "Note: the model for the end-of-day check could not be downloaded. Run the installer again when you are online."
import sys
from huggingface_hub import snapshot_download
try:
    snapshot_download(sys.argv[1], local_files_only=True)
except Exception:
    print("Downloading the transcription model (3 GB, once)...", flush=True)
    snapshot_download(sys.argv[1])
PY
  fi
fi

# The report: scripts and the instructions for Claude. The code of each project is copied by the night's work itself.
REPORT="$HOME_DIR/report"
if [[ " $* " == *" --without-study "* ]]; then
  rm -f "$REPORT/night.py" "$REPORT/setup.py"
  launchctl bootout "gui/$UID/$ID.night" 2>/dev/null || true
  rm -f "$AGENTS/$ID.night.plist"
else
  MISSING=""
  for c in claude git; do (PATH="$PATH:$OWN_PATH"; command -v "$c") >/dev/null || MISSING="$MISSING $c"; done
  if [ -n "$MISSING" ]; then
    say "Note: the study needs$MISSING. Install that and run this again. Recording, the report and Export work without it."
  else
    cp "$SRC/report/night.py" "$SRC/report/SKILL.md" "$SRC/report/setup.py" "$SRC/report/SETUP.md" "$REPORT/"
    # Without the folders macOS guards (Dropbox and the like): opening one from a background job waits for a click.
    printf '%s' "$OWN_PATH" | tr ':' '\n' | while read -r p; do
      [ -d "$p" ] || continue
      case "$p $(cd "$p" 2>/dev/null && pwd -P)" in *Dropbox*|*/Library/*|*/Documents*|*/Desktop*|*/Downloads*|*/.claude/*|*/Volumes/*) ;; *) printf '%s:' "$p" ;; esac
    done | sed 's/:$//' >"$REPORT/path.txt"
  fi
fi

agent() { # <label> <what to do>
  printf '<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n<plist version="1.0"><dict><key>Label</key><string>%s</string><key>AssociatedBundleIdentifiers</key><string>%s</string>%s</dict></plist>\n' "$1" "$ID" "$2" >"$AGENTS/$1.plist"
  launchctl bootout "gui/$UID/$1" 2>/dev/null || true
  for _ in 1 2 3 4 5 6; do launchctl bootstrap "gui/$UID" "$AGENTS/$1.plist" 2>/dev/null && return 0; sleep 1; done
  stop "macOS did not accept the background item $1."
}
BIN="$APP/Contents/MacOS/SpokenBugCapture"
agent "$ID.cleanup" "<key>ProgramArguments</key><array><string>$BIN</string><string>--cleanup</string></array><key>StartInterval</key><integer>3600</integer><key>RunAtLoad</key><true/><key>ProcessType</key><string>Background</string>"
if [ -f "$REPORT/night.py" ]; then
  # An update must not cut the night's work short.
  if ! launchctl print "gui/$UID/$ID.night" 2>/dev/null | grep -q "state = running"; then
    agent "$ID.night" "<key>ProgramArguments</key><array><string>/usr/bin/python3</string><string>$REPORT/night.py</string></array><key>ProcessType</key><string>Standard</string>"
  fi
fi
# In the menu bar after login, and back after a crash. It records only after you press Start.
agent "$ID" "<key>ProgramArguments</key><array><string>$BIN</string></array><key>RunAtLoad</key><true/><key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict><key>ProcessType</key><string>Interactive</string>"

cat <<P

Installed. The pineapple in the menu bar is the recorder.
$( [ -f "$HOME_DIR/run/addon-seen" ] && echo "This was an update: the add-on reloads by itself and nothing else is needed." || cat <<Q

Only you can do the next steps, once:

1. In Chrome, open chrome://extensions, turn on "Developer mode" (top right), press "Load unpacked"
   and choose this folder (Command+Shift+G lets you paste it):
   $EXT
2. Click the pineapple in the menu bar, then Start. Allow Screen Recording and the Microphone when the Mac asks.
   If it asks you to reopen the app, do so: it carries on by itself.
   Without a project yet, Start asks for the web app you want to record.
Q
)
P
