// The config file (docs/ARCHITECTURE.md §7.3) and the state locations (§3).
//
// One JSON object. Absent keys take defaults; unknown keys are ignored; a key of
// the wrong type takes its default and is named in `problem`; a file that is not
// a JSON object is reported and replaced by defaults in memory. The file is never
// written, rewritten or deleted by Seek.

import Foundation

public struct Config: Sendable, Equatable {
    /// Hotkey spec for the shell's parser (`option+space`).
    public var hotkey: String
    /// Directories to index, `~` expanded; nil means the §6.1 default roots.
    public var roots: [String]?
    /// Added to the §6.1 exclusions: an absolute (or `~`) path excludes that
    /// directory's contents; a bare name, any directory of that name; a relative
    /// path with a `/` (`.cargo/registry`), any directory ending in it.
    public var exclude: [String]
    /// How many hits the panel asks for (`SearchQuery.limit`).
    public var maxResults: Int
    /// Font family for the panel; nil is the system font.
    public var font: String?
    /// The panel's colour theme, one of `themes` (§8.21); an unknown name is `system` plus a problem.
    public var theme: String
    /// §8.18: argv templates for Open in Terminal and Open in Editor. Each element has `{dir}` and
    /// `{file}` substituted on its own and is never joined into a shell string. nil is the shell's
    /// default (Ghostty when installed, else Terminal.app / the system opener).
    public var terminal: [String]?
    public var editor: [String]?
    /// Why the file was not (fully) used; nil when it was read cleanly or is absent.
    public var problem: String?

    public static let defaultHotkey = "option+space"
    public static let defaultMaxResults = 50
    public static let defaultTheme = "system"
    public static let themes = ["system", "tokyo-night"]

    public init(hotkey: String = Config.defaultHotkey, roots: [String]? = nil, exclude: [String] = [],
                maxResults: Int = Config.defaultMaxResults, font: String? = nil, theme: String = Config.defaultTheme,
                terminal: [String]? = nil, editor: [String]? = nil, problem: String? = nil) {
        self.hotkey = hotkey
        self.roots = roots
        self.exclude = exclude
        self.maxResults = maxResults
        self.font = font
        self.theme = theme
        self.terminal = terminal
        self.editor = editor
        self.problem = problem
    }

    /// Reads `url`. Absent file: defaults, no problem. Never throws, never writes.
    public static func load(_ url: URL, home: String = NSHomeDirectory()) -> Config {
        guard let data = FileManager.default.contents(atPath: url.path) else {
            if FileManager.default.fileExists(atPath: url.path) {
                return Config(problem: "config \(url.path) is unreadable; defaults are in use")
            }
            return Config()
        }
        return parse(data, source: url.path, home: home)
    }

    /// Parses config bytes (`source` names them in problems).
    public static func parse(_ data: Data, source: String = "config", home: String = NSHomeDirectory()) -> Config {
        guard let obj = try? JSONSerialization.jsonObject(with: data), let dict = obj as? [String: Any] else {
            return Config(problem: "\(source) is not a JSON object; defaults are in use")
        }
        var c = Config()
        var bad: [String] = []
        func expand(_ p: String) -> String {
            if p == "~" { return home }
            if p.hasPrefix("~/") { return home + p.dropFirst(1) }
            return p
        }
        if let v = dict["hotkey"] {
            if let s = v as? String, !s.isEmpty { c.hotkey = s } else { bad.append("hotkey") }
        }
        if let v = dict["roots"] {
            if let a = v as? [String], !a.isEmpty { c.roots = a.map(expand) } else { bad.append("roots") }
        }
        if let v = dict["exclude"] {
            if let a = v as? [String] { c.exclude = a.map(expand) } else { bad.append("exclude") }
        }
        if let v = dict["maxResults"] {
            // JSONSerialization yields NSNumber; a Bool is an NSNumber too, so check the type id.
            if let n = v as? NSNumber, CFGetTypeID(n) == CFNumberGetTypeID(), n.doubleValue == n.doubleValue.rounded(),
               (1...1000).contains(n.intValue) {
                c.maxResults = n.intValue
            } else {
                bad.append("maxResults")
            }
        }
        if let v = dict["font"] {
            if let s = v as? String { c.font = s.isEmpty ? nil : s } else if !(v is NSNull) { bad.append("font") }
        }
        if let v = dict["theme"] {
            if let s = v as? String, Config.themes.contains(s) { c.theme = s } else { bad.append("theme") }
        }
        for key in ["terminal", "editor"] {
            guard let v = dict[key] else { continue }
            if let a = v as? [String], Config.isTemplate(a) {
                if key == "terminal" { c.terminal = a } else { c.editor = a }
            } else if !(v is NSNull) {
                bad.append(key)
            }
        }
        if !bad.isEmpty {
            c.problem = "\(source): invalid value for " + bad.joined(separator: ", ") + "; defaults are used for "
                + (bad.count == 1 ? "it" : "them")
        }
        return c
    }

    /// §8.18: a launch template is a non-empty array of strings whose first element (the program)
    /// is non-empty and holds no placeholder, and which names `{dir}` or `{file}` somewhere.
    public static func isTemplate(_ argv: [String]) -> Bool {
        guard let program = argv.first, !program.isEmpty else { return false }
        let placeholders = ["{dir}", "{file}"]
        guard !placeholders.contains(where: program.contains) else { return false }
        return argv.contains { element in placeholders.contains(where: element.contains) }
    }

    /// The scope the index runs on (§6.1 defaults, then this file's `roots` and `exclude`).
    public func scope(home: String = NSHomeDirectory()) -> Scope {
        var s = Scope.defaults(home: home)
        if let roots { s.roots = roots }
        for e in exclude where !e.isEmpty {
            var e = e
            while e.count > 1 && e.hasSuffix("/") { e.removeLast() }
            if e.hasPrefix("/") {
                s.excludedPaths.append(e)
            } else if e.contains("/") {
                s.excludedSuffixes.append(e)
            } else {
                s.excludedNames.append(e)
            }
        }
        return s
    }
}

extension SeekPaths {
    private static func seekHome(_ env: [String: String]) -> URL? {
        env["SEEK_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
    }

    /// `$SEEK_HOME/config.json`, else `~/.config/seek/config.json` (§3).
    public static func config(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        seekHome(environment)?.appendingPathComponent("config.json")
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".config/seek/config.json")
    }

    /// `$SEEK_HOME/frecency.json`, else `~/Library/Application Support/Seek/frecency.json` (§3).
    public static func frecency(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        seekHome(environment)?.appendingPathComponent("frecency.json")
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/Seek/frecency.json")
    }
}
