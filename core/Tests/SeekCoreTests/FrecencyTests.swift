// Pins the frecency file and its arithmetic (docs/ARCHITECTURE.md §7.2, §5.6):
// tolerant load (unreadable → empty and reported, never rewritten), vanished
// paths dropped at load, atomic round trip, the 14-day half-life, the bonus
// formula and its ceiling, and the query-prefix learning rule. Expected numbers
// are computed from the §5.6 formulas with a fixed clock, never read from a run.
// Ranking effects through the Engine are in EngineTests.
// Reproduce: swift test --package-path core --filter FrecencyTests. 2026-12-13.

import XCTest
@testable import SeekCore
import SeekTestSupport

final class FrecencyTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let day: Double = 24 * 3600

    func testFrecencyTolerance() throws {
        let t = try TempTree()
        let url = URL(fileURLWithPath: t.seekHome).appendingPathComponent("frecency.json")
        // Absent: empty, nothing reported.
        XCTAssertEqual(Frecency.load(url), Frecency())

        for junk in ["{\"/a\": {\"count\": \"x\"}}", "not json", "[]", ""] {
            FileManager.default.createFile(atPath: url.path, contents: Data(junk.utf8))
            let f = Frecency.load(url)
            XCTAssertTrue(f.entries.isEmpty, junk)
            XCTAssertNotNil(f.problem, junk)
            XCTAssertEqual(FileManager.default.contents(atPath: url.path), Data(junk.utf8), "left as it was")
        }

        // Unreadable (mode 000): empty and reported.
        FileManager.default.createFile(atPath: url.path, contents: Data("{}".utf8))
        chmod(url.path, 0)
        defer { chmod(url.path, 0o644) }
        if getuid() != 0 {
            let f = Frecency.load(url)
            XCTAssertTrue(f.entries.isEmpty)
            XCTAssertNotNil(f.problem)
        }
    }

    func testRoundTripDropsVanishedPaths() throws {
        let t = try TempTree()
        t.file("kept.pdf")
        t.file("gone.pdf")
        let url = URL(fileURLWithPath: t.seekHome).appendingPathComponent("sub/frecency.json")
        var f = Frecency()
        f.record(t.path("kept.pdf"), query: "Kept", now: t0)
        f.record(t.path("gone.pdf"), query: "gone", now: t0)
        try f.save(url)
        let names = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
        XCTAssertEqual(names, ["frecency.json"], "atomic write leaves no temp file")
        try FileManager.default.removeItem(atPath: t.path("gone.pdf"))

        let back = Frecency.load(url)
        XCTAssertNil(back.problem)
        XCTAssertEqual(Array(back.entries.keys), [t.path("kept.pdf")])
        XCTAssertEqual(back.entries[t.path("kept.pdf")], .init(count: 1, lastUsed: t0.timeIntervalSince1970, queries: ["kept": 1]))
    }

    func testHalfLifeAndBonus() {
        var f = Frecency()
        f.record("/a", query: "a", now: t0)
        let e = f.entries["/a"]!
        XCTAssertEqual(f.weight(e, t0), 1, accuracy: 1e-12)
        XCTAssertEqual(f.weight(e, t0 + 14 * day), 0.5, accuracy: 1e-12, "14-day half-life")
        XCTAssertEqual(f.weight(e, t0 + 28 * day), 0.25, accuracy: 1e-12)
        XCTAssertEqual(f.weight(e, t0 - day), 1, accuracy: 1e-12, "a future lastUsed counts as age 0")
        // bonus = min(400, floor(150 × log2(1 + w)))
        XCTAssertEqual(f.bonus("/a", now: t0), 150)
        XCTAssertEqual(f.bonus("/a", now: t0 + 14 * day), Int32((150 * log2(1.5)).rounded(.down)))
        XCTAssertEqual(f.bonus("/nope", now: t0), 0)
        for _ in 0..<20 { f.record("/a", query: "a", now: t0) }
        XCTAssertEqual(f.bonus("/a", now: t0), 400, "ceiling")
    }

    func testLearnedRule() {
        var f = Frecency()
        f.record("/Applications/Safari.app", query: "sa", now: t0)
        XCTAssertEqual(f.learned(for: "sa", now: t0), "/Applications/Safari.app")
        XCTAssertEqual(f.learned(for: "S", now: t0), "/Applications/Safari.app", "a prefix of a learned query")
        XCTAssertEqual(f.learned(for: "  SA ", now: t0), "/Applications/Safari.app", "normalised")
        XCTAssertNil(f.learned(for: "saf", now: t0), "a longer query is not a prefix of `sa`")
        XCTAssertNil(f.learned(for: "", now: t0))

        // Slack chosen twice for `sl`: the best learned candidate for `s` becomes Slack;
        // `sa` still belongs to Safari.
        f.record("/Applications/Slack.app", query: "sl", now: t0)
        f.record("/Applications/Slack.app", query: "sl", now: t0)
        XCTAssertEqual(f.learned(for: "s", now: t0), "/Applications/Slack.app")
        XCTAssertEqual(f.learned(for: "sa", now: t0), "/Applications/Safari.app")

        // Decay: two Slack choices 28 days old (weight 2 × 0.25) lose to one fresh Safari choice.
        var g = Frecency()
        g.record("/Applications/Slack.app", query: "sl", now: t0)
        g.record("/Applications/Slack.app", query: "sl", now: t0)
        g.record("/Applications/Safari.app", query: "sa", now: t0 + 28 * day)
        XCTAssertEqual(g.learned(for: "s", now: t0 + 28 * day), "/Applications/Safari.app")

        // Multi-token queries are stored folded and prefix-matched as typed.
        f.record("/lib/Halberg_2026.pdf", query: "Hälberg 2026", now: t0)
        XCTAssertEqual(f.learned(for: "halberg 2", now: t0), "/lib/Halberg_2026.pdf")
    }

    func testRankedAndBounds() {
        var f = Frecency()
        f.record("/b", query: "", now: t0)
        f.record("/a", query: "", now: t0)
        f.record("/c", query: "", now: t0)
        f.record("/c", query: "", now: t0)
        XCTAssertEqual(f.ranked(now: t0), ["/c", "/a", "/b"], "weight, then path")
        XCTAssertEqual(f.entries["/a"]?.queries, [:], "an empty query is not learned")
        for i in 0..<(Frecency.maxQueriesPerEntry + 5) { f.record("/c", query: "q\(i)", now: t0) }
        XCTAssertEqual(f.entries["/c"]?.queries.count, Frecency.maxQueriesPerEntry)
    }
}
