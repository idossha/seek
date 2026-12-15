// Search history (docs/ARCHITECTURE.md §8.17): the pure recall state machine, every transition;
// the list's order, de-duplication and cap; persistence and tolerance of `history.json`; and the
// ↑ / ↓ wiring through the real PanelController and SearchController on the FixtureEngine.
//
// Where the numbers come from: expected texts are the literals this file records; expected hits are
// the FixtureEngine's own answer to the same text, asked directly; file contents are parsed back
// from disk. Nothing is ordered onto a screen (quiet: true). Reproduce:
// `swift test --package-path app --filter HistoryTests`. The restart-and-recall flow on the real
// engine is scripts/e2e-engine.sh. 2026-12-13.

import AppKit
import SeekAPI
import XCTest

@testable import SeekShell

final class HistoryRecallTests: XCTestCase {
    func testNothingToRecallDoesNotEnter() {
        XCTAssertNil(HistoryRecall(entries: [], draft: "ab"))
    }

    func testEnterShowsTheMostRecentAndKeepsTheDraft() throws {
        let r = try XCTUnwrap(HistoryRecall(entries: ["c", "b", "a"], draft: "dr"))
        XCTAssertEqual(r.text, "c")
        XCTAssertEqual(r.cursor, 0)
        XCTAssertEqual(r.draft, "dr")
    }

    func testOlderWalksBackAndStopsAtTheOldest() throws {
        var r = try XCTUnwrap(HistoryRecall(entries: ["c", "b", "a"], draft: ""))
        XCTAssertEqual(r.older(), "b")
        XCTAssertEqual(r.older(), "a")
        XCTAssertEqual(r.older(), "a", "stops at the oldest")
        XCTAssertEqual(r.cursor, 2)
    }

    func testNewerWalksForwardThenSignalsTheDraft() throws {
        var r = try XCTUnwrap(HistoryRecall(entries: ["c", "b", "a"], draft: "dr"))
        _ = r.older()
        _ = r.older()
        XCTAssertEqual(r.newer(), "b")
        XCTAssertEqual(r.newer(), "c")
        XCTAssertNil(r.newer(), "past the newest: the caller restores the draft")
        XCTAssertEqual(r.cursor, 0)
    }

    func testSingleEntry() throws {
        var r = try XCTUnwrap(HistoryRecall(entries: ["only"], draft: "x"))
        XCTAssertEqual(r.older(), "only")
        XCTAssertNil(r.newer())
    }
}

final class SearchHistoryTests: XCTestCase {
    func testMostRecentFirstAndRepeatsMoveToTheFront() {
        var h = SearchHistory()
        for text in ["tavrin", "saf", "tavrin", "corsten"] { h.record(text) }
        XCTAssertEqual(h.searches, ["corsten", "tavrin", "saf"])
    }

    func testBlankTextIsNotRecorded() {
        var h = SearchHistory()
        h.record("")
        h.record("   ")
        XCTAssertEqual(h.searches, [])
    }

    func testCappedAtTwoHundredDroppingTheOldest() {
        var h = SearchHistory()
        for i in 0..<205 { h.record("q\(i)") }
        XCTAssertEqual(h.searches.count, 200)
        XCTAssertEqual(h.searches.first, "q204")
        XCTAssertEqual(h.searches.last, "q5")
        XCTAssertEqual(SearchHistory((0..<300).map { "x\($0)" }).searches.count, 200, "a long file is cut on load")
    }
}

@MainActor
final class HistoryTests: XCTestCase {
    var dir: URL!

    override func setUp() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("seek-history-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    var file: URL { dir.appendingPathComponent("history.json") }

    func writeHistory(_ searches: [String]) throws {
        try JSONEncoder().encode(SearchHistory(searches)).write(to: file)
    }

    /// A quiet panel on the fixture engine whose history file holds `searches`, with `text` answered.
    func panel(history searches: [String], text: String) async throws -> PanelController {
        try writeHistory(searches)
        let engine = FixtureEngine()
        let controller = SearchController(engine: engine, opener: RecordingOpener(file: dir.appendingPathComponent("a.jsonl")),
                                          historyFile: file)
        let pc = PanelController(controller: controller, fontFamily: nil, quiet: true, loadIcons: false, previewOn: false)
        pc.show()
        pc.type(text)
        await controller.latest?.value
        return pc
    }

    func answer(_ text: String) async -> [SearchHit] { await FixtureEngine().search(SearchQuery(text: text))?.hits ?? [] }

    func press(_ pc: PanelController, _ action: KeyAction) async {
        pc.perform(action)
        await pc.controller.latest?.value
    }

    func testUpAtTheFirstRowEntersAndWalksTheHistory() async throws {
        let pc = try await panel(history: ["re", "e"], text: "")
        let c = pc.controller
        await press(pc, .moveUp)
        XCTAssertTrue(c.inHistory)
        XCTAssertEqual(c.query, "re")
        XCTAssertEqual(pc.field.stringValue, "re", "the field shows the recalled text")
        let re = await answer("re")
        XCTAssertEqual(c.hits, re, "the recalled text is searched like typing")
        await press(pc, .moveUp)
        XCTAssertEqual(c.query, "e")
        await press(pc, .moveUp)
        XCTAssertEqual(c.query, "e", "stops at the oldest")
        await press(pc, .moveDown)
        XCTAssertEqual(c.query, "re")
        XCTAssertTrue(c.inHistory)
        await press(pc, .moveDown)
        XCTAssertFalse(c.inHistory, "past the newest the draft returns and history mode ends")
        XCTAssertEqual(c.query, "")
        XCTAssertEqual(pc.field.stringValue, "")
    }

    /// §8.17: with text in the field ↑ is a selection move only — at the first row and with no rows.
    func testUpWithTextInTheFieldNeverEntersHistory() async throws {
        for text in ["ter", "zzzzqqqq"] {
            let pc = try await panel(history: ["re"], text: text)
            let before = pc.controller.selectedIndex
            await press(pc, .moveUp)
            XCTAssertFalse(pc.controller.inHistory, text)
            XCTAssertEqual(pc.controller.query, text)
            XCTAssertEqual(pc.field.stringValue, text)
            XCTAssertEqual(pc.controller.selectedIndex, before, text)
        }
    }

    func testDownOutsideHistoryMovesTheSelection() async throws {
        let pc = try await panel(history: ["re"], text: "e")
        await press(pc, .moveDown)
        XCTAssertEqual(pc.controller.selectedIndex, 1)
        XCTAssertFalse(pc.controller.inHistory)
        await press(pc, .moveUp)
        XCTAssertEqual(pc.controller.selectedIndex, 0, "↑ below the first row moves up, it does not recall")
        XCTAssertFalse(pc.controller.inHistory)
    }

    func testControlChordsAtTheFirstRowDoNotEnterHistory() async throws {
        let pc = try await panel(history: ["re"], text: "e")
        for action in [KeyAction.selectUp, .selectUp] {
            await press(pc, action)
            XCTAssertEqual(pc.controller.selectedIndex, 0)
            XCTAssertFalse(pc.controller.inHistory)
            XCTAssertEqual(pc.controller.query, "e")
        }
    }

    func testEmptyHistoryLeavesUpAtTheFirstRowInert() async throws {
        let pc = try await panel(history: [], text: "")
        let before = pc.controller.selectedIndex
        await press(pc, .moveUp)
        XCTAssertFalse(pc.controller.inHistory)
        XCTAssertEqual(pc.controller.query, "")
        XCTAssertEqual(pc.controller.selectedIndex, before)
    }

    /// Any other action leaves history mode keeping the recalled text as ordinary text.
    func testOtherActionsLeaveHistoryKeepingTheText() async throws {
        // ⌃N / ⌃J move the selection.
        var pc = try await panel(history: ["e"], text: "")
        await press(pc, .moveUp)
        await press(pc, .selectDown)
        XCTAssertFalse(pc.controller.inHistory)
        XCTAssertEqual(pc.controller.query, "e")
        XCTAssertEqual(pc.controller.selectedIndex, 1)
        await press(pc, .moveDown)
        XCTAssertEqual(pc.controller.selectedIndex, 2, "↓ is a selection move again")

        // Typing edits the recalled text.
        pc = try await panel(history: ["kast"], text: "")
        await press(pc, .moveUp)
        pc.type("corsten")
        await pc.controller.latest?.value
        XCTAssertFalse(pc.controller.inHistory)
        XCTAssertEqual(pc.controller.query, "corsten")

        // Backspace with text is the field's: not consumed, history mode untouched until the edit lands.
        pc = try await panel(history: ["corsten"], text: "")
        await press(pc, .moveUp)
        XCTAssertFalse(pc.perform(.deleteBackward))
        pc.type("kaste")  // what the field then reports
        XCTAssertFalse(pc.controller.inHistory)

        // Tab scopes from the recalled hits.
        pc = try await panel(history: ["papers"], text: "")
        await press(pc, .moveUp)
        await press(pc, .scopeIn)
        XCTAssertFalse(pc.controller.inHistory)
        XCTAssertEqual(pc.controller.scopes.count, 1)

        // ↩ acts on the selected row and records the recalled text again, at the front.
        pc = try await panel(history: ["older", "safari"], text: "")
        await press(pc, .moveUp)
        await press(pc, .moveUp)
        XCTAssertEqual(pc.controller.query, "safari")
        XCTAssertEqual(pc.controller.activate(.open), "/Applications/Safari.app")
        XCTAssertFalse(pc.controller.inHistory)
        XCTAssertEqual(pc.controller.history.searches, ["safari", "older"])
    }

    func testHidingLeavesHistoryMode() async throws {
        let pc = try await panel(history: ["re"], text: "")
        await press(pc, .moveUp)
        XCTAssertTrue(pc.controller.inHistory)
        pc.hide()
        XCTAssertFalse(pc.controller.inHistory)
        XCTAssertEqual(pc.controller.query, "")
    }

    // MARK: what is remembered, and the file

    func testActivationWithTextIsRememberedAndPersisted() async throws {
        let pc = try await panel(history: [], text: "safari")
        XCTAssertNotNil(pc.controller.activate(.copyPath))
        XCTAssertNotNil(pc.controller.activate(.reveal))
        pc.type("corsten")
        await pc.controller.latest?.value
        XCTAssertNotNil(pc.controller.activate(.open, dryRun: true))
        XCTAssertEqual(pc.controller.history.searches, ["safari"], "a dry run remembers nothing")
        pc.type("")
        await pc.controller.latest?.value
        pc.controller.select(0)
        _ = pc.controller.activate(.open)
        XCTAssertEqual(pc.controller.history.searches, ["safari"], "empty text is not remembered")

        let onDisk = try JSONDecoder().decode(SearchHistory.self, from: Data(contentsOf: file))
        XCTAssertEqual(onDisk.searches, ["safari"])
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int)
        XCTAssertEqual(mode, 0o600, "query text is owner-only")
        let reloaded = SearchController(engine: FixtureEngine(), opener: RecordingOpener(file: dir.appendingPathComponent("b")),
                                        historyFile: file)
        XCTAssertEqual(reloaded.history.searches, ["safari"], "survives a restart")
        XCTAssertNil(reloaded.historyProblem)
    }

    /// §7.2's tolerance: malformed or unreadable → empty plus a reported problem, the file left as it
    /// is; the next activation replaces it.
    func testHistoryTolerance() async throws {
        let bytes = Data("{not json".utf8)
        try bytes.write(to: file)
        let c = SearchController(engine: FixtureEngine(), opener: RecordingOpener(file: dir.appendingPathComponent("a")),
                                 historyFile: file)
        XCTAssertEqual(c.history.searches, [])
        XCTAssertEqual(c.historyProblem?.contains("malformed"), true, c.historyProblem ?? "")
        XCTAssertEqual(try Data(contentsOf: file), bytes, "left as it is")
        c.setQuery("safari")
        await c.latest?.value
        c.activate(.copyPath)
        XCTAssertNil(c.historyProblem)
        XCTAssertEqual(try JSONDecoder().decode(SearchHistory.self, from: Data(contentsOf: file)).searches, ["safari"])

        chmod(file.path, 0)
        defer { chmod(file.path, 0o600) }
        let denied = SearchController(engine: FixtureEngine(), opener: RecordingOpener(file: dir.appendingPathComponent("b")),
                                      historyFile: file)
        XCTAssertEqual(denied.history.searches, [])
        XCTAssertEqual(denied.historyProblem?.contains("unreadable"), true, denied.historyProblem ?? "")
    }

    /// The status menu's Clear Search History, through `--ctl menu` on an in-process quiet shell;
    /// the file stays, holding no searches; a history problem is listed like an engine problem.
    func testClearSearchHistoryFromTheMenu() async throws {
        let home = URL(fileURLWithPath: "/tmp/seek-hist-\(getpid())-\(Int.random(in: 0..<1_000_000))")
        defer { try? FileManager.default.removeItem(at: home) }
        let settings = ShellSettings(quiet: true, nullOpen: true, home: home)
        let shell = Shell(settings: settings, engine: FixtureEngine(), fullDiskAccessProbe: { true })
        shell.start()
        func ctl(_ args: String...) async -> String {
            await Task.detached { ControlClient.send(args, to: settings.socketPath) ?? "no answer" }.value
        }
        _ = await ctl("query", "safari")
        _ = await ctl("activate")
        XCTAssertEqual(try JSONDecoder().decode(SearchHistory.self, from: Data(contentsOf: settings.historyFile)).searches, ["safari"])
        let performed = await ctl("menu", "Clear Search History")
        XCTAssertFalse(performed.hasPrefix("error:"), performed)
        XCTAssertEqual(try JSONDecoder().decode(SearchHistory.self, from: Data(contentsOf: settings.historyFile)).searches, [])
        _ = await ctl("query", "")
        let up = await ctl("key", "up")
        XCTAssertTrue(up.contains("\"historyMode\":false"), up)
        shell.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))

        try Data("[1,2".utf8).write(to: settings.historyFile)
        let second = Shell(settings: settings, engine: FixtureEngine(), fullDiskAccessProbe: { true })
        second.start()
        XCTAssertEqual(second.problems.count, 1)
        XCTAssertEqual(second.problems.first?.contains("search history"), true)
        second.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
    }
}
