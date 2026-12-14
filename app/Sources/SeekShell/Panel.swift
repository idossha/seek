import AppKit
import SeekAPI
import UniformTypeIdentifiers

/// Fixed metrics of the panel (docs/ARCHITECTURE.md §8.2–8.3). `--render` reports what they
/// produce; tests assert on the report, not on these constants.
public enum PanelMetrics {
    public static let width: CGFloat = 760
    public static let fieldHeight: CGFloat = 54
    public static let rowHeight: CGFloat = 40
    public static let maxVisibleRows = 9
    public static let listInset: CGFloat = 6
    public static let footerHeight: CGFloat = 26
    public static let cornerRadius: CGFloat = 12
    public static let fieldFontSize: CGFloat = 22
    public static let titleFontSize: CGFloat = 13.5
    public static let detailFontSize: CGFloat = 11
    /// §8.13: the highlight slide and the scroll that follows it; moves arriving faster than this snap.
    public static let moveDuration: TimeInterval = 0.12
    /// §8.13: the panel's grow/shrink when the result count changes.
    public static let resizeDuration: TimeInterval = 0.1
    /// §8.14: the preview pane right of the list; the list column keeps `width`.
    public static let previewWidth: CGFloat = 300
    /// §8.16: the "Recent" label above the list on an empty box.
    public static let recentHeight: CGFloat = 22
    /// §8.15: the scope chip's widest extent; longer folder names truncate in the middle.
    public static let chipMaxWidth: CGFloat = 220
    /// §8.14: the selection rests this long before a thumbnail or folder listing is asked for.
    public static let previewRestDelay: TimeInterval = 0.15

    /// With the preview pane shown the list area is always nine rows tall, so the pane has room
    /// and the panel does not change height as the result count changes.
    public static func height(rows: Int, footer: Bool, recents: Bool = false, preview: Bool = false) -> CGFloat {
        let listRows = preview ? maxVisibleRows : rows
        let list = rows > 0 ? 1 + 2 * listInset + (recents ? recentHeight : 0) + CGFloat(listRows) * rowHeight : 0
        return fieldHeight + list + (footer ? 1 + footerHeight : 0)
    }

    public static func width(preview: Bool) -> CGFloat { width + (preview ? previewWidth : 0) }
}

/// Text the shell derives from `EngineStatus` and paths. Presentation only — no result is computed here.
public enum DisplayText {
    public static func abbreviate(_ path: String, home: String = NSHomeDirectory()) -> String {
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    public static func parent(of path: String, home: String = NSHomeDirectory()) -> String {
        abbreviate((path as NSString).deletingLastPathComponent, home: home)
    }

    public static func kind(_ kind: ItemKind) -> String {
        switch kind {
        case .app: return "Application"
        case .directory: return "Folder"
        case .file: return "File"
        }
    }

    /// The preview pane's modification date (§8.14), in the user's locale.
    public static func date(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .shortened) }

    /// "PDF document", from the name's extension through the system's type table (no disk access).
    public static func fileKind(_ name: String) -> String {
        let ext = (name as NSString).pathExtension
        return ext.isEmpty ? "Document" : UTType(filenameExtension: ext)?.localizedDescription ?? "Document"
    }

    /// The scope chip's text: the folder's name ("/" for the root).
    public static func folderName(_ path: String) -> String {
        path == "/" ? "/" : (path as NSString).lastPathComponent
    }

    public static func summary(_ status: EngineStatus) -> String {
        let counts = "\(status.fileCount.formatted()) files · \(status.directoryCount.formatted()) folders · "
            + "\(status.appCount.formatted()) apps"
        switch status.state {
        case .ready: return "Ready — " + counts
        case .scanning: return "Indexing — " + counts + " so far"
        case .empty: return "Index empty"
        }
    }

    /// §8.2, §8.9: the footer exists only when the index is not `ready`, cannot read somewhere, or
    /// the engine reports a problem (a malformed config, an unreadable frecency file).
    public static func footer(_ status: EngineStatus, problems: [String] = [], home: String = NSHomeDirectory()) -> String? {
        var parts: [String] = []
        if status.state != .ready { parts.append(summary(status)) }
        if let unreadable = unreadable(status, home: home) {
            parts.append("\(unreadable) — grant Full Disk Access to include them")
        }
        parts += problems
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// "Can't read ~/Documents, ~/Desktop", or nil when every root was readable (§8.9).
    public static func unreadable(_ status: EngineStatus, home: String = NSHomeDirectory()) -> String? {
        guard !status.unreadableRoots.isEmpty else { return nil }
        return "Can't read " + status.unreadableRoots.map { abbreviate($0, home: home) }.joined(separator: ", ")
    }
}

/// Field and row fonts from an injectable family name; nil or an unknown family is the system font.
struct Fonts {
    let family: String?
    func regular(_ size: CGFloat) -> NSFont {
        family.flatMap { NSFont(name: $0, size: size) ?? NSFontManager.shared.font(
            withFamily: $0, traits: [], weight: 5, size: size) } ?? .systemFont(ofSize: size)
    }
    func bold(_ size: CGFloat) -> NSFont { NSFontManager.shared.convert(regular(size), toHaveTrait: .boldFontMask) }
}

/// Borderless panels refuse key status by default; the field needs it to receive typing.
final class SeekPanel: NSPanel {
    /// Returns false when the key is not consumed (Backspace with text), so the field gets it.
    var onKey: ((KeyAction) -> Bool)?
    /// §8.18: while the action menu is open, typed characters filter it instead of reaching the field.
    var onMenuText: ((String) -> Bool)?
    override var canBecomeKey: Bool { true }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            if let action = KeyMap.action(
                keyCode: event.keyCode, characters: event.charactersIgnoringModifiers, modifiers: event.modifierFlags),
               onKey?(action) == true {
                return
            }
            let mods = event.modifierFlags.intersection([.command, .control])
            if mods.isEmpty, let text = event.characters, onMenuText?(text) == true { return }
        }
        super.sendEvent(event)
    }
}

class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// The one selection background (§8.13): a single view behind the rows that slides to the selected
/// row's frame. It draws rather than only setting a layer colour, so `--render`'s `cacheDisplay`
/// captures it like the live panel shows it.
final class SelectionHighlight: NSView {
    var color: NSColor? { didSet { needsDisplay = true } }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        guard let color else { return }
        color.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: PanelMetrics.listInset, dy: 0), xRadius: 6, yRadius: 6).fill()
    }
}

/// The folder-scope breadcrumb at the left of the field (§8.15): the innermost folder's name on a
/// rounded fill; the full `~` path is its tooltip.
final class ChipView: NSView {
    let label = NSTextField(labelWithString: "")
    var fill: NSColor? { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.lineBreakMode = .byTruncatingMiddle
        label.alignment = .center
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        guard let fill else { return }
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }

    override func layout() {
        super.layout()
        let h = ceil(label.intrinsicContentSize.height)
        label.frame = NSRect(x: 8, y: (bounds.height - h) / 2, width: bounds.width - 16, height: h)
    }
}

/// §8.20: the running-app dot and the tier marks — a filled dot, or a short bar.
final class MarkView: NSView {
    enum Shape { case dot, bar }
    var shape = Shape.dot { didSet { needsDisplay = true } }
    var color: NSColor? { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        guard let color else { return }
        color.setFill()
        switch shape {
        case .dot: NSBezierPath(ovalIn: bounds).fill()
        case .bar: NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        }
    }
}

final class ResultCellView: NSTableCellView {
    let icon = NSImageView()
    let title = NSTextField(labelWithString: "")
    let subtitle = NSTextField(labelWithString: "")
    let kindLabel = NSTextField(labelWithString: "")
    /// §8.20: `SearchHit.modified` as `RowDate` text, under the kind; empty for apps and unknown times.
    let dateLabel = NSTextField(labelWithString: "")
    let runningDot = MarkView()
    let tierMark = MarkView()
    private(set) var path = ""
    private(set) var tier: HitTier?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        // §8.19: the drag image is the icon and the name (NSTableCellView's dragging components).
        imageView = icon
        textField = title
        for mark in [runningDot, tierMark] {
            mark.isHidden = true
            addSubview(mark)
        }
        dateLabel.alignment = .right
        for label in [title, subtitle, kindLabel, dateLabel] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            label.cell?.truncatesLastVisibleLine = true
            addSubview(label)
        }
        subtitle.lineBreakMode = .byTruncatingMiddle
        kindLabel.alignment = .right
        icon.imageScaling = .scaleProportionallyUpOrDown
        addSubview(icon)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        let w = bounds.width, inset = PanelMetrics.listInset + 10
        icon.frame = NSRect(x: inset, y: (bounds.height - 26) / 2, width: 26, height: 26)
        // §8.20: the dot left of the icon, the tier mark on the icon's top-right corner — both left of
        // the title's x, so neither moves the title.
        runningDot.frame = NSRect(x: inset - 8, y: (bounds.height - 6) / 2, width: 6, height: 6)
        tierMark.frame = tier == .partial
            ? NSRect(x: icon.frame.maxX - 6, y: icon.frame.minY, width: 10, height: 4)
            : NSRect(x: icon.frame.maxX - 5, y: icon.frame.minY - 2, width: 8, height: 8)
        let textX = inset + 36
        let dated = !dateLabel.stringValue.isEmpty
        kindLabel.frame = NSRect(x: w - inset - 80, y: dated ? 4 : 12, width: 80, height: 16)
        dateLabel.frame = NSRect(x: w - inset - 80, y: 21, width: 80, height: 15)
        // The 24 pt gap left of the kind column stays empty: tests sample the selection colour there.
        title.frame = NSRect(x: textX, y: 3, width: w - textX - inset - 104, height: 18)
        subtitle.frame = NSRect(x: textX, y: 21, width: w - textX - inset - 104, height: 15)
    }

    /// - Parameters: running: §8.20, the provider's answer for an app row; date: `RowDate` text or nil.
    func configure(_ hit: SearchHit, selected: Bool, fonts: Fonts, icons: IconCache?, theme: Theme,
                   running: Bool = false, date: String? = nil) {
        path = hit.path
        tier = hit.tier
        let primary = selected ? theme[.accentForeground] : theme[.text]
        let secondary = selected ? theme.selectedSecondary : theme[.secondaryText]
        runningDot.isHidden = !running
        runningDot.color = selected ? theme[.accentForeground] : theme[.running]
        tierMark.isHidden = hit.tier != .typo && hit.tier != .partial
        tierMark.shape = hit.tier == .partial ? .bar : .dot
        tierMark.color = selected ? theme[.accentForeground] : theme[.tierMark]
        dateLabel.stringValue = date ?? ""
        dateLabel.font = fonts.regular(PanelMetrics.detailFontSize)
        dateLabel.textColor = secondary
        needsLayout = true
        title.attributedStringValue = Self.emphasised(hit, fonts: fonts, color: primary)
        subtitle.stringValue = DisplayText.parent(of: hit.path)
        subtitle.font = fonts.regular(PanelMetrics.detailFontSize)
        subtitle.textColor = secondary
        kindLabel.stringValue = DisplayText.kind(hit.kind)
        kindLabel.font = fonts.regular(PanelMetrics.detailFontSize)
        kindLabel.textColor = secondary
        icon.image = icons?.icon(for: hit) { [weak self] image in
            if self?.path == hit.path { self?.icon.image = image }
        } ?? IconCache.placeholder(hit.kind)
    }

    /// §8.3: the characters at `titleMatches` (UTF-16 offsets) are set bold; nothing else is.
    static func emphasised(_ hit: SearchHit, fonts: Fonts, color: NSColor) -> NSAttributedString {
        let text = NSMutableAttributedString(string: hit.title, attributes: [
            .font: fonts.regular(PanelMetrics.titleFontSize), .foregroundColor: color,
        ])
        let length = (hit.title as NSString).length
        let bold = fonts.bold(PanelMetrics.titleFontSize)
        for offset in hit.titleMatches where offset >= 0 && offset < length {
            text.addAttribute(.font, value: bold, range: NSRange(location: offset, length: 1))
        }
        return text
    }

    /// The emphasised ranges as drawn, read back from the label (for `--render --layout`).
    var emphasisedRanges: [[Int]] {
        var ranges: [[Int]] = []
        let text = title.attributedStringValue
        text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if let font = value as? NSFont, font.fontDescriptor.symbolicTraits.contains(.bold) {
                ranges.append([range.location, range.length])
            }
        }
        return ranges
    }
}

/// Icons load off the main thread and are cached by path; a row shows a kind placeholder until
/// its icon arrives and never waits for it (§8.3).
public final class IconCache {
    private let cache = NSCache<NSString, NSImage>()
    private let queue = DispatchQueue(label: "dev.seek.icons", qos: .utility)

    public init() {}

    static func placeholder(_ kind: ItemKind) -> NSImage {
        switch kind {
        case .app: return NSWorkspace.shared.icon(for: .applicationBundle)
        case .directory: return NSWorkspace.shared.icon(for: .folder)
        case .file: return NSWorkspace.shared.icon(for: .data)
        }
    }

    /// Returns the cached icon, or a placeholder now and the real icon later via `ready` (main thread).
    func icon(for hit: SearchHit, ready: @escaping (NSImage) -> Void) -> NSImage {
        let key = hit.path as NSString
        if let cached = cache.object(forKey: key) { return cached }
        queue.async { [cache] in
            let image = NSWorkspace.shared.icon(forFile: hit.path)
            cache.setObject(image, forKey: key)
            DispatchQueue.main.async { ready(image) }
        }
        return IconCache.placeholder(hit.kind)
    }
}

/// The one panel: created once, shown and hidden, never rebuilt per summon (§8.2).
@MainActor
public final class PanelController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate,
    NSWindowDelegate, DragOutSink
{
    public nonisolated(unsafe) static var instancesCreated = 0

    public let controller: SearchController
    let panel: SeekPanel
    let root = FlippedView()
    let background = NSVisualEffectView()
    /// §8.21: the theme's surface over the blur (transparent for `system`).
    let surface = FillView()
    let field = NSTextField()
    let fieldRule = FillView()
    let scroll = NSScrollView()
    let table = NSTableView()
    let highlight = SelectionHighlight()
    let footerRule = FillView()
    let footer = NSTextField(labelWithString: "")
    /// §8.15: the scope breadcrumb, hidden when unscoped.
    let chip = ChipView()
    /// §8.16: "Recent", shown above the list when it holds the engine's recents.
    let recentLabel = NSTextField(labelWithString: "Recent")
    /// §8.14: the pane and the rule between it and the list.
    let preview: PreviewPane
    let previewRule = FillView()
    /// §8.18: the ⌘K menu, shown while `controller.menu` is non-nil.
    let menuView = ActionMenuView()
    /// §8.21: every colour the panel draws comes from here.
    public let theme: Theme
    /// §8.20: whether an app row's app is running, and the clock row dates are relative to.
    let runningApps: RunningApps
    let now: () -> Date
    /// §8.19: the hit being dragged out (nil when no drag), and whether focus left during it.
    public private(set) var draggedHit: SearchHit?
    private var resignedDuringDrag = false
    let fonts: Fonts
    let quiet: Bool
    let icons: IconCache?
    public private(set) var isShown = false
    public private(set) var footerText: String?
    /// The shell's own problems (a hotkey that could not be parsed or registered), after the engine's.
    var shellProblems: [String] = []
    /// §8.14: whether the preview pane is on (⌘Y), persisted in `stateFile`; on by default.
    public private(set) var previewOn: Bool
    let stateFile: URL?
    private(set) var stateProblem: String?
    /// Problems of the panel's own state files (`state.json`, the search history), after the shell's.
    var ownProblems: [String] { [stateProblem, controller.historyProblem].compactMap { $0 } }
    /// §8.2, §8.14: the panel is the wide size — a function of ⌘Y alone, never of the results — when the
    /// pane is on and the wide size fits the screen's visible frame; otherwise it is 760 pt with no pane.
    var previewWide: Bool {
        previewOn && (visibleFrame.map { $0.width >= PanelMetrics.width(preview: true) } ?? true)
    }
    /// The pane is drawn: the panel is wide and a row is selected (with none, its area stays empty).
    var previewShown: Bool { previewWide && controller.selectedHit != nil }
    /// §8.2: the visible frame of the screen under the pointer, read at each summon; the panel's
    /// horizontal centre is its centre. Injected by `--render` and tests; nil in quiet mode unless injected.
    let screenFrame: () -> NSRect?
    public private(set) var visibleFrame: NSRect?
    /// Runs at the start of every summon, inside the timed span (the shell re-checks Full Disk Access).
    public var onSummon: (() -> Void)?
    /// The last summon's handler-to-front time (§10 #4); in quiet mode up to, not including, `orderFront`.
    public private(set) var lastSummonMilliseconds: Double?

    /// §8.13: false in quiet mode and `--render`, so the layout file reports final frames.
    let animates: Bool
    /// Read on every move, so toggling Reduce Motion takes effect without a relaunch (§8.13).
    var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    var motion: Bool { animates && !reduceMotion() }
    /// Test seams (§8.13): full list rebuilds, cell configurations, and animations started.
    private(set) var fullReloads = 0
    private(set) var cellConfigurations = 0
    private(set) var animationsStarted = 0
    /// The hits and selection the table currently shows; a change of hits is the only full reload.
    private var shownHits: [SearchHit] = []
    private var shownSelection: Int?
    private var lastMove: TimeInterval = -.infinity
    /// Where an in-flight scroll animation is heading, so a move during it measures from there.
    private var scrollTarget: CGFloat = 0
    private var scrollEnds: TimeInterval = -.infinity

    /// - Parameters:
    ///   - quiet: never order the panel front or make it key (`SEEK_QUIET=1`, `--render`).
    ///   - loadIcons: false in `--render`, so the image never depends on what exists on disk.
    ///   - animates: slide, animated scroll and resize (§8.13); defaults to `!quiet`.
    ///   - previewSource: the pane's facts and thumbnails (§8.14); the app passes
    ///     `QuickLookPreviewSource`, tests and `--render` the deterministic fixture.
    ///   - stateFile: `state.json` (§3), where ⌘Y's choice persists; nil keeps it in memory.
    public init(controller: SearchController, fontFamily: String?, quiet: Bool, loadIcons: Bool = true,
                animates: Bool? = nil, previewSource: PreviewSource = FixturePreviewSource(),
                previewRestDelay: TimeInterval = PanelMetrics.previewRestDelay, stateFile: URL? = nil,
                previewOn: Bool? = nil, screenFrame: (() -> NSRect?)? = nil, theme: Theme = Theme(name: .system),
                runningApps: RunningApps? = nil, now: @escaping () -> Date = Date.init) {
        PanelController.instancesCreated += 1
        self.controller = controller
        self.theme = theme
        self.runningApps = runningApps ?? FixtureRunningApps()
        self.now = now
        let fonts = Fonts(family: fontFamily)
        self.fonts = fonts
        self.quiet = quiet
        self.animates = animates ?? !quiet
        let icons = loadIcons ? IconCache() : nil
        self.icons = icons
        self.stateFile = stateFile
        self.screenFrame = screenFrame ?? (quiet ? { nil } : {
            let mouse = NSEvent.mouseLocation
            return (NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main)?.visibleFrame
        })
        let state = StateFile.load(ShellState.self, from: stateFile, what: "app state")
        stateProblem = state.problem
        self.previewOn = previewOn ?? state.value?.preview ?? true
        preview = PreviewPane(source: previewSource, engine: controller.engine, icons: icons, fonts: fonts,
                              restDelay: previewRestDelay, theme: theme)
        panel = SeekPanel(
            contentRect: NSRect(x: 0, y: 0, width: PanelMetrics.width, height: PanelMetrics.fieldHeight),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        super.init()
        build()
        controller.onUpdate = { [weak self] in self?.reload() }
        self.runningApps.onChange = { [weak self] in self?.reconfigureVisibleRows() }
        reload()
    }

    private func build() {
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.onKey = { [weak self] action in self?.perform(action) ?? false }
        panel.onMenuText = { [weak self] text in self?.typeIntoMenu(text) ?? false }
        panel.appearance = theme.appearance

        root.wantsLayer = true
        root.layer?.cornerRadius = PanelMetrics.cornerRadius
        root.layer?.masksToBounds = true
        panel.contentView = root

        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.autoresizingMask = [.width, .height]
        root.addSubview(background)
        surface.color = theme[.surface].withAlphaComponent(theme.surfaceOpacity)
        surface.autoresizingMask = [.width, .height]
        surface.isHidden = theme.surfaceOpacity == 0
        root.addSubview(surface)

        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = fonts.regular(PanelMetrics.fieldFontSize)
        field.textColor = theme[.text]
        setPlaceholder("Search apps, folders and files")
        field.cell?.usesSingleLineMode = true
        field.cell?.lineBreakMode = .byTruncatingHead
        field.delegate = self
        root.addSubview(field)

        for rule in [fieldRule, footerRule] {
            rule.color = theme[.separator]
            root.addSubview(rule)
        }

        let column = NSTableColumn(identifier: .init("hit"))
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.rowHeight = PanelMetrics.rowHeight
        table.intercellSpacing = .zero
        table.refusesFirstResponder = true
        table.focusRingType = .none
        // §8.13: rows draw no selection; the one `highlight` behind them does.
        table.selectionHighlightStyle = .none
        highlight.color = theme[.selection]
        table.addSubview(highlight, positioned: .below, relativeTo: nil)
        highlight.isHidden = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.doubleAction = #selector(doubleClicked)
        // §8.19: rows drag out to other apps as file URLs; a plain click still selects.
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.verticalMotionCanBeginDrag = true
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        root.addSubview(scroll)

        footer.font = fonts.regular(PanelMetrics.detailFontSize)
        footer.textColor = theme[.secondaryText]
        footer.lineBreakMode = .byTruncatingTail
        root.addSubview(footer)

        chip.label.font = fonts.regular(PanelMetrics.titleFontSize)
        chip.label.textColor = theme[.text]
        chip.fill = theme[.raisedSurface]
        chip.isHidden = true
        root.addSubview(chip)
        recentLabel.font = fonts.bold(PanelMetrics.detailFontSize)
        recentLabel.textColor = theme[.secondaryText]
        recentLabel.isHidden = true
        root.addSubview(recentLabel)
        previewRule.color = theme[.separator]
        root.addSubview(previewRule)
        root.addSubview(preview)
        preview.image.drag = self
        menuView.fonts = fonts
        menuView.theme = theme
        menuView.isHidden = true
        menuView.onClick = { [weak self] index in
            self?.controller.selectMenuItem(index)
            self?.perform(.open)
        }
        root.addSubview(menuView)
    }

    /// The field's placeholder in the theme's placeholder colour and the field's font.
    private func setPlaceholder(_ text: String) {
        guard field.placeholderAttributedString?.string != text else { return }
        field.placeholderAttributedString = NSAttributedString(string: text, attributes: [
            .foregroundColor: theme[.placeholder], .font: fonts.regular(PanelMetrics.fieldFontSize),
        ])
    }

    /// §8.20: the cell's adornments, asked of the providers here so the cell decides nothing.
    private func configure(_ cell: ResultCellView, row: Int) {
        let hit = shownHits[row]
        cellConfigurations += 1
        cell.configure(hit, selected: row == shownSelection, fonts: fonts, icons: icons, theme: theme,
                       running: hit.kind == .app && hit.bundleID.map(runningApps.isRunning) == true,
                       date: RowDate.text(for: hit, now: now()))
    }

    /// An app launched or quit: the visible rows' dots are redrawn; nothing is searched again.
    func reconfigureVisibleRows() {
        let visible = table.rows(in: table.visibleRect)
        for row in visible.location..<(visible.location + visible.length) { reconfigure(row) }
    }

    /// ⌘Y (§8.14): flips the pane and writes the choice to `state.json`.
    public func setPreview(_ on: Bool) {
        previewOn = on
        stateProblem = StateFile.save(ShellState(preview: on), to: stateFile, what: "app state")
        reload()
    }

    var visibleRows: Int { min(controller.hits.count, PanelMetrics.maxVisibleRows) }

    /// A change of hits rebuilds the list; a selection-only change touches the two affected cells
    /// and moves the highlight (§8.13). Either way the selected index itself is already current.
    func reload() {
        footerText = DisplayText.footer(
            controller.engine.status(),
            problems: ((controller.engine as? EngineLifecycle)?.problems ?? []) + shellProblems + ownProblems)
        footer.stringValue = footerText ?? ""
        preview.show(previewShown ? controller.selectedHit : nil)
        menuView.isHidden = controller.menu == nil
        if let menu = controller.menu { menuView.show(menu) }
        let selection = controller.selectedIndex
        if controller.hits == shownHits {
            guard selection != shownSelection else { return relayout() }
            let old = shownSelection
            shownSelection = selection
            syncTableSelection()
            for row in [old, selection].compactMap({ $0 }) { reconfigure(row) }
            let now = ProcessInfo.processInfo.systemUptime
            // Key repeat: a move inside the previous one's duration snaps, so nothing trails (§8.13).
            let animated = isShown && motion && now - lastMove >= PanelMetrics.moveDuration
            lastMove = now
            if laidOut != layoutKey { relayout() }
            placeSelection(animated: animated, now: now)
            return
        }
        shownHits = controller.hits
        shownSelection = selection
        scrollEnds = -.infinity
        fullReloads += 1
        table.reloadData()
        syncTableSelection()
        relayout()
        placeSelection(animated: false, now: ProcessInfo.processInfo.systemUptime)
    }

    private func syncTableSelection() {
        if let index = shownSelection {
            table.selectRowIndexes([index], byExtendingSelection: false)
        } else {
            table.deselectAll(nil)
        }
    }

    private func reconfigure(_ row: Int) {
        guard shownHits.indices.contains(row),
              let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? ResultCellView else { return }
        configure(cell, row: row)
    }

    /// Slides the highlight to the selected row and scrolls only if that row is not fully visible;
    /// never runs on wheel scrolling, so the list does not snap back while the user scrolls (§8.13).
    private func placeSelection(animated: Bool, now: TimeInterval) {
        guard let index = shownSelection, shownHits.indices.contains(index) else {
            highlight.isHidden = true
            return
        }
        let row = table.rect(ofRow: index)
        highlight.isHidden = false
        if !animated { highlight.layer?.removeAllAnimations() }
        animate(animated, PanelMetrics.moveDuration) { highlight.animator().frame = row }
        let clip = scroll.contentView
        let height = clip.bounds.height
        guard height > 0 else { return }
        let from = now < scrollEnds ? scrollTarget : clip.bounds.origin.y
        var y = from
        if row.minY < from { y = row.minY } else if row.maxY > from + height { y = row.maxY - height }
        y = min(max(y, 0), max(table.frame.height - height, 0))
        guard y != from else { return }
        scrollTarget = y
        scrollEnds = animated ? now + PanelMetrics.moveDuration : -.infinity
        animate(animated, PanelMetrics.moveDuration) { clip.animator().setBoundsOrigin(NSPoint(x: 0, y: y)) }
        scroll.reflectScrolledClipView(clip)
    }

    /// One ease-out group; duration 0 replaces any running animation of the same property, so a
    /// snap cancels a slide instead of queueing behind it.
    private func animate(_ animated: Bool, _ duration: TimeInterval, _ changes: () -> Void) {
        if animated { animationsStarted += 1 }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animated ? duration : 0
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            context.allowsImplicitAnimation = animated
            changes()
        }
    }

    /// What changes the panel's frame besides the row count; a change relays out even on a
    /// selection-only update (the pane appearing, the recents label).
    private var layoutKey: [Bool] {
        [previewWide, previewShown, controller.showsRecents, controller.scope != nil, controller.menu != nil]
    }
    private var laidOut: [Bool] = []
    private var targetSize: NSSize?

    /// Top-left-origin frames; the panel grows downward from a fixed top edge and is centred on the
    /// screen's visible frame (§8.2), so a width change (⌘Y only) grows or shrinks it symmetrically.
    func relayout() {
        laidOut = layoutKey
        let rows = visibleRows, recents = controller.showsRecents && rows > 0, previewing = previewShown
        let listWidth = PanelMetrics.width, w = PanelMetrics.width(preview: previewWide)
        // §8.18: the menu's card hangs below the field rule; the panel grows to hold it.
        let menuTop = PanelMetrics.fieldHeight + 1 + PanelMetrics.listInset
        let menuHeight = controller.menu.map { ActionMenuView.height(items: $0.items.count) }
        let menuBottom = menuHeight.map { menuTop + $0 + PanelMetrics.listInset }
        let height = max(PanelMetrics.height(rows: rows, footer: footerText != nil, recents: recents, preview: previewing),
                         (menuBottom ?? 0) + (footerText != nil ? 1 + PanelMetrics.footerHeight : 0))
        // The top edge never moves during a resize, so it is read from the live frame; the centre is
        // the screen's (or, with none known, the live frame's). "resized" compares with the last
        // requested size, because mid-animation the live frame is in between and would start the
        // same resize again on every relayout (§8.13).
        let size = NSSize(width: w, height: height)
        let resized = size != targetSize
        targetSize = size
        let frame = NSRect(x: Self.centredX(width: w, visible: visibleFrame, current: panel.frame),
                           y: panel.frame.maxY - height, width: w, height: height)
        // §8.13: a shown panel grows or shrinks briefly; on summon (not yet shown) it is already final.
        if resized && isShown && motion {
            animate(true, PanelMetrics.resizeDuration) { panel.animator().setFrame(frame, display: true) }
        } else if resized || !isShown {
            panel.setFrame(frame, display: isShown && !quiet)
            root.frame = NSRect(x: 0, y: 0, width: w, height: height)
        }
        background.frame = root.bounds
        surface.frame = root.bounds
        let fieldLine = ceil(fonts.regular(PanelMetrics.fieldFontSize).boundingRectForFont.height)
        var fieldX: CGFloat = 18
        chip.isHidden = controller.scope == nil
        if let scope = controller.scope {
            chip.label.stringValue = DisplayText.folderName(scope)
            chip.toolTip = DisplayText.abbreviate(scope)
            let chipWidth = min(ceil(chip.label.intrinsicContentSize.width) + 16, PanelMetrics.chipMaxWidth)
            chip.frame = NSRect(x: fieldX, y: (PanelMetrics.fieldHeight - 26) / 2, width: chipWidth, height: 26)
            fieldX += chipWidth + 8
            setPlaceholder("Search in \(chip.label.stringValue)")
        } else {
            setPlaceholder("Search apps, folders and files")
        }
        field.frame = NSRect(x: fieldX, y: (PanelMetrics.fieldHeight - fieldLine) / 2, width: w - fieldX - 18, height: fieldLine)
        var y = PanelMetrics.fieldHeight
        fieldRule.isHidden = rows == 0
        scroll.isHidden = rows == 0
        recentLabel.isHidden = !recents
        if rows > 0 {
            fieldRule.frame = NSRect(x: 0, y: y, width: w, height: 1)
            y += 1
            if recents {
                recentLabel.frame = NSRect(x: 18, y: y + 6, width: 200, height: 16)
                y += PanelMetrics.recentHeight
            }
            y += PanelMetrics.listInset
            let listHeight = CGFloat(previewing ? PanelMetrics.maxVisibleRows : rows) * PanelMetrics.rowHeight
            scroll.frame = NSRect(x: 0, y: y, width: listWidth, height: listHeight)
            table.tableColumns.first?.width = listWidth
            y += listHeight + PanelMetrics.listInset
        }
        if let menuBottom { y = max(y, menuBottom) }
        if let menuHeight {
            menuView.frame = NSRect(x: listWidth - ActionMenuView.width - 12, y: menuTop,
                                    width: ActionMenuView.width, height: menuHeight)
        }
        preview.isHidden = !previewing
        previewRule.isHidden = !previewing
        if previewing {
            let top = PanelMetrics.fieldHeight + 1
            previewRule.frame = NSRect(x: listWidth, y: top, width: 1, height: y - top)
            preview.frame = NSRect(x: listWidth + 1, y: top, width: PanelMetrics.previewWidth - 1, height: y - top)
        }
        footerRule.isHidden = footerText == nil
        footer.isHidden = footerText == nil
        if footerText != nil {
            footerRule.frame = NSRect(x: 0, y: y, width: w, height: 1)
            footer.frame = NSRect(x: 18, y: y + 1 + 5, width: w - 36, height: 16)
        }
    }

    /// §8.2: the x that centres `width` on `visible` (else on `current`), clamped inside `visible`.
    static func centredX(width: CGFloat, visible: NSRect?, current: NSRect) -> CGFloat {
        guard let v = visible else { return current.midX - width / 2 }
        return min(max(v.midX - width / 2, v.minX), max(v.maxX - width, v.minX))
    }

    // MARK: Show / hide

    /// - Parameter start: when the hotkey or toggle handler began (`DispatchTime` uptime nanoseconds).
    public func show(firedAt start: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        guard !isShown else { return }
        onSummon?()
        // §8.2: the screen under the pointer; the top edge sits 22 % down its visible frame and the
        // relayout below centres the panel on it, at whatever width ⌘Y gives.
        if let visible = screenFrame() {
            visibleFrame = visible
            panel.setFrameTopLeftPoint(NSPoint(x: panel.frame.minX, y: visible.maxY - visible.height * 0.22))
            targetSize = nil
        }
        // §8.16: the empty box asks again for recents, which may have changed since the last hide.
        if controller.query.isEmpty && controller.scope == nil { controller.refresh() }
        reload()
        isShown = true  // after the reload, so the first frame is already the right size (§8.13)
        if quiet {
            summoned(since: start, to: "before orderFront (quiet)")
            return
        }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        summoned(since: start, to: "window ordered front")
    }

    private func summoned(since start: UInt64, to end: String) {
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        lastSummonMilliseconds = ms
        Log.write("summon: \(String(format: "%.2f", ms)) ms, handler to \(end)")
    }

    public func hide() {
        guard isShown else { return }
        isShown = false
        if !quiet { panel.orderOut(nil) }
        field.stringValue = ""
        controller.clear()
    }

    public func toggle(firedAt start: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        isShown ? hide() : show(firedAt: start)
    }

    /// Sets the field as if typed, for `--ctl query` and `--render`.
    public func type(_ text: String) {
        field.stringValue = text
        controller.setQuery(text)
    }

    /// The field shows the controller's text after an action that set it (history recall, a scope
    /// change), with the insertion point at the end.
    private func syncField() {
        guard field.stringValue != controller.query else { return }
        field.stringValue = controller.query
        let end = (controller.query as NSString).length
        field.currentEditor()?.selectedRange = NSRange(location: end, length: 0)
    }

    // MARK: Actions

    /// Returns false when the key is left to the text field (Backspace that pops no scope).
    @discardableResult
    public func perform(_ action: KeyAction) -> Bool {
        if controller.menu != nil { return performInMenu(action) }
        switch action {
        case .moveDown: controller.down()
        case .moveUp: controller.up()
        case .selectDown: controller.move(by: 1)
        case .selectUp: controller.move(by: -1)
        case .hide: hide()
        case .scopeIn: controller.scopeIn()
        case .scopeOut: controller.scopeOut()
        case .deleteBackward: guard controller.deleteBackward() else { return false }
        case .togglePreview: setPreview(!previewOn)
        case .toggleMenu: controller.toggleMenu()
        case .open, .reveal, .copyPath:
            guard controller.activate(action) != nil else { return true }
            if action != .copyPath { hide() }
        }
        syncField()
        reload()
        return true
    }

    /// §8.18: while the menu is open the keys drive it; anything it has no use for is swallowed, so
    /// the list and the field stay as they were until the menu closes.
    private func performInMenu(_ action: KeyAction) -> Bool {
        switch action {
        case .moveDown, .selectDown: controller.menuMove(by: 1)
        case .moveUp, .selectUp: controller.menuMove(by: -1)
        case .hide: controller.menuBack()
        case .toggleMenu: controller.closeMenu()
        case .deleteBackward: controller.menuDeleteBackward()
        case .open:
            if let outcome = controller.runMenuItem(), outcome.hides { hide() }
        default: break
        }
        syncField()
        reload()
        return true
    }

    /// Typed text while the menu is open: appended to its filter. False when the menu is closed.
    func typeIntoMenu(_ text: String) -> Bool {
        guard let filter = controller.menu?.filter else { return false }
        let printable = text.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
        if printable { controller.setMenuFilter(filter + text) }
        reload()
        return true
    }

    @objc private func clicked() { controller.select(table.clickedRow) }
    @objc private func doubleClicked() {
        controller.select(table.clickedRow)
        perform(.open)
    }

    public func controlTextDidChange(_ obj: Notification) { controller.setQuery(field.stringValue) }

    /// §8.19: focus leaving during a drag (the pointer is over another app) does not hide; the drag's
    /// end decides.
    public func windowDidResignKey(_ notification: Notification) {
        guard draggedHit == nil else { return resignedDuringDrag = true }
        hide()
    }

    // MARK: Drag out (§8.19)

    /// The pasteboard item a drag of `hit` carries: its file URL (an app as its bundle).
    public static func pasteboardWriter(for hit: SearchHit) -> NSPasteboardWriting {
        NSURL(fileURLWithPath: hit.path, isDirectory: hit.kind != .file)
    }

    /// A drag of `hit` begins (from a row or the preview's image): hiding is suppressed until it ends.
    public func dragBegan(_ hit: SearchHit) -> NSPasteboardWriting {
        draggedHit = hit
        resignedDuringDrag = false
        return Self.pasteboardWriter(for: hit)
    }

    /// The drag ended: a drop counts as an activation (§8.6 recording) and hides the panel; a cancelled
    /// drag leaves it shown, taking focus back if the drag had moved it away.
    public func dragEnded(dropped: Bool) {
        guard let hit = draggedHit else { return }
        draggedHit = nil
        if dropped {
            controller.record(hit)
            hide()
        } else if resignedDuringDrag && isShown && !quiet {
            panel.makeKey()
        }
        resignedDuringDrag = false
    }

    public func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard shownHits.indices.contains(row), controller.menu == nil else { return nil }
        return dragBegan(shownHits[row])
    }

    public func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint,
                          operation: NSDragOperation) {
        dragEnded(dropped: !operation.isEmpty)
    }

    // MARK: Table

    public func numberOfRows(in tableView: NSTableView) -> Int { shownHits.count }

    public func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("cell")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? ResultCellView ?? {
            let made = ResultCellView(frame: .zero)
            made.identifier = id
            return made
        }()
        configure(cell, row: row)
        return cell
    }
}
