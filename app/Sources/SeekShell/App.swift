import AppKit
import SeekAPI
import ServiceManagement

/// What the shell needs from an engine beyond the frozen `SearchEngine` (docs/ARCHITECTURE.md
/// §8.8, §8.9). SeekShell depends only on SeekAPI, so the real `Engine` conforms in `main.swift`.
public protocol EngineLifecycle: AnyObject {
    /// Loads apps, snapshot and starts the walk/watchers. Called off the main thread, after the
    /// panel, socket and hotkey are ready, so launch never waits for it (§6.8).
    func startIndexing()
    /// Stops watching and writes the snapshot. Blocks; called on quit.
    func stopIndexing()
    /// One line per reported problem (malformed config, unreadable frecency, refused snapshot).
    var problems: [String] { get }
    /// §8.22: the folders the index walks; Move to Trash is never offered for one of them.
    var indexRoots: [String] { get }
}

/// §8.9: whether this process has Full Disk Access, by a readable-probe of a TCC-protected file.
/// Full Disk Access never raises a consent prompt, so the probe cannot put anything on screen.
public enum FullDiskAccess {
    public static let probePath = "/Library/Application Support/com.apple.TCC/TCC.db"
    /// System Settings ▸ Privacy & Security ▸ Full Disk Access. Opened only from a menu click.
    public static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

    public static func granted(probe path: String = probePath) -> Bool {
        let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC)
        if fd >= 0 { close(fd) }
        return fd >= 0
    }
}

/// The running app: panel, control socket, hotkey and status item around one engine.
@MainActor
public final class Shell: NSObject, NSApplicationDelegate, NSMenuDelegate {
    public let settings: ShellSettings
    public let engine: SearchEngine
    public let panel: PanelController
    let menu = NSMenu()
    private var statusItem: NSStatusItem?
    private var server: ControlServer?
    private let hotkeys = HotkeyCenter()
    private(set) var hotkeyNote = "not registered"
    /// A hotkey the config spells wrongly, or one Carbon refused (§8.8): shown like an engine problem.
    private(set) var hotkeyProblem: String?
    /// Full Disk Access as last probed: at start and on every summon (§8.9).
    public private(set) var fullDiskAccess = false
    private let probeFullDiskAccess: () -> Bool
    /// Serialises engine start and stop, so a quit during start still writes the snapshot.
    private let lifecycleQueue = DispatchQueue(label: "dev.seek.lifecycle", qos: .userInitiated)
    private var indexTimer: Timer?
    private var startedAt = DispatchTime.now().uptimeNanoseconds

    public init(settings: ShellSettings, engine: SearchEngine,
                fullDiskAccessProbe: @escaping () -> Bool = { FullDiskAccess.granted() }) {
        self.settings = settings
        self.engine = engine
        self.probeFullDiskAccess = fullDiskAccessProbe
        let fixture = engine is FixtureEngine
        let controller = SearchController(
            engine: engine, opener: settings.makeOpener(), limit: settings.maxResults, historyFile: settings.historyFile,
            templates: LaunchTemplates.resolve(terminal: settings.terminal, editor: settings.editor),
            apps: fixture ? FixtureAppChooser() : WorkspaceAppChooser(),
            indexRoots: { [weak engine = engine as? EngineLifecycle] in engine?.indexRoots ?? [] })
        panel = PanelController(controller: controller, fontFamily: settings.fontFamily, quiet: settings.quiet,
                                // The fixture engine's paths are fictional: Quick Look and lstat stay off them.
                                previewSource: fixture ? FixturePreviewSource() : QuickLookPreviewSource(),
                                stateFile: settings.stateFile,
                                runningApps: WorkspaceRunningApps())
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        menuNeedsUpdate(menu)
        panel.onSummon = { [weak self] in self?.recheckFullDiskAccess() }
    }

    public func applicationDidFinishLaunching(_ notification: Notification) { start() }

    public func applicationWillTerminate(_ notification: Notification) {
        let t0 = DispatchTime.now().uptimeNanoseconds
        if let lifecycle = engine as? EngineLifecycle { lifecycleQueue.sync { lifecycle.stopIndexing() } }
        unlink(settings.socketPath)
        Log.write("quit: engine stopped in \(Shell.ms(since: t0)) ms")
    }

    public func start() {
        startedAt = DispatchTime.now().uptimeNanoseconds
        let server = ControlServer { [weak self] args in await self?.handle(args) ?? "error: shutting down" }
        server.start(path: settings.socketPath)
        self.server = server
        registerHotkey()
        if !settings.quiet {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Seek")
            item.menu = menu
            statusItem = item
        }
        fullDiskAccess = probeFullDiskAccess()
        Log.write("full disk access: \(fullDiskAccess ? "granted" : "absent")")
        Log.write("started (quiet=\(settings.quiet), nullOpen=\(settings.nullOpen), engine=\(type(of: engine))); "
            + "panel and hotkey ready in \(Shell.ms(since: startedAt)) ms")
        if let lifecycle = engine as? EngineLifecycle {
            lifecycleQueue.async { [weak self] in
                let t0 = DispatchTime.now().uptimeNanoseconds
                lifecycle.startIndexing()
                let took = Shell.ms(since: t0)
                DispatchQueue.main.async {
                    Log.write("engine: started in \(took) ms")
                    for problem in lifecycle.problems { Log.write("problem: \(problem)") }
                    self?.watchIndex()
                }
            }
        }
    }

    nonisolated static func ms(since start: UInt64) -> String {
        String(format: "%.1f", Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
    }

    /// Logs index state changes with counts and time since launch, polling `status()` twice a second
    /// only until the index is ready, so an idle app runs no timer (§10 #6). After a rebuild request
    /// the state can still read `ready` until the walk begins, so it waits up to 5 s to see a scan.
    private func watchIndex(expectScan: Bool = false) {
        indexTimer?.invalidate()
        var last: IndexState?
        var scanned = !expectScan
        var ticks = 0
        indexTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                let s = self.engine.status()
                ticks += 1
                if s.state != last {
                    Log.write("index: \(s.state) — \(s.fileCount) files, \(s.directoryCount) folders, \(s.appCount) apps, "
                        + "\(s.unreadableRoots.count) unreadable roots; \(Shell.ms(since: self.startedAt)) ms since launch")
                    last = s.state
                }
                if s.state == .scanning { scanned = true }
                if s.state == .ready && (scanned || ticks >= 10) || ticks >= 1200 { timer.invalidate() }
            }
        }
    }

    /// §8.9: called at the start of every summon. A grant that appears while Seek runs triggers one
    /// rebuild, so the directories it can now read are indexed without a restart.
    func recheckFullDiskAccess() {
        let granted = probeFullDiskAccess()
        guard granted != fullDiskAccess else { return }
        fullDiskAccess = granted
        Log.write("full disk access: \(granted ? "granted" : "absent")")
        if granted { rebuild(reason: "full disk access granted") }
    }

    func rebuild(reason: String) {
        Log.write("index: rebuild (\(reason))")
        engine.rebuildIndex()
        if engine is EngineLifecycle { watchIndex(expectScan: true) }
    }

    /// Under `SEEK_QUIET=1` nothing is registered at all, so a test instance can never capture the
    /// owner's keystrokes.
    /// The spelling is parsed in quiet mode too, so a bad config value is reported by any instance.
    private func registerHotkey() {
        let outcome: (note: String, problem: String?)
        if settings.quiet {
            let problem = Shell.hotkeyOutcome(spec: settings.hotkey) { _ in nil }.problem
            outcome = ("not registered (SEEK_QUIET=1)", problem)
        } else {
            outcome = Shell.hotkeyOutcome(spec: settings.hotkey) { [hotkeys] hotkey in
                hotkeys.register(hotkey) { [weak self] fired in self?.panel.toggle(firedAt: fired) }
            }
        }
        hotkeyNote = outcome.note
        hotkeyProblem = outcome.problem
        panel.shellProblems = [outcome.problem].compactMap { $0 }
        Log.write("hotkey: \(hotkeyNote)")
        if let problem = outcome.problem { Log.write("problem: \(problem)") }
    }

    /// Parses `spec` (falling back to the default when it cannot be parsed) and registers it with
    /// `register`, which returns nil or why it failed. The note is for `--ctl status`; the problem,
    /// if any, for the menu and the footer.
    nonisolated static func hotkeyOutcome(spec: String, register: (Hotkey) -> String?) -> (note: String, problem: String?) {
        var used = spec
        var problem: String?
        if Hotkey.parse(spec) == nil {
            problem = "hotkey \"\(spec)\" in the config cannot be parsed; \(Hotkey.defaultSpec) is used instead"
            used = Hotkey.defaultSpec
        }
        guard let hotkey = Hotkey.parse(used) else { return ("not registered", problem) }
        guard let failure = register(hotkey) else { return ("\(used): registered", problem) }
        return ("\(used): \(failure)", problem ?? "hotkey \(used) could not be registered: \(failure)")
    }

    /// Every problem the menu, the footer and `--ctl status` show: the engine's, then the shell's own.
    var problems: [String] {
        ((engine as? EngineLifecycle)?.problems ?? []) + [hotkeyProblem].compactMap { $0 } + panel.ownProblems
    }

    // MARK: Status item (§8.8)

    static let infoPrefix = "Problem: "

    /// Rebuilt each time the menu opens (and for `--ctl status`): state and counts, what cannot be
    /// read, every engine problem, then the actions.
    public func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func info(_ title: String) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        func action(_ title: String, _ selector: Selector, on: Bool = false) {
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
            item.target = self
            item.state = on ? .on : .off
            menu.addItem(item)
        }
        let status = engine.status()
        info(DisplayText.summary(status))
        if let unreadable = DisplayText.unreadable(status) { info(unreadable) }
        for problem in problems { info(Shell.infoPrefix + problem) }
        menu.addItem(.separator())
        action("Rebuild Index", #selector(rebuildFromMenu))
        action("Open Config", #selector(openConfig))
        action(Shell.clearHistoryTitle, #selector(clearSearchHistory))
        action(Shell.grantTitle, #selector(grantFullDiskAccess), on: fullDiskAccess)
        action(Shell.loginTitle, #selector(toggleLaunchAtLogin), on: !settings.quiet && SMAppService.mainApp.status == .enabled)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Seek", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    static let grantTitle = "Grant Full Disk Access…"
    static let clearHistoryTitle = "Clear Search History"

    /// §8.17: empties the history file (it stays, holding no searches).
    @objc func clearSearchHistory() {
        panel.controller.clearHistory()
        Log.write("search history: cleared")
    }
    static let loginTitle = "Launch at Login"

    @objc func rebuildFromMenu() { rebuild(reason: "menu") }

    /// §8.8: creates the config file with the defaults written out when it does not exist (§7.3:
    /// the only write Seek makes to it, and only on this click), then opens it.
    @objc func openConfig() {
        let url = settings.configFile
        if !FileManager.default.fileExists(atPath: url.path) {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(settings.defaultConfig.utf8).write(to: url, options: .withoutOverwriting)
                Log.write("config: created with the defaults")
            } catch {
                Log.write("config: could not create the file: \(error.localizedDescription)")
                return
            }
        }
        panel.controller.opener.open(path: url.path)
    }

    @objc func grantFullDiskAccess() {
        Log.write("full disk access: opening the Privacy pane")
        panel.controller.opener.openURL(FullDiskAccess.settingsURL)
    }

    /// Changes the login item only on the user's click; refused in quiet mode, and `--ctl` cannot
    /// reach it (§8.10).
    @objc func toggleLaunchAtLogin() {
        guard !settings.quiet else { return }
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
            Log.write("launch at login: \(service.status == .enabled ? "on" : "off")")
        } catch {
            Log.write("launch at login: failed: \(error.localizedDescription)")
        }
    }

    // MARK: --ctl (§9)

    /// `query`, `key` and `activate` answer with the panel's state after the command; `action`,
    /// `path` and `dryRun` only for `key` and `activate`.
    struct PanelReply: Encodable {
        var action: String?
        var path: String?
        var dryRun: Bool?
        var query: String
        var selected: Int?
        var shown: Bool
        /// §8.15: the scope stack, outermost first.
        var scopes: [String]
        /// §8.17: ↑ / ↓ are walking the search history.
        var historyMode: Bool
        /// §8.14: the preview pane is on (⌘Y); it is on screen only with a selected row.
        var preview: Bool
        /// §8.18: the action menu while it is open.
        var menu: MenuReply?
        /// §8.18: what an action ran (or, dry, would run): an argv for the terminal and editor,
        /// otherwise text for a copy and an application for Open With.
        var argv: [String]?
        var text: String?
        var app: String?
        var hits: [SearchHit]
    }

    struct MenuReply: Encodable {
        var items: [String]
        var selected: Int?
        var filter: String
        var depth: Int
    }

    func reply(action: String? = nil, path: String? = nil, dryRun: Bool? = nil, plan: ActionPlan? = nil) -> String {
        let c = panel.controller
        var r = PanelReply(action: action, path: path, dryRun: dryRun, query: c.query, selected: c.selectedIndex,
                           shown: panel.isShown, scopes: c.scopes, historyMode: c.inHistory, preview: panel.previewOn,
                           menu: c.menu.map { MenuReply(items: $0.items.map(\.title), selected: $0.selected,
                                                        filter: $0.filter, depth: $0.depth) },
                           hits: c.hits)
        switch plan {
        case .open(let p)?, .reveal(let p)?, .scope(let p)?: r.path = p
        case .openWith(let p, let app)?: (r.path, r.app) = (p, app)
        case .launch(let argv)?: r.argv = argv
        case .copy(let text)?: r.text = text
        case .trash(let p)?: r.path = p
        case .submenu?, .back?, nil: break
        }
        return encode(r)
    }

    struct StatusReply: Encodable {
        var engine: EngineStatus
        var shown: Bool
        var quiet: Bool
        var nullOpen: Bool
        var hotkey: String
        var panelInstances: Int
        /// Windows this process has on screen, by AppKit's account; 0 under `SEEK_QUIET=1`.
        var visibleWindows: Int
        var menu: [String]
        var query: String
        var fullDiskAccess: Bool
        var problems: [String]
        var scopes: [String]
        var historyMode: Bool
        var preview: Bool
    }

    struct ToggleReply: Encodable {
        var shown: Bool
        /// §10 #4 in quiet mode: handler start to just before `orderFront`; absent on a hide.
        var summonMs: Double?
    }

    public func handle(_ args: [String]) async -> String {
        let started = DispatchTime.now().uptimeNanoseconds
        guard let command = args.first else { return "error: empty command" }
        let rest = Array(args.dropFirst())
        let controller = panel.controller
        switch command {
        case "query":
            // §8.18: with the action menu open, typed text filters it, as keystrokes do in the panel.
            if controller.menu != nil {
                controller.setMenuFilter(rest.joined(separator: " "))
                panel.reload()
                return reply()
            }
            panel.type(rest.joined(separator: " "))
            await controller.latest?.value
            return reply()
        case "key":
            guard let name = rest.first, let action = KeyMap.action(named: name) else {
                return "error: unknown key; one of \(KeyMap.names.keys.sorted().joined(separator: ", "))"
            }
            let path = controller.menu == nil ? controller.selectedHit?.path : nil
            if !panel.perform(action) && action == .deleteBackward {
                // What the text field does with a Backspace it is given: delete the last character.
                panel.type(String(controller.query.dropLast()))
            }
            await controller.latest?.value
            return reply(action: action.rawValue, path: [.open, .reveal, .copyPath].contains(action) ? path : nil,
                         dryRun: false)
        case "activate":
            let dryRun = rest.contains("--dry-run")
            // §8.18: with the menu open, activate runs its selected action (↩ in the menu).
            if controller.menu != nil {
                guard let outcome = controller.runMenuItem(dryRun: true) else { return "error: no action selected" }
                if !dryRun { panel.perform(.open) }
                await controller.latest?.value
                return reply(action: outcome.item.title, dryRun: dryRun, plan: outcome.plan)
            }
            guard controller.selectedHit != nil else { return "error: nothing selected" }
            let path: String?
            if dryRun {
                path = controller.activate(.open, dryRun: true)
            } else {
                path = controller.selectedHit?.path
                panel.perform(.open)
            }
            return reply(action: "open", path: path, dryRun: dryRun)
        case "toggle":
            panel.toggle(firedAt: started)
            return encode(ToggleReply(shown: panel.isShown, summonMs: panel.isShown ? panel.lastSummonMilliseconds : nil))
        case "menu":
            // The status item's actions without a screen. The login item and Quit are never driven
            // from here: a script must not register a login item (§8.10).
            let title = rest.joined(separator: " ")
            menuNeedsUpdate(menu)
            guard let item = menu.items.first(where: { $0.title == title && $0.action != nil }),
                  ![Shell.loginTitle, "Quit Seek"].contains(title) else {
                return "error: no menu action \"\(title)\" (Launch at Login and Quit are not reachable from --ctl)"
            }
            menu.performActionForItem(at: menu.index(of: item))
            return encode(["performed": title])
        case "status":
            menuNeedsUpdate(menu)
            return encode(StatusReply(
                engine: engine.status(), shown: panel.isShown, quiet: settings.quiet, nullOpen: settings.nullOpen,
                hotkey: hotkeyNote, panelInstances: PanelController.instancesCreated,
                visibleWindows: NSApp.windows.filter(\.isVisible).count,
                menu: menu.items.filter { !$0.isSeparatorItem }.map(\.title), query: controller.query,
                fullDiskAccess: fullDiskAccess, problems: problems, scopes: controller.scopes,
                historyMode: controller.inHistory, preview: panel.previewOn))
        default:
            return "error: unknown command \(command); one of query, key, activate, toggle, status, menu"
        }
    }

    private func encode<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "error: encode failed"
    }
}

/// The process entry point. `main.swift` passes the engine factory — the seam M4 changes.
public enum SeekMain {
    @MainActor private static var shell: Shell?
    @MainActor private static var signalSources: [DispatchSourceSignal] = []

    @MainActor
    public static func run(arguments: [String], settings: ShellSettings, makeEngine: @escaping () -> SearchEngine) -> Never {
        if arguments.contains("--render") {
            NSApplication.shared.setActivationPolicy(.prohibited)
            Task { @MainActor in exit(await Renderer.run(arguments)) }
            RunLoop.main.run()
            exit(0)
        }
        if let index = arguments.firstIndex(of: "--ctl") {
            let request = Array(arguments[(index + 1)...])
            guard let reply = ControlClient.send(request, to: settings.socketPath) else {
                FileHandle.standardError.write(Data("Seek is not running (no socket at \(settings.socketPath))\n".utf8))
                exit(1)
            }
            print(reply, terminator: reply.hasSuffix("\n") ? "" : "\n")
            exit(reply.hasPrefix("error:") ? 1 : 0)
        }
        // §8.7: a second launch asks the first to toggle the panel, then exits.
        if ControlClient.send(["toggle"], to: settings.socketPath) != nil {
            Log.write("already running; asked it to toggle")
            exit(0)
        }
        Log.open(settings.logFile)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unbundled"
        Log.write("launch: Seek \(version), pid \(getpid())")
        let app = NSApplication.shared
        app.setActivationPolicy(settings.quiet ? .prohibited : .accessory)
        let shell = Shell(settings: settings, engine: makeEngine())
        self.shell = shell
        // SIGTERM/SIGINT quit like the menu's Quit, so the snapshot is written (`kill <pid>`).
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signalSources.append(source)
        }
        app.delegate = shell
        app.run()
        exit(0)
    }
}
