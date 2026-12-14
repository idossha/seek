// Pins the config file (docs/ARCHITECTURE.md §7.3) and the state locations (§3):
// absent keys take defaults, unknown keys are ignored, a bad key or a malformed
// file is reported and replaced by defaults in memory, and the file is never
// rewritten. Every expected value is the literal this file wrote or the §7.3
// default. Reproduce: swift test --package-path core --filter ConfigTests. 2026-12-13.

import XCTest
@testable import SeekCore
import SeekTestSupport

final class ConfigTests: XCTestCase {
    let home = "/Users/someone"

    func write(_ text: String, _ t: TempTree) -> URL {
        let url = URL(fileURLWithPath: t.seekHome).appendingPathComponent("config.json")
        FileManager.default.createFile(atPath: url.path, contents: Data(text.utf8))
        return url
    }

    func testConfigTolerance() throws {
        let t = try TempTree()
        // Absent file: defaults, nothing reported.
        let absent = Config.load(URL(fileURLWithPath: t.seekHome + "/config.json"), home: home)
        XCTAssertEqual(absent, Config())
        XCTAssertNil(absent.problem)

        // Malformed: defaults, a problem, and the bytes and mtime untouched.
        for junk in ["{ \"hotkey\": ", "[1, 2]", "", "\u{FEFF}garbage"] {
            let url = write(junk, t)
            var times = [timeval(tv_sec: 1_600_000_000, tv_usec: 0), timeval(tv_sec: 1_600_000_000, tv_usec: 0)]
            lutimes(url.path, &times)
            let before = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
            let c = Config.load(url, home: home)
            XCTAssertNotNil(c.problem, junk)
            var stripped = c
            stripped.problem = nil
            XCTAssertEqual(stripped, Config(), junk)
            XCTAssertEqual(FileManager.default.contents(atPath: url.path), Data(junk.utf8), "never rewritten")
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date, before)
        }

        // A wrong type takes its default and is named; the good keys still apply.
        let mixed = Config.load(write(#"{"hotkey": 5, "maxResults": "many", "font": "Menlo", "roots": ["~/papers"]}"#, t), home: home)
        XCTAssertEqual(mixed.hotkey, "option+space")
        XCTAssertEqual(mixed.maxResults, 50)
        XCTAssertEqual(mixed.font, "Menlo")
        XCTAssertEqual(mixed.roots, ["/Users/someone/papers"])
        XCTAssertTrue(mixed.problem?.contains("hotkey") ?? false)
        XCTAssertTrue(mixed.problem?.contains("maxResults") ?? false)
        XCTAssertFalse(mixed.problem?.contains("font") ?? true)

        // A JSON boolean is not a number.
        XCTAssertNotNil(Config.parse(Data(#"{"maxResults": true}"#.utf8)).problem)
    }

    func testKeysAndUnknownKeys() {
        let c = Config.parse(Data(#"""
            {"hotkey": "cmd+space", "roots": ["~", "/Volumes/Data"], "exclude": ["~/scratch", "build", "a/b/"],
             "maxResults": 30, "font": "Iosevka", "colour": "dark", "nested": {"x": 1}}
            """#.utf8), home: home)
        XCTAssertNil(c.problem, "unknown keys are ignored, not reported")
        XCTAssertEqual(c.hotkey, "cmd+space")
        XCTAssertEqual(c.roots, ["/Users/someone", "/Volumes/Data"])
        XCTAssertEqual(c.exclude, ["/Users/someone/scratch", "build", "a/b/"])
        XCTAssertEqual(c.maxResults, 30)
        XCTAssertEqual(c.font, "Iosevka")

        let s = c.scope(home: home)
        XCTAssertEqual(s.roots, ["/Users/someone", "/Volumes/Data"])
        XCTAssertTrue(s.excludedPaths.contains("/Users/someone/scratch"))
        XCTAssertTrue(s.excludedPaths.contains("/Users/someone/Library"), "§6.1 default exclusion stays")
        XCTAssertTrue(s.excludedNames.contains("build"))
        XCTAssertTrue(s.excludedNames.contains("node_modules"))
        XCTAssertTrue(s.excludedSuffixes.contains("a/b"))
    }

    func testDefaultScopeIsTheContractsScope() {
        XCTAssertEqual(Config().scope(home: home), Scope.defaults(home: home))
    }

    func testStateLocations() {
        let env = ["SEEK_HOME": "/tmp/sh"]
        XCTAssertEqual(SeekPaths.config(environment: env).path, "/tmp/sh/config.json")
        XCTAssertEqual(SeekPaths.frecency(environment: env).path, "/tmp/sh/frecency.json")
        XCTAssertEqual(SeekPaths.snapshot(environment: env).path, "/tmp/sh/index.snapshot")
        XCTAssertTrue(SeekPaths.config(environment: [:]).path.hasSuffix("/.config/seek/config.json"))
        XCTAssertTrue(SeekPaths.frecency(environment: [:]).path.hasSuffix("/Library/Application Support/Seek/frecency.json"))
    }

    /// §7.3, §8.21: `theme` was withdrawn (2026-12-14) and is now an unknown key like any other —
    /// ignored, no problem, every other key read as written. A file written while themes existed
    /// keeps working without a message the owner can do nothing about.
    func testThemeIsAnUnknownKey() {
        for value in [#""tokyo-night""#, #""system""#, #""solarized""#, "3", "null"] {
            let c = Config.parse(Data(#"{"theme": \#(value), "maxResults": 7, "font": "Menlo"}"#.utf8))
            XCTAssertNil(c.problem, value)
            XCTAssertEqual(c, Config(maxResults: 7, font: "Menlo"), value)
        }
        let unknown = Config.parse(Data(#"{"colour": "blue", "maxResults": 7, "font": "Menlo"}"#.utf8))
        XCTAssertEqual(unknown, Config(maxResults: 7, font: "Menlo"), "the same as any other unknown key")
    }

    /// §7.3, §8.18: `terminal` and `editor`. Well-formed templates are taken as written; a malformed
    /// template takes its default and is named.
    func testLaunchTemplates() {
        let ok = Config.parse(Data(#"""
            {"terminal": ["/usr/bin/open", "-a", "WezTerm", "{dir}"],
             "editor": ["/opt/homebrew/bin/code", "--goto", "{file}"]}
            """#.utf8))
        XCTAssertNil(ok.problem)
        XCTAssertEqual(ok.terminal, ["/usr/bin/open", "-a", "WezTerm", "{dir}"])
        XCTAssertEqual(ok.editor, ["/opt/homebrew/bin/code", "--goto", "{file}"])
        XCTAssertNil(Config().terminal)

        let nulls = Config.parse(Data(#"{"terminal": null, "editor": null}"#.utf8))
        XCTAssertNil(nulls.problem, "null means the default, as for font")
        XCTAssertNil(nulls.terminal)

        for (json, key) in [
            (#"{"terminal": "open -a Terminal {dir}"}"#, "terminal"),  // a shell string, not an argv
            (#"{"terminal": []}"#, "terminal"),
            (#"{"terminal": ["/usr/bin/open", "-a", "Terminal"]}"#, "terminal"),  // no placeholder
            (#"{"editor": ["{file}"]}"#, "editor"),  // the program is a placeholder
            (#"{"editor": ["", "{file}"]}"#, "editor"),
            (#"{"editor": ["nvim", 3]}"#, "editor"),
        ] {
            let c = Config.parse(Data(json.utf8))
            XCTAssertTrue(c.problem?.contains(key) ?? false, json)
            XCTAssertNil(c.terminal, json)
            XCTAssertNil(c.editor, json)
        }
    }
}
