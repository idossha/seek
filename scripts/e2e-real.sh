#!/bin/bash
# The M4 gate on the owner's own home directory, read-only, plus the quiet-mode latency and idle numbers
# (docs/TESTING.md; ROADMAP M4; ARCHITECTURE §10 #4, #6, §12).
#
#   SEEK_HOME=<scratch dir> scripts/e2e-real.sh [binary]
#
# SEEK_HOME is required and must not be one of Seek's real state locations: the index snapshot and
# log go there, nothing else is written. Default roots (the home directory). Launches the binary as
# a child of this shell with SEEK_QUIET=1 SEEK_NULL_OPEN=1 — never with `open`, which would make the
# app its own TCC subject and could put permission prompts on screen; as a child it inherits this
# shell's access. Nothing is activated, so no frecency is written.
#
# The queries come from the owner's PRIVATE cases file — `$SEEK_EVAL_CASES`, default
# ~/.config/seek/eval-cases.json, the format of `seek-cli eval --cases` (docs/TESTING.md, "Private
# real-index cases"). It is never in the repository: the repository names no real file. Without
# it the script SKIPs with the reason and exits 0. Every case with a `query` and an `expect.path`
# is asked through `--ctl query`; a `gate` case whose path is not within `expect.within` (default
# 1) fails. `--ctl status` must report ready with counts. Then measures: 50 summons via
# `--ctl toggle` (handler to just before orderFront — quiet mode never orders a window front), and
# the CPU time of the instance over 60 s idle with the panel hidden (MEASURE=0 skips both).
# Finally the log must contain none of the queries (§8.11). Kills only its own PID.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="${1:-$ROOT/dist/Seek.app/Contents/MacOS/Seek}"
CASES="${SEEK_EVAL_CASES:-$HOME/.config/seek/eval-cases.json}"
[ -f "$CASES" ] || { echo "e2e-real: SKIP: no private cases file at $CASES (see docs/TESTING.md, \"Private real-index cases\")"; exit 0; }
[ -x "$BIN" ] || { echo "e2e-real: no app at $BIN (run scripts/bundle.sh)"; exit 2; }
[ -n "${SEEK_HOME:-}" ] || { echo "e2e-real: set SEEK_HOME to a scratch directory"; exit 2; }
case "$SEEK_HOME" in
  "$HOME/Library/Application Support/Seek"*|"$HOME/Library/Caches/Seek"*|"$HOME/.config/seek"*)
    echo "e2e-real: SEEK_HOME must be a scratch directory, not Seek's real state"; exit 2 ;;
esac
mkdir -p "$SEEK_HOME"
export SEEK_HOME SEEK_QUIET=1 SEEK_NULL_OPEN=1
unset SEEK_ENGINE
LOGOUT="$SEEK_HOME/app-stderr.log"
PID=""
cleanup() { if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then kill "$PID"; wait "$PID" 2>/dev/null || true; fi; }
trap cleanup EXIT

fail() { echo "e2e-real: FAIL: $*"; echo "--- app log"; tail -40 "$LOGOUT" || true; exit 1; }
ctl() { "$BIN" --ctl "$@"; }
json() { /usr/bin/python3 -I -c 'import json,sys; j=json.loads(sys.argv[1]); print(eval(sys.argv[2]))' "$1" "$2"; }
cputime() { ps -o time= -p "$1" | /usr/bin/python3 -I -c '
import sys
s = sys.stdin.read().strip().replace("-", ":")
t = 0.0
for part in s.split(":"): t = t * 60 + float(part)
print(t)'; }

"$BIN" >"$LOGOUT" 2>&1 &
PID=$!
ready=""
for _ in $(seq 1200); do
  reply="$(ctl status 2>/dev/null || true)"
  if [ -n "$reply" ] && [ "$(json "$reply" 'j["engine"]["state"]')" = "ready" ]; then ready=1; break; fi
  kill -0 "$PID" 2>/dev/null || fail "app exited"
  sleep 0.1
done
[ -n "$ready" ] || fail "not ready after 120 s"
status="$(ctl status)"
counts="$(json "$status" '"%d files, %d folders, %d apps, unreadable %s" % (j["engine"]["fileCount"], j["engine"]["directoryCount"], j["engine"]["appCount"], j["engine"]["unreadableRoots"])')"

echo "e2e-real: status ready — $counts"

# One line per case: severity <TAB> within <TAB> expected path (~ expanded) <TAB> query.
cases="$(/usr/bin/python3 -I -c '
import json, os, sys
for c in json.load(open(sys.argv[1]))["cases"]:
    e = c.get("expect", {})
    if c.get("query") and e.get("path") and not c.get("scope") and not c.get("activations"):
        print("\t".join([c.get("severity", "gate"), str(e.get("within", 1)), os.path.expanduser(e["path"]), c["query"]]))
' "$CASES")"
[ -n "$cases" ] || fail "no runnable cases (query + expect.path) in $CASES"
queries=()
gatefail=0
while IFS=$'\t' read -r severity within want query; do
  queries+=("$query")
  reply="$(ctl query "$query")"
  rank="$(/usr/bin/python3 -I -c 'import json,sys; p=[h["path"] for h in json.loads(sys.argv[1])["hits"]]; print(p.index(sys.argv[2]) + 1 if sys.argv[2] in p else 0)' "$reply" "$want")"
  if [ "$rank" -ge 1 ] && [ "$rank" -le "$within" ]; then
    echo "e2e-real: pass $severity rank $rank: case $((${#queries[@]}))"
  else
    echo "e2e-real: miss $severity rank $rank (want <= $within): case $((${#queries[@]}))"
    [ "$severity" = "gate" ] && gatefail=$((gatefail + 1))
  fi
done <<<"$cases"
[ "$gatefail" -eq 0 ] || fail "$gatefail gate case(s) missed"

if [ "${MEASURE:-1}" = "1" ]; then
  samples=()
  for _ in $(seq 50); do
    reply="$(ctl toggle)"
    samples+=("$(json "$reply" 'j["summonMs"]')")
    ctl toggle >/dev/null
  done
  /usr/bin/python3 -I -c '
import sys
v = sorted(float(x) for x in sys.argv[1:])
pct = lambda p: v[max(0, min(len(v) - 1, -(-len(v) * p // 100) - 1))]
print("e2e-real: summon, handler to before orderFront (quiet), n=%d: p50 %.2f ms, p95 %.2f ms, max %.2f ms, min %.2f ms"
      % (len(v), pct(50), pct(95), v[-1], v[0]))' "${samples[@]}"
  [ "$(json "$(ctl status)" 'j["shown"]')" = "False" ] || fail "panel left shown before the idle sample"
  sleep 5
  c0="$(cputime "$PID")"; w0="$(/usr/bin/python3 -I -c 'import time; print(time.time())')"
  sleep 60
  c1="$(cputime "$PID")"; w1="$(/usr/bin/python3 -I -c 'import time; print(time.time())')"
  /usr/bin/python3 -I -c '
import sys
c0, c1, w0, w1 = map(float, sys.argv[1:])
print("e2e-real: idle, panel hidden: %.2f s CPU over %.1f s wall = %.3f %% (bar 0.5 %%)" % (c1 - c0, w1 - w0, 100 * (c1 - c0) / (w1 - w0)))' "$c0" "$c1" "$w0" "$w1"
  rss="$(ps -o rss= -p "$PID" | tr -d ' ')"
  echo "e2e-real: resident $((rss / 1024)) MB"
fi

for q in "${queries[@]}"; do
  if grep -qiF -- "$q" "$SEEK_HOME/seek.log"; then fail "log contains query text (case of ${#q} characters)"; fi
done
echo "e2e-real: OK (${#queries[@]} private cases)"
