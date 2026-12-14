// The relevance evaluation (docs/ARCHITECTURE.md §12): declarative cases — a query, an
// expectation and a severity — run through a search function and scored, so a ranking change
// is judged by numbers (top-1, top-3, mean reciprocal rank per category) rather than by eye.
// The built-in cases (`RelevanceCases.swift`) run on the synthetic evaluation corpus through
// the `Engine`; `seek-cli eval --real --cases <file>` runs a private file against the real
// index. Schema and workflow: docs/TESTING.md "Relevance evaluation".
//
// Tooling, not product: nothing in the app calls this file.

import Foundation

public struct RelevanceSuite: Codable, Sendable {
    /// Schema version; this code reads version 1.
    public var version: Int
    public var cases: [RelevanceCase]

    public static let schemaVersion = 1

    /// The committed suite, versioned with the code (§12's G/X rows and the rest).
    public static func builtIn() throws -> RelevanceSuite { try decode(Data(builtInJSON.utf8)) }

    public static func load(_ url: URL) throws -> RelevanceSuite { try decode(Data(contentsOf: url)) }

    /// Decodes and validates; a problem is an error naming the case, never a skipped case.
    public static func decode(_ data: Data) throws -> RelevanceSuite {
        let suite = try JSONDecoder().decode(RelevanceSuite.self, from: data)
        let problems = suite.problems()
        guard problems.isEmpty else { throw RelevanceError(problems.joined(separator: "; ")) }
        return suite
    }

    /// Everything that makes a suite unrunnable or vacuous.
    public func problems() -> [String] {
        var out: [String] = []
        if version != Self.schemaVersion { out.append("version \(version) (this build reads \(Self.schemaVersion))") }
        if cases.isEmpty { out.append("no cases") }
        var seen = Set<String>()
        for c in cases {
            if !seen.insert(c.id).inserted { out.append("\(c.id): duplicate id") }
            if c.allQueries.isEmpty { out.append("\(c.id): no query") }
            if !c.expect.hasAssertion { out.append("\(c.id): no expectation") }
            for ref in [c.expect.sameTopAs, c.expect.sameHitsAs].compactMap({ $0 }) where !seen.contains(ref) || ref == c.id {
                out.append("\(c.id): refers to \(ref), which is not an earlier case")
            }
            if let w = c.expect.within, w < 1 { out.append("\(c.id): within must be ≥ 1") }
            if let l = c.limit, l < 1 { out.append("\(c.id): limit must be ≥ 1") }
        }
        return out
    }
}

public struct RelevanceError: Error, CustomStringConvertible {
    public let description: String
    init(_ d: String) { description = d }
}

public struct RelevanceCase: Codable, Sendable {
    public enum Severity: String, Codable, Sendable {
        /// Must hold: a failure fails the run.
        case gate
        /// A known weakness, measured but not failing the run (docs/DECISIONS.md names each).
        case tracked
    }

    public var id: String
    public var category: String
    public var severity: Severity
    public var query: String?
    /// Several queries under one expectation (typing toward a target, determinism).
    public var queries: [String]?
    /// Searched inside this folder (§5.9); `~` is the evaluated home. Every hit must lie below it.
    public var scope: String?
    public var limit: Int?
    /// Activations recorded on a fresh engine before the search (§5.6). Never run on the real index.
    public var activations: [Activation]?
    public var expect: Expectation
    public var note: String?

    public var allQueries: [String] { queries ?? query.map { [$0] } ?? [] }
}

public struct Activation: Codable, Sendable {
    public var path: String
    public var query: String
    public var count: Int?
}

/// Every field optional; each one present is one assertion on every query of the case.
public struct Expectation: Codable, Sendable {
    /// The target: a hit whose path equals `path` (`~` expanded), title equals `title`, title
    /// starts with `titlePrefix` or contains `titleContains` (both case-insensitive) and kind
    /// equals `kind` — whichever are given.
    public var path: String?
    public var title: String?
    public var titlePrefix: String?
    public var titleContains: String?
    public var kind: ItemKind?
    /// The target's rank must be ≤ `within` (default 1).
    public var within: Int?
    /// The target's tier (or the first hit's, without a target).
    public var tier: HitTier?
    public var noHits: Bool?
    /// The first hit is the same path as that case's first hit.
    public var sameTopAs: String?
    /// The hits are the same paths, in the same order, as that case's.
    public var sameHitsAs: String?
    /// At least one hit, and every hit's folded path contains each of these folded strings.
    public var everyHitContains: [String]?
    /// Every hit's first matched title character is at a word start (§3, §5.8).
    public var wordStartsOnly: Bool?
    /// Documents intent only: every query of every case is run twice and must answer identically.
    public var deterministic: Bool?

    public var hasTarget: Bool { path != nil || title != nil || titlePrefix != nil || titleContains != nil }
    var hasAssertion: Bool {
        hasTarget || tier != nil || noHits != nil || sameTopAs != nil || sameHitsAs != nil
            || everyHitContains != nil || wordStartsOnly != nil || deterministic != nil
    }
}

public struct RelevanceResult: Codable, Sendable {
    public var id: String
    public var category: String
    public var severity: RelevanceCase.Severity
    public var queries: [String]
    public var passed: Bool
    public var failures: [String]
    /// Rank of the target per query (0 = not in the hits); nil without a target.
    public var targetRanks: [Int]?
    /// Why the case was not run; nil when it ran.
    public var skipped: String?
}

public struct RelevanceMetrics: Codable, Sendable {
    public var category: String
    public var cases = 0
    public var gatePassed = 0
    public var gateFailed = 0
    public var trackedPassed = 0
    public var trackedFailed = 0
    public var skipped = 0
    /// Queries with a target, the denominator of the three rates.
    public var rankedQueries = 0
    public var top1 = 0.0
    public var top3 = 0.0
    public var mrr = 0.0

    init(category: String, results: [RelevanceResult]) {
        self.category = category
        var ranks: [Int] = []
        for r in results {
            cases += 1
            if r.skipped != nil { skipped += 1; continue }
            switch (r.severity, r.passed) {
            case (.gate, true): gatePassed += 1
            case (.gate, false): gateFailed += 1
            case (.tracked, true): trackedPassed += 1
            case (.tracked, false): trackedFailed += 1
            }
            ranks += r.targetRanks ?? []
        }
        rankedQueries = ranks.count
        guard !ranks.isEmpty else { return }
        let n = Double(ranks.count)
        top1 = Double(ranks.filter { $0 == 1 }.count) / n
        top3 = Double(ranks.filter { $0 >= 1 && $0 <= 3 }.count) / n
        mrr = ranks.reduce(0) { $0 + ($1 > 0 ? 1 / Double($1) : 0) } / n
    }
}

public struct RelevanceReport: Codable, Sendable {
    public var mode: String
    public var results: [RelevanceResult]
    public var categories: [RelevanceMetrics]
    public var overall: RelevanceMetrics

    init(mode: String, results: [RelevanceResult]) {
        self.mode = mode
        self.results = results
        var order: [String] = []
        for r in results where !order.contains(r.category) { order.append(r.category) }
        categories = order.map { c in RelevanceMetrics(category: c, results: results.filter { $0.category == c }) }
        overall = RelevanceMetrics(category: "all", results: results)
    }

    public var gateFailures: [RelevanceResult] { results.filter { $0.severity == .gate && !$0.passed && $0.skipped == nil } }

    /// The per-category table, then every failure and skip with its reason.
    public func table() -> String {
        func pct(_ m: RelevanceMetrics, _ v: Double) -> String { m.rankedQueries == 0 ? "-" : String(format: "%.0f%%", v * 100) }
        func row(_ m: RelevanceMetrics) -> String {
            let gate = "\(m.gatePassed)/\(m.gatePassed + m.gateFailed)"
            let tracked = m.trackedPassed + m.trackedFailed == 0 ? "-" : "\(m.trackedPassed)/\(m.trackedPassed + m.trackedFailed)"
            let mrr = m.rankedQueries == 0 ? "-" : String(format: "%.3f", m.mrr)
            return m.category.padding(toLength: 24, withPad: " ", startingAt: 0)
                + [String(m.cases), gate, tracked, String(m.skipped), String(m.rankedQueries), pct(m, m.top1), pct(m, m.top3), mrr]
                .map { $0.leftPadded(8) }.joined()
        }
        var lines = ["relevance evaluation (\(mode)): \(results.count) cases",
                     "category".padding(toLength: 24, withPad: " ", startingAt: 0)
                        + ["cases", "gate", "tracked", "skipped", "ranked", "top-1", "top-3", "MRR"].map { $0.leftPadded(8) }.joined()]
        lines += categories.map(row)
        lines.append(row(overall))
        lines.append(String(format: "top-1 %.3f  top-3 %.3f  MRR %.3f over %d ranked queries", overall.top1, overall.top3,
                            overall.mrr, overall.rankedQueries))
        for r in results {
            if let s = r.skipped { lines.append("skip \(r.id): \(s)"); continue }
            guard !r.passed else { continue }
            let label = r.severity == .gate ? "FAIL gate" : "tracked (known weakness)"
            lines.append("\(label) \(r.id) [\(r.category)]: " + r.failures.joined(separator: "; "))
        }
        lines.append(gateFailures.isEmpty ? "PASS: every gate case holds" : "FAIL: \(gateFailures.count) gate case(s) failed")
        return lines.joined(separator: "\n")
    }
}

private extension String {
    func leftPadded(_ n: Int) -> String { count >= n ? " " + self : String(repeating: " ", count: n - count) + self }
}

public enum RelevanceEval {
    public typealias Search = (SearchQuery) -> SearchResponse?

    /// A search surface: how to answer, and (when allowed) how to record an activation first.
    public struct Surface {
        public var search: Search
        public var record: ((SearchHit, String) -> Void)?
        public init(search: @escaping Search, record: ((SearchHit, String) -> Void)?) {
            self.search = search
            self.record = record
        }
    }

    /// Runs every case. `base` answers cases without activations; `fresh` makes a new surface
    /// for each case with activations (nil: such cases are skipped with the reason).
    ///
    /// `redact` keeps a private cases file's contents out of the report (§12): queries are
    /// dropped, failures name ranks and case ids but no query, path or title, and a category
    /// that is not one of the built-in suite's is printed as `category-N` (it is free text the
    /// owner wrote). The report then carries ids, categories, ranks and counts only.
    public static func run(_ suite: RelevanceSuite, mode: String, home: String, base: Surface,
                           fresh: (() -> (surface: Surface, cleanup: () -> Void))?, redact: Bool = false) -> RelevanceReport {
        var firstHits: [String: [String]] = [:]
        var results: [RelevanceResult] = []
        let known = redact ? Set(((try? RelevanceSuite.builtIn())?.cases ?? []).map(\.category)) : []
        var aliases: [String: String] = [:]
        for c in suite.cases {
            var category = c.category
            if redact && !known.contains(category) {
                category = aliases[category] ?? "category-\(aliases.count + 1)"
                aliases[c.category] = category
            }
            var result = RelevanceResult(id: c.id, category: category, severity: c.severity, queries: redact ? [] : c.allQueries,
                                         passed: false, failures: [], targetRanks: c.expect.hasTarget ? [] : nil)
            var surface = base
            var cleanup: () -> Void = {}
            if let acts = c.activations, !acts.isEmpty {
                guard let fresh else {
                    result.skipped = "records activations, which would write the real frecency file"
                    results.append(result)
                    continue
                }
                (surface, cleanup) = fresh()
                for a in acts {
                    let p = expand(a.path, home)
                    let hit = SearchHit(kind: .file, path: p, title: (p as NSString).lastPathComponent)
                    for _ in 0..<max(1, a.count ?? 1) { surface.record?(hit, a.query) }
                }
            }
            evaluate(c, home: home, surface.search, firstHits: &firstHits, into: &result, redact: redact)
            cleanup()
            result.passed = result.failures.isEmpty
            results.append(result)
        }
        return RelevanceReport(mode: mode, results: results)
    }

    static func evaluate(_ c: RelevanceCase, home: String, _ search: Search, firstHits: inout [String: [String]],
                         into result: inout RelevanceResult, redact: Bool = false) {
        let e = c.expect
        let scope = c.scope.map { expand($0, home) }
        let limit = c.limit ?? 50
        for (qi, q) in c.allQueries.enumerated() {
            let sq = SearchQuery(text: q, limit: limit, scope: scope)
            // Redacted: the query is named by its position, and `shown` replaces a path or title.
            let label = redact ? "query \(qi + 1)" : "\"\(q)\""
            func shown(_ text: String, _ placeholder: String) -> String { redact ? placeholder : text }
            func top(_ r: SearchResponse) -> String { redact ? "" : "; top: " + RelevanceEval.top(r) }
            guard let r = search(sq), let again = search(sq) else {
                result.failures.append("\(label): search returned nil")
                continue
            }
            func fail(_ s: String) { result.failures.append("\(label): \(s)") }
            if r.hits != again.hits { fail("not deterministic: two runs answered differently (§5.7)") }
            let paths = r.hits.map(\.path)
            if qi == 0 { firstHits[c.id] = paths }
            if let scope, let out = r.hits.first(where: { !$0.path.hasPrefix(scope == "/" ? "/" : scope + "/") }) {
                fail("\(shown(out.path, "a hit")) is not below the scope\(shown(" " + scope, ""))")
            }
            var target: SearchHit?
            if e.hasTarget {
                let k = r.hits.firstIndex { matchesTarget($0, e, home) }
                result.targetRanks?.append(k.map { $0 + 1 } ?? 0)
                target = k.map { r.hits[$0] }
                let within = e.within ?? 1
                if let k {
                    if k + 1 > within { fail("target at rank \(k + 1), want ≤ \(within)\(top(r))") }
                } else {
                    fail("target not in the \(r.hits.count) hits\(top(r))")
                }
            }
            if let tier = e.tier {
                let h = e.hasTarget ? target : r.hits.first
                if h?.tier != tier { fail("tier \(h?.tier?.rawValue ?? "none"), want \(tier.rawValue)") }
            }
            if e.noHits == true && (!r.hits.isEmpty || r.totalMatched != 0) {
                fail("\(r.totalMatched) hits, want none\(top(r))")
            }
            if let ref = e.sameTopAs, paths.first != firstHits[ref]?.first {
                fail(redact ? "first hit differs from \(ref)'s" : "first hit \(paths.first ?? "none"), want \(ref)'s \(firstHits[ref]?.first ?? "none")")
            }
            if let ref = e.sameHitsAs, paths != firstHits[ref] { fail("hits differ from \(ref)'s") }
            if let words = e.everyHitContains {
                let folded = words.map { Fold.fold($0) }
                if r.hits.isEmpty { fail("no hits, want hits containing \(shown("\(words)", "the expected words"))") }
                for h in r.hits where !folded.allSatisfy({ contains(Fold.fold(h.path), $0) }) {
                    fail("\(shown(h.path, "a hit")) does not contain \(shown("\(words)", "the expected words"))")
                    break
                }
            }
            if e.wordStartsOnly == true {
                for h in r.hits where !matchesAtWordStart(h) {
                    fail("\(shown(h.title, "a hit")) matched mid-word (§5.8)")
                    break
                }
            }
        }
    }

    static func matchesTarget(_ h: SearchHit, _ e: Expectation, _ home: String) -> Bool {
        if let p = e.path, !h.path.utf8.elementsEqual(expand(p, home).utf8) { return false }
        if let t = e.title, h.title != t { return false }
        if let t = e.titlePrefix, !h.title.lowercased().hasPrefix(t.lowercased()) { return false }
        if let t = e.titleContains, !h.title.lowercased().contains(t.lowercased()) { return false }
        if let k = e.kind, h.kind != k { return false }
        return true
    }

    /// §3: the first matched character follows nothing, a separator, or is a lower→upper step.
    static func matchesAtWordStart(_ h: SearchHit) -> Bool {
        guard let i = h.titleMatches.first else { return false }
        let units = Array(h.title.utf16)
        guard i < units.count else { return false }
        guard i > 0 else { return true }
        let before = units[i - 1]
        if Set("/_-. ([".utf16).contains(before) { return true }
        return (97...122).contains(before) && (65...90).contains(units[i])
    }

    static func contains(_ hay: [UInt8], _ needle: [UInt8]) -> Bool {
        guard !needle.isEmpty else { return true }
        guard hay.count >= needle.count else { return false }
        return (0...(hay.count - needle.count)).contains { hay[$0..<($0 + needle.count)].elementsEqual(needle) }
    }

    static func top(_ r: SearchResponse, _ n: Int = 3) -> String {
        r.hits.prefix(n).enumerated().map { "\($0 + 1). \($1.path)" }.joined(separator: ", ")
    }

    public static func expand(_ p: String, _ home: String) -> String {
        p == "~" ? home : p.hasPrefix("~/") ? home + p.dropFirst() : p
    }

    // MARK: the synthetic surface

    /// The evaluation corpus behind an `Engine`: its files as the index, its apps as the catalog
    /// (§5.5), a fixed clock, and state (frecency) under `stateDirectory`.
    public static func syntheticEngine(_ corpus: Corpus, stateDirectory: URL) -> Engine {
        let files = (0..<Int32(corpus.count)).filter { corpus.kind(Int($0)) != .app }
        let apps = (0..<corpus.count).filter { corpus.kind($0) == .app }.map {
            AppEntry(path: corpus.path($0), title: corpus.title($0), mtime: corpus.records[$0].mtime)
        }
        let paths = Engine.Paths(config: stateDirectory.appendingPathComponent("config.json"),
                                 frecency: stateDirectory.appendingPathComponent("frecency.json"),
                                 snapshot: stateDirectory.appendingPathComponent("index.snapshot"))
        let e = Engine(paths: paths, apps: apps, files: Generation(segments: [Segment(corpus: corpus, live: files)]),
                       clock: { Date(timeIntervalSince1970: 1_800_000_000) })
        e.start(watch: false)
        return e
    }

    /// A surface over the evaluation corpus. Scoped queries are answered by the matcher with the
    /// scope as the index spells it: the corpus is not on disk, so the Engine's resolution of a
    /// scope (`F_GETPATH`, §5.9) cannot run; that resolution is pinned by `ScopeTests` on a temp tree.
    public static func syntheticSurface(_ corpus: Corpus, engine: Engine) -> Surface {
        let files = Generation(segments: [Segment(corpus: corpus, live: (0..<Int32(corpus.count)).filter { corpus.kind(Int($0)) != .app })])
        return Surface(search: { q in q.scope == nil ? engine.search(q, isCancelled: { false }) : files.search(q) },
                       record: { engine.recordActivation($0, query: $1) })
    }

    /// Runs `suite` on the synthetic evaluation corpus with every state file in a temporary
    /// directory that is removed afterwards. Never reads or writes the user's state.
    public static func runSynthetic(_ suite: RelevanceSuite, corpus: Corpus = SyntheticTree.evaluationCorpus(),
                                    redact: Bool = false) -> RelevanceReport {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("seek-eval-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let base = syntheticEngine(corpus, stateDirectory: root.appendingPathComponent("base"))
        var n = 0
        return run(suite, mode: "synthetic corpus, \(corpus.count) entries", home: SyntheticTree.home,
                   base: syntheticSurface(corpus, engine: base), fresh: {
            n += 1
            let e = syntheticEngine(corpus, stateDirectory: root.appendingPathComponent("case-\(n)"))
            return (syntheticSurface(corpus, engine: e), { e.stop() })
        }, redact: redact)
    }
}
