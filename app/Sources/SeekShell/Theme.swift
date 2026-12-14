import AppKit

/// The panel's palette, defined once (docs/ARCHITECTURE.md §8.21). Every view reads a `Token` from
/// the current `Theme`; no other file names a colour (`testNoViewHardCodesAColour` reads the sources).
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

public struct Theme: Equatable, Sendable {
    public enum Name: String, CaseIterable, Sendable { case system, tokyoNight = "tokyo-night" }
    public let name: Name

    public init(name: Name) { self.name = name }
    /// An unknown name is `system` (the core reports it as a config problem, §7.3).
    public init(named raw: String?) { name = raw.flatMap(Name.init(rawValue:)) ?? .system }

    /// The one table: a value per token per theme. `system` is the look Seek had before themes —
    /// the system's dynamic colours over the popover material; `surface` is the colour that material
    /// is measured against (it is not drawn). `tokyo-night` is a dark theme after the Tokyo Night palette.
    static func value(_ token: Token, _ name: Name) -> NSColor {
        switch name {
        case .system:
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
        case .tokyoNight:
            switch token {
            case .text: return hex(0xe1e3e4)
            case .secondaryText: return hex(0x7a7f9a)
            case .placeholder: return hex(0x494d64)
            case .surface: return hex(0x1a1b26)
            case .raisedSurface: return hex(0x24273a)
            case .separator: return hex(0x2a2b3d)
            case .accent, .selection: return hex(0x8aadf4)
            case .accentForeground: return hex(0x1a1b26)
            case .running: return hex(0xa6da95)
            case .tierMark: return hex(0xeed49f)
            }
        }
    }

    private static func hex(_ v: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255,
                blue: CGFloat(v & 255) / 255, alpha: 1)
    }

    public subscript(_ token: Token) -> NSColor { Theme.value(token, name) }

    /// Secondary text on the selected row: the accent foreground, slightly receded.
    public var selectedSecondary: NSColor { self[.accentForeground].withAlphaComponent(0.78) }

    /// Tokyo Night is dark whatever the system appearance; `system` follows it (nil).
    public var appearance: NSAppearance? { name == .tokyoNight ? NSAppearance(named: .darkAqua) : nil }

    /// How opaque the `surface` layer over the blur is: none for `system` (the material is the
    /// surface), slightly translucent for Tokyo Night.
    public var surfaceOpacity: CGFloat { name == .tokyoNight ? 0.94 : 0 }
}

/// A view that fills itself with a token: separators, the surface over the blur, the highlight.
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
