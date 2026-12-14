// Pins §5 rules one at a time on tiny corpora this file writes, and §4's
// titleMatches (UTF-16 offsets into the unfolded title). Every expected value is
// read off the literal inputs here (code points, path order, mtimes), never from
// a previous run. Ranking on a realistic corpus is the relevance evaluation
// (RelevanceTests, `seek-cli eval`); latency is `seek-cli bench`. Every name is
// invented (docs/TESTING.md "Test data").
// Reproduce: swift test --package-path core --filter MatcherTests. 2026-12-13, names 2026-12-14.

import XCTest
@testable import SeekCore
import SeekTestSupport

final class MatcherTests: XCTestCase {
    func corpus(_ entries: [(String, ItemKind, Int64, String?)]) -> Corpus {
        var b = CorpusBuilder()
        for (p, k, m, t) in entries { XCTAssertTrue(b.append(path: p, kind: k, mtime: m, title: t), p) }
        return b.freeze()
    }

    func files(_ paths: [String]) -> Corpus {
        corpus(paths.map { ($0, .file, 0, nil) })
    }

    func paths(_ c: Corpus, _ q: String, limit: Int = 50) -> [String] {
        c.search(SearchQuery(text: q, limit: limit))?.hits.map(\.path) ?? ["<nil>"]
    }

    // MARK: §4 titleMatches

    func testTitleMatchesAreUTF16OffsetsIntoUnfoldedTitle() {
        let c = corpus([
            ("/p/Do\u{0308}rrfeld_2010.pdf", .file, 0, nil),       // o + U+0308: ö spans offsets 1–2
            ("/q/D\u{00F6}rrfeld_2011.pdf", .file, 0, nil),        // ö is offset 1
            ("/r/\u{1F600} dorrfeld.txt", .file, 0, nil),          // emoji is two UTF-16 units (0–1)
            ("/Applications/Visual Studio Code.app", .app, 0, "Visual Studio Code"),
        ])
        let hits = c.search(SearchQuery(text: "dorrfeld"))?.hits ?? []
        func matches(_ suffix: String) -> [Int]? { hits.first { $0.path.hasSuffix(suffix) }?.titleMatches }
        XCTAssertEqual(matches("2010.pdf"), [0, 1, 3, 4, 5, 6, 7, 8])
        XCTAssertEqual(matches("2011.pdf"), [0, 1, 2, 3, 4, 5, 6, 7])
        XCTAssertEqual(matches(".txt"), [3, 4, 5, 6, 7, 8, 9, 10])
        let app = c.search(SearchQuery(text: "studio"))?.hits.first
        XCTAssertEqual(app?.title, "Visual Studio Code")
        XCTAssertEqual(app?.titleMatches, [7, 8, 9, 10, 11, 12])
        // A match only in the parent leaves titleMatches empty.
        let parentOnly = files(["/projects/seagrass/notes.md"]).search(SearchQuery(text: "seagrass"))?.hits.first
        XCTAssertEqual(parentOnly?.titleMatches, [])
    }

    // MARK: §5.1 order independence, §5.2 name over parent and the floor

    func testTokensMatchInAnyOrderAndNameOutranksParent() {
        let c = files(["/a/report/notes.txt", "/a/x/report-notes.txt", "/a/report-2019/summary.txt"])
        XCTAssertEqual(paths(c, "notes report"), paths(c, "report notes"))
        XCTAssertEqual(paths(c, "report notes").first, "/a/x/report-notes.txt")
        XCTAssertEqual(paths(c, "report").first, "/a/x/report-notes.txt", "name match beats parent matches")
    }

    func testFloorRejectsJunkSubsequences() throws {
        let c = corpus([
            ("/l/Tartan-Diving_Notes.pdf", .file, 0, nil),
            ("/l/Tarvis-Notes.pdf", .file, 0, nil),
            ("/l/Corstner_2014_Algae-Networks.pdf", .file, 0, nil),
            ("/h/reference_library", .directory, 0, nil),
            ("/Applications/Visual Studio Code.app", .app, 0, "Visual Studio Code"),
        ])
        func tiers(_ q: String) -> [MatchTier] { c.match(q, limit: 50)?.hits.map(\.tier) ?? [] }
        XCTAssertFalse(tiers("tarvin").contains(.strict), "mid-word jump (Di-vin-g) and lone trailing letter (Tarvi+N) are junk")
        XCTAssertFalse(tiers("corstan").contains(.strict), "corst+a+n is junk")
        XCTAssertEqual(paths(c, "vsc"), ["/Applications/Visual Studio Code.app"])
        XCTAssertEqual(c.search(SearchQuery(text: "vsc"))?.hits.first?.titleMatches, [0, 7, 14], "G8's initials")
        XCTAssertEqual(paths(c, "reflib"), ["/h/reference_library"])
        XCTAssertEqual(paths(c, "vscode"), ["/Applications/Visual Studio Code.app"])
    }

    // MARK: §5.3 typo tier

    func testTypoTierRanksBelowEveryStrictHit() throws {
        // `tarvin` matches no name strictly, but matches a parent strictly.
        let c = files(["/a/Tavrin_2018.pdf", "/b/tarvin/readme.md"])
        let r = try XCTUnwrap(c.match("tarvin", limit: 10))
        XCTAssertEqual(r.hits.map { c.path(Int($0.entry)) }, ["/b/tarvin/readme.md", "/a/Tavrin_2018.pdf"])
        XCTAssertEqual(r.hits.map(\.tier), [.strict, .typo])
        XCTAssertEqual(c.search(SearchQuery(text: "tarvin"))?.hits.last?.titleMatches, [0, 1, 2, 3, 4, 5], "the corrected word")
    }

    func testTypoTierOffWhenANameMatchesStrictly() {
        let c = files(["/a/Tavrin.pdf", "/a/tarvin_notes.txt"])
        XCTAssertEqual(paths(c, "tarvin"), ["/a/tarvin_notes.txt"])
    }

    func testTypoTierNeedsFourCharacters() {
        let c = files(["/a/Tav.pdf"])
        XCTAssertEqual(paths(c, "tva"), [])
        XCTAssertEqual(paths(c, "corsten"), [])
        XCTAssertEqual(files(["/a/Corsten.pdf"]).search(SearchQuery(text: "corstan"))?.hits.count, 1)
    }

    func testTypoPrefersTranspositionOverSubstitution() {
        let c = files(["/a/Garvin_2011.pdf", "/a/Tavrin_2011.pdf"])
        XCTAssertEqual(paths(c, "tarvin"), ["/a/Tavrin_2011.pdf", "/a/Garvin_2011.pdf"])
    }

    // MARK: §5.4 dropped tokens

    func testDroppedTokensOnlyWhenFullQueryFindsNothing() throws {
        let c = files(["/x/Halberg_2026_Fields.pdf", "/x/Smith_2020_Notes.pdf", "/x/Halberg_2019.pdf"])
        let r = try XCTUnwrap(c.match("halberg et al 2026", limit: 10))
        XCTAssertEqual(r.hits.map { c.path(Int($0.entry)) }.first, "/x/Halberg_2026_Fields.pdf")
        XCTAssertTrue(r.hits.allSatisfy { $0.tier == .dropped })
        XCTAssertEqual(paths(c, "halberg 2026"), ["/x/Halberg_2026_Fields.pdf"])
        XCTAssertEqual(paths(c, "qqqq zzzz"), [])
    }

    // MARK: §5.10 short tokens, §5.11 specificity, §5.6 the corrected query

    /// §5.10: missing only a token of one or two characters keeps an entry in the list (as a
    /// partial hit, after every full match); a matched short token still scores, so the file that
    /// has it comes first; a query of short tokens only, or a sole short token, is unchanged.
    func testMissingOnlyShortTokensIsAPartialHitAfterTheFullMatches() throws {
        let c = files(["/n/2023 velk et al notes on the shelf paper.md", "/lib/Velk_2023_Shelf-Collapse.pdf", "/lib/Velk_2019.pdf"])
        let r = try XCTUnwrap(c.match("velk et al 2023", limit: 10))
        XCTAssertEqual(r.hits.map { c.path(Int($0.entry)) }, ["/n/2023 velk et al notes on the shelf paper.md", "/lib/Velk_2023_Shelf-Collapse.pdf"])
        XCTAssertEqual(r.hits.map(\.tier), [.strict, .dropped])
        XCTAssertEqual(r.totalMatched, 2)
        XCTAssertEqual(c.search(SearchQuery(text: "velk et al 2023"))?.hits.map(\.tier), [.strict, .partial])

        let v = files(["/d/field_report.pdf", "/d/field_report_v2.pdf"])
        XCTAssertEqual(paths(v, "v2 report"), ["/d/field_report_v2.pdf", "/d/field_report.pdf"], "the one with v2 first")
        XCTAssertEqual(paths(v, "v2"), ["/d/field_report_v2.pdf"], "a sole short token is §5.8 as before")
        XCTAssertEqual(paths(files(["/d/ui-go.md", "/d/ui-kit", "/d/go-notes.md"]), "ui go"), ["/d/ui-go.md"],
                       "only short tokens: nothing is optional")
    }

    /// §5.10: among entries that miss a short token, the short tokens count for nothing — `al`
    /// opening "Albedo" does not lift a name above the one that starts with the author.
    func testShortTokensCountForNothingAmongPartialHits() throws {
        let c = files(["/x/Albedo_Notes_halberg_2026.pdf", "/x/Halberg_2026_Fields.pdf", "/x/Etienne_2026.pdf"])
        XCTAssertEqual(paths(c, "halberg et al 2026"),
                       ["/x/Halberg_2026_Fields.pdf", "/x/Albedo_Notes_halberg_2026.pdf", "/x/Etienne_2026.pdf"])
    }

    /// §5.11: when two or more tokens match in the name, the name that is mostly those words wins
    /// over shallower or directory names that merely contain them; with one token the term is off,
    /// so a deeper short name still loses to a shallower long one (§5.2, G12).
    func testSpecificityRewardsANameThatIsMostlyTheQuery() {
        let c = corpus([
            ("/h/r/lib/Glaciology/Velk_2023_Shelf-Collapse.pdf", .file, 0, nil),
            ("/h/d/2023 Velk visit - lab tour, talks and the dinner plans", .directory, 0, nil),
            ("/h/d/n/2023-05-02 follow-up questions for velk on the melt model.md", .file, 0, nil),
        ])
        XCTAssertEqual(paths(c, "velk 2023").first, "/h/r/lib/Glaciology/Velk_2023_Shelf-Collapse.pdf")
        let one = files(["/h/r/Ruz_2025_Low-Cost-Printed-Autosampler.pdf", "/h/r/notes/ruz_review.md"])
        XCTAssertEqual(paths(one, "ruz").first, "/h/r/Ruz_2025_Low-Cost-Printed-Autosampler.pdf")
        // The extension is not a word: `velk shelf.pdf` is the two query words entirely, as is the folder.
        let ext = corpus([("/a/b/velk shelf.pdf", .file, 0, nil), ("/a/velk shelf x y", .directory, 0, nil)])
        XCTAssertEqual(paths(ext, "velk shelf").first, "/a/b/velk shelf.pdf")
    }

    /// §5.6: the query as an entry spelled it — the typo token replaced by the word it matched.
    func testCorrectedQueryNamesTheWordTheTypoMatched() throws {
        let c = files(["/a/Tavrin_2018_Maps.pdf", "/a/Garvin_2011.pdf"])
        // With no strict hit every long token may use the typo tier (§5.3): Garvin_2011 corrects both.
        let r = try XCTUnwrap(c.match("tarvin 2018", limit: 10))
        XCTAssertEqual(r.hits.map { c.correctedQuery(r.query, entry: Int($0.entry)) }, ["tavrin 2018", "garvin 2011"])
        let g = try XCTUnwrap(c.match("tarvin", limit: 10))
        XCTAssertEqual(g.hits.map { c.correctedQuery(g.query, entry: Int($0.entry)) }, ["tavrin", "garvin"])
    }

    // MARK: §5.5, §5.7 tie-breaks and total order

    func testTieBreaksAreTotal() {
        let c = corpus([
            ("/a/bb/Report.pdf", .file, 100, nil),
            ("/a/b/Report.pdf", .file, 100, nil),   // same mtime, shorter path
            ("/a/c/Report.pdf", .file, 100, nil),   // same length as /a/b, larger bytes
            ("/a/dddd/Report.pdf", .file, 200, nil), // newer
        ])
        XCTAssertEqual(paths(c, "report"), ["/a/dddd/Report.pdf", "/a/b/Report.pdf", "/a/c/Report.pdf", "/a/bb/Report.pdf"])
    }

    // MARK: §5.8 short queries

    func testShortQueriesMatchWordStartsOfNamesOnly() {
        let c = files(["/s/basket.txt", "/x/Safari-notes.txt", "/x/fooSearch.txt", "/sa/x.txt"])
        XCTAssertEqual(Set(paths(c, "s")), ["/x/Safari-notes.txt", "/x/fooSearch.txt"])
        XCTAssertEqual(paths(c, "as"), [])
        XCTAssertEqual(paths(c, "sn"), ["/x/Safari-notes.txt"], "two-character initials")
    }

    // MARK: limit, cancellation, subsets, candidate lists

    func testLimitAndTotalMatched() throws {
        let c = files((0..<300).map { "/d/report_\($0).txt" })
        let r = try XCTUnwrap(c.search(SearchQuery(text: "report", limit: 7)))
        XCTAssertEqual(r.hits.count, 7)
        XCTAssertEqual(r.totalMatched, 300)
        XCTAssertEqual(Set(r.hits.map(\.path)).count, 7)
    }

    func testCancelledSearchReturnsNil() async {
        let c = files((0..<50_000).map { "/d/file_\($0).txt" })
        XCTAssertNil(c.search(SearchQuery(text: "file"), isCancelled: { true }))
        let task = Task { () -> SearchResponse? in
            withUnsafeCurrentTask { $0?.cancel() }
            return await c.search(SearchQuery(text: "file"))
        }
        let result = await task.value
        XCTAssertNil(result)
        let fine = await c.search(SearchQuery(text: "file"))
        XCTAssertEqual(fine?.totalMatched, 50_000)
    }

    func testSearchAmongIndices() {
        let c = files(["/a/notes1.txt", "/a/notes2.txt", "/a/notes3.txt", "/a/other.txt"])
        XCTAssertEqual(c.search(SearchQuery(text: "notes"), among: [2, 0, 3])?.hits.map(\.path).sorted(),
                       ["/a/notes1.txt", "/a/notes3.txt"])
    }

    /// M3's app catalog scores an arbitrary small candidate list through a
    /// throwaway corpus: same scorer, so scores compare with the file index's.
    func testCandidateListThroughSmallCorpus() {
        var b = CorpusBuilder()
        for (name, path) in [("Safari", "/Applications/Safari.app"), ("Calculator", "/System/Applications/Calculator.app"),
                             ("Système", "/Applications/Localised.app")] {
            b.append(path: path, kind: .app, mtime: 0, title: name)
        }
        let c = b.freeze()
        XCTAssertEqual(paths(c, "saf"), ["/Applications/Safari.app"])
        XCTAssertEqual(paths(c, "systeme"), ["/Applications/Localised.app"], "matched on the display name")
        XCTAssertEqual(c.search(SearchQuery(text: "systeme"))?.hits.first?.title, "Système")
    }

    // MARK: §6.3 storage

    func testMergedBuildersSearchLikeOneBuilder() {
        let all = (0..<2_000).map { "/r/dir\($0 % 37)/item_\($0).txt" }
        var one = CorpusBuilder()
        var left = CorpusBuilder()
        var right = CorpusBuilder()
        for (i, p) in all.enumerated() {
            one.append(path: p, kind: .file, mtime: Int64(i))
            if i < 1_000 { left.append(path: p, kind: .file, mtime: Int64(i)) } else { right.append(path: p, kind: .file, mtime: Int64(i)) }
        }
        left.append(contentsOf: right)
        let a = one.freeze()
        let b = left.freeze()
        XCTAssertEqual((0..<a.count).map(a.path), (0..<b.count).map(b.path))
        for q in ["item 17", "dir3", "i", "it 9"] {
            XCTAssertEqual(paths(a, q), paths(b, q), q)
        }
    }

    /// The record layout M2 writes to the snapshot as-is: 64 bytes per entry,
    /// 16 per distinct parent (field sizes declared in Corpus.swift).
    func testRecordWidths() {
        XCTAssertEqual(MemoryLayout<EntryRecord>.stride, 64)
        XCTAssertEqual(MemoryLayout<ParentRecord>.stride, 16)
    }

    func testRejectsPathsTheRecordCannotHold() {
        var b = CorpusBuilder()
        XCTAssertFalse(b.append(path: "relative/x", kind: .file, mtime: 0))
        XCTAssertFalse(b.append(path: "/trailing/", kind: .file, mtime: 0))
        XCTAssertFalse(b.append(path: "/" + String(repeating: "a", count: 5000), kind: .file, mtime: 0))
        XCTAssertEqual(b.count, 0)
        XCTAssertTrue(b.append(path: "/Users", kind: .directory, mtime: 0))
        XCTAssertEqual(b.freeze().title(0), "Users")
        // The root `/` is an entry like every root (§6.1), named `/`.
        XCTAssertTrue(b.append(path: "/", kind: .directory, mtime: 0))
        XCTAssertEqual(b.freeze().title(1), "/")
    }

    func testEmptyQueryAndEmptyCorpus() {
        XCTAssertEqual(files(["/a/b"]).search(SearchQuery(text: "   "))?.hits, [])
        XCTAssertEqual(CorpusBuilder().freeze().search(SearchQuery(text: "abc"))?.hits, [])
    }

    // MARK: M3 ranking rules (§5.2, §5.5)

    /// §5.2: initials name consecutive words. `corstan` spelled by the initials of seven
    /// words picked out of a sentence-long note name is not a match (so the typo tier
    /// opens and finds Corsten); `vsc` and `pg` on consecutive words still are.
    func testInitialsNameConsecutiveWords() {
        let scattered = "/n/cats-and-owls-roam-here-so-tall-trees-and-ants-nest-there.md"
        let c = files([
            "/n/cats-only-run-so-tidy-and-neat.md",  // c o r s t a n, consecutive: matches
            scattered,                               // the same initials with words between: not
            "/l/Corsten_2019_Alpha.pdf",
        ])
        let k = paths(c, "corstan")
        XCTAssertEqual(k.first, "/n/cats-only-run-so-tidy-and-neat.md")
        XCTAssertFalse(k.contains(scattered))
        let only = files([scattered, "/l/Corsten_2019_Alpha.pdf"])
        XCTAssertEqual(paths(only, "corstan"), ["/l/Corsten_2019_Alpha.pdf"], "typo tier, since nothing matches strictly")
        let apps = corpus([("/A/Visual Studio Code.app", .app, 0, "Visual Studio Code"), ("/A/PolyGlyph.app", .app, 0, "PolyGlyph")])
        XCTAssertEqual(paths(apps, "vsc"), ["/A/Visual Studio Code.app"])
        XCTAssertEqual(paths(apps, "pg"), ["/A/PolyGlyph.app"])
        XCTAssertEqual(paths(files(["/x/Visual Basic Studio Code"]), "vsc"), [], "Basic sits between Visual and Studio")
    }

    /// §5.5: an app's install depth is not relevance, and its kind bonus (30 points)
    /// beats a file whose name starts with the query word: `set` → System Settings
    /// (word-start prefix, 80 + 30) over `set-up.md` (whole word at the name start, 107).
    func testAppKindBonusAndDepth() {
        let c = corpus([
            ("/u/set up.md", .file, 9, nil),
            ("/System/Applications/System Settings.app", .app, 0, "System Settings"),
        ])
        XCTAssertEqual(paths(c, "set").first, "/System/Applications/System Settings.app")
        let d = corpus([
            ("/System/Library/CoreServices/Finder.app", .app, 0, "Finder"),
            ("/Applications/Finder.app", .app, 9, "Finder"),
        ])
        let r = d.search(SearchQuery(text: "fin"))
        XCTAssertEqual(r?.hits.map(\.score).count, 2)
        XCTAssertEqual(r?.hits[0].score, r?.hits[1].score, "same name, same score, whatever the depth")
    }

    /// §5.2: a name over 80 bytes is prose; it loses 1 point (10 rank units) per 4 bytes
    /// over, so a short name matching the same word whole ranks above it.
    func testLongNamesLoseToShortOnes() {
        let longName = "2026-03-14-notes-on-renewing-the-field-permit-so-only-the-north-transect-team-can-sample-this-season.md"
        let shortName = "expired-permit-scan.png"
        let c = files(["/n/" + longName, "/n/" + shortName])
        XCTAssertGreaterThan(longName.utf8.count, 80)
        XCTAssertEqual(paths(c, "permit"), ["/n/" + shortName, "/n/" + longName])
        guard let r = c.search(SearchQuery(text: "permit")) else { return XCTFail() }
        // Both match `permit` as a whole word not at the name start (100); coverage is
        // 60 · min(q, len) · min(q, 4) / (4 · len) tenths for q = 6 matched characters; the long
        // name also loses 10 tenths per 4 bytes over 80 (at most 30 points).
        let q = "permit".utf8.count
        func coverage(_ len: Int) -> Int { 60 * min(q, len) * min(q, 4) / (4 * len) }
        let over = longName.utf8.count - 80
        XCTAssertEqual(Int(r.hits[0].score - r.hits[1].score),
                       coverage(shortName.utf8.count) - coverage(longName.utf8.count) + 10 * min(30, over / 4))
    }
}
