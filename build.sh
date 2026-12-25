#!/bin/bash
# Builds "Mac Cleaner.app" in the build/ folder.  Run:  bash build.sh
# Only needs the Xcode Command Line Tools (xcode-select --install).

set -euo pipefail
cd "$(dirname "$0")"

[ "$(uname -s)" = Darwin ] || { echo "This has to be built on a Mac."; exit 1; }
if ! command -v swiftc >/dev/null 2>&1; then
  echo "No Swift compiler found. Install the Command Line Tools:  xcode-select --install"
  exit 1
fi

APP="build/Mac Cleaner.app"
echo "→ Building $APP"
rm -rf "build"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "→ Compiling (takes ~30 s)…"
swiftc -O -parse-as-library \
  -target "$(uname -m)-apple-macos13.0" \
  src/MacCleaner.swift \
  -o "$APP/Contents/MacOS/MacCleaner"

cp Info.plist "$APP/Contents/Info.plist"
cp mac-cleaner.sh "$APP/Contents/Resources/mac-cleaner.sh"
chmod +x "$APP/Contents/Resources/mac-cleaner.sh"
iconutil -c icns icon/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"

# strip the "downloaded from the internet" flag and sign locally (ad-hoc)
xattr -cr "$APP"
codesign --force --deep --sign - "$APP" >/dev/null

echo
echo "✓ Done: $(pwd)/$APP"
echo "  Drag it to Applications (or just double-click to open it)."
open -R "$APP"
