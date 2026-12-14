#!/bin/bash
# End-to-end check of the built app without taking the screen (docs/TESTING.md, ROADMAP phase S).
#
# Launches dist/Seek.app's binary with SEEK_QUIET=1 SEEK_NULL_OPEN=1 and a fresh SEEK_HOME, drives
# query -> key down -> activate over --ctl, and asserts: the recorded action names the selected
# fixture path; a dry run records nothing; the window server lists no on-screen window for the
# process even while the panel is "shown"; the panel is created once; a second launch toggles the
# first and exits (§8.7). Kills only the PIDs it started and removes its temp dir.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="${1:-$ROOT/dist/Seek.app/Contents/MacOS/Seek}"
[ -x "$BIN" ] || { echo "e2e-quiet: no app at $BIN (run scripts/bundle.sh)"; exit 2; }

SEEK_HOME="$(mktemp -d -t seek-e2e)"
export SEEK_HOME SEEK_QUIET=1 SEEK_NULL_OPEN=1 SEEK_ENGINE=fixture

PID=""
SECOND=""
cleanup() {
  for p in $SECOND $PID; do
    if kill -0 "$p" 2>/dev/null; then kill "$p"; wait "$p" 2>/dev/null || true; fi
  done
  rm -rf "$SEEK_HOME"
}
trap cleanup EXIT

fail() { echo "e2e-quiet: FAIL: $*"; echo "--- app log"; cat "$SEEK_HOME/app.log" || true; exit 1; }
ctl() { "$BIN" --ctl "$@"; }
# json <reply> <python expression over `j`> — prints the value.
json() { /usr/bin/python3 -I -c 'import json,sys; j=json.loads(sys.argv[1]); print(eval(sys.argv[2]))' "$1" "$2"; }

"$BIN" >"$SEEK_HOME/app.log" 2>&1 &
PID=$!
for _ in $(seq 50); do [ -S "$SEEK_HOME/ctl.sock" ] && break; sleep 0.1; done
[ -S "$SEEK_HOME/ctl.sock" ] || fail "no control socket after 5 s"

status="$(ctl status)"
[ "$(json "$status" 'j["quiet"]')" = "True" ] || fail "not quiet: $status"
[ "$(json "$status" 'j["hotkey"]')" = "not registered (SEEK_QUIET=1)" ] || fail "hotkey registered: $status"

expected="/Applications/Visual Studio Code.app"   # fixture item 2; both items 1 and 2 contain "a"
reply="$(ctl query a)"
[ "$(json "$reply" 'j["hits"][1]["path"]')" = "$expected" ] || fail "query a: $reply"
reply="$(ctl key down)"
[ "$(json "$reply" 'j["selected"]')" = "1" ] || fail "key down: $reply"

reply="$(ctl activate --dry-run)"
[ "$(json "$reply" 'j["path"]')" = "$expected" ] || fail "dry run: $reply"
[ ! -e "$SEEK_HOME/seek-actions.jsonl" ] || fail "dry run recorded an action"

reply="$(ctl toggle)"
[ "$(json "$reply" 'j["shown"]')" = "True" ] || fail "toggle: $reply"
onscreen="$(swift "$ROOT/scripts/onscreen-windows.swift" "$PID")"
[ "$onscreen" = "0" ] || fail "window server lists $onscreen on-screen windows for pid $PID"
ctl toggle >/dev/null; ctl toggle >/dev/null
status="$(ctl status)"
[ "$(json "$status" 'j["visibleWindows"]')" = "0" ] || fail "visible windows: $status"
[ "$(json "$status" 'j["panelInstances"]')" = "1" ] || fail "panel rebuilt: $status"

ctl query a >/dev/null
ctl key down >/dev/null
reply="$(ctl activate)"
[ "$(json "$reply" 'j["path"]')" = "$expected" ] || fail "activate: $reply"
recorded="$(cat "$SEEK_HOME/seek-actions.jsonl")"
[ "$recorded" = "{\"action\":\"open\",\"path\":\"$expected\"}" ] || fail "recorded: $recorded"

# §8.7: a second launch toggles the first and exits.
before="$(json "$(ctl status)" 'j["shown"]')"
"$BIN" >>"$SEEK_HOME/app.log" 2>&1 &
SECOND=$!
for _ in $(seq 50); do kill -0 "$SECOND" 2>/dev/null || break; sleep 0.1; done
kill -0 "$SECOND" 2>/dev/null && fail "second instance did not exit"
wait "$SECOND" || fail "second instance exited non-zero"
SECOND=""
after="$(json "$(ctl status)" 'j["shown"]')"
[ "$before" != "$after" ] || fail "second launch did not toggle (shown stayed $before)"
onscreen="$(swift "$ROOT/scripts/onscreen-windows.swift" "$PID")"
[ "$onscreen" = "0" ] || fail "window server lists $onscreen on-screen windows for pid $PID"

echo "e2e-quiet: OK (pid $PID; recorded $recorded; on-screen windows 0; panel instances 1)"
