import AppKit
import SeekAPI

/// Row adornments (docs/ARCHITECTURE.md §8.20): what the panel asks before it draws a row. The view
/// decides nothing — a provider answers "is this bundle id running", the formatter turns a date
/// into its column text.

/// Answers whether an app is running, by bundle identifier, and says when the answer may have changed.
@MainActor
public protocol RunningApps: AnyObject {
    func isRunning(_ bundleID: String) -> Bool
    var onChange: (() -> Void)? { get set }
}

/// The real answer, kept current from `NSWorkspace` launch and terminate notifications. It re-reads
/// `runningApplications` on each one, so a second instance of an app quitting does not clear the dot.
@MainActor
public final class WorkspaceRunningApps: RunningApps {
    public var onChange: (() -> Void)?
    private var running: Set<String> = []
    private var observers: [NSObjectProtocol] = []

    public init() {
        refresh()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refresh()
                    self?.onChange?()
                }
            })
        }
    }

    private func refresh() { running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)) }

    public func isRunning(_ bundleID: String) -> Bool { running.contains(bundleID) }
}

/// A fixed set, for tests and `--render`.
public final class FixtureRunningApps: RunningApps {
    public var onChange: (() -> Void)?
    public var running: Set<String> { didSet { onChange?() } }
    public init(_ running: Set<String> = []) { self.running = running }
    public func isRunning(_ bundleID: String) -> Bool { running.contains(bundleID) }
}

/// The date at the right edge of a file or directory row (§8.20): relative and compact while recent
/// (`now`, `5m`, `3h`, `2d`), month and year from 30 days on (`Nov 2026`). A future date (clock skew)
/// reads `now`.
public enum RowDate {
    public static func text(_ date: Date, now: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        let age = now.timeIntervalSince(date)
        if age < 60 { return "now" }
        if age < 3600 { return "\(Int(age / 60))m" }
        if age < 86_400 { return "\(Int(age / 3600))h" }
        if age < 30 * 86_400 { return "\(Int(age / 86_400))d" }
        let f = DateFormatter()
        f.locale = locale
        f.timeZone = timeZone
        f.setLocalizedDateFormatFromTemplate("MMMyyyy")
        return f.string(from: date)
    }

    /// The row's text: nil for apps and when the index has no time for the hit.
    public static func text(for hit: SearchHit, now: Date) -> String? {
        guard hit.kind != .app, let modified = hit.modified else { return nil }
        return text(modified, now: now)
    }
}
