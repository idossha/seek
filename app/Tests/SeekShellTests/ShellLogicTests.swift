// Pure shell logic: the §8.4 key table, the hotkey parser, the §8.5 superseded-search guarantee,
// §8.6 record-before-open, and the display text the footer and rows derive (§3, §8.2).
//
// Where the numbers come from: key and modifier codes are Carbon's own `kVK_*` / `*Key`
// constants (HIToolbox/Events.h), not this package's tables; expected hits are whatever the
// FixtureEngine returns when asked directly. Reproduce: `swift test --package-path app`.
// Deliberately elsewhere: rendering and layout (LayoutTests), the socket (ControlTests),
// hotkey *firing* (manual smoke check, docs/TESTING.md). 2026-12-13.

import AppKit
import Carbon.HIToolbox
import SeekAPI
import XCTest

@testable import SeekShell

final class KeyMapTests: XCTestCase {
    /// §8.4 as written: ↓/⌃N/⌃J down, ↑/⌃P/⌃K up, ↩ open, ⌘↩ reveal, ⌘C copy, Esc hide; Tab and
    /// Shift-Tab scope (§8.15), Backspace (§8.15), ⌘Y the preview (§8.14). The arrows are
    /// `moveDown`/`moveUp` (they also recall history, §8.17); the ⌃ chords are the selection-only
    /// `selectDown`/`selectUp` — both move the selection outside history mode (`testEveryPreFeatureKeyStillMovesOrActs`).
    func testContractKeys() {
        let cases: [(Int, String, NSEvent.ModifierFlags, KeyAction?)] = [
            (kVK_DownArrow, "", [.numericPad, .function], .moveDown),
            (kVK_ANSI_N, "n", .control, .selectDown),
            (kVK_ANSI_J, "j", .control, .selectDown),
            (kVK_UpArrow, "", [.numericPad, .function], .moveUp),
            (kVK_ANSI_P, "p", .control, .selectUp),
            (kVK_ANSI_K, "k", .control, .selectUp),
            (kVK_Tab, "\t", [], .scopeIn),
            (kVK_Tab, "\u{19}", .shift, .scopeOut),
            (kVK_Delete, "\u{7f}", [], .deleteBackward),
            (kVK_ANSI_Y, "y", .command, .togglePreview),
            // §8.18: ⌘K the action menu; ⌃K stays a selection chord, ⌘⇧K and a bare k are the field's.
            (kVK_ANSI_K, "k", .command, .toggleMenu),
            (kVK_ANSI_K, "k", [.command, .shift], nil),
            (kVK_ANSI_K, "k", [], nil),
            // Not ours: other Tab, Backspace and Y chords go to the field (⌥⌫ deletes a word).
            (kVK_Tab, "\t", .control, nil),
            (kVK_Delete, "\u{7f}", .option, nil),
            // §8.22: ⌘⌫ opens Move to Trash's confirmation (it no longer clears the field to its start).
            (kVK_Delete, "\u{7f}", .command, .trash),
            (kVK_Delete, "\u{7f}", [.command, .shift], nil),
            (kVK_ANSI_Y, "y", [], nil),
            (kVK_ANSI_Y, "y", [.command, .shift], nil),
            (kVK_Return, "\r", [], .open),
            (kVK_ANSI_KeypadEnter, "\u{3}", .numericPad, .open),
            (kVK_Return, "\r", .command, .reveal),
            (kVK_ANSI_C, "c", .command, .copyPath),
            (kVK_Escape, "\u{1b}", [], .hide),
            // Not ours: typing, editing and other chords go to the text field.
            (kVK_ANSI_N, "n", [], nil),
            (kVK_ANSI_C, "c", [], nil),
            (kVK_ANSI_C, "c", [.command, .shift], nil),
            (kVK_Return, "\r", .option, nil),
            (kVK_DownArrow, "", .shift, nil),
            (kVK_ANSI_A, "a", .command, nil),
            (kVK_ANSI_V, "v", .command, nil),
        ]
        for (code, chars, mods, expected) in cases {
            XCTAssertEqual(KeyMap.action(keyCode: UInt16(code), characters: chars, modifiers: mods), expected,
                           "key \(code) \(chars.debugDescription) \(mods.rawValue)")
        }
    }

    /// Letters follow the produced character, so ⌃N works where the N key is elsewhere (Dvorak).
    func testLetterChordsFollowCharacterNotKeyCode() {
        XCTAssertEqual(KeyMap.action(keyCode: UInt16(kVK_ANSI_B), characters: "n", modifiers: .control), .selectDown)
    }

    func testCtlKeyNamesGoThroughTheSameTable() {
        let expected: [String: KeyAction] = [
            "down": .moveDown, "ctrl-n": .selectDown, "ctrl-j": .selectDown, "up": .moveUp, "ctrl-p": .selectUp,
            "ctrl-k": .selectUp, "return": .open, "cmd-return": .reveal, "cmd-c": .copyPath, "escape": .hide,
            "tab": .scopeIn, "shift-tab": .scopeOut, "backspace": .deleteBackward, "cmd-y": .togglePreview,
            "cmd-k": .toggleMenu, "cmd-backspace": .trash,
        ]
        XCTAssertEqual(Set(KeyMap.names.keys), Set(expected.keys))
        for (name, action) in expected { XCTAssertEqual(KeyMap.action(named: name), action, name) }
        XCTAssertNil(KeyMap.action(named: "f13"))
    }
}

final class HotkeyParseTests: XCTestCase {
    func testParsesContractSpellings() {
        XCTAssertEqual(Hotkey.parse("option+space"), Hotkey(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey)))
        XCTAssertEqual(Hotkey.parse("command+space"), Hotkey(keyCode: UInt32(kVK_Space), modifiers: UInt32(cmdKey)))
        XCTAssertEqual(Hotkey.parse("control+option+k"),
                       Hotkey(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(controlKey | optionKey)))
        XCTAssertEqual(Hotkey.parse(" Ctrl + Shift + F "),
                       Hotkey(keyCode: UInt32(kVK_ANSI_F), modifiers: UInt32(controlKey | shiftKey)))
        XCTAssertEqual(Hotkey.parse("cmd+alt+1"), Hotkey(keyCode: UInt32(kVK_ANSI_1), modifiers: UInt32(cmdKey | optionKey)))
        XCTAssertEqual(Hotkey.parse("f5"), Hotkey(keyCode: UInt32(kVK_F5), modifiers: 0))
        XCTAssertEqual(Hotkey.parse(Hotkey.defaultSpec), Hotkey.parse("option+space"))
    }

    func testRejectsWhatCouldNotBeRegisteredSafely() {
        for bad in ["", "space", "k", "option", "option+", "+space", "hyper+k", "option+space+k", "option+spacebar",
                    "option++space"] {
            XCTAssertNil(Hotkey.parse(bad), bad)
        }
    }
}

/// Records whether the engine already knew about the activation when the opener ran (§8.6).
final class OrderCheckingOpener: Opener {
    let engine: FixtureEngine
    var calls: [(action: String, path: String, engineHadRecorded: Bool)] = []
    init(engine: FixtureEngine) { self.engine = engine }
    private func note(_ action: String, _ path: String) {
        calls.append((action, path, engine.recordedActivations.contains { $0.path == path }))
    }
    func open(path: String) { note("open", path) }
    func reveal(path: String) { note("reveal", path) }
    func copyPath(_ path: String) { note("copyPath", path) }
}

@MainActor
final class SearchControllerTests: XCTestCase {
    /// §8.5 / §12: a slow first search never overwrites a later one. The engine ignores
    /// cancellation, so only the shell's own discard can keep "a" off the list.
    func testSupersededSearchDiscarded() async {
        let engine = FixtureEngine(delays: ["a": 0.4], ignoresCancellation: true)
        let controller = SearchController(engine: engine, opener: OrderCheckingOpener(engine: engine))
        let slowHits = await engine.search(SearchQuery(text: "a"))?.hits ?? []
        let fastHits = await engine.search(SearchQuery(text: "ab"))?.hits ?? []
        XCTAssertFalse(fastHits.isEmpty, "has hits to check")
        XCTAssertNotEqual(slowHits, fastHits, "the fixture must answer the two queries differently")

        controller.setQuery("a")
        let slow = controller.latest
        controller.setQuery("ab")
        await controller.latest?.value
        XCTAssertEqual(controller.hits, fastHits)
        await slow?.value  // the slow answer has now arrived, and must have been dropped
        XCTAssertEqual(controller.hits, fastHits)
        XCTAssertEqual(controller.query, "ab")
    }

    func testFirstRowSelectedAfterEveryUpdate() async {
        let engine = FixtureEngine()
        let controller = SearchController(engine: engine, opener: OrderCheckingOpener(engine: engine))
        controller.setQuery("e")
        await controller.latest?.value
        controller.move(by: 3)
        XCTAssertEqual(controller.selectedIndex, 3)
        controller.setQuery("re")
        await controller.latest?.value
        XCTAssertFalse(controller.hits.isEmpty)
        XCTAssertEqual(controller.selectedIndex, 0)
        controller.move(by: -5)
        XCTAssertEqual(controller.selectedIndex, 0)
        controller.move(by: 1000)
        XCTAssertEqual(controller.selectedIndex, controller.hits.count - 1)
        controller.setQuery("zzzzqqqq")
        await controller.latest?.value
        XCTAssertNil(controller.selectedIndex)
    }

    func testActivationRecordedBeforeOpenerRuns() async {
        let engine = FixtureEngine()
        let opener = OrderCheckingOpener(engine: engine)
        let controller = SearchController(engine: engine, opener: opener)
        controller.setQuery("safari")
        await controller.latest?.value
        XCTAssertEqual(controller.activate(.open), "/Applications/Safari.app")
        controller.move(by: 0)
        controller.activate(.reveal)
        controller.activate(.copyPath)
        XCTAssertEqual(opener.calls.map(\.action), ["open", "reveal", "copyPath"])
        XCTAssertTrue(opener.calls.allSatisfy(\.engineHadRecorded))
        XCTAssertEqual(engine.recordedActivations.first?.query, "safari")
    }

    func testDryRunActivatesNothing() async {
        let engine = FixtureEngine()
        let opener = OrderCheckingOpener(engine: engine)
        let controller = SearchController(engine: engine, opener: opener)
        controller.setQuery("safari")
        await controller.latest?.value
        XCTAssertEqual(controller.activate(.open, dryRun: true), "/Applications/Safari.app")
        XCTAssertTrue(opener.calls.isEmpty)
        XCTAssertTrue(engine.recordedActivations.isEmpty)
    }

    func testClearEmptiesQueryAndList() async {
        let engine = FixtureEngine()
        let controller = SearchController(engine: engine, opener: OrderCheckingOpener(engine: engine))
        controller.setQuery("e")
        await controller.latest?.value
        controller.clear()
        await controller.latest?.value
        XCTAssertEqual(controller.query, "")
        XCTAssertTrue(controller.hits.isEmpty)
    }
}

final class FixtureEngineTests: XCTestCase {
    /// Renders must not depend on the machine: the home directory's own name never makes a hit.
    func testAnswersDoNotDependOnHome() async {
        let a = await FixtureEngine(home: "/Users/eve").search(SearchQuery(text: "e"))?.hits.map(\.title)
        let b = await FixtureEngine(home: "/Users/bob").search(SearchQuery(text: "e"))?.hits.map(\.title)
        XCTAssertEqual(a, b)
        XCTAssertFalse(a?.isEmpty ?? true, "has hits to check")
        let own = await FixtureEngine(home: "/Users/bob").search(SearchQuery(text: "bob"))?.hits
        XCTAssertEqual(own, [], "no fixture name contains bob, so only a home-prefix match could hit")
    }

    func testLimitAndStatus() async {
        let engine = FixtureEngine(status: EngineStatus(state: .scanning, unreadableRoots: ["/x"]))
        let response = await engine.search(SearchQuery(text: "e", limit: 5))
        XCTAssertEqual(response?.hits.count, 5)
        XCTAssertGreaterThan(response?.totalMatched ?? 0, 5)
        XCTAssertEqual(engine.status().state, .scanning)
        engine.rebuildIndex()
        XCTAssertEqual(engine.rebuildCount, 1)
    }
}

final class DisplayTextTests: XCTestCase {
    func testHomeAbbreviation() {
        XCTAssertEqual(DisplayText.abbreviate("/Users/x", home: "/Users/x"), "~")
        XCTAssertEqual(DisplayText.abbreviate("/Users/x/Documents", home: "/Users/x"), "~/Documents")
        XCTAssertEqual(DisplayText.abbreviate("/Users/xy/Documents", home: "/Users/x"), "/Users/xy/Documents")
        XCTAssertEqual(DisplayText.parent(of: "/Users/x/a/b.pdf", home: "/Users/x"), "~/a")
        XCTAssertEqual(DisplayText.parent(of: "/Applications/Safari.app", home: "/Users/x"), "/Applications")
    }

    func testFooterOnlyWhenNotReadyOrUnreadable() {
        XCTAssertNil(DisplayText.footer(EngineStatus(state: .ready, fileCount: 3)))
        XCTAssertNotNil(DisplayText.footer(EngineStatus(state: .scanning)))
        XCTAssertNotNil(DisplayText.footer(EngineStatus(state: .empty)))
        let denied = DisplayText.footer(EngineStatus(state: .ready, unreadableRoots: ["/Users/x/Desktop"]), home: "/Users/x")
        XCTAssertEqual(denied?.contains("~/Desktop"), true)
    }
}

final class RecordingOpenerTests: XCTestCase {
    func testAppendsOneJSONLinePerAction() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let opener = RecordingOpener(file: dir.appendingPathComponent("actions.jsonl"))
        opener.open(path: "/tmp/a b.pdf")
        opener.reveal(path: "/tmp/c")
        opener.copyPath("/tmp/d")
        let lines = try String(contentsOf: opener.file, encoding: .utf8).split(separator: "\n")
        let decoded = try lines.map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: String] }
        XCTAssertEqual(decoded.map { $0?["action"] }, ["open", "reveal", "copyPath"])
        XCTAssertEqual(decoded.map { $0?["path"] }, ["/tmp/a b.pdf", "/tmp/c", "/tmp/d"])
    }
}
