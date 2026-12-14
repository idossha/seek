// The relevance evaluation (docs/ARCHITECTURE.md §12): the built-in cases
// (`RelevanceSuite.builtInJSON`, ids G1–G15 and X1–X8 plus one or more per category) through the
// Engine on the synthetic evaluation corpus (`SyntheticTree.evaluationCorpus`, 60,000 generated
// entries plus the named ones). Fails on any `gate` case; prints the per-category table with
// top-1, top-3 and MRR so a ranking change is judged by numbers. `tracked` cases are the known
// weaknesses in docs/DECISIONS.md: measured, never failing.
//
// Where the numbers come from: every expectation is written in the cases file from the
// contract's rule for that case (§5), never from a previous run; the runner's own assertions
// are driven red here by a suite of deliberately wrong expectations.
// Reproduce: swift test --package-path core --filter RelevanceTests, or `seek-cli eval`.
// Latency is `seek-cli bench` in release (§10 #1); G13's debug check below is a smoke bound.
// 2026-12-14.

import XCTest
import SeekCore
import SeekTestSupport

final class RelevanceTests: XCTestCase {
    func testEveryGateCaseHolds() throws {
        let suite = try RelevanceSuite.builtIn()
        let report = RelevanceEval.runSynthetic(suite, corpus: EvaluationFixture.corpus)
        print(report.table())
        XCTAssertEqual(report.results.count, suite.cases.count, "has cases to check")
        XCTAssertEqual(report.results.filter { $0.skipped != nil }.map(\.id), [], "the synthetic surface runs every case")
        XCTAssertEqual(report.gateFailures.map(\.id), [], report.table())
        XCTAssertGreaterThan(report.overall.rankedQueries, 30, "the rates have a denominator")
    }

    /// §12's golden ids keep their numbers, and every category the strategy names has a case.
    func testBuiltInSuiteCoversTheContract() throws {
        let suite = try RelevanceSuite.builtIn()
        let ids = Set(suite.cases.map(\.id))
        for id in (1...15).map({ "G\($0)" }) + (1...8).map({ "X\($0)" }) {
            XCTAssertTrue(ids.contains(id), "\(id) is a §12 row")
        }
        let categories = Set(suite.cases.map(\.category))
        for c in ["exact-words", "word-order", "typo-transposition", "typo-substitution", "typo-insertion",
                  "typo-deletion", "dropped-words", "diacritics", "initials", "app-over-file", "directories",
                  "depth", "long-names", "short-queries", "scoped", "frecency", "determinism", "no-match"] {
            XCTAssertTrue(categories.contains(c), "a case for \(c)")
        }
        XCTAssertFalse(suite.cases.filter { $0.severity == .tracked }.isEmpty, "the known weaknesses are tracked cases")
    }

    /// Every path a case names exists in the corpus, so a renamed fixture cannot turn a case into
    /// a silent "target not found" that only a tracked case would tolerate.
    func testEveryNamedPathIsInTheCorpus() throws {
        let c = EvaluationFixture.corpus
        let all = Set((0..<c.count).map { Array(c.path($0).utf8) })
        let suite = try RelevanceSuite.builtIn()
        let named = suite.cases.flatMap { k in [k.expect.path, k.scope].compactMap { $0 } + (k.activations ?? []).map(\.path) }
        XCTAssertFalse(named.isEmpty)
        for p in named {
            XCTAssertTrue(all.contains(Array(RelevanceEval.expand(p, SyntheticTree.home).utf8)), p)
        }
    }

    func testFixtureShape() {
        let c = EvaluationFixture.corpus
        XCTAssertGreaterThanOrEqual(c.count, 50_000, "§12: ≥ 50,000 synthetic paths")
        let paths = (0..<c.count).map { c.path($0) }
        XCTAssertEqual(Set(paths.map { Array($0.utf8) }).count, paths.count, "paths are unique")
        XCTAssertGreaterThanOrEqual((0..<c.count).filter { c.kind($0) == .app }.count, 120)
        XCTAssertGreaterThan(paths.filter { $0.contains("_2018_") }.count, 30, "G1 needs many *_2018_* files")
        XCTAssertFalse(paths.contains { $0.hasPrefix("/Users/") && !$0.hasPrefix(SyntheticTree.home + "/") && $0 != "/Users" },
                       "one invented home")
    }

    /// G13's latency half, as a guard against a pathological slowdown only: a one-character query
    /// on the fixture answers well inside half a second in a debug build on any machine. The §10 #1
    /// bar itself is a release-build percentile on the reference machine, printed by `seek-cli
    /// bench` — a wall-clock bar asserted here failed on a hosted CI runner (33.7 ms against 25 ms)
    /// with nothing wrong in the code.
    func testG13ShortQueryLatencySmoke() {
        var times: [UInt64] = []
        for _ in 0..<5 { times.append(EvaluationFixture.search("s")?.elapsedNanoseconds ?? .max) }
        XCTAssertLessThanOrEqual(times.sorted()[2], 500_000_000)
    }

    // MARK: the runner, driven red

    func testRunnerReportsEachKindOfFailure() throws {
        let wrong = """
            {"version": 1, "cases": [
              {"id": "a", "category": "c", "severity": "gate", "query": "saf", "expect": {"path": "/Applications/Slack.app"}},
              {"id": "b", "category": "c", "severity": "gate", "query": "saf", "expect": {"tier": "typo"}},
              {"id": "c", "category": "c", "severity": "gate", "query": "saf", "expect": {"noHits": true}},
              {"id": "d", "category": "c", "severity": "gate", "query": "vsc", "expect": {"sameTopAs": "a"}},
              {"id": "e", "category": "c", "severity": "gate", "query": "tavrin 2018", "expect": {"everyHitContains": ["zzz"]}},
              {"id": "f", "category": "c", "severity": "gate", "query": "zzzzqqqq", "expect": {"everyHitContains": ["a"]}},
              {"id": "g", "category": "c", "severity": "gate", "query": "tavrin", "scope": "~/Documents", "expect": {"path": "~/x", "within": 2}},
              {"id": "h", "category": "c", "severity": "tracked", "query": "saf", "expect": {"titlePrefix": "Nope"}},
              {"id": "i", "category": "c", "severity": "gate", "query": "saf", "activations": [{"path": "/Applications/Safari.app", "query": "s"}],
               "expect": {"path": "/Applications/Safari.app"}}
            ]}
            """
        let suite = try RelevanceSuite.decode(Data(wrong.utf8))
        let report = RelevanceEval.runSynthetic(suite, corpus: EvaluationFixture.corpus)
        XCTAssertEqual(report.gateFailures.map(\.id), ["a", "b", "c", "d", "e", "f", "g"], report.table())
        XCTAssertEqual(report.results.first { $0.id == "h" }?.passed, false, "tracked failures are reported")
        XCTAssertEqual(report.results.first { $0.id == "i" }?.passed, true)
        XCTAssertTrue(report.table().contains("FAIL: 7 gate case(s) failed"))
        XCTAssertEqual(report.results.first { $0.id == "a" }?.targetRanks, [0], "absent target ranks 0")

        // Without a fresh surface (the real index) activations are skipped with the reason, never run.
        let e = EvaluationFixture.engine
        let realLike = RelevanceEval.run(suite, mode: "test", home: SyntheticTree.home,
                                         base: .init(search: { e.search($0, isCancelled: { false }) }, record: nil), fresh: nil)
        XCTAssertNotNil(realLike.results.first { $0.id == "i" }?.skipped)
    }

    func testInvalidSuitesAreRefused() {
        let bad = [
            #"{"version": 2, "cases": [{"id": "a", "category": "c", "severity": "gate", "query": "q", "expect": {"noHits": true}}]}"#,
            #"{"version": 1, "cases": []}"#,
            #"{"version": 1, "cases": [{"id": "a", "category": "c", "severity": "gate", "query": "q", "expect": {}}]}"#,
            #"{"version": 1, "cases": [{"id": "a", "category": "c", "severity": "gate", "expect": {"noHits": true}}]}"#,
            #"{"version": 1, "cases": [{"id": "a", "category": "c", "severity": "gate", "query": "q", "expect": {"sameTopAs": "b"}}]}"#,
            #"{"version": 1, "cases": [{"id": "a", "category": "c", "severity": "gate", "query": "q", "expect": {"noHits": true}}, {"id": "a", "category": "c", "severity": "gate", "query": "q", "expect": {"noHits": true}}]}"#,
            #"{"version": 1, "cases": [{"id": "a", "category": "c", "severity": "blocker", "query": "q", "expect": {"noHits": true}}]}"#,
            #"{"version": 1, "cases": [{"id": "a", "category": "c", "severity": "gate", "query": "q", "expect": {"title": "x", "within": 0}}]}"#,
        ]
        for json in bad {
            XCTAssertThrowsError(try RelevanceSuite.decode(Data(json.utf8)), json)
        }
    }
}
