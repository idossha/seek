#!/bin/bash
# Frozen-interface guard (docs/ARCHITECTURE.md §14; AGENTS.md rule 6). A change that touches
# core/Sources/SeekAPI/SeekAPI.swift must also touch docs/ARCHITECTURE.md and docs/DECISIONS.md.
# The failure it prevents: the shell/engine contract drifts in code while the contract and the
# decision log still describe the old one, and the next agent builds against the docs.
#
#   scripts/check-frozen-interface.sh [base]   compare <base> (default HEAD~1 when HEAD has a
#                                              parent) with the working tree, committed or not;
#                                              exit 0 ok, 1 interface changed alone, 2 bad base
#   scripts/check-frozen-interface.sh --self-test   plant each case in a temp repo
set -uo pipefail

API="core/Sources/SeekAPI/SeekAPI.swift"

check() {
  local root="$1" base="$2"
  git -C "$root" rev-parse --verify -q "$base^{commit}" >/dev/null || { echo "check-frozen-interface: cannot resolve base '$base'"; return 2; }
  local changed
  changed="$( { git -C "$root" diff --name-only "$base"; git -C "$root" ls-files -o --exclude-standard; } | sort -u)"
  if ! grep -qxF "$API" <<<"$changed"; then
    echo "check-frozen-interface: ok — $API unchanged since $base"
    return 0
  fi
  local miss=()
  grep -qxF docs/ARCHITECTURE.md <<<"$changed" || miss+=(docs/ARCHITECTURE.md)
  grep -qxF docs/DECISIONS.md <<<"$changed" || miss+=(docs/DECISIONS.md)
  if [ "${#miss[@]}" -gt 0 ]; then
    echo "check-frozen-interface: FAIL — $API changed since $base without ${miss[*]}"
    return 1
  fi
  echo "check-frozen-interface: ok — $API changed with the contract and the decision log"
}

self_test() {
  local t
  t="$(mktemp -d)"
  trap 'rm -rf "$t"' RETURN
  git -C "$t" init -q
  git -C "$t" config user.email "guard"@"localhost.invalid" 2>/dev/null
  git -C "$t" config user.name guard
  mkdir -p "$t/core/Sources/SeekAPI" "$t/docs"
  echo "a" >"$t/$API"; echo "a" >"$t/docs/ARCHITECTURE.md"; echo "a" >"$t/docs/DECISIONS.md"; echo "a" >"$t/other.txt"
  git -C "$t" add -A && git -C "$t" commit -qm base
  echo "b" >>"$t/other.txt"
  check "$t" HEAD >/dev/null || { echo "check-frozen-interface self-test: FAIL (unrelated change red)"; return 1; }
  echo "b" >>"$t/$API"
  if check "$t" HEAD >/dev/null; then echo "check-frozen-interface self-test: FAIL (interface alone not caught)"; return 1; fi
  echo "b" >>"$t/docs/ARCHITECTURE.md"
  if check "$t" HEAD >/dev/null; then echo "check-frozen-interface self-test: FAIL (missing decision log not caught)"; return 1; fi
  echo "b" >>"$t/docs/DECISIONS.md"
  check "$t" HEAD >/dev/null || { echo "check-frozen-interface self-test: FAIL (complete change red)"; return 1; }
  git -C "$t" add -A && git -C "$t" commit -qm change
  check "$t" HEAD~1 >/dev/null || { echo "check-frozen-interface self-test: FAIL (committed complete change red)"; return 1; }
  local code
  check "$t" no-such-ref >/dev/null; code=$?
  [ "$code" -eq 2 ] || { echo "check-frozen-interface self-test: FAIL (bad base gave $code, want 2)"; return 1; }
  echo "check-frozen-interface self-test: OK — interface alone red, without decision log red, complete change green, bad base = 2"
}

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [ "${1:-}" = "--self-test" ]; then
  self_test
else
  base="${1:-}"
  if [ -z "$base" ]; then
    if git -C "$ROOT" rev-parse -q --verify HEAD~1 >/dev/null; then base=HEAD~1; else base=HEAD; fi
  fi
  check "$ROOT" "$base"
fi
