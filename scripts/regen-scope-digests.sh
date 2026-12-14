#!/bin/bash
# Regenerates the digests in core/Tests/SeekCoreIntegrationTests/ScopeTests.swift
# (`testScopelessResponsesAreUnchanged`, docs/ARCHITECTURE.md §4, §12, §14): the Engine's
# scope-less responses at a commit — `tier` and `modified` stripped — for the 24 queries, over
# today's evaluation corpus. The commit is the last one that changed ranking on purpose (default
# HEAD: run it after committing the ranking change, paste, amend). Until 2026-12-14 the base was
# 6bfc784, before `scope`, `tier` and `modified` existed; that commit left the history when it was
# reset, and §5.10/§5.11 changed every multi-token score anyway. Extracts the commit's `core/` into
# a temp directory (no worktree, no checkout), drops in today's `Synthetic.swift`, builds the corpus
# and Engine exactly as `RelevanceEval.syntheticEngine` does, and prints one Swift line per query to
# paste over the table. Needs only git and swift; writes nothing in the repository.
#
#   scripts/regen-scope-digests.sh [commit]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BASE="${1:-HEAD}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

git -C "$ROOT" archive "$BASE" core | tar -x -C "$TMP"
cp "$ROOT/core/Sources/SeekCore/Synthetic.swift" "$TMP/core/Sources/SeekCore/Synthetic.swift"
rm -f "$TMP"/core/Tests/SeekCoreTests/*.swift
cat >"$TMP/core/Tests/SeekCoreTests/DigestPrint.swift" <<'EOF'
import XCTest
@testable import SeekCore

final class DigestPrint: XCTestCase {
    // The same 24 queries, in the same order, as ScopeTests.before.
    static let queries = [
        "2018 tavrin", "reference lib", "d\u{00F6}rrfeld", "do\u{0308}rrfeld", "dorrfeld", "halberg 2026",
        "halberg et al 2026", "ruzanski", "corstan", "quan 2024", "autosamp ruzanski 2025", "tavrin 2018",
        "tavrin", "tarvin", "s", "saf", "poly", "salinity", "fx-too", "vsc", "zzzzqqqq", "", "pdf", "map",
    ]

    func testPrint() {
        let c = SyntheticTree.evaluationCorpus()
        let files = (0..<Int32(c.count)).filter { c.kind(Int($0)) != .app }
        let apps = (0..<c.count).filter { c.kind($0) == .app }.map {
            AppEntry(path: c.path($0), title: c.title($0), mtime: c.records[$0].mtime)
        }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("digest-\(UUID().uuidString)")
        let paths = Engine.Paths(config: home.appendingPathComponent("config.json"),
                                 frecency: home.appendingPathComponent("frecency.json"),
                                 snapshot: home.appendingPathComponent("index.snapshot"))
        let e = Engine(paths: paths, apps: apps, files: Generation(segments: [Segment(corpus: c, live: files)]),
                       clock: { Date(timeIntervalSince1970: 1_800_000_000) })
        e.start(watch: false)
        for q in Self.queries {
            guard var r = e.search(SearchQuery(text: q), isCancelled: { false }) else { return XCTFail(q) }
            r.elapsedNanoseconds = 0
            for k in r.hits.indices { r.hits[k].tier = nil; r.hits[k].modified = nil }
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys]
            guard let data = try? enc.encode(r) else { return XCTFail(q) }
            var h: UInt64 = 0xcbf29ce484222325
            for b in data { h = (h ^ UInt64(b)) &* 0x100000001b3 }
            let shown = q.unicodeScalars.map { $0.isASCII ? String($0) : String(format: "\\u{%04X}", $0.value) }.joined()
            print("DIGEST \"\(shown)\": \"\(String(h, radix: 16))\",")
        }
    }
}
EOF
SEEK_HOME="$TMP/home" swift test --package-path "$TMP/core" --filter DigestPrint 2>&1 | sed -n 's/^DIGEST //p'
