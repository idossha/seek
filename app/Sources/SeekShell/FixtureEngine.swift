import Foundation
import SeekAPI

/// A deterministic in-memory `SearchEngine` (docs/ARCHITECTURE.md §9: `--render` runs "against a
/// fixture engine"). Permanent, not scaffolding: it is what makes renders and shell tests
/// reproducible on any machine.
///
/// Matching is deliberately trivial — the whole query as one case- and diacritic-insensitive
/// substring of the title, else of the parent path — because ranking is the core's job (§5) and the
/// shell must not depend on it. Items keep their fixed order, so a query's hits are predictable.
public final class FixtureEngine: SearchEngine, @unchecked Sendable {
    // @unchecked: every mutable field is guarded by `lock`.
    private let lock = NSLock()
    private let items: [SearchHit]
    private let home: String
    private var engineStatus: EngineStatus
    private var delays: [String: TimeInterval]
    private var ignoresCancellation: Bool
    private var activations: [(path: String, query: String)] = []
    private var rebuilds = 0
    private var reported: [String]
    private var lifecycle: [String] = []
    /// Most recent first: what empty text with no scope answers, like the real engine's frecent
    /// items (§5.6). An activation moves its path to the front.
    private var recent: [String]
    /// §4 `tier` by title, for rendering the §8.20 marks; every other hit is `strict`.
    private let tiers: [String: HitTier]

    /// - Parameters:
    ///   - home: prefix of the home-relative fixture paths, so `~` abbreviation is exercised.
    ///   - delays: seconds to sleep before answering, keyed by exact query text (for §8.5 tests).
    ///   - ignoresCancellation: answer even when cancelled, like an engine that notices
    ///     cancellation too late; the shell must still discard the stale answer (§8.5).
    public init(
        home: String = NSHomeDirectory(),
        status: EngineStatus = FixtureEngine.readyStatus,
        delays: [String: TimeInterval] = [:],
        ignoresCancellation: Bool = false,
        problems: [String] = [],
        recent: [String] = [],
        tiers: [String: HitTier] = [:]
    ) {
        self.recent = recent
        self.tiers = tiers
        self.reported = problems
        self.items = FixtureEngine.items(home: home)
        self.home = home
        self.engineStatus = status
        self.delays = delays
        self.ignoresCancellation = ignoresCancellation
    }

    /// The fixture's "now": `modified` times are this minus fixed ages, and `--render`'s clock
    /// defaults to it, so row dates (§8.20) read the same on every machine and every day.
    public static let referenceNow = Date(timeIntervalSince1970: 1_800_000_000)
    /// Ages cycled over the files and folders in order: 3 h, 2 d, 45 min, 400 d, 20 s, 5 d, 90 d.
    static let ages: [TimeInterval] = [3 * 3600, 2 * 86_400, 45 * 60, 400 * 86_400, 20, 5 * 86_400, 90 * 86_400]

    public static let readyStatus = EngineStatus(
        state: .ready, fileCount: 20, directoryCount: 10, appCount: 10,
        lastFullScan: Date(timeIntervalSince1970: 1_800_000_000), watching: true)

    public func setStatus(_ status: EngineStatus) { lock.withLock { engineStatus = status } }
    public var recordedActivations: [(path: String, query: String)] { lock.withLock { activations } }
    public var rebuildCount: Int { lock.withLock { rebuilds } }
    /// `start` / `stop` calls in order, for lifecycle tests.
    public var lifecycleCalls: [String] { lock.withLock { lifecycle } }
    public func setProblems(_ problems: [String]) { lock.withLock { reported = problems } }

    public func search(_ query: SearchQuery) async -> SearchResponse? {
        let start = DispatchTime.now().uptimeNanoseconds
        let (delay, ignore) = lock.withLock { (delays[query.text] ?? 0, ignoresCancellation) }
        if delay > 0 {
            do { try await Task.sleep(nanoseconds: UInt64(delay * 1e9)) } catch { if !ignore { return nil } }
        }
        if Task.isCancelled && !ignore { return nil }
        let recentPaths = lock.withLock { recent }
        let matched = FixtureEngine.answer(query, in: items, recent: recentPaths, home: home).map { hit in
            var hit = hit
            hit.tier = tiers[hit.title] ?? .strict
            return hit
        }
        return SearchResponse(
            query: query, hits: Array(matched.prefix(max(0, query.limit))), totalMatched: matched.count,
            elapsedNanoseconds: DispatchTime.now().uptimeNanoseconds - start)
    }

    public func recordActivation(_ hit: SearchHit, query: String) {
        lock.withLock {
            activations.append((hit.path, query))
            recent.removeAll { $0 == hit.path }
            recent.insert(hit.path, at: 0)
        }
    }

    public func status() -> EngineStatus { lock.withLock { engineStatus } }

    public func rebuildIndex() { lock.withLock { rebuilds += 1 } }

    /// §5.9 as the shell relies on it: a scope keeps only items strictly below it; empty text with a
    /// scope lists its direct children, directories first (fixture order otherwise); empty text with
    /// no scope answers the recents.
    static func answer(_ query: SearchQuery, in items: [SearchHit], recent: [String], home: String) -> [SearchHit] {
        let empty = query.text.trimmingCharacters(in: .whitespaces).isEmpty
        guard let scope = query.scope else {
            return empty ? recent.compactMap { p in items.first { $0.path == p } } : match(query.text, in: items, home: home)
        }
        let below = items.filter { $0.path.hasPrefix(scope + "/") }
        guard empty else { return match(query.text, in: below, home: home) }
        let children = below.filter { ($0.path as NSString).deletingLastPathComponent == scope }
        return children.filter { $0.kind == .directory } + children.filter { $0.kind != .directory }
    }

    /// The parent is matched in its `~` form, so the user's home name never makes a hit and the
    /// answer is the same on every machine.
    static func match(_ text: String, in items: [SearchHit], home: String) -> [SearchHit] {
        let needle = text.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return [] }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return items.enumerated().compactMap { index, item in
            var hit = item
            hit.score = Int32(1000 - index)
            if let range = item.title.range(of: needle, options: options) {
                let ns = NSRange(range, in: item.title)
                hit.titleMatches = Array(ns.location..<(ns.location + ns.length))
                return hit
            }
            let parent = DisplayText.parent(of: item.path, home: home)
            return parent.range(of: needle, options: options) != nil ? hit : nil
        }
    }

    /// The fixed list, in the invented vocabulary the core's `SyntheticTree` uses (docs/TESTING.md
    /// "Test data"); SeekShell cannot import SeekCore (§2), so the few names are repeated here.
    /// Each odd entry names the case it is here for.
    static func items(home: String) -> [SearchHit] {
        func app(_ name: String, _ id: String, dir: String = "/Applications") -> SearchHit {
            SearchHit(kind: .app, path: "\(dir)/\(name).app", title: name, bundleID: id)
        }
        func dir(_ rel: String) -> SearchHit {
            let path = rel.hasPrefix("/") ? rel : "\(home)/\(rel)"
            return SearchHit(kind: .directory, path: path, title: (path as NSString).lastPathComponent)
        }
        func file(_ rel: String) -> SearchHit {
            let path = "\(home)/\(rel)"
            return SearchHit(kind: .file, path: path, title: (path as NSString).lastPathComponent)
        }
        let all = [
            app("Safari", "com.apple.Safari"),
            app("Visual Studio Code", "com.microsoft.VSCode"),
            app("PolyGlyph", "dev.example.PolyGlyph"),
            app("Terminal", "com.apple.Terminal", dir: "/System/Applications/Utilities"),
            app("Notes", "com.apple.Notes", dir: "/System/Applications"),
            app("Preview", "com.apple.Preview", dir: "/System/Applications"),
            app("Calendar", "com.apple.iCal", dir: "/System/Applications"),
            app("Reminders", "com.apple.reminders", dir: "/System/Applications"),
            app("Finder", "com.apple.finder", dir: "/System/Library/CoreServices"),
            app("Zotero", "org.zotero.zotero"),
            dir("Documents"),
            dir("Downloads"),
            dir("Desktop"),
            dir("Projects"),
            dir("Projects/seek"),
            dir("Research/reference_library"),
            dir("Documents/Papers"),
            dir("Documents/Papers/Coral-Reefs"),
            // Deep path: the parent must abbreviate and truncate, never wrap.
            dir("Projects/archive/2019/projects/ocean/pipelines/legacy/stage-03/outputs/reports"),
            dir("/Volumes/Research Share"),
            file("Documents/Papers/Coral-Reefs/Tavrin_2018_Precise-Reef-Bleaching-Maps_Accepted-Manuscript.pdf"),
            file("Documents/Papers/Halberg_2026_Sediment-Flux-Steering.pdf"),
            // Decomposed Unicode: "o" + U+0308. titleMatches must count UTF-16 units, not characters.
            file("Documents/Papers/Do\u{0308}rrfeld_2019_Endogenous-Fields.pdf"),
            file("Documents/Papers/Corsten_2016_Stimulating-Reef-Recovery.pdf"),
            file("Documents/Papers/Ruzanski_2025_Low-Cost-3D-Printed-Autosampler.pdf"),
            file("Documents/notes.md"),
            file("Documents/README.md"),
            file("Downloads/invoice-2026-11.pdf"),
            file("Downloads/Screenshot 2026-12-01 at 10.14.33.png"),
            file("Desktop/todo.txt"),
            file("Projects/seek/Package.swift"),
            file("Projects/seek/docs/ARCHITECTURE.md"),
            file("Projects/seek/docs/ROADMAP.md"),
            file("Research/reference_library/index.json"),
            // Long name: the title must truncate inside its column.
            file("Documents/A very long file name that keeps going well past any reasonable column width for a launcher row, final-final-v7.docx"),
            file("Documents/budget.xlsx"),
            file("Documents/resume.pdf"),
            file("Documents/salinity.mat"),
            file("Projects/archive/2019/projects/ocean/pipelines/legacy/stage-03/outputs/reports/summary.csv"),
            file("Documents/日本語のメモ.txt"),
        ]
        var dated = 0
        return all.map { item in
            guard item.kind != .app else { return item }
            var item = item
            item.modified = referenceNow.addingTimeInterval(-ages[dated % ages.count])
            dated += 1
            return item
        }
    }
}

extension FixtureEngine: EngineLifecycle {
    public func startIndexing() { lock.withLock { lifecycle.append("start") } }
    public func stopIndexing() { lock.withLock { lifecycle.append("stop") } }
    public var problems: [String] { lock.withLock { reported } }
    /// §8.22: two of the fixture's folders stand for the walked roots.
    public var indexRoots: [String] { [home + "/Documents", home + "/Projects"] }
}
