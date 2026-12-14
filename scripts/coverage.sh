#!/bin/bash
# Line coverage of both packages (docs/TESTING.md "Coverage"). Runs every test of core and app with
# coverage, then prints line coverage per source file and per target from llvm-cov, and fails when a
# package falls below its floor. Floors are the measured value rounded down to the nearest 5 %
# (measured 2026-12-14); raise one only after a measurement, never by adding assertion-free tests.
# The failure it prevents: a refactor deletes the tests of a whole module and every suite stays green.
#
#   scripts/coverage.sh          exit 0 both floors met, 1 below a floor, 2 no coverage data
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CORE_FLOOR="${CORE_FLOOR:-85}"
APP_FLOOR="${APP_FLOOR:-85}"
SCRATCH="$(mktemp -d -t seek-cov)"
trap 'rm -rf "$SCRATCH"' EXIT
export SEEK_HOME="$SCRATCH/home"
status=0

measure() {  # <package dir> <tests bundle name> <floor>
  local pkg="$ROOT/$1" bundle="$2" floor="$3"
  echo "==> swift test --enable-code-coverage --package-path $1"
  swift test --enable-code-coverage --package-path "$pkg" 2>&1 | grep -E "error:|Executed [0-9]+ tests" | tail -1
  local tests="${PIPESTATUS[0]}"
  [ "$tests" -eq 0 ] || echo "coverage: tests FAILED in $1 — the figure below is reported, the run is red"
  local bin prof
  bin="$(swift build --package-path "$pkg" --show-bin-path)"
  prof="$bin/codecov/default.profdata"
  local exe="$bin/$bundle.xctest/Contents/MacOS/$bundle"
  # SwiftPM merges the raw profiles only after a green run; merge them here so a red run still
  # reports its figure.
  if [ "$tests" -ne 0 ] && compgen -G "$bin/codecov/*.profraw" >/dev/null; then
    prof="$SCRATCH/$bundle.profdata"
    xcrun llvm-profdata merge -sparse "$bin"/codecov/*.profraw -o "$prof" || return 2
  fi
  [ -f "$prof" ] && [ -f "$exe" ] || { echo "coverage: no profile data for $1"; return 2; }
  xcrun llvm-cov export -summary-only -instr-profile "$prof" "$exe" >"$SCRATCH/$bundle.json" || return 2
  /usr/bin/python3 -I - "$SCRATCH/$bundle.json" "$pkg/Sources/" "$1" "$floor" <<'PY'
import json, sys
data, prefix, name, floor = json.load(open(sys.argv[1])), sys.argv[2], sys.argv[3], float(sys.argv[4])
rows, targets = [], {}
for f in data["data"][0]["files"]:
    path = f["filename"]
    if not path.startswith(prefix):
        continue
    rel = path[len(prefix):]
    lines = f["summary"]["lines"]
    rows.append((rel, lines["covered"], lines["count"]))
    t = targets.setdefault(rel.split("/", 1)[0], [0, 0])
    t[0] += lines["covered"]; t[1] += lines["count"]
if not rows:
    print(f"coverage: no source files of {name} in the profile"); sys.exit(2)
pct = lambda c, n: 100.0 * c / n if n else 100.0
print(f"{'file':58} {'lines':>7} {'cover':>7}")
for rel, c, n in sorted(rows):
    print(f"{rel:58} {n:7d} {pct(c, n):6.1f}%")
print(f"{'target':58} {'lines':>7} {'cover':>7}")
for t, (c, n) in sorted(targets.items()):
    print(f"{t:58} {n:7d} {pct(c, n):6.1f}%")
c = sum(r[1] for r in rows); n = sum(r[2] for r in rows)
ok = pct(c, n) >= floor
print(f"coverage {name}: {pct(c, n):.1f}% of {n} lines (floor {floor:.0f}%) {'ok' if ok else 'BELOW FLOOR'}")
sys.exit(0 if ok else 1)
PY
  local cov=$?
  [ "$cov" -ne 0 ] && return "$cov"
  return $(( tests == 0 ? 0 : 1 ))
}

measure core SeekCorePackageTests "$CORE_FLOOR" | tee "$SCRATCH/core.txt"; c=${PIPESTATUS[0]}
measure app SeekPackageTests "$APP_FLOOR" | tee "$SCRATCH/app.txt"; a=${PIPESTATUS[0]}
echo "--- summary"
grep -h "^coverage " "$SCRATCH/core.txt" "$SCRATCH/app.txt"
[ "$c" -eq 0 ] && [ "$a" -eq 0 ] || status=1
[ "$c" -eq 2 ] || [ "$a" -eq 2 ] && status=2
exit "$status"
