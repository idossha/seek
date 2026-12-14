import AppKit

/// The panel's palette, defined once (docs/ARCHITECTURE.md §8.21). Every view reads a `Token` from
/// `Palette`; no other file names a colour (`testNoViewHardCodesAColour` reads the sources).
public enum Token: String, CaseIterable, Codable, Sendable {
    case text, secondaryText, placeholder, surface, raisedSurface, separator, accent, accentForeground, selection
    /// §8.20: the running-app dot and the tier marks.
    case running, tierMark

    /// What a token is drawn as, which decides the contrast it owes (§8.21).
    public enum Role: String, Sendable { case text, surface, nonText }

    public var role: Role {
        switch self {
        case .text, .secondaryText, .placeholder, .accentForeground: return .text
        case .surface, .raisedSurface, .selection, .accent: return .surface
        case .separator, .running, .tierMark: return .nonText
        }
    }
}

/// The one colour table (§8.21): the system's dynamic colours over the popover material, so the
/// panel follows light and dark mode. `surface` is the colour that material is measured against
/// (it is not drawn).
public enum Palette {
    public static subscript(_ token: Token) -> NSColor {
        switch token {
        case .text: return .labelColor
        case .secondaryText: return .secondaryLabelColor
        case .placeholder: return .placeholderTextColor
        case .surface: return .windowBackgroundColor
        case .raisedSurface: return .quaternaryLabelColor
        case .separator: return .separatorColor
        case .accent, .selection: return .controlAccentColor
        case .accentForeground: return .alternateSelectedControlTextColor
        // Like the Dock's dot: the label grey, which holds 3:1 in both appearances.
        case .running, .tierMark: return .secondaryLabelColor
        }
    }

    /// Secondary text on the selected row: the accent foreground, slightly receded.
    public static var selectedSecondary: NSColor { self[.accentForeground].withAlphaComponent(0.78) }
}

/// A view that fills itself with a token: separators, the highlight.
final class FillView: NSView {
    var color: NSColor = .clear { didSet { needsDisplay = true } }
    var radius: CGFloat = 0 { didSet { needsDisplay = true } }
    var inset = NSSize.zero

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        let r = bounds.insetBy(dx: inset.width, dy: inset.height)
        radius > 0 ? NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill() : r.fill()
    }
}
