// Seek — the AppKit shell (docs/ARCHITECTURE.md §8, §9). Everything lives in SeekShell; this file
// chooses the engine and fills the shell's settings from the config file (§7.3).
//
// `SEEK_ENGINE=fixture` runs on the FixtureEngine (scripts/e2e-quiet.sh); `--render` always does.

import Foundation
import SeekAPI
import SeekCore
import SeekShell

extension Engine: EngineLifecycle {
    public func startIndexing() { start(watch: true) }
    public func stopIndexing() { stop() }
}

/// Open Config's text for a missing file: every key at its default, roots in `~` form.
func defaultConfigText(home: String = NSHomeDirectory()) -> String {
    let roots = Scope.defaults(home: home).roots.map { $0.hasPrefix(home + "/") ? "~" + $0.dropFirst(home.count) : $0 }
    let object: [String: Any] = [
        "hotkey": Config.defaultHotkey, "maxResults": Config.defaultMaxResults, "font": NSNull(),
        "theme": Config.defaultTheme, "terminal": NSNull(), "editor": NSNull(),
        "roots": roots, "exclude": [String](),
    ]
    let data = (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
    return String(decoding: data, as: UTF8.self) + "\n"
}

let environment = ProcessInfo.processInfo.environment
let paths = Engine.Paths.current(environment: environment)
let config = Config.load(paths.config)
var settings = ShellSettings.fromEnvironment(environment)
settings.hotkey = config.hotkey
settings.fontFamily = config.font
settings.maxResults = config.maxResults
settings.theme = config.theme
settings.terminal = config.terminal
settings.editor = config.editor
settings.defaultConfig = defaultConfigText()
let fixture = environment["SEEK_ENGINE"] == "fixture"

MainActor.assumeIsolated {
    SeekMain.run(
        arguments: CommandLine.arguments,
        settings: settings,
        makeEngine: { fixture ? FixtureEngine() as SearchEngine : Engine(config: config, paths: paths) })
}
