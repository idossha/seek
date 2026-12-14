// `seek-cli doctor` (docs/ARCHITECTURE.md §9): effective scope, unreadable roots,
// snapshot age and validity, config, frecency and app-catalog health, FSEvents.
// Read-only: it walks nothing and writes nothing.

import Foundation
import SeekCore

func doctor(_ args: [String]) -> Int32 {
    guard args.isEmpty else { fail(usage) }
    let paths = Engine.Paths.current()
    let config = Config.load(paths.config)
    let wanted = config.scope()
    let scope = wanted.normalized()
    var problems = 0
    func line(_ s: String) { print(s) }

    line("config: \(paths.config.path)" + (FileManager.default.fileExists(atPath: paths.config.path) ? "" : " (absent; defaults)"))
    if let p = config.problem { line("  PROBLEM: \(p)"); problems += 1 }
    line("  hotkey \(config.hotkey) · maxResults \(config.maxResults) · font \(config.font ?? "system")")

    line("scope:")
    line(scope.describe().split(separator: "\n").map { "  " + $0 }.joined(separator: "\n"))
    let missing = wanted.roots.filter { r in !scope.roots.contains(r) && Scope.kernelPathPublic(r) == nil }
    for m in missing { line("  configured root missing (not indexed until it exists and the index is rebuilt): \(m)") }

    let snap = paths.snapshot
    var meta: SnapshotMeta?
    line("snapshot: \(snap.path)")
    if let attrs = try? FileManager.default.attributesOfItem(atPath: snap.path), let m = attrs[.modificationDate] as? Date {
        let size = (attrs[.size] as? Int) ?? 0
        line(String(format: "  written %.1f h ago, %.1f MB", Date().timeIntervalSince(m) / 3600, Double(size) / 1e6))
        switch Snapshot.load(snap) {
        case .success(let s):
            meta = s.meta
            line("  valid: \(s.corpus.count) entries, last full walk \(ISO8601DateFormatter().string(from: s.meta.lastFullScan))")
            if s.meta.scope != scope { line("  PROBLEM: written for a different scope; the next start walks"); problems += 1 }
        case .failure(let e):
            line("  PROBLEM: not usable: \(e.reason); the next start walks"); problems += 1
        }
    } else {
        line("  absent; the next start walks")
    }
    let unreadable = meta?.unreadable ?? []
    line("unreadable directories (at the last walk): \(unreadable.count)")
    for u in unreadable { line("  \(u)") }

    let fre = Frecency.load(paths.frecency)
    line("frecency: \(paths.frecency.path)" + (FileManager.default.fileExists(atPath: paths.frecency.path) ? "" : " (absent)"))
    line("  \(fre.entries.count) entries (vanished paths dropped)")
    if let p = fre.problem { line("  PROBLEM: \(p)"); problems += 1 }

    let t0 = Date()
    let apps = AppCatalog.scan(AppCatalog.defaultDirectories)
    line(String(format: "apps: %d in %.0f ms from %@", apps.count, Date().timeIntervalSince(t0) * 1000,
                AppCatalog.defaultDirectories.joined(separator: ", ") as NSString))

    line("fsevents: " + FSEventsProbe.describe(roots: scope.roots, snapshot: meta))
    line(problems == 0 ? "no problems" : "\(problems) problem(s)")
    return 0
}
