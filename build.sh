#!/bin/zsh
# Builds build/Jarvis.app. Pass --run to open it afterwards.
set -e
cd "${0:A:h}"
APP=build/Jarvis.app
id() { codesign -dvvv "$APP" 2>&1 | grep '^CDHash=' || true; }
OLD=$(id)
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -enable-bare-slash-regex -target arm64-apple-macos26.0 Sources/*.swift -o "$APP/Contents/MacOS/Jarvis"
cp Info.plist "$APP/Contents/Info.plist"
[[ -f docs/AppIcon.icns ]] && cp docs/AppIcon.icns "$APP/Contents/Resources/"
codesign --force --sign - "$APP" 2>/dev/null
echo "Built $PWD/$APP"
# macOS ties the Accessibility permission to one exact build. Clear Jarvis's old entry so it can ask again,
# instead of showing a switch that is on but does nothing.
if [[ -n "$OLD" && "$OLD" != "$(id)" ]]; then tccutil reset Accessibility local.jarvis.assistant >/dev/null 2>&1 || true; fi
if [[ "$1" == "--run" ]]; then
  pkill -f "$PWD/$APP/Contents/MacOS/Jarvis" && sleep 1 || true
  open "$APP"
fi
