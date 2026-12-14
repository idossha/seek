#!/bin/bash
# One entry point for the test layers (docs/TESTING.md).
#
#   scripts/test.sh fast       unit + property + relevance of the core (SeekAPITests, SeekCoreTests);
#                              the loop to run while editing — a few seconds after a build
#   scripts/test.sh all        guards, every core and app test, both hidden end-to-end scripts
#                              (= scripts/ci-local.sh guards core-fast core-slow app-offscreen)
#   scripts/test.sh coverage   scripts/coverage.sh: both packages with coverage, floors enforced
#
# Seeds: property and fuzz tests print their seed on failure; SEEK_PROPERTY_SEED=<n> re-runs one.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRATCH="$(mktemp -d -t seek-test)"
trap 'rm -rf "$SCRATCH"' EXIT
export SEEK_HOME="${SEEK_HOME:-$SCRATCH/home}"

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
    exec "$ROOT/scripts/ci-local.sh" guards core-fast core-slow app-offscreen
    ;;
  coverage)
    exec "$ROOT/scripts/coverage.sh"
    ;;
  *)
    echo "usage: scripts/test.sh fast|all|coverage"; exit 2 ;;
esac
