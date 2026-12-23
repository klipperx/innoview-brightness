#!/bin/zsh
# Builds the tool and installs the login helper for the current user. Usage: ./install.sh [0-100]   (default 100)
set -eu
LEVEL=${1:-100}
[[ $LEVEL == <0-100> ]] || { echo "Level must be 0-100"; exit 64 }
HERE=${0:A:h}; ID=local.innoview-brightness
APP="$HOME/Library/Application Support/innoview-brightness"
PLIST="$HOME/Library/LaunchAgents/$ID.plist"
LOG="$HOME/Library/Logs/innoview-brightness.log"
[[ $(sysctl -n hw.optional.arm64 2>/dev/null) == 1 ]] || { echo "This tool needs an Apple silicon Mac."; exit 1 }
xcode-select -p >/dev/null 2>&1 || { echo "Apple's Command Line Tools are needed. Install them with: xcode-select --install"; exit 1 }
clang -arch arm64 -fobjc-arc -Wall -O2 "$HERE/innoview-brightness.m" -o "$HERE/innoview-brightness" -framework AppKit -framework IOKit
mkdir -p "$APP" "${PLIST:h}" "${LOG:h}"
launchctl bootout "gui/$UID/$ID" 2>/dev/null && sleep 1 || true
install -m 755 "$HERE/innoview-brightness" "$APP/innoview-brightness"
cat > "$PLIST" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$ID</string>
  <key>ProgramArguments</key><array>
    <string>$APP/innoview-brightness</string><string>watch</string><string>$LEVEL</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
  <key>StandardOutPath</key><string>$LOG</string>
  <key>StandardErrorPath</key><string>$LOG</string>
</dict></plist>
XML
plutil -lint -s "$PLIST"
launchctl bootstrap "gui/$UID" "$PLIST"
echo "Installed. Brightness will return to $LEVEL. Log: $LOG"
