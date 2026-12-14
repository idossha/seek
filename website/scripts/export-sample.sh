#!/bin/bash
# Writes the demo panel's data through seek-cli (docs/ARCHITECTURE.md §9; docs/DECISIONS.md
# 2026-12-14). Needs a Mac with the Swift toolchain; CI only reads the committed outputs.
#
#   website/public/data/sample.json        `seek-cli sample --entries $N`: the invented sample index
#   website/tests/fixtures/engine-top.json the real engine's top 5 for each query of
#                                          tests/fixtures/engine-queries.json, `seek-cli query --sample $N --json`
#
#   website/scripts/export-sample.sh           regenerate both
#   website/scripts/export-sample.sh --check   regenerate into a temp dir; exit 1 when either differs
#
# The failure it prevents: a sample or a fixture typed or edited by hand, so the demo would be
# checked against an engine answer nobody can reproduce. Never touches ~/.config/seek or
# ~/Library/*/Seek: SEEK_HOME is a scratch directory and --sample reads no state.
set -euo pipefail
N=3000
SITE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT="$(cd "$SITE/.." && pwd)"
TMP="$(mktemp -d -t seek-sample)"
trap 'rm -rf "$TMP"' EXIT
export SEEK_HOME="$TMP/home"
mkdir -p "$SEEK_HOME"

swift build --package-path "$ROOT/core" --product seek-cli >/dev/null
CLI="$ROOT/core/.build/debug/seek-cli"

"$CLI" sample --entries "$N" >"$TMP/sample.json"
mkdir -p "$TMP/answers"
i=0
while IFS= read -r q; do
  # the query's words as separate arguments, as a shell user would type them
  read -r -a words <<<"$q"
  "$CLI" query "${words[@]}" --sample "$N" --limit 5 --json >"$TMP/answers/$i.json"
  i=$((i + 1))
done < <(node -e 'for (const q of JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).queries) console.log(q)' "$SITE/tests/fixtures/engine-queries.json")

node - "$SITE/tests/fixtures/engine-queries.json" "$TMP/answers" "$N" >"$TMP/engine-top.json" <<'JS'
const fs = require('fs')
const [queriesFile, dir, n] = process.argv.slice(2)
const { queries } = JSON.parse(fs.readFileSync(queriesFile, 'utf8'))
const out = queries.map((query, i) => {
  const r = JSON.parse(fs.readFileSync(`${dir}/${i}.json`, 'utf8'))
  return {
    query,
    totalMatched: r.totalMatched,
    hits: r.hits.map((h) => ({ path: h.path, kind: h.kind, title: h.title, tier: h.tier, titleMatches: h.titleMatches })),
  }
})
const header = { '//': `Written by website/scripts/export-sample.sh: seek-cli query <q> --sample ${n} --limit 5 --json. Never edit by hand.`, sample: Number(n) }
process.stdout.write(JSON.stringify({ ...header, answers: out }, null, 1) + '\n')
JS

if [ "${1:-}" = "--check" ]; then
  rc=0
  cmp -s "$TMP/sample.json" "$SITE/public/data/sample.json" || { echo "export-sample: public/data/sample.json is stale"; rc=1; }
  cmp -s "$TMP/engine-top.json" "$SITE/tests/fixtures/engine-top.json" || { echo "export-sample: tests/fixtures/engine-top.json is stale"; rc=1; }
  [ "$rc" -eq 0 ] && echo "export-sample: up to date ($N-entry sample, $i engine answers)"
  exit "$rc"
fi
cp "$TMP/sample.json" "$SITE/public/data/sample.json"
cp "$TMP/engine-top.json" "$SITE/tests/fixtures/engine-top.json"
echo "export-sample: wrote public/data/sample.json and tests/fixtures/engine-top.json ($N-entry sample, $i engine answers)"
