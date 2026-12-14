// The file index as one object (docs/ARCHITECTURE.md §6): loads the snapshot,
// walks, watches, applies changes, and publishes immutable generations.
//
// Concurrency: every mutation runs on one serial writer queue. Readers take the
// current `Generation` reference under a lock that guards only that reference
// (a pointer copy; nothing else ever runs under it), then search it lock-free —
// so a search never waits for a walk, an event batch or a snapshot write (§6.4).

import Foundation
import os

/// What M3's `Engine` needs for `EngineStatus` (§4), plus why a snapshot was refused.
public struct IndexStatus: Sendable, Equatable {
    public var state: IndexState
    public var fileCount: Int
    public var directoryCount: Int
    public var lastFullScan: Date?
    public var watching: Bool
    /// Every directory the walk was denied (§6.7), sorted.
    public var unreadable: [String]
    /// Why the snapshot was not used at the last start; nil when it was used (or none was asked for).
    public var snapshotProblem: String?
}

public final class IndexStore: @unchecked Sendable {
    /// The normalized scope this store indexes.
    public let scope: Scope
    let snapshotURL: URL?
    private let rules: Scope.Rules
    private let queue = DispatchQueue(label: "dev.seek.index.writer", qos: .utility)
    private let watchQueue = DispatchQueue(label: "dev.seek.index.events", qos: .utility)

    private struct Published {
        var generation = Generation.empty
        var status = IndexStatus(state: .empty, fileCount: 0, directoryCount: 0, lastFullScan: nil, watching: false,
                                 unreadable: [], snapshotProblem: nil)
        var fullWalks = 0
        var eventBatches = 0
        /// Sizes of the partial generations published during first walks (§6.8).
        var partialSizes: [Int] = []
        /// Replaced by another store: never writes the shared snapshot again.
        var retired = false
    }
    private let published = OSAllocatedUnfairLock(initialState: Published())

    // Writer-queue state.
    private var live: LiveIndex?
    private var unreadable = Set<String>()
    private var lastFullScan: Date?
    private var lastEventId: UInt64 = 0
    private var watcher: Watcher?
    private var historyDone = true
    private var dirty = false
    private var writeScheduled = false
    private var stopped = false
    /// Per-batch cache of directory → the spelling the kernel reports for it.
    private var kernelDirs: [String: String?] = [:]
    /// Directories re-walked in the current batch, by path bytes.
    private var rewalked = Set<[UInt8]>()

    /// Unsaved changes are written this long after the first one (and at `stop`):
    /// the event id in the snapshot lets a restart replay anything newer, so a
    /// fresher snapshot buys nothing but disk writes.
    var snapshotInterval: TimeInterval = 1800
    /// Entries per flushed builder during a first walk; each flush publishes a
    /// partial generation (§6.8).
    var partialFlushEntries = 50_000

    public init(scope: Scope, snapshotURL: URL?) {
        self.scope = scope.normalized()
        self.snapshotURL = snapshotURL
        rules = Scope.Rules(self.scope)
    }

    // MARK: reading (any thread)

    /// The current generation. Never blocks on indexing.
    public var generation: Generation { published.withLock { $0.generation } }

    public func search(_ query: SearchQuery, isCancelled: () -> Bool = { false }) -> SearchResponse? {
        generation.search(query, isCancelled: isCancelled)
    }

    public func status() -> IndexStatus { published.withLock { $0.status } }

    /// Full walks this store has run (tests: a resume must not walk).
    public var fullWalkCount: Int { published.withLock { $0.fullWalks } }

    /// Entry counts of the partial generations published while scanning (§6.8).
    var partialGenerationSizes: [Int] { published.withLock { $0.partialSizes } }

    // MARK: lifecycle

    /// Loads the snapshot (if any) and publishes it; then, when `watch`, starts
    /// FSEvents — resumed from the snapshot's event id when its history is usable
    /// (§6.6) — and walks everything when there is no usable snapshot or it must
    /// be refreshed. Without `watch`, walks only when there is no snapshot.
    /// `rebuild` ignores the snapshot and walks.
    public func start(watch: Bool = true, rebuild: Bool = false) {
        queue.async { [self] in
            stopped = false
            var needWalk = true
            var problem: String?
            if let url = snapshotURL, !rebuild {
                switch Snapshot.load(url) {
                case .failure(let e):
                    // An absent snapshot is a first start, not a problem to show (§8.9).
                    problem = FileManager.default.fileExists(atPath: url.path) ? e.reason : nil
                case .success(let s):
                    if s.meta.scope != scope {
                        problem = "scope changed since the snapshot was written"
                    } else {
                        live = LiveIndex(base: s.corpus)
                        unreadable = Set(s.meta.unreadable)
                        lastFullScan = s.meta.lastFullScan
                        lastEventId = s.meta.eventId
                        needWalk = false
                        if watch {
                            let stale = Date().timeIntervalSince(s.meta.lastFullScan) > 24 * 3600
                            let uuidChanged = s.meta.volumeUUID != volumeUUID()
                            let wrapped = s.meta.eventId > Watcher.currentEventId
                            if stale || uuidChanged || wrapped {
                                needWalk = true
                            } else {
                                startWatcher(since: s.meta.eventId)
                            }
                        }
                    }
                }
            }
            publish(state: needWalk ? .scanning : .ready, problem: problem)
            if needWalk {
                if watch && watcher == nil { startWatcher(since: Watcher.currentEventId) }
                fullWalk()
            }
        }
    }

    /// Stops watching and writes the snapshot if anything changed since the last
    /// write. Blocks until done.
    public func stop() {
        queue.sync {
            stopped = true
            watcher?.stop()
            watcher = nil
            historyDone = true
            if dirty { writeSnapshot() }
            publish()
        }
    }

    /// Blocks until `start`'s work — its snapshot load or first full walk — is done.
    func waitForStart() { queue.sync {} }

    /// Retires a store another has replaced, without blocking: it stops watching
    /// and never writes the snapshot file the new store now owns, even from a walk
    /// still in progress.
    func retire() {
        published.withLock { $0.retired = true }
        queue.async { [self] in
            stopped = true
            watcher?.stop()
            watcher = nil
            historyDone = true
            publish()
        }
    }

    /// A full walk in the background (§4 `rebuildIndex`). The current generation
    /// stays searchable until the walk's result replaces it.
    public func rebuild() {
        queue.async { [self] in fullWalk() }
    }

    /// Blocks until every queued walk and event batch is applied and, when
    /// resuming, FSEvents has finished replaying history. False on timeout.
    @discardableResult
    public func waitUntilCaughtUp(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if queue.sync(execute: { historyDone }) { return true }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return false
    }

    /// Writes the snapshot now if anything is unsaved (CLI `index`). Blocks.
    public func flush() {
        queue.sync { if dirty { writeSnapshot() } }
    }

    /// Applies a batch as if FSEvents had delivered it (tests). Blocks.
    func applySync(_ events: [Watcher.Event]) { queue.sync { apply(events) } }

    /// Folds the delta into the base now (tests). Blocks.
    func compactSync() { queue.sync { live?.compact(); publish() } }

    // MARK: writer queue

    private func volumeUUID() -> String? { scope.roots.first.flatMap(Watcher.volumeUUID) }

    private func publish(state: IndexState? = nil, problem: String?? = .none) {
        let gen = live.map { l -> Generation in
            var l = l
            let g = l.generation()
            live = l
            return g
        }
        let watching = watcher != nil
        let unread = unreadable.sorted()
        let last = lastFullScan
        published.withLock { p in
            if let gen { p.generation = gen }
            p.status.fileCount = p.generation.fileCount
            p.status.directoryCount = p.generation.directoryCount
            if let state { p.status.state = state }
            if case .some(let pr) = problem { p.status.snapshotProblem = pr }
            p.status.watching = watching
            p.status.unreadable = unread
            p.status.lastFullScan = last
        }
    }

    private func startWatcher(since: UInt64) {
        watcher?.stop()
        historyDone = false
        watcher = Watcher(paths: scope.roots, since: since, queue: watchQueue) { [weak self] events in
            guard let self else { return }
            self.queue.async { self.apply(events) }
        }
        if watcher == nil { historyDone = true }
    }

    /// Tests only: seconds every full walk sleeps first, to hold a walk in progress.
    static var testWalkDelay: TimeInterval = 0

    private func fullWalk() {
        if Self.testWalkDelay > 0 { Thread.sleep(forTimeInterval: Self.testWalkDelay) }
        let preWalkId = Watcher.currentEventId
        let firstWalk = live == nil
        published.withLock { $0.fullWalks += 1; $0.status.state = .scanning }
        // During a first walk, flushed builders are published as partial
        // generations so searches work while scanning (§6.8).
        let partial = OSAllocatedUnfairLock(initialState: PartialWalk())
        let published = self.published
        let flush: @Sendable (CorpusBuilder) -> Void = { b in
            let gen: Generation? = partial.withLock { (s: inout PartialWalk) -> Generation? in
                s.corpora.append(b.freeze())
                guard Date().timeIntervalSince(s.lastPublish) > 0.25 else { return nil }
                s.lastPublish = Date()
                return Generation(segments: s.corpora.map { Segment(corpus: $0) })
            }
            if let gen {
                published.withLock { p in
                    p.generation = gen
                    p.status.fileCount = gen.fileCount
                    p.status.directoryCount = gen.directoryCount
                    p.partialSizes.append(gen.count)
                }
            }
        }
        let onFlush = firstWalk ? flush : nil
        var result = Walker.walk(scope.roots.map { .init(path: $0, isRoot: true) }, scope: scope,
                                 flushEvery: firstWalk ? partialFlushEntries : 0, onFlush: onFlush)
        // Merge into the largest builder, so the biggest buffers are not copied again,
        // releasing each smaller builder as soon as it is copied (§10 #7: per-thread
        // builders and the merged copy are not all held at once).
        var rest = result.builders.sorted { $0.count < $1.count }
        result.builders = []
        var merged = rest.popLast() ?? CorpusBuilder()
        while let b = rest.popLast() { merged.append(contentsOf: b) }
        live = nil
        live = LiveIndex(base: merged.freeze())
        merged = CorpusBuilder()
        unreadable = Set(result.unreadable)
        lastFullScan = Date()
        lastEventId = preWalkId
        dirty = true
        partial.withLock { $0.corpora = [] }
        publish(state: .ready)
        writeSnapshot()
        Self.returnFreedPages()  // also when there is no snapshot to write
    }

    /// Hands the pages a walk or a compaction freed back to the OS. malloc keeps
    /// freed pages mapped as "reusable": not in the footprint, but counted as
    /// resident until reused — 660 MB resident against a 165 MB footprint after an
    /// in-app walk of 611 k entries (§10 #7, docs/BENCHMARKS.md).
    static func returnFreedPages() { malloc_zone_pressure_relief(nil, 0) }

    private struct PartialWalk {
        var corpora: [Corpus] = []
        var lastPublish = Date.distantPast
    }

    private func writeSnapshot() {
        writeScheduled = false
        guard let url = snapshotURL, var l = live, !published.withLock({ $0.retired }) else { dirty = false; return }
        l.compact()
        live = l
        let meta = SnapshotMeta(scope: scope, lastFullScan: lastFullScan ?? Date(), eventId: lastEventId,
                                volumeUUID: volumeUUID(), unreadable: unreadable.sorted())
        do {
            try Snapshot.write(l.base, meta: meta, to: url)
            dirty = false
        } catch {
            // A cache that cannot be written costs only the next launch a walk.
            os_log("snapshot write failed: %{public}@", "\(error)")
        }
        publish()
        Self.returnFreedPages()  // the compaction above freed the previous base
    }

    private func scheduleWrite() {
        guard dirty, !writeScheduled, snapshotURL != nil else { return }
        writeScheduled = true
        queue.asyncAfter(deadline: .now() + snapshotInterval) { [weak self] in
            guard let self, self.writeScheduled, self.dirty else { return }
            self.writeSnapshot()
        }
    }

    // MARK: incremental updates (§6.6)

    /// Applies one FSEvents batch. Each event path is re-read from the filesystem
    /// (flags are hints: FSEvents coalesces them), so a stale, duplicated or
    /// reordered event cannot leave the index different from the tree.
    func apply(_ events: [Watcher.Event]) {
        guard !stopped, var l = live else { return }
        published.withLock { $0.eventBatches += 1 }
        var full = false
        var maxId = lastEventId
        var work: [(String, UInt32)] = []
        for e in events {
            maxId = max(maxId, e.id)
            if e.flags & Watcher.historyDone != 0 { historyDone = true; continue }
            var p = e.path
            while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
            if e.flags & Watcher.dropped != 0 { full = true; continue }
            if e.flags & Watcher.mustScan != 0 && scope.roots.contains(where: { Scope.covers(p, $0) }) {
                full = true
                continue
            }
            work.append((p, e.flags))
        }
        if full {
            fullWalk()
            return
        }
        kernelDirs.removeAll()
        rewalked.removeAll()
        // Byte order puts every ancestor before its descendants, so a path below a
        // directory already re-walked in this batch is skipped: the walk read it
        // after every event in the batch happened (§10 #5: `git clone`, unzip).
        work.sort { $0.0.utf8.lexicographicallyPrecedes($1.0.utf8) }
        for (p, f) in work where !underRewalked(p) { handle(p, flags: f, &l) }
        live = l
        lastEventId = maxId
        if !work.isEmpty {
            dirty = true
            if l.needsCompaction {
                live?.compact()
                Self.returnFreedPages()
            }
            publish()
            scheduleWrite()
        }
    }

    private func handle(_ path: String, flags: UInt32, _ l: inout LiveIndex) {
        let parent = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        // A CACHEDIR.TAG appearing or vanishing changes whether its directory is skipped.
        if name == "CACHEDIR.TAG" && rules.needsTagCheck(ArraySlice((parent as NSString).lastPathComponent.utf8)) {
            if scope.nameRulesAdmit(parent, rules), scope.governingRoot(parent) != nil {
                handle(parent, flags: Watcher.createdOrRenamed, &l)
            }
        }
        guard admits(path) else {
            // Outside the scope (`~/Library/Caches/…`, `node_modules/…`): dropped
            // after string checks only — except that a direct child of an
            // excluded directory still changes that directory's mtime.
            refresh(parent, &l)
            return
        }
        // An event recorded before an ancestor's case-only rename names the old
        // spelling, which still resolves on a case-insensitive volume: re-spell the
        // parent as the kernel reports it. Only a difference of case or Unicode
        // normalization counts, so a firmlinked or otherwise aliased spelling can
        // never send a live entry to removal.
        let kernelParent = kernelDirs[parent] ?? Scope.kernelPath(parent)
        kernelDirs[parent] = kernelParent
        if let kp = kernelParent, !kp.utf8.elementsEqual(parent.utf8),
           kp.precomposedStringWithCanonicalMapping.lowercased() == parent.precomposedStringWithCanonicalMapping.lowercased() {
            remove(path, &l)
            if let info = Self.entryInfo(kp + "/" + name).info {
                let truePath = kp + "/" + info.name
                if admits(truePath) { existing(truePath, info, forced: true, &l) }
            }
            refresh(kp, &l)
            return
        }
        let lookup = Self.entryInfo(path)
        if case .unknown = lookup { return }
        let info = lookup.info
        // Bytes, not `String ==`: canonically equivalent spellings (NFC/NFD) are
        // equal Strings but different paths to the byte-keyed index (§6.6).
        if let info, info.name.utf8.elementsEqual(name.utf8) {
            existing(path, info, forced: flags & (Watcher.createdOrRenamed | Watcher.mustScan) != 0, &l)
        } else {
            // Gone — or present under another spelling: on a case-insensitive
            // volume `foo` still resolves after `foo` → `Foo`. The stored name wins.
            remove(path, &l)
            if let info {
                let truePath = parent + "/" + info.name
                if admits(truePath) { existing(truePath, info, forced: true, &l) }
            }
        }
        refresh(parent, &l)
    }

    /// Whether a strict ancestor of `path` was re-walked earlier in this batch.
    private func underRewalked(_ path: String) -> Bool {
        guard !rewalked.isEmpty else { return false }
        let p = Array(path.utf8)
        var k = p.count - 1
        while k > 0 {
            if p[k] == 0x2F && rewalked.contains(Array(p[..<k])) { return true }
            k -= 1
        }
        return false
    }

    /// In scope by every rule: names and paths (cheap), CACHEDIR.TAG ancestors,
    /// and the device of the parent (§6.10).
    private func admits(_ path: String) -> Bool {
        guard scope.nameRulesAdmit(path, rules), let root = scope.governingRoot(path) else { return false }
        if path == root { return true }
        for t in scope.tagCandidates(path, rules) where Walker.exists(t + "/CACHEDIR.TAG") { return false }
        let parent = (path as NSString).deletingLastPathComponent
        guard parent != root else { return true }
        guard let pa = Walker.lstatAttrs(parent), let ra = Walker.lstatAttrs(root) else { return false }
        return pa.dev == ra.dev
    }

    private func existing(_ path: String, _ info: EntryInfo, forced: Bool, _ l: inout LiveIndex) {
        let isRoot = scope.roots.contains(path)
        if info.isDir {
            if (forced && !isRoot) || l.kind(of: path) != .directory {
                remove(path, &l)
                rewalked.insert(Array(path.utf8))
                // One thread: an event's directory is usually small, and spinning up
                // the full pool per directory dominated a batch of thousands.
                let r = Walker.walk([.init(path: path, isRoot: isRoot)], scope: scope, threads: 1)
                for b in r.builders {
                    let c = b.freeze()
                    for i in 0..<c.count { l.upsert(c.path(i), c.kind(i), c.records[i].mtime) }
                }
                unreadable.formUnion(r.unreadable)
            } else {
                l.upsert(path, .directory, info.mtime)
            }
        } else {
            if l.kind(of: path) == .directory { remove(path, &l) }
            l.upsert(path, .file, info.mtime)
        }
    }

    private func remove(_ path: String, _ l: inout LiveIndex) {
        let keep = scope.roots.filter { $0 != path && Scope.covers(path, $0) && Walker.lstatAttrs($0)?.isDir == true }
        l.remove(path, keep: keep)
        unreadable = unreadable.filter { u in
            !(u == path || u.hasPrefix(path + "/")) || keep.contains { u == $0 || u.hasPrefix($0 + "/") }
        }
    }

    /// Updates the mtime of directory `dir` if it is indexed (§5.7 ties use it).
    private func refresh(_ dir: String, _ l: inout LiveIndex) {
        guard scope.governingRoot(dir) != nil, scope.nameRulesAdmit(dir, rules), l.kind(of: dir) == .directory,
              let a = Walker.lstatAttrs(dir), a.isDir else { return }
        l.upsert(dir, .directory, a.mtime)
    }

    struct EntryInfo {
        let name: String
        let isDir: Bool
        let mtime: Int64
    }

    enum Lookup {
        case found(EntryInfo)
        case gone
        /// The entry could not be read: neither present nor proven gone.
        case unknown

        var info: EntryInfo? { if case .found(let i) = self { return i } else { return nil } }
    }

    /// The stored name, type and mtime of `path`, never following a link (§6.9).
    static func entryInfo(_ path: String) -> Lookup {
        var al = attrlist()
        al.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        al.commonattr = attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_OBJTYPE) | attrgroup_t(ATTR_CMN_MODTIME)
        let size = 4 + 8 + 4 + 16 + Int(NAME_MAX) * 3 + 8
        let buf = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { buf.deallocate() }
        guard Walker.at(path, { getattrlistat($0, $1, &al, buf, size, UInt(FSOPT_NOFOLLOW)) }) == 0 else {
            // Only "no such entry" is a deletion; any other failure (ENAMETOOLONG,
            // EIO, EACCES…) says nothing about the entry, so it is left as indexed.
            return errno == ENOENT || errno == ENOTDIR ? .gone : .unknown
        }
        // Invariant: the kernel wrote length, name reference, object type, mtime in
        // that order, and the name bytes inside `buf` (its length includes the NUL).
        let ref = UnsafeRawPointer(buf) + 4
        let off = Int(ref.loadUnaligned(as: Int32.self))
        let len = Int(ref.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
        guard len >= 1, 4 + off + len <= size else { return .unknown }
        let name = String(decoding: UnsafeRawBufferPointer(start: ref + off, count: len - 1), as: UTF8.self)
        let type = (UnsafeRawPointer(buf) + 12).loadUnaligned(as: UInt32.self)
        let mtime = Int64((UnsafeRawPointer(buf) + 16).loadUnaligned(as: Int.self))
        return .found(EntryInfo(name: name, isDir: type == VDIR.rawValue, mtime: mtime))
    }
}
