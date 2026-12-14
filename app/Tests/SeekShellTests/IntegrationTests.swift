// M4 integration seams of the shell (docs/ARCHITECTURE.md §8.7–8.9, §8.11, §10 #4), against an
// in-process quiet Shell over a real socket in a temp SEEK_HOME: a stale socket left by a crashed
// instance neither blocks launch nor reads as a running instance; the status menu names unreadable
// roots and engine problems; a Full Disk Access grant seen at summon triggers exactly one rebuild;
// the menu's actions run through the null opener (nothing is opened, no login item is touched);
// engine start and stop bracket the run; the log file is size-capped.
//
// Where the numbers come from: menu titles and footer strings are built from the fixture status and
// problems this file passes in; recorded actions are parsed back from disk; the rebuild count is the
// FixtureEngine's own counter. Reproduce: `swift test --package-path app --filter IntegrationTests`.
// The bundled-process versions are scripts/e2e-engine.sh and scripts/e2e-quiet.sh. 2026-12-13.

import AppKit
import Darwin
import SeekAPI
import XCTest

@testable import SeekShell

@MainActor
final class IntegrationTests: XCTestCase {
    var home: URL!

    override func setUp() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        // Short path: sun_path holds 104 bytes.
        home = URL(fileURLWithPath: "/tmp/seek-it-\(getpid())-\(Int.random(in: 0..<1_000_000))")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: home) }

    func ctl(_ shell: Shell, _ args: String...) async throws -> [String: Any] {
        let path = shell.settings.socketPath
        let reply = await Task.detached { ControlClient.send(args, to: path) }.value
        let text = try XCTUnwrap(reply, "no answer on the socket")
        XCTAssertFalse(text.hasPrefix("error:"), text)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    func actions(_ settings: ShellSettings) throws -> [[String: String]] {
        guard FileManager.default.fileExists(atPath: settings.actionsFile.path) else { return [] }
        return try String(contentsOf: settings.actionsFile, encoding: .utf8).split(separator: "\n").map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: String])
        }
    }

    /// §8.7: a crashed instance leaves `ctl.sock` with nobody listening. Connecting fails, so it is
    /// not taken for a running instance, and the new server unlinks it and binds.
    func testStaleSocketDoesNotBlockLaunch() async throws {
        let settings = ShellSettings(quiet: true, nullOpen: true, home: home)
        let path = settings.socketPath
        // A socket file with no listener: bind, then close without unlink — what a crash leaves.
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        XCTAssertEqual(bound, 0)
        close(fd)
        var st = stat()
        XCTAssertEqual(lstat(path, &st), 0)
        XCTAssertEqual(st.st_mode & S_IFMT, S_IFSOCK, "the stale file is a socket")
        let probe = await Task.detached { ControlClient.send(["toggle"], to: path) }.value
        XCTAssertNil(probe, "a stale socket is not a running instance")

        let shell = Shell(settings: settings, engine: FixtureEngine(), fullDiskAccessProbe: { true })
        shell.start()
        let status = try await ctl(shell, "status")
        XCTAssertEqual(status["quiet"] as? Bool, true)
        shell.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        XCTAssertNotEqual(lstat(path, &st), 0, "quit removes the socket")
    }

    /// §8.8, §8.9: the menu and the footer name what cannot be read and every engine problem.
    func testMenuAndFooterNameUnreadableRootsAndProblems() async throws {
        let h = NSHomeDirectory()
        let status = EngineStatus(state: .ready, fileCount: 1200, directoryCount: 30, appCount: 7,
                                  unreadableRoots: [h + "/Documents", h + "/Desktop"])
        let problem = "config /x/config.json is not a JSON object; defaults are in use"
        let engine = FixtureEngine(status: status, problems: [problem])
        let shell = Shell(settings: ShellSettings(quiet: true, nullOpen: true, home: home), engine: engine,
                          fullDiskAccessProbe: { false })
        shell.start()
        let reply = try await ctl(shell, "status")
        XCTAssertEqual(reply["menu"] as? [String], [
            "Ready — 1,200 files · 30 folders · 7 apps", "Can't read ~/Documents, ~/Desktop", "Problem: " + problem,
            "Rebuild Index", "Open Config", "Clear Search History", "Grant Full Disk Access…", "Launch at Login", "Quit Seek",
        ])
        XCTAssertEqual(reply["fullDiskAccess"] as? Bool, false)
        XCTAssertEqual(reply["problems"] as? [String], [problem])
        XCTAssertEqual(shell.panel.footerText,
                       "Can't read ~/Documents, ~/Desktop — grant Full Disk Access to include them · " + problem)
        shell.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
    }

    /// §7.3, §8.8: a hotkey the config spells wrongly is a problem in the menu, `--ctl status` and
    /// the footer, not only a log line — the owner edits this key to move to ⌘Space. Checked in quiet
    /// mode, where nothing is registered but the spelling is still parsed.
    func testUnparsableHotkeyIsReportedAsAProblem() async throws {
        var settings = ShellSettings(quiet: true, nullOpen: true, home: home)
        settings.hotkey = "hyper+space"
        let shell = Shell(settings: settings, engine: FixtureEngine(), fullDiskAccessProbe: { true })
        shell.start()
        let expected = "hotkey \"hyper+space\" in the config cannot be parsed; option+space is used instead"
        let reply = try await ctl(shell, "status")
        XCTAssertEqual(reply["problems"] as? [String], [expected])
        XCTAssertTrue((reply["menu"] as? [String] ?? []).contains("Problem: " + expected))
        shell.panel.reload()
        XCTAssertEqual(shell.panel.footerText, expected)
        shell.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
    }

    /// §8.8: a Carbon registration that fails (the combination is taken) is a problem too. Quiet mode
    /// never registers, so the decision is checked with the registration's answer injected.
    func testFailedHotkeyRegistrationIsAProblem() {
        let taken = Shell.hotkeyOutcome(spec: "command+space") { _ in "already registered (OSStatus -9878)" }
        XCTAssertEqual(taken.note, "command+space: already registered (OSStatus -9878)")
        XCTAssertEqual(taken.problem, "hotkey command+space could not be registered: already registered (OSStatus -9878)")
        let bad = Shell.hotkeyOutcome(spec: "banana") { _ in nil }
        XCTAssertEqual(bad.note, "option+space: registered")
        XCTAssertEqual(bad.problem, "hotkey \"banana\" in the config cannot be parsed; option+space is used instead")
        let fine = Shell.hotkeyOutcome(spec: "option+space") { _ in nil }
        XCTAssertNil(fine.problem)
    }

    /// §8.9: the grant is re-checked on every summon; absent → present rebuilds once, and only then.
    func testFullDiskAccessGrantRebuildsOnce() async throws {
        var granted = false
        let engine = FixtureEngine()
        let shell = Shell(settings: ShellSettings(quiet: true, nullOpen: true, home: home), engine: engine,
                          fullDiskAccessProbe: { granted })
        shell.start()
        _ = try await ctl(shell, "toggle")
        _ = try await ctl(shell, "toggle")
        XCTAssertEqual(engine.rebuildCount, 0, "no grant, no rebuild")
        granted = true
        let shown = try await ctl(shell, "toggle")
        XCTAssertEqual(shown["shown"] as? Bool, true)
        XCTAssertEqual(engine.rebuildCount, 1, "the grant appeared: one rebuild")
        _ = try await ctl(shell, "toggle")
        _ = try await ctl(shell, "toggle")
        XCTAssertEqual(engine.rebuildCount, 1, "still granted: no further rebuild")
        let status = try await ctl(shell, "status")
        XCTAssertEqual(status["fullDiskAccess"] as? Bool, true)
        shell.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
    }

    /// §10 #4: a summon reports its handler-to-front time; a hide reports none.
    func testToggleReportsSummonTime() async throws {
        let shell = Shell(settings: ShellSettings(quiet: true, nullOpen: true, home: home), engine: FixtureEngine(),
                          fullDiskAccessProbe: { true })
        shell.start()
        let shown = try await ctl(shell, "toggle")
        let ms = try XCTUnwrap(shown["summonMs"] as? Double)
        XCTAssertGreaterThan(ms, 0)
        let hidden = try await ctl(shell, "toggle")
        XCTAssertNil(hidden["summonMs"])
        shell.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
    }

    /// §8.8: Open Config creates the file with the defaults only when absent, never overwrites it, and
    /// opens it; Grant Full Disk Access opens the Privacy pane URL — both recorded by the null opener.
    /// The login item and Quit are not reachable from --ctl.
    func testMenuActionsThroughTheNullOpener() async throws {
        var settings = ShellSettings(quiet: true, nullOpen: true, home: home)
        settings.defaultConfig = "{\"hotkey\": \"option+space\"}\n"
        let shell = Shell(settings: settings, engine: FixtureEngine(), fullDiskAccessProbe: { false })
        shell.start()
        let config = settings.configFile
        XCTAssertFalse(FileManager.default.fileExists(atPath: config.path))

        _ = try await ctl(shell, "menu", "Open Config")
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), settings.defaultConfig)
        try Data("{\"maxResults\": 9}".utf8).write(to: config)
        _ = try await ctl(shell, "menu", "Open Config")
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), "{\"maxResults\": 9}", "an existing file is never rewritten")

        _ = try await ctl(shell, "menu", "Grant Full Disk Access…")
        XCTAssertEqual(try actions(settings), [
            ["action": "open", "path": config.path], ["action": "open", "path": config.path],
            ["action": "openURL", "path": FullDiskAccess.settingsURL.absoluteString],
        ])

        for title in ["Launch at Login", "Quit Seek", "Nope"] {
            let reply = await Task.detached { [path = settings.socketPath] in ControlClient.send(["menu", title], to: path) }.value
            XCTAssertEqual(reply?.hasPrefix("error:"), true, title)
        }
        _ = try await ctl(shell, "menu", "Rebuild Index")
        XCTAssertEqual((shell.engine as? FixtureEngine)?.rebuildCount, 1)
        shell.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
    }

    /// The engine starts after the socket is up (launch never waits for the index) and stops on quit.
    func testEngineStartsAfterLaunchAndStopsOnQuit() async throws {
        let engine = FixtureEngine()
        let shell = Shell(settings: ShellSettings(quiet: true, nullOpen: true, home: home), engine: engine,
                          fullDiskAccessProbe: { true })
        shell.start()
        let deadline = Date().addingTimeInterval(5)
        while engine.lifecycleCalls.isEmpty && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(engine.lifecycleCalls, ["start"])
        shell.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        XCTAssertEqual(engine.lifecycleCalls, ["start", "stop"])
    }

    /// The probe reads a file: readable → granted, mode 000 → absent.
    func testFullDiskAccessProbe() throws {
        let file = home.appendingPathComponent("probe")
        try Data("x".utf8).write(to: file)
        XCTAssertTrue(FullDiskAccess.granted(probe: file.path))
        chmod(file.path, 0)
        XCTAssertFalse(FullDiskAccess.granted(probe: file.path))
        XCTAssertFalse(FullDiskAccess.granted(probe: home.appendingPathComponent("absent").path))
    }

    /// §8.11: the log rotates past its cap into `.1`, so it never exceeds twice the cap.
    func testLogIsSizeCapped() throws {
        let file = home.appendingPathComponent("seek.log")
        Log.open(file, maxBytes: 400)
        defer { Log.open(nil) }
        for i in 0..<40 { Log.write("line \(i) of the size-cap test") }
        let size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int)
        let old = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.path + ".1")[.size] as? Int)
        XCTAssertLessThanOrEqual(size, 400)
        XCTAssertLessThanOrEqual(old, 400)
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).hasSuffix("line 39 of the size-cap test\n"))
    }
}
