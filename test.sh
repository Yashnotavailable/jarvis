#!/bin/zsh
# Runs the logic checks and the spoken conversations side by side (about 30 seconds). Build first.
cd "${0:A:h}"
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
mkdir "$OUT/src"; cp Tests/checks.swift "$OUT/src/main.swift"
( swiftc -swift-version 5 -enable-bare-slash-regex -target arm64-apple-macos26.0 \
    ${(f)"$(ls Sources/*.swift | grep -v main.swift)"} "$OUT/src/main.swift" -o "$OUT/checks" && "$OUT/checks" ) & A=$!
python3 Tests/conversations.py "$PWD/build/Jarvis.app/Contents/MacOS/Jarvis" & B=$!
wait $A; a=$?; wait $B; b=$?
exit $(( a || b ))
