// testLayoutPanel (docs/ARCHITECTURE.md §12) pins §8.2–8.3 from the files `--render` writes:
// row cap, selected row, emphasised ranges equal to the hit's titleMatches, `~` abbreviation,
// footer only for a non-ready status, the panel's window attributes, and a pixel read from the PNG.
//
// Where the numbers come from: expected hits are the FixtureEngine's own answer to the same query,
// asked directly; expected strings are the fixture's literal paths; the selection colour is the
// one the layout file reports, compared with a pixel decoded from the PNG by ImageIO.
// Nothing is ordered onto a screen: the panel is built with quiet: true and never comes front.
// Reproduce: `swift test --package-path app --filter LayoutTests`. 2026-12-13.

import AppKit
import SeekAPI
import SeekShellTestSupport
import XCTest

@testable import SeekShell

@MainActor
final class LayoutTests: XCTestCase {
    var dir: URL!

    override func setUp() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("seek-layout-\(UUID().uuidString)")
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    /// Runs the real `--render` argument path and reads both files back from disk.
    func render(_ state: String) async throws -> (Renderer.Layout, NSBitmapImageRep) {
        try await RenderHarness.render(state, in: dir)
    }

    func rgb(_ hex: String) -> [Int] { RenderHarness.rgb(hex) }

    func pixel(_ rep: NSBitmapImageRep, x: Double, y: Double, scale: Double) -> [Int] {
        RenderHarness.pixel(rep, x: x, y: y, scale: scale)
    }

    func testLayoutPanel() async throws {
        let query = "e"
        let answer = await FixtureEngine().search(SearchQuery(text: query))
        let expected = try XCTUnwrap(answer).hits
        XCTAssertGreaterThan(expected.count, 9, "the query must overflow nine rows to test the cap")

        let (layout, rep) = try await render("""
            {"query":"\(query)","selected":2,"appearance":"dark","preview":false,
             "status":{"state":"scanning","fileCount":1234,"unreadableRoots":["\(NSHomeDirectory())/Documents"]}}
            """)

        // §8.2: one list of the engine's hits, at most nine visible, first rows in engine order.
        XCTAssertEqual(layout.totalHits, expected.count)
        XCTAssertEqual(layout.visibleRowCount, 9)
        XCTAssertEqual(layout.rows.map(\.index), Array(0..<9))
        XCTAssertEqual(layout.rows.map(\.title), expected.prefix(9).map(\.title))
        XCTAssertEqual(layout.selectedRow, 2)
        XCTAssertEqual(layout.rows.filter(\.selected).map(\.index), [2])
        // §8.13: the one sliding highlight sits exactly on the selected row (animations are off in --render).
        XCTAssertEqual(layout.highlight, layout.rows[2].frame)
        XCTAssertEqual(layout.field.text, query)

        // §8.3: emphasised ranges, expanded to offsets, are exactly the hit's titleMatches.
        for row in layout.rows {
            let offsets = row.emphasized.flatMap { Array($0[0]..<($0[0] + $0[1])) }
            XCTAssertEqual(offsets, expected[row.index].titleMatches, row.title)
        }

        // Rows are stacked, inside the panel, under the field.
        for (a, b) in zip(layout.rows, layout.rows.dropFirst()) {
            XCTAssertEqual(b.frame.y - a.frame.y, a.frame.height, accuracy: 0.5)
        }
        let last = try XCTUnwrap(layout.rows.last)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(layout.rows.first).frame.y, layout.field.frame.y + layout.field.frame.height)
        XCTAssertLessThanOrEqual(last.frame.y + last.frame.height, layout.panel.height)
        XCTAssertEqual(layout.panel.width, 760, accuracy: 40, "contract: ~760 pt wide with the preview pane off")
        XCTAssertNil(layout.preview)

        // §8.2 footer: present for scanning, names the unreadable root abbreviated.
        let footer = try XCTUnwrap(layout.footer)
        XCTAssertTrue(footer.text.contains("~/Documents"), footer.text)
        XCTAssertGreaterThanOrEqual(footer.frame.y, last.frame.y + last.frame.height)

        // §8.2 window attributes, as the panel object reports them.
        XCTAssertTrue(layout.style.borderless)
        XCTAssertTrue(layout.style.nonactivating)
        XCTAssertTrue(layout.style.floating)
        XCTAssertTrue(layout.style.allSpaces)
        XCTAssertTrue(layout.style.fullScreenAuxiliary)
        XCTAssertEqual(layout.style.cornerRadius, 12, accuracy: 2)

        // A pixel from the PNG: in the selected row, in the empty gap left of the kind column
        // (row maxX − 108 pt, see ResultCellView.layout), equals the resolved selection colour.
        // Tolerance 2/255 per channel absorbs colour-space conversion rounding.
        XCTAssertEqual(rep.colorSpace.localizedName?.contains("sRGB"), true, "\(rep.colorSpace)")
        let selected = layout.rows[2].frame, plain = layout.rows[4].frame
        let x = selected.x + selected.width - 108
        let drawn = pixel(rep, x: x, y: selected.y + selected.height / 2, scale: layout.scale)
        for (got, want) in zip(drawn, rgb(layout.colors.selection)) { XCTAssertEqual(got, want, accuracy: 2, "\(drawn)") }
        let unselected = pixel(rep, x: x, y: plain.y + plain.height / 2, scale: layout.scale)
        XCTAssertGreaterThan(zip(unselected, rgb(layout.colors.selection)).map { abs($0 - $1) }.max() ?? 0, 20)
    }

    /// `~` abbreviation and a decomposed title: "o" + U+0308 is two UTF-16 units, both emphasised.
    func testDecomposedTitleAndHomeAbbreviation() async throws {
        let (layout, _) = try await render(#"{"query":"dorrfeld","appearance":"light"}"#)
        let row = try XCTUnwrap(layout.rows.first)
        XCTAssertEqual(layout.visibleRowCount, 1)
        XCTAssertEqual(row.subtitle, "~/Documents/Papers")
        XCTAssertEqual(row.kind, "File")
        XCTAssertEqual(row.emphasized, [[0, 9]], "F r o U+0308 h l i c h")
        XCTAssertNil(layout.footer, "ready with nothing unreadable has no footer")
    }

    /// Appearance follows the state: the dark panel's background is darker than the light one's.
    func testAppearanceFollowsState() async throws {
        func luminance(_ hex: String) -> Int { rgb(hex).reduce(0, +) }
        let (dark, _) = try await render(#"{"query":"saf","appearance":"dark"}"#)
        let (light, _) = try await render(#"{"query":"saf","appearance":"light"}"#)
        XCTAssertEqual(dark.appearance, "dark")
        XCTAssertLessThan(luminance(dark.colors.backgroundSample), luminance(light.colors.backgroundSample))
        XCTAssertLessThan(luminance(light.colors.text), luminance(dark.colors.text))
        XCTAssertEqual(dark.selectedRow, 0)
    }

    /// §8.9: with a ready index, the footer still names every unreadable root and every engine
    /// problem, from the fixture status and problems in `--state`; the panel grows by one footer line.
    func testFooterNamesUnreadableRootsAndProblems() async throws {
        let h = NSHomeDirectory()
        let problem = "config /tmp/c.json: invalid value for maxResults; defaults are used for it"
        let (layout, _) = try await render("""
            {"status":{"state":"ready","unreadableRoots":["\(h)/Documents","\(h)/Library/CloudStorage"]},
             "problems":["\(problem)"]}
            """)
        let footer = try XCTUnwrap(layout.footer)
        XCTAssertEqual(footer.text, "Can't read ~/Documents, ~/Library/CloudStorage — grant Full Disk Access to include them · \(problem)")
        XCTAssertEqual(layout.panel.height, PanelMetrics.height(rows: 0, footer: true))
        XCTAssertGreaterThanOrEqual(footer.frame.y, PanelMetrics.fieldHeight)
    }

    func testEmptyQueryShowsFieldOnly() async throws {
        let (layout, _) = try await render(#"{}"#)
        XCTAssertEqual(layout.visibleRowCount, 0)
        XCTAssertNil(layout.selectedRow)
        XCTAssertEqual(layout.panel.height, PanelMetrics.fieldHeight)
    }

    func testRejectsUnknownSurfaceAndBadState() async {
        let png = dir.appendingPathComponent("x.png").path
        let unknownSurface = await Renderer.run(["Seek", "--render", "nope", "--out", png])
        let badState = await Renderer.run(["Seek", "--render", "panel", "--state", "{", "--out", png])
        XCTAssertEqual(unknownSurface, 64)
        XCTAssertEqual(badState, 65)
    }
}
