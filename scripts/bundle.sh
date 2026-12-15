#!/bin/bash
# Assemble dist/Seek.app from the SwiftPM build (docs/ARCHITECTURE.md §8.9, docs/TESTING.md).
#
# Stops at the bundle: it never installs, launches, registers a login item or touches TCC.
# Signing: SEEK_SIGN_IDENTITY (or CSC_NAME) names a codesigning identity; without one, or with "-",
# the bundle is signed ad hoc, and TCC grants (Full Disk Access, folder access) are keyed to the
# cdhash, so they are lost on every rebuild. No network timestamp is requested, so signing works
# offline. The version is the repository's VERSION file; the icon is rendered from
# app/Resources/icon.svg by scripts/icon.sh. seek-cli ships inside the bundle at
# Contents/MacOS/seek-cli, signed with the same identity.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-release}"
APP="$ROOT/dist/Seek.app"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"

echo "==> swift build -c $CONFIG --package-path app"
swift build -c "$CONFIG" --package-path "$ROOT/app"
BINARY="$(swift build -c "$CONFIG" --package-path "$ROOT/app" --show-bin-path)/Seek"
echo "==> swift build -c $CONFIG --package-path core --product seek-cli"
swift build -c "$CONFIG" --package-path "$ROOT/core" --product seek-cli
CLI="$(swift build -c "$CONFIG" --package-path "$ROOT/core" --show-bin-path)/seek-cli"

echo "==> assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/Seek"
cp "$CLI" "$APP/Contents/MacOS/seek-cli"
# The app icon is built from its one source, app/Resources/icon.svg (§8.23); it is not committed.
"$ROOT/scripts/icon.sh" --icns "$APP/Contents/Resources/Seek.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Seek</string>
  <key>CFBundleDisplayName</key><string>Seek</string>
  <key>CFBundleIdentifier</key><string>dev.seek.Seek</string>
  <key>CFBundleExecutable</key><string>Seek</string>
  <key>CFBundleIconFile</key><string>Seek</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION%%-*}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <!-- Menu-bar only: no Dock icon, no menu bar of its own. -->
  <key>LSUIElement</key><true/>
  <key>NSDocumentsFolderUsageDescription</key>
  <string>Seek indexes the names of files in Documents so you can find them. It never reads their contents.</string>
  <key>NSDesktopFolderUsageDescription</key>
  <string>Seek indexes the names of files on the Desktop so you can find them. It never reads their contents.</string>
  <key>NSDownloadsFolderUsageDescription</key>
  <string>Seek indexes the names of files in Downloads so you can find them. It never reads their contents.</string>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" >/dev/null

IDENTITY="${SEEK_SIGN_IDENTITY:-${CSC_NAME:-}}"
if [ -z "$IDENTITY" ] || [ "$IDENTITY" = "-" ]; then
  echo "==> WARNING: ad-hoc signing. TCC grants (Full Disk Access, folder access) will not survive a rebuild;"
  echo "    set SEEK_SIGN_IDENTITY to a codesigning identity to keep them (§8.9)."
  codesign --force --sign - "$APP/Contents/MacOS/seek-cli"
  codesign --force --sign - "$APP"
else
  echo "==> signing as $IDENTITY (no network timestamp)"
  codesign --force --options runtime --timestamp=none --sign "$IDENTITY" "$APP/Contents/MacOS/seek-cli"
  codesign --force --options runtime --timestamp=none --sign "$IDENTITY" "$APP"
fi
codesign --verify --strict "$APP"
echo "==> $APP ${VERSION} ($(codesign -dv "$APP" 2>&1 | grep -E '^(Identifier|Signature)' | tr '\n' ' '))"
