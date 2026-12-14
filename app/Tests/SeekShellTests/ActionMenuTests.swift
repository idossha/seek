// The ⌘K action menu (docs/ARCHITECTURE.md §8.18): the list per kind, the argv templates (hostile
// paths stay one argument, through a real `Process`), the menu's keys through the panel, ↩ in the
// menu recording frecency and history exactly as a plain ↩, Open With ▸, Search in Folder as Tab,
// and the `--ctl` surface over a real socket.
//
// Where the numbers come from: the action titles and the default argv are the contract's literal
// text (§8.18); expected paths are the FixtureEngine's literal paths; recorded actions are parsed
// back from the RecordingOpener's file; the hostile-path proof is the file `/usr/bin/touch` created,
// listed back by FileManager. No window is shown and nothing is opened or launched except `touch`
// in a temp directory. Reproduce: `swift test --package-path app --filter ActionMenuTests`. 2026-12-14.

import AppKit
import SeekAPI
import XCTest

@testable import SeekShell

final class ActionListTests: XCTestCase {
    let file = SearchHit(kind: .file, path: "/Users/x/Documents/a.pdf", title: "a.pdf")
    let folder = SearchHit(kind: .directory, path: "/Users/x/Documents", title: "Documents")
    let app = SearchHit(kind: .app, path: "/Applications/Safari.app", title: "Safari", bundleID: "com.apple.Safari")

    func testActionsPerKind() {
        XCTAssertEqual(ActionList.items(for: file).map(\.title), [
            "Open", "Reveal in Finder", "Open With ▸", "Open Folder in Terminal", "Open in Editor", "Copy Path",
            "Copy Path with ~", "Copy Name", "Search in Folder",
        ])
        XCTAssertEqual(ActionList.items(for: folder).map(\.title), [
            "Open in Finder", "Open in Terminal", "Search Inside", "Copy Path", "Copy Path with ~", "Copy Name",
        ])
        XCTAssertEqual(ActionList.items(for: app).map(\.title), ["Open", "Reveal in Finder", "Copy Bundle Identifier", "Copy Path"])
        var noID = app
        noID.bundleID = nil
        XCTAssertEqual(ActionList.items(for: noID).map(\.title), ["Open", "Reveal in Finder", "Copy Path"])
        // §1: nothing that changes a file is offered unless §8.22 allows Move to Trash (TrashTests).
        let all = [file, folder, app].flatMap { ActionList.items(for: $0).map { $0.title.lowercased() } }
        for word in ["trash", "delete", "rename", "move", "duplicate"] {
            XCTAssertFalse(all.contains { $0.contains(word) }, word)
        }
    }

    func testFilterIsACaseInsensitiveSubstring() {
        var menu = ActionMenu(hit: file)
        menu.setFilter("COPY")
        XCTAssertEqual(menu.items.map(\.title), ["Copy Path", "Copy Path with ~", "Copy Name"])
        XCTAssertEqual(menu.selected, 0)
        menu.move(by: 5)
        XCTAssertEqual(menu.selectedItem?.title, "Copy Name")
        menu.setFilter("zz")
        XCTAssertNil(menu.selected)
        XCTAssertNil(menu.selectedItem)
        menu.move(by: 1)
        XCTAssertNil(menu.selected)
    }

    func testDefaultTemplates() {
        XCTAssertEqual(LaunchTemplates.defaults(ghosttyInstalled: true), LaunchTemplates(
            terminal: ["/usr/bin/open", "-na", "/Applications/Ghostty.app", "--args", "--working-directory={dir}"],
            editor: ["/usr/bin/open", "-na", "/Applications/Ghostty.app", "--args", "--working-directory={dir}", "-e", "nvim", "{file}"]))
        XCTAssertEqual(LaunchTemplates.defaults(ghosttyInstalled: false), LaunchTemplates(
            terminal: ["/usr/bin/open", "-a", "Terminal", "{dir}"], editor: ["/usr/bin/open", "{file}"]))
        let mixed = LaunchTemplates.resolve(terminal: ["/usr/bin/open", "-a", "WezTerm", "{dir}"], editor: nil, ghosttyInstalled: false)
        XCTAssertEqual(mixed.terminal, ["/usr/bin/open", "-a", "WezTerm", "{dir}"])
        XCTAssertEqual(mixed.editor, ["/usr/bin/open", "{file}"])
    }

    /// Paths that a shell would split, expand or execute, and one that names a placeholder itself.
    static let hostile = [
        "/tmp/My Files/report final.pdf",
        "/tmp/it's \"quoted\".txt",
        "/tmp/$(touch pwned) `id` ; rm -rf ~ && echo.txt",
        "/tmp/{dir} and {file}.txt",
        "/tmp/new\nline.txt",
    ]

    func testSubstitutionKeepsEachPathOneArgumentAndNeverRescans() {
        let template = ["/usr/bin/tool", "--cwd={dir}", "{file}", "-x", "{dir}/{file}", "{nope}"]
        for path in Self.hostile {
            let dir = (path as NSString).deletingLastPathComponent
            let argv = LaunchTemplates.substitute(template, dir: dir, file: path)
            XCTAssertEqual(argv, ["/usr/bin/tool", "--cwd=\(dir)", path, "-x", "\(dir)/\(path)", "{nope}"], path)
        }
    }

    /// The real launcher: `/usr/bin/touch {file}` through `WorkspaceOpener.launch` creates exactly
    /// the hostile name — one argument, no shell — and nothing the name's shell syntax would have run.
    func testLaunchPassesHostilePathsAsOneArgument() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("seek-argv-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let names = Self.hostile.map { ($0 as NSString).lastPathComponent }
        let opener = WorkspaceOpener()
        for name in names {
            opener.launch(LaunchTemplates.substitute(["/usr/bin/touch", "{file}"], dir: dir.path, file: dir.path + "/" + name))
        }
        let deadline = Date().addingTimeInterval(5)
        var listed: [String] = []
        while Date() < deadline {
            listed = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            if listed.count >= names.count { break }
            Thread.sleep(forTimeInterval: 0.02)
        }
        XCTAssertEqual(Set(listed), Set(names), "each path arrived as exactly one argument")
        XCTAssertFalse(FileManager.default.fileExists(atPath: FileManager.default.currentDirectoryPath + "/pwned"))
    }

    func testProgramResolution() {
        XCTAssertEqual(WorkspaceOpener.resolve("/usr/bin/touch"), "/usr/bin/touch")
        XCTAssertEqual(WorkspaceOpener.resolve("touch", path: "/nope:/usr/bin"), "/usr/bin/touch")
        XCTAssertNil(WorkspaceOpener.resolve("/no/such/program"))
        XCTAssertNil(WorkspaceOpener.resolve("no-such-program-seek", path: "/usr/bin"))
    }
}

@MainActor
final class ActionMenuPanelTests: XCTestCase {
    var dir: URL!
    let templates = LaunchTemplates(terminal: ["/usr/bin/term", "--cwd={dir}"], editor: ["/usr/bin/ed", "{file}"])

    override func setUp() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("seek-menu-\(UUID().uuidString)")
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    func make(_ text: String) async -> (PanelController, FixtureEngine, RecordingOpener) {
        let engine = FixtureEngine()
        let opener = RecordingOpener(file: dir.appendingPathComponent("actions-\(UUID().uuidString).jsonl"))
        // The fixture's paths are fictional: none "exists", so Move to Trash (§8.22, TrashTests) is never offered here.
        let controller = SearchController(engine: engine, opener: opener, historyFile: dir.appendingPathComponent("h-\(UUID().uuidString).json"),
                                          templates: templates, exists: { _ in false })
        let pc = PanelController(controller: controller, fontFamily: nil, quiet: true, loadIcons: false, previewRestDelay: 0)
        pc.show()
        pc.type(text)
        await controller.latest?.value
        return (pc, engine, opener)
    }

    func records(_ opener: RecordingOpener) throws -> [[String: Any]] {
        guard FileManager.default.fileExists(atPath: opener.file.path) else { return [] }
        return try String(contentsOf: opener.file, encoding: .utf8).split(separator: "\n").map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
    }

    func testKeysDriveTheMenuAndEscOrCmdKCloseOnlyIt() async throws {
        let (pc, _, opener) = await make("corsten")
        let c = pc.controller
        XCTAssertEqual(c.selectedHit?.title, "Corsten_2016_Stimulating-Reef-Recovery.pdf")
        pc.perform(.toggleMenu)
        XCTAssertEqual(c.menu?.items.count, 9)
        XCTAssertFalse(pc.menuView.isHidden)
        pc.perform(.moveDown); pc.perform(.selectDown); pc.perform(.selectUp)
        XCTAssertEqual(c.menu?.selectedItem?.title, "Reveal in Finder")
        pc.perform(.moveUp); pc.perform(.moveUp)
        XCTAssertEqual(c.menu?.selected, 0, "↑ in the menu never enters history mode")
        XCTAssertFalse(c.inHistory)
        XCTAssertTrue(pc.typeIntoMenu("cop"))
        XCTAssertTrue(pc.typeIntoMenu("y"))
        XCTAssertEqual(c.menu?.items.map(\.title), ["Copy Path", "Copy Path with ~", "Copy Name"])
        pc.perform(.deleteBackward)
        XCTAssertEqual(c.menu?.filter, "cop")
        XCTAssertEqual(c.query, "corsten", "typing into the menu never touches the search")
        pc.perform(.scopeIn); pc.perform(.togglePreview)
        XCTAssertTrue(c.scopes.isEmpty, "keys the menu has no use for are swallowed")
        XCTAssertTrue(pc.previewOn)
        pc.perform(.hide)
        XCTAssertNil(c.menu)
        XCTAssertTrue(pc.isShown, "Esc closes the menu only")
        XCTAssertTrue(pc.menuView.isHidden)
        XCTAssertFalse(pc.typeIntoMenu("x"), "closed: typing is the field's")
        pc.perform(.toggleMenu)
        pc.perform(.toggleMenu)
        XCTAssertNil(c.menu)
        XCTAssertTrue(pc.isShown, "⌘K closes the menu only")
        XCTAssertTrue(try records(opener).isEmpty)
    }

    /// §8.18, §8.6, §8.17: ↩ on Open in the menu records exactly what a plain ↩ records.
    func testMenuReturnRecordsFrecencyAndHistoryLikePlainReturn() async throws {
        let (plain, plainEngine, plainOpener) = await make("corsten")
        plain.perform(.open)
        let (menu, menuEngine, menuOpener) = await make("corsten")
        menu.perform(.toggleMenu)
        menu.perform(.open)
        XCTAssertFalse(menu.isShown, "Open hides the panel")
        XCTAssertFalse(plainEngine.recordedActivations.isEmpty, "has an activation to compare")
        XCTAssertEqual(menuEngine.recordedActivations.map(\.path), plainEngine.recordedActivations.map(\.path))
        XCTAssertEqual(menuEngine.recordedActivations.map(\.query), plainEngine.recordedActivations.map(\.query))
        XCTAssertEqual(menu.controller.history, plain.controller.history)
        XCTAssertEqual(menu.controller.history.searches, ["corsten"])
        XCTAssertEqual(try records(menuOpener).map { $0 as NSDictionary }, try records(plainOpener).map { $0 as NSDictionary })
    }

    func testEveryFileActionRecordsItsPlan() async throws {
        let path = NSHomeDirectory() + "/Documents/Papers/Corsten_2016_Stimulating-Reef-Recovery.pdf"
        let folder = (path as NSString).deletingLastPathComponent
        let expected: [String: (record: NSDictionary, hides: Bool)] = [
            "Reveal in Finder": (["action": "reveal", "path": path], true),
            "Open Folder in Terminal": (["action": "launch", "argv": ["/usr/bin/term", "--cwd=\(folder)"]], true),
            "Open in Editor": (["action": "launch", "argv": ["/usr/bin/ed", path]], true),
            "Copy Path": (["action": "copyPath", "path": path], false),
            "Copy Path with ~": (["action": "copy", "text": "~/Documents/Papers/Corsten_2016_Stimulating-Reef-Recovery.pdf"], false),
            "Copy Name": (["action": "copy", "text": "Corsten_2016_Stimulating-Reef-Recovery.pdf"], false),
        ]
        for (title, want) in expected {
            let (pc, engine, opener) = await make("corsten")
            pc.perform(.toggleMenu)
            XCTAssertTrue(pc.typeIntoMenu(title))
            XCTAssertEqual(pc.controller.menu?.selectedItem?.title, title)
            pc.perform(.open)
            XCTAssertEqual(try records(opener).map { $0 as NSDictionary }, [want.record], title)
            XCTAssertEqual(pc.isShown, !want.hides, title)
            XCTAssertEqual(engine.recordedActivations.map(\.path), [path], "\(title) records the activation")
            XCTAssertNil(pc.controller.menu)
        }
    }

    func testOpenWithSubmenuAndEscBacksOut() async throws {
        let (pc, engine, opener) = await make("corsten")
        pc.perform(.toggleMenu)
        _ = pc.typeIntoMenu("open with")
        pc.perform(.open)
        XCTAssertEqual(pc.controller.menu?.depth, 2)
        XCTAssertEqual(pc.controller.menu?.items.map(\.title), FixtureAppChooser.apps.map(\.name))
        XCTAssertTrue(engine.recordedActivations.isEmpty, "opening the submenu is not an activation")
        pc.perform(.hide)
        XCTAssertEqual(pc.controller.menu?.depth, 1, "Esc backs out of Open With first")
        XCTAssertEqual(pc.controller.menu?.filter, "", "backing out clears the filter")
        _ = pc.typeIntoMenu("with")
        pc.perform(.open)
        XCTAssertEqual(pc.controller.menu?.depth, 2)
        pc.perform(.moveDown)
        pc.perform(.open)
        let path = NSHomeDirectory() + "/Documents/Papers/Corsten_2016_Stimulating-Reef-Recovery.pdf"
        XCTAssertEqual(try records(opener).map { $0 as NSDictionary },
                       [["action": "openWith", "path": path, "app": "/Applications/Safari.app"] as NSDictionary])
        XCTAssertFalse(pc.isShown)
    }

    /// Search in Folder / Search Inside are Tab: the scope is entered, nothing is recorded, the panel stays.
    func testSearchInFolderIsTab() async throws {
        let (pc, engine, opener) = await make("corsten")
        pc.perform(.toggleMenu)
        _ = pc.typeIntoMenu("search")
        pc.perform(.open)
        await pc.controller.latest?.value
        XCTAssertEqual(pc.controller.scopes, [NSHomeDirectory() + "/Documents/Papers"])
        XCTAssertTrue(pc.isShown)
        XCTAssertNil(pc.controller.menu)
        XCTAssertTrue(engine.recordedActivations.isEmpty)
        XCTAssertTrue(try records(opener).isEmpty)
    }

    func testDirectoryAndAppActions() async throws {
        let (dirPanel, _, dirOpener) = await make("Coral-Reefs")
        XCTAssertEqual(dirPanel.controller.selectedHit?.kind, .directory)
        dirPanel.perform(.toggleMenu)
        _ = dirPanel.typeIntoMenu("terminal")
        dirPanel.perform(.open)
        let folder = NSHomeDirectory() + "/Documents/Papers/Coral-Reefs"
        XCTAssertEqual(try records(dirOpener).map { $0 as NSDictionary },
                       [["action": "launch", "argv": ["/usr/bin/term", "--cwd=\(folder)"]] as NSDictionary], "a folder opens itself")

        let (appPanel, _, appOpener) = await make("safari")
        appPanel.perform(.toggleMenu)
        _ = appPanel.typeIntoMenu("bundle")
        appPanel.perform(.open)
        XCTAssertEqual(try records(appOpener).map { $0 as NSDictionary }, [["action": "copy", "text": "com.apple.Safari"] as NSDictionary])
        XCTAssertTrue(appPanel.isShown, "a copy keeps the panel")
    }

    func testNoMenuWithoutASelection() async {
        let (pc, _, _) = await make("zzzzqqqq")
        pc.perform(.toggleMenu)
        XCTAssertNil(pc.controller.menu)
    }

    /// `--ctl`: `key cmd-k`, navigation, `query` filtering the open menu, `activate --dry-run`
    /// reporting the argv without recording, `activate` recording it.
    func testMenuOverTheSocket() async throws {
        let home = URL(fileURLWithPath: "/tmp/seek-mnu-\(getpid())-\(Int.random(in: 0..<1_000_000))")
        defer { try? FileManager.default.removeItem(at: home) }
        var settings = ShellSettings(quiet: true, nullOpen: true, home: home)
        settings.terminal = ["/usr/bin/open", "-a", "Terminal", "{dir}"]
        let engine = FixtureEngine()
        let shell = Shell(settings: settings, engine: engine, fullDiskAccessProbe: { true })
        shell.start()
        func ctl(_ args: String...) async throws -> [String: Any] {
            let path = settings.socketPath
            let reply = await Task.detached { ControlClient.send(args, to: path) }.value
            let text = try XCTUnwrap(reply)
            XCTAssertFalse(text.hasPrefix("error:"), text)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        }
        _ = try await ctl("toggle")
        _ = try await ctl("query", "corsten")
        let opened = try await ctl("key", "cmd-k")
        let menu = try XCTUnwrap(opened["menu"] as? [String: Any])
        XCTAssertEqual(menu["items"] as? [String], ActionList.items(for: try XCTUnwrap(shell.panel.controller.selectedHit)).map(\.title))
        XCTAssertEqual(menu["selected"] as? Int, 0)
        let moved = try await ctl("key", "ctrl-n")
        XCTAssertEqual((moved["menu"] as? [String: Any])?["selected"] as? Int, 1)
        let filtered = try await ctl("query", "terminal")
        XCTAssertEqual((filtered["menu"] as? [String: Any])?["items"] as? [String], ["Open Folder in Terminal"])
        XCTAssertEqual(filtered["query"] as? String, "corsten", "the search text is unchanged")
        let folder = NSHomeDirectory() + "/Documents/Papers"
        let dry = try await ctl("activate", "--dry-run")
        XCTAssertEqual(dry["argv"] as? [String], ["/usr/bin/open", "-a", "Terminal", folder])
        XCTAssertEqual(dry["action"] as? String, "Open Folder in Terminal")
        XCTAssertFalse(FileManager.default.fileExists(atPath: settings.actionsFile.path), "dry run records nothing")
        XCTAssertTrue(engine.recordedActivations.isEmpty)
        let done = try await ctl("activate")
        XCTAssertEqual(done["argv"] as? [String], ["/usr/bin/open", "-a", "Terminal", folder])
        XCTAssertEqual(done["shown"] as? Bool, false)
        let line = try String(contentsOf: settings.actionsFile, encoding: .utf8).trimmingCharacters(in: .newlines)
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? NSDictionary)
        XCTAssertEqual(record, ["action": "launch", "argv": ["/usr/bin/open", "-a", "Terminal", folder]] as NSDictionary)
        XCTAssertEqual(engine.recordedActivations.count, 1)
    }
}
