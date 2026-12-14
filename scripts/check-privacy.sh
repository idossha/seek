#!/bin/bash
# Privacy guard (docs/TESTING.md "Guards"; AGENTS.md "Test data"). Fails when a tracked or
# untracked-but-not-ignored file carries something that identifies a person or their machine:
#   - a home path `/Users/<name>` whose name is not one of the invented placeholders below;
#   - an e-mail address;
#   - a code-signing team id: ten capitals and digits in parentheses after a signing identity, or
#     after `team id` / `DEVELOPMENT_TEAM` / `TeamIdentifier`;
#   - any line of the optional, UNTRACKED denylist `.privacy-denylist` at the repository root
#     (one term per line, case-insensitive, `#` comments). The denylist holds the real terms, so it
#     is listed in .gitignore and is itself never scanned.
# The failure it prevents: a fixture, doc example or measured log line copied from the owner's disk
# publishes their files, projects or identity with the repository.
#
#   scripts/check-privacy.sh            scan the working tree; exit 0 clean, 1 findings, 2 cannot scan
#   scripts/check-privacy.sh --self-test plant each kind of violation in a temp repo; must see red
#
# The website (website/, 2026-12-14) is scanned like everything else: its pages, components, scripts,
# the sample index and the fixtures. Its npm install, build output and caches are gitignored, so they
# are not scanned (a dependency's author e-mail is not ours to remove); the screenshots are binary and
# skipped by `git grep -I`, so website/scripts/shots.sh checks each render's text itself.
#
# Findings print as `file:line: <kind>` — the matched text is not echoed for denylist terms.
set -uo pipefail

ALLOWED_USERS='user|u|x|xy|me|eve|bob|alice|someone|Shared|runner'
EMAIL='[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}'
TEAM='(\((?=[A-Z0-9]*[0-9])(?=[A-Z0-9]*[A-Z])[A-Z0-9]{10}\))|((team[ _-]?id|DEVELOPMENT_TEAM|TeamIdentifier)[^A-Za-z0-9]{1,4}[A-Z0-9]{10}\b)'

scan() {
  local root="$1" found=0
  git -C "$root" rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo "check-privacy: $root is not a git work tree"; return 2; }
  local excl=(':!.privacy-denylist')
  local out
  out="$(git -C "$root" grep -nIP --untracked "/Users/(?!(?:$ALLOWED_USERS)\b)[A-Za-z0-9._-]+" -- . "${excl[@]}")"
  [ -n "$out" ] && { echo "$out" | sed -E 's/^([^:]+:[0-9]+):.*/\1: home path of a real account/'; found=1; }
  out="$(git -C "$root" grep -nIE --untracked "$EMAIL" -- . "${excl[@]}")"
  [ -n "$out" ] && { echo "$out" | sed -E 's/^([^:]+:[0-9]+):.*/\1: e-mail address/'; found=1; }
  out="$(git -C "$root" grep -nIP --untracked "$TEAM" -- . "${excl[@]}")"
  [ -n "$out" ] && { echo "$out" | sed -E 's/^([^:]+:[0-9]+):.*/\1: code-signing team id/'; found=1; }
  local deny="$root/.privacy-denylist" terms=0
  if [ -f "$deny" ]; then
    local list
    list="$(mktemp)"
    grep -vE '^\s*(#|$)' "$deny" | sed -E 's/^\s+|\s+$//g' >"$list"
    terms="$(wc -l <"$list" | tr -d ' ')"
    if [ "$terms" -gt 0 ]; then
      # A lockfile's `"integrity": "sha512-…"` is 88 random base64 characters, so a short term can
      # occur in one by chance (it did, in website/package-lock.json); those lines name no one.
      out="$(git -C "$root" grep -nIiF --untracked -f "$list" -- . "${excl[@]}" | grep -vE '^[^:]+:[0-9]+:\s*"integrity": "sha[0-9]+-[A-Za-z0-9+/=]+",?$')"
      [ -n "$out" ] && { echo "$out" | sed -E 's/^([^:]+:[0-9]+):.*/\1: term from the local denylist/'; found=1; }
    fi
    rm -f "$list"
  fi
  local files site
  files="$(git -C "$root" ls-files -co --exclude-standard | grep -vc '^\.privacy-denylist$')"
  site="$(git -C "$root" ls-files -co --exclude-standard -- website | grep -c .)"
  if [ "$found" -eq 0 ]; then
    echo "check-privacy: clean — $files files ($site under website/), $terms denylist terms"
  else
    echo "check-privacy: FAIL"
  fi
  return "$found"
}

self_test() {
  local t
  t="$(mktemp -d)"
  trap 'rm -rf "$t"' RETURN
  git -C "$t" init -q
  printf 'let home = "/Users/user"\nlet p = "/Users/x/a.pdf"\n' >"$t/ok.swift"
  scan "$t" >/dev/null || { echo "check-privacy self-test: FAIL (placeholder homes flagged)"; return 1; }
  # Assembled from parts so this file does not match itself.
  local id="AB12""CD34EF" at="@"
  local cases=(
    "home|let p = \"/Users/""janedoe/Documents/a.pdf\""
    "email|contact: jane.doe${at}example.org"
    "team|Developer ID Application: Jane Doe ($id)"
    "team2|DEVELOPMENT_TEAM = $id"
    'deny|a note about the Zanzibarcode project'
  )
  local c kind text
  for c in "${cases[@]}"; do
    kind="${c%%|*}"; text="${c#*|}"
    rm -f "$t/planted.txt"
    printf '%s\n' "$text" >"$t/planted.txt"
    [ "$kind" = deny ] && printf '# local terms\nzanzibarcode\n' >"$t/.privacy-denylist"
    if scan "$t" >/dev/null; then echo "check-privacy self-test: FAIL ($kind not caught)"; return 1; fi
  done
  # A term that occurs by chance inside a lockfile hash is not a finding; the same term elsewhere is.
  rm -f "$t/planted.txt"
  mkdir -p "$t/website"
  printf '"integrity": "sha512-Qzanzibarcodex9+/=",\n' >"$t/website/package-lock.json"
  scan "$t" >/dev/null || { echo "check-privacy self-test: FAIL (a lockfile hash was flagged)"; return 1; }
  rm -f "$t/website/package-lock.json"
  # The denylist itself is never scanned: with only it and clean files present, the scan is clean.
  rm -f "$t/planted.txt"
  scan "$t" >/dev/null || { echo "check-privacy self-test: FAIL (the denylist scanned itself)"; return 1; }
  # The website's sources are scanned; its ignored install and build output are not.
  printf 'website/node_modules/\nwebsite/.vitepress/dist/\n' >"$t/.gitignore"
  mkdir -p "$t/website/node_modules/dep" "$t/website/.vitepress/dist" "$t/website/docs"
  printf 'author: Jane Doe <jane%sexample.org>\n' "$at" >"$t/website/node_modules/dep/package.json"
  printf '<p>/Users/''janedoe</p>\n' >"$t/website/.vitepress/dist/index.html"
  scan "$t" >/dev/null || { echo "check-privacy self-test: FAIL (ignored website output was scanned)"; return 1; }
  printf 'Open /Users/''janedoe/Papers in the panel.\n' >"$t/website/docs/page.md"
  if scan "$t" >/dev/null; then echo "check-privacy self-test: FAIL (a website page was not scanned)"; return 1; fi
  rm -f "$t/website/docs/page.md"
  # Not a repository: cannot scan is 2, never a silent pass.
  local code
  scan "$t/nope" >/dev/null 2>&1; code=$?
  [ "$code" -eq 2 ] || { echo "check-privacy self-test: FAIL (no repo gave $code, want 2)"; return 1; }
  echo "check-privacy self-test: OK — 6 planted violations red (one in a website page), placeholders, the denylist and ignored website output clean, no repo = 2"
}

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [ "${1:-}" = "--self-test" ]; then self_test; else scan "$ROOT"; fi
