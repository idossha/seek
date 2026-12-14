// §8.2 (2026-12-13 owner report): the panel is centred on the visible frame of the screen it is
// summoned on, at whatever width it has, and the width is a function of ⌘Y alone.
//
// Where the numbers come from: the screen rects are the ones each test injects; the expected centre
// is that rect's midX; the widths are §8.14's 760 and 760 + 300 pt. The panel is never ordered front
// (quiet / --render). Reproduce: `swift test --package-path app --filter CentringTests`. 2026-12-13.

import AppKit
import SeekAPI
import SeekShellTestSupport
import XCTest

@testable import SeekShell

@MainActor
final class CentringTests: XCTestCase {
    var dir: URL!

    override func setUp() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("seek-centre-\(UUID().uuidString)")
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    func render(_ state: String) async throws -> Renderer.Layout {
        try await RenderHarness.render(state, in: dir).0
    }

    func assertCentred(_ l: Renderer.Layout, _ note: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let screen = try XCTUnwrap(l.screen, note, file: file, line: line)
        XCTAssertEqual(l.window.x + l.window.width / 2, screen.x + screen.width / 2, accuracy: 0.01, note, file: file, line: line)
        XCTAssertGreaterThanOrEqual(l.window.x, screen.x, note, file: file, line: line)
        XCTAssertLessThanOrEqual(l.window.x + l.window.width, screen.x + screen.width, note, file: file, line: line)
        XCTAssertEqual(l.window.width, l.panel.width, note, file: file, line: line)
    }

    func testCentredWithThePaneOnOffAndWithNoRows() async throws {
        let on = try await render(#"{"query":"corsten"}"#)
        try assertCentred(on, "pane on")
        XCTAssertEqual(on.panel.width, Double(PanelMetrics.width(preview: true)))
        XCTAssertNotNil(on.preview)
        let off = try await render(#"{"query":"corsten","preview":false}"#)
        try assertCentred(off, "pane off")
        XCTAssertEqual(off.panel.width, Double(PanelMetrics.width))
        let empty = try await render(#"{}"#)
        try assertCentred(empty, "zero rows, pane on")
        XCTAssertEqual(empty.panel.width, on.panel.width, "typing never changes the width")
        XCTAssertEqual(empty.field.frame.width, on.field.frame.width, "the field spans the full width either way")
        XCTAssertNil(empty.preview)
    }

    /// A second display left of the main one: the centre is that screen's, not the main one's.
    func testCentredOnAnOffsetScreen() async throws {
        let l = try await render(#"{"query":"corsten","screen":{"x":-1920,"y":120,"width":1920,"height":1055}}"#)
        try assertCentred(l, "offset screen")
        XCTAssertEqual(l.window.x + l.window.width / 2, -960, accuracy: 0.01)
    }

    /// A display too narrow for the wide size: 760 pt without the pane, still centred and inside.
    func testNarrowScreenFallsBackToTheNarrowPanel() async throws {
        let l = try await render(#"{"query":"corsten","screen":{"x":0,"y":0,"width":1000,"height":700}}"#)
        try assertCentred(l, "narrow screen")
        XCTAssertEqual(l.panel.width, Double(PanelMetrics.width))
        XCTAssertNil(l.preview)
        XCTAssertTrue(l.previewOn, "the preference is unchanged; the screen cannot fit it")
    }

    /// Live panel: results coming and going never move it sideways; ⌘Y re-centres both ways.
    func testToggleAndTypingKeepTheCentre() async throws {
        let visible = NSRect(x: 100, y: 50, width: 1600, height: 900)
        let engine = FixtureEngine()
        let controller = SearchController(engine: engine, opener: RecordingOpener(file: dir.appendingPathComponent("a.jsonl")))
        let pc = PanelController(controller: controller, fontFamily: nil, quiet: true, loadIcons: false,
                                 previewRestDelay: 0, previewOn: true, screenFrame: { visible })
        pc.show()
        await controller.latest?.value
        var frames: [NSRect] = [pc.panel.frame]
        for text in ["corsten", "zzzzqqqq", "e", ""] {
            pc.type(text)
            await controller.latest?.value
            frames.append(pc.panel.frame)
        }
        XCTAssertEqual(Set(frames.map(\.minX)), [visible.midX - PanelMetrics.width(preview: true) / 2], "\(frames)")
        XCTAssertEqual(Set(frames.map(\.width)), [PanelMetrics.width(preview: true)])
        pc.perform(.togglePreview)
        XCTAssertEqual(pc.panel.frame.width, PanelMetrics.width)
        XCTAssertEqual(pc.panel.frame.midX, visible.midX, accuracy: 0.01)
        pc.perform(.togglePreview)
        XCTAssertEqual(pc.panel.frame.width, PanelMetrics.width(preview: true))
        XCTAssertEqual(pc.panel.frame.midX, visible.midX, accuracy: 0.01)
        XCTAssertEqual(pc.panel.frame.maxY, visible.maxY - visible.height * 0.22, accuracy: 0.01, "top edge fixed")
    }
}
