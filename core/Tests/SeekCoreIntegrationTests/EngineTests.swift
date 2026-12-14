// Pins the Engine facade (docs/ARCHITECTURE.md §4, §5.5–5.7, §6.8, §7): apps and
// files in one list, one path once, apps answerable before any walk, the empty
// query, the frecency bonus and query-prefix learning (§5.6), a frecent file
// found from outside the textual top-N, determinism with a fixed clock, task
// cancellation, status, and catalog rescans through FSEvents. Fixtures are temp
// trees and corpora this file writes; each expected rank follows from the §5.6
// rule stated next to it, not from a previous run. Ranking on the evaluation
// corpus through the Engine is RelevanceTests. Reproduce:
// swift test --package-path core --filter EngineTests. 2026-12-13.

import XCTest
@testable import SeekCore
import SeekTestSupport

final class EngineTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func paths(_ t: TempTree) -> Engine.Paths {
        let h = URL(fileURLWithPath: t.seekHome)
        return Engine.Paths(config: h.appendingPathComponent("config.json"),
                            frecency: h.appendingPathComponent("frecency.json"),
                            snapshot: h.appendingPathComponent("index.snapshot"))
    }

    func corpus(_ entries: [(String, ItemKind)], mtime: Int64 = 1_700_000_000) -> Generation {
        var b = CorpusBuilder()
        for (p, k) in entries { b.append(path: p, kind: k, mtime: mtime) }
        return Generation(segments: [Segment(corpus: b.freeze())])
    }

    func engine(_ t: TempTree, apps: [AppEntry], files: Generation = .empty) -> Engine {
        let fixed = now
        let e = Engine(paths: paths(t), apps: apps, files: files, clock: { fixed })
        e.start(watch: false)
        return e
    }

    func search(_ e: Engine, _ q: String, limit: Int = 50) -> [SearchHit] {
        e.search(SearchQuery(text: q, limit: limit), isCancelled: { false })?.hits ?? []
    }

    // MARK: one list

    func testAppsFoundByEveryNameThroughTheCatalog() throws {
        let t = try TempTree()
        writeAppTree(t)
        let e = Engine(paths: paths(t), apps: AppCatalog.scan([t.path("Apps")], languages: ["de"]), clock: { Date() })
        e.start(watch: false)
        for (q, file) in [("visual studio", "Code.app"), ("code", "Code.app"), ("rechner", "Calculator.app"),
                          ("calculator", "Calculator.app"), ("vorschau", "Preview.app"), ("terminal", "Terminal.app"),
                          ("noplist", "NoPlist.app"), ("broken", "Broken.app"), ("deep tool", "Deep Tool.app")] {
            let hits = search(e, q)
            XCTAssertEqual(hits.first?.path, t.path("Apps/" + (file == "Terminal.app" ? "Utilities/" : file == "Deep Tool.app" ? "Vendor/Suite/" : "") + file), q)
            XCTAssertEqual(hits.first?.kind, .app, q)
            XCTAssertEqual(Set(hits.map(\.path)).count, hits.count, "\(q): no duplicate paths")
        }
        let vs = search(e, "vsc").first
        XCTAssertEqual(vs?.bundleID, "com.microsoft.VSCode")
        XCTAssertEqual(e.status().appCount, 9)
    }

    func testAppIndexedByTheWalkAppearsOnceAsApp() throws {
        let t = try TempTree()
        writeAppTree(t)
        t.file("Apps/safari-notes.txt")
        let catalog = AppCatalog.scan([t.path("Apps")], languages: ["en"])
        // The walk indexes Safari.app as a directory leaf (§6.1); the catalog has it as an app.
        let store = IndexStore(scope: Scope(roots: [t.root]), snapshotURL: nil)
        store.start(watch: false)
        XCTAssertTrue(store.waitUntilCaughtUp(timeout: 30))
        XCTAssertTrue(store.generation.allPaths().contains(t.path("Apps/Safari.app")))
        let e = Engine(paths: paths(t), apps: catalog, store: store, clock: { Date() })
        e.start(watch: false)
        let hits = search(e, "safari")
        XCTAssertEqual(hits.filter { $0.path == t.path("Apps/Safari.app") }.count, 1, "\(hits.map(\.path))")
        XCTAssertEqual(hits.first?.kind, .app)
        XCTAssertTrue(hits.contains { $0.path == t.path("Apps/safari-notes.txt") }, "files share the list (§5.5)")
    }

    /// §6.8: a store that has not walked yet (never started) still answers apps.
    func testAppsAnswerBeforeTheWalk() throws {
        let t = try TempTree()
        t.file("docs/Safari_review.txt")
        let store = IndexStore(scope: Scope(roots: [t.root]), snapshotURL: nil)  // not started: no walk
        let e = Engine(paths: paths(t), apps: [AppEntry(path: "/Applications/Safari.app", title: "Safari")], store: store,
                       clock: { Date() })
        e.start(watch: false)
        XCTAssertEqual(e.status().state, .empty)
        XCTAssertEqual(store.fullWalkCount, 0)
        XCTAssertEqual(search(e, "saf").map(\.path), ["/Applications/Safari.app"])
        XCTAssertEqual(e.status().appCount, 1)
    }

    /// §6.8 with the production path: `start()` returns with the apps loaded,
    /// before the walk of a 20,000-file tree has published its full generation.
    func testStartReturnsWithAppsLoaded() throws {
        let t = try TempTree()
        writeAppTree(t)
        for d in 0..<40 { for f in 0..<500 { t.file("tree/d\(d)/file-\(f).txt") } }
        var cfg = Config()
        cfg.roots = [t.path("tree")]
        let e = Engine(config: cfg, paths: paths(t), appDirectories: [t.path("Apps")])
        e.start(watch: false)
        defer { e.stop() }
        let hits = search(e, "saf")
        XCTAssertEqual(hits.first?.path, t.path("Apps/Safari.app"))
        print("state when the first app answer arrived: \(e.status().state)")
        XCTAssertTrue(e.waitForIndex(timeout: 60))
        XCTAssertEqual(e.status().state, .ready)
        XCTAssertGreaterThanOrEqual(e.status().fileCount, 20_000)
    }

    // MARK: empty query (§5.6)

    func testEmptyQuery() throws {
        let t = try TempTree()
        t.file("a/report.pdf")
        t.file("a/notes.txt")
        let apps = [AppEntry(path: "/Applications/Safari.app", title: "Safari"),
                    AppEntry(path: "/Applications/Slack.app", title: "Slack")]
        let e = engine(t, apps: apps)
        XCTAssertEqual(search(e, ""), [], "no history: nothing")
        XCTAssertEqual(search(e, "   "), [])
        func hit(_ p: String) -> SearchHit { SearchHit(kind: .file, path: p, title: "") }
        for _ in 0..<3 { e.recordActivation(hit(t.path("a/report.pdf")), query: "rep") }
        e.recordActivation(hit("/Applications/Slack.app"), query: "sl")
        e.recordActivation(hit(t.path("a/notes.txt")), query: "no")
        e.recordActivation(hit(t.path("a/notes.txt")), query: "no")
        let hits = search(e, "")
        // Apps first, then by weight (3 > 2).
        XCTAssertEqual(hits.map(\.path), ["/Applications/Slack.app", t.path("a/report.pdf"), t.path("a/notes.txt")])
        XCTAssertEqual(hits.map(\.kind), [.app, .file, .file])
        XCTAssertEqual(hits.first?.title, "Slack")
        XCTAssertEqual(search(e, "", limit: 1).count, 1)
    }

    // MARK: frecency (§5.6)

    func testLearnedQueryPrefixRanksFirst() throws {
        let t = try TempTree()
        // Textually `sa` prefers Sage (shorter name, higher coverage) to Safari.
        let apps = [AppEntry(path: "/Applications/Safari.app", title: "Safari"),
                    AppEntry(path: "/Applications/Sage.app", title: "Sage"),
                    AppEntry(path: "/Applications/Slack.app", title: "Slack")]
        let e = engine(t, apps: apps, files: corpus([("/u/sa", .file), ("/u/Sa notes.txt", .file)]))
        XCTAssertNotEqual(search(e, "sa").first?.path, "/Applications/Safari.app", "precondition: not first by text")
        let safari = SearchHit(kind: .app, path: "/Applications/Safari.app", title: "Safari")
        e.recordActivation(safari, query: "sa")
        XCTAssertEqual(search(e, "sa").first?.path, "/Applications/Safari.app")
        XCTAssertEqual(search(e, "s").first?.path, "/Applications/Safari.app", "`s` is a prefix of the learned `sa`")
        // Slack chosen twice for `sl` becomes the best learned candidate for `s`, not for `sa`.
        let slack = SearchHit(kind: .app, path: "/Applications/Slack.app", title: "Slack")
        e.recordActivation(slack, query: "sl")
        e.recordActivation(slack, query: "sl")
        XCTAssertEqual(search(e, "s").first?.path, "/Applications/Slack.app")
        XCTAssertEqual(search(e, "sa").first?.path, "/Applications/Safari.app")
        // Learning never lifts a non-match: Safari does not match `sl`.
        XCTAssertFalse(search(e, "sl").contains { $0.path == "/Applications/Safari.app" })
        // It survives a restart (the file is read back).
        let fixed = now
        let e2 = Engine(paths: paths(t), apps: apps, files: corpus([("/u/sa", .file)]), clock: { fixed })
        e2.start(watch: false)
        XCTAssertEqual(search(e2, "sa").first?.path, "/Applications/Safari.app")
    }

    /// §5.6: a learned candidate is rank 1 in whatever tier it matches. The paper misses `notes`
    /// (a dropped-token match, §5.4) while a note matches every word strictly, so the dropped pass
    /// never runs — learning reaches it anyway. Real files: the frecent segment holds only paths
    /// that exist, which is why this is not a relevance case on the synthetic corpus.
    func testLearnedCandidateInTheDroppedTierRanksFirst() throws {
        let t = try TempTree()
        t.file("lib/Glaciology/Velkner_2023_Shelf-Collapse.pdf")
        t.file("Notes/reading group - velkner shelf paper discussion.md")
        let paper = t.path("lib/Glaciology/Velkner_2023_Shelf-Collapse.pdf")
        let e = engine(t, apps: [], files: corpus([(paper, .file), (t.path("Notes/reading group - velkner shelf paper discussion.md"), .file)]))
        XCTAssertFalse(search(e, "velkner shelf notes").contains { $0.path == paper }, "precondition: not a hit cold")
        e.recordActivation(SearchHit(kind: .file, path: paper, title: ""), query: "velkner shelf notes")
        let hits = e.search(SearchQuery(text: "velkner shelf notes"), isCancelled: { false })?.hits ?? []
        XCTAssertEqual(hits.first?.path, paper)
        XCTAssertEqual(hits.first?.tier, .partial, "its tier stays what it matched in")
        XCTAssertEqual(hits.count, 2)
        // Learned under that query only: an unrelated query that it does not match stays without it.
        XCTAssertFalse(search(e, "reading group").contains { $0.path == paper })
    }

    func testBonusReordersNearTiesAndNeverAddsNonMatches() throws {
        let t = try TempTree()
        for n in ["alpha", "beta", "gamma"] { t.file("w/Notes_\(n).md") }
        let files = corpus(["alpha", "beta", "gamma"].map { (t.path("w/Notes_\($0).md"), .file) })
        let e = engine(t, apps: [], files: files)
        let before = search(e, "notes").map(\.path)
        XCTAssertEqual(before.count, 3)
        let last = before[2]
        e.recordActivation(SearchHit(kind: .file, path: last, title: ""), query: "x")
        XCTAssertEqual(search(e, "notes").first?.path, last, "equal text score: the bonus (150) decides")
        let other = ["alpha", "beta", "gamma"].first { !last.contains($0) }!
        XCTAssertEqual(search(e, other).map(\.path), [t.path("w/Notes_\(other).md")], "a frecent path that does not match is not added")
        XCTAssertFalse(search(e, "zzzz").contains { $0.path == last })
    }

    /// The §5.6 case: among 5,000 files whose names start with `rep`, a file opened once
    /// is outside the textual top 50 (one directory level deeper and older, so it loses
    /// every tie); one activation adds 150 > the 20 a directory level costs, so it is rank 1.
    func testFrecentFileFoundOutsideTheTextualTopN() throws {
        let t = try TempTree()
        let fixed = now
        // The frecent segment reads the path from disk, so the target exists under the temp tree.
        let real = t.path("Documents/Reports/archive/report-final-v7.pdf")
        t.file("Documents/Reports/archive/report-final-v7.pdf", mtime: 1_600_000_000)
        var b2 = CorpusBuilder()
        for i in 0..<5000 { b2.append(path: t.path("Documents/Reports/report-\(i)-draft.pdf"), kind: .file, mtime: 1_700_000_000 + Int64(i)) }
        b2.append(path: real, kind: .file, mtime: 1_600_000_000)
        let e2 = Engine(paths: paths(t), apps: [], files: Generation(segments: [Segment(corpus: b2.freeze())]), clock: { fixed })
        e2.start(watch: false)
        XCTAssertFalse(search(e2, "rep").contains { $0.path == real }, "precondition: outside the top 50")
        e2.recordActivation(SearchHit(kind: .file, path: real, title: "report-final-v7.pdf"), query: "report final")
        let hits = search(e2, "rep")
        XCTAssertEqual(hits.first?.path, real)
        XCTAssertEqual(hits.filter { $0.path == real }.count, 1, "found once, though it is in two segments")
        XCTAssertEqual(hits.count, 50)
        XCTAssertEqual(search(e2, "rep", limit: 50).first?.titleMatches, [0, 1, 2])
        // Deleted later: it is not shown from the frecent segment.
        try FileManager.default.removeItem(atPath: real)
        let e3 = Engine(paths: paths(t), apps: [], files: Generation(segments: [Segment(corpus: b2.freeze())]), clock: { fixed })
        e3.start(watch: false)
        XCTAssertNotEqual(search(e3, "rep").first?.path, real)
    }

    /// §5.7 with frecency: a fixed clock and the same history give identical answers.
    func testDeterministicWithFixedClock() throws {
        let t = try TempTree()
        writeAppTree(t)
        let apps = AppCatalog.scan([t.path("Apps")], languages: ["en"])
        var entries: [(String, ItemKind)] = []
        for i in 0..<300 { entries.append((t.path("f/s\(i % 7)/safari-\(i).txt"), .file)) }
        let files = corpus(entries)
        let e = engine(t, apps: apps, files: files)
        e.recordActivation(SearchHit(kind: .app, path: t.path("Apps/Safari.app"), title: "Safari"), query: "s")
        let e2 = engine(t, apps: apps, files: files)  // reads the same history
        for q in ["s", "sa", "saf", "safari 1", "terminal", "c", ""] {
            XCTAssertEqual(search(e, q), search(e, q), q)
            XCTAssertEqual(search(e, q), search(e2, q), q)
        }
    }

    // MARK: protocol behaviour

    func testCancelledTaskReturnsNil() async throws {
        let t = try TempTree()
        let e = engine(t, apps: [AppEntry(path: "/Applications/Safari.app", title: "Safari")])
        let task = Task { () -> SearchResponse? in
            withUnsafeCurrentTask { $0?.cancel() }
            return await e.search(SearchQuery(text: "saf"))
        }
        let r = await task.value
        XCTAssertNil(r)
        let ok = await e.search(SearchQuery(text: "saf"))
        XCTAssertEqual(ok?.hits.first?.path, "/Applications/Safari.app")
    }

    func testStatusMergesAppCount() throws {
        let t = try TempTree()
        let e = engine(t, apps: [AppEntry(path: "/A.app", title: "A"), AppEntry(path: "/B.app", title: "B")],
                       files: corpus([("/x/d", .directory), ("/x/d/f", .file)]))
        let s = e.status()
        XCTAssertEqual(s.appCount, 2)
        XCTAssertEqual(s.fileCount, 1)
        XCTAssertEqual(s.directoryCount, 1)
        XCTAssertEqual(s.state, .ready)
    }

    func testProblemsAreReported() throws {
        let t = try TempTree()
        FileManager.default.createFile(atPath: t.seekHome + "/frecency.json", contents: Data("nope".utf8))
        FileManager.default.createFile(atPath: t.seekHome + "/config.json", contents: Data("nope".utf8))
        let e = Engine.fromEnvironment(["SEEK_HOME": t.seekHome])
        XCTAssertNotNil(e.config.problem)
        let fixed = now
        let e2 = Engine(config: e.config, paths: e.paths, apps: [], files: .empty, clock: { fixed })
        e2.start(watch: false)
        XCTAssertNotNil(e2.frecencyProblem)
        XCTAssertEqual(e2.problems.count, 2)
        XCTAssertEqual(FileManager.default.contents(atPath: t.seekHome + "/config.json"), Data("nope".utf8))
    }

    /// A first launch has no snapshot; that is the normal case, not a problem for the menu and footer
    /// (§8.9). A corrupt snapshot still is (`testSnapshotCorruption`).
    func testAbsentSnapshotIsNotAProblem() throws {
        let t = try TempTree()
        t.dir("root")
        var cfg = Config()
        cfg.roots = [t.path("root")]
        let e = Engine(config: cfg, paths: paths(t), appDirectories: [])
        e.start(watch: false)
        defer { e.stop() }
        XCTAssertTrue(e.waitForIndex(timeout: 10))
        XCTAssertEqual(e.problems, [])
        XCTAssertNil(e.indexStatus()?.snapshotProblem)
    }

    /// §7.1: an app installed after start is found after the FSEvents-driven rescan.
    func testCatalogRescansOnFSEvents() throws {
        let t = try TempTree()
        writeAppTree(t)
        var cfg = Config()
        cfg.roots = [t.path("empty")]
        t.dir("empty")
        let e = Engine(config: cfg, paths: paths(t), appDirectories: [t.path("Apps")])
        e.start(watch: true)
        defer { e.stop() }
        XCTAssertNotNil(within(5) { e.catalogWatching })
        XCTAssertFalse(search(e, "zebrafinch").contains { $0.kind == .app })
        fakeApp(t, "Apps/Zebrafinch.app", info: ["CFBundleName": "Zebrafinch"])
        let dt = within(10) { search(e, "zebrafinch").first?.path == t.path("Apps/Zebrafinch.app") }
        XCTAssertNotNil(dt, "new app not found after a rescan")
        if let dt { print(String(format: "app install to searchable: %.0f ms", dt * 1000)) }
        try FileManager.default.removeItem(atPath: t.path("Apps/Zebrafinch.app"))
        XCTAssertNotNil(within(10) { !search(e, "zebrafinch").contains { $0.kind == .app } }, "removed app still listed")
    }
}
