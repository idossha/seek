// Pins the live index through the real FSEvents stream (docs/ARCHITECTURE.md §6.6,
// §10 #5) on temp trees this file writes: each change must become searchable (or
// unsearchable) within 2 s, polled against a deadline, never a fixed sleep; a
// case-only rename leaves one entry with the new spelling; random changes end
// equal to a fresh walk; and a restart from the snapshot replays what changed
// while stopped without walking again. The printed "visible after" times are
// change-to-searchable measurements (debug build). Reproduce:
// swift test --package-path core --filter WatcherTests. 2026-12-13.

import os
import XCTest
@testable import SeekCore
import SeekTestSupport

final class WatcherTests: XCTestCase {
    func started(_ t: TempTree, snapshot: URL? = nil) -> IndexStore {
        let s = IndexStore(scope: t.scope, snapshotURL: snapshot)
        s.start(watch: true)
        XCTAssertTrue(s.waitUntilCaughtUp(timeout: 30))
        XCTAssertTrue(s.status().watching)
        return s
    }

    /// Asserts `condition` holds within §10 #5's 2 s and prints how long it took.
    func eventually(_ what: String, _ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
        if let dt = within(2.0, condition) {
            print(String(format: "change-to-searchable: %@ visible after %.0f ms", what, dt * 1000))
        } else {
            XCTFail("\(what): not reflected within 2 s (§10 #5)", file: file, line: line)
        }
    }

    func testWatcherReflectsChanges() throws {
        let t = try TempTree()
        defer { withExtendedLifetime(t) {} }
        t.file("Archive/old.txt")
        let s = started(t)
        defer { s.stop() }
        let fm = FileManager.default

        t.file("Zebrafinch_2024_Song-Learning.pdf")
        eventually("create") { paths(s.generation, "zebrafinch") == [t.path("Zebrafinch_2024_Song-Learning.pdf")] }

        try fm.moveItem(atPath: t.path("Zebrafinch_2024_Song-Learning.pdf"), toPath: t.path("Archive/Starling_2024_Song-Learning.pdf"))
        eventually("rename") {
            paths(s.generation, "zebrafinch").isEmpty && paths(s.generation, "starling") == [t.path("Archive/Starling_2024_Song-Learning.pdf")]
        }

        try fm.removeItem(atPath: t.path("Archive/Starling_2024_Song-Learning.pdf"))
        eventually("delete") { paths(s.generation, "starling").isEmpty }

        t.file("Project-Kestrel/src/kestrel_main.swift")
        t.file("Project-Kestrel/notes/kestrel_plan.md")
        // (A token of three or more characters also matches parent paths, §5.1,
        // so the checks use queries only one entry answers.)
        eventually("directory create") {
            paths(s.generation, "kestrel main") == [t.path("Project-Kestrel/src/kestrel_main.swift")]
                && paths(s.generation, "kestrel plan") == [t.path("Project-Kestrel/notes/kestrel_plan.md")]
        }

        try fm.moveItem(atPath: t.path("Project-Kestrel"), toPath: t.path("Archive/Project-Osprey"))
        eventually("directory move") {
            paths(s.generation, "kestrel main") == [t.path("Archive/Project-Osprey/src/kestrel_main.swift")]
                && paths(s.generation, "kestrel plan") == [t.path("Archive/Project-Osprey/notes/kestrel_plan.md")]
                && !s.generation.allPaths().contains(t.path("Project-Kestrel"))
        }

        try fm.removeItem(atPath: t.path("Archive/Project-Osprey"))
        eventually("directory delete") { paths(s.generation, "kestrel").isEmpty && paths(s.generation, "osprey").isEmpty }
        XCTAssertEqual(Set(s.generation.allPaths()), [t.path(""), t.path("Archive"), t.path("Archive/old.txt")])
        XCTAssertEqual(s.fullWalkCount, 1)
    }

    func testCaseOnlyRename() throws {
        let t = try TempTree()
        defer { withExtendedLifetime(t) {} }
        t.file("casefile_notes.txt")
        t.file("lowerdir/child_inside.txt")
        let s = started(t)
        defer { s.stop() }
        XCTAssertEqual(rename(t.path("casefile_notes.txt"), t.path("CaseFile_Notes.txt")), 0)
        XCTAssertEqual(rename(t.path("lowerdir"), t.path("LowerDir")), 0)
        eventually("case-only renames") {
            Set(s.generation.allPaths()) == [t.path(""), t.path("CaseFile_Notes.txt"), t.path("LowerDir"),
                                             t.path("LowerDir/child_inside.txt")]
        }
        assertSameAnswers(s.generation, freshGeneration(t.scope), ["casefile", "lowerdir", "child"], "after case renames")
    }

    /// The property of `IndexEquivalenceTests`, through the real stream: random
    /// operations, then (polled) the index equals a fresh walk.
    func testRealEventsEqualFreshWalk() throws {
        let t = try TempTree()
        defer { withExtendedLifetime(t) {} }
        var ops = IndexEquivalenceTests.Ops(rng: SeededRandom(seed: 77), t: t)
        for _ in 0..<40 { ops.step() }
        let s = started(t)
        defer { s.stop() }
        for round in 0..<6 {
            for _ in 0..<15 { ops.step() }
            let fresh = freshGeneration(t.scope)
            let qs = IndexEquivalenceTests.queries
            let ok = within(5.0) { entries(s.generation) == entries(fresh) }
            XCTAssertNotNil(ok, "round \(round): converged to the fresh walk within 5 s")
            assertSameAnswers(s.generation, fresh, qs, "round \(round)")
        }
        XCTAssertEqual(s.fullWalkCount, 1, "no change needed a full rewalk")
    }

    /// §6.6 resume: changes made while stopped appear after a restart from the
    /// snapshot, replayed from the persisted event id, without a full walk.
    func testResumeFromSnapshot() throws {
        let t = try TempTree()
        defer { withExtendedLifetime(t) {} }
        t.file("keep/stays.txt")
        t.file("doomed/goes_away.txt")
        t.file("moving/carried_along.txt")
        let url = SeekPaths.snapshot()
        XCTAssertTrue(url.path.hasPrefix(t.seekHome))
        let first = started(t, snapshot: url)
        first.stop()
        let beforeChanges = Watcher.currentEventId
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "stop wrote the snapshot")

        t.file("keep/Arrived_While_Stopped.txt")
        try FileManager.default.removeItem(atPath: t.path("doomed"))
        try FileManager.default.moveItem(atPath: t.path("moving"), toPath: t.path("keep/moved_here"))
        // Wait (polled, with a deadline) until fseventsd can replay the last change,
        // so the second store reads it as history rather than as a live event.
        let seen = OSAllocatedUnfairLock(initialState: false)
        let probe = Watcher(paths: [t.root], since: beforeChanges, queue: DispatchQueue(label: "probe")) { events in
            if events.contains(where: { $0.path.hasSuffix("/keep/moved_here") }) { seen.withLock { $0 = true } }
        }
        XCTAssertNotNil(within(5.0) { seen.withLock { $0 } }, "fseventsd recorded the changes")
        probe?.stop()

        let second = started(t, snapshot: url)
        defer { second.stop() }
        XCTAssertNil(second.status().snapshotProblem)
        XCTAssertEqual(second.fullWalkCount, 0, "resumed from history, no walk")
        XCTAssertEqual(paths(second.generation, "arrived while stopped"), [t.path("keep/Arrived_While_Stopped.txt")])
        XCTAssertEqual(paths(second.generation, "goes away"), [])
        XCTAssertEqual(paths(second.generation, "carried along"), [t.path("keep/moved_here/carried_along.txt")])
        assertSameAnswers(second.generation, freshGeneration(t.scope), IndexEquivalenceTests.queries + ["stays", "keep"], "resumed")
    }
}
