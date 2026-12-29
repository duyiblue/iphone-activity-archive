#!/bin/sh
set -eu
cd "$(dirname "$0")"
app="$PWD/.build/iPhone Activity Archive.app"
mkdir -p "$app/Contents/MacOS"
cp Sources/Info.plist "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist"
sh scripts/compile.sh Sources/main.swift -o "$app/Contents/MacOS/iPhoneActivityArchive"
codesign --force --sign - --options runtime "$app"
codesign --verify --strict "$app"
printf 'Built %s\nMove the app to ~/Applications before opening it.\n' "$app"
