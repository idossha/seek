// MotionTests pin §8.13 (the sliding highlight, animated scroll and resize, Reduce Motion) through the
// real PanelController in quiet mode: nothing is ordered onto a screen, and no input is synthesised —
// moves go through `perform(_:)`, the path the key handler calls.
//
// Where the numbers come from: the expected selected index is the count of moves the test makes; the
// expected frames are AppKit's own `rect(ofRow:)` and clip-view bounds, not the controller's arithmetic;
// "two cells" is the old and the new selected row of a one-step move. Animations, where on, start but
// are never awaited — every assertion is on a final (model) value.
// Reproduce: `swift test --package-path app --filter MotionTests`. 2026-12-13.

import AppKit
import SeekAPI
import XCTest

@testable import SeekShell

@MainActor
final class MotionTests: XCTestCase {
    override func setUp() async throws { NSApplication.shared.setActivationPolicy(.prohibited) }

    /// A shown, laid-out panel on the fixture engine with `query` answered.
    func panel(_ query: String = "e", animates: Bool, reduceMotion: Bool = false, preview: Bool = false) async -> PanelController {
        let engine = FixtureEngine()
        let controller = SearchController(engine: engine, opener: RecordingOpener(
            file: FileManager.default.temporaryDirectory.appendingPathComponent("seek-motion-\(UUID().uuidString).jsonl")))
        let pc = PanelController(controller: controller, fontFamily: nil, quiet: true, loadIcons: false, animates: animates,
                                 previewOn: preview)
        pc.reduceMotion = { reduceMotion }
        pc.show()
        pc.type(query)
        await controller.latest?.value
        pc.panel.layoutIfNeeded()
        pc.table.layoutSubtreeIfNeeded()
        return pc
    }

    func assertHighlightOnSelectedRow(_ pc: PanelController, file: StaticString = #filePath, line: UInt = #line) throws {
        let index = try XCTUnwrap(pc.controller.selectedIndex, file: file, line: line)
        XCTAssertFalse(pc.highlight.isHidden, file: file, line: line)
        XCTAssertEqual(pc.highlight.frame, pc.table.rect(ofRow: index), file: file, line: line)
        XCTAssertEqual(pc.table.selectedRow, index, file: file, line: line)
    }

    func testSelectionMoveRebuildsNothing() async throws {
        let pc = await panel(animates: false)
        XCTAssertGreaterThan(pc.controller.hits.count, 2, "has rows to move through")
        XCTAssertTrue(pc.table.subviews.first === pc.highlight, "the highlight is behind every row")
        try assertHighlightOnSelectedRow(pc)
        let reloads = pc.fullReloads, configurations = pc.cellConfigurations

        pc.perform(.moveDown)

        XCTAssertEqual(pc.controller.selectedIndex, 1)
        XCTAssertEqual(pc.fullReloads, reloads, "a selection-only change must not reload the list")
        XCTAssertEqual(pc.cellConfigurations - configurations, 2, "only the old and the new selected row")
        try assertHighlightOnSelectedRow(pc)
        let cell = try XCTUnwrap(pc.table.view(atColumn: 0, row: 1, makeIfNecessary: false) as? ResultCellView)
        XCTAssertEqual(cell.subtitle.textColor, NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.78))

        pc.type("dorrfeld")  // different hits: the one case that rebuilds
        await pc.controller.latest?.value
        XCTAssertEqual(pc.fullReloads, reloads + 1)
    }

    /// Key repeat: N moves faster than the slide's duration land on row N with the row fully visible
    /// and the highlight on it — with animations off, and on (where only the first move animates).
    func testRapidMovesKeepUp() async throws {
        for (animates, preview) in [(false, false), (true, false), (false, true), (true, true)] {
            let pc = await panel(animates: animates, preview: preview)
            let n = min(pc.controller.hits.count - 1, 20)
            XCTAssertGreaterThan(n, PanelMetrics.maxVisibleRows, "the moves must scroll past the visible rows")
            let started = pc.animationsStarted

            for _ in 0..<n { pc.perform(.moveDown) }

            XCTAssertEqual(pc.controller.selectedIndex, n)
            try assertHighlightOnSelectedRow(pc)
            let clip = pc.scroll.contentView.bounds, row = pc.table.rect(ofRow: n)
            XCTAssertGreaterThanOrEqual(row.minY, clip.minY, "animates: \(animates)")
            XCTAssertLessThanOrEqual(row.maxY, clip.maxY, "animates: \(animates)")
            XCTAssertEqual(pc.animationsStarted - started, animates ? 1 : 0, "moves inside the duration snap, never queue")
            XCTAssertEqual(pc.controller.activate(.open, dryRun: true), pc.controller.hits[n].path,
                           "↩ acts on the selected row, not on where the animation is")
        }
    }

    /// A snap during an animated scroll and slide cancels them: once the run loop has had time to
    /// finish every animation, the list still shows the latest row and nothing drifted back.
    func testSnapCancelsRunningAnimation() async throws {
        let pc = await panel(animates: true)
        let first = PanelMetrics.maxVisibleRows  // the first row below the visible ones
        XCTAssertGreaterThan(pc.controller.hits.count, first + 5, "has rows to scroll through")
        let started = pc.animationsStarted
        pc.controller.select(first)  // a click-like jump: animates the slide and the scroll
        XCTAssertEqual(pc.animationsStarted - started, 2)
        for _ in 0..<5 { pc.perform(.moveDown) }  // inside the duration: snaps
        try await Task.sleep(nanoseconds: UInt64(PanelMetrics.moveDuration * 3 * 1e9))

        try assertHighlightOnSelectedRow(pc)
        let clip = pc.scroll.contentView.bounds, row = pc.table.rect(ofRow: first + 5)
        XCTAssertEqual(clip.maxY, row.maxY, "the scroll ends where the last move put it")
        let shown = pc.highlight.layer?.presentation()?.frame ?? pc.highlight.layer?.frame
        XCTAssertEqual(shown, pc.highlight.layer?.frame, "the highlight is not still sliding")
    }

    /// §8.13: with Reduce Motion on, moves, scrolls and a resize start no animation; with it off the
    /// same steps do (the control that proves the counter counts).
    func testReduceMotionStartsNoAnimation() async throws {
        for reduce in [true, false] {
            let pc = await panel(animates: true, reduceMotion: reduce)
            let started = pc.animationsStarted
            pc.perform(.moveDown)
            pc.type("dorrfeld")
            await pc.controller.latest?.value
            if reduce {
                XCTAssertEqual(pc.animationsStarted, 0, "not even the first result's resize")
                XCTAssertEqual(pc.panel.frame.height, PanelMetrics.height(rows: 1, footer: false))
            } else {
                XCTAssertEqual(pc.animationsStarted - started, 2, "the slide and the resize")
            }
        }
    }

    /// The first frame after a summon is already the right size: show() never animates.
    func testSummonDoesNotAnimate() async throws {
        let pc = await panel(animates: true)
        pc.hide()
        let started = pc.animationsStarted
        pc.show()
        XCTAssertEqual(pc.animationsStarted, started)
        XCTAssertEqual(pc.panel.frame.height, PanelMetrics.fieldHeight)
    }
}
