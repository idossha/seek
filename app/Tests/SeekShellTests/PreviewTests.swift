// The preview pane (docs/ARCHITECTURE.md §8.14): its frame and text from the `--render` layout file
// for a file, a directory and an app; the thumbnail region read back from the PNG; at most one
// thumbnail request while ↓ is held; a slow thumbnail delaying neither a move nor a query; no
// thumbnail for a cloud placeholder; the cache; ⌘Y and its persistence; and one real Quick Look run.
//
// Where the numbers come from: the thumbnail colour and size are `FixturePreviewSource`'s constants,
// compared with a pixel ImageIO decodes from the PNG; sizes and kinds are formatted here with the
// system's `ByteCountFormatter` and `UTType` from the fixture's facts; folder listings are the fixture's
// literal children; widths are `PanelMetrics` sums. Only `testQuickLookThumbnailsARealPNG` calls Quick
// Look, on a PNG this file writes to a temp directory (skipped, with the reason, when the service gives
// nothing). Nothing is ordered onto a screen. Reproduce:
// `swift test --package-path app --filter PreviewTests`. 2026-12-13.

import AppKit
import SeekAPI
import UniformTypeIdentifiers
import SeekShellTestSupport
import XCTest

@testable import SeekShell

@MainActor
final class PreviewTests: XCTestCase {
    var dir: URL!
    let home = NSHomeDirectory()

    override func setUp() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("seek-preview-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    func render(_ state: String) async throws -> (Renderer.Layout, NSBitmapImageRep) {
        try await RenderHarness.render(state, in: dir)
    }

    func pixel(_ rep: NSBitmapImageRep, _ x: Double, _ y: Double, scale: Double) -> [Int] {
        RenderHarness.pixel(rep, x: x, y: y, scale: scale)
    }

    func rgb(_ hex: String) -> [Int] { RenderHarness.rgb(hex) }

    func inside(_ inner: Renderer.Frame, _ outer: Renderer.Frame, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertGreaterThanOrEqual(inner.x, outer.x - 0.5, file: file, line: line)
        XCTAssertGreaterThanOrEqual(inner.y, outer.y - 0.5, file: file, line: line)
        XCTAssertLessThanOrEqual(inner.x + inner.width, outer.x + outer.width + 0.5, file: file, line: line)
        XCTAssertLessThanOrEqual(inner.y + inner.height, outer.y + outer.height + 0.5, file: file, line: line)
    }

    func testFilePreviewLayoutAndThumbnailPixels() async throws {
        let (layout, rep) = try await render(#"{"query":"corsten","appearance":"light"}"#)
        let (off, _) = try await render(#"{"query":"corsten","preview":false}"#)
        XCTAssertTrue(layout.previewOn)
        XCTAssertEqual(layout.panel.width, off.panel.width + Double(PanelMetrics.previewWidth), "the pane widens the panel")
        XCTAssertEqual(off.panel.width, Double(PanelMetrics.width), "off: exactly as before the pane existed")
        XCTAssertNil(off.preview)
        XCTAssertEqual(off.panel.height, Double(PanelMetrics.height(rows: 1, footer: false)))
        XCTAssertEqual(layout.panel.height, Double(PanelMetrics.height(rows: 1, footer: false, preview: true)))

        let pane = try XCTUnwrap(layout.preview)
        XCTAssertGreaterThanOrEqual(pane.frame.x, Double(PanelMetrics.width), "right of the list column")
        XCTAssertEqual(pane.frame.x + pane.frame.width, layout.panel.width, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(pane.frame.y, Double(PanelMetrics.fieldHeight))
        let row = try XCTUnwrap(layout.rows.first)
        XCTAssertLessThanOrEqual(row.frame.x + row.frame.width, pane.frame.x, "the list keeps its width")

        let title = "Corsten_2016_Stimulating-Reef-Recovery.pdf"
        XCTAssertEqual(pane.name.text, title)
        XCTAssertEqual(pane.details.lines, [
            UTType(filenameExtension: "pdf")?.localizedDescription ?? "?",
            ByteCountFormatter.string(fromByteCount: FixturePreviewSource.size, countStyle: .file) + " · "
                + FixturePreviewSource.modified.formatted(date: .abbreviated, time: .shortened),
            "~/Documents/Papers",
        ])
        XCTAssertEqual(pane.children.lines, [])
        for frame in [pane.thumbnail.frame, pane.name.frame, pane.details.frame] { inside(frame, pane.frame) }
        XCTAssertLessThanOrEqual(pane.thumbnail.frame.y + pane.thumbnail.frame.height, pane.name.frame.y)
        XCTAssertLessThanOrEqual(pane.name.frame.y + pane.name.frame.height, pane.details.frame.y)

        // The thumbnail: the fixture's size, drawn aspect-fit in its box. Its centre is the fixture
        // colour; a point inside the box but left of the narrower image is not.
        XCTAssertTrue(pane.thumbnail.isThumbnail)
        XCTAssertEqual(pane.thumbnail.imageWidth, Double(FixturePreviewSource.imageSize.width))
        XCTAssertEqual(pane.thumbnail.imageHeight, Double(FixturePreviewSource.imageSize.height))
        let box = pane.thumbnail.frame
        let want = rgb(Renderer.hex(FixturePreviewSource.color))
        let centre = pixel(rep, box.x + box.width / 2, box.y + box.height / 2, scale: layout.scale)
        // 2/255 absorbs colour-space conversion rounding.
        for (got, w) in zip(centre, want) { XCTAssertEqual(got, w, accuracy: 2, "\(centre) vs \(want)") }
        let drawnWidth = box.height * Double(FixturePreviewSource.imageSize.width / FixturePreviewSource.imageSize.height)
        XCTAssertLessThan(drawnWidth, box.width - 20, "the image is narrower than its box")
        let margin = pixel(rep, box.x + 4, box.y + box.height / 2, scale: layout.scale)
        XCTAssertGreaterThan(zip(margin, want).map { abs($0 - $1) }.max() ?? 0, 20, "\(margin)")
    }

    func testDirectoryPreviewListsTheFolderThroughTheEngine() async throws {
        let (layout, _) = try await render(#"{"query":"papers"}"#)
        let papers = home + "/Documents/Papers"
        XCTAssertEqual(layout.rows.first?.title, "Papers")
        let items = FixtureEngine.items(home: home).filter { ($0.path as NSString).deletingLastPathComponent == papers }
        let expected = (items.filter { $0.kind == .directory } + items.filter { $0.kind != .directory }).map(\.title)
        let pane = try XCTUnwrap(layout.preview)
        XCTAssertEqual(pane.name.text, "Papers")
        XCTAssertEqual(pane.details.lines, ["Folder", "\(expected.count) items", "~/Documents"])
        XCTAssertEqual(pane.children.lines, Array(expected.prefix(PreviewPane.childLimit)))
        XCTAssertFalse(pane.thumbnail.isThumbnail, "a folder shows its icon")
        inside(pane.children.frame, pane.frame)
    }

    func testAppPreview() async throws {
        let (layout, _) = try await render(#"{"query":"safari"}"#)
        let pane = try XCTUnwrap(layout.preview)
        XCTAssertEqual(pane.name.text, "Safari")
        XCTAssertEqual(pane.details.lines, ["Application", "Version \(FixturePreviewSource.version)", "com.apple.Safari", "/Applications"])
        XCTAssertFalse(pane.thumbnail.isThumbnail)
        XCTAssertEqual(pane.thumbnail.frame.width, 96, "the large icon")
    }

    func testNoSelectionNoPane() async throws {
        let (layout, _) = try await render(#"{"query":"zzzzqqqq"}"#)
        XCTAssertTrue(layout.previewOn)
        XCTAssertNil(layout.preview)
        // §8.2: the width follows ⌘Y alone, so no results still means the wide panel (pane area empty).
        XCTAssertEqual(layout.panel.width, Double(PanelMetrics.width(preview: true)))
        XCTAssertEqual(layout.panel.height, Double(PanelMetrics.fieldHeight))
    }

    // MARK: timing (a live PanelController with the fixture source)

    func panel(_ text: String, source: FixturePreviewSource, restDelay: TimeInterval = PanelMetrics.previewRestDelay,
               stateFile: URL? = nil) async -> PanelController {
        let controller = SearchController(engine: FixtureEngine(), opener: RecordingOpener(file: dir.appendingPathComponent("a.jsonl")))
        let pc = PanelController(controller: controller, fontFamily: nil, quiet: true, loadIcons: false,
                                 previewSource: source, previewRestDelay: restDelay, stateFile: stateFile)
        pc.show()
        pc.type(text)
        await controller.latest?.value
        return pc
    }

    /// Holding ↓: every move inside the rest delay cancels the pending request, so the run asks for
    /// one thumbnail — the row it stopped on — and none while it was moving.
    func testHoldingDownRequestsAtMostOneThumbnail() async throws {
        let source = FixturePreviewSource()
        let pc = await panel("pdf", source: source)
        let n = pc.controller.hits.count - 1
        XCTAssertGreaterThanOrEqual(n, 5, "has rows to move through")
        XCTAssertTrue(pc.controller.hits.allSatisfy { $0.kind == .file })
        for _ in 0..<n { pc.perform(.moveDown) }
        XCTAssertEqual(source.requests, [], "nothing is requested while the selection moves")
        try await Task.sleep(nanoseconds: UInt64((PanelMetrics.previewRestDelay + 0.3) * 1e9))
        XCTAssertEqual(source.requests, [pc.controller.hits[n].path])
        XCTAssertTrue(pc.preview.showsThumbnail)
    }

    /// A thumbnail that takes a second: the metadata is there at once, a move and a query complete
    /// without waiting for it, and the late image never lands on the row the selection left.
    func testSlowThumbnailDelaysNeitherAMoveNorAQuery() async throws {
        let source = FixturePreviewSource(delay: 1.0)
        let pc = await panel("pdf", source: source, restDelay: 0)
        XCTAssertEqual(source.requests.count, 1, "requested at once (rest delay 0)")
        XCTAssertFalse(pc.preview.showsThumbnail)
        XCTAssertEqual(pc.preview.detailLines.count, 3, "metadata is visible while the thumbnail is pending")

        var t0 = Date()
        pc.perform(.selectDown)
        XCTAssertLessThan(Date().timeIntervalSince(t0), 0.05)
        XCTAssertEqual(pc.controller.selectedIndex, 1)
        t0 = Date()
        pc.type("corsten")
        await pc.controller.latest?.value
        XCTAssertLessThan(Date().timeIntervalSince(t0), 0.5, "the query answered while a thumbnail was pending")
        XCTAssertEqual(pc.controller.hits.map(\.title), ["Corsten_2016_Stimulating-Reef-Recovery.pdf"])

        try await Task.sleep(nanoseconds: 1_300_000_000)
        XCTAssertEqual(pc.preview.hit?.title, "Corsten_2016_Stimulating-Reef-Recovery.pdf")
        XCTAssertTrue(pc.preview.showsThumbnail, "only the current row's thumbnail is shown")
    }

    func testCloudPlaceholderGetsNoThumbnail() async throws {
        let corsten = home + "/Documents/Papers/Corsten_2016_Stimulating-Reef-Recovery.pdf"
        let source = FixturePreviewSource(dataless: [corsten])
        let pc = await panel("corsten", source: source, restDelay: 0)
        XCTAssertEqual(source.requests, [])
        XCTAssertFalse(pc.preview.showsThumbnail)
        XCTAssertEqual(pc.preview.detailLines.last, "~/Documents/Papers", "metadata only")
    }

    func testThumbnailsAreCached() async throws {
        let source = FixturePreviewSource()
        let pc = await panel("pdf", source: source, restDelay: 0)
        pc.perform(.selectDown)
        pc.perform(.selectUp)
        XCTAssertEqual(source.requests, [pc.controller.hits[0].path, pc.controller.hits[1].path], "row 0 again came from the cache")
        XCTAssertTrue(pc.preview.showsThumbnail)
    }

    /// ⌘Y flips the pane and the choice survives a new panel (a restart); a malformed state file
    /// means the default (on) and a reported problem, and is left as it is.
    func testToggleIsPersistedTolerantly() async throws {
        let state = dir.appendingPathComponent("state.json")
        let pc = await panel("corsten", source: FixturePreviewSource(), stateFile: state)
        XCTAssertTrue(pc.previewOn, "on by default")
        XCTAssertFalse(pc.preview.isHidden)
        pc.perform(.togglePreview)
        XCTAssertFalse(pc.previewOn)
        XCTAssertTrue(pc.preview.isHidden)
        XCTAssertEqual(pc.panel.frame.width, PanelMetrics.width)
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: state)) as? [String: Any])
        XCTAssertEqual(saved["preview"] as? Bool, false)
        let again = await panel("corsten", source: FixturePreviewSource(), stateFile: state)
        XCTAssertFalse(again.previewOn, "survives a restart")
        again.perform(.togglePreview)
        XCTAssertEqual(again.panel.frame.width, PanelMetrics.width(preview: true))

        let bytes = Data("{\"preview\": \"yes\"".utf8)
        try bytes.write(to: state)
        let broken = await panel("corsten", source: FixturePreviewSource(), stateFile: state)
        XCTAssertTrue(broken.previewOn)
        XCTAssertEqual(broken.ownProblems.count, 1)
        XCTAssertEqual(try Data(contentsOf: state), bytes)
    }

    // MARK: the real thumbnailer

    func testQuickLookThumbnailsARealPNG() async throws {
        let png = dir.appendingPathComponent("square.png")
        let image = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
            NSColor.systemRed.setFill()
            rect.fill()
            return true
        }
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        try XCTUnwrap(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])).write(to: png)
        let source = QuickLookPreviewSource()
        let facts = source.facts(for: SearchHit(kind: .file, path: png.path, title: "square.png"))
        let bytes = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: png.path)[.size] as? Int)
        XCTAssertEqual(facts.size, Int64(bytes))
        XCTAssertFalse(facts.dataless)

        let done = expectation(description: "thumbnail")
        var result: NSImage?
        _ = source.thumbnail(for: png.path, size: CGSize(width: 128, height: 128), scale: 2) { thumbnail in
            result = thumbnail
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 20)
        guard let thumbnail = result else {
            throw XCTSkip("skipping: the Quick Look thumbnail service returned nothing for a generated PNG on this machine")
        }
        XCTAssertGreaterThan(thumbnail.size.width, 0)
        XCTAssertGreaterThan(thumbnail.size.height, 0)
    }
}
