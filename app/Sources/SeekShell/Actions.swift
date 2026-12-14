import Foundation
import SeekAPI

/// The ⌘K action menu (docs/ARCHITECTURE.md §8.18), with no AppKit: the list per kind, the argv
/// templates for the terminal and the editor, and the menu's state machine. Every action is a
/// variant of open, reveal or copy (§1), except Move to Trash, which is offered only for the files
/// and folders `TrashPolicy` allows and runs only from its confirmation level (§8.22); nothing here
/// renames or permanently deletes a file.

/// An application macOS offers to open a file with (Open With ▸).
public struct AppChoice: Equatable, Sendable, Codable {
    public var name: String
    public var path: String
    public init(name: String, path: String) { (self.name, self.path) = (name, path) }
}

/// Where Open With ▸ gets its applications; the app asks LaunchServices, tests and `--render` a fixture.
public protocol AppChooser: AnyObject {
    /// The applications that can open `path`, the default first.
    func applications(toOpen path: String) -> [AppChoice]
}

public final class FixtureAppChooser: AppChooser {
    public static let apps = [
        AppChoice(name: "Preview", path: "/System/Applications/Preview.app"),
        AppChoice(name: "Safari", path: "/Applications/Safari.app"),
    ]
    public init() {}
    public func applications(toOpen path: String) -> [AppChoice] { Self.apps }
}

public enum ItemAction: Equatable, Sendable {
    case open, reveal, openWithMenu, openWith(AppChoice), terminal, editor
    case copyPath, copyTildePath, copyName, copyBundleID, scopeIn
    /// §8.22: `trashMenu` opens the confirmation level; only its `trash` item moves anything; `cancel` backs out.
    case trashMenu, trash, cancel

    public var isCopy: Bool { [.copyPath, .copyTildePath, .copyName, .copyBundleID].contains(self) }
}

public struct ActionItem: Equatable, Sendable {
    public var title: String
    public var action: ItemAction
    public init(_ title: String, _ action: ItemAction) { (self.title, self.action) = (title, action) }
}

public enum ActionList {
    public static let openWithTitle = "Open With ▸"
    public static let trashTitle = "Move to Trash"

    /// §8.18: the actions for a row, in menu order; `trash` (§8.22: `TrashPolicy` allows it) appends Move to Trash.
    public static func items(for hit: SearchHit, trash: Bool = false) -> [ActionItem] {
        base(for: hit) + (trash ? [ActionItem(trashTitle, .trashMenu)] : [])
    }

    /// §8.22: the confirmation level — Move to Trash selected, Cancel below.
    public static let trashConfirm = [ActionItem(trashTitle, .trash), ActionItem("Cancel", .cancel)]

    /// §8.22: the confirmation level's title, naming the item and saying when it is a folder.
    public static func trashQuestion(for hit: SearchHit) -> String {
        let name = (hit.path as NSString).lastPathComponent
        return hit.kind == .directory ? "Move the folder “\(name)” to the Trash?" : "Move “\(name)” to the Trash?"
    }

    private static func base(for hit: SearchHit) -> [ActionItem] {
        switch hit.kind {
        case .file:
            return [
                ActionItem("Open", .open), ActionItem("Reveal in Finder", .reveal),
                ActionItem(openWithTitle, .openWithMenu), ActionItem("Open Folder in Terminal", .terminal),
                ActionItem("Open in Editor", .editor), ActionItem("Copy Path", .copyPath),
                ActionItem("Copy Path with ~", .copyTildePath), ActionItem("Copy Name", .copyName),
                ActionItem("Search in Folder", .scopeIn),
            ]
        case .directory:
            return [
                ActionItem("Open in Finder", .open), ActionItem("Open in Terminal", .terminal),
                ActionItem("Search Inside", .scopeIn), ActionItem("Copy Path", .copyPath),
                ActionItem("Copy Path with ~", .copyTildePath), ActionItem("Copy Name", .copyName),
            ]
        case .app:
            return [ActionItem("Open", .open), ActionItem("Reveal in Finder", .reveal)]
                + (hit.bundleID.map { _ in [ActionItem("Copy Bundle Identifier", .copyBundleID)] } ?? [])
                + [ActionItem("Copy Path", .copyPath)]
        }
    }

    public static func openWith(_ apps: [AppChoice]) -> [ActionItem] { apps.map { ActionItem($0.name, .openWith($0)) } }
}

/// §8.18: the terminal and editor argv templates (config `terminal`, `editor`, validated by
/// `Config.isTemplate` in the core). They are run as an argv, never through a shell.
public struct LaunchTemplates: Equatable, Sendable {
    public var terminal: [String]
    public var editor: [String]

    public init(terminal: [String], editor: [String]) { (self.terminal, self.editor) = (terminal, editor) }

    public static let ghosttyApp = "/Applications/Ghostty.app"

    /// Ghostty, per its `--help`: launching the emulator from its CLI is unsupported on macOS, so
    /// `open -na Ghostty.app --args …` (a new window even when it runs) with config keys as flags and
    /// `-e` for the command. Without Ghostty: Terminal.app for a folder, the system opener for "editor".
    public static func defaults(ghosttyInstalled: Bool) -> LaunchTemplates {
        guard ghosttyInstalled else {
            return LaunchTemplates(terminal: ["/usr/bin/open", "-a", "Terminal", "{dir}"], editor: ["/usr/bin/open", "{file}"])
        }
        let ghostty = ["/usr/bin/open", "-na", ghosttyApp, "--args", "--working-directory={dir}"]
        return LaunchTemplates(terminal: ghostty, editor: ghostty + ["-e", "nvim", "{file}"])
    }

    /// The config's templates where given, the defaults elsewhere.
    public static func resolve(terminal: [String]?, editor: [String]?,
                               ghosttyInstalled: Bool = FileManager.default.fileExists(atPath: ghosttyApp)) -> LaunchTemplates {
        let d = defaults(ghosttyInstalled: ghosttyInstalled)
        return LaunchTemplates(terminal: terminal ?? d.terminal, editor: editor ?? d.editor)
    }

    /// Substitutes `{dir}` and `{file}` in each element in one left-to-right pass, so text a path
    /// brings in (a file named `{dir}`) is never substituted again. Each element stays one argument.
    public static func substitute(_ template: [String], dir: String, file: String) -> [String] {
        template.map { element in
            var out = "", rest = Substring(element)
            while let open = rest.firstIndex(of: "{") {
                out += rest[..<open]
                let tail = rest[open...]
                if tail.hasPrefix("{dir}") {
                    out += dir
                    rest = tail.dropFirst(5)
                } else if tail.hasPrefix("{file}") {
                    out += file
                    rest = tail.dropFirst(6)
                } else {
                    out += "{"
                    rest = tail.dropFirst()
                }
            }
            return out + rest
        }
    }
}

/// What running an action does, computed before (or instead of, for a dry run) performing it.
public enum ActionPlan: Equatable, Sendable {
    case open(String), reveal(String), openWith(path: String, app: String), launch([String])
    case copy(String), scope(String), submenu([ActionItem])
    /// §8.22: move this path to the Trash (the confirmation level's item); `back` is its Cancel.
    case trash(String), back
}

/// §8.22: which rows Move to Trash is offered for. A refusal is a reason; nil means offered.
public enum TrashPolicy {
    public static func refusal(_ hit: SearchHit, home: String, indexRoots: [String], scope: String?) -> String? {
        let path = (hit.path as NSString).standardizingPath
        func same(_ other: String) -> Bool { (other as NSString).standardizingPath == path }
        if hit.kind == .app || path.hasSuffix(".app") { return "an application" }
        if same(home) { return "the home folder" }
        if indexRoots.contains(where: same) { return "an indexed folder" }
        let parent = (path as NSString).deletingLastPathComponent
        if path == "/" || parent == "/Volumes" { return "a volume" }
        if let scope, same(scope) { return "the folder being listed" }
        return nil
    }
}

/// The menu's state: a stack of levels (the root, then Open With ▸), a filter and a selection.
public struct ActionMenu: Equatable, Sendable {
    public let hit: SearchHit
    private var levels: [[ActionItem]]
    /// A level's own title (the trash confirmation's question); nil for the root and Open With ▸.
    private var titles: [String?]
    public private(set) var filter = ""
    /// Into `items`; nil when the filter leaves nothing.
    public private(set) var selected: Int?

    public init(hit: SearchHit, trash: Bool = false) {
        self.hit = hit
        levels = [ActionList.items(for: hit, trash: trash)]
        titles = [nil]
        selected = 0
    }

    public var depth: Int { levels.count }
    public var title: String? { titles[titles.count - 1] }
    /// The current level, filtered by case-insensitive substring of the title.
    public var items: [ActionItem] {
        let all = levels[levels.count - 1]
        guard !filter.isEmpty else { return all }
        return all.filter { $0.title.range(of: filter, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
    public var selectedItem: ActionItem? { selected.map { items[$0] } }

    public mutating func move(by delta: Int) {
        guard !items.isEmpty else { return }
        selected = min(max((selected ?? 0) + delta, 0), items.count - 1)
    }

    public mutating func setFilter(_ text: String) {
        filter = text
        selected = items.isEmpty ? nil : 0
    }

    public mutating func push(_ level: [ActionItem], title: String? = nil) {
        levels.append(level)
        titles.append(title)
        setFilter("")
    }

    /// Back one level; false at the root.
    public mutating func pop() -> Bool {
        guard levels.count > 1 else { return false }
        levels.removeLast()
        titles.removeLast()
        setFilter("")
        return true
    }
}
