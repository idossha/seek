#!/bin/bash
# End-to-end on the real Engine, hidden and deterministic (docs/TESTING.md; ROADMAP M4).
#
# A temp SEEK_HOME whose config.json points `roots` at a generated temp tree. Launches the bundled
# binary as a child of this shell with SEEK_QUIET=1 SEEK_NULL_OPEN=1 (never `open`: that would make
# the app its own TCC subject and could put a permission prompt on screen), over a stale ctl.sock a
# "crashed" instance left behind, and asserts:
#   query -> key down -> dry-run (records nothing) -> activate (recorded) -> frecency learned: the
#   same query now ranks the activated file first; a file created in the tree is searchable within
#   2 s; the Privacy-pane menu action is recorded, not performed; the log holds no query text or tree
#   path; after SIGTERM and a restart the answers come from the snapshot (lastFullScan unchanged).
#   §8.15: Tab on a folder row lists the folder (directories first), typing then finds only the hit
#   inside it, Shift-Tab pops. §8.17: the activated query is in history.json and, after the restart,
#   ↑ recalls it; ↓ restores the empty draft. §8.18: ⌘K → "terminal" → the dry run reports the default
#   terminal argv and records nothing; activate records that argv (never runs it) and hides.
# Kills only the PIDs it started and removes its temp dir.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="${1:-$ROOT/dist/Seek.app/Contents/MacOS/Seek}"
[ -x "$BIN" ] || { echo "e2e-engine: no app at $BIN (run scripts/bundle.sh)"; exit 2; }

BASE="$(cd "$(mktemp -d -t seek-eng)" && pwd -P)"
SEEK_HOME="$BASE/h"
TREE="$BASE/t"
export SEEK_HOME SEEK_QUIET=1 SEEK_NULL_OPEN=1
unset SEEK_ENGINE
PID=""
cleanup() {
  if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then kill "$PID"; wait "$PID" 2>/dev/null || true; fi
  rm -rf "$BASE"
}
trap cleanup EXIT

fail() { echo "e2e-engine: FAIL: $*"; echo "--- app log"; cat "$BASE/app.log" || true; exit 1; }
ctl() { "$BIN" --ctl "$@"; }
json() { /usr/bin/python3 -I -c 'import json,sys; j=json.loads(sys.argv[1]); print(eval(sys.argv[2]))' "$1" "$2"; }
now() { /usr/bin/python3 -I -c 'import time; print(time.time())'; }

# The tree: two files that both match "quokka" (the shorter name ranks first by §5), filler, depth.
mkdir -p "$SEEK_HOME" "$TREE/docs" "$TREE/archive/2019" "$TREE/deep/a/b/c" "$TREE/burrow/sub"
touch "$TREE/docs/quokka.txt" "$TREE/archive/2019/quokka-field-survey-notes.txt"
# §8.15: a folder to Tab into; "numbat" names one file inside it and one outside.
touch "$TREE/burrow/numbat-inside.txt" "$TREE/archive/numbat-outside.txt"
for i in $(seq 1 60); do touch "$TREE/deep/a/b/c/filler-$i.md" "$TREE/docs/report-$i.pdf"; done
printf '{"roots": ["%s"], "maxResults": 20}\n' "$TREE" > "$SEEK_HOME/config.json"
FIRST="$TREE/docs/quokka.txt"
SECOND="$TREE/archive/2019/quokka-field-survey-notes.txt"

# What a crashed instance leaves: a socket file nobody listens on.
/usr/bin/python3 -I -c 'import socket,sys; s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])' "$SEEK_HOME/ctl.sock"
[ -S "$SEEK_HOME/ctl.sock" ] || fail "could not plant a stale socket"

launch() {
  "$BIN" >>"$BASE/app.log" 2>&1 &
  PID=$!
  for _ in $(seq 100); do
    reply="$(ctl status 2>/dev/null || true)"
    [ -n "$reply" ] && [ "$(json "$reply" 'j["engine"]["state"]')" = "ready" ] && return 0
    kill -0 "$PID" 2>/dev/null || fail "app exited"
    sleep 0.1
  done
  fail "not ready after 10 s: $(ctl status 2>&1 || true)"
}

launch
status="$(ctl status)"
[ "$(json "$status" 'j["quiet"]')" = "True" ] || fail "not quiet: $status"
[ "$(json "$status" 'j["problems"]')" = "[]" ] || fail "problems: $status"
[ "$(json "$status" 'j["engine"]["fileCount"]')" = "124" ] || fail "file count: $status"
scan="$(json "$status" 'j["engine"]["lastFullScan"]')"

reply="$(ctl query quokka)"
[ "$(json "$reply" 'j["hits"][0]["path"]')" = "$FIRST" ] || fail "query quokka rank 1: $reply"
[ "$(json "$reply" 'j["hits"][1]["path"]')" = "$SECOND" ] || fail "query quokka rank 2: $reply"
ctl key down >/dev/null
reply="$(ctl activate --dry-run)"
[ "$(json "$reply" 'j["path"]')" = "$SECOND" ] || fail "dry run: $reply"
[ ! -e "$SEEK_HOME/seek-actions.jsonl" ] || fail "dry run recorded an action"
reply="$(ctl activate)"
[ "$(json "$reply" 'j["path"]')" = "$SECOND" ] || fail "activate: $reply"
recorded="$(cat "$SEEK_HOME/seek-actions.jsonl")"
[ "$recorded" = "{\"action\":\"open\",\"path\":\"$SECOND\"}" ] || fail "recorded: $recorded"
[ -s "$SEEK_HOME/frecency.json" ] || fail "no frecency file after an activation"
reply="$(ctl query quokka)"
[ "$(json "$reply" 'j["hits"][0]["path"]')" = "$SECOND" ] || fail "frecency not learned: $reply"

t0="$(now)"
touch "$TREE/docs/wombat-fresh.txt"
found=""
for _ in $(seq 40); do
  reply="$(ctl query wombat)"
  if [ "$(json "$reply" 'len(j["hits"])')" != "0" ] && [ "$(json "$reply" 'j["hits"][0]["path"]')" = "$TREE/docs/wombat-fresh.txt" ]; then
    found="$(/usr/bin/python3 -I -c 'import sys,time; print("%.2f" % (time.time()-float(sys.argv[1])))' "$t0")"; break
  fi
  sleep 0.05
done
[ -n "$found" ] || fail "new file not searchable within 2 s"

# §8.15: Tab into a folder -> its listing -> typing searches inside only -> Shift-Tab pops.
reply="$(ctl query burrow)"
[ "$(json "$reply" 'j["hits"][0]["path"]')" = "$TREE/burrow" ] || fail "query burrow rank 1: $reply"
reply="$(ctl key tab)"
[ "$(json "$reply" 'j["scopes"]')" = "['$TREE/burrow']" ] || fail "tab scope: $reply"
[ "$(json "$reply" 'j["query"]')" = "" ] || fail "tab did not clear the text: $reply"
[ "$(json "$reply" '[h["path"] for h in j["hits"]]')" = "['$TREE/burrow/sub', '$TREE/burrow/numbat-inside.txt']" ] || fail "folder listing: $reply"
reply="$(ctl query numbat)"
[ "$(json "$reply" '[h["path"] for h in j["hits"]]')" = "['$TREE/burrow/numbat-inside.txt']" ] || fail "scoped search: $reply"
reply="$(ctl key shift-tab)"
[ "$(json "$reply" 'j["scopes"]')" = "[]" ] || fail "shift-tab did not pop: $reply"
reply="$(ctl query numbat)"
[ "$(json "$reply" 'len(j["hits"])')" = "2" ] || fail "unscoped numbat: $reply"

# §8.17: the activated query is the history file's only entry.
[ "$(json "$(cat "$SEEK_HOME/history.json")" 'j["searches"]')" = "['quokka']" ] || fail "history: $(cat "$SEEK_HOME/history.json")"

ctl menu "Grant Full Disk Access…" >/dev/null
tail -1 "$SEEK_HOME/seek-actions.jsonl" | grep -q '"action":"openURL"' || fail "Privacy pane not recorded"

# §8.18: ⌘K on the top quokka hit -> filter "terminal" -> the dry run reports the default argv and
# records nothing -> activate records exactly that argv (never run: SEEK_NULL_OPEN) and hides.
if [ -d /Applications/Ghostty.app ]; then
  WANT="['/usr/bin/open', '-na', '/Applications/Ghostty.app', '--args', '--working-directory=$TREE/archive/2019']"
else
  WANT="['/usr/bin/open', '-a', 'Terminal', '$TREE/archive/2019']"
fi
ctl toggle >/dev/null
reply="$(ctl query quokka)"
[ "$(json "$reply" 'j["hits"][0]["path"]')" = "$SECOND" ] || fail "menu: quokka rank 1: $reply"
reply="$(ctl key cmd-k)"
[ "$(json "$reply" 'j["menu"]["items"][3]')" = "Open Folder in Terminal" ] || fail "cmd-k menu: $reply"
reply="$(ctl query terminal)"
[ "$(json "$reply" 'j["menu"]["items"]')" = "['Open Folder in Terminal']" ] || fail "menu filter: $reply"
lines_before="$(wc -l < "$SEEK_HOME/seek-actions.jsonl")"
reply="$(ctl activate --dry-run)"
[ "$(json "$reply" 'j["argv"]')" = "$WANT" ] || fail "menu dry run argv: $reply"
[ "$(wc -l < "$SEEK_HOME/seek-actions.jsonl")" = "$lines_before" ] || fail "menu dry run recorded an action"
reply="$(ctl activate)"
[ "$(json "$reply" 'j["shown"]')" = "False" ] || fail "menu action did not hide: $reply"
last="$(tail -1 "$SEEK_HOME/seek-actions.jsonl")"
[ "$(json "$last" 'j["action"]')" = "launch" ] || fail "menu action recorded: $last"
[ "$(json "$last" 'j["argv"]')" = "$WANT" ] || fail "menu argv recorded: $last"

# §8.22: ⌘⌫ on a real file opens the confirmation -> the dry run names the path and records nothing
# -> activate records the trash through the null opener, the row leaves, the panel stays, the file stays.
OUT="$TREE/archive/numbat-outside.txt"
ctl toggle >/dev/null
reply="$(ctl query numbat outside)"
[ "$(json "$reply" 'j["hits"][0]["path"]')" = "$OUT" ] || fail "trash: numbat outside rank 1: $reply"
reply="$(ctl key cmd-backspace)"
[ "$(json "$reply" 'j["menu"]["items"]')" = "['Move to Trash', 'Cancel']" ] || fail "cmd-backspace confirmation: $reply"
lines_before="$(wc -l < "$SEEK_HOME/seek-actions.jsonl")"
reply="$(ctl activate --dry-run)"
[ "$(json "$reply" 'j["path"]')" = "$OUT" ] || fail "trash dry run: $reply"
[ "$(wc -l < "$SEEK_HOME/seek-actions.jsonl")" = "$lines_before" ] || fail "trash dry run recorded an action"
reply="$(ctl activate)"
[ "$(json "$reply" 'j["shown"]')" = "True" ] || fail "trash hid the panel: $reply"
[ "$(json "$reply" '"'"$OUT"'" in [h["path"] for h in j["hits"]]')" = "False" ] || fail "trashed row still listed: $reply"
last="$(tail -1 "$SEEK_HOME/seek-actions.jsonl")"
[ "$last" = "{\"action\":\"trash\",\"path\":\"$OUT\"}" ] || fail "trash recorded: $last"
[ -e "$OUT" ] || fail "the null opener moved the file"
ctl toggle >/dev/null

# Restart from the snapshot: SIGTERM quits like the menu, which writes it.
kill "$PID"; wait "$PID" 2>/dev/null || true; PID=""
[ -s "$SEEK_HOME/index.snapshot" ] || fail "no snapshot after quit"
[ ! -e "$SEEK_HOME/ctl.sock" ] || fail "socket left behind after a clean quit"
launch
status="$(ctl status)"
[ "$(json "$status" 'j["engine"]["lastFullScan"]')" = "$scan" ] || fail "restart walked again: $status"
reply="$(ctl query wombat)"
[ "$(json "$reply" 'j["hits"][0]["path"]')" = "$TREE/docs/wombat-fresh.txt" ] || fail "after restart, wombat: $reply"
reply="$(ctl query quokka)"
[ "$(json "$reply" 'j["hits"][0]["path"]')" = "$SECOND" ] || fail "after restart, frecency: $reply"
# §8.17: after the restart, ↑ in an empty box recalls the activated query and searches it.
ctl query "" >/dev/null
reply="$(ctl key up)"
[ "$(json "$reply" 'j["historyMode"]')" = "True" ] || fail "up did not enter history: $reply"
[ "$(json "$reply" 'j["query"]')" = "quokka" ] || fail "up recalled: $reply"
[ "$(json "$reply" 'j["hits"][0]["path"]')" = "$SECOND" ] || fail "recalled query not searched: $reply"
reply="$(ctl key down)"
[ "$(json "$reply" 'j["historyMode"]')" = "False" ] || fail "down past the newest stayed in history: $reply"
[ "$(json "$reply" 'j["query"]')" = "" ] || fail "draft not restored: $reply"

LOG="$SEEK_HOME/seek.log"
[ -s "$LOG" ] || fail "no log file"
grep -q "index: ready" "$LOG" || fail "log has no index state line"
grep -q "summon\|launch: Seek" "$LOG" || fail "log has no launch line"
if grep -q -e quokka -e wombat -e numbat -e burrow -e "$TREE" "$LOG"; then fail "log contains query text or a tree path"; fi

echo "e2e-engine: OK (new file searchable in ${found} s; frecency learned; Tab scoped and popped; ⌘K recorded the terminal argv; ⌘⌫ recorded a trash and left the file; restart answered from the snapshot and ↑ recalled the query; log clean)"
