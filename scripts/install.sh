#!/bin/bash
# Install Seek for the owner (docs/ARCHITECTURE.md §8.9, §8.10; README "Install").
#
# Release build -> scripts/bundle.sh -> copy Seek.app to ${SEEK_INSTALL_DIR:-$HOME/Applications} ->
# print next steps -> stop. It never launches Seek, registers a login item, changes a hotkey, writes
# a config file or touches another launcher.
#
# Signing identity, first that applies:
#   SEEK_SIGN_IDENTITY  (set it to "-" to force ad-hoc signing)
#   CSC_NAME
#   the one valid "Developer ID Application" identity in the keychain, if there is exactly one
#   ad hoc — Full Disk Access is then lost on every rebuild (TCC keys a grant on the signature)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEST_DIR="${SEEK_INSTALL_DIR:-$HOME/Applications}"
DEST="$DEST_DIR/Seek.app"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"

IDENTITY="${SEEK_SIGN_IDENTITY:-${CSC_NAME:-}}"
if [ -z "$IDENTITY" ]; then
  # Reads the keychain's identity list (no secret is read, nothing is changed).
  found="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | sort -u)"
  if [ -n "$found" ] && [ "$(printf '%s\n' "$found" | wc -l | tr -d ' ')" = "1" ]; then
    IDENTITY="$found"
    echo "==> using the only Developer ID Application identity in the keychain: $IDENTITY"
  else
    IDENTITY="-"
    [ -n "$found" ] && echo "==> several Developer ID Application identities found; set SEEK_SIGN_IDENTITY to choose one"
  fi
fi
if [ "$IDENTITY" = "-" ]; then
  echo "==> WARNING: signing ad hoc. macOS keys Full Disk Access on the signature, so the grant is lost"
  echo "    every time you rebuild and reinstall. Set SEEK_SIGN_IDENTITY to a codesigning identity to keep it."
fi

SEEK_SIGN_IDENTITY="$IDENTITY" "$ROOT/scripts/bundle.sh" release

echo "==> installing $ROOT/dist/Seek.app -> $DEST"
mkdir -p "$DEST_DIR"
rm -rf "$DEST"
ditto "$ROOT/dist/Seek.app" "$DEST"
codesign --verify --strict "$DEST"

cat <<EOF

Seek $VERSION is installed at $DEST (not started).
seek-cli is inside it: $DEST/Contents/MacOS/seek-cli
  (optional) ln -s "$DEST/Contents/MacOS/seek-cli" ~/.local/bin/seek-cli

Next steps (see README.md):
  1. If an older Seek is running, choose Quit Seek from its menu-bar item first.
  2. Optional, while Seek is not running: seed launch history from Vicinae
       "$DEST/Contents/MacOS/seek-cli" import vicinae --dry-run   # then again without --dry-run
  3. Start it:  open "$DEST"
     The default hotkey is option+space; your current launcher on cmd+space is untouched.
  4. Grant Full Disk Access: menu-bar item > "Grant Full Disk Access…", switch Seek on in the list.
  5. Log: ~/Library/Application Support/Seek/seek.log · health: seek-cli doctor
EOF
