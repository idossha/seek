#!/bin/bash
# One entry point for the test layers (docs/TESTING.md).
#
#   scripts/test.sh fast       unit + property + relevance of the core (SeekAPITests, SeekCoreTests);
#                              the loop to run while editing — a few seconds after a build
#   scripts/test.sh all        guards, every core and app test, both hidden end-to-end scripts
#                              (= scripts/ci-local.sh guards core-fast core-slow app-offscreen),
#                              then the real-search layer below
#   scripts/test.sh real       the owner's private cases file against the real index: a release
#                              `seek-cli eval --real` with SEEK_HOME in a scratch directory, report
#                              redacted to case ids and ranks; a gate failure fails the run. SKIP,
#                              with the reason, when the file is absent (always, in CI). The file is
#                              $SEEK_EVAL_CASES, default ~/.config/seek/eval-cases.json.
#   scripts/test.sh coverage   scripts/coverage.sh: both packages with coverage, floors enforced
#
# Seeds: property and fuzz tests print their seed on failure; SEEK_PROPERTY_SEED=<n> re-runs one.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRATCH="$(mktemp -d -t seek-test)"
trap 'rm -rf "$SCRATCH"' EXIT
export SEEK_HOME="${SEEK_HOME:-$SCRATCH/home}"

# The real-search layer (docs/TESTING.md). The cases file is checked before anything is built, so
# a machine without it skips at once.
real() {
  local cases="${SEEK_EVAL_CASES:-$HOME/.config/seek/eval-cases.json}"
  if [ ! -f "$cases" ]; then
    echo "real-search: SKIP: no private cases file at $cases (docs/TESTING.md, \"Private real-index cases\")"
    return 0
  fi
  local t0=$SECONDS
  swift build -c release --package-path "$ROOT/core" --product seek-cli >/dev/null 2>&1 || {
    swift build -c release --package-path "$ROOT/core" --product seek-cli 2>&1 | grep -E "error" | head -20; return 1; }
  mkdir -p "$SCRATCH/real"
  SEEK_HOME="$SCRATCH/real" "$ROOT/core/.build/release/seek-cli" eval --real --cases "$cases"
  local code=$?
  if [ "$code" -eq 0 ]; then echo "real-search: OK ($((SECONDS - t0)) s)"; else echo "real-search: FAILED (exit $code, $((SECONDS - t0)) s)"; fi
  return "$code"
}

case "${1:-fast}" in
  fast)
    t0=$SECONDS
    swift build --package-path "$ROOT/core" --build-tests >/dev/null 2>&1 || {
      swift build --package-path "$ROOT/core" --build-tests 2>&1 | grep -E "error" | head -20; exit 1; }
    t1=$SECONDS
    swift test --skip-build --package-path "$ROOT/core" --filter 'SeekAPITests|SeekCoreTests' 2>&1 \
      | awk '/^relevance evaluation/{t=1} t{print; if (/^(PASS|FAIL)/) t=0; next} /error:|failed \(|Executed [0-9]+ tests/' | tail -60
    code="${PIPESTATUS[0]}"
    echo "test.sh fast: build $((t1 - t0)) s, tests $((SECONDS - t1)) s, exit $code"
    exit "$code"
    ;;
  all)
    "$ROOT/scripts/ci-local.sh" guards core-fast core-slow app-offscreen
    ci=$?
    real
    r=$?
    echo "test.sh all: ci-local exit $ci, real-search exit $r"
    [ "$ci" -eq 0 ] && [ "$r" -eq 0 ]
    exit $?
    ;;
  real)
    real
    exit $?
    ;;
  coverage)
    exec "$ROOT/scripts/coverage.sh"
    ;;
  *)
    echo "usage: scripts/test.sh fast|all|real|coverage"; exit 2 ;;
esac
