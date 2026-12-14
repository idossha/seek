// `seek-cli import vicinae [--file <metadata.json>] [--dry-run]` (docs/ARCHITECTURE.md §7.2, §9):
// seeds frecency from the previous launcher's usage file. Only `applications:<bundle-id>` keys
// are used, mapped through the app catalog (§7.1) by bundle identifier; unknown ids are counted
// and skipped. Merges: an existing entry's count is never lowered and its learned queries are
// kept. The Vicinae file is only read. Writes the frecency file atomically unless --dry-run.

import Foundation
import SeekCore

struct VicinaeImport: Equatable {
    var frecency: Frecency
    /// `applications:` entries in the file.
    var applications = 0
    var added = 0
    var raised = 0
    var unchanged = 0
    var unknown = 0

    /// Pure merge, for tests: `data` is the Vicinae file, `apps` the catalog, `existing` the
    /// current frecency. Throws when the file is not the expected shape.
    static func merge(_ data: Data, apps: [AppEntry], into existing: Frecency) throws -> VicinaeImport {
        struct Visit: Decodable {
            var last_visited_at: Double?
            var visit_count: Int?
        }
        struct File: Decodable { var visited: [String: Visit] }
        let file: File
        do { file = try JSONDecoder().decode(File.self, from: data) } catch {
            throw ImportError("not a Vicinae metadata file (expected {\"visited\": {…}}): \(error.localizedDescription)")
        }
        var byID: [String: String] = [:]
        for app in apps { if let id = app.bundleID?.lowercased(), byID[id] == nil { byID[id] = app.path } }
        var entries = existing.entries
        var result = VicinaeImport(frecency: existing)
        for (key, visit) in file.visited.sorted(by: { $0.key < $1.key }) where key.hasPrefix("applications:") {
            result.applications += 1
            guard let count = visit.visit_count, count > 0 else { result.unknown += 1; continue }
            guard let path = byID[String(key.dropFirst("applications:".count)).lowercased()] else {
                result.unknown += 1
                continue
            }
            let last = visit.last_visited_at ?? 0
            if var e = entries[path] {
                guard count > e.count || last > e.lastUsed else { result.unchanged += 1; continue }
                if count > e.count { result.raised += 1 } else { result.unchanged += 1 }
                e.count = max(e.count, count)
                e.lastUsed = max(e.lastUsed, last)
                entries[path] = e
            } else {
                entries[path] = Frecency.Entry(count: count, lastUsed: last)
                result.added += 1
            }
        }
        result.frecency = Frecency(entries: entries)
        return result
    }
}

struct ImportError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

func importCommand(_ args: [String]) -> Int32 {
    guard args.first == "vicinae" else { fail(usage) }
    var file = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".local/share/vicinae/metadata.json")
    var dryRun = false
    var i = 1
    while i < args.count {
        switch args[i] {
        case "--dry-run": dryRun = true
        case "--file":
            i += 1
            guard i < args.count else { fail(usage) }
            file = URL(fileURLWithPath: (args[i] as NSString).expandingTildeInPath)
        default: fail(usage)
        }
        i += 1
    }
    guard let data = FileManager.default.contents(atPath: file.path) else { fail("cannot read \(file.path)", code: 1) }
    let target = SeekPaths.frecency()
    let existing = Frecency.load(target)
    if let problem = existing.problem {
        fail("\(problem); fix or remove it first — import never overwrites a file it could not read", code: 1)
    }
    let result: VicinaeImport
    do {
        result = try VicinaeImport.merge(data, apps: AppCatalog.scan(AppCatalog.defaultDirectories), into: existing)
    } catch {
        fail("\(file.path): \(error)", code: 1)
    }
    print("vicinae: \(file.path): \(result.applications) application entries")
    print("  \(result.added + result.raised) apps seeded (\(result.added) new, \(result.raised) raised), "
        + "\(result.unchanged) unchanged, \(result.unknown) unknown bundle ids skipped")
    if dryRun {
        print("dry run: \(target.path) not written")
        return 0
    }
    // A running Seek keeps frecency in memory and rewrites the file on its next activation.
    if seekIsRunning(socket: target.deletingLastPathComponent().appendingPathComponent("ctl.sock").path) {
        fail("Seek is running; quit it from its menu-bar item, then import again", code: 1)
    }
    do { try result.frecency.save(target) } catch { fail("could not write \(target.path): \(error)", code: 1) }
    print("wrote \(target.path)")
    return 0
}

/// Whether something accepts connections on Seek's control socket. Connects and closes; sends nothing.
func seekIsRunning(socket path: String) -> Bool {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { return false }
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
    return withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    } == 0
}
