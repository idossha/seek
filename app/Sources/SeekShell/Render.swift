import AppKit
import SeekAPI

/// `Seek --render panel --state <json> --out <png> [--layout <json>]` (docs/ARCHITECTURE.md §9).
///
/// Builds the real `PanelController` against a `FixtureEngine`, in quiet mode, so the panel is
/// laid out and drawn but never ordered onto a screen. AppKit only lays out views that have a
/// window, which is why the panel exists at all; it simply never comes front. The layout file is
/// the evidence (§12 Rule 0); the PNG is for a human and for pixel reads.
public enum Renderer {
    /// What `--state` selects. Every field is optional.
    public struct State: Decodable {
        public var query: String?
        public var selected: Int?
        public var appearance: String?  // "light" | "dark"; default light
        public var font: String?
        public var status: Status?
        /// Engine problems shown in the footer (§8.9), e.g. a malformed config.
        public var problems: [String]?
        /// §8.14: the preview pane on or off; absent is the app's default, on.
        public var preview: Bool?
        /// §8.15: folders Tab entered, outermost first (`~/…` allowed).
        public var scopes: [String]?
        /// §8.16: titles of fixture items the engine reports as recent, most recent first.
        public var recent: [String]?
        /// §8.2: the visible frame of the screen the panel is summoned on (Cocoa points, bottom-left
        /// origin); absent is `defaultScreen`.
        public var screen: Rect?
        /// §8.20: bundle identifiers the running-app provider reports as running.
        public var running: [String]?
        /// §8.20: the clock row dates are relative to, seconds since 1970; absent is `FixtureEngine.referenceNow`.
        public var now: Double?
        /// §4, §8.20: a fixture title → `typo` or `partial`; other hits are `strict`.
        public var tiers: [String: HitTier]?
        /// §8.18: present opens the action menu on the selected row; `openWith` enters Open With ▸ first,
        /// `trash` Move to Trash's confirmation level (§8.22).
        public var menu: Menu?

        public struct Menu: Decodable {
            public var openWith: Bool?
            public var trash: Bool?
            public var filter: String?
            public var selected: Int?
        }

        public struct Rect: Decodable {
            public var x, y, width, height: Double
            var rect: NSRect { NSRect(x: x, y: y, width: width, height: height) }
        }

        public struct Status: Decodable {
            public var state: IndexState?
            public var fileCount, directoryCount, appCount: Int?
            public var unreadableRoots: [String]?
        }

        var engineStatus: EngineStatus {
            guard let status else { return FixtureEngine.readyStatus }
            let ready = FixtureEngine.readyStatus
            return EngineStatus(
                state: status.state ?? .ready, fileCount: status.fileCount ?? ready.fileCount,
                directoryCount: status.directoryCount ?? ready.directoryCount, appCount: status.appCount ?? ready.appCount,
                lastFullScan: ready.lastFullScan, watching: ready.watching,
                unreadableRoots: status.unreadableRoots ?? [])
        }
    }

    /// A 1440 × 875 pt visible frame (a 1440 × 900 display less the menu bar).
    public static let defaultScreen = NSRect(x: 0, y: 0, width: 1440, height: 875)

    public struct Frame: Codable, Equatable {
        public var x, y, width, height: Double
        init(_ r: NSRect) { (x, y, width, height) = (Double(r.minX), Double(r.minY), Double(r.width), Double(r.height)) }
    }

    public struct Row: Codable {
        public var index: Int
        public var frame: Frame
        public var title: String
        public var subtitle: String
        public var kind: String
        /// `[location, length]` UTF-16 ranges drawn bold, read back from the label.
        public var emphasized: [[Int]]
        public var selected: Bool
        public var titleFrame: Frame
        public var kindFrame: Frame
        /// §8.20: the date column's text and frame, absent for apps and unknown times.
        public var date: String?
        public var dateFrame: Frame?
        /// §8.20: the running dot, drawn only on a running app's row.
        public var running: Bool
        public var runningFrame: Frame?
        /// §8.20: `typo` or `partial` when the row carries a tier mark.
        public var tierMark: String?
        public var tierMarkFrame: Frame?
    }

    /// Everything in top-left-origin points of the panel's content view.
    public struct Layout: Codable {
        public var surface: String
        public var appearance: String
        public var scale: Double
        public var panel: Frame
        /// §8.2: the panel's frame on the screen (Cocoa points, bottom-left origin) and the screen's
        /// visible frame it was laid out against; `window.x + width / 2` is the screen's centre.
        public var window: Frame
        public var screen: Frame?
        public var style: Style
        public var field: Field
        public var totalHits: Int
        public var visibleRowCount: Int
        public var selectedRow: Int?
        public var rows: [Row]
        /// The one sliding selection background (§8.13), nil when nothing is selected.
        public var highlight: Frame?
        public var footer: Footer?
        public var colors: Colors
        /// §8.14: whether the pane is on (it is drawn only with a selected row).
        public var previewOn: Bool
        public var preview: Preview?
        /// §8.15: the scope chip, absent when unscoped.
        public var scope: Scope?
        /// §8.16: the "Recent" label, absent unless the list holds the recents.
        public var recentLabel: Footer?
        /// §8.18: the action menu, absent when closed.
        public var menu: Menu?
        /// §8.21: every token resolved in the panel's appearance.
        public var tokens: [String: String]
        /// Every visible text element: its frame, font family and the font's line height, and the
        /// width its text needs (`intrinsicWidth`) — for "no clipped baselines" with any font.
        public var texts: [TextBox]

        public struct Menu: Codable {
            public var frame: Frame
            public var header: String
            public var filter: String
            public var depth: Int
            public var selected: Int?
            public var items: [MenuItem]
        }
        public struct MenuItem: Codable {
            public var title: String
            public var frame: Frame
            public var selected: Bool
        }
        public struct TextBox: Codable {
            public var name: String
            public var text: String
            public var frame: Frame
            public var fontFamily: String
            public var lineHeight: Double
            public var intrinsicWidth: Double
        }

        public struct Preview: Codable {
            public var frame: Frame
            public var thumbnail: Thumbnail
            public var name: Footer
            public var details: Lines
            public var children: Lines
        }
        public struct Thumbnail: Codable {
            /// The image view's box; the image is drawn aspect-fit and centred inside it.
            public var frame: Frame
            /// The shown image's size in points; `isThumbnail` false means an icon is shown.
            public var imageWidth, imageHeight: Double
            public var isThumbnail: Bool
        }
        public struct Lines: Codable {
            public var frame: Frame
            public var lines: [String]
        }
        public struct Scope: Codable {
            public var frame: Frame
            public var text: String
            /// The innermost folder, `~`-abbreviated — also the chip's tooltip.
            public var path: String
            public var tooltip: String
            public var depth: Int
        }

        public struct Style: Codable {
            public var borderless, nonactivating, floating, allSpaces, fullScreenAuxiliary: Bool
            public var cornerRadius: Double
            public var panelInstances: Int
        }
        public struct Field: Codable {
            public var frame: Frame
            public var text: String
            public var fontFamily: String
            public var fontSize: Double
            public var placeholder: String
        }
        public struct Footer: Codable {
            public var frame: Frame
            public var text: String
        }
        /// sRGB `#RRGGBB` (`#RRGGBBAA` when translucent), resolved in the rendered appearance. `backgroundSample` is read from the
        /// bitmap (the vibrancy material has no single colour to resolve).
        public struct Colors: Codable {
            public var text, secondaryText, selection, selectedText, backgroundSample: String
        }
    }

    public static let surfaces = ["panel"]

    /// Parses `--render` arguments, renders, writes the files. Returns the process exit code.
    @MainActor
    public static func run(_ args: [String]) async -> Int32 {
        func value(_ flag: String) -> String? {
            args.firstIndex(of: flag).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
        }
        guard let surface = value("--render"), surfaces.contains(surface) else {
            Log.write("--render needs a surface: \(surfaces.joined(separator: ", "))")
            return 64
        }
        guard let out = value("--out") else {
            Log.write("--render needs --out <png>")
            return 64
        }
        let state: State
        do {
            state = try JSONDecoder().decode(State.self, from: Data((value("--state") ?? "{}").utf8))
        } catch {
            Log.write("--state is not valid: \(error)")
            return 65
        }
        do {
            let (png, layout) = try await render(state)
            try write(png, to: out)
            if let path = value("--layout") {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                try write(try encoder.encode(layout), to: path)
            }
            return 0
        } catch {
            Log.write("render failed: \(error)")
            return 1
        }
    }

    private static func write(_ data: Data, to path: String) throws {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    /// Renders the panel for `state`; returns PNG bytes and the layout read back from the views.
    @MainActor
    public static func render(_ state: State) async throws -> (png: Data, layout: Layout) {
        let items = FixtureEngine.items(home: NSHomeDirectory())
        let recent = (state.recent ?? []).compactMap { title in items.first { $0.title == title }?.path }
        let engine = FixtureEngine(status: state.engineStatus, problems: state.problems ?? [], recent: recent,
                                   tiers: state.tiers ?? [:])
        // The fixture's paths are fictional: every one "exists", so Move to Trash is drawn where §8.22 offers it.
        let controller = SearchController(engine: engine, opener: RecordingOpener(
            file: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("seek-render-unused.jsonl")),
            indexRoots: { engine.indexRoots }, exists: { _ in true })
        let now = state.now.map { Date(timeIntervalSince1970: $0) } ?? FixtureEngine.referenceNow
        let panelController = PanelController(
            controller: controller, fontFamily: state.font, quiet: true, loadIcons: false,
            previewSource: FixturePreviewSource(), previewRestDelay: 0, previewOn: state.preview ?? true,
            screenFrame: { state.screen?.rect ?? defaultScreen },
            runningApps: FixtureRunningApps(Set(state.running ?? [])), now: { now })
        let dark = state.appearance == "dark"
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua) ?? NSAppearance.currentDrawing()
        panelController.panel.appearance = appearance
        // Blend in sRGB whatever display is attached: a window draws in its screen's profile, and a
        // translucent colour composited under a monitor's own tone curve lands a few steps away from the
        // same blend in sRGB — the layout file's colours would then depend on which display is plugged in.
        panelController.panel.colorSpace = .sRGB

        for scope in state.scopes ?? [] {
            controller.enter(scope: scope.hasPrefix("~/") ? NSHomeDirectory() + scope.dropFirst() : scope)
        }
        panelController.type(state.query ?? "")
        await controller.latest?.value
        if let selected = state.selected { controller.select(selected) }
        panelController.show()
        await controller.latest?.value  // show() asks an empty box for its recents again
        await panelController.preview.listing?.value
        if let menu = state.menu, controller.toggleMenu() {
            if menu.openWith == true,
               let index = controller.menu?.items.firstIndex(where: { $0.action == .openWithMenu }) {
                controller.selectMenuItem(index)
                controller.runMenuItem()
            }
            if menu.trash == true, let index = controller.menu?.items.firstIndex(where: { $0.action == .trashMenu }) {
                controller.selectMenuItem(index)
                controller.runMenuItem()
            }
            if let filter = menu.filter { controller.setMenuFilter(filter) }
            if let selected = menu.selected { controller.menuMove(by: selected - (controller.menu?.selected ?? 0)) }
            panelController.reload()
        }

        let view = panelController.root
        panelController.panel.layoutIfNeeded()
        view.layoutSubtreeIfNeeded()
        panelController.table.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard let raw = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw RenderError("could not create a bitmap")
        }
        view.cacheDisplay(in: view.bounds, to: raw)
        // The cache is in the display's profile; convert so PNG bytes are sRGB and comparable with
        // the sRGB colours the layout file reports.
        guard let rep = raw.converting(to: .sRGB, renderingIntent: .default) else {
            throw RenderError("could not convert the bitmap to sRGB")
        }
        guard let png = rep.representation(using: .png, properties: [:]) else { throw RenderError("could not encode PNG") }
        let layout = snapshot(panelController, appearance: appearance, dark: dark, rep: rep)
        panelController.hide()
        return (png, layout)
    }

    @MainActor
    static func snapshot(_ pc: PanelController, appearance: NSAppearance, dark: Bool, rep: NSBitmapImageRep) -> Layout {
        let root = pc.root
        let scale = Double(rep.pixelsWide) / Double(root.bounds.width)
        let table = pc.table
        let visible = table.rows(in: table.visibleRect)
        var rows: [Row] = []
        var texts: [Layout.TextBox] = []
        for index in visible.location..<(visible.location + visible.length) {
            guard let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false) as? ResultCellView else { continue }
            func inRoot(_ v: NSView) -> Frame { Frame(cell.convert(v.frame, to: root)) }
            let dated = !cell.dateLabel.stringValue.isEmpty
            rows.append(Row(
                index: index, frame: Frame(table.convert(table.rect(ofRow: index), to: root)),
                title: cell.title.stringValue, subtitle: cell.subtitle.stringValue, kind: cell.kindLabel.stringValue,
                emphasized: cell.emphasisedRanges, selected: table.isRowSelected(index),
                titleFrame: inRoot(cell.title), kindFrame: inRoot(cell.kindLabel),
                date: dated ? cell.dateLabel.stringValue : nil, dateFrame: dated ? inRoot(cell.dateLabel) : nil,
                running: !cell.runningDot.isHidden, runningFrame: cell.runningDot.isHidden ? nil : inRoot(cell.runningDot),
                tierMark: cell.tierMark.isHidden ? nil : cell.tier?.rawValue,
                tierMarkFrame: cell.tierMark.isHidden ? nil : inRoot(cell.tierMark)))
            for (name, label) in [("row.title", cell.title), ("row.subtitle", cell.subtitle), ("row.kind", cell.kindLabel),
                                  ("row.date", cell.dateLabel)] where !label.stringValue.isEmpty {
                texts.append(textBox(name, label, root))
            }
        }
        func hex(_ color: NSColor) -> String {
            var resolved = color
            appearance.performAsCurrentDrawingAppearance { resolved = color.usingColorSpace(.sRGB) ?? color }
            return Renderer.hex(resolved)
        }
        // A pixel inside the panel but outside every control and the rounded corner: the field's left margin.
        var px = [Int](repeating: 0, count: 4)
        rep.getPixel(&px, atX: Int(6 * scale), y: Int(PanelMetrics.fieldHeight / 2 * scale))
        let sample = String(format: "#%02X%02X%02X", px[0], px[1], px[2])
        let fieldFont = pc.field.font ?? .systemFont(ofSize: PanelMetrics.fieldFontSize)
        let p = pc.panel
        texts.append(textBox("field", pc.field, root, text: pc.field.stringValue.isEmpty ? (pc.field.placeholderString
            ?? pc.field.placeholderAttributedString?.string ?? "") : pc.field.stringValue))
        let others: [(String, NSTextField)] = [("footer", pc.footer), ("recent", pc.recentLabel), ("chip", pc.chip.label),
                                                ("preview.name", pc.preview.name), ("preview.details", pc.preview.details),
                                                ("menu.header", pc.menuView.header)]
            + pc.menuView.labels.map { ("menu.item", $0) }
        for (name, label) in others where !label.isHiddenOrHasHiddenAncestor && !label.stringValue.isEmpty {
            texts.append(textBox(name, label, root))
        }
        let menu: Layout.Menu? = pc.menuView.isHidden ? nil : pc.controller.menu.map { m in
            .init(frame: Frame(pc.menuView.frame), header: pc.menuView.header.stringValue, filter: m.filter, depth: m.depth,
                  selected: m.selected,
                  items: pc.menuView.titles.enumerated().map { i, title in
                      .init(title: title, frame: Frame(pc.menuView.convert(pc.menuView.rowFrame(i), to: root)),
                            selected: i == m.selected)
                  })
        }
        return Layout(
            surface: "panel", appearance: dark ? "dark" : "light", scale: scale,
            panel: Frame(root.bounds), window: Frame(pc.panel.frame), screen: pc.visibleFrame.map { Frame($0) },
            style: .init(
                borderless: p.styleMask.contains(.borderless) && !p.styleMask.contains(.titled),
                nonactivating: p.styleMask.contains(.nonactivatingPanel), floating: p.isFloatingPanel && p.level == .floating,
                allSpaces: p.collectionBehavior.contains(.canJoinAllSpaces),
                fullScreenAuxiliary: p.collectionBehavior.contains(.fullScreenAuxiliary),
                cornerRadius: Double(root.layer?.cornerRadius ?? 0), panelInstances: PanelController.instancesCreated),
            field: .init(frame: Frame(pc.field.frame), text: pc.field.stringValue,
                         fontFamily: fieldFont.familyName ?? fieldFont.fontName, fontSize: Double(fieldFont.pointSize),
                         placeholder: pc.field.placeholderAttributedString?.string ?? pc.field.placeholderString ?? ""),
            totalHits: pc.controller.hits.count, visibleRowCount: rows.count, selectedRow: pc.controller.selectedIndex,
            rows: rows,
            highlight: pc.highlight.isHidden ? nil : Frame(table.convert(pc.highlight.frame, to: root)),
            footer: pc.footer.isHidden ? nil : .init(frame: Frame(pc.footer.frame), text: pc.footer.stringValue),
            colors: .init(
                text: hex(Palette[.text]), secondaryText: hex(Palette[.secondaryText]), selection: hex(Palette[.selection]),
                selectedText: hex(Palette[.accentForeground]), backgroundSample: sample),
            previewOn: pc.previewOn, preview: pc.preview.isHidden ? nil : previewLayout(pc),
            scope: pc.chip.isHidden ? nil : .init(
                frame: Frame(pc.chip.frame), text: pc.chip.label.stringValue,
                path: DisplayText.abbreviate(pc.controller.scope ?? ""), tooltip: pc.chip.toolTip ?? "",
                depth: pc.controller.scopes.count),
            recentLabel: pc.recentLabel.isHidden ? nil : .init(frame: Frame(pc.recentLabel.frame), text: pc.recentLabel.stringValue),
            menu: menu,
            tokens: Dictionary(uniqueKeysWithValues: Token.allCases.map { ($0.rawValue, hex(Palette[$0])) }),
            texts: texts)
    }

    @MainActor
    static func textBox(_ name: String, _ label: NSTextField, _ root: NSView, text: String? = nil) -> Layout.TextBox {
        // An attributed title carries its font in the string, not in the label.
        let attributed = label.attributedStringValue
        let font = (attributed.length > 0 ? attributed.attribute(.font, at: 0, effectiveRange: nil) as? NSFont : nil)
            ?? label.font ?? .systemFont(ofSize: NSFont.systemFontSize)
        return .init(name: name, text: text ?? label.stringValue, frame: Frame(label.superview?.convert(label.frame, to: root) ?? label.frame),
                     fontFamily: font.familyName ?? font.fontName,
                     lineHeight: Double(ceil(NSLayoutManager().defaultLineHeight(for: font))),
                     intrinsicWidth: Double(label.intrinsicContentSize.width))
    }

    @MainActor
    static func previewLayout(_ pc: PanelController) -> Layout.Preview {
        let pane = pc.preview
        func inRoot(_ view: NSView) -> Frame { Frame(pane.convert(view.frame, to: pc.root)) }
        let size = pane.image.image?.size ?? .zero
        return .init(
            frame: Frame(pane.frame),
            thumbnail: .init(frame: inRoot(pane.image), imageWidth: Double(size.width), imageHeight: Double(size.height),
                             isThumbnail: pane.showsThumbnail),
            name: .init(frame: inRoot(pane.name), text: pane.name.stringValue),
            details: .init(frame: inRoot(pane.details), lines: pane.detailLines),
            children: .init(frame: inRoot(pane.children), lines: pane.childNames))
    }

    public static func hex(_ color: NSColor) -> String {
        let c = color.usingColorSpace(.sRGB) ?? color
        func byte(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        let rgb = String(format: "#%02X%02X%02X", byte(c.redComponent), byte(c.greenComponent), byte(c.blueComponent))
        return c.alphaComponent < 1 ? rgb + String(format: "%02X", byte(c.alphaComponent)) : rgb
    }
}

struct RenderError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
