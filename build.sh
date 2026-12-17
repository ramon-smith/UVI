#!/bin/bash
# ./build.sh          builds build/UVI.app
# ./build.sh install  builds and copies it to /Applications
# ./build.sh check [png files...]   builds and runs the test tool (no files: fetches all sites live)
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
FLAGS=(-O -target arm64-apple-macos13)

if [ "${1:-}" = check ]; then
  shift
  # check.swift uses top-level code, so it is compiled as main.swift.
  cp Tools/check.swift build/main.swift
  xcrun swiftc "${FLAGS[@]}" -o build/check Sources/PNGRows.swift Sources/UVReader.swift Sources/Fetcher.swift build/main.swift
  cp Resources/uvi_glyph_templates.json build/
  exec build/check "$@"
fi

APP=build/UVI.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
xcrun swiftc "${FLAGS[@]}" -parse-as-library -o "$APP/Contents/MacOS/UVI" Sources/*.swift
cp Resources/uvi_glyph_templates.json "$APP/Contents/Resources/"
cp Info.plist "$APP/Contents/"
codesign --force --sign - "$APP" >/dev/null   # ad-hoc signature (needed for Launch at login)
echo "Built $APP"

if [ "${1:-}" = install ]; then
  pkill -x UVI 2>/dev/null || true
  rm -rf /Applications/UVI.app
  cp -R "$APP" /Applications/
  open /Applications/UVI.app
  echo "Installed /Applications/UVI.app"
fi
