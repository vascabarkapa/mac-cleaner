#!/bin/bash
# Builds "Mac Cleaner.app" in the build/ folder.
#   bash build.sh             for this Mac
#   bash build.sh --release   for Apple silicon and Intel, plus a zip for a GitHub release
# Only needs the Xcode Command Line Tools (xcode-select --install).

set -euo pipefail
cd "$(dirname "$0")"

[ "$(uname -s)" = Darwin ] || { echo "This has to be built on a Mac."; exit 1; }
if ! command -v swiftc >/dev/null 2>&1; then
  echo "No Swift compiler found. Install the Command Line Tools:  xcode-select --install"
  exit 1
fi

RELEASE=0
case "${1:-}" in
  "")        ARCHS=$(uname -m) ;;
  --release) ARCHS="arm64 x86_64"; RELEASE=1 ;;
  *)         echo "Unknown option: $1"; exit 1 ;;
esac

APP="build/Mac Cleaner.app"
echo "→ Building $APP"
rm -rf "build"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "→ Compiling (takes ~30 s)…"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
pids=""
for arch in $ARCHS; do
  swiftc -O -parse-as-library -target "$arch-apple-macos13.0" src/*.swift -o "$TMP/$arch" &
  pids="$pids $!"
done
for pid in $pids; do wait "$pid"; done
lipo -create "$TMP"/* -output "$APP/Contents/MacOS/MacCleaner"

cp Info.plist "$APP/Contents/Info.plist"
cp mac-cleaner.sh "$APP/Contents/Resources/mac-cleaner.sh"
chmod +x "$APP/Contents/Resources/mac-cleaner.sh"
iconutil -c icns icon/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"

# strip the "downloaded from the internet" flag and sign locally (ad-hoc)
xattr -cr "$APP"
codesign --force --deep --sign - "$APP" >/dev/null

echo
echo "✓ Done: $(pwd)/$APP"
if [ "$RELEASE" -eq 1 ]; then
  ZIP="build/Mac-Cleaner-$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Info.plist).zip"
  ditto -c -k --norsrc --noextattr --noqtn --keepParent "$APP" "$ZIP"
  echo "✓ Zip:  $(pwd)/$ZIP"
  exit 0
fi
echo "  Drag it to Applications (or just double-click to open it)."
open -R "$APP"
