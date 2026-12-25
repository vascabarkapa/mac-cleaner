#!/bin/bash
# Installs the latest release of Mac Cleaner in Applications and opens it.
#   curl -fsSL https://raw.githubusercontent.com/vascabarkapa/mac-cleaner/main/install.sh | bash
# Set INSTALL_DIR to install it somewhere else.

set -euo pipefail

REPO="https://github.com/vascabarkapa/mac-cleaner"
NAME="Mac Cleaner.app"
BUNDLE_ID="local.maccleaner"
TMP=""; STAGED=""

fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }
bundle_id() { /usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null || true; }
cleanup() { [ -z "$TMP" ] || rm -rf "$TMP"; [ -z "$STAGED" ] || rm -rf "$STAGED"; }

# called on the last line, so a download that breaks off halfway runs nothing
main() {
  local latest tag dir app new

  [ "$(uname -s)" = Darwin ] || fail "Mac Cleaner only runs on macOS."
  [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 13 ] || fail "Mac Cleaner needs macOS 13 or later."
  [ "$(id -u)" -ne 0 ] || fail "Run this without sudo."

  latest=$(curl -fsSLI -o /dev/null -w '%{url_effective}' "$REPO/releases/latest") || fail "Could not reach $REPO."
  tag=${latest##*/}
  case "$tag" in v[0-9]*) ;; *) fail "No release found at $REPO/releases." ;; esac

  dir=${INSTALL_DIR:-/Applications}
  if [ -z "${INSTALL_DIR:-}" ] && [ ! -w "$dir" ]; then dir="$HOME/Applications"; fi
  mkdir -p "$dir"
  app="$dir/$NAME"
  if [ -e "$app" ]; then
    [ "$(bundle_id "$app")" = "$BUNDLE_ID" ] || fail "$app is a different app. Move it away and try again."
    ! pgrep -f "$app/Contents/MacOS/" >/dev/null || fail "Mac Cleaner is open. Quit it and try again."
  fi

  trap cleanup EXIT
  TMP=$(mktemp -d)
  echo "Downloading Mac Cleaner ${tag#v}"
  curl -fL --progress-bar -o "$TMP/app.zip" "$REPO/releases/download/$tag/Mac-Cleaner-${tag#v}.zip" || fail "The download failed."
  ditto -x -k "$TMP/app.zip" "$TMP/unpacked" || fail "The download is damaged. Try again."
  new="$TMP/unpacked/$NAME"
  codesign --verify --deep --strict "$new" 2>/dev/null || fail "The download is damaged. Try again."
  [ "$(bundle_id "$new")" = "$BUNDLE_ID" ] || fail "The download does not contain Mac Cleaner."

  # copy next to the old version first, so a failed copy leaves the old one in place
  STAGED="$dir/.mac-cleaner-$$.app"
  ditto "$new" "$STAGED" || fail "Could not write to $dir."
  rm -rf "$app"
  mv "$STAGED" "$app"

  echo "Installed in $app"
  open "$app"
}

main
