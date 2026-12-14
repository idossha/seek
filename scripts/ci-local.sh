#!/bin/bash
# The CI jobs, runnable on a Mac exactly as .github/workflows/ci.yml runs them (docs/ARCHITECTURE.md
# §13; docs/TESTING.md). The workflow calls `scripts/ci-local.sh <job>` for each job, so this file is
# the one definition of what a job does.
#
#   scripts/ci-local.sh                 every job in order, then one summary line
#   scripts/ci-local.sh <job>...        only those jobs
#
# Jobs: guards, core-fast, core-slow, app-offscreen, relevance, bench.
# Environment: CI_ARTIFACTS (default .build/ci-artifacts) receives the relevance table and the
# bench report. Nothing here reads the home directory's Seek state, opens a window or signs.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ART="${CI_ARTIFACTS:-$ROOT/.build/ci-artifacts}"
mkdir -p "$ART"
SCRATCH="$(mktemp -d -t seek-ci)"
trap 'rm -rf "$SCRATCH"' EXIT
export SEEK_HOME="$SCRATCH/home"   # every process this script starts keeps its state here
mkdir -p "$SEEK_HOME"

job_guards() {
  "$ROOT/scripts/check-privacy.sh" --self-test || return 1
  "$ROOT/scripts/check-doc-paths.sh" --self-test || return 1
  "$ROOT/scripts/check-frozen-interface.sh" --self-test || return 1
  "$ROOT/scripts/check-privacy.sh" || return 1
  "$ROOT/scripts/check-doc-paths.sh" || return 1
  "$ROOT/scripts/check-frozen-interface.sh" ${CI_BASE:+"$CI_BASE"} || return 1
  # The import wall is a test (core may not import AppKit, §2); it is run here as a guard too.
  swift test --package-path "$ROOT/core" --filter ImportWallTests 2>&1 | grep -E "Executed|error" | tail -1
  return "${PIPESTATUS[0]}"
}

job_core_fast() { "$ROOT/scripts/test.sh" fast; }

job_core_slow() {
  swift test --package-path "$ROOT/core" --filter 'SeekCoreIntegrationTests|SeekCLITests' 2>&1 \
    | grep -E "error:|failed \(|Executed [0-9]+ tests" | tail -20
  return "${PIPESTATUS[0]}"
}

job_app_offscreen() {
  if ! pgrep -x WindowServer >/dev/null; then
    echo "app-offscreen: SKIP: no WindowServer in this session, so AppKit cannot render offscreen"
    return 0
  fi
  local rc=0
  swift test --package-path "$ROOT/app" 2>&1 | grep -E "error:|failed \(|Executed [0-9]+ tests" | tail -20
  [ "${PIPESTATUS[0]}" -eq 0 ] || rc=1
  # The hidden end-to-end scripts run even after a unit failure, so one red job reports both.
  "$ROOT/scripts/bundle.sh" debug >/dev/null || return 1
  "$ROOT/scripts/e2e-quiet.sh" | tail -1
  [ "${PIPESTATUS[0]}" -eq 0 ] || rc=1
  "$ROOT/scripts/e2e-engine.sh" | tail -1
  [ "${PIPESTATUS[0]}" -eq 0 ] || rc=1
  return "$rc"
}

job_relevance() {
  swift build -c release --package-path "$ROOT/core" --product seek-cli >/dev/null 2>&1 || {
    swift build -c release --package-path "$ROOT/core" --product seek-cli 2>&1 | tail -20; return 1; }
  local cli="$ROOT/core/.build/release/seek-cli"
  "$cli" eval | tee "$ART/relevance.txt"
  local code="${PIPESTATUS[0]}"
  "$cli" eval --json >"$ART/relevance.json" || true
  return "$code"
}

# Report-only: a hosted runner is a shared VM, so its percentiles say nothing about §10's bars on
# the reference machine (docs/BENCHMARKS.md). The bars are judged there, by hand, in release.
job_bench() {
  swift build -c release --package-path "$ROOT/core" --product seek-cli >/dev/null 2>&1 || return 1
  "$ROOT/core/.build/release/seek-cli" bench --entries 300000 --reps 3 | tee "$ART/bench.txt" || true
  echo "bench: report only (reduced corpus of 300000 entries, shared hardware); bars are not judged here"
  return 0
}

ALL=(guards core-fast core-slow app-offscreen relevance bench)
jobs=("$@")
[ "${#jobs[@]}" -gt 0 ] || jobs=("${ALL[@]}")
failed=()
start=$SECONDS
for j in "${jobs[@]}"; do
  case " ${ALL[*]} " in *" $j "*) ;; *) echo "ci-local: unknown job '$j' (jobs: ${ALL[*]})"; exit 2 ;; esac
  echo "==> $j"
  t0=$SECONDS
  if "job_${j//-/_}"; then echo "<== $j ok ($((SECONDS - t0)) s)"; else echo "<== $j FAILED ($((SECONDS - t0)) s)"; failed+=("$j"); fi
done
if [ "${#failed[@]}" -eq 0 ]; then
  echo "ci-local: all ${#jobs[@]} job(s) passed in $((SECONDS - start)) s (${jobs[*]})"
else
  echo "ci-local: FAILED: ${failed[*]} ($((SECONDS - start)) s)"
  exit 1
fi
