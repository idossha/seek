// Drag a result out of the panel (docs/ARCHITECTURE.md §8.19), through the seams a real drag goes
// through, with no drag session: the pasteboard item (a file URL, an app as its bundle), read back
// from a private named pasteboard — never the general one; focus leaving during a drag does not
// hide; a drop records the activation (frecency and history, §8.6) and hides; a cancel stays and
// records nothing; the table's data source starts the same seam.
//
// Where the numbers come from: the fixture's literal paths; the URL is decoded by `NSPasteboard`
// itself. The real gesture is on the owner's smoke checklist (docs/TESTING.md). Reproduce:
// `swift test --package-path app --filter DragTests`. 2026-12-14.

import AppKit
import SeekAPI
import XCTest

@testable import SeekShell

@MainActor
final class DragTests: XCTestCase {
    func make(_ text: String) async -> (PanelController, FixtureEngine) {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let engine = FixtureEngine()
        let controller = SearchController(engine: engine, opener: RecordingOpener(
            file: FileManager.default.temporaryDirectory.appendingPathComponent("seek-drag-\(UUID().uuidString).jsonl")))
        let pc = PanelController(controller: controller, fontFamily: nil, quiet: true, loadIcons: false, previewRestDelay: 0)
        pc.show()
        pc.type(text)
        await controller.latest?.value
        return (pc, engine)
    }

    func testPasteboardCarriesTheFileURL() throws {
        let board = NSPasteboard(name: .init("dev.seek.test.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let cases = [
            SearchHit(kind: .file, path: "/Users/x/Documents/My Paper (final).pdf", title: "My Paper (final).pdf"),
            SearchHit(kind: .directory, path: "/Users/x/Documents", title: "Documents"),
            SearchHit(kind: .app, path: "/Applications/Safari.app", title: "Safari", bundleID: "com.apple.Safari"),
        ]
        for hit in cases {
            board.clearContents()
            XCTAssertTrue(board.writeObjects([PanelController.pasteboardWriter(for: hit)]))
            let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
            XCTAssertEqual(urls?.map(\.path), [hit.path], hit.title)
            XCTAssertTrue(board.types?.contains(.fileURL) ?? false, hit.title)
        }
    }

    func testDropRecordsAndHidesAndFocusLossDuringTheDragDoesNot() async throws {
        let (pc, engine) = await make("corsten")
        let hit = try XCTUnwrap(pc.controller.selectedHit)
        _ = pc.dragBegan(hit)
        pc.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        XCTAssertTrue(pc.isShown, "focus moving to the drop target does not hide")
        XCTAssertEqual(pc.draggedHit, hit)
        pc.dragEnded(dropped: true)
        XCTAssertFalse(pc.isShown, "a drop hides")
        XCTAssertNil(pc.draggedHit)
        XCTAssertEqual(engine.recordedActivations.map(\.path), [hit.path])
        XCTAssertEqual(engine.recordedActivations.map(\.query), ["corsten"])
        XCTAssertEqual(pc.controller.history.searches, ["corsten"], "recorded like ↩")
    }

    func testCancelledDragStaysAndRecordsNothing() async throws {
        let (pc, engine) = await make("corsten")
        _ = pc.dragBegan(try XCTUnwrap(pc.controller.selectedHit))
        pc.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        pc.dragEnded(dropped: false)
        XCTAssertTrue(pc.isShown)
        XCTAssertTrue(engine.recordedActivations.isEmpty)
        pc.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        XCTAssertFalse(pc.isShown, "with no drag, focus loss hides as before (§8.4)")
    }

    /// The table's data source is the real drag's entry: any row (not only the selected one) drags,
    /// and a click still only selects (the seam leaves the selection alone).
    func testTableRowStartsTheSameSeam() async throws {
        let (pc, engine) = await make("e")
        let dragged = pc.controller.hits[3].path
        let writer = pc.tableView(pc.table, pasteboardWriterForRow: 3)
        let url = try XCTUnwrap(writer as? NSURL)
        XCTAssertEqual(url.path, pc.controller.hits[3].path)
        XCTAssertEqual(pc.draggedHit, pc.controller.hits[3])
        XCTAssertEqual(pc.controller.selectedIndex, 0)
        pc.dragEnded(dropped: true)
        XCTAssertEqual(engine.recordedActivations.map(\.path), [dragged], "the dragged row, not the selected one")
        XCTAssertTrue(pc.preview.image.drag === pc, "the preview's image drags through the same seam")
    }
}
