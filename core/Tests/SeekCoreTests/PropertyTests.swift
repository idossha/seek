// Property-based tests for the invariants the contract states (docs/ARCHITECTURE.md §3, §4, §5),
// over seeded random corpora and queries. Each property runs for every seed in
// `propertySeeds`; a failure message carries the seed and the command that re-runs only it
// (`SEEK_PROPERTY_SEED=<n>`). The incremental-equals-fresh-walk property is
// `IndexEquivalenceTests` (it walks disks, so it is in the integration target).
//
// Where the expectations come from: each property is a sentence of the contract, cited beside
// it; nothing is compared with a previous run. The generators draw from the invented
// vocabulary below plus adversarial pieces (combining marks, emoji, camel case, separators).
// Reproduce: swift test --package-path core --filter PropertyTests. 2026-12-14.

import XCTest
import SeekCore
import SeekTestSupport

final class PropertyTests: XCTestCase {
    static let seeds = propertySeeds([1, 2, 3, 2026_12_14])

    static let stems = ["Tavrin", "Corsten", "Halberg", "D\u{00F6}rrfeld", "Do\u{0308}rrfeld", "Dorrfeld", "reef", "Reef",
                        "kelp", "Sediment", "flux", "notes", "Notes", "report", "README", "caf\u{00E9}", "cafe\u{0301}",
                        "survey", "SurveyData", "poly", "PolyGlyph", "2018", "2026", "x", "\u{1F600}", "\u{0301}", "data"]
    static let dirs = ["Research", "Projects", "Documents", "lib", "Coral-Reefs", "kelp_forests", ".hidden", "a b", "notes"]
    static let seps = ["_", "-", " ", ".", ""]

    struct Gen {
        var rng: SeededRandom
        mutating func name() -> String {
            (0..<(1 + rng.int(4))).map { _ in rng.pick(PropertyTests.stems) }.joined(separator: rng.pick(PropertyTests.seps))
                + rng.pick(["", ".pdf", ".md", ".txt", ""])
        }
        mutating func path() -> String {
            "/r/" + (0..<rng.int(4)).map { _ in rng.pick(PropertyTests.dirs) }.map { $0 + "/" }.joined() + name()
        }
        /// A query of 1–3 tokens: pieces of stems, sometimes with one edit, sometimes junk.
        mutating func query() -> String {
            (0..<(1 + rng.int(3))).map { _ -> String in
                var w = Array(rng.pick(PropertyTests.stems).lowercased())
                if w.count > 2 && rng.chance(50) { w = Array(w.prefix(1 + rng.int(w.count))) }
                if w.count > 3 && rng.chance(25) {
                    let i = rng.int(w.count - 1)
                    w.swapAt(i, i + 1)  // a transposition
                }
                if rng.chance(10) { w = Array("zq" + String(w)) }
                return String(w)
            }.joined(separator: " ")
        }
        mutating func corpus(_ n: Int) -> (Corpus, [String]) {
            var b = CorpusBuilder()
            var paths: [String] = []
            var seen = Set<[UInt8]>()
            while paths.count < n {
                let p = path()
                guard seen.insert(Array(p.utf8)).inserted else { continue }
                let kind: ItemKind = rng.chance(10) ? .directory : .file
                if b.append(path: p, kind: kind, mtime: Int64(1_600_000_000 + rng.int(1000))) { paths.append(p) }
            }
            return (b.freeze(), paths)
        }
    }

    func search(_ g: Generation, _ q: String, scope: String? = nil, limit: Int = 10_000) -> SearchResponse? {
        g.search(SearchQuery(text: q, limit: limit, scope: scope))
    }

    /// §5.1: token order carries no meaning — every permutation of the tokens gives the same hits.
    func testTokenOrderInvariance() {
        for seed in Self.seeds {
            var gen = Gen(rng: SeededRandom(seed: seed))
            let (c, _) = gen.corpus(400)
            let g = Generation(segments: [Segment(corpus: c)])
            for _ in 0..<60 {
                let tokens = gen.query().split(separator: " ").map(String.init)
                guard tokens.count > 1 else { continue }
                let reversed = tokens.reversed().joined(separator: " ")
                XCTAssertEqual(search(g, tokens.joined(separator: " "))?.hits, search(g, reversed)?.hits,
                               "\(tokens) — " + seedNote(seed, "PropertyTests/testTokenOrderInvariance"))
            }
        }
    }

    /// §3: folding is idempotent; precomposed, decomposed and upper-case spellings fold alike.
    func testFoldIdempotenceAndEquivalence() {
        for seed in Self.seeds {
            var gen = Gen(rng: SeededRandom(seed: seed))
            for _ in 0..<300 {
                let s = gen.name()
                let once = Fold.fold(s)
                let note = "\(s.unicodeScalars.map { String($0.value, radix: 16) }) — " + seedNote(seed, "PropertyTests/testFoldIdempotenceAndEquivalence")
                XCTAssertEqual(Fold.fold(String(decoding: once, as: UTF8.self)), once, note)
                XCTAssertEqual(Fold.fold(s.precomposedStringWithCanonicalMapping), once, note)
                XCTAssertEqual(Fold.fold(s.decomposedStringWithCanonicalMapping), once, note)
                XCTAssertEqual(Fold.fold(s.uppercased()), Fold.fold(s.uppercased().lowercased()), note)
            }
        }
    }

    /// §4: titleMatches are UTF-16 offsets into the title, ascending, unique and in bounds.
    func testTitleMatchesAscendingAndInBounds() {
        for seed in Self.seeds {
            var gen = Gen(rng: SeededRandom(seed: seed))
            let (c, _) = gen.corpus(400)
            let g = Generation(segments: [Segment(corpus: c)])
            for _ in 0..<80 {
                let q = gen.query()
                for h in search(g, q)?.hits ?? [] {
                    let n = h.title.utf16.count
                    let ok = h.titleMatches.allSatisfy { $0 >= 0 && $0 < n } && zip(h.titleMatches, h.titleMatches.dropFirst()).allSatisfy { $0 < $1 }
                    XCTAssertTrue(ok, "\(q) → \(h.title) \(h.titleMatches) — " + seedNote(seed, "PropertyTests/testTitleMatchesAscendingAndInBounds"))
                }
            }
        }
    }

    /// §5.7: the order is total — the same entries give the same hits, whatever order they were
    /// added in, and a query asked twice answers identically.
    func testDeterminismAcrossInsertionOrder() {
        for seed in Self.seeds {
            var gen = Gen(rng: SeededRandom(seed: seed))
            let (c, paths) = gen.corpus(400)
            var shuffled = Array(0..<c.count)
            var r = SeededRandom(seed: seed ^ 0xD15)
            for i in stride(from: shuffled.count - 1, to: 0, by: -1) { shuffled.swapAt(i, r.int(i + 1)) }
            var b = CorpusBuilder()
            for i in shuffled { b.append(path: paths[i], kind: c.kind(i), mtime: c.records[i].mtime) }
            let g1 = Generation(segments: [Segment(corpus: c)])
            let g2 = Generation(segments: [Segment(corpus: b.freeze())])
            for _ in 0..<60 {
                let q = gen.query()
                let a = search(g1, q, limit: 30)
                XCTAssertEqual(a?.hits, search(g1, q, limit: 30)?.hits, "\(q) twice — " + seedNote(seed, "PropertyTests/testDeterminismAcrossInsertionOrder"))
                XCTAssertEqual(a?.hits, search(g2, q, limit: 30)?.hits, "\(q) reordered — " + seedNote(seed, "PropertyTests/testDeterminismAcrossInsertionOrder"))
                XCTAssertEqual(a?.totalMatched, search(g2, q, limit: 30)?.totalMatched)
            }
        }
    }

    /// §5.9: a scope narrows the candidates and changes nothing else — its strict hits are exactly
    /// the unscoped strict hits below the folder, in the same relative order.
    func testScopedStrictHitsAreTheUnscopedOnesBelowTheFolder() {
        for seed in Self.seeds {
            var gen = Gen(rng: SeededRandom(seed: seed))
            let (c, paths) = gen.corpus(500)
            let g = Generation(segments: [Segment(corpus: c)])
            let folders = Set(paths.map { ($0 as NSString).deletingLastPathComponent }).filter { $0 != "/r" }.sorted()
            XCTAssertFalse(folders.isEmpty, "has folders to scope to")
            var r = SeededRandom(seed: seed ^ 0x5C0)
            for _ in 0..<60 {
                let scope = r.pick(folders)
                let q = gen.query()
                let strict = { (resp: SearchResponse?) in (resp?.hits ?? []).filter { $0.tier == .strict }.map(\.path) }
                let inside = strict(search(g, q, scope: scope))
                let below = strict(search(g, q)).filter { $0.hasPrefix(scope + "/") }
                XCTAssertEqual(inside, below, "\(q) in \(scope) — " + seedNote(seed, "PropertyTests/testScopedStrictHitsAreTheUnscopedOnesBelowTheFolder"))
            }
        }
    }

    /// §5.3, §5.4: tiers never interleave — no typo hit above a strict one, no partial hit above either.
    func testTiersNeverInterleave() {
        let rank: [HitTier: Int] = [.strict: 0, .typo: 1, .partial: 2]
        for seed in Self.seeds {
            var gen = Gen(rng: SeededRandom(seed: seed))
            let (c, _) = gen.corpus(400)
            let g = Generation(segments: [Segment(corpus: c)])
            var sawTypo = false
            for _ in 0..<150 {
                let q = gen.query()
                let tiers = (search(g, q)?.hits ?? []).compactMap { $0.tier.flatMap { rank[$0] } }
                if tiers.contains(1) { sawTypo = true }
                XCTAssertEqual(tiers, tiers.sorted(), "\(q) — " + seedNote(seed, "PropertyTests/testTiersNeverInterleave"))
            }
            XCTAssertTrue(sawTypo, "the generator reaches the typo tier — " + seedNote(seed, "PropertyTests/testTiersNeverInterleave"))
        }
    }

    /// §5.6: frecency adjusts, text decides — activations never add a path that the same query
    /// does not match without them (checked over every hit, not a top-N). The one addition allowed
    /// (amended 2026-12-14 with §5.6) is the query's learned candidate, which is scored in whatever
    /// tier it matches — a dropped-token match beside strict hits — and must still match some token.
    func testFrecencyNeverLiftsANonMatch() throws {
        for seed in Self.seeds {
            var gen = Gen(rng: SeededRandom(seed: seed))
            let t = try TempTree()
            // Real files, because the Engine shows a frecent path only while it exists (§5.6).
            var b = CorpusBuilder()
            var paths: [String] = []
            for i in 0..<120 {
                let rel = "f\(i)_" + gen.name().replacingOccurrences(of: "/", with: "_")
                t.file(rel)
                if b.append(path: t.path(rel), kind: .file, mtime: 1_600_000_000) { paths.append(t.path(rel)) }
            }
            let c = b.freeze()
            let plain = RelevanceEval.syntheticEngine(c, stateDirectory: URL(fileURLWithPath: t.seekHome + "/plain"))
            let used = RelevanceEval.syntheticEngine(c, stateDirectory: URL(fileURLWithPath: t.seekHome + "/used"))
            var r = SeededRandom(seed: seed ^ 0xF4E)
            // The same activations in a bare Frecency with the engines' clock, to name each query's learned candidate.
            var mirror = Frecency()
            let clock = Date(timeIntervalSince1970: 1_800_000_000)
            for _ in 0..<40 {
                let p = r.pick(paths)
                let q = gen.query()
                used.recordActivation(SearchHit(kind: .file, path: p, title: (p as NSString).lastPathComponent), query: q)
                mirror.record(p, query: q, now: clock)
            }
            var learnedAdded = 0
            for _ in 0..<60 {
                let q = gen.query()
                // A query that folds to no token (only combining marks) is the empty query, which
                // answers the recents by definition (§5.6); the property is about text queries.
                guard !Fold.tokens(q).isEmpty else { continue }
                let without = Set((plain.search(SearchQuery(text: q, limit: 1000), isCancelled: { false })?.hits ?? []).map(\.path))
                let with = (used.search(SearchQuery(text: q, limit: 1000), isCancelled: { false })?.hits ?? []).map(\.path)
                let learned = mirror.learned(for: q, now: clock)
                let extra = with.filter { !without.contains($0) }
                XCTAssertTrue(extra.allSatisfy { $0 == learned }, "\(q): \(extra) — " + seedNote(seed, "PropertyTests/testFrecencyNeverLiftsANonMatch"))
                if let l = learned, extra.contains(l) {
                    learnedAdded += 1
                    // It matches some token of the query on its own (a one-entry corpus answers it).
                    var one = CorpusBuilder()
                    _ = one.append(path: l, kind: .file, mtime: 1_600_000_000)
                    XCTAssertFalse((Generation(segments: [Segment(corpus: one.freeze())]).search(SearchQuery(text: q))?.hits ?? []).isEmpty,
                                   "\(q): the added learned candidate matches — " + seedNote(seed, "PropertyTests/testFrecencyNeverLiftsANonMatch"))
                }
            }
            print("seed \(seed): learned candidates added beside the plain hits: \(learnedAdded)")
            plain.stop()
            used.stop()
        }
    }
}
