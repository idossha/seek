#!/usr/bin/env bash
# Regenerates the site's screenshots: website/public/shots/<name>.png and <name>.dark.png.
#
# Each is a real render of Seek's panel by the hidden harness (`Seek --render panel`, docs/
# ARCHITECTURE.md §9) against its fixture engine — never a capture of the display, never a window
# on screen (SEEK_QUIET=1), never the owner's state: SEEK_HOME and HOME point at a scratch folder and
# an invented home, so every path in a picture reads `~/…` and no real name can appear. The layout
# file the harness writes beside each render holds absolute paths, so it stays in the scratch folder
# and is never committed. The fixture matches by substring, not by §5, so the shots show the panel,
# not ranking; the demo on the landing page and tests/unit/agreement.test.ts cover ranking.
#
# Usage: website/scripts/shots.sh   (macOS with the app package built or buildable)
set -euo pipefail
cd "$(dirname "$0")/../.."
OUT=website/public/shots
SCRATCH=$(mktemp -d)
trap 'rm -rf "$SCRATCH"' EXIT
swift build --package-path app >/dev/null
BIN=$(swift build --package-path app --show-bin-path)/Seek
mkdir -p "$OUT"

PAPER='Tavrin_2018_Precise-Reef-Bleaching-Maps_Accepted-Manuscript.pdf'
shot() { # name, state JSON (without appearance)
  local name=$1 state=$2
  for look in light dark; do
    local file="$OUT/$name.png"
    [ "$look" = dark ] && file="$OUT/$name.dark.png"
    SEEK_QUIET=1 SEEK_NULL_OPEN=1 SEEK_HOME="$SCRATCH/home" HOME=/Users/user CFFIXED_USER_HOME=/Users/user \
      "$BIN" --render panel --state "${state%\}},\"appearance\":\"$look\"}" --out "$file" --layout "$SCRATCH/$name.$look.json" 2>/dev/null
    # Guard: nothing machine-specific may reach a committed picture's text.
    if grep -q -e "$(id -un)" -e "/Users/[a-z]" "$SCRATCH/$name.$look.json"; then
      echo "shots: $name ($look) layout names a real path" >&2
      exit 1
    fi
  done
  echo "shots: $name"
}

shot results  '{"query":"reef","preview":false}'
shot typo     '{"query":"reef","preview":false,"selected":2,"tiers":{"'"$PAPER"'":"typo"}}'
shot scope    '{"scopes":["~/Documents/Papers"],"preview":false}'
shot preview  '{"query":"reef","selected":1,"preview":true}'
shot menu     '{"query":"reef","selected":1,"preview":false,"menu":{}}'
shot trash    '{"query":"reef","selected":1,"preview":false,"menu":{"trash":true}}'
shot recents  '{"recent":["Safari","'"$PAPER"'","Papers","PolyGlyph"],"preview":false}'
