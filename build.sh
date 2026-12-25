#!/bin/bash
# Pravi "Mac Cleaner.app" u folderu build/.  Pokretanje:  bash build.sh
# Treba samo Xcode Command Line Tools (xcode-select --install).

set -euo pipefail
cd "$(dirname "$0")"

[ "$(uname -s)" = Darwin ] || { echo "Ovo se pravi na Macu."; exit 1; }
if ! command -v swiftc >/dev/null 2>&1; then
  echo "Nema Swift kompajlera. Instaliraj Command Line Tools:  xcode-select --install"
  exit 1
fi

APP="build/Mac Cleaner.app"
echo "→ Pravim $APP"
rm -rf "build"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "→ Kompajliram (traje ~30 s)…"
swiftc -O -parse-as-library \
  -target "$(uname -m)-apple-macos13.0" \
  src/MacCleaner.swift \
  -o "$APP/Contents/MacOS/MacCleaner"

cp Info.plist "$APP/Contents/Info.plist"
cp mac-cleaner.sh "$APP/Contents/Resources/mac-cleaner.sh"
chmod +x "$APP/Contents/Resources/mac-cleaner.sh"
iconutil -c icns icon/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"

# skini oznaku "preuzeto sa interneta" i potpiši lokalno (ad-hoc)
xattr -cr "$APP"
codesign --force --deep --sign - "$APP" >/dev/null

echo
echo "✓ Gotovo: $(pwd)/$APP"
echo "  Prevuci je u Applications (ili je samo otvori dvoklikom)."
open -R "$APP"
