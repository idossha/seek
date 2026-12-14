// Tab into a folder (docs/ARCHITECTURE.md §8.15) and the recents label (§8.16), through the real
// PanelController and SearchController on the FixtureEngine (which honours `SearchQuery.scope`),
// over `--ctl` on an in-process quiet shell, and from the `--render` layout file.
//
// Where the numbers come from: the expected folder listings are the fixture's literal paths whose
// parent is the folder (directories first), computed here from `FixtureEngine.items`, not from the
// engine's answer; chip and label strings are the folder's literal name; frames are compared with each
// other and with `PanelMetrics` sums. Nothing is ordered onto a screen. Reproduce:
// `swift test --package-path app --filter FolderScopeTests`. The real-engine flow (Tab, listing, type,
// hit inside only) is scripts/e2e-engine.sh. 2026-12-13.

import AppKit
import SeekAPI
import SeekShellTestSupport
import XCTest

@testable import SeekShell

@MainActor
final class FolderScopeTests: XCTestCase {
    let home = NSHomeDirectory()
    var papers: String { home + "/Documents/Papers" }

    override func setUp() async throws { NSApplication.shared.setActivationPolicy(.prohibited) }

    func panel(_ text: String) async -> PanelController {
        let controller = SearchController(engine: FixtureEngine(), opener: RecordingOpener(
            file: FileManager.default.temporaryDirectory.appendingPathComponent("seek-scope-\(UUID().uuidString).jsonl")))
        let pc = PanelController(controller: controller, fontFamily: nil, quiet: true, loadIcons: false, previewOn: false)
        pc.show()
        pc.type(text)
        await controller.latest?.value
        return pc
    }

    func press(_ pc: PanelController, _ action: KeyAction) async {
        pc.perform(action)
        await pc.controller.latest?.value
    }

    func select(_ pc: PanelController, path: String) throws {
        pc.controller.select(try XCTUnwrap(pc.controller.hits.firstIndex { $0.path == path }, path))
    }

    /// The fixture's direct children of `folder`, directories first, in fixture order.
    func children(of folder: String) -> [String] {
        let items = FixtureEngine.items(home: home).filter { ($0.path as NSString).deletingLastPathComponent == folder }
        return (items.filter { $0.kind == .directory } + items.filter { $0.kind != .directory }).map(\.path)
    }

    func testTabOnADirectoryListsItThenTypingSearchesInside() async throws {
        let pc = await panel("papers")
        try select(pc, path: papers)
        await press(pc, .scopeIn)
        let c = pc.controller
        XCTAssertEqual(c.scopes, [papers])
        XCTAssertEqual(c.query, "")
        XCTAssertEqual(pc.field.stringValue, "", "the text clears")
        XCTAssertEqual(c.hits.map(\.path), children(of: papers))
        XCTAssertGreaterThan(c.hits.count, 2, "has a listing to check")
        XCTAssertFalse(c.showsRecents, "a folder listing is not the recents")

        pc.type("tavrin")  // strictly below: in a subfolder of the scope
        await c.latest?.value
        XCTAssertEqual(c.hits.map(\.title), ["Tavrin_2018_Precise-Reef-Bleaching-Maps_Accepted-Manuscript.pdf"])
        pc.type("notes")  // ~/Documents/notes.md is outside the scope
        await c.latest?.value
        XCTAssertEqual(c.hits, [])
    }

    func testTabStacksAndPopsWithShiftTabAndBackspace() async throws {
        let pc = await panel("papers")
        let c = pc.controller
        try select(pc, path: papers)
        await press(pc, .scopeIn)
        let deeper = papers + "/Coral-Reefs"
        try select(pc, path: deeper)
        await press(pc, .scopeIn)
        XCTAssertEqual(c.scopes, [papers, deeper], "Tab on a directory row again goes deeper")
        XCTAssertEqual(c.hits.map(\.path), children(of: deeper))

        await press(pc, .scopeOut)
        XCTAssertEqual(c.scopes, [papers])
        XCTAssertEqual(c.hits.map(\.path), children(of: papers))

        pc.type("k")
        await c.latest?.value
        XCTAssertFalse(pc.perform(.deleteBackward), "Backspace with text is the field's")
        XCTAssertEqual(c.scopes, [papers])
        pc.type("")
        await c.latest?.value
        XCTAssertTrue(pc.perform(.deleteBackward), "Backspace in an empty field pops")
        await c.latest?.value
        XCTAssertEqual(c.scopes, [])
        XCTAssertEqual(c.query, "")
        XCTAssertFalse(pc.perform(.deleteBackward), "nothing left to pop: the field gets the key")
        await press(pc, .scopeOut)
        XCTAssertEqual(c.scopes, [], "Shift-Tab unscoped does nothing")
    }

    func testTabOnAFileScopesToItsFolderAndOnAnAppDoesNothing() async throws {
        let pc = await panel("halberg")
        let c = pc.controller
        try select(pc, path: papers + "/Halberg_2026_Sediment-Flux-Steering.pdf")
        await press(pc, .scopeIn)
        XCTAssertEqual(c.scopes, [papers])
        XCTAssertEqual(c.hits.map(\.path), children(of: papers))
        try select(pc, path: papers + "/Corsten_2016_Stimulating-Reef-Recovery.pdf")
        await press(pc, .scopeIn)
        XCTAssertEqual(c.scopes, [papers], "the file's folder is already the scope: no second level")

        let app = await panel("safari")
        await press(app, .scopeIn)
        XCTAssertEqual(app.controller.scopes, [])
        XCTAssertEqual(app.controller.query, "safari", "Tab on an app row changes nothing")
    }

    func testActionsStillActOnTheSelectedRowAndHidingClearsTheScope() async throws {
        let pc = await panel("papers")
        try select(pc, path: papers)
        await press(pc, .scopeIn)
        XCTAssertEqual(pc.controller.activate(.open, dryRun: true), pc.controller.hits.first?.path)
        pc.hide()
        XCTAssertEqual(pc.controller.scopes, [])
        XCTAssertTrue(pc.chip.isHidden)
    }

    /// `key tab`, `key shift-tab`, `key backspace` over the socket report the scope stack.
    func testScopeKeysOverControlSocket() async throws {
        let dir = URL(fileURLWithPath: "/tmp/seek-sc-\(getpid())-\(Int.random(in: 0..<1_000_000))")
        defer { try? FileManager.default.removeItem(at: dir) }
        let settings = ShellSettings(quiet: true, nullOpen: true, home: dir)
        let shell = Shell(settings: settings, engine: FixtureEngine(), fullDiskAccessProbe: { true })
        shell.start()
        func ctl(_ args: String...) async throws -> [String: Any] {
            let text = await Task.detached { ControlClient.send(args, to: settings.socketPath) ?? "no answer" }.value
            XCTAssertFalse(text.hasPrefix("error:"), text)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], text)
        }
        _ = try await ctl("query", "papers")
        var r = try await ctl("key", "tab")
        XCTAssertEqual(r["scopes"] as? [String], [papers])
        XCTAssertEqual((r["hits"] as? [[String: Any]])?.compactMap { $0["path"] as? String }, children(of: papers))
        r = try await ctl("key", "shift-tab")
        XCTAssertEqual(r["scopes"] as? [String], [])
        _ = try await ctl("query", "papers")
        _ = try await ctl("key", "tab")
        _ = try await ctl("query", "ka")
        r = try await ctl("key", "backspace")
        XCTAssertEqual(r["query"] as? String, "k", "with text, Backspace deletes a character")
        XCTAssertEqual(r["scopes"] as? [String], [papers])
        _ = try await ctl("key", "backspace")
        r = try await ctl("key", "backspace")
        XCTAssertEqual(r["scopes"] as? [String], [], "in an empty field it pops")
        let status = try await ctl("status")
        XCTAssertEqual(status["scopes"] as? [String], [])
        XCTAssertEqual(status["historyMode"] as? Bool, false)
        shell.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
    }

    // MARK: layout (--render)

    func render(_ state: String) async throws -> Renderer.Layout {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("seek-scope-render-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        return try await RenderHarness.render(state, in: dir).0
    }

    func testScopeChipLayout() async throws {
        let layout = try await render(#"{"scopes":["~/Documents/Papers"],"preview":false}"#)
        let chip = try XCTUnwrap(layout.scope)
        XCTAssertEqual(chip.text, "Papers")
        XCTAssertEqual(chip.path, "~/Documents/Papers")
        XCTAssertEqual(chip.tooltip, "~/Documents/Papers")
        XCTAssertEqual(chip.depth, 1)
        XCTAssertGreaterThan(chip.frame.width, 0)
        XCTAssertLessThanOrEqual(chip.frame.width, Double(PanelMetrics.chipMaxWidth))
        XCTAssertGreaterThanOrEqual(chip.frame.y, 0)
        XCTAssertLessThanOrEqual(chip.frame.y + chip.frame.height, Double(PanelMetrics.fieldHeight))
        XCTAssertGreaterThanOrEqual(layout.field.frame.x, chip.frame.x + chip.frame.width, "the field starts right of the chip")
        XCTAssertEqual(layout.field.placeholder, "Search in Papers")
        XCTAssertEqual(layout.rows.map(\.title), children(of: papers).map { ($0 as NSString).lastPathComponent })
        XCTAssertNil(layout.recentLabel)

        let deep = try await render(#"{"scopes":["~/Documents/Papers","~/Documents/Papers/Coral-Reefs"]}"#)
        XCTAssertEqual(deep.scope?.text, "Coral-Reefs")
        XCTAssertEqual(deep.scope?.depth, 2)

        let none = try await render(#"{"query":"e","preview":false}"#)
        XCTAssertNil(none.scope)
        XCTAssertEqual(none.field.frame.x, 18)
        XCTAssertEqual(none.field.placeholder, "Search apps, folders and files")
    }

    /// §8.16: an empty box with history shows "Recent" above the engine's recents; the rows are
    /// still exactly the hits, and the label adds `recentHeight` to the panel.
    func testRecentLabelOnAnEmptyBoxOnly() async throws {
        let layout = try await render(#"{"recent":["Safari","notes.md"],"preview":false}"#)
        let label = try XCTUnwrap(layout.recentLabel)
        XCTAssertEqual(label.text, "Recent")
        XCTAssertEqual(layout.rows.map(\.title), ["Safari", "notes.md"])
        XCTAssertEqual(layout.totalHits, 2, "the label is not a row")
        XCTAssertGreaterThanOrEqual(label.frame.y, Double(PanelMetrics.fieldHeight))
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(layout.rows.first).frame.y, label.frame.y + label.frame.height)
        XCTAssertEqual(layout.panel.height, Double(PanelMetrics.height(rows: 2, footer: false, recents: true)))
        XCTAssertEqual(layout.panel.height - Double(PanelMetrics.height(rows: 2, footer: false)), Double(PanelMetrics.recentHeight))

        let typed = try await render(#"{"recent":["Safari"],"query":"saf","preview":false}"#)
        XCTAssertNil(typed.recentLabel, "typed text is not the recents")
        let noHistory = try await render(#"{"preview":false}"#)
        XCTAssertNil(noHistory.recentLabel)
        XCTAssertEqual(noHistory.visibleRowCount, 0, "no history, no list")
    }
}
