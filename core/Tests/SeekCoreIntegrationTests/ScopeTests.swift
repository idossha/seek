// Pins the §4 additions of 2026-12-13 through the Engine: `SearchQuery.scope`
// (§5.9: strictly below the folder, §5 inside it, empty text lists it, a folder
// the walk skips is listed from disk), `SearchHit.tier` (§5.3, §5.4) and
// `SearchHit.modified`. Fixtures are temp trees this file writes and the evaluation
// corpus (`EvaluationFixture`); each expected path follows from the rule named beside it.
// `testScopelessResponsesAreUnchanged` compares digests of the scope-less responses for 24
// queries over the evaluation corpus, `tier` and `modified` stripped, with those of the last
// commit that changed ranking on purpose: an unintended change to any answer, score included,
// fails it. It first proved the §14 claim — absent reproduces the previous behaviour byte for
// byte — against commit 6bfc784 (before `scope`, `tier`, `modified`); since 2026-12-14 (§5.10,
// §5.11 changed every multi-token score) the digests are the ranking change's own, and every
// later ranking decision regenerates them with `scripts/regen-scope-digests.sh <commit>`.
// Reproduce: swift test --package-path core --filter ScopeTests. 2026-12-13.

import XCTest
@testable import SeekCore
import SeekTestSupport

final class ScopeTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: absent reproduces the previous behaviour

    /// FNV-1a 64 of the sorted-key JSON of each response (elapsed time zeroed, `tier` and
    /// `modified` stripped), printed by `scripts/regen-scope-digests.sh` at the last ranking change
    /// (commit "a missed short token no longer hides a complete match", §5.10, §5.11, 2026-12-14).
    /// Pairs, not a dictionary: Swift `String` equality merges the two Dörrfeld spellings.
    static let before: KeyValuePairs<String, String> = [
        "2018 tavrin": "b2cd9526bd17c6f4", "reference lib": "3f399f5002f50b4b",
        "d\u{00F6}rrfeld": "a9d49dbda97bcf8a", "do\u{0308}rrfeld": "3a7d5bc8290a6578",
        "dorrfeld": "25e72002597112e4", "halberg 2026": "328b72728962e254", "halberg et al 2026": "c62b758bad554385",
        "ruzanski": "a265d35b1d4d95bb", "corstan": "a7ce5a5799200c7c", "quan 2024": "89af0adab79b66df",
        "autosamp ruzanski 2025": "b1933121c81375c0", "tavrin 2018": "b6a85d2a60c50cd6",
        "tavrin": "bc85242ec08e8cf3", "tarvin": "c54097402fe2a173", "s": "95011682b9777306",
        "saf": "6cbec668c2bfe2d7", "poly": "aa9926821739e1d4", "salinity": "aa7deefc92e58758",
        "fx-too": "98d87077c01eb5e", "vsc": "a4a9cb4b05111c12", "zzzzqqqq": "3dd5ebe556d14281",
        "": "39a5e53551532465", "pdf": "1ac8374dfbbe0299", "map": "3e5bdcdaacaafbd"
    ]

    static func digest(_ r: SearchResponse) -> String {
        var r = r
        r.elapsedNanoseconds = 0
        for k in r.hits.indices { r.hits[k].tier = nil; r.hits[k].modified = nil }
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        guard let data = try? enc.encode(r) else { return "unencodable" }
        var h: UInt64 = 0xcbf29ce484222325
        for b in data { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(h, radix: 16)
    }

    func testScopelessResponsesAreUnchanged() {
        XCTAssertEqual(Self.before.count, 24, "has queries to check")
        for (q, d) in Self.before {
            guard let r = EvaluationFixture.engine.search(SearchQuery(text: q), isCancelled: { false }) else {
                return XCTFail("nil for \(q)")
            }
            XCTAssertEqual(Self.digest(r), d, "response for \"\(q)\" differs from the last ranking change's")
        }
    }

    // MARK: tier and modified (golden fixture)

    func testTierThroughTheEngine() {
        func first(_ q: String, _ path: String? = nil) -> SearchHit? {
            let hits = EvaluationFixture.engine.search(SearchQuery(text: q), isCancelled: { false })?.hits ?? []
            return path.map { p in hits.first { $0.path == p } } ?? hits.first
        }
        XCTAssertEqual(first("tarvin", SyntheticTree.paper1)?.tier, .typo, "G3 is a typo-tier hit (§5.3)")
        XCTAssertEqual(first("tavrin 2018")?.path, SyntheticTree.paper1)
        XCTAssertEqual(first("tavrin 2018")?.tier, .strict)
        let partial = first("halberg et al 2026")
        XCTAssertTrue(partial?.path.contains("Halberg_2026_") == true, "\(partial?.path ?? "nil")")
        XCTAssertEqual(partial?.tier, .partial, "G4 is a dropped-token hit (§5.4)")
        XCTAssertEqual(first("saf")?.tier, .strict, "an app hit carries its tier too")
    }

    func testModifiedIsTheStoredMtime() throws {
        let c = EvaluationFixture.corpus
        let hit = try XCTUnwrap(EvaluationFixture.engine.search(SearchQuery(text: "tavrin 2018"), isCancelled: { false })?.hits.first)
        let i = try XCTUnwrap((0..<c.count).first { c.path($0) == hit.path })
        XCTAssertEqual(hit.modified, Date(timeIntervalSince1970: TimeInterval(c.records[i].mtime)))
        let app = try XCTUnwrap(EvaluationFixture.engine.search(SearchQuery(text: "saf"), isCancelled: { false })?.hits.first)
        XCTAssertEqual(app.kind, .app)
        XCTAssertNil(app.modified, "apps carry no modification time")
    }

    // MARK: scope (temp tree)

    /// lib/ holds the targets; other/ holds the same names, which a scope to lib must
    /// never return; `Cafe` and `Café` fold identically and must still be told apart.
    func tree() throws -> (TempTree, Engine) {
        let t = try TempTree()
        t.file("lib/Tavrin_2018_Precise.pdf", mtime: 1_600_000_000)
        t.file("lib/sub/Halberg_2026_Field.pdf", mtime: 1_600_000_000)
        t.file("lib/sub/deeper/tavrin-notes.txt", mtime: 1_600_000_000)
        t.file("lib/a.txt", mtime: 1_500_000_000)
        t.file("lib/b.txt", mtime: 1_700_000_000)
        t.dir("lib/zeta"); t.setMtime("lib/zeta", 1_700_000_000)
        t.setMtime("lib/sub", 1_600_000_000)
        t.dir("lib/Tool.app")
        t.file("lib/node_modules/README.md")
        t.file("lib/node_modules/pkg/index.js")
        t.file("other/Tavrin_2018_Precise.pdf")
        t.file("other/Halberg_2026_Field.pdf")
        t.file("Cafe/inner-plain.txt")
        t.file("Caf\u{00E9}/inner-accent.txt")
        // Hidden entries are the newest in their group, so only the hidden rule can put them last.
        t.file("dots/.dotfile", mtime: 1_900_000_000)
        t.file("dots/z.txt", mtime: 1_600_000_000)
        t.dir("dots/.hidden-dir"); t.setMtime("dots/.hidden-dir", 1_900_000_000)
        t.dir("dots/visible-dir"); t.setMtime("dots/visible-dir", 1_600_000_000)
        let store = IndexStore(scope: Scope(roots: [t.root]), snapshotURL: nil)
        store.start(watch: false)
        XCTAssertTrue(store.waitUntilCaughtUp(timeout: 30))
        let apps = [AppEntry(path: t.path("lib/Tool.app"), title: "Tool", mtime: 1_650_000_000), AppEntry(path: "/Applications/Toolbox.app", title: "Toolbox")]
        let fixed = now
        let e = Engine(paths: Engine.Paths(config: URL(fileURLWithPath: t.seekHome + "/config.json"),
                                           frecency: URL(fileURLWithPath: t.seekHome + "/frecency.json"),
                                           snapshot: URL(fileURLWithPath: t.seekHome + "/index.snapshot")),
                       apps: apps, store: store, clock: { fixed })
        e.start(watch: false)
        return (t, e)
    }

    func run(_ e: Engine, _ q: String, _ scope: String?, limit: Int = 50) -> SearchResponse {
        e.search(SearchQuery(text: q, limit: limit, scope: scope), isCancelled: { false })
            ?? SearchResponse(query: SearchQuery(text: q), hits: [], totalMatched: -1, elapsedNanoseconds: 0)
    }

    func testScopedSearchIsStrictlyBelowTheFolder() throws {
        let (t, e) = try tree()
        XCTAssertEqual(Set(run(e, "tavrin", nil).hits.map(\.path)),
                       [t.path("lib/Tavrin_2018_Precise.pdf"), t.path("lib/sub/deeper/tavrin-notes.txt"), t.path("other/Tavrin_2018_Precise.pdf")])
        let lib = t.path("lib")
        // §5.9: any spelling of the folder that names it on disk is the same scope.
        for spelling in [lib, lib + "/", t.path("LIB"), t.path("lib/sub/..")] {
            let r = run(e, "tavrin", spelling)
            XCTAssertEqual(r.hits.map(\.path), [t.path("lib/Tavrin_2018_Precise.pdf"), t.path("lib/sub/deeper/tavrin-notes.txt")], spelling)
            XCTAssertEqual(r.totalMatched, 2, spelling)
        }
        XCTAssertFalse(run(e, "lib", lib).hits.contains { $0.path == lib }, "the folder itself is not a hit")
        XCTAssertEqual(run(e, "tool", lib).hits.map(\.path), [t.path("lib/Tool.app")], "apps below the folder only")
        XCTAssertEqual(run(e, "tool", lib).hits.first?.kind, .app)
        XCTAssertEqual(Engine.resolveScope("~/lib", home: t.root), lib)
        XCTAssertEqual(Engine.resolveScope("~", home: t.root), t.root)
    }

    func testScopeKeepsTheTiers() throws {
        let (t, e) = try tree()
        let typo = run(e, "tarvin", t.path("lib"))
        XCTAssertEqual(typo.hits.first?.path, t.path("lib/Tavrin_2018_Precise.pdf"))
        XCTAssertEqual(typo.hits.first?.tier, .typo, "§5.3 inside the scope")
        let partial = run(e, "halberg et al 2026", t.path("lib"))
        XCTAssertEqual(partial.hits.first?.path, t.path("lib/sub/Halberg_2026_Field.pdf"))
        XCTAssertEqual(partial.hits.first?.tier, .partial, "§5.4 inside the scope")
        XCTAssertFalse(partial.hits.contains { $0.path.hasPrefix(t.path("other")) })
    }

    func testFoldedTwinFoldersAreToldApart() throws {
        let (t, e) = try tree()
        XCTAssertEqual(run(e, "inner", t.path("Cafe")).hits.map(\.path), [t.path("Cafe/inner-plain.txt")])
        XCTAssertEqual(run(e, "inner", t.path("Caf\u{00E9}")).hits.map(\.path), [t.path("Caf\u{00E9}/inner-accent.txt")])
        // A decomposed spelling of the accented folder resolves to the stored one.
        XCTAssertEqual(run(e, "inner", t.path("Cafe\u{0301}")).hits.map(\.path), [t.path("Caf\u{00E9}/inner-accent.txt")])
    }

    func testScopeThatIsNotAnIndexedFolderHasNoHits() throws {
        let (t, e) = try tree()
        for s in [t.path("missing"), t.path("lib/a.txt"), "relative/lib"] {
            let r = run(e, "", s)
            XCTAssertEqual(r.hits, [], s)
            XCTAssertEqual(r.totalMatched, 0, s)
            XCTAssertEqual(run(e, "a", s).hits, [], s)
        }
    }

    func testEmptyTextListsTheFolder() throws {
        let (t, e) = try tree()
        let r = run(e, "", t.path("lib"))
        // Directories first, newest first (node_modules was written by the test just now,
        // zeta and sub carry 1.7e9 and 1.6e9); then files and the app, newest first.
        XCTAssertEqual(r.hits.map(\.path), ["lib/node_modules", "lib/zeta", "lib/sub", "lib/b.txt", "lib/Tool.app",
                                             "lib/Tavrin_2018_Precise.pdf", "lib/a.txt"].map(t.path))
        let dirs = r.hits.prefix { $0.kind == .directory }.map(\.path)
        XCTAssertEqual(r.totalMatched, 7, "the number of direct children")
        XCTAssertEqual(r.hits.first { $0.path == t.path("lib/Tool.app") }?.kind, .app)
        XCTAssertTrue(r.hits.allSatisfy { $0.tier == .strict })
        XCTAssertEqual(r.hits.first { $0.path == t.path("lib/a.txt") }?.modified, Date(timeIntervalSince1970: 1_500_000_000))
        XCTAssertEqual(run(e, "", t.path("lib"), limit: 2).hits.map(\.path), Array(r.hits.prefix(2).map(\.path)))
        XCTAssertEqual(run(e, "", t.path("lib"), limit: 2).totalMatched, 7)
        // Frecency comes before age: a.txt, opened once, leads the non-directories.
        e.recordActivation(SearchHit(kind: .file, path: t.path("lib/a.txt"), title: "a.txt"), query: "a")
        let after = run(e, "", t.path("lib")).hits.map(\.path)
        XCTAssertEqual(after[dirs.count], t.path("lib/a.txt"))
    }

    /// §5.9: within directories and within files, hidden entries (a name starting with `.`) list
    /// after visible ones, whatever their age.
    func testHiddenEntriesListAfterVisibleOnes() throws {
        let (t, e) = try tree()
        XCTAssertEqual(run(e, "", t.path("dots")).hits.map(\.path),
                       ["dots/visible-dir", "dots/.hidden-dir", "dots/z.txt", "dots/.dotfile"].map(t.path))
    }

    func testExcludedFolderIsListedFromDisk() throws {
        let (t, e) = try tree()
        let nm = t.path("lib/node_modules")
        XCTAssertFalse(run(e, "readme", nil).hits.contains { $0.path.hasPrefix(nm + "/") }, "§6.1: not indexed")
        let r = run(e, "", nm)
        XCTAssertEqual(r.hits.map(\.path), [nm + "/pkg", nm + "/README.md"], "directories first")
        XCTAssertEqual(r.totalMatched, 2)
        XCTAssertEqual(run(e, "readme", nm).hits.map(\.path), [nm + "/README.md"])
        XCTAssertEqual(run(e, "index", nm).hits, [], "one level deep only")
        XCTAssertEqual(run(e, "", nm + "/pkg").hits.map(\.path), [nm + "/pkg/index.js"], "Tab again lists the next level")
    }
}
