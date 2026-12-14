// Robustness (docs/ARCHITECTURE.md §6.5, §7.2, §7.3, §4): seeded, bounded fuzzing of every input
// the core reads from outside — snapshot bytes (truncated, flipped, spliced), hostile query text,
// and the tolerant JSON files (config, frecency). The properties are the contract's: a bad
// snapshot is refused with a reason and never trusted or fatal; a malformed config or frecency
// file yields defaults plus a reported problem and is left as it was; every query answers, in
// bounded time, with titleMatches inside the title. Never a crash, never a hang: each case
// asserts its own time bound (debug build), and the CI job's timeout is the backstop.
// The app's two tolerant files (history, state) are fuzzed in the app package's RobustnessTests.
// A failure names its seed; `SEEK_PROPERTY_SEED=<n>` re-runs only that seed.
// Reproduce: swift test --package-path core --filter RobustnessTests. 2026-12-14.

import XCTest
import SeekCore
import SeekTestSupport

final class RobustnessTests: XCTestCase {
    static let seeds = propertySeeds([11, 12, 13])

    /// Flips, truncations and splices of a valid snapshot either load as exactly the written
    /// corpus or are refused with a reason; neither path crashes, and a loaded one searches.
    func testMutatedSnapshotsAreRefusedOrExact() throws {
        let t = try TempTree()
        var b = CorpusBuilder()
        SyntheticTree.build(into: &b, entries: 2000, seed: 7)
        let c = b.freeze()
        let url = URL(fileURLWithPath: t.seekHome).appendingPathComponent("fuzz.snapshot")
        let meta = SnapshotMeta(scope: Scope(roots: ["/tmp/x"]), lastFullScan: referenceNow, eventId: 1, volumeUUID: nil, unreadable: [])
        try Snapshot.write(c, meta: meta, to: url)
        let original = try Data(contentsOf: url)
        var refused = 0
        for seed in Self.seeds {
            var r = SeededRandom(seed: seed)
            for round in 0..<60 {
                var bytes = [UInt8](original)
                switch round % 3 {
                case 0:
                    bytes = Array(bytes.prefix(r.int(bytes.count)))
                case 1:
                    for _ in 0..<(1 + r.int(8)) { bytes[r.int(bytes.count)] ^= UInt8(1 + r.int(255)) }
                default:
                    let len = 1 + r.int(512)
                    let from = r.int(bytes.count - len), to = r.int(bytes.count - len)
                    bytes.replaceSubrange(to..<(to + len), with: bytes[from..<(from + len)])
                }
                try Data(bytes).write(to: url)
                let t0 = Date()
                switch Snapshot.load(url) {
                case .failure(let e):
                    refused += 1
                    XCTAssertFalse(e.reason.isEmpty, seedNote(seed, "RobustnessTests/testMutatedSnapshotsAreRefusedOrExact"))
                case .success(let loaded):
                    XCTAssertEqual(loaded.corpus.raw, c.raw, "a changed snapshot loaded — " + seedNote(seed, "RobustnessTests"))
                    XCTAssertEqual(loaded.corpus.records, c.records)
                    _ = Generation(segments: [Segment(corpus: loaded.corpus)]).search(SearchQuery(text: "reef"))
                }
                XCTAssertLessThan(Date().timeIntervalSince(t0), 2, "load is bounded — " + seedNote(seed, "RobustnessTests"))
            }
        }
        XCTAssertGreaterThan(refused, 100, "has mutations to check")
    }

    /// Very long text, separators only, combining marks only, replacement characters from
    /// invalid UTF-8, thousands of tokens: every one answers, inside the title, in bounded time.
    func testHostileQueriesAnswerInBoundedTime() {
        var b = CorpusBuilder()
        SyntheticTree.build(into: &b, entries: 5000, seed: 3)
        let g = Generation(segments: [Segment(corpus: b.freeze())])
        for seed in Self.seeds {
            var r = SeededRandom(seed: seed)
            var queries = [
                String(repeating: "reef", count: 2500),
                String(repeating: "/_-. ([", count: 300),
                String(repeating: "\u{0301}\u{0308}", count: 500),
                (0..<5000).map { _ in r.pick(["a", "re", "kelp", "x", "2018", "\u{0301}"]) }.joined(separator: " "),
                "   \t\n  ",
            ]
            for _ in 0..<20 {
                let raw = (0..<(1 + r.int(64))).map { _ in UInt8(r.int(256)) }
                queries.append(String(decoding: raw, as: UTF8.self))  // invalid UTF-8 arrives as U+FFFD
            }
            for q in queries {
                let t0 = Date()
                let resp = g.search(SearchQuery(text: q, limit: 50))
                let elapsed = Date().timeIntervalSince(t0)
                let note = "query of \(q.unicodeScalars.count) scalars — " + seedNote(seed, "RobustnessTests/testHostileQueriesAnswerInBoundedTime")
                XCTAssertNotNil(resp, note)
                XCTAssertLessThan(elapsed, 5, note)
                for h in resp?.hits ?? [] {
                    XCTAssertTrue(h.titleMatches.allSatisfy { $0 >= 0 && $0 < h.title.utf16.count }, note)
                }
            }
        }
    }

    /// §7.3: any bytes as config.json give a config, and anything that is not a valid object of
    /// valid keys carries a problem. Mutations of a valid file and raw random bytes.
    func testConfigNeverCrashesAndReportsProblems() {
        let valid = #"{"hotkey": "option+space", "roots": ["~/Research"], "exclude": ["node_modules"], "maxResults": 50, "theme": "system", "terminal": ["/usr/bin/open", "{dir}"]}"#
        XCTAssertNil(Config.parse(Data(valid.utf8), home: "/Users/user").problem, "the unmutated file is valid")
        for seed in Self.seeds {
            var r = SeededRandom(seed: seed)
            for _ in 0..<200 {
                let data = Self.mutate(Array(valid.utf8), &r)
                let c = Config.parse(Data(data), home: "/Users/user")
                let isObject = (try? JSONSerialization.jsonObject(with: Data(data))) is [String: Any]
                if !isObject {
                    XCTAssertNotNil(c.problem, "\(String(decoding: data, as: UTF8.self)) — " + seedNote(seed, "RobustnessTests"))
                    XCTAssertEqual(c.maxResults, Config.defaultMaxResults)
                }
                XCTAssertTrue((1...1000).contains(c.maxResults))
            }
        }
    }

    /// §7.2: a malformed frecency file loads as empty plus a problem and is never rewritten.
    func testFrecencyNeverCrashesAndLeavesTheFile() throws {
        let t = try TempTree()
        let url = URL(fileURLWithPath: t.seekHome).appendingPathComponent("frecency.json")
        let valid = #"{"/Applications/Safari.app": {"count": 3, "lastUsed": 1800000000, "queries": {"sa": 2}}}"#
        for seed in Self.seeds {
            var r = SeededRandom(seed: seed)
            for _ in 0..<200 {
                let data = Data(Self.mutate(Array(valid.utf8), &r))
                try data.write(to: url)
                let f = Frecency.load(url, exists: { _ in true })
                if (try? JSONDecoder().decode([String: Frecency.Entry].self, from: data)) == nil {
                    XCTAssertNotNil(f.problem, seedNote(seed, "RobustnessTests/testFrecencyNeverCrashesAndLeavesTheFile"))
                    XCTAssertTrue(f.entries.isEmpty)
                }
                XCTAssertEqual(try Data(contentsOf: url), data, "left as it was")
            }
        }
    }

    /// One to four byte-level edits: flip, delete, insert, truncate — or, rarely, random bytes.
    static func mutate(_ input: [UInt8], _ r: inout SeededRandom) -> [UInt8] {
        if r.chance(10) { return (0..<r.int(80)).map { _ in UInt8(r.int(256)) } }
        var b = input
        for _ in 0..<(1 + r.int(4)) where !b.isEmpty {
            let i = r.int(b.count)
            switch r.int(4) {
            case 0: b[i] = UInt8(r.int(256))
            case 1: b.remove(at: i)
            case 2: b.insert(r.pick(Array("{}[]\",:0\\".utf8)), at: i)
            default: b = Array(b.prefix(i))
            }
        }
        return b
    }
}
