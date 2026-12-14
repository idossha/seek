// Move to Trash (docs/ARCHITECTURE.md §8.22): the menu item per kind, the confirmation level as
// `--render` lays it out, ⌘⌫ routing, each refusal, the recorded action through `--ctl`, and the row
// leaving the list with the selection moving to the row that takes its place.
//
// Where the numbers come from: titles are the contract's literal text (§8.22); paths are the
// FixtureEngine's, rooted in a temp directory where this file creates them on disk so they "exist";
// the recorded action is parsed back from the RecordingOpener's file and the file is listed back by
// FileManager afterwards. Nothing here touches the real Trash: every opener is a RecordingOpener (or
// the failing one below) — the one real `NSWorkspace.recycle` is on the owner's smoke checklist in
// docs/TESTING.md. No window is shown. Frecency forgetting a trashed path is the core's
// `FrecencyTests.testRoundTripDropsVanishedPaths`; the search history holds texts, never paths.
// Reproduce: `swift test --package-path app --filter TrashTests`. 2026-12-14.

import AppKit
import SeekAPI
import SeekShellTestSupport
import XCTest

@testable import SeekShell

/// Fails every trash, as a locked file or a full volume would.
final class FailingTrashOpener: Opener {
    var asked: [String] = []
    func open(path: String) {}
    func reveal(path: String) {}
    func copyPath(_ path: String) {}
    func trash(path: String, done: @escaping @MainActor (String?) -> Void) {
        asked.append(path)
        MainActor.assumeIsolated { done("the volume is read-only") }
    }
}

@MainActor
final class TrashTests: XCTestCase {
    var dir: URL!
    var home: String { dir.appendingPathComponent("home").path }
    var corsten: String { home + "/Documents/Papers/Corsten_2016_Stimulating-Reef-Recovery.pdf" }

    override func setUp() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("seek-trash-\(UUID().uuidString)")
        // Every fixture file and folder under the temp home, on disk.
        for hit in FixtureEngine.items(home: home) where hit.path.hasPrefix(home) {
            if hit.kind == .directory {
                try FileManager.default.createDirectory(atPath: hit.path, withIntermediateDirectories: true)
            } else {
                try FileManager.default.createDirectory(atPath: (hit.path as NSString).deletingLastPathComponent,
                                                        withIntermediateDirectories: true)
                XCTAssertTrue(FileManager.default.createFile(atPath: hit.path, contents: Data("x".utf8)))
            }
        }
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    func make(_ text: String, opener: Opener? = nil) async -> (PanelController, FixtureEngine, RecordingOpener) {
        let engine = FixtureEngine(home: home)
        let recording = RecordingOpener(file: dir.appendingPathComponent("actions-\(UUID().uuidString).jsonl"))
        let controller = SearchController(engine: engine, opener: opener ?? recording,
                                          historyFile: dir.appendingPathComponent("h-\(UUID().uuidString).json"),
                                          home: home, indexRoots: { engine.indexRoots })
        let pc = PanelController(controller: controller, fontFamily: nil, quiet: true, loadIcons: false, previewRestDelay: 0)
        pc.show()
        pc.type(text)
        await controller.latest?.value
        return (pc, engine, recording)
    }

    func records(_ opener: RecordingOpener) throws -> [NSDictionary] {
        guard FileManager.default.fileExists(atPath: opener.file.path) else { return [] }
        return try String(contentsOf: opener.file, encoding: .utf8).split(separator: "\n").map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? NSDictionary)
        }
    }

    // MARK: the item per kind

    func testMoveToTrashIsTheLastItemForFilesAndFoldersOnly() async throws {
        let (file, _, _) = await make("corsten")
        file.perform(.toggleMenu)
        XCTAssertEqual(file.controller.menu?.items.map(\.title), [
            "Open", "Reveal in Finder", "Open With ▸", "Open Folder in Terminal", "Open in Editor", "Copy Path",
            "Copy Path with ~", "Copy Name", "Search in Folder", "Move to Trash",
        ])
        let (folder, _, _) = await make("Coral-Reefs")
        XCTAssertEqual(folder.controller.selectedHit?.kind, .directory)
        folder.perform(.toggleMenu)
        XCTAssertEqual(folder.controller.menu?.items.last?.title, "Move to Trash")
        XCTAssertEqual(folder.controller.menu?.items.count, 7)
        let (app, _, _) = await make("safari")
        app.perform(.toggleMenu)
        XCTAssertEqual(app.controller.menu?.items.map(\.title), ["Open", "Reveal in Finder", "Copy Bundle Identifier", "Copy Path"])
    }

    // MARK: the confirmation level

    func testConfirmationLevelFromTheRender() async throws {
        let (l, _) = try await RenderHarness.render(#"{"query":"corsten","preview":false,"menu":{"trash":true}}"#, in: dir)
        let menu = try XCTUnwrap(l.menu)
        XCTAssertEqual(menu.depth, 2)
        XCTAssertEqual(menu.header, "Move “Corsten_2016_Stimulating-Reef-Recovery.pdf” to the Trash?")
        XCTAssertEqual(menu.items.map(\.title), ["Move to Trash", "Cancel"])
        XCTAssertEqual(menu.items.map(\.selected), [true, false], "Move to Trash selected, Cancel below")
        XCTAssertEqual(menu.items[1].frame.y - menu.items[0].frame.y, Double(ActionMenuView.rowHeight))
        XCTAssertEqual(menu.frame.height, Double(ActionMenuView.height(items: 2)))
        XCTAssertNotNil(l.texts.first { $0.name == "menu.header" && $0.text == menu.header }, "the question is drawn")

        let (f, _) = try await RenderHarness.render(#"{"query":"Coral-Reefs","preview":false,"menu":{"trash":true}}"#, in: dir)
        XCTAssertEqual(f.menu?.header, "Move the folder “Coral-Reefs” to the Trash?", "says when it is a folder")
    }

    func testReturnConfirmsAndEscBacksOutOneLevel() async throws {
        let (pc, engine, opener) = await make("corsten")
        let c = pc.controller
        pc.perform(.toggleMenu)
        _ = pc.typeIntoMenu("trash")
        pc.perform(.open)
        XCTAssertEqual(c.menu?.depth, 2, "↩ on Move to Trash opens the confirmation, it trashes nothing")
        XCTAssertTrue(try records(opener).isEmpty)
        pc.perform(.hide)
        XCTAssertEqual(c.menu?.depth, 1, "Esc backs out one level")
        XCTAssertEqual(c.menu?.items.last?.title, "Move to Trash")
        _ = pc.typeIntoMenu("trash")
        pc.perform(.open)
        pc.perform(.moveDown)
        XCTAssertEqual(c.menu?.selectedItem?.title, "Cancel")
        pc.perform(.open)
        XCTAssertEqual(c.menu?.depth, 1, "Cancel backs out one level too")
        XCTAssertTrue(try records(opener).isEmpty)
        _ = pc.typeIntoMenu("trash")
        pc.perform(.open)
        pc.perform(.open)
        XCTAssertEqual(try records(opener), [["action": "trash", "path": corsten]])
        XCTAssertNil(c.menu)
        XCTAssertTrue(pc.isShown, "the panel stays open")
        XCTAssertTrue(engine.recordedActivations.isEmpty, "a trash is not an activation")
        XCTAssertTrue(c.history.searches.isEmpty, "nor a search to remember")
        XCTAssertTrue(FileManager.default.fileExists(atPath: corsten), "the null opener touches nothing")
    }

    // MARK: ⌘⌫

    func testCommandBackspaceOpensTheSameConfirmation() async throws {
        XCTAssertEqual(KeyMap.action(named: "cmd-backspace"), .trash)
        XCTAssertEqual(KeyMap.action(named: "backspace"), .deleteBackward, "plain ⌫ is unchanged")
        let (pc, _, opener) = await make("corsten")
        pc.perform(.trash)
        XCTAssertEqual(pc.controller.menu?.depth, 2)
        XCTAssertEqual(pc.controller.menu?.title, "Move “Corsten_2016_Stimulating-Reef-Recovery.pdf” to the Trash?")
        XCTAssertEqual(pc.controller.menu?.items.map(\.title), ["Move to Trash", "Cancel"])
        XCTAssertEqual(pc.controller.menu?.selected, 0)
        pc.perform(.trash)
        XCTAssertEqual(pc.controller.menu?.depth, 2, "⌘⌫ inside the menu does nothing: never one keystroke")
        XCTAssertTrue(try records(opener).isEmpty)
        pc.perform(.hide)
        pc.perform(.hide)
        XCTAssertNil(pc.controller.menu)
        XCTAssertTrue(pc.isShown)

        let (empty, _, emptyOpener) = await make("zzzzqqqq")
        empty.perform(.trash)
        XCTAssertNil(empty.controller.menu, "no row, nothing")
        let (hidden, _, hiddenOpener) = await make("corsten")
        hidden.hide()
        hidden.perform(.trash)
        XCTAssertNil(hidden.controller.menu, "hidden, nothing")
        XCTAssertTrue(try records(emptyOpener).isEmpty)
        XCTAssertTrue(try records(hiddenOpener).isEmpty)
    }

    // MARK: refusals

    func testEachRefusal() async throws {
        func refusal(_ kind: ItemKind, _ path: String, scope: String? = nil) -> String? {
            TrashPolicy.refusal(SearchHit(kind: kind, path: path, title: (path as NSString).lastPathComponent),
                                home: "/Users/x", indexRoots: ["/Users/x/Documents", "/Users/x/Projects"], scope: scope)
        }
        XCTAssertEqual(refusal(.directory, "/Users/x"), "the home folder")
        XCTAssertEqual(refusal(.directory, "/Users/x/"), "the home folder", "a trailing slash is the same folder")
        XCTAssertEqual(refusal(.directory, "/Users/x/Documents"), "an indexed folder")
        XCTAssertEqual(refusal(.directory, "/Volumes/Research Share"), "a volume")
        XCTAssertEqual(refusal(.directory, "/"), "a volume")
        XCTAssertEqual(refusal(.app, "/Applications/Safari.app"), "an application")
        XCTAssertEqual(refusal(.directory, "/Users/x/Downloads/Tool.app"), "an application", "a bundle indexed as a folder")
        XCTAssertEqual(refusal(.directory, "/Users/x/Documents/Papers", scope: "/Users/x/Documents/Papers"), "the folder being listed")
        XCTAssertNil(refusal(.directory, "/Users/x/Documents/Papers"))
        XCTAssertNil(refusal(.file, "/Users/x/Documents/notes.md"))
        XCTAssertNil(refusal(.directory, "/Volumes/Research Share/inbox"), "inside a volume is an ordinary folder")

        // Through the controller: an index root and a volume are not offered; ⌘⌫ says why.
        let (root, _, _) = await make("Documents")
        XCTAssertEqual(root.controller.selectedHit?.path, home + "/Documents")
        root.perform(.toggleMenu)
        XCTAssertFalse(root.controller.menu?.items.contains { $0.action == .trashMenu } ?? true)
        root.perform(.toggleMenu)
        root.perform(.trash)
        XCTAssertNil(root.controller.menu)
        XCTAssertEqual(root.controller.note, "Move to Trash is not offered for an indexed folder")
        XCTAssertEqual(root.footerText, "Move to Trash is not offered for an indexed folder", "on the status line")

        let (volume, _, _) = await make("Research Share")
        XCTAssertEqual(volume.controller.selectedHit?.path, "/Volumes/Research Share")
        XCTAssertFalse(volume.controller.offersTrash(try XCTUnwrap(volume.controller.selectedHit)))

        // Folder-listing mode: the scope itself is refused, its children are not.
        let (list, _, _) = await make("")
        let papers = SearchHit(kind: .directory, path: home + "/Documents/Papers", title: "Papers")
        list.controller.enter(scope: papers.path)
        await list.controller.latest?.value
        XCTAssertFalse(list.controller.offersTrash(papers))
        XCTAssertTrue(list.controller.offersTrash(try XCTUnwrap(list.controller.selectedHit)))
    }

    func testARowThatNoLongerExistsIsDroppedWithANote() async throws {
        let (pc, _, opener) = await make("Papers")
        let c = pc.controller
        XCTAssertEqual(c.selectedHit?.path, home + "/Documents/Papers")
        c.select(2)
        let gone = try XCTUnwrap(c.selectedHit)
        let next = c.hits[3].path
        try FileManager.default.removeItem(atPath: gone.path)
        pc.perform(.toggleMenu)
        XCTAssertFalse(c.menu?.items.contains { $0.action == .trashMenu } ?? true, "not offered once gone")
        pc.perform(.toggleMenu)
        pc.perform(.trash)
        XCTAssertNil(c.menu)
        XCTAssertFalse(c.hits.contains { $0.path == gone.path }, "the row is dropped")
        XCTAssertEqual(c.selectedHit?.path, next)
        XCTAssertEqual(pc.footerText, "“\(gone.title)” no longer exists")
        XCTAssertTrue(try records(opener).isEmpty)

        // Gone between the confirmation opening and ↩: dropped the same way, nothing asked of the opener.
        let (late, _, lateOpener) = await make("corsten")
        late.perform(.trash)
        try FileManager.default.removeItem(atPath: corsten)
        late.perform(.open)
        XCTAssertTrue(late.controller.hits.isEmpty)
        XCTAssertEqual(late.controller.note, "“Corsten_2016_Stimulating-Reef-Recovery.pdf” no longer exists")
        XCTAssertTrue(try records(lateOpener).isEmpty)
    }

    // MARK: after a trash

    func testTheRowLeavesAndTheNextOneTakesTheSelection() async throws {
        let (pc, _, opener) = await make("Papers")
        let c = pc.controller
        let before = c.hits.map(\.path)
        XCTAssertGreaterThan(before.count, 4, "has rows to remove")
        c.select(2)
        pc.perform(.trash)
        pc.perform(.open)
        XCTAssertEqual(try records(opener), [["action": "trash", "path": before[2]]])
        XCTAssertEqual(c.hits.map(\.path), before.enumerated().filter { $0.offset != 2 }.map(\.element), "removed at once, nothing else moved")
        XCTAssertEqual(c.selectedIndex, 2)
        XCTAssertEqual(c.selectedHit?.path, before[3], "the row that takes its place")

        c.select(c.hits.count - 1)
        let last = try XCTUnwrap(c.selectedHit)
        pc.perform(.trash)
        pc.perform(.open)
        XCTAssertEqual(c.selectedIndex, c.hits.count - 1, "the last row's place goes to the new last row")
        XCTAssertFalse(c.hits.contains { $0.path == last.path })

        // A real trash leaves the path gone: a fresh answer (the engine still lists it) keeps it out.
        let (real, _, _) = await make("corsten", opener: FileRemovingOpener())
        real.perform(.trash)
        real.perform(.open)
        XCTAssertTrue(real.controller.hits.isEmpty)
        real.type("corste")
        await real.controller.latest?.value
        XCTAssertTrue(real.controller.hits.isEmpty, "a trashed path does not come back before the index catches up")
    }

    func testAFailureShowsOnTheStatusLineAndNothingElseHappens() async throws {
        let failing = FailingTrashOpener()
        let (pc, engine, _) = await make("corsten", opener: failing)
        let before = pc.controller.hits
        pc.perform(.trash)
        pc.perform(.open)
        XCTAssertEqual(failing.asked, [corsten])
        XCTAssertEqual(pc.controller.hits, before, "the row stays")
        XCTAssertEqual(pc.controller.selectedIndex, 0)
        XCTAssertEqual(pc.footerText, "Could not move “Corsten_2016_Stimulating-Reef-Recovery.pdf” to the Trash: the volume is read-only")
        XCTAssertTrue(pc.isShown)
        XCTAssertNil(pc.controller.menu)
        XCTAssertTrue(engine.recordedActivations.isEmpty)
        pc.type("corsten ")
        await pc.controller.latest?.value
        XCTAssertNil(pc.footerText, "the note lasts until the next search")
    }

    // MARK: --ctl

    func testTrashOverTheSocketRecordsAndLeavesTheFile() async throws {
        let sock = URL(fileURLWithPath: "/tmp/seek-trs-\(getpid())-\(Int.random(in: 0..<1_000_000))")
        defer { try? FileManager.default.removeItem(at: sock) }
        let settings = ShellSettings(quiet: true, nullOpen: true, home: sock)
        let engine = FixtureEngine(home: home)
        let shell = Shell(settings: settings, engine: engine, fullDiskAccessProbe: { true })
        shell.start()
        func ctl(_ args: String...) async throws -> [String: Any] {
            let path = settings.socketPath
            let reply = await Task.detached { ControlClient.send(args, to: path) }.value
            let text = try XCTUnwrap(reply)
            XCTAssertFalse(text.hasPrefix("error:"), text)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        }
        _ = try await ctl("toggle")
        _ = try await ctl("query", "corsten")
        let confirm = try await ctl("key", "cmd-backspace")
        let menu = try XCTUnwrap(confirm["menu"] as? [String: Any])
        XCTAssertEqual(menu["items"] as? [String], ["Move to Trash", "Cancel"])
        XCTAssertEqual(menu["depth"] as? Int, 2)
        let dry = try await ctl("activate", "--dry-run")
        XCTAssertEqual(dry["action"] as? String, "Move to Trash")
        XCTAssertEqual(dry["path"] as? String, corsten, "the dry run says what would be trashed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: settings.actionsFile.path), "and records nothing")
        let done = try await ctl("activate")
        XCTAssertEqual(done["path"] as? String, corsten)
        XCTAssertEqual(done["shown"] as? Bool, true)
        XCTAssertEqual((done["hits"] as? [Any])?.count, 0, "the row is gone")
        let line = try String(contentsOf: settings.actionsFile, encoding: .utf8).trimmingCharacters(in: .newlines)
        XCTAssertEqual(try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? NSDictionary),
                       ["action": "trash", "path": corsten] as NSDictionary)
        XCTAssertTrue(FileManager.default.fileExists(atPath: corsten), "SEEK_NULL_OPEN touches nothing")
        XCTAssertTrue(engine.recordedActivations.isEmpty)
    }
}

/// Stands in for a successful trash by deleting the temp file itself — this test's own file, in its
/// own temp directory; nothing goes to the real Trash.
final class FileRemovingOpener: Opener {
    func open(path: String) {}
    func reveal(path: String) {}
    func copyPath(_ path: String) {}
    func trash(path: String, done: @escaping @MainActor (String?) -> Void) {
        let failure = (try? FileManager.default.removeItem(atPath: path)) == nil ? "could not remove" : nil
        MainActor.assumeIsolated { done(failure) }
    }
}
