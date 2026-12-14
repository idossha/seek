// Theming (docs/ARCHITECTURE.md §8.21) and the row adornments (§8.20), plus a monospaced font
// everywhere: the token table, WCAG contrast of every text token on every surface it is drawn on,
// a source-reading guard that no view names a colour, and renders in both themes and both system
// appearances read back as numbers (layout file) and pixels (PNG).
//
// Where the numbers come from: the Tokyo Night hex values are the palette quoted in the §8.21 rule
//; the contrast formula is WCAG 2.x relative luminance (W3C, "contrast ratio"),
// computed here independently of the app; expected pixel colours are the tokens the layout file
// reports, composited by this file where a token is translucent; row dates are `RowDate` on the
// fixture's fixed ages against `FixtureEngine.referenceNow`, cross-checked by literal strings for
// the unit test. Nothing is ordered onto a screen. Reproduce:
// `swift test --package-path app --filter "ThemeTests|AdornmentTests|FontLayoutTests|NoHardCodedColourTests"`. 2026-12-14.

import AppKit
import SeekAPI
import SeekShellTestSupport
import XCTest

@testable import SeekShell

/// WCAG 2.x: relative luminance of an sRGB colour and the contrast ratio of two.
enum WCAG {
    static func channel(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    static func luminance(_ rgb: [Double]) -> Double {
        0.2126 * channel(rgb[0]) + 0.7152 * channel(rgb[1]) + 0.0722 * channel(rgb[2])
    }
    static func ratio(_ a: [Double], _ b: [Double]) -> Double {
        let (la, lb) = (luminance(a), luminance(b))
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }
    /// `fg` (RGBA) over an opaque `bg` (RGB).
    static func over(_ fg: [Double], _ bg: [Double]) -> [Double] { (0..<3).map { fg[$0] * fg[3] + bg[$0] * (1 - fg[3]) } }
    static func rgba(_ color: NSColor, in appearance: NSAppearance) -> [Double] {
        var out: [Double] = []
        appearance.performAsCurrentDrawingAppearance {
            let c = color.usingColorSpace(.sRGB) ?? color
            out = [c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent].map(Double.init)
        }
        return out
    }
}

final class ThemeTokenTests: XCTestCase {
    func testTokyoNightIsTheContractPalette() {
        let expected: [Token: String] = [
            .surface: "#1A1B26", .raisedSurface: "#24273A", .separator: "#2A2B3D", .text: "#E1E3E4",
            .secondaryText: "#7A7F9A", .placeholder: "#494D64", .accent: "#8AADF4", .accentForeground: "#1A1B26",
            .selection: "#8AADF4", .running: "#A6DA95", .tierMark: "#EED49F",
        ]
        let theme = Theme(name: .tokyoNight)
        XCTAssertEqual(Set(expected.keys), Set(Token.allCases), "every token has a Tokyo Night value")
        for (token, hex) in expected { XCTAssertEqual(Renderer.hex(theme[token]), hex, token.rawValue) }
        XCTAssertEqual(theme.appearance?.name, .darkAqua)
        XCTAssertEqual(Theme(named: "tokyo-night"), theme)
        XCTAssertEqual(Theme(named: "solarized").name, .system, "an unknown name is system")
        XCTAssertEqual(Theme(named: nil).name, .system)
    }

    func testEveryTokenHasARole() {
        XCTAssertEqual(Set(Token.allCases.filter { $0.role == .text }), [.text, .secondaryText, .placeholder, .accentForeground])
        XCTAssertEqual(Set(Token.allCases.filter { $0.role == .nonText }), [.separator, .running, .tierMark])
    }

    /// Every text token against every surface it is drawn on meets 4.5:1, every mark 3:1, in both
    /// themes and both system appearances — except the pairs listed in `exclusions`, each named with
    /// its reason. Translucent tokens are composited over what they are drawn on first.
    func testContrast() {
        // (foreground, what it is drawn on, minimum). `raised` means raisedSurface over surface (the
        // menu card); selected-row text is drawn on the selection.
        enum Ground { case surface, raised, selection }
        let pairs: [(String, Token?, Ground, Double)] = [
            ("text", .text, .surface, 4.5), ("text", .text, .raised, 4.5),
            ("secondaryText", .secondaryText, .surface, 4.5), ("secondaryText", .secondaryText, .raised, 4.5),
            ("placeholder", .placeholder, .surface, 4.5), ("placeholder", .placeholder, .raised, 4.5),
            ("accentForeground", .accentForeground, .selection, 4.5),
            ("selectedSecondary", nil, .selection, 4.5),
            ("running", .running, .surface, 3), ("tierMark", .tierMark, .surface, 3),
        ]
        // Deliberate exclusions, by theme and pair. Each is a value the theme or Apple chose.
        let exclusions: [String: String] = [
            // Apple's own label greys and accent pairing, kept so `system` is the look Seek always had.
            "system/secondaryText/surface": "Apple's secondaryLabelColor (50 % label) over the window grey",
            "system/secondaryText/raised": "Apple's secondaryLabelColor over the chip/menu tint",
            "system/placeholder/surface": "Apple's placeholderTextColor",
            "system/placeholder/raised": "Apple's placeholderTextColor",
            "system/accentForeground/selection": "white on the user's accent colour is macOS's own selection pairing",
            "system/selectedSecondary/selection": "macOS's selection pairing at 78 %",
            // The Tokyo Night palette, quoted exactly in §8.21.
            "tokyo-night/secondaryText/surface": "the palette's muted #7a7f9a on #1a1b26 (4.3:1)",
            "tokyo-night/secondaryText/raised": "the palette's muted #7a7f9a on #24273a",
            "tokyo-night/placeholder/surface": "the palette's placeholder #494d64 is meant to recede",
            "tokyo-night/placeholder/raised": "the palette's placeholder #494d64 is meant to recede",
        ]
        var used = Set<String>()
        var checked = 0
        for name in Theme.Name.allCases {
            let theme = Theme(name: name)
            for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
                let appearance = theme.appearance ?? NSAppearance(named: appearanceName)!
                let surface = Array(WCAG.rgba(theme[.surface], in: appearance).prefix(3))
                let raised = WCAG.over(WCAG.rgba(theme[.raisedSurface], in: appearance), surface)
                let selection = WCAG.over(WCAG.rgba(theme[.selection], in: appearance), surface)
                for (label, token, ground, minimum) in pairs {
                    let key = "\(name.rawValue)/\(label)/\(ground)"
                    let fgColor = token.map { theme[$0] } ?? theme.selectedSecondary
                    let bg = ground == .surface ? surface : ground == .raised ? raised : selection
                    let ratio = WCAG.ratio(WCAG.over(WCAG.rgba(fgColor, in: appearance), bg), bg)
                    if exclusions[key] != nil {
                        used.insert(key)
                        print("contrast \(key) \(appearanceName.rawValue): \(String(format: "%.2f", ratio)) (excluded: \(exclusions[key]!))")
                        continue
                    }
                    checked += 1
                    XCTAssertGreaterThanOrEqual(ratio, minimum, "\(key) in \(appearanceName.rawValue): \(String(format: "%.2f", ratio))")
                }
            }
        }
        XCTAssertGreaterThan(checked, 0, "has pairs to check")
        XCTAssertEqual(used, Set(exclusions.keys), "every exclusion names a real pair")
    }
}

/// §8.21: the token table is the only place a colour is named. Reads the shell's sources off disk.
final class NoHardCodedColourTests: XCTestCase {
    /// Lines of `source` that name a colour: an `NSColor`/`CGColor` constructor, a named or system
    /// colour member. Types (`NSColor?`) and `.clear` (transparency, no colour) are not colours.
    static func hardCodedColours(in source: String) -> [String] {
        let pattern = #"(NSColor|CGColor)\s*\(|NSColor\s*\.\s*[a-z]\w*|[=(:,]\s*\.(labelColor|secondaryLabelColor|tertiaryLabelColor|quaternaryLabelColor|placeholderTextColor|controlAccentColor|alternateSelectedControlTextColor|windowBackgroundColor|controlBackgroundColor|separatorColor|textColor|controlTextColor|selectedTextColor|white|black|red|green|blue|yellow|orange|gray|systemBlue|systemGreen|systemYellow|systemRed)\b"#
        let regex = try! NSRegularExpression(pattern: pattern)
        return source.split(separator: "\n").map(String.init).filter { line in
            let code = line.components(separatedBy: "//").first ?? ""
            return regex.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)) != nil
        }
    }

    func testRuleCatchesPlantedColours() {
        for planted in ["label.textColor = .secondaryLabelColor", "x.fill(NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))",
                        "NSColor.controlAccentColor.setFill()", "layer.backgroundColor = CGColor(gray: 0, alpha: 1)",
                        "foo(color: .white)"] {
            XCTAssertEqual(Self.hardCodedColours(in: planted).count, 1, planted)
        }
        for fine in ["var color: NSColor? { didSet {} }", "panel.backgroundColor = .clear", "// NSColor.red in a comment",
                     "func emphasised(color: NSColor) -> X", "label.textColor = theme[.text]"] {
            XCTAssertEqual(Self.hardCodedColours(in: fine), [], fine)
        }
    }

    func testNoViewHardCodesAColour() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Sources/SeekShell").standardized
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".swift") }
        XCTAssertGreaterThan(files.count, 5, "has sources to check")
        // Deliberate exclusions: the table itself; the preview fixture's solid image colour (test data,
        // not UI); `Renderer.hex`, which converts colours and names none.
        let allowed: [String: Set<String>] = [
            "Preview.swift": ["    public static let color = NSColor(srgbRed: 0.2, green: 0.6, blue: 0.4, alpha: 1)"],
        ]
        var offenders: [String] = []
        for file in files where file != "Theme.swift" {
            let source = try String(contentsOf: dir.appendingPathComponent(file), encoding: .utf8)
            for line in Self.hardCodedColours(in: source) where !(allowed[file]?.contains(line) ?? false) {
                offenders.append("\(file): \(line.trimmingCharacters(in: .whitespaces))")
            }
        }
        XCTAssertEqual(offenders, [])
    }
}

@MainActor
class RenderTestCase: XCTestCase {
    var dir: URL!

    override func setUp() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("seek-theme-\(UUID().uuidString)")
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    func render(_ state: String) async throws -> (Renderer.Layout, NSBitmapImageRep) {
        try await RenderHarness.render(state, in: dir)
    }

    func rgba(_ hex: String) -> [Double] {
        let digits = hex.dropFirst()
        let v = Int(digits.prefix(6), radix: 16) ?? 0
        let a = digits.count == 8 ? Double(Int(digits.suffix(2), radix: 16) ?? 255) / 255 : 1
        return [Double((v >> 16) & 255) / 255, Double((v >> 8) & 255) / 255, Double(v & 255) / 255, a]
    }

    func pixel(_ rep: NSBitmapImageRep, _ l: Renderer.Layout, x: Double, y: Double) -> [Double] {
        var px = [Int](repeating: 0, count: 4)
        rep.getPixel(&px, atX: Int(x * l.scale), y: Int(y * l.scale))
        return px.prefix(3).map { Double($0) / 255 }
    }

    /// Per channel within `tolerance` 8-bit steps.
    func assertColour(_ got: [Double], _ want: [Double], tolerance: Double = 2, _ note: String,
                      file: StaticString = #filePath, line: UInt = #line) {
        for i in 0..<3 { XCTAssertEqual(got[i] * 255, want[i] * 255, accuracy: tolerance, "\(note): \(got) vs \(want)", file: file, line: line) }
    }
}

final class AdornmentTests: RenderTestCase {
    func testRowDateFormatter() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)  // 2027-01-15 08:00 UTC
        let posix = Locale(identifier: "en_US_POSIX"), utc = TimeZone(identifier: "UTC")!
        func t(_ age: TimeInterval) -> String { RowDate.text(now.addingTimeInterval(-age), now: now, locale: posix, timeZone: utc) }
        XCTAssertEqual(t(0), "now")
        XCTAssertEqual(t(59), "now")
        XCTAssertEqual(t(-3600), "now", "a future time (clock skew) is now")
        XCTAssertEqual(t(60), "1m")
        XCTAssertEqual(t(45 * 60), "45m")
        XCTAssertEqual(t(3 * 3600), "3h")
        XCTAssertEqual(t(86_399), "23h")
        XCTAssertEqual(t(2 * 86_400), "2d")
        XCTAssertEqual(t(29 * 86_400), "29d")
        XCTAssertEqual(t(30 * 86_400), "Dec 2026")
        XCTAssertEqual(t(400 * 86_400), "Dec 2025")
        let app = SearchHit(kind: .app, path: "/Applications/A.app", title: "A", modified: now)
        XCTAssertNil(RowDate.text(for: app, now: now), "apps carry no date")
        XCTAssertNil(RowDate.text(for: SearchHit(kind: .file, path: "/a", title: "a"), now: now), "nil modified: no date")
    }

    func testDatesRunningDotAndTierMarksFromTheLayout() async throws {
        let state = #"{"query":"a","preview":false,"running":["com.apple.Safari"],"tiers":{"Safari":"typo","Visual Studio Code":"partial"}}"#
        let (l, _) = try await render(state)
        let answer = await FixtureEngine().search(SearchQuery(text: "a"))
        let hits = try XCTUnwrap(answer).hits
        XCTAssertFalse(l.rows.isEmpty, "has rows to check")
        for row in l.rows { XCTAssertEqual(row.running, hits[row.index].bundleID == "com.apple.Safari", row.title) }
        // Dates: files and folders dated by the fixture's fixed ages, apps (query "a") not.
        let (dated, _) = try await render(#"{"query":"papers","preview":false}"#)
        let eAnswer = await FixtureEngine().search(SearchQuery(text: "papers"))
        let eHits = try XCTUnwrap(eAnswer).hits
        for row in dated.rows {
            XCTAssertEqual(row.date, RowDate.text(for: eHits[row.index], now: FixtureEngine.referenceNow), row.title)
            if let date = row.dateFrame {
                XCTAssertEqual(date.x + date.width, row.frame.x + row.frame.width - 16, accuracy: 0.5, "right edge")
                XCTAssertEqual(row.kindFrame.x + row.kindFrame.width, date.x + date.width, accuracy: 0.5)
            }
        }
        XCTAssertTrue(dated.rows.contains { $0.date != nil }, "has dated rows to check")
        XCTAssertTrue(l.rows.filter { $0.kind == "Application" }.allSatisfy { $0.date == nil && $0.dateFrame == nil })
        XCTAssertGreaterThan(Set(dated.rows.compactMap(\.date)).count, 2, "several ages, several texts")
        let safari = try XCTUnwrap(l.rows.first { $0.title == "Safari" })
        let code = try XCTUnwrap(l.rows.first { $0.title == "Visual Studio Code" })
        XCTAssertEqual(safari.tierMark, "typo")
        XCTAssertEqual(code.tierMark, "partial")
        XCTAssertEqual(l.rows.filter { $0.tierMark != nil }.count, 2, "strict rows carry no mark")
        // The marks sit left of the title: the title starts where an unmarked render puts it.
        let (plain, _) = try await render(#"{"query":"a","preview":false}"#)
        XCTAssertEqual(l.rows.map(\.titleFrame), plain.rows.map(\.titleFrame), "marks never push the title")
        for row in l.rows {
            for mark in [row.tierMarkFrame, row.runningFrame].compactMap({ $0 }) {
                XCTAssertLessThanOrEqual(mark.x + mark.width, row.titleFrame.x, row.title)
            }
        }
    }

    /// A long title still truncates in its column with a tier mark on the row.
    func testLongTitleWithAMarkStillTruncatesInItsColumn() async throws {
        let title = "A very long file name that keeps going well past any reasonable column width for a launcher row, final-final-v7.docx"
        let (marked, _) = try await render(#"{"query":"very long","preview":false,"tiers":{"\#(title)":"typo"}}"#)
        let (plain, _) = try await render(#"{"query":"very long","preview":false}"#)
        XCTAssertEqual(marked.rows.first?.tierMark, "typo")
        XCTAssertEqual(marked.rows.first?.titleFrame, plain.rows.first?.titleFrame)
        let box = try XCTUnwrap(marked.texts.first { $0.name == "row.title" })
        XCTAssertGreaterThan(box.intrinsicWidth, box.frame.width, "the text needs more than its column: it truncates")
    }

    /// The live provider: a change re-draws the dot without a search.
    func testRunningChangeRedrawsTheDot() async throws {
        let running = FixtureRunningApps()
        let controller = SearchController(engine: FixtureEngine(), opener: RecordingOpener(file: dir.appendingPathComponent("a")))
        let pc = PanelController(controller: controller, fontFamily: nil, quiet: true, loadIcons: false, runningApps: running)
        pc.show()
        pc.type("safari")
        await controller.latest?.value
        pc.panel.layoutIfNeeded()
        pc.table.layoutSubtreeIfNeeded()
        let cell = try XCTUnwrap(pc.table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? ResultCellView)
        XCTAssertTrue(cell.runningDot.isHidden)
        running.running = ["com.apple.Safari"]
        XCTAssertFalse(cell.runningDot.isHidden)
        running.running = []
        XCTAssertTrue(cell.runningDot.isHidden)
    }
}

final class ThemeRenderTests: RenderTestCase {
    /// Each surface, in both themes and both system appearances: tokens reported, and pixels equal to
    /// them — the selection highlight, the menu card and its selected item, the running dot, the
    /// typo mark — with Tokyo Night dark whatever the system appearance.
    func testSurfacesInBothThemes() async throws {
        var tokyoBackgrounds: [String] = []
        for theme in ["system", "tokyo-night"] {
            for appearance in ["light", "dark"] {
                let note = "\(theme)/\(appearance)"
                let (l, rep) = try await render("""
                    {"query":"a","selected":1,"preview":false,"appearance":"\(appearance)","theme":"\(theme)",
                     "running":["com.apple.Safari"],"tiers":{"Safari":"typo","PolyGlyph":"partial"},"menu":{"selected":1}}
                    """)
                XCTAssertEqual(l.theme, theme)
                XCTAssertEqual(Set(l.tokens.keys), Set(Token.allCases.map(\.rawValue)), note)
                XCTAssertEqual(l.colors.selection, l.tokens["selection"], note)
                XCTAssertEqual(l.colors.text, l.tokens["text"], note)
                let tokens = l.tokens.mapValues(rgba)

                // The highlight on row 1, just left of the menu card that covers the row's right part.
                let menu = try XCTUnwrap(l.menu, note)
                let row1 = l.rows[1].frame
                assertColour(pixel(rep, l, x: menu.frame.x - 10, y: row1.y + row1.height / 2), tokens["selection"]!, note + " highlight")

                // The menu card: raised over surface (opaque), its selected item the selection colour.
                XCTAssertEqual(menu.items.map(\.title), ["Open", "Reveal in Finder", "Copy Bundle Identifier", "Copy Path"], note)
                XCTAssertEqual(menu.selected, 1)
                let card = WCAG.over(tokens["raisedSurface"]!, Array(tokens["surface"]!.prefix(3)))
                let headerRule = menu.frame.y + ActionMenuView.headerHeight
                assertColour(pixel(rep, l, x: menu.frame.x + menu.frame.width - 10, y: headerRule - 4), card, tolerance: 3, note + " menu card")
                let item = menu.items[1].frame
                assertColour(pixel(rep, l, x: item.x + item.width - 6, y: item.y + item.height / 2), tokens["selection"]!, note + " menu selection")

                // The running dot on Safari (row 0, not selected) and its typo mark, in their tokens.
                let safari = l.rows[0]
                XCTAssertEqual(safari.title, "Safari")
                let dot = try XCTUnwrap(safari.runningFrame)
                assertColour(pixel(rep, l, x: dot.x + dot.width / 2, y: dot.y + dot.height / 2),
                             WCAG.over(tokens["running"]!, Array(rgba(l.colors.backgroundSample).prefix(3))), tolerance: 4, note + " running dot")
                let mark = try XCTUnwrap(safari.tierMarkFrame)
                assertColour(pixel(rep, l, x: mark.x + mark.width / 2, y: mark.y + mark.height / 2),
                             WCAG.over(tokens["tierMark"]!, Array(rgba(l.colors.backgroundSample).prefix(3))), tolerance: 4, note + " typo mark")

                if theme == "tokyo-night" {
                    tokyoBackgrounds.append(l.colors.backgroundSample)
                    // Slightly translucent over the blur: within 6 % of #1a1b26 per channel.
                    assertColour(rgba(l.colors.backgroundSample), rgba("#1A1B26"), tolerance: 16, note + " surface")
                }
            }
        }
        XCTAssertEqual(tokyoBackgrounds.count, 2)
        XCTAssertEqual(tokyoBackgrounds.first, tokyoBackgrounds.last, "Tokyo Night is dark whatever the system appearance")
    }

    func testUnknownThemeRendersSystem() async throws {
        let (l, _) = try await render(#"{"query":"a","theme":"solarized"}"#)
        XCTAssertEqual(l.theme, "system")
    }

    /// The menu's layout: right of the list, under the field, the panel grown to hold it, the filter
    /// shown in the header, Open With ▸ as its own level.
    func testMenuLayout() async throws {
        let (l, _) = try await render(#"{"query":"corsten","preview":false,"menu":{"filter":"copy","selected":2}}"#)
        let menu = try XCTUnwrap(l.menu)
        XCTAssertEqual(menu.items.map(\.title), ["Copy Path", "Copy Path with ~", "Copy Name"])
        XCTAssertEqual(menu.items.map(\.selected), [false, false, true])
        XCTAssertEqual(menu.header, "copy")
        XCTAssertEqual(menu.frame.width, Double(ActionMenuView.width))
        XCTAssertEqual(menu.frame.x + menu.frame.width, Double(PanelMetrics.width) - 12, accuracy: 0.5)
        XCTAssertGreaterThan(menu.frame.y, l.field.frame.y + l.field.frame.height)
        XCTAssertLessThanOrEqual(menu.frame.y + menu.frame.height, l.panel.height)
        XCTAssertEqual(menu.frame.height, Double(ActionMenuView.height(items: 3)))
        for (a, b) in zip(menu.items, menu.items.dropFirst()) { XCTAssertEqual(b.frame.y - a.frame.y, Double(ActionMenuView.rowHeight)) }

        let (sub, _) = try await render(#"{"query":"corsten","preview":false,"menu":{"openWith":true}}"#)
        XCTAssertEqual(sub.menu?.depth, 2)
        XCTAssertEqual(sub.menu?.items.map(\.title), FixtureAppChooser.apps.map(\.name))
    }
}

/// A monospaced family everywhere (§8.21, config `font`): Menlo ships with macOS. No text is clipped
/// (each frame is at least the font's line height), rows keep 40 pt and the date column stays right-aligned.
final class FontLayoutTests: RenderTestCase {
    func testMonospacedFontLaysOutEverywhere() async throws {
        let (l, _) = try await render("""
            {"query":"e","font":"Menlo","scopes":["~/Documents"],"problems":["config: a problem"],
             "menu":{"filter":"o"}}
            """)
        let (pane, _) = try await render(#"{"query":"corsten","font":"Menlo"}"#)
        let texts = l.texts + pane.texts
        let names = Set(texts.map(\.name))
        for name in ["field", "row.title", "row.subtitle", "row.kind", "row.date", "chip", "footer", "menu.header", "menu.item",
                     "preview.name", "preview.details"] {
            XCTAssertTrue(names.contains(name), "has \(name) to check")
        }
        for box in texts {
            XCTAssertEqual(box.fontFamily, "Menlo", box.name)
            XCTAssertGreaterThanOrEqual(box.frame.height + 0.5, box.lineHeight, "\(box.name) clips its baseline")
        }
        XCTAssertEqual(l.field.fontFamily, "Menlo")
        XCTAssertTrue(l.rows.allSatisfy { $0.frame.height == Double(PanelMetrics.rowHeight) }, "row height unchanged")
        let dates = l.texts.filter { $0.name == "row.date" }
        XCTAssertFalse(dates.isEmpty)
        for date in dates { XCTAssertLessThanOrEqual(date.intrinsicWidth, date.frame.width, "\(date.text) fits its column") }
        for row in l.rows { if let d = row.dateFrame { XCTAssertEqual(d.x + d.width, row.frame.x + row.frame.width - 16, accuracy: 0.5) } }
    }
}
