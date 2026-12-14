// The engine as the app and seek-cli drive it (docs/ARCHITECTURE.md §4): the
// file index (§6), the app catalog (§7.1), frecency (§7.2, §5.6) and the config
// (§7.3) behind the frozen `SearchEngine` protocol.
//
// One search is one `matchSegments` call over the file generation's segments
// plus two small segments: the apps (one entry per name an app is known by) and
// the frecent paths (§5.6: scored directly, so a frecent file is found even when
// it is not in the textual top-N of a million entries). Tiers are decided across
// all of them together (§5.3, §5.4, §6.4). Then, per hit: duplicate paths are
// collapsed (an `.app` the walk also indexed appears once, as kind `app`), the
// frecency bonus is added, the learned item is lifted to the top of its tier,
// and the list is re-sorted in the §5.7 order and cut.
//
// Concurrency: readers copy the current state (value types and immutable
// corpora) under a lock that guards only that copy; writers (activations,
// catalog rescans, store replacement) are serialized by `writeLock`.

import Foundation
import os

public final class Engine: SearchEngine, @unchecked Sendable {
    /// Where the engine's three files live (§3).
    public struct Paths: Sendable, Equatable {
        public var config: URL
        public var frecency: URL
        public var snapshot: URL

        public init(config: URL, frecency: URL, snapshot: URL) {
            self.config = config
            self.frecency = frecency
            self.snapshot = snapshot
        }

        /// `SEEK_HOME`-aware locations (§3).
        public static func current(environment: [String: String] = ProcessInfo.processInfo.environment) -> Paths {
            Paths(config: SeekPaths.config(environment: environment),
                  frecency: SeekPaths.frecency(environment: environment),
                  snapshot: SeekPaths.snapshot(environment: environment))
        }
    }

    public let config: Config
    public let paths: Paths
    let appDirectories: [String]
    let clock: @Sendable () -> Date
    private let home: String
    private let injectedApps: [AppEntry]?
    private let injectedFiles: Generation?
    private let injectedStore: IndexStore?

    struct Apps {
        var entries: [AppEntry] = []
        var segment: Segment?
        /// Per segment entry: index into `entries`, and whether it carries the title.
        var owner: [Int32] = []
        var primary: [Bool] = []
        var paths = Set<String>()
    }

    private struct State {
        var apps = Apps()
        var frecency = Frecency()
        var frecent: Segment?
        var store: IndexStore?
        var started = false
        var stopped = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let writeLock = NSLock()
    private let catalogQueue = DispatchQueue(label: "dev.seek.catalog", qos: .utility)
    /// Serializes `rebuildIndex` calls; never holds `writeLock`, so a rebuild cannot delay Enter (§8.6).
    private let rebuildQueue = DispatchQueue(label: "dev.seek.rebuild", qos: .utility)
    /// Owned by `catalogQueue`.
    private var catalogWatcher: Watcher?
    private var rescanPending = false

    /// The production engine: config, paths, the §7.1 app directories, the wall clock.
    public init(config: Config, paths: Paths, appDirectories: [String] = AppCatalog.defaultDirectories,
                clock: @escaping @Sendable () -> Date = { Date() }) {
        self.config = config
        self.paths = paths
        self.appDirectories = appDirectories
        self.clock = clock
        home = NSHomeDirectory()
        injectedApps = nil
        injectedFiles = nil
        injectedStore = nil
    }

    /// Reads the config from its `SEEK_HOME`-aware location and builds the engine.
    public static func fromEnvironment(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Engine {
        let p = Paths.current(environment: environment)
        return Engine(config: Config.load(p.config), paths: p)
    }

    /// Fixed sources (tests, `seek-cli bench --engine`): an app list instead of a
    /// directory scan (nil scans `appDirectories`), and a file generation or a store
    /// the caller owns instead of a walk. Frecency is still read from `paths.frecency`.
    public init(config: Config = Config(), paths: Paths, apps: [AppEntry]?, files: Generation? = nil,
                store: IndexStore? = nil, appDirectories: [String] = [], clock: @escaping @Sendable () -> Date) {
        self.config = config
        self.paths = paths
        self.appDirectories = appDirectories
        self.clock = clock
        home = NSHomeDirectory()
        injectedApps = apps
        injectedFiles = files
        injectedStore = store
    }

    // MARK: lifecycle

    /// Loads frecency, enumerates the apps (synchronously, so apps answer as soon as
    /// this returns, before any walk — §6.8), then starts the index in the
    /// background and, when `watch`, FSEvents on the index roots and the app directories.
    public func start(watch: Bool = true) {
        writeLock.lock()
        defer { writeLock.unlock() }
        // The snapshot loads on the store's queue while the apps are enumerated here.
        let store = injectedStore ?? (injectedFiles == nil
            ? IndexStore(scope: config.scope(home: home), snapshotURL: paths.snapshot) : nil)
        if injectedStore == nil { store?.start(watch: watch) }
        let fre = Frecency.load(paths.frecency)
        let apps = Engine.makeApps(injectedApps ?? AppCatalog.scan(appDirectories))
        let frecent = Engine.makeFrecent(fre, apps: apps)
        state.withLock {
            $0.frecency = fre
            $0.apps = apps
            $0.frecent = frecent
            $0.store = store
            $0.started = true
        }
        if watch && injectedApps == nil { catalogQueue.async { [self] in startCatalogWatcher() } }
    }

    /// Stops watching and writes the index snapshot if it changed. Blocks.
    public func stop() {
        catalogQueue.sync {
            catalogWatcher?.stop()
            catalogWatcher = nil
        }
        let store = state.withLock { s -> IndexStore? in s.stopped = true; return s.store }
        if injectedStore == nil { store?.stop() }
    }

    // MARK: SearchEngine

    /// Runs on the global concurrent executor (a nonisolated async function), never
    /// the caller's actor; nil when the task is cancelled (§4).
    public func search(_ query: SearchQuery) async -> SearchResponse? {
        let flag = CancelFlag()
        return await withTaskCancellationHandler {
            Task.isCancelled ? nil : search(query, isCancelled: { flag.isSet })
        } onCancel: {
            flag.set()
        }
    }

    /// The same answer, synchronously, with an explicit cancellation probe.
    public func search(_ query: SearchQuery, isCancelled: () -> Bool) -> SearchResponse? {
        let t0 = DispatchTime.now().uptimeNanoseconds
        let s = state.withLock { ($0.apps, $0.frecency, $0.frecent, $0.store) }
        let (apps, fre, frecent, store) = s
        let now = clock()
        let limit = max(0, query.limit)
        func done(_ hits: [SearchHit], _ total: Int) -> SearchResponse {
            SearchResponse(query: query, hits: hits, totalMatched: total,
                           elapsedNanoseconds: DispatchTime.now().uptimeNanoseconds - t0)
        }
        let emptyText = Fold.tokens(query.text).isEmpty
        // §5.9: a scope is resolved once, to the spelling the index stores.
        var dir: String?
        var listed: Segment?
        if let s = query.scope {
            guard let d = Engine.resolveScope(s, home: home) else { return done([], 0) }
            dir = d
            if store?.scope.skipsContents(of: d) == true { listed = Engine.listDirectory(d) }
        }
        if emptyText && dir == nil {
            let hits = emptyQuery(apps: apps, frecency: fre, now: now, limit: limit)
            return done(hits, hits.count)
        }
        var segs = listed.map { [$0] } ?? (injectedFiles ?? store?.generation ?? .empty).segments
        var appSeg = -1
        var freSeg = -1
        if let a = apps.segment { appSeg = segs.count; segs.append(a) }
        if let f = frecent { freSeg = segs.count; segs.append(f) }
        if let dir {
            let narrowed = segs.map { $0.below(dir) }
            // A folder listed from disk is searched one level deep only (§5.9).
            segs = narrowed.map { listed == nil ? $0.segment : Segment(corpus: $0.segment.corpus, live: $0.direct) }
            if emptyText {
                let hits = folderListing(segs, narrowed.map(\.direct), appSeg: appSeg, freSeg: freSeg, apps: apps,
                                         frecency: fre, now: now)
                return done(Array(hits.prefix(limit)), hits.count)
            }
        }
        // Index hits for app bundles are dropped below, so ask for that many more.
        let roots = store?.scope.roots ?? []
        let overlap = apps.entries.reduce(0) { n, a in roots.contains { $0 != a.path && Scope.covers($0, a.path) } ? n + 1 : n }
        guard let r = matchSegments(segs, query.text, limit: limit + overlap, keepAll: [appSeg, freSeg],
                                    isCancelled: isCancelled) else { return nil }
        if isCancelled() { return nil }

        // Collapse duplicate paths: an app segment hit wins; otherwise the first (best).
        var byPath: [String: Int] = [:]
        var out: [SegmentHit] = []
        var paths: [String] = []
        var appKept = 0
        var freKept = 0
        for h in r.hits {
            if h.segment == appSeg { appKept += 1 }
            if h.segment == freSeg { freKept += 1 }
            let p = segs[h.segment].corpus.path(Int(h.hit.entry))
            if h.segment != appSeg && apps.paths.contains(p) { continue }
            if let k = byPath[p] {
                if segmentBetter(segs, h, out[k]) && (h.segment == appSeg) == (out[k].segment == appSeg) { out[k] = h }
                continue
            }
            byPath[p] = out.count
            out.append(h)
            paths.append(p)
        }
        // §5.6: the frecency bonus, then the learned item to the top of its tier.
        for k in out.indices {
            let b = fre.bonus(paths[k], now: now)
            if b != 0 { out[k] = SegmentHit(segment: out[k].segment, hit: MatchHit(entry: out[k].hit.entry, rank: out[k].hit.rank + b, tier: out[k].hit.tier)) }
        }
        // §5.6: the learned candidate of the typed query is scored even when the passes above
        // did not reach its tier (a dropped-token match beside strict hits, §5.4); it is
        // always in the frecent or the app segment, so this is one tiny search.
        let typedLearned = fre.learned(for: query.text, now: now)
        if let learned = typedLearned, byPath[learned] == nil {
            for seg in [freSeg, appSeg] where seg >= 0 {
                let c = segs[seg].corpus
                let live = (segs[seg].live ?? Array(0..<Int32(c.count))).filter { c.path(Int($0)) == learned }
                guard !live.isEmpty,
                      let one = matchSegments([Segment(corpus: c, live: live)], query.text, limit: live.count)?.hits.first else { continue }
                let h = SegmentHit(segment: seg, hit: MatchHit(entry: one.hit.entry, rank: one.hit.rank + fre.bonus(learned, now: now),
                                                                 tier: one.hit.tier))
                byPath[learned] = out.count
                out.append(h)
                paths.append(learned)
                break
            }
        }
        out.sort { a, b in
            if a.hit.tier != b.hit.tier { return a.hit.tier.rawValue < b.hit.tier.rawValue }
            return segmentBetter(segs, a, b)
        }
        // §5.6: the learned candidate is rank 1 in whatever tier it matched. Without one for the
        // typed query, a typo hit is learned when it is the learned candidate of the query as the
        // typo corrected it (`tarvin` → `tavrin`, §5.3): the learned key is the word it matched.
        var learnedAt = typedLearned.flatMap { p in out.firstIndex { segs[$0.segment].corpus.path(Int($0.hit.entry)) == p } }
        if learnedAt == nil && r.query.typoTokens != 0 {
            var cache: [String: String?] = [:]
            for (k, h) in out.enumerated() where h.hit.tier == .typo {
                let c = segs[h.segment].corpus
                let cq = c.correctedQuery(r.query, entry: Int(h.hit.entry))
                let l = cache[cq] ?? fre.learned(for: cq, now: now)
                cache[cq] = l
                if l == c.path(Int(h.hit.entry)) { learnedAt = k; break }
            }
        }
        if let k = learnedAt, k > 0 { out.insert(out.remove(at: k), at: 0) }
        // A frecent path deleted since it was recorded is not shown.
        var final: [SegmentHit] = []
        for h in out where final.count < limit {
            if h.segment == freSeg && !Frecency.pathExists(segs[h.segment].corpus.path(Int(h.hit.entry))) { continue }
            final.append(h)
        }
        // Title matches per segment, then back into display order.
        var built = [SearchHit?](repeating: nil, count: final.count)
        for s in Set(final.map(\.segment)) {
            let mine = final.indices.filter { final[$0].segment == s }
            let res = MatchResult(hits: mine.map { final[$0].hit }, totalMatched: 0, query: r.query)
            for (k, var h) in zip(mine, segs[s].corpus.searchHits(res)) {
                if s == appSeg {
                    let e = Int(final[k].hit.entry)
                    let a = apps.entries[Int(apps.owner[e])]
                    if !apps.primary[e] { h.titleMatches = [] }
                    h.title = a.title
                    h.bundleID = a.bundleID
                }
                built[k] = h
            }
        }
        let distinctApps = Set(r.hits.filter { $0.segment == appSeg }.map { apps.owner[Int($0.hit.entry)] }).count
        let total = max(0, r.totalMatched - freKept - (appKept - distinctApps))
        return done(built.compactMap { $0 }, total)
    }

    /// §5.6 empty query: the most frecent items that still exist, apps first, each
    /// group by descending weight; nothing when there is no history.
    private func emptyQuery(apps: Apps, frecency: Frecency, now: Date, limit: Int) -> [SearchHit] {
        let ranked = frecency.ranked(now: now)
        let ordered = ranked.filter { apps.paths.contains($0) } + ranked.filter { !apps.paths.contains($0) }
        var hits: [SearchHit] = []
        for p in ordered where hits.count < limit {
            if let a = apps.entries.first(where: { $0.path == p }) {
                hits.append(SearchHit(kind: .app, path: p, title: a.title, bundleID: a.bundleID, tier: .strict))
                continue
            }
            var st = stat()
            guard lstat(p, &st) == 0 else { continue }
            let dir = (st.st_mode & S_IFMT) == S_IFDIR
            hits.append(SearchHit(kind: dir ? .directory : .file, path: p, title: (p as NSString).lastPathComponent,
                                  tier: .strict, modified: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))))
        }
        for k in hits.indices { hits[k].score = Int32(hits.count - k) }
        return hits
    }

    /// §5.9 empty text with a scope: every direct child once (an app as kind `app`),
    /// directories first, then visible before hidden (a name starting with `.`), then
    /// frecency weight, newer, folded name, path bytes.
    private func folderListing(_ segs: [Segment], _ direct: [[Int32]], appSeg: Int, freSeg: Int, apps: Apps,
                               frecency: Frecency, now: Date) -> [SearchHit] {
        var rows: [String: (hit: SearchHit, mtime: Int64, name: [UInt8])] = [:]
        for (s, list) in direct.enumerated() {
            let c = segs[s].corpus
            for e in list.map(Int.init) {
                let p = c.path(e)
                if s != appSeg && (apps.paths.contains(p) || rows[p] != nil) { continue }
                if s == freSeg && !Frecency.pathExists(p) { continue }
                let mtime = c.records[e].mtime
                var hit = SearchHit(kind: c.kind(e), path: p, title: c.title(e), tier: .strict,
                                    modified: Date(timeIntervalSince1970: TimeInterval(mtime)))
                if s == appSeg {
                    let a = apps.entries[Int(apps.owner[e])]
                    hit = SearchHit(kind: .app, path: p, title: a.title, bundleID: a.bundleID, tier: .strict)
                }
                rows[p] = (hit, mtime, Fold.fold(hit.title))
            }
        }
        let weight = { (p: String) in frecency.entries[p].map { frecency.weight($0, now) } ?? 0 }
        var hits = rows.values.sorted { a, b in
            let da = a.hit.kind == .directory, db = b.hit.kind == .directory
            if da != db { return da }
            let ha = a.hit.title.hasPrefix("."), hb = b.hit.title.hasPrefix(".")
            if ha != hb { return hb }
            let wa = weight(a.hit.path), wb = weight(b.hit.path)
            if wa != wb { return wa > wb }
            if a.mtime != b.mtime { return a.mtime > b.mtime }
            if a.name != b.name { return a.name.lexicographicallyPrecedes(b.name) }
            return Array(a.hit.path.utf8).lexicographicallyPrecedes(Array(b.hit.path.utf8))
        }.map(\.hit)
        for k in hits.indices { hits[k].score = Int32(hits.count - k) }
        return hits
    }

    /// §5.9: `~`, a trailing slash, `..`, symbolic links, letter case and
    /// normalisation resolved to the kernel's spelling (`F_GETPATH`, as the roots
    /// are); nil when `scope` is not an existing directory.
    static func resolveScope(_ scope: String, home: String) -> String? {
        var p = scope
        if p == "~" || p.hasPrefix("~/") { p = home + p.dropFirst() }
        guard p.hasPrefix("/") else { return nil }
        return Scope.kernelPath(p)
    }

    /// The direct children of `dir` read from disk now (§5.9: a folder whose
    /// contents the walk skips), with the kinds and mtimes the walk would record.
    static func listDirectory(_ dir: String) -> Segment {
        var b = CorpusBuilder()
        for name in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] {
            let p = dir == "/" ? "/" + name : dir + "/" + name
            var st = stat()
            guard lstat(p, &st) == 0 else { continue }
            b.append(path: p, kind: (st.st_mode & S_IFMT) == S_IFDIR ? .directory : .file, mtime: Int64(st.st_mtimespec.tv_sec))
        }
        return Segment(corpus: b.freeze())
    }

    /// Records the activation and writes the frecency file before returning (§8.6).
    public func recordActivation(_ hit: SearchHit, query: String) {
        writeLock.lock()
        defer { writeLock.unlock() }
        let (current, apps) = state.withLock { ($0.frecency, $0.apps) }
        var fre = current
        fre.record(hit.path, query: query, now: clock())
        do {
            try fre.save(paths.frecency)
        } catch {
            fre.problem = "frecency \(paths.frecency.path) could not be written: \(error.localizedDescription)"
        }
        let frecent = Engine.makeFrecent(fre, apps: apps)
        let updated = fre
        state.withLock {
            $0.frecency = updated
            $0.frecent = frecent
        }
    }

    public func status() -> EngineStatus {
        let (apps, store, started) = state.withLock { ($0.apps, $0.store, $0.started) }
        if let g = injectedFiles {
            return EngineStatus(state: started ? .ready : .empty, fileCount: g.fileCount, directoryCount: g.directoryCount,
                                appCount: apps.entries.count)
        }
        guard let s = store?.status() else { return EngineStatus(state: .empty, appCount: apps.entries.count) }
        return EngineStatus(state: s.state, fileCount: s.fileCount, directoryCount: s.directoryCount,
                            appCount: apps.entries.count, lastFullScan: s.lastFullScan, watching: s.watching,
                            unreadableRoots: s.unreadable)
    }

    /// A full walk in the background. When the configured scope now resolves to
    /// different roots (a root that did not exist at `start` has appeared, or a
    /// denied one became readable), the index is replaced by one over the new
    /// roots — once the new store's first walk is complete: until then searches
    /// answer from the old one (§6.8), and nothing here takes `writeLock`, so an
    /// activation never waits for a walk (§8.6).
    public func rebuildIndex() {
        guard injectedFiles == nil, injectedStore == nil else { return }
        rebuildQueue.async { [self] in
            guard let old = state.withLock({ $0.store }) else { return }
            let scope = config.scope(home: home).normalized()
            if scope == old.scope {
                old.rebuild()
                return
            }
            let fresh = IndexStore(scope: scope, snapshotURL: paths.snapshot)
            old.retire()  // from here only `fresh` writes the snapshot file
            fresh.start(watch: true, rebuild: true)
            fresh.waitForStart()
            let swapped = state.withLock { s -> Bool in
                guard !s.stopped else { return false }
                s.store = fresh
                return true
            }
            if !swapped { fresh.stop() }
        }
    }

    /// Blocks until the index has applied every queued walk and event batch
    /// (seek-cli, tests). True at once with an injected generation; false on timeout.
    @discardableResult
    public func waitForIndex(timeout: TimeInterval) -> Bool {
        state.withLock { $0.store }?.waitUntilCaughtUp(timeout: timeout) ?? true
    }

    // MARK: diagnostics (doctor, the app's footer)

    /// The index status with its snapshot problem; nil before `start` or with an injected generation.
    public func indexStatus() -> IndexStatus? { state.withLock { $0.store }?.status() }

    /// The scope the index runs on (normalized: missing roots dropped).
    public var scope: Scope { state.withLock { $0.store }?.scope ?? config.scope(home: home).normalized() }

    public var frecencyProblem: String? { state.withLock { $0.frecency.problem } }

    public var apps: [AppEntry] { state.withLock { $0.apps.entries } }

    /// Whether FSEvents is watching the app directories (§7.1).
    public var catalogWatching: Bool { catalogQueue.sync { catalogWatcher != nil } }

    /// Every reported problem — config, frecency, snapshot — one line each.
    public var problems: [String] {
        [config.problem, frecencyProblem, indexStatus()?.snapshotProblem.map { "snapshot not used: \($0)" }].compactMap { $0 }
    }

    // MARK: catalog

    private func startCatalogWatcher() {
        let dirs = AppCatalog.watchable(appDirectories)
        guard catalogWatcher == nil, !dirs.isEmpty else { return }
        catalogWatcher = Watcher(paths: dirs, since: Watcher.currentEventId, latency: 0.5, queue: catalogQueue) { [weak self] _ in
            self?.scheduleRescan()
        }
    }

    /// Called on `catalogQueue`; coalesces a burst of events (an install writes thousands) into one rescan.
    private func scheduleRescan() {
        guard !rescanPending else { return }
        rescanPending = true
        catalogQueue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            self.rescanPending = false
            self.rescanApps()
        }
    }

    /// Re-enumerates the app directories and publishes the result (§7.1).
    func rescanApps() {
        let apps = Engine.makeApps(injectedApps ?? AppCatalog.scan(appDirectories))
        writeLock.lock()
        defer { writeLock.unlock() }
        let fre = state.withLock { $0.frecency }
        let frecent = Engine.makeFrecent(fre, apps: apps)
        state.withLock {
            $0.apps = apps
            $0.frecent = frecent
        }
    }

    // MARK: segments

    /// One entry per distinct name of each app, all with the bundle path and kind `app`.
    static func makeApps(_ list: [AppEntry]) -> Apps {
        var a = Apps()
        a.entries = list
        var b = CorpusBuilder(reservingCapacity: list.count * 2)
        for (k, app) in list.enumerated() where a.paths.insert(app.path).inserted {
            for (j, name) in app.names.enumerated() where b.append(path: app.path, kind: .app, mtime: app.mtime, title: name) {
                a.owner.append(Int32(k))
                a.primary.append(j == 0)
            }
        }
        a.segment = b.count > 0 ? Segment(corpus: b.freeze()) : nil
        return a
    }

    /// The frecent paths that are not apps (apps are always scored whole), as they
    /// are on disk now. At most `Frecency.maxEntries` entries.
    static func makeFrecent(_ fre: Frecency, apps: Apps) -> Segment? {
        var b = CorpusBuilder()
        for p in fre.entries.keys.sorted() where !apps.paths.contains(p) {
            var st = stat()
            guard lstat(p, &st) == 0 else { continue }
            let dir = (st.st_mode & S_IFMT) == S_IFDIR
            b.append(path: p, kind: dir ? .directory : .file, mtime: Int64(st.st_mtimespec.tv_sec))
        }
        return b.count > 0 ? Segment(corpus: b.freeze()) : nil
    }
}
