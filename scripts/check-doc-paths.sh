#!/bin/bash
# Doc-path guard (docs/TESTING.md "Guards"). Every repository-relative path cited in backticks in
# AGENTS.md, README.md or docs/*.md must exist. A cited path is a backticked token that starts with
# one of the repository's top-level entries (core/, app/, scripts/, docs/, .github/, README.md,
# AGENTS.md, ...). Tokens with a placeholder or glob (`<`, `*`, `{`, `$`) are not paths and are
# skipped. A `path:line` or `path#anchor` suffix is dropped before the check.
# The failure it prevents: an agent or reader follows a doc to a file that was renamed or deleted,
# and the doc keeps teaching a layout that no longer exists.
#
#   scripts/check-doc-paths.sh             exit 0 all exist, 1 a cited path is missing, 2 cannot read
#   scripts/check-doc-paths.sh --self-test plant a missing path in a temp tree; must see red
set -uo pipefail

check() {
  local root="$1"
  [ -f "$root/AGENTS.md" ] || { echo "check-doc-paths: no AGENTS.md under $root"; return 2; }
  /usr/bin/python3 -I - "$root" <<'PY'
import os, re, sys
root = sys.argv[1]
tops = {e for e in os.listdir(root) if not e.startswith(".") or e in (".github", ".gitignore")}
tops.discard(".git")
docs = [os.path.join(root, f) for f in ("AGENTS.md", "README.md") if os.path.exists(os.path.join(root, f))]
d = os.path.join(root, "docs")
if os.path.isdir(d):
    docs += sorted(os.path.join(d, f) for f in os.listdir(d) if f.endswith(".md"))
missing, cited = [], 0
for doc in docs:
    for n, line in enumerate(open(doc, encoding="utf-8"), 1):
        for tok in re.findall(r"`([^`\s]+)`", line):
            if any(c in tok for c in "<*{$") or tok.startswith(("/", "~", "-")):
                continue
            path = re.split(r"[:#]", tok, 1)[0].rstrip(".,;)")
            if path.split("/", 1)[0] not in tops or ("/" not in path and "." not in path):
                continue
            cited += 1
            if not os.path.exists(os.path.join(root, path)):
                missing.append(f"{os.path.relpath(doc, root)}:{n}: `{path}` does not exist")
for m in missing:
    print(m)
if cited == 0:
    print("check-doc-paths: no cited paths found (nothing checked)")
    sys.exit(2)
print(f"check-doc-paths: {'FAIL' if missing else 'ok'} — {cited} cited paths in {len(docs)} files, {len(missing)} missing")
sys.exit(1 if missing else 0)
PY
}

self_test() {
  local t
  t="$(mktemp -d)"
  trap 'rm -rf "$t"' RETURN
  mkdir -p "$t/docs" "$t/scripts"
  : >"$t/scripts/real.sh"
  printf 'Run `scripts/real.sh` and see `docs/A.md`.\n' >"$t/AGENTS.md"
  printf 'Placeholders like `scripts/<name>.sh` are skipped; `scripts/real.sh:12` keeps its file.\n' >"$t/docs/A.md"
  check "$t" >/dev/null || { echo "check-doc-paths self-test: FAIL (a clean tree was red)"; return 1; }
  printf 'Gone: `scripts/renamed.sh`.\n' >>"$t/docs/A.md"
  if check "$t" >/dev/null; then echo "check-doc-paths self-test: FAIL (missing path not caught)"; return 1; fi
  local code
  check "$t/nope" >/dev/null; code=$?
  [ "$code" -eq 2 ] || { echo "check-doc-paths self-test: FAIL (no tree gave $code, want 2)"; return 1; }
  echo "check-doc-paths self-test: OK — clean tree green, planted missing path red, no tree = 2"
}

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [ "${1:-}" = "--self-test" ]; then self_test; else check "$ROOT"; fi
