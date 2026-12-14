// Pins incremental correctness (docs/ARCHITECTURE.md §6.4, §6.6): after any
// sequence of changes the index answers every query exactly as a fresh full walk
// of the same tree does — same hits in the same §5.7 order, same scores, same
// titleMatches, same totalMatched. The reference is never the code under test's
// own bookkeeping: it is a new walk of the tree on disk (or, for the segment
// test, one corpus built from the same entries in another order).
// Events are simulated here as FSEvents would report them — file-level paths,
// coalesced, shuffled and duplicated — so this runs hundreds of operations in
// seconds; `WatcherTests` repeats a smaller run through the real FSEvents stream.
// Reproduce: swift test --package-path core --filter IndexEquivalenceTests. 2026-12-13.

import CoreServices
import XCTest
@testable import SeekCore
import SeekTestSupport

final class IndexEquivalenceTests: XCTestCase {
    // MARK: segments search as one corpus

    /// The §5.3 typo trigger and §5.4 dropped tier are decided per search, not per
    /// segment: a base and a delta searched separately must give one corpus's answer.
    func testSegmentsSearchAsOneCorpus() {
        var b = CorpusBuilder()
        SyntheticTree.build(into: &b, entries: 30_000, seed: 99)
        let src = b.freeze()
        var entries: [(path: String, kind: ItemKind, mtime: Int64, title: String?)] = (0..<src.count).map { i in
            let r = src.records[i]
            return (src.path(i), src.kind(i), r.mtime, r.titleStart == r.pathLength ? src.title(i) : nil)
        }
        var rng = SeededRandom(seed: 5)
        for i in stride(from: entries.count - 1, to: 0, by: -1) { entries.swapAt(i, rng.int(i + 1)) }

        // Reference: one corpus of every entry.
        var one = CorpusBuilder()
        for e in entries { one.append(path: e.path, kind: e.kind, mtime: e.mtime, title: e.title) }
        let reference = Generation(segments: [Segment(corpus: one.freeze())])

        // Three segments; the first two also hold dead decoys that live elsewhere
        // with a different mtime (a replaced entry), excluded by `live`.
        var parts = [CorpusBuilder(), CorpusBuilder(), CorpusBuilder()]
        var live: [[Int32]] = [[], [], []]
        for e in entries {
            let p = rng.int(100) < 85 ? 0 : (rng.int(2) + 1)
            if p < 2 && rng.chance(3) {
                parts[p].append(path: e.path, kind: e.kind, mtime: e.mtime + 12_345, title: e.title)
            }
            live[p].append(Int32(parts[p].count))
            parts[p].append(path: e.path, kind: e.kind, mtime: e.mtime, title: e.title)
        }
        let segmented = Generation(segments: (0..<3).map { Segment(corpus: parts[$0].freeze(), live: live[$0]) })
        let queries = ["s", "a", "sa", "vs", "saf", "vsc", "pdf", "ice", "hual", "conf", "poly", "hualing", "grosmark",
                       "seabrds", "turbidity", "grossmark 2019", "hualing et al 2021", "sediment transprt",
                       "reference lib", "lua telescope", "qxjvkwzqxjvkwz", "settings json zed", "deep ocean cores",
                       "remote sensing", "tarvin", "corstan", "dorrfeld", "readme", "main"]
        assertSameAnswers(segmented, reference, queries, "3 segments vs one corpus")
    }

    // MARK: random filesystem operations

    static let words = ["Tavrin_2018_Precise", "Do\u{0308}rrfeld", "Dorrfeld_notes", "report", "Report-final", "alpha",
                        "beta-gamma", "notes", "Corsten_2019", "data", "main", "README", "sediment", "Seabirds",
                        "salinity", "grossmark", "lidar", "x", "caf\u{00E9}"]
    static let exts = ["", ".txt", ".pdf", ".swift", ".md"]
    static let queries = ["tavrin", "2018", "dorrfeld", "rep", "re", "r", "notes", "corstan", "alpah", "report zzzz",
                          "alpha beta", "main", "md", "zzzzqqqq", "data 7", "seabrds", "sediment transprt",
                          "grossmark 2019", "x", "app", "node", "modules", "sali", "lidar"]

    struct Ops {
        var rng: SeededRandom
        let t: TempTree
        var events: [Watcher.Event] = []

        mutating func name() -> String {
            rng.pick(IndexEquivalenceTests.words) + (rng.chance(50) ? "_\(rng.int(10))" : "") + rng.pick(IndexEquivalenceTests.exts)
        }

        /// Every file and directory under the tree (relative), walked independently of Seek.
        func listing() -> (dirs: [String], files: [String]) {
            var dirs = [""]
            var files: [String] = []
            let e = FileManager.default.enumerator(atPath: t.root)
            while let p = e?.nextObject() as? String {
                var isDir: ObjCBool = false
                let full = t.path(p)
                if (try? FileManager.default.destinationOfSymbolicLink(atPath: full)) != nil { files.append(p); continue }
                FileManager.default.fileExists(atPath: full, isDirectory: &isDir)
                if isDir.boolValue {
                    dirs.append(p)
                    if p.hasSuffix("node_modules") || p.hasSuffix(".app") { e?.skipDescendants() }
                } else {
                    files.append(p)
                }
            }
            return (dirs, files)
        }

        mutating func report(_ rel: String, _ flags: Int) {
            events.append(Watcher.Event(path: t.path(rel), flags: UInt32(flags), id: 0))
        }

        mutating func join(_ dir: String, _ n: String) -> String { dir.isEmpty ? n : dir + "/" + n }

        /// One random operation, applied to disk and reported as FSEvents would.
        mutating func step() {
            let (dirs, files) = listing()
            let created = kFSEventStreamEventFlagItemCreated
            let removed = kFSEventStreamEventFlagItemRemoved
            let renamed = kFSEventStreamEventFlagItemRenamed
            let modified = kFSEventStreamEventFlagItemModified
            let isDir = kFSEventStreamEventFlagItemIsDir
            let fm = FileManager.default
            switch rng.int(16) {
            case 0, 1, 13, 14:  // create a file
                let p = join(rng.pick(dirs), name())
                guard !fm.fileExists(atPath: t.path(p)) else { return }
                t.file(p, mtime: 1_600_000_000 + rng.int(1000))
                report(p, created)
            case 2:  // create a directory, sometimes with a file
                let d = join(rng.pick(dirs), rng.pick(IndexEquivalenceTests.words) + "_dir\(rng.int(5))")
                guard !fm.fileExists(atPath: t.path(d)) else { return }
                t.dir(d)
                report(d, created | isDir)
                if rng.chance(60) {
                    let f = join(d, name())
                    t.file(f)
                    report(f, created)
                }
            case 3:  // delete a file
                guard let f = files.isEmpty ? nil : rng.pick(files) else { return }
                try? fm.removeItem(atPath: t.path(f))
                report(f, removed)
            case 4:  // delete a directory subtree (FSEvents reports the children too, sometimes)
                guard dirs.count > 1, rng.chance(12) else { return }
                let d = rng.pick(Array(dirs.dropFirst()))
                if rng.chance(50) { for f in files where f.hasPrefix(d + "/") { report(f, removed) } }
                try? fm.removeItem(atPath: t.path(d))
                report(d, removed | isDir)
            case 5, 6:  // rename or move a file
                guard let f = files.isEmpty ? nil : rng.pick(files) else { return }
                let to = join(rng.pick(dirs), name())
                guard !fm.fileExists(atPath: t.path(to)) else { return }
                guard (try? fm.moveItem(atPath: t.path(f), toPath: t.path(to))) != nil else { return }
                report(f, renamed)
                report(to, renamed)
            case 7:  // move a directory subtree (not into itself)
                guard dirs.count > 1 else { return }
                let d = rng.pick(Array(dirs.dropFirst()))
                let dest = rng.pick(dirs)
                guard dest != d, !dest.hasPrefix(d + "/") else { return }
                let to = join(dest, rng.pick(IndexEquivalenceTests.words) + "_moved\(rng.int(9))")
                guard !fm.fileExists(atPath: t.path(to)) else { return }
                guard (try? fm.moveItem(atPath: t.path(d), toPath: t.path(to))) != nil else { return }
                report(d, renamed | isDir)
                report(to, renamed | isDir)
            case 8:  // case-only rename (the volume is case-insensitive)
                let pool = rng.chance(50) ? files : Array(dirs.dropFirst())
                guard let p = pool.isEmpty ? nil : rng.pick(pool) else { return }
                let n = (p as NSString).lastPathComponent
                let flipped = String(n.map { $0.isUppercase ? Character($0.lowercased()) : Character($0.uppercased()) })
                guard flipped != n else { return }
                let to = join((p as NSString).deletingLastPathComponent, flipped)
                guard rename(t.path(p), t.path(to)) == 0 else { return }
                report(p, renamed)
                report(to, renamed)
            case 15:  // normalisation-only rename (NFC <-> NFD), of a file or a directory, via a temp name
                let pool = rng.chance(50) ? files : Array(dirs.dropFirst())
                guard let p = pool.isEmpty ? nil : rng.pick(pool) else { return }
                let n = (p as NSString).lastPathComponent
                let nfc = n.precomposedStringWithCanonicalMapping, nfd = n.decomposedStringWithCanonicalMapping
                let flipped = n.utf8.elementsEqual(nfc.utf8) ? nfd : nfc
                guard !flipped.utf8.elementsEqual(n.utf8) else { return }
                let parent = (p as NSString).deletingLastPathComponent
                let tmp = join(parent, "tmp_flip")
                let to = join(parent, flipped)
                guard rename(t.path(p), t.path(tmp)) == 0 else { return }
                guard rename(t.path(tmp), t.path(to)) == 0 else { return }
                report(p, renamed)
                report(tmp, renamed)
                report(to, renamed)
            case 9:  // modify (mtime)
                guard let f = files.isEmpty ? nil : rng.pick(files) else { return }
                t.setMtime(f, 1_600_000_000 + rng.int(1000))
                report(f, modified)
            case 10:  // an excluded directory or a bundle, with contents
                let d = join(rng.pick(dirs), rng.chance(50) ? "node_modules" : "Tool\(rng.int(5)).app")
                guard !fm.fileExists(atPath: t.path(d)) else { return }
                t.file(d + "/inner/x.js")
                report(d, created | isDir)
                report(d + "/inner", created | isDir)
                report(d + "/inner/x.js", created)
            case 11:  // a symbolic link
                let p = join(rng.pick(dirs), "link_" + name())
                guard !fm.fileExists(atPath: t.path(p)) else { return }
                try? fm.createSymbolicLink(atPath: t.path(p), withDestinationPath: rng.chance(50) ? ".." : "missing")
                report(p, created)
            case 12:  // created and deleted before the batch is applied: an event for a path that is gone
                let p = join(rng.pick(dirs), name())
                guard !fm.fileExists(atPath: t.path(p)) else { return }
                t.file(p)
                try? fm.removeItem(atPath: t.path(p))
                report(p, created | removed)
            default: return
            }
        }
    }

    /// Property (seeded; a failure names its seed and the command that re-runs it).
    func testIncrementalEqualsFreshWalk() throws {
        for seed in propertySeeds([2026_12_13, 1]) { try runProperty(seed: seed, defaultScope: false) }
    }

    /// The contract's default scope on a temp home: `~/Library` excluded except
    /// the two cloud roots nested inside it, so operations land in excluded
    /// directories, in nested roots and across them.
    func testIncrementalEqualsFreshWalkUnderDefaultScope() throws {
        for seed in propertySeeds([2]) { try runProperty(seed: seed, defaultScope: true) }
    }

    func runProperty(seed: UInt64, defaultScope: Bool, rounds: Int = 50) throws {
        let t = try TempTree()
        defer { withExtendedLifetime(t) {} }
        if defaultScope {
            t.file("Library/Caches/c.db")
            t.file("Library/CloudStorage/Drive/report.pdf")
            t.file("Library/Mobile Documents/com~apple~CloudDocs/notes.txt")
        }
        let scope = defaultScope ? Scope.defaults(home: t.root) : t.scope
        var ops = Ops(rng: SeededRandom(seed: seed), t: t)
        for _ in 0..<150 { ops.step() }
        ops.events.removeAll()
        // Old directory mtimes, so a missed parent-directory update is visible.
        for d in ops.listing().dirs { t.setMtime(d, 1_500_000_000) }
        let store = IndexStore(scope: scope, snapshotURL: nil)
        store.start(watch: false)
        XCTAssertTrue(store.waitUntilCaughtUp(timeout: 30))
        var applied = 0
        for round in 0..<rounds {
            for _ in 0..<(1 + ops.rng.int(10)) { ops.step() }
            var batch = ops.events
            ops.events.removeAll()
            // FSEvents coalesces and reorders: shuffle, and repeat some events.
            for i in stride(from: batch.count - 1, to: 0, by: -1) { batch.swapAt(i, ops.rng.int(i + 1)) }
            if !batch.isEmpty && ops.rng.chance(40) { batch.append(batch[ops.rng.int(batch.count)]) }
            applied += batch.count
            store.applySync(batch)
            if ops.rng.chance(15) { store.compactSync() }
            let fresh = freshGeneration(scope)
            var qs = IndexEquivalenceTests.queries
            for _ in 0..<6 { qs.append(String(ops.name().prefix(1 + ops.rng.int(8)))) }
            assertSameAnswers(store.generation, fresh, qs, "round \(round), " + seedNote(seed, "IndexEquivalenceTests"))
            if testRun?.failureCount ?? 0 > 0 { break }
        }
        XCTAssertGreaterThan(applied, 100, "has events to check")
        XCTAssertGreaterThan(store.generation.count, 40, "has entries to check")
        XCTAssertEqual(store.fullWalkCount, 1, "no change needed a full rewalk")
    }

    /// Two segments' merge must keep the §5.7 order when ranks tie.
    func testTiesBreakAcrossSegmentsByMtimeThenLengthThenBytes() {
        var a = CorpusBuilder()
        var b = CorpusBuilder()
        a.append(path: "/r/report-b.txt", kind: .file, mtime: 5)
        b.append(path: "/r/report-a.txt", kind: .file, mtime: 5)
        a.append(path: "/r/report-c.txt", kind: .file, mtime: 9)
        b.append(path: "/r/report-dd.txt", kind: .file, mtime: 5)
        let g = Generation(segments: [Segment(corpus: a.freeze()), Segment(corpus: b.freeze())])
        XCTAssertEqual(paths(g, "report"), ["/r/report-c.txt", "/r/report-a.txt", "/r/report-b.txt", "/r/report-dd.txt"])
    }
}
