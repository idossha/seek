// Pins the M5 review findings (docs/ROADMAP.md "M5 — Review findings"), one test
// per finding, each written red against the code at `de34165` before its fix:
// a denied root is reported, not dropped (§6.7); a normalisation-only rename
// leaves no phantom (§6.6); walk errors other than EACCES/EPERM are reported and
// paths past 1,024 bytes are indexed (§6.7); a root of `/` joins paths without
// `//` (§6.1); names that fold to nothing are indexed (§3); an entry whose type
// is missing is typed by `lstat` (§6.2); `titleMatches` offsets stay inside the
// title for invalid UTF-8 (§4); a batch of created directories is linear (§10 #5);
// a rebuild keeps answering and never blocks an activation (§4, §8.6).
// Fixtures are temp trees the tests write; every expected value is the tree's own
// contents or a property of Swift's `String(decoding:)`, not a previous run.
// Reproduce: swift test --package-path core --filter ReviewFindingsTests.
// The reviewer's original probes are not in the repository. 2026-12-13.

import Foundation
import XCTest
@testable import SeekCore
import SeekTestSupport

final class ReviewFindingsTests: XCTestCase {
    func walked(_ scope: Scope) -> IndexStore {
        let s = IndexStore(scope: scope, snapshotURL: nil)
        s.start(watch: false)
        XCTAssertTrue(s.waitUntilCaughtUp(timeout: 60))
        return s
    }

    // MARK: 1 — §6.7, §6.1

    func testDeniedRootIsReportedAndIndexedOnceReadable() throws {
        let t = try TempTree()
        defer { withExtendedLifetime(t) {} }
        t.file("a/x.txt")
        t.file("locked/secret.txt")
        XCTAssertEqual(chmod(t.path("locked"), 0o000), 0)
        defer { chmod(t.path("locked"), 0o755) }
        let s = walked(Scope(roots: [t.path("a"), t.path("locked"), t.path("absent")]))
        XCTAssertEqual(s.scope.roots, [t.path("a"), t.path("locked")], "denied stays in scope; only a missing root is dropped")
        XCTAssertEqual(s.status().unreadable, [t.path("locked")])
        XCTAssertTrue(Set(s.generation.allPaths()).contains(t.path("locked")), "the denied root is itself an entry")
        XCTAssertEqual(chmod(t.path("locked"), 0o755), 0)
        s.rebuild()
        XCTAssertTrue(s.waitUntilCaughtUp(timeout: 60))
        XCTAssertNotNil(within(10) { Set(s.generation.allPaths()).contains(t.path("locked/secret.txt")) },
                        "indexed after access returns")
        XCTAssertEqual(s.status().unreadable, [])
    }

    // MARK: 2 — §6.6

    /// `café.txt` NFC → (temp name) → NFD, events applied; one entry, under the
    /// stored spelling; then unlinked, and nothing is left.
    func testNormalizationOnlyRenameLeavesNoPhantom() throws {
        let t = try TempTree()
        defer { withExtendedLifetime(t) {} }
        let nfc = t.path("caf\u{00E9}.txt")
        let nfd = t.path("cafe\u{0301}.txt")
        close(open(nfc, O_CREAT | O_WRONLY, 0o644))
        let s = walked(t.scope)
        let tmp = t.path("tmpname")
        XCTAssertEqual(rename(nfc, tmp), 0)
        XCTAssertEqual(rename(tmp, nfd), 0)
        let stored = try FileManager.default.contentsOfDirectory(atPath: t.root).map { Array($0.utf8) }
        XCTAssertEqual(stored, [Array("cafe\u{0301}.txt".utf8)], "the volume stores the NFD spelling")
        let fl = UInt32(kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemIsFile)
        s.applySync([Watcher.Event(path: nfc, flags: fl, id: 1), Watcher.Event(path: tmp, flags: fl, id: 2),
                     Watcher.Event(path: nfd, flags: fl, id: 3)])
        let caf = { s.generation.allPaths().filter { $0.hasPrefix(t.root + "/caf") }.map { Array($0.utf8) } }
        XCTAssertEqual(caf(), [Array(nfd.utf8)], "one entry, spelled as stored")
        XCTAssertEqual(s.search(SearchQuery(text: "cafe"))?.hits.count, 1, "one file, one hit")
        XCTAssertEqual(unlink(nfd), 0)
        s.applySync([Watcher.Event(path: nfd, flags: UInt32(kFSEventStreamEventFlagItemRemoved), id: 4)])
        XCTAssertEqual(caf(), [], "nothing survives the deletion")
    }

    // MARK: 3 — §6.7

    /// A chain of directories past MAXPATHLEN (1,024 bytes), a file in each: all
    /// indexed by the walk, nothing reported, and events on the deepest file and
    /// directory keep them (an absolute-path syscall there fails ENAMETOOLONG).
    func testPathsPastMaxPathLenAreIndexedAndKeptByEvents() throws {
        let t = try TempTree()
        defer { withExtendedLifetime(t) {} }
        let comp = String(repeating: "d", count: 50)
        var made: [String] = []
        var cur = t.root
        let cwd = open(".", O_RDONLY)
        XCTAssertEqual(chdir(t.root), 0)
        while cur.utf8.count < 1150 {
            XCTAssertEqual(mkdir(comp, 0o755), 0)
            XCTAssertEqual(chdir(comp), 0)
            cur += "/" + comp
            made.append(cur)
            close(open("f.txt", O_CREAT | O_WRONLY, 0o644))
        }
        fchdir(cwd)
        close(cwd)
        XCTAssertGreaterThan(made.filter { $0.utf8.count >= Int(MAXPATHLEN) }.count, 1, "has long paths to check")
        let s = walked(t.scope)
        let all = Set(s.generation.allPaths())
        for d in made {
            XCTAssertTrue(all.contains(d), "dir of \(d.utf8.count) bytes")
            XCTAssertTrue(all.contains(d + "/f.txt"), "file of \(d.utf8.count + 6) bytes")
        }
        XCTAssertEqual(s.status().unreadable, [])
        let deepest = made.last!
        s.applySync([Watcher.Event(path: deepest + "/f.txt", flags: UInt32(kFSEventStreamEventFlagItemModified), id: 1),
                     Watcher.Event(path: deepest, flags: UInt32(kFSEventStreamEventFlagItemModified), id: 2)])
        let after = Set(s.generation.allPaths())
        XCTAssertTrue(after.contains(deepest), "an event does not delete a long directory")
        XCTAssertTrue(after.contains(deepest + "/f.txt"), "an event does not delete a long file")
        // Deleted for real (through relative paths), the event removes it.
        let back = open(".", O_RDONLY)
        XCTAssertEqual(chdir(t.root), 0)
        for _ in made { XCTAssertEqual(chdir(comp), 0) }
        XCTAssertEqual(unlink("f.txt"), 0)
        fchdir(back)
        close(back)
        s.applySync([Watcher.Event(path: deepest + "/f.txt", flags: UInt32(kFSEventStreamEventFlagItemRemoved), id: 3)])
        XCTAssertFalse(Set(s.generation.allPaths()).contains(deepest + "/f.txt"), "a long path that is gone is removed")
    }

    /// Any errno other than ENOENT/ENOTDIR/ELOOP is reported, not swallowed: with the
    /// descriptor table full, `open` fails EMFILE and the directory is unreadable.
    func testOpenFailureOtherThanDenialIsReported() throws {
        let t = try TempTree()
        defer { withExtendedLifetime(t) {} }
        t.file("sub/x.txt")
        var fds: [Int32] = []
        while true {
            let fd = open("/dev/null", O_RDONLY)
            if fd < 0 { break }
            fds.append(fd)
        }
        let r = Walker.walk([.init(path: t.root, isRoot: true)], scope: t.scope, threads: 1)
        for fd in fds { close(fd) }
        XCTAssertGreaterThan(fds.count, 0)
        XCTAssertEqual(r.unreadable, [t.root], "EMFILE is reported")
    }

    // MARK: 4 — §10 #5

    /// 4,000 new sibling directories with 4 files each, as one FSEvents batch (a
    /// `git clone` or an unzip): every entry searchable when the batch is applied,
    /// and in bounded time. The §10 #5 figure (≤ 2 s) is measured in release
    /// (`swift test -c release -Xswiftc -enable-testing --filter …`, docs/BENCHMARKS.md);
    /// this debug-build bound is generous and only catches a return of the
    /// superlinear cost (release: 5.24 s before the fix, 0.45 s after).
    func testBatchOfCreatedDirectoriesIsLinear() throws {
        let t = try TempTree()
        defer { withExtendedLifetime(t) {} }
        t.file("seed.txt")
        let s = walked(t.scope)
        let n = 4000
        var events: [Watcher.Event] = []
        let dirFlag = UInt32(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemIsDir)
        let fileFlag = UInt32(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemIsFile)
        for i in 0..<n {
            XCTAssertEqual(mkdir(t.path("d\(i)"), 0o755), 0)
            events.append(Watcher.Event(path: t.path("d\(i)"), flags: dirFlag, id: 0))
            for k in 0..<4 {
                close(open(t.path("d\(i)/f\(k)"), O_CREAT | O_WRONLY, 0o644))
                events.append(Watcher.Event(path: t.path("d\(i)/f\(k)"), flags: fileFlag, id: 0))
            }
        }
        let t0 = Date()
        s.applySync(events)
        let dt = Date().timeIntervalSince(t0)
        print(String(format: "batch of %d new directories (+%d files) applied in %.3f s", n, 4 * n, dt))
        XCTAssertEqual(s.generation.count, 2 + 5 * n, "root, seed, every directory and file")
        XCTAssertEqual(s.search(SearchQuery(text: "d3999"))?.hits.first?.path, t.path("d3999"))
        XCTAssertLessThan(dt, 20, "generous debug-build bound (over 180 s before the fix)")
    }

    // MARK: 1 (follow-on) and 6 — §4, §6.8, §8.6

    func engine(_ t: TempTree, roots: [String]) -> Engine {
        var cfg = Config()
        cfg.roots = roots
        let h = URL(fileURLWithPath: t.seekHome)
        return Engine(config: cfg, paths: Engine.Paths(config: h.appendingPathComponent("config.json"),
                                                       frecency: h.appendingPathComponent("frecency.json"),
                                                       snapshot: h.appendingPathComponent("index.snapshot")),
                      appDirectories: [])
    }

    func hits(_ e: Engine, _ q: String) -> [String] {
        e.search(SearchQuery(text: q), isCancelled: { false })?.hits.map(\.path) ?? []
    }

    /// A rebuild whose scope changed (a root appeared, or Full Disk Access arrived)
    /// keeps answering from the old index until the new one's walk is complete.
    func testRebuildKeepsAnsweringFromTheOldIndexUntilTheNewWalkIsDone() throws {
        let t = try TempTree()
        defer { withExtendedLifetime(t) {} }
        t.file("a/keepme.txt")
        let e = engine(t, roots: [t.path("a"), t.path("b")])
        e.start(watch: false)
        defer { e.stop() }
        XCTAssertTrue(e.waitForIndex(timeout: 30))
        XCTAssertEqual(hits(e, "keepme"), [t.path("a/keepme.txt")])
        t.file("b/newfile.txt")
        IndexStore.testWalkDelay = 1.5
        defer { IndexStore.testWalkDelay = 0 }
        e.rebuildIndex()
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(hits(e, "keepme"), [t.path("a/keepme.txt")], "answered from the old index during the walk")
        XCTAssertNotNil(within(15) { self.hits(e, "newfile") == [t.path("b/newfile.txt")] }, "the new index replaces it")
        XCTAssertEqual(hits(e, "keepme"), [t.path("a/keepme.txt")])
    }

    /// Enter records the activation synchronously (§8.6); a rebuild that waits for the
    /// old store's walk to stop must not hold the lock `recordActivation` takes.
    func testRecordActivationDoesNotWaitForARebuild() throws {
        let t = try TempTree()
        defer { withExtendedLifetime(t) {} }
        t.file("a/x.txt")
        IndexStore.testWalkDelay = 2
        defer { IndexStore.testWalkDelay = 0 }
        let e = engine(t, roots: [t.path("a"), t.path("b")])
        e.start(watch: false)  // the first walk is now running (slowly) on the store's queue
        defer { e.stop() }
        t.dir("b")
        e.rebuildIndex()
        Thread.sleep(forTimeInterval: 0.3)
        let t0 = Date()
        e.recordActivation(SearchHit(kind: .file, path: t.path("a/x.txt"), title: "x.txt"), query: "x")
        let dt = Date().timeIntervalSince(t0)
        XCTAssertLessThan(dt, 0.5, "recordActivation waited \(dt) s behind a rebuild")
    }

    // MARK: 5 — §6.1, §6.6

    /// A root of `/`: children are `/name`, not `//name`; every absolute path is
    /// governed by it and its name rules start at the first component; `/` itself is
    /// an entry. Checked on the functions, not by walking the real `/`.
    func testSlashRootJoinsAndGovernsWithoutDoubleSlash() {
        let sc = Scope(roots: ["/"])
        let rules = Scope.Rules(sc)
        XCTAssertEqual(sc.governingRoot("/tmp/x"), "/")
        XCTAssertEqual(sc.governingRoot("/"), "/")
        XCTAssertTrue(sc.nameRulesAdmit("/tmp/x", rules))
        XCTAssertFalse(sc.nameRulesAdmit("/node_modules/x", rules), "the first component is checked")
        XCTAssertFalse(sc.nameRulesAdmit("/a/node_modules/x", rules))
        XCTAssertEqual(Walker.childPrefix(Array("/".utf8)), Array("/".utf8))
        XCTAssertEqual(Walker.childPrefix(Array("/a".utf8)), Array("/a/".utf8))
        XCTAssertTrue(Scope.covers("/", "/Users/u"))
        XCTAssertTrue(Scope.covers("/a", "/a/b"))
        XCTAssertFalse(Scope.covers("/a", "/ab"))
        var b = CorpusBuilder()
        XCTAssertTrue(b.append(path: "/", kind: .directory, mtime: 0), "the root `/` is itself an entry")
    }

    /// `MustScanSubDirs` on `/` is above every root: it rescans.
    func testMustScanOnSlashRescans() throws {
        let t = try TempTree()
        defer { withExtendedLifetime(t) {} }
        t.file("a.txt")
        let s = walked(t.scope)
        XCTAssertEqual(s.fullWalkCount, 1)
        s.applySync([Watcher.Event(path: "/", flags: Watcher.mustScan, id: 1)])
        XCTAssertEqual(s.fullWalkCount, 2)
    }

    // MARK: 7 — §3

    /// A name made only of combining marks folds to nothing; it is still an entry
    /// (its folded name falls back to the raw bytes, lowercased).
    func testNameThatFoldsToNothingIsIndexed() throws {
        let t = try TempTree()
        defer { withExtendedLifetime(t) {} }
        let names = ["\u{0301}", "\u{0308}\u{0301}"]
        for n in names { t.file(n) }
        XCTAssertEqual(names.map { Fold.fold($0) }, [[], []], "both fold to nothing")
        let onDisk = try FileManager.default.contentsOfDirectory(atPath: t.root)
        XCTAssertEqual(onDisk.count, 2)
        let all = Set(walked(t.scope).generation.allPaths().map { Array($0.utf8) })
        for n in onDisk { XCTAssertTrue(all.contains(Array(t.path(n).utf8)), "indexed: \(Array(n.unicodeScalars))") }
    }

    // MARK: 9 — §4

    /// `titleMatches` are UTF-16 offsets into `title`, which is `String(decoding:)` of
    /// the bytes: one U+FFFD per maximal invalid subsequence. For truncated,
    /// overlong, surrogate and out-of-range sequences the offsets of `z` and `q`
    /// must be where `String(decoding:)` puts them (non-APFS roots only: APFS
    /// refuses such names).
    func testTitleMatchesFollowStringDecodingForInvalidUTF8() {
        let invalid: [[UInt8]] = [[0xE2, 0x82], [0xF0, 0x9F, 0x98], [0xC0, 0x80], [0xE0, 0x80, 0x80], [0xED, 0xA0, 0x80],
                                  [0xF4, 0x90, 0x80, 0x80], [0x80], [0xFF], [0xE2, 0x82, 0xE2, 0x82], [0xC3]]
        for seq in invalid {
            let name = Array("a".utf8) + seq + Array("_zq".utf8)
            var b = CorpusBuilder()
            let path = Array("/t/".utf8) + name
            XCTAssertTrue(path.withUnsafeBufferPointer { b.append(pathBytes: $0, kind: .file, mtime: 0, titleBytes: nil) })
            let hit = Generation(segments: [Segment(corpus: b.freeze())]).search(SearchQuery(text: "zq"))?.hits.first
            let title = String(decoding: name, as: UTF8.self)
            XCTAssertEqual(hit?.title, title)
            let u = Array(title.utf16)
            let expected = [u.firstIndex(of: 0x7A)!, u.firstIndex(of: 0x71)!]
            XCTAssertEqual(hit?.titleMatches, expected, "bytes \(seq.map { String($0, radix: 16) })")
        }
    }

    // MARK: 8 — §6.2

    /// A `getattrlistbulk` entry with `ATTR_CMN_ERROR` set or no `OBJTYPE` is typed
    /// by `fstatat`, so a directory there is descended, not indexed as a file. The
    /// kernel cannot be made to return such an entry on demand, so the decision is
    /// tested with real children and the attributes as the kernel would leave them.
    func testEntryWithoutTypeIsTypedByLstat() throws {
        let t = try TempTree()
        defer { withExtendedLifetime(t) {} }
        t.file("sub/x.txt", mtime: 1_600_000_123)
        t.setMtime("sub", 1_600_000_456)
        let fd = open(t.root, O_RDONLY | O_DIRECTORY)
        defer { close(fd) }
        let dirDev = Walker.lstatAttrs(t.root)!.dev
        let noType = Walker.resolve(fd, name: Array("sub".utf8), type: nil, error: 0, mtime: 0, dev: dirDev)
        XCTAssertEqual(noType?.isDir, true, "no OBJTYPE: a directory is still a directory")
        XCTAssertEqual(noType?.mtime, 1_600_000_456)
        let errored = Walker.resolve(fd, name: Array("sub".utf8), type: 0, error: UInt32(EIO), mtime: 0, dev: dirDev)
        XCTAssertEqual(errored?.isDir, true, "ATTR_CMN_ERROR: attributes are re-read")
        let file = Walker.resolve(fd, name: Array("sub/x.txt".utf8), type: nil, error: 0, mtime: 0, dev: dirDev)
        XCTAssertEqual(file?.isDir, false)
        XCTAssertEqual(file?.mtime, 1_600_000_123)
        let fine = Walker.resolve(fd, name: Array("sub".utf8), type: VDIR.rawValue, error: 0, mtime: 7, dev: dirDev)
        XCTAssertEqual(fine?.mtime, 7, "a complete entry costs no syscall")
        XCTAssertNil(Walker.resolve(fd, name: Array("gone".utf8), type: nil, error: 0, mtime: 0, dev: dirDev),
                     "vanished: nothing to index")
    }
}
