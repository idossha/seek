import AppKit
import SeekAPI
import os

/// The three things Seek does to a result and their variants (docs/ARCHITECTURE.md §8.1, §8.18).
/// The view never touches `NSWorkspace` or `Process` itself, so a test can swap in `RecordingOpener`
/// and nothing is really opened, launched or copied.
public protocol Opener: AnyObject {
    func open(path: String)
    func reveal(path: String)
    func copyPath(_ path: String)
    /// A system URL (the Privacy pane). Only ever called from a status-item click (§8.9).
    func openURL(_ url: URL)
    /// §8.18 Open With ▸: `path` in the application at `app`.
    func open(path: String, withApplication app: String)
    /// §8.18 terminal / editor: runs `argv` directly (argv[0] absolute or found on `PATH`), never
    /// through a shell, so every element arrives as exactly one argument.
    func launch(_ argv: [String])
    /// §8.18 the copy variants (a `~` path, a name, a bundle identifier).
    func copy(_ text: String)
    /// §8.22: moves `path` to the Trash — never a permanent delete — and calls `done` on the main
    /// queue with nil, or with the reason it failed.
    func trash(path: String, done: @escaping @MainActor (String?) -> Void)
}

extension Opener {
    public func openURL(_ url: URL) {}
    public func open(path: String, withApplication app: String) {}
    public func launch(_ argv: [String]) {}
    public func copy(_ text: String) { copyPath(text) }
    public func trash(path: String, done: @escaping @MainActor (String?) -> Void) {
        Task { @MainActor in done("this opener cannot move items to the Trash") }
    }
}

public final class WorkspaceOpener: Opener {
    public init() {}
    public func open(path: String) { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
    public func reveal(path: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
    public func copyPath(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }
    public func openURL(_ url: URL) { NSWorkspace.shared.open(url) }
    public func open(path: String, withApplication app: String) {
        NSWorkspace.shared.open([URL(fileURLWithPath: path)], withApplicationAt: URL(fileURLWithPath: app),
                                configuration: NSWorkspace.OpenConfiguration())
    }
    public func copy(_ text: String) { copyPath(text) }

    /// §8.22: `NSWorkspace.recycle`, the Finder's own move to the Trash (it records where the item
    /// came from, for Put Back); `FileManager.trashItem` is the alternative not taken. Asynchronous.
    public func trash(path: String, done: @escaping @MainActor (String?) -> Void) {
        NSWorkspace.shared.recycle([URL(fileURLWithPath: path)]) { _, error in
            let reason = error?.localizedDescription
            Task { @MainActor in done(reason) }
        }
    }

    public func launch(_ argv: [String]) {
        guard let program = argv.first, let executable = Self.resolve(program) else {
            return Log.write("launch: \(argv.first ?? "(empty)") not found")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = Array(argv.dropFirst())
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { Log.write("launch: \(program) failed: \(error.localizedDescription)") }
    }

    /// An absolute or relative-with-slash program as is; a bare name searched on `PATH` and the usual
    /// Homebrew prefixes (a GUI app's `PATH` is only `/usr/bin:/bin:/usr/sbin:/sbin`).
    static func resolve(_ program: String, path: String? = ProcessInfo.processInfo.environment["PATH"]) -> String? {
        if program.contains("/") { return FileManager.default.isExecutableFile(atPath: program) ? program : nil }
        let dirs = (path ?? "").split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin"]
        return dirs.map { "\($0)/\(program)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

/// §8.18 Open With ▸ from LaunchServices: every application that can open the file, the default first.
public final class WorkspaceAppChooser: AppChooser {
    public init() {}
    public func applications(toOpen path: String) -> [AppChoice] {
        let url = URL(fileURLWithPath: path)
        let preferred = NSWorkspace.shared.urlForApplication(toOpen: url)
        var urls = NSWorkspace.shared.urlsForApplications(toOpen: url).filter { $0 != preferred }
        if let preferred { urls.insert(preferred, at: 0) }
        return urls.map { AppChoice(name: FileManager.default.displayName(atPath: $0.path)
            .replacingOccurrences(of: ".app", with: "", options: [.anchored, .backwards]), path: $0.path) }
    }
}

/// `SEEK_NULL_OPEN=1`: appends one JSON line per action (`{"action":"open","path":…}`) to `file`
/// instead of performing it (§9).
public final class RecordingOpener: Opener {
    public let file: URL
    public init(file: URL) { self.file = file }

    public func open(path: String) { record("open", path) }
    public func reveal(path: String) { record("reveal", path) }
    public func copyPath(_ path: String) { record("copyPath", path) }
    public func openURL(_ url: URL) { record("openURL", url.absoluteString) }
    public func open(path: String, withApplication app: String) { write(["action": "openWith", "path": path, "app": app]) }
    public func launch(_ argv: [String]) { write(["action": "launch", "argv": argv]) }
    public func copy(_ text: String) { write(["action": "copy", "text": text]) }
    /// §8.22: recorded, never performed — the item stays where it is; the trash is reported done.
    public func trash(path: String, done: @escaping @MainActor (String?) -> Void) {
        record("trash", path)
        MainActor.assumeIsolated { done(nil) }
    }

    private func record(_ action: String, _ path: String) { write(["action": action, "path": path]) }

    private func write(_ object: [String: Any]) {
        let action = object["action"] as? String ?? "?"
        guard var line = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return }
        line.append(UInt8(ascii: "\n"))
        do {
            if !FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.createDirectory(
                    at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: file.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        } catch {
            Log.write("null-open: could not record \(action) to \(file.path): \(error)")
        }
    }
}

/// Where Seek keeps its files and how it was asked to behave, read once from the environment.
/// This struct is the seam for M4: config-file values (hotkey, font) are filled in here.
public struct ShellSettings {
    /// Hotkey spec for `Hotkey.parse`; from the config file's `hotkey` (§7.3).
    public var hotkey: String
    /// Font family for the field and rows; nil is the system font (config `font`).
    public var fontFamily: String?
    /// `SearchQuery.limit` the panel asks for (config `maxResults`).
    public var maxResults: Int
    /// §8.18: config `terminal` / `editor` argv templates; nil is the default (`LaunchTemplates`).
    public var terminal: [String]?
    public var editor: [String]?
    /// `SEEK_QUIET=1`: no window is ordered front, no status item, no global hotkey.
    public var quiet: Bool
    /// `SEEK_NULL_OPEN=1`: actions are recorded to `actionsFile` instead of performed.
    public var nullOpen: Bool
    /// `SEEK_HOME`, which overrides every state location (§3).
    public var home: URL?
    /// What Open Config writes when the file does not exist: the engine's defaults, spelled out.
    public var defaultConfig = "{\n  \"hotkey\": \"option+space\",\n  \"maxResults\": 50\n}\n"

    public init(hotkey: String = Hotkey.defaultSpec, fontFamily: String? = nil, maxResults: Int = 50,
                quiet: Bool = false, nullOpen: Bool = false, home: URL? = nil) {
        self.hotkey = hotkey
        self.fontFamily = fontFamily
        self.maxResults = maxResults
        self.quiet = quiet
        self.nullOpen = nullOpen
        self.home = home
    }

    public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> ShellSettings {
        ShellSettings(
            quiet: env["SEEK_QUIET"] == "1",
            nullOpen: env["SEEK_NULL_OPEN"] == "1",
            home: env["SEEK_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) })
    }

    private var support: URL {
        home ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Seek")
    }
    /// The control socket. Kept short: `sun_path` holds 104 bytes.
    public var socketPath: String { support.appendingPathComponent("ctl.sock").path }
    /// The beta log (§8.11): `seek.log`, one rotated copy `seek.log.1`.
    public var logFile: URL { support.appendingPathComponent("seek.log") }
    /// Recorded actions under `SEEK_NULL_OPEN=1`; a temp file when `SEEK_HOME` is unset, so a
    /// null-open run never writes the user's support directory.
    public var actionsFile: URL {
        (home ?? URL(fileURLWithPath: NSTemporaryDirectory())).appendingPathComponent("seek-actions.jsonl")
    }
    /// §8.17: the searches acted on, recalled with ↑ — the one file that stores query text.
    public var historyFile: URL { support.appendingPathComponent("history.json") }
    /// §8.14: the shell's preferences (the preview pane's on/off).
    public var stateFile: URL { support.appendingPathComponent("state.json") }
    public var configFile: URL {
        home?.appendingPathComponent("config.json")
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/seek/config.json")
    }

    public func makeOpener() -> Opener { nullOpen ? RecordingOpener(file: actionsFile) : WorkspaceOpener() }
}

/// One log line to the unified log, stderr (what the e2e scripts capture) and, in the app process,
/// the log file (§8.11). Callers never pass query text or the user's file paths.
public enum Log {
    private static let logger = Logger(subsystem: "dev.seek.Seek", category: "shell")
    private static let lock = NSLock()
    nonisolated(unsafe) private static var file: URL?
    nonisolated(unsafe) private static var cap = 0

    /// Starts appending to `url`; past `maxBytes` the file is renamed to `<name>.1` (replacing the
    /// previous one) and a new file begins, so the two never exceed twice the cap.
    /// nil stops writing the file.
    public static func open(_ url: URL?, maxBytes: Int = 1 << 20) {
        lock.withLock {
            if let url {
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            }
            file = url
            cap = maxBytes
        }
    }

    public static func write(_ message: String) {
        logger.info("\(message, privacy: .public)")
        FileHandle.standardError.write(Data("seek: \(message)\n".utf8))
        lock.withLock {
            guard let file else { return }
            let line = Data("\(Date().formatted(.iso8601)) \(message)\n".utf8)
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
            if size + line.count > cap {
                let old = file.appendingPathExtension("1")
                try? FileManager.default.removeItem(at: old)
                try? FileManager.default.moveItem(at: file, to: old)
            }
            if !FileManager.default.fileExists(atPath: file.path) {
                FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            guard let handle = try? FileHandle(forWritingTo: file) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        }
    }
}
