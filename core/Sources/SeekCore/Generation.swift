// Generations (docs/ARCHITECTURE.md §6.4) and the writer-owned live index behind
// incremental updates (§6.6).
//
// A `Generation` is immutable: a list of segments searched as one corpus
// (`matchSegments`). Normally it is two segments — the base corpus from the last
// full walk (with the entries that died since excluded) and a small delta corpus
// of entries added or changed since. `LiveIndex` is the mutable bookkeeping the
// writer keeps to produce the next generation: a tombstone bitset over the base,
// the delta as a dictionary with its keys kept in byte order, and the base's entries sorted by path bytes so a
// path or a whole subtree (`path/…` is one contiguous range of the sort) is
// found by binary search.

import Foundation

public final class Generation: Sendable {
    public let segments: [Segment]
    public let fileCount: Int
    public let directoryCount: Int

    public init(segments: [Segment]) {
        self.segments = segments.filter { $0.count > 0 }
        var files = 0
        var dirs = 0
        for s in self.segments {
            let recs = s.corpus.records
            if let live = s.live {
                for i in live where recs[Int(i)].kind == 1 { dirs += 1 }
            } else {
                for r in recs where r.kind == 1 { dirs += 1 }
            }
            files += s.count
        }
        fileCount = files - dirs
        directoryCount = dirs
    }

    public static let empty = Generation(segments: [])

    public var count: Int { fileCount + directoryCount }

    /// The matcher's answer. A `scope` is taken as the index spells it (no `~`, no
    /// trailing slash; the Engine resolves it first) and narrows the candidates to
    /// the entries below it (§5.9); empty text is answered only by the Engine.
    public func search(_ query: SearchQuery, isCancelled: () -> Bool = { false }) -> SearchResponse? {
        guard let dir = query.scope else { return searchSegments(segments, query, isCancelled: isCancelled) }
        return searchSegments(segments.map { $0.below(dir).segment }, query, isCancelled: isCancelled)
    }

    /// Every live path, unordered (tests and diagnostics).
    public func allPaths() -> [String] {
        segments.flatMap { s in (s.live.map { $0.map(Int.init) } ?? Array(0..<s.corpus.count)).map { s.corpus.path($0) } }
    }
}

struct LiveIndex {
    private(set) var base: Corpus
    private var sorted: [Int32]?
    private var dead: [UInt64]
    private(set) var deadCount = 0
    /// Keyed by path bytes: `String` equality treats NFC and NFD spellings as one
    /// key while the base is looked up by bytes, and the two must agree (§6.6).
    private(set) var delta: [[UInt8]: (kind: ItemKind, mtime: Int64)] = [:]
    /// The delta's keys in byte order, so a subtree (`path/…`) is one range
    /// found by binary search, not a scan of every key (§10 #5).
    private var deltaKeys: [[UInt8]] = []
    private var cachedGeneration: Generation?

    init(base: Corpus) {
        self.base = base
        dead = [UInt64](repeating: 0, count: (base.count + 63) / 64)
    }

    private func isDead(_ i: Int) -> Bool { dead[i >> 6] & (1 << UInt64(i & 63)) != 0 }

    private mutating func kill(_ i: Int) {
        guard !isDead(i) else { return }
        dead[i >> 6] |= 1 << UInt64(i & 63)
        deadCount += 1
    }

    /// Compaction trigger: the delta is rebuilt on every change, so it must stay small.
    var needsCompaction: Bool { delta.count > 20_000 || deadCount > max(50_000, base.count / 10) }

    // MARK: lookup

    private mutating func sortedIndex() -> [Int32] {
        if let sorted { return sorted }
        let s = LiveIndex.sortByPath(base)
        sorted = s
        return s
    }

    /// First position in the sort whose path is ≥ `key`.
    private func lowerBound(_ order: [Int32], _ key: [UInt8]) -> Int {
        base.raw.withUnsafeBufferPointer { raw in
            base.records.withUnsafeBufferPointer { rec in
                key.withUnsafeBufferPointer { k in
                    var lo = 0
                    var hi = order.count
                    while lo < hi {
                        let mid = (lo + hi) / 2
                        if LiveIndex.compare(raw, rec[Int(order[mid])], k) < 0 { lo = mid + 1 } else { hi = mid }
                    }
                    return lo
                }
            }
        }
    }

    private func basePath(_ i: Int32) -> ArraySlice<UInt8> {
        let r = base.records[Int(i)]
        return base.raw[Int(r.rawOffset)..<(Int(r.rawOffset) + Int(r.pathLength))]
    }

    /// The live base entry at `path`, if any.
    private mutating func baseEntry(_ path: [UInt8]) -> Int? {
        let order = sortedIndex()
        let at = lowerBound(order, path)
        guard at < order.count, basePath(order[at]).elementsEqual(path), !isDead(Int(order[at])) else { return nil }
        return Int(order[at])
    }

    /// What is indexed at `path` now (delta first, then the live base).
    mutating func kind(of path: String) -> ItemKind? {
        let key = Array(path.utf8)
        if let d = delta[key] { return d.kind }
        return baseEntry(key).map { base.kind($0) }
    }

    // MARK: mutation

    /// Removes `path` and everything below it, except what lies at or below one of
    /// `keep` (roots inside `path` that still exist and are walked on their own).
    mutating func remove(_ path: String, keep: [String] = []) {
        let keepBytes = keep.map { Array($0.utf8) }
        func kept<C: Collection>(_ p: C) -> Bool where C.Element == UInt8 {
            keepBytes.contains { k in p.starts(with: k) && (p.count == k.count || p.dropFirst(k.count).first == 0x2F) }
        }
        let key = Array(path.utf8)
        let pre = key == [0x2F] ? key : key + [0x2F]
        var changed = false
        if delta.removeValue(forKey: key) != nil {
            deltaKeys.remove(at: deltaPosition(key))
            changed = true
        }
        let lo = deltaPosition(pre)
        var hi = lo
        while hi < deltaKeys.count && deltaKeys[hi].starts(with: pre) { hi += 1 }
        if lo < hi {
            var survivors: [[UInt8]] = []
            for k in deltaKeys[lo..<hi] {
                if kept(k) { survivors.append(k) } else { delta.removeValue(forKey: k) }
            }
            if survivors.count < hi - lo { changed = true }
            deltaKeys.replaceSubrange(lo..<hi, with: survivors)
        }
        if let i = baseEntry(key) { kill(i); changed = true }
        let order = sortedIndex()
        var at = lowerBound(order, pre)
        while at < order.count, basePath(order[at]).starts(with: pre) {
            let i = Int(order[at])
            if !isDead(i) && (keep.isEmpty || !kept(basePath(order[at]))) { kill(i); changed = true }
            at += 1
        }
        if changed { cachedGeneration = nil }
    }

    /// Indexes `path` as `kind` with `mtime`, replacing whatever was there.
    mutating func upsert(_ path: String, _ kind: ItemKind, _ mtime: Int64) {
        let key = Array(path.utf8)
        if let d = delta[key], d.kind == kind, d.mtime == mtime { return }
        if let i = baseEntry(key) {
            if base.kind(i) == kind && base.records[i].mtime == mtime && delta[key] == nil { return }
            kill(i)
        }
        if delta.updateValue((kind, mtime), forKey: key) == nil { deltaKeys.insert(key, at: deltaPosition(key)) }
        cachedGeneration = nil
    }

    // MARK: generations

    mutating func generation() -> Generation {
        if let g = cachedGeneration { return g }
        var live: [Int32]?
        if deadCount > 0 {
            var l = [Int32]()
            l.reserveCapacity(base.count - deadCount)
            for i in 0..<base.count where !isDead(i) { l.append(Int32(i)) }
            live = l
        }
        var b = CorpusBuilder(reservingCapacity: delta.count)
        appendDelta(to: &b)
        let g = Generation(segments: [Segment(corpus: base, live: live), Segment(corpus: b.freeze())])
        cachedGeneration = g
        return g
    }

    /// Folds the delta into a new base and drops the dead entries: every live
    /// entry is re-appended, so the buffers hold nothing dead afterwards.
    mutating func compact() {
        guard deadCount > 0 || !delta.isEmpty else { return }
        var b = CorpusBuilder(reservingCapacity: base.count - deadCount + delta.count)
        base.raw.withUnsafeBufferPointer { raw in
            for i in 0..<base.count where !isDead(i) {
                let r = base.records[i]
                let path = UnsafeBufferPointer(rebasing: raw[Int(r.rawOffset)..<(Int(r.rawOffset) + Int(r.pathLength))])
                let title = r.titleStart == r.pathLength
                    ? UnsafeBufferPointer(rebasing: raw[(Int(r.rawOffset) + Int(r.pathLength))..<(Int(r.rawOffset) + Int(r.pathLength) + Int(r.titleLength))])
                    : nil
                b.append(pathBytes: path, kind: base.kind(i), mtime: r.mtime, titleBytes: title)
            }
        }
        appendDelta(to: &b)
        self = LiveIndex(base: b.freeze())
    }

    /// The delta's entries in path-byte order.
    private func appendDelta(to b: inout CorpusBuilder) {
        for p in deltaKeys {
            let v = delta[p]!  // Invariant: deltaKeys holds exactly delta's keys.
            p.withUnsafeBufferPointer { _ = b.append(pathBytes: $0, kind: v.kind, mtime: v.mtime, titleBytes: nil) }
        }
    }

    /// First position in `deltaKeys` whose key is ≥ `key` (byte order).
    private func deltaPosition(_ key: [UInt8]) -> Int {
        var lo = 0
        var hi = deltaKeys.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if deltaKeys[mid].lexicographicallyPrecedes(key) { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    // MARK: path order

    /// Compares entry `r`'s path bytes with `key` (memcmp order, shorter first on a tie).
    @inline(__always)
    static func compare(_ raw: UnsafeBufferPointer<UInt8>, _ r: EntryRecord, _ key: UnsafeBufferPointer<UInt8>) -> Int {
        let la = Int(r.pathLength)
        let n = min(la, key.count)
        // Invariant: records were validated (built here or by `Snapshot.load`), so
        // rawOffset + pathLength ≤ raw.count; key is a live buffer of key.count bytes.
        let c = n == 0 ? 0 : memcmp(raw.baseAddress! + Int(r.rawOffset), key.baseAddress!, n)
        if c != 0 { return Int(c) }
        return la - key.count
    }

    /// Entry indices of `c` ordered by path bytes: sorted in parallel slices, then
    /// merged pairwise in parallel.
    static func sortByPath(_ c: Corpus) -> [Int32] {
        let n = c.count
        var src = (0..<n).map { Int32($0) }
        guard n > 1 else { return src }
        var dst = [Int32](repeating: 0, count: n)
        c.raw.withUnsafeBufferPointer { raw in
            c.records.withUnsafeBufferPointer { rec in
                func less(_ a: Int32, _ b: Int32) -> Bool {
                    let ra = rec[Int(a)]
                    let rb = rec[Int(b)]
                    // Invariant: validated records, as in `compare`.
                    let pb = UnsafeBufferPointer(start: raw.baseAddress! + Int(rb.rawOffset), count: Int(rb.pathLength))
                    return compare(raw, ra, pb) < 0
                }
                let parts = 16
                var width = (n + parts - 1) / parts
                src.withUnsafeMutableBufferPointer { sb in
                    // Invariant: iteration p sorts only sb[p*width ..< (p+1)*width].
                    DispatchQueue.concurrentPerform(iterations: parts) { p in
                        let lo = min(n, p * width)
                        let hi = min(n, lo + width)
                        if lo < hi { var part = UnsafeMutableBufferPointer(rebasing: sb[lo..<hi]); part.sort(by: less) }
                    }
                }
                while width < n {
                    let w = width
                    let pairs = (n + 2 * w - 1) / (2 * w)
                    src.withUnsafeBufferPointer { sb in
                        dst.withUnsafeMutableBufferPointer { db in
                            // Invariant: pair q reads sb[lo..<hi] and writes only db[lo..<hi].
                            DispatchQueue.concurrentPerform(iterations: pairs) { q in
                                let lo = q * 2 * w
                                let mid = min(n, lo + w)
                                let hi = min(n, lo + 2 * w)
                                var i = lo, j = mid, k = lo
                                while i < mid && j < hi {
                                    if less(sb[j], sb[i]) { db[k] = sb[j]; j += 1 } else { db[k] = sb[i]; i += 1 }
                                    k += 1
                                }
                                while i < mid { db[k] = sb[i]; i += 1; k += 1 }
                                while j < hi { db[k] = sb[j]; j += 1; k += 1 }
                            }
                        }
                    }
                    swap(&src, &dst)
                    width *= 2
                }
            }
        }
        return src
    }
}
