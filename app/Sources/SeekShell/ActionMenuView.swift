import AppKit

/// The ⌘K action menu as drawn (docs/ARCHITECTURE.md §8.18): a raised card over the right of the
/// list — a filter line, then one row per action of `SearchController.menu`. It shows what the
/// controller holds and forwards clicks; it filters and decides nothing (§8.1).
@MainActor
final class ActionMenuView: FlippedView {
    static let width: CGFloat = 280
    static let headerHeight: CGFloat = 30
    static let rowHeight: CGFloat = 26
    static let pad: CGFloat = 6

    static func height(items: Int) -> CGFloat { headerHeight + 1 + CGFloat(max(items, 1)) * rowHeight + 2 * pad }

    let header = NSTextField(labelWithString: "")
    let rule = FillView()
    let selection = FillView()
    private(set) var labels: [NSTextField] = []
    private(set) var titles: [String] = []
    private(set) var selected: Int?
    var fonts = Fonts(family: nil)
    var onClick: ((Int) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        header.lineBreakMode = .byTruncatingTail
        selection.radius = 5
        for v in [header, rule, selection] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ menu: ActionMenu) {
        titles = menu.items.map(\.title)
        selected = menu.selected
        let empty = menu.filter.isEmpty
        // §8.22: a level with its own title (the trash confirmation) shows it instead of the prompt.
        let prompt = menu.title ?? (menu.depth > 1 ? "Open With — type to filter" : "Type to filter actions")
        header.stringValue = empty ? prompt : menu.filter
        header.font = fonts.regular(PanelMetrics.titleFontSize)
        header.textColor = empty && menu.title == nil ? Palette[.placeholder] : Palette[.text]
        rule.color = Palette[.separator]
        selection.color = Palette[.selection]
        while labels.count < max(titles.count, 1) {
            let label = NSTextField(labelWithString: "")
            label.lineBreakMode = .byTruncatingMiddle
            labels.append(label)
            addSubview(label)
        }
        for (i, label) in labels.enumerated() {
            label.isHidden = i >= max(titles.count, 1)
            label.font = fonts.regular(PanelMetrics.titleFontSize)
            if titles.isEmpty && i == 0 {
                label.stringValue = "No matching actions"
                label.textColor = Palette[.secondaryText]
            } else if i < titles.count {
                label.stringValue = titles[i]
                label.textColor = i == selected ? Palette[.accentForeground] : Palette[.text]
            }
        }
        needsLayout = true
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        // The raised card is opaque: the surface first (the list must not show through), then the raise.
        let card = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        Palette[.surface].setFill()
        card.fill()
        Palette[.raisedSurface].setFill()
        card.fill()
        Palette[.separator].setStroke()
        card.lineWidth = 1
        card.stroke()
    }

    func rowFrame(_ i: Int) -> NSRect {
        NSRect(x: Self.pad, y: Self.headerHeight + 1 + Self.pad + CGFloat(i) * Self.rowHeight,
               width: bounds.width - 2 * Self.pad, height: Self.rowHeight)
    }

    override func layout() {
        super.layout()
        let line = ceil(NSLayoutManager().defaultLineHeight(for: fonts.regular(PanelMetrics.titleFontSize)))
        header.frame = NSRect(x: 12, y: (Self.headerHeight - line) / 2 + 2, width: bounds.width - 24, height: line)
        rule.frame = NSRect(x: 0, y: Self.headerHeight, width: bounds.width, height: 1)
        for (i, label) in labels.enumerated() {
            let row = rowFrame(i)
            label.frame = NSRect(x: row.minX + 8, y: row.minY + (row.height - line) / 2, width: row.width - 16, height: line)
        }
        selection.isHidden = selected == nil
        if let selected { selection.frame = rowFrame(selected) }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let i = titles.indices.first(where: { rowFrame($0).contains(p) }) { onClick?(i) }
    }
}
