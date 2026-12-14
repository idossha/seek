// Pins the snapshot (docs/ARCHITECTURE.md §6.5): a round trip returns the same
// buffers; every truncation and every flipped byte, in each region, loads as
// "no corpus" with a reason and without a crash; a file whose checksum is right
// but whose records point outside their buffers is refused before the matcher
// sees it. Region boundaries are computed here from the sizes of the arrays the
// test wrote, not read back from the writer. Reproduce:
// swift test --package-path core --filter SnapshotTests. 2026-12-13.

import XCTest
@testable import SeekCore
import SeekTestSupport

final class SnapshotTests: XCTestCase {
    func sample() -> Corpus {
        var b = CorpusBuilder()
        SyntheticTree.build(into: &b, entries: 3000, seed: 7)
        return b.freeze()
    }

    func meta() -> SnapshotMeta {
        SnapshotMeta(scope: Scope(roots: ["/tmp/x"]), lastFullScan: Date(timeIntervalSince1970: 1_700_000_000),
                     eventId: 42, volumeUUID: "U", unreadable: ["/tmp/x/locked"])
    }

    func testRoundTrip() throws {
        let t = try TempTree()
        defer { withExtendedLifetime(t) {} }
        let url = SeekPaths.snapshot()
        XCTAssertTrue(url.path.hasPrefix(t.seekHome), "SEEK_HOME decides the snapshot location (§3)")
        let c = sample()
        try Snapshot.write(c, meta: meta(), to: url)
        let loaded = try Snapshot.load(url).get()
        XCTAssertEqual(loaded.meta, meta())
        XCTAssertEqual(loaded.corpus.raw, c.raw)
        XCTAssertEqual(loaded.corpus.folded, c.folded)
        XCTAssertEqual(loaded.corpus.records, c.records)
        XCTAssertEqual(loaded.corpus.parents, c.parents)
        XCTAssertEqual(Generation(segments: [Segment(corpus: loaded.corpus)]).search(SearchQuery(text: "saf"))?.hits,
                       c.search(SearchQuery(text: "saf"))?.hits)
    }

    func testSnapshotCorruption() throws {
        let t = try TempTree()
        defer { withExtendedLifetime(t) {} }
        let url = SeekPaths.snapshot()
        let c = sample()
        try Snapshot.write(c, meta: meta(), to: url)
        let good = try Data(contentsOf: url)
        let metaLen = try JSONEncoder().encode(meta()).count
        // Regions, from the sizes this test knows.
        var regions: [(String, Int, Int)] = []
        var o = 0
        for (name, len) in [("header", 96), ("meta", metaLen), ("raw", c.raw.count), ("folded", c.folded.count),
                            ("records", c.records.count * MemoryLayout<EntryRecord>.stride),
                            ("parents", c.parents.count * MemoryLayout<ParentRecord>.stride)] {
            regions.append((name, o, len))
            o += len
        }
        XCTAssertEqual(o, good.count, "regions cover the file")

        func expectRefused(_ bytes: Data, _ what: String) {
            try? bytes.write(to: url)
            switch Snapshot.load(url) {
            case .success: XCTFail("\(what): loaded")
            case .failure(let e): XCTAssertFalse(e.reason.isEmpty, what)
            }
        }
        // Truncation at 20 offsets spread over the file, the first at 0.
        for k in 0..<20 {
            let cut = good.count * k / 20
            expectRefused(good.prefix(cut), "truncated to \(cut)")
        }
        expectRefused(good + Data([0]), "one byte appended")
        // One flipped byte at the start, middle and end of each region.
        for (name, start, len) in regions where len > 0 {
            for at in Set([start, start + len / 2, start + len - 1]) {
                var bad = good
                bad[at] ^= 0x40
                expectRefused(bad, "\(name) byte \(at) flipped")
            }
        }
        // A version this build does not read.
        var future = good
        future[8] = 2
        try future.write(to: url)
        guard case .failure(let e) = Snapshot.load(url) else { return XCTFail("version 2 loaded") }
        XCTAssertTrue(e.reason.contains("version"), e.reason)

        // Through the store: a corrupt snapshot gives a reason and a rebuild, never a crash.
        t.file("found-after-rebuild.txt")
        var bad = good
        bad[good.count / 2] ^= 1
        try bad.write(to: url)
        let s = IndexStore(scope: t.scope, snapshotURL: url)
        s.start(watch: false)
        XCTAssertTrue(s.waitUntilCaughtUp(timeout: 30))
        XCTAssertEqual(s.status().snapshotProblem, "checksum mismatch")
        XCTAssertEqual(paths(s.generation, "found after rebuild"), [t.path("found-after-rebuild.txt")])
    }

    func testValidChecksumButOutOfBoundsRecordIsRefused() throws {
        let t = try TempTree()
        defer { withExtendedLifetime(t) {} }
        let url = SeekPaths.snapshot()
        XCTAssertTrue(url.path.hasPrefix(t.seekHome))
        let c = sample()
        for (field, mutate) in [
            ("rawOffset", { (r: inout EntryRecord) in r.rawOffset = UInt32(c.raw.count) }),
            ("nameLength", { (r: inout EntryRecord) in r.nameLength = UInt16.max }),
            ("parent", { (r: inout EntryRecord) in r.parent = UInt32(c.parents.count) }),
            ("titleLength", { (r: inout EntryRecord) in r.titleStart = UInt16.max; r.titleLength = 1 }),
        ] as [(String, (inout EntryRecord) -> Void)] {
            var recs = c.records
            mutate(&recs[recs.count - 1])
            try Snapshot.write(Corpus(raw: c.raw, folded: c.folded, records: recs, parents: c.parents), meta: meta(), to: url)
            guard case .failure(let e) = Snapshot.load(url) else { XCTFail("\(field): loaded"); continue }
            XCTAssertTrue(e.reason.contains("outside"), "\(field): \(e.reason)")
        }
        var pars = c.parents
        pars[0].foldOffset = UInt32(c.folded.count)
        try Snapshot.write(Corpus(raw: c.raw, folded: c.folded, records: c.records, parents: pars), meta: meta(), to: url)
        guard case .failure(let e) = Snapshot.load(url) else { return XCTFail("parent: loaded") }
        XCTAssertTrue(e.reason.contains("outside"), e.reason)
    }

    func testMissingSnapshotIsReported() throws {
        let t = try TempTree()
        defer { withExtendedLifetime(t) {} }
        XCTAssertTrue(SeekPaths.snapshot().path.hasPrefix(t.seekHome))
        guard case .failure(let e) = Snapshot.load(SeekPaths.snapshot()) else { return XCTFail("loaded nothing") }
        XCTAssertEqual(e.reason, "no snapshot")
    }
}
