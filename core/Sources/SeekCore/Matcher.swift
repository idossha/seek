// Matching and ranking (docs/ARCHITECTURE.md §5) over a flat corpus (§6.3).
//
// One search is up to three parallel passes over an immutable generation:
//   1. strict  — every token matches (§5.1, §5.2); also records which tokens of
//                four or more characters matched some *name* strictly;
//   2. typo    — only when such a token had no strict name match anywhere: that
//                token may match a name word at Damerau–Levenshtein 1 (§5.3);
//   3. dropped — only when passes 1–2 found nothing and there are ≥ 2 tokens:
//                entries matching a subset of the tokens, ranked by how many query
//                characters they explain (§5.4). Entries that miss only tokens of
//                one or two characters (and match every longer one) are found by
//                the strict pass and join this tier whatever passes 1–2 found (§5.10).
// Ranks are tier-major, so every strict hit outranks every typo hit, which
// outranks every dropped-token hit. Ties fall to mtime, path length, bytes (§5.7).

import Foundation
import os

public enum MatchTier: UInt8, Sendable {
    case strict = 0, typo = 1, dropped = 2

    /// The §4 name of the tier (`SearchHit.tier`).
    var api: HitTier {
        switch self { case .strict: return .strict; case .typo: return .typo; case .dropped: return .partial }
    }
}

/// One scored entry. `rank` is higher-is-better and totally ordered together
/// with the §5.7 tie-breaks by `Corpus.isBetter`.
public struct MatchHit: Sendable, Equatable {
    public let entry: Int32
    public let rank: Int32
    public let tier: MatchTier
}

/// A query folded and tokenised once (§3).
public struct PreparedQuery: Sendable, Equatable {
    public let text: String
    /// Folded tokens, at most 32.
    public let tokens: [[UInt8]]
    /// Tokens (bit i = token i) that were allowed typo matching in this search.
    public internal(set) var typoTokens: UInt32 = 0

    public init(_ text: String) {
        self.text = text
        tokens = Array(Fold.tokens(text).prefix(32))
    }
}

public struct MatchResult: Sendable {
    /// Best first, at most `limit`.
    public var hits: [MatchHit]
    /// Entries that matched in the tier(s) that produced `hits`.
    public var totalMatched: Int
    public var query: PreparedQuery
}

private let NO = Int32.min
private let chunkSize = 8192
// Tier bases: entry scores stay within ±50,000,000, dropped-tier ranks under 10,100,000.
private let strictBase: Int32 = 300_000_000
private let typoBase: Int32 = 200_000_000
/// §5.5 kind bonus of an app (directory 60, file 0), in tenths of a token point: 30
/// points, so an app matched at a word start outranks a file matched whole at its
/// name start (80 + 30 > 107), and loses to anything better by more than that.
let appBonus = 300
/// §5.2: names longer than this many folded bytes are prose and lose 1 point per 4 bytes over (≤ 30).
let longName = 80
/// §5.11 specificity, in tenths of a point: when two or more tokens match in the name, this
/// times the share of the name's words they match (extension excluded, at most 1).
/// 40 points: the smallest of 20/30/40/60/80/120 that holds SP-1 (2026-12-14, docs/DECISIONS.md).
let specificityWeight = 400

/// Cancellation flag shared between a task's cancellation handler and the scan's
/// worker threads.
final class CancelFlag: Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: false)
    func set() { lock.withLock { $0 = true } }
    var isSet: Bool { lock.withLock { $0 } }
}

extension Corpus {
    /// The full §4 answer: scan, rank, and build `SearchHit`s with `titleMatches`.
    /// `among` restricts the search to those entry indices (M3 merges frecent items
    /// this way). Returns nil when `isCancelled` reported true during the scan.
    public func search(
        _ query: SearchQuery,
        among indices: [Int32]? = nil,
        isCancelled: () -> Bool = { false }
    ) -> SearchResponse? {
        let t0 = DispatchTime.now().uptimeNanoseconds
        guard let result = match(query.text, limit: query.limit, among: indices, isCancelled: isCancelled) else {
            return nil
        }
        let hits = searchHits(result)
        return SearchResponse(
            query: query, hits: hits, totalMatched: result.totalMatched,
            elapsedNanoseconds: DispatchTime.now().uptimeNanoseconds - t0)
    }

    /// `search` with the calling task's cancellation (§4: nil when cancelled).
    public func search(_ query: SearchQuery, among indices: [Int32]? = nil) async -> SearchResponse? {
        let flag = CancelFlag()
        return await withTaskCancellationHandler {
            Task.isCancelled ? nil : search(query, among: indices, isCancelled: { flag.isSet })
        } onCancel: {
            flag.set()
        }
    }

    /// Scan and rank only. Returns nil when `isCancelled` reported true.
    public func match(
        _ text: String,
        limit: Int,
        among indices: [Int32]? = nil,
        isCancelled: () -> Bool = { false }
    ) -> MatchResult? {
        guard let r = matchSegments([Segment(corpus: self, live: indices)], text, limit: limit, isCancelled: isCancelled) else {
            return nil
        }
        return MatchResult(hits: r.hits.map(\.hit), totalMatched: r.totalMatched, query: r.query)
    }

    /// One phase over this corpus (or its `among` entries): best first, at most `limit`.
    fileprivate func phase(
        _ phase: Phase, _ query: PreparedQuery, typoSet: UInt32, table: [Int32]?, among indices: [Int32]?,
        limit: Int, isCancelled: () -> Bool
    ) -> Scorer.PhaseOut? {
        let n = indices?.count ?? count
        let longSet = query.tokens.enumerated().reduce(UInt32(0)) { $1.element.count >= 4 ? $0 | (1 << UInt32($1.offset)) : $0 }
        let allSet: UInt32 = query.tokens.count == 32 ? .max : (1 << UInt32(query.tokens.count)) - 1
        return withScorer(query, typoTokens: typoSet, table: table) { sc in
            withIndices(indices) { idx in
                sc.phase(phase, n: n, idx: idx, limit: limit, longSet: longSet, allSet: allSet, isCancelled: isCancelled)
            }
        }
    }

    /// `SearchHit`s for `result.hits`, with `titleMatches` as UTF-16 offsets into
    /// the unfolded title (§4). Match positions are computed only here, for the
    /// final top-K.
    public func searchHits(_ result: MatchResult) -> [SearchHit] {
        guard !result.hits.isEmpty else { return [] }
        return withScorer(result.query, typoTokens: result.query.typoTokens, table: nil) { sc in
            result.hits.map { hit in
                let e = Int(hit.entry)
                let k = kind(e)
                return SearchHit(
                    kind: k, path: path(e), title: title(e),
                    titleMatches: titleMatches(sc, entry: e, tier: hit.tier),
                    score: hit.rank, bundleID: nil, tier: hit.tier.api,
                    modified: k == .app ? nil : Date(timeIntervalSince1970: TimeInterval(records[e].mtime)))
            }
        }
    }

    /// The query as entry `e` spelled it (§5.6): each token that matched only at edit distance 1
    /// (§5.3) is replaced by the folded name word, or word prefix, it matched; the others stay.
    /// Folded tokens joined by one space, as `Frecency.normalize` stores queries.
    public func correctedQuery(_ q: PreparedQuery, entry e: Int) -> String {
        let r = records[e]
        return withScorer(q, typoTokens: q.typoTokens, table: nil) { sc in
            withUnsafeTemporaryAllocation(of: Int32.self, capacity: Int(r.nameLength) + 64) { buf in
                // Invariant: a token records at most max(token length, name length) positions.
                (0..<sc.nTok).map { t -> String in
                    var np = 0
                    if sc.token(t, r, nil, nil).score == NO, q.typoTokens & (1 << UInt32(t)) != 0,
                       sc.typo(t, r, buf.baseAddress, &np) != NO, np > 0 {
                        let a = Int(buf[0])
                        return String(decoding: folded[a..<(a + np)], as: UTF8.self)
                    }
                    return String(decoding: q.tokens[t], as: UTF8.self)
                }.joined(separator: " ")
            }
        }
    }

    /// The total order of §5.7 (rank, then newer, then shorter path, then bytes).
    public func isBetter(_ a: MatchHit, _ b: MatchHit) -> Bool {
        withScorer(PreparedQuery(""), typoTokens: 0, table: nil) { $0.better(Cand(rank: a.rank, entry: a.entry), Cand(rank: b.rank, entry: b.entry)) }
    }

    /// Parent matches for every distinct parent and every token of ≥ 3 characters,
    /// computed once per search (§5.8): `table[t * parents.count + p]` is the
    /// parent score of token t for parent p, or `Int32.min`. Nil when no token can
    /// match a parent, or when a small `among` set makes direct matching cheaper.
    fileprivate func parentTable(_ q: PreparedQuery, among indices: [Int32]?, isCancelled: () -> Bool) -> [Int32]? {
        let nPar = parents.count
        guard nPar > 0, q.tokens.contains(where: { $0.count >= 3 }) else { return nil }
        if let indices, indices.count * 4 < nPar { return nil }
        var table = [Int32](repeating: NO, count: q.tokens.count * nPar)
        withScorer(q, typoTokens: 0, table: nil) { sc in
            table.withUnsafeMutableBufferPointer { tb in
                let chunks = (nPar + chunkSize - 1) / chunkSize
                // Invariant: iteration c writes only parents [c*chunkSize, …) of each token row.
                DispatchQueue.concurrentPerform(iterations: chunks) { c in
                    if isCancelled() { return }
                    let lo = c * chunkSize
                    let hi = min(nPar, lo + chunkSize)
                    for t in 0..<sc.nTok where sc.tLen[t] >= 3 {
                        let row = tb.baseAddress! + t * nPar
                        for p in lo..<hi { row[p] = sc.parentScore(t, p) }
                    }
                }
            }
        }
        return table
    }

    private func titleMatches(_ sc: Scorer, entry e: Int, tier: MatchTier) -> [Int] {
        let r = records[e]
        let nameLen = Int(r.nameLength)
        let s = Int(r.nameOffset)
        var rel = Set<Int>()
        withUnsafeTemporaryAllocation(of: Int32.self, capacity: nameLen + 64) { buf in
            // Invariant: a token records at most max(token length, name length) positions.
            for t in 0..<sc.nTok {
                var np = 0
                var got = sc.token(t, r, buf.baseAddress, &np).score
                if got == NO && tier == .typo && sc.typoSet & (1 << UInt32(t)) != 0 {
                    np = 0
                    got = sc.typo(t, r, buf.baseAddress, &np)
                }
                if got != NO {
                    for k in 0..<np { rel.insert(Int(buf[k]) - s) }
                }
            }
        }
        guard !rel.isEmpty else { return [] }
        // Map folded name bytes back to UTF-16 offsets of the unfolded title.
        var map: [Int] = []
        map.reserveCapacity(nameLen)
        raw.withUnsafeBufferPointer { rb in
            let o = Int(r.rawOffset) + Int(r.titleStart)
            Fold.fold(UnsafeBufferPointer(rebasing: rb[o..<(o + Int(r.titleLength))])) { _, u16, _ in map.append(u16) }
        }
        return Array(Set(rel.compactMap { $0 >= 0 && $0 < map.count ? map[$0] : nil })).sorted()
    }

    private func withIndices<T>(_ indices: [Int32]?, _ body: (UnsafePointer<Int32>?) -> T) -> T {
        guard let indices else { return body(nil) }
        return indices.withUnsafeBufferPointer { body($0.baseAddress) }
    }

    private func withScorer<T>(_ q: PreparedQuery, typoTokens: UInt32, table: [Int32]?, _ body: (Scorer) -> T) -> T {
        var tBytes: [UInt8] = []
        var tOff: [Int32] = []
        var tLen: [Int32] = []
        var tMask: [UInt64] = []
        var tPairs: [UInt64] = []
        var tChar: [UInt64] = []
        var tPair: [UInt64] = []
        for t in q.tokens {
            tOff.append(Int32(tBytes.count))
            tLen.append(Int32(t.count))
            tMask.append(Fold.mask(t))
            tBytes += t
            var all: UInt64 = 0
            for (i, b) in t.enumerated() {
                tChar.append(Fold.maskBit(b))
                let pair = i == 0 ? 0 : Fold.bigramBit(t[i - 1], b)
                tPair.append(pair)
                all |= pair
            }
            tPairs.append(all)
        }
        tBytes.append(0)  // never empty, so baseAddress is non-nil
        tOff.append(0); tLen.append(0); tMask.append(0); tPairs.append(0); tChar.append(0); tPair.append(0)
        let tableArray = table ?? [NO]
        // Invariant for every pointer below: the arrays are immutable `let`s of this
        // generation (or locals) and outlive `body`; empty corpora never reach a scan.
        return folded.withUnsafeBufferPointer { fb in
            raw.withUnsafeBufferPointer { rb in
                records.withUnsafeBufferPointer { recb in
                    tBytes.withUnsafeBufferPointer { qb in
                        tOff.withUnsafeBufferPointer { ob in
                            tLen.withUnsafeBufferPointer { lb in
                                tMask.withUnsafeBufferPointer { mb in
                                  parents.withUnsafeBufferPointer { pb in
                                   tableArray.withUnsafeBufferPointer { tab in
                                   tPairs.withUnsafeBufferPointer { tpsb in
                                   tChar.withUnsafeBufferPointer { tcb in
                                   tPair.withUnsafeBufferPointer { tpb in
                                    let empty = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
                                    defer { empty.deallocate() }
                                    let empR = UnsafeMutablePointer<EntryRecord>.allocate(capacity: 1)
                                    defer { empR.deallocate() }
                                    let empP = UnsafeMutablePointer<ParentRecord>.allocate(capacity: 1)
                                    defer { empP.deallocate() }
                                    return body(Scorer(
                                        T: fb.baseAddress ?? UnsafePointer(empty),
                                        raw: rb.baseAddress ?? UnsafePointer(empty),
                                        R: recb.baseAddress ?? UnsafePointer(empR),
                                        P: pb.baseAddress ?? UnsafePointer(empP),
                                        nPar: parents.count,
                                        table: table == nil ? nil : tab.baseAddress,
                                        Q: qb.baseAddress!, tOff: ob.baseAddress!, tLen: lb.baseAddress!,
                                        tMask: mb.baseAddress!, tPairs: tpsb.baseAddress!, tChar: tcb.baseAddress!,
                                        tPair: tpb.baseAddress!, nTok: q.tokens.count, typoSet: typoTokens))
                                   }
                                   }
                                   }
                                   }
                                  }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

/// One searchable part of a generation (§6.4): a corpus and, when some of its
/// entries are dead (deleted or replaced since it was built), the live ones.
public struct Segment: Sendable {
    public let corpus: Corpus
    /// Live entry indices, or nil when every entry is live.
    public let live: [Int32]?

    /// `live` is checked here, once, not on every search: the matcher's unsafe
    /// code indexes records with these values.
    public init(corpus: Corpus, live: [Int32]? = nil) {
        if let live {
            precondition(live.allSatisfy { $0 >= 0 && Int($0) < corpus.count }, "entry index out of range")
        }
        self.corpus = corpus
        self.live = live
    }

    public var count: Int { live?.count ?? corpus.count }
}

/// A hit in a multi-segment search: which segment, and the hit within it.
public struct SegmentHit: Sendable, Equatable {
    public let segment: Int
    public let hit: MatchHit
}

/// §5 over several segments as if they were one corpus. Every per-corpus decision
/// is combined before it is taken: the §5.3 typo trigger uses the strict count and
/// the name-match flags of all segments together, and the §5.4 dropped tier opens
/// only when no segment produced a strict or typo hit. Ranks depend only on the
/// entry and the query, and the merge uses the §5.7 order (rank, newer, shorter,
/// bytes), so the answer equals that of one corpus holding the same live entries
/// (pinned by `IndexEquivalenceTests`). Returns nil when cancelled.
///
/// `keepAll` names segments whose every hit is returned even past `limit` (the
/// Engine's app and frecent segments, §5.6: a frecent entry is scored directly,
/// not only when it lands in the textual top-N). They take part in every tier
/// decision like any other segment; their hits come after the cut list, in
/// §5.7 order, and do not count against `limit`.
public func matchSegments(
    _ segs: [Segment], _ text: String, limit: Int, keepAll: Set<Int> = [], isCancelled: () -> Bool = { false }
) -> (hits: [SegmentHit], totalMatched: Int, query: PreparedQuery)? {
    var query = PreparedQuery(text)
    let n = segs.reduce(0) { $0 + $1.count }
    guard !query.tokens.isEmpty, limit > 0, n > 0 else { return ([], 0, query) }
    let active = segs.indices.filter { segs[$0].count > 0 }
    let longSet = query.tokens.enumerated().reduce(UInt32(0)) { $1.element.count >= 4 ? $0 | (1 << UInt32($1.offset)) : $0 }
    var tables: [Int: [Int32]] = [:]
    for i in active {
        tables[i] = segs[i].corpus.parentTable(query, among: segs[i].live, isCancelled: isCancelled)
    }
    if isCancelled() { return nil }

    /// Runs one phase on every active segment; nil when cancelled.
    typealias Run = (hits: [SegmentHit], kept: [SegmentHit], count: Int, flags: UInt32,
                     partial: [SegmentHit], partialKept: [SegmentHit], partialCount: Int)
    func run(_ phase: Phase, _ tier: MatchTier, typoSet: UInt32) -> Run? {
        var hits: [SegmentHit] = [], kept: [SegmentHit] = []
        var partial: [SegmentHit] = [], partialKept: [SegmentHit] = []
        var count = 0, partialCount = 0
        var flags: UInt32 = 0
        for i in active {
            let all = keepAll.contains(i)
            guard let out = segs[i].corpus.phase(phase, query, typoSet: typoSet, table: tables[i], among: segs[i].live,
                                                 limit: all ? segs[i].count : limit, isCancelled: isCancelled) else { return nil }
            let mapped = out.hits.map { SegmentHit(segment: i, hit: MatchHit(entry: $0.entry, rank: $0.rank, tier: tier)) }
            let pmapped = out.partial.map { SegmentHit(segment: i, hit: MatchHit(entry: $0.entry, rank: $0.rank, tier: .dropped)) }
            if all { kept += mapped; partialKept += pmapped } else { hits += mapped; partial += pmapped }
            count += out.count
            partialCount += out.partialCount
            flags |= out.flags
        }
        if active.count > 1 { hits.sort { segmentBetter(segs, $0, $1) }; partial.sort { segmentBetter(segs, $0, $1) } }
        kept.sort { segmentBetter(segs, $0, $1) }
        partialKept.sort { segmentBetter(segs, $0, $1) }
        return (Array(hits.prefix(limit)), kept, count, flags, Array(partial.prefix(limit)), partialKept, partialCount)
    }

    guard let strict = run(.strict, .strict, typoSet: 0) else { return nil }
    var hits = strict.hits
    var kept = strict.kept
    var total = strict.count
    // §5.3 trigger: a long token with no strict name match anywhere; and, when
    // the strict pass found nothing at all, every long token (a typo is tried
    // before any token is dropped, §5.4).
    let typoSet = strict.count == 0 ? longSet : longSet & ~strict.flags
    if typoSet != 0 {
        query.typoTokens = typoSet
        guard let typo = run(.typo, .typo, typoSet: typoSet) else { return nil }
        hits += typo.hits.prefix(max(0, limit - hits.count))
        kept += typo.kept
        total += typo.count
    }
    if total == 0 && query.tokens.count >= 2 {
        query.typoTokens = 0
        guard let dropped = run(.dropped, .dropped, typoSet: 0) else { return nil }
        hits = dropped.hits
        kept = dropped.kept
        total = dropped.count
    } else if strict.partialCount > 0 {
        // §5.10: entries that miss only short tokens are dropped-tier hits even beside
        // strict or typo hits; the dropped pass would rank them exactly so (first, since
        // they explain every longer token). Their title matches use no typo tokens.
        hits += strict.partial.prefix(max(0, limit - hits.count))
        kept += strict.partialKept
        total += strict.partialCount
    }
    return (hits + kept, total, query)
}

/// §5.7 across segments: rank, newer mtime, shorter path, path bytes; then
/// segment and entry (reached only for identical paths, which a generation
/// never holds twice).
func segmentBetter(_ segs: [Segment], _ a: SegmentHit, _ b: SegmentHit) -> Bool {
    if a.hit.rank != b.hit.rank { return a.hit.rank > b.hit.rank }
    let ca = segs[a.segment].corpus
    let cb = segs[b.segment].corpus
    let ra = ca.records[Int(a.hit.entry)]
    let rb = cb.records[Int(b.hit.entry)]
    if ra.mtime != rb.mtime { return ra.mtime > rb.mtime }
    if ra.pathLength != rb.pathLength { return ra.pathLength < rb.pathLength }
    let pa = ca.raw[Int(ra.rawOffset)..<Int(ra.rawOffset) + Int(ra.pathLength)]
    let pb = cb.raw[Int(rb.rawOffset)..<Int(rb.rawOffset) + Int(rb.pathLength)]
    if pa != pb { return pa.lexicographicallyPrecedes(pb) }
    if a.segment != b.segment { return a.segment < b.segment }
    return a.hit.entry < b.hit.entry
}

/// The §4 answer over several segments.
public func searchSegments(
    _ segs: [Segment], _ query: SearchQuery, isCancelled: () -> Bool = { false }
) -> SearchResponse? {
    let t0 = DispatchTime.now().uptimeNanoseconds
    guard let r = matchSegments(segs, query.text, limit: query.limit, isCancelled: isCancelled) else { return nil }
    // Title matches per segment, then back into the merged order.
    var built = [SearchHit?](repeating: nil, count: r.hits.count)
    for s in Set(r.hits.map(\.segment)) {
        let mine = r.hits.indices.filter { r.hits[$0].segment == s }
        let res = MatchResult(hits: mine.map { r.hits[$0].hit }, totalMatched: 0, query: r.query)
        for (k, h) in zip(mine, segs[s].corpus.searchHits(res)) { built[k] = h }
    }
    return SearchResponse(query: query, hits: built.compactMap { $0 }, totalMatched: r.totalMatched,
                          elapsedNanoseconds: DispatchTime.now().uptimeNanoseconds - t0)
}

struct Cand {
    var rank: Int32
    var entry: Int32
}

enum Phase { case strict, typo, dropped }

/// The hot loop. Holds raw pointers into one generation and the prepared tokens;
/// performs no allocation per candidate.
struct Scorer {
    let T: UnsafePointer<UInt8>       // folded bytes
    let raw: UnsafePointer<UInt8>     // path bytes
    let R: UnsafePointer<EntryRecord>
    let P: UnsafePointer<ParentRecord>
    let nPar: Int
    /// Precomputed parent scores (`Corpus.parentTable`), or nil to match directly.
    let table: UnsafePointer<Int32>?
    let Q: UnsafePointer<UInt8>       // token bytes
    let tOff: UnsafePointer<Int32>
    let tLen: UnsafePointer<Int32>
    let tMask: UnsafePointer<UInt64>
    /// Per token: OR of its adjacent-pair bits. Per token byte (at `tOff`): its
    /// character bit, and the pair bit with the previous byte.
    let tPairs: UnsafePointer<UInt64>
    let tChar: UnsafePointer<UInt64>
    let tPair: UnsafePointer<UInt64>
    let nTok: Int
    let typoSet: UInt32

    struct PhaseOut {
        var hits: [Cand]
        var count: Int
        var flags: UInt32
        /// Strict pass only: entries missing nothing but short tokens, ranked as dropped-tier hits (§5.10).
        var partial: [Cand] = []
        var partialCount = 0
    }

    private struct ChunkOut {
        var hits: [Cand] = []
        var count = 0
        var flags: UInt32 = 0
        var partial: [Cand] = []
        var partialCount = 0
        var cancelled = false
    }

    // MARK: parallel scan

    func phase(
        _ phase: Phase, n: Int, idx: UnsafePointer<Int32>?, limit: Int,
        longSet: UInt32, allSet: UInt32, isCancelled: () -> Bool
    ) -> PhaseOut? {
        let chunks = (n + chunkSize - 1) / chunkSize
        let hasShort = (0..<nTok).contains { tLen[$0] <= 2 }
        var outs = [ChunkOut](repeating: ChunkOut(), count: chunks)
        outs.withUnsafeMutableBufferPointer { ob in
            // Invariant: iteration c writes only ob[c].
            DispatchQueue.concurrentPerform(iterations: chunks) { c in
                if isCancelled() { ob[c].cancelled = true; return }
                var heap: [Cand] = []
                heap.reserveCapacity(limit)
                var count = 0
                var flags: UInt32 = 0
                var pheap: [Cand] = []
                var pcount = 0
                let lo = c * chunkSize
                let hi = min(n, lo + chunkSize)
                for k in lo..<hi {
                    let e: Int
                    if let idx { e = Int(idx[k]) } else { e = k }
                    let rank: Int32
                    var partial = false
                    switch phase {
                    case .strict: rank = strict(e, longSet: longSet, allSet: allSet, hasShort: hasShort, flags: &flags, partial: &partial)
                    case .typo: rank = typo(e)
                    case .dropped: rank = dropped(e, allSet: allSet)
                    }
                    if rank == NO { continue }
                    if partial {
                        pcount += 1
                        push(Cand(rank: rank, entry: Int32(e)), &pheap, limit)
                        continue
                    }
                    count += 1
                    push(Cand(rank: rank, entry: Int32(e)), &heap, limit)
                }
                ob[c] = ChunkOut(hits: heap, count: count, flags: flags, partial: pheap, partialCount: pcount, cancelled: false)
            }
        }
        if outs.contains(where: { $0.cancelled }) || isCancelled() { return nil }
        var all: [Cand] = []
        var partial: [Cand] = []
        var count = 0
        var partialCount = 0
        var flags: UInt32 = 0
        for o in outs {
            all += o.hits
            partial += o.partial
            count += o.count
            partialCount += o.partialCount
            flags |= o.flags
        }
        all.sort(by: better)
        partial.sort(by: better)
        return PhaseOut(hits: Array(all.prefix(limit)), count: count, flags: flags,
                        partial: Array(partial.prefix(limit)), partialCount: partialCount)
    }

    // MARK: per-entry evaluation

    /// Every token matches: a strict rank. Every token of three or more characters
    /// matches (there is one) but a shorter one does not: `partial` is set and the
    /// rank is the dropped tier's (§5.10). Otherwise NO.
    @inline(__always)
    private func strict(_ e: Int, longSet: UInt32, allSet: UInt32, hasShort: Bool, flags: inout UInt32, partial: inout Bool) -> Int32 {
        let r = R[e]
        var all = true
        var shortMissing = false
        var anyLong = false
        var sum: Int32 = 0
        var nameChars = 0
        var nameToks = 0
        // Tokens of three or more characters first, then the short ones: a sum does not
        // depend on the order, and a short token's miss then means "only short ones missed".
        // A query with no short token takes one pass, as before §5.10.
        for pass in 0..<(hasShort ? 2 : 1) {
            for t in 0..<nTok {
                let isShort = hasShort && tLen[t] <= 2
                if hasShort && isShort != (pass == 1) { continue }
                let bit = UInt32(1) << UInt32(t)
                // After a failure, keep testing only long tokens whose "matched a name
                // somewhere" flag (the §5.3 trigger) is still unknown in this chunk.
                if !all && (longSet & ~flags & bit) == 0 { continue }
                if !isShort { anyLong = true }
                let m = token(t, r, nil, nil)
                if m.score == NO {
                    if isShort && all { shortMissing = true; continue }
                    all = false
                    if longSet & ~flags == 0 { return NO }
                    continue
                }
                if m.inName {
                    flags |= bit
                    nameChars += Int(tLen[t])
                    nameToks += 1
                }
                sum += m.score
            }
        }
        guard all else { return NO }
        if shortMissing {
            guard anyLong else { return NO }
            partial = true
            return dropped(e, allSet: allSet)
        }
        return strictBase + adjust(r, sum, nameChars, nameToks)
    }

    @inline(__always)
    private func typo(_ e: Int) -> Int32 {
        let r = R[e]
        var used = false
        var sum: Int32 = 0
        var nameChars = 0
        var nameToks = 0
        for t in 0..<nTok {
            var m = token(t, r, nil, nil)
            if m.score == NO {
                guard typoSet & (1 << UInt32(t)) != 0 else { return NO }
                m = (typo(t, r, nil, nil), true)
                if m.score == NO { return NO }
                used = true
            }
            if m.inName { nameChars += Int(tLen[t]); nameToks += 1 }
            sum += m.score
        }
        // An entry with no typo token used was already counted by the strict pass.
        return used ? typoBase + adjust(r, sum, nameChars, nameToks) : NO
    }

    @inline(__always)
    private func dropped(_ e: Int, allSet: UInt32) -> Int32 {
        let r = R[e]
        var matched: UInt32 = 0
        var chars = 0
        var sum: Int32 = 0, longSum: Int32 = 0
        var nameChars = 0, longNameChars = 0
        var nameToks = 0, longNameToks = 0
        var longMissing = false, anyLong = false
        for t in 0..<nTok {
            let long = tLen[t] > 2
            if long { anyLong = true }
            let m = token(t, r, nil, nil)
            if m.score == NO { if long { longMissing = true }; continue }
            matched |= 1 << UInt32(t)
            chars += Int(tLen[t])
            if m.inName { nameChars += Int(tLen[t]); nameToks += 1 }
            sum += m.score
            if long {
                longSum += m.score
                if m.inName { longNameChars += Int(tLen[t]); longNameToks += 1 }
            }
        }
        if matched == 0 || matched == allSet { return NO }
        // §5.10: an entry that misses only short tokens ranks first in the tier, and among such
        // entries the short tokens count for nothing (`al` opening "Albedo" is no evidence).
        if anyLong && !longMissing {
            let text = min(max(Int(adjust(r, longSum, longNameChars, longNameToks)) + 50_000, 0), 99_999)
            return Int32(100 * 100_000 + text)
        }
        // Rank by query characters explained, then text score (§5.4).
        let text = min(max(Int(adjust(r, sum, nameChars, nameToks)) + 50_000, 0), 99_999)
        return Int32(min(chars, 99) * 100_000 + text)
    }

    /// The entry score, in tenths of a token-score point: token scores, plus
    /// coverage of the name (0–6 points, weighted by evidence: one matched
    /// character says little about a one-letter name, four or more say it all),
    /// minus 2 per directory level (§5.2 depth: a deeper file containing the same
    /// word loses even when its name is shorter) and hidden components, plus the
    /// kind bonus that breaks near-ties app > directory > file (§5.5).
    @inline(__always)
    private func adjust(_ r: EntryRecord, _ sum: Int32, _ nameChars: Int, _ nameToks: Int) -> Int32 {
        let nameLen = max(1, Int(r.nameLength))
        var s = 10 * Int(sum) + 60 * min(nameChars, nameLen) * min(nameChars, 4) / (4 * nameLen)
        // §5.11: two or more tokens in the name, and the name is mostly those words.
        if nameToks >= 2 { s += specificityWeight * min(nameToks, nameWords(r)) / nameWords(r) }
        // An app's install location (`/System/Library/CoreServices/Finder.app`) is not relevance.
        if r.kind != 0 { s -= 20 * min(Int(r.depth), 15) }
        // A name longer than 80 bytes is prose (a note or log titled by a sentence):
        // a query naming a few of its words is weak evidence. 1 point per 4 bytes over.
        if nameLen > longName { s -= 10 * min(30, (nameLen - longName) / 4) }
        if r.flags & 1 != 0 { s -= 150 }
        if r.flags & 2 != 0 { s -= 80 }
        s += r.kind == 0 ? appBonus : (r.kind == 1 ? 60 : 0)
        return Int32(s)
    }

    /// Words of the folded name (§3 word starts that are not separators), without a file's
    /// extension; at least 1. Read only for candidates that matched two or more name tokens.
    @inline(__always)
    private func nameWords(_ r: EntryRecord) -> Int {
        let s = Int(r.nameOffset)
        let e = s + Int(r.nameLength)
        var n = 0
        var lastDot = -1
        var p = s
        while p < e {
            let b = T[p]
            if b == 0x2E { lastDot = p }
            if !Fold.isSeparator(b) && isWS(p, s, r.nameStarts) { n += 1 }
            p += 1
        }
        // A file's extension: 1–8 bytes after the last dot, no separator among them, not a leading dot.
        if r.kind == 2 && lastDot > s && e - lastDot - 1 >= 1 && e - lastDot - 1 <= 8 { n -= 1 }
        return max(1, n)
    }

    // MARK: token matching

    /// Strict match of token `t` against entry `r`: name first, then parent (§5.2:
    /// any name match outranks any parent match). Positions (absolute folded
    /// offsets) are recorded only for name matches.
    @inline(__always)
    func token(_ t: Int, _ r: EntryRecord, _ pos: UnsafeMutablePointer<Int32>?, _ np: UnsafeMutablePointer<Int>?) -> (score: Int32, inName: Bool) {
        let m = Int(tLen[t])
        let qp = Q + Int(tOff[t])
        let mask = tMask[t]
        let s = Int(r.nameOffset)
        let e = s + Int(r.nameLength)
        let o = Int(tOff[t])
        if m <= 2 {
            // §5.8: one- and two-character tokens match at word starts of names only.
            if mask & ~r.nameMask != 0 || r.nameStartChars & tChar[o] == 0 { return (NO, false) }
            if m == 2 && r.nameBigrams & tPair[o + 1] == 0 && r.nameStartChars & tChar[o + 1] == 0 {
                return (NO, false)
            }
            return (short(qp, m, s, e, r.nameStarts, pos, np), true)
        }
        if mask & ~r.nameMask == 0 && namePlausible(t, o, m, r) {
            let sc = segment(qp, m, s, e, r.nameStarts, true, pos, np)
            if sc != NO { return (sc, true) }
        }
        if pos != nil { return (NO, false) }
        let sc = table.map { $0[t * nPar + Int(r.parent)] } ?? parentScore(t, Int(r.parent))
        return (sc, false)
    }

    /// Necessary condition for any name match of a token of ≥ 3 characters, from
    /// two precomputed 64-bit sets: every adjacent pair of the token is either
    /// adjacent in the name (a bigram) or split at a chunk boundary, whose second
    /// character begins a word; and the token either starts at a word start or is
    /// contiguous (all its bigrams present). Rejects most names without a byte read.
    @inline(__always)
    private func namePlausible(_ t: Int, _ o: Int, _ m: Int, _ r: EntryRecord) -> Bool {
        let sc = r.nameStartChars
        let bg = r.nameBigrams
        if sc & tChar[o] == 0 && bg & tPairs[t] != tPairs[t] { return false }
        var i = 1
        while i < m {
            if bg & tPair[o + i] == 0 && sc & tChar[o + i] == 0 { return false }
            i += 1
        }
        return true
    }

    /// Token `t` (≥ 3 characters) against parent `p`: a third of the name score,
    /// without the start bonus (§5.2: any name match outranks any parent match).
    func parentScore(_ t: Int, _ p: Int) -> Int32 {
        let m = Int(tLen[t])
        let pr = P[p]
        if m < 3 || tMask[t] & ~pr.mask != 0 { return NO }
        let s = Int(pr.foldOffset)
        let e = s + Int(pr.foldLength)
        // Parents carry no precomputed word starts: derive the separator ones for
        // the first 64 bytes (no camel case in parents).
        var bits: UInt64 = 1
        var k = s + 1
        while k < min(e, s + 64) {
            if Fold.isSeparator(T[k - 1]) { bits |= 1 << UInt64(k - s) }
            k += 1
        }
        let sc = segment(Q + Int(tOff[t]), m, s, e, bits, false, nil, nil)
        return sc == NO ? NO : sc / 3
    }

    @inline(__always)
    private func isWS(_ p: Int, _ s: Int, _ bits: UInt64) -> Bool {
        if p == s { return true }
        let j = p - s
        if j < 64 && (bits >> UInt64(j)) & 1 != 0 { return true }
        return Fold.isSeparator(T[p - 1])
    }

    /// The first word start after `p` in [s, e), or `e`. Word starts in the first 64
    /// bytes come from `bits`; only bytes past 64 are scanned (separators only).
    @inline(__always)
    private func nextWS(_ p: Int, _ s: Int, _ e: Int, _ bits: UInt64) -> Int {
        let j = p - s + 1  // first candidate offset
        if j < 64 {
            let rest = j <= 0 ? bits : bits & ~((UInt64(1) << UInt64(j)) - 1)
            if rest != 0 { return min(e, s + rest.trailingZeroBitCount) }
        }
        var q = max(s + 64, p + 1)
        while q < e && !Fold.isSeparator(T[q - 1]) { q += 1 }
        return min(q, e)
    }

    @inline(__always)
    private func isBoundary(_ p: Int, _ s: Int, _ e: Int, _ bits: UInt64) -> Bool {
        p >= e || Fold.isSeparator(T[p]) || isWS(p, s, bits)
    }

    @inline(__always)
    private func atNameStart(_ p: Int, _ s: Int) -> Bool {
        p == s || (p == s + 1 && T[s] == 0x2E)
    }

    /// Score table (name; a parent match scores a third, without the start bonus):
    ///   whole word 84–100 · word-start prefix 80 · chunks beginning every word 85 ·
    ///   initials 70 · word-start chunks 60 − 4 per extra chunk (≥ 36) ·
    ///   contiguous mid-word 50 · +15 when the match begins the name.
    private func segment(
        _ qp: UnsafePointer<UInt8>, _ m: Int, _ s: Int, _ e: Int, _ bits: UInt64, _ name: Bool,
        _ pos: UnsafeMutablePointer<Int32>?, _ np: UnsafeMutablePointer<Int>?
    ) -> Int32 {
        if m > e - s { return NO }
        var best = NO
        var bestAt = -1
        var i = s
        let last = e - m
        while i <= last {
            var k = 0
            while k < m && T[i + k] == qp[k] { k += 1 }
            if k == m {
                var sc: Int32
                if isWS(i, s, bits) {
                    sc = isBoundary(i + m, s, e, bits) ? 80 + 4 * Int32(min(m, 5)) : 80
                } else {
                    sc = 50
                }
                if name && atNameStart(i, s) { sc += 15 }
                if sc > best { best = sc; bestAt = i }
            }
            i += 1
        }
        if best < 80 && m <= 64 {
            let c = chunked(qp, m, s, e, bits, name, best, pos, np)
            if c != NO { return c }
        }
        if best != NO, let pos, let np {
            for k in 0..<m { pos[np.pointee + k] = Int32(bestAt + k) }
            np.pointee += m
        }
        return best
    }

    private func short(
        _ qp: UnsafePointer<UInt8>, _ m: Int, _ s: Int, _ e: Int, _ bits: UInt64,
        _ pos: UnsafeMutablePointer<Int32>?, _ np: UnsafeMutablePointer<Int>?
    ) -> Int32 {
        var best = NO
        var at = -1
        var at2 = -1
        let c0 = qp[0]
        var p = nextWS(s - 1, s, e, bits)
        while p < e {
            if T[p] == c0 && (m == 1 || (p + 1 < e && T[p + 1] == qp[1])) {
                var sc: Int32 = isBoundary(p + m, s, e, bits) ? 80 + 4 * Int32(m) : 80
                if atNameStart(p, s) { sc += 15 }
                if sc > best { best = sc; at = p; at2 = m == 2 ? p + 1 : -1 }
            }
            p = nextWS(p, s, e, bits)
        }
        if best == NO && m == 2 {
            // Initials: both characters at word starts, in order.
            var p1 = nextWS(s - 1, s, e, bits)
            outer: while p1 < e {
                if T[p1] == c0 {
                    var p2 = nextWS(p1, s, e, bits)
                    while p2 < e {
                        if T[p2] == qp[1] {
                            best = atNameStart(p1, s) ? 85 : 70
                            at = p1; at2 = p2
                            break outer
                        }
                        p2 = nextWS(p2, s, e, bits)
                    }
                }
                p1 = nextWS(p1, s, e, bits)
            }
        }
        if best != NO, let pos, let np {
            pos[np.pointee] = Int32(at); np.pointee += 1
            if at2 >= 0 { pos[np.pointee] = Int32(at2); np.pointee += 1 }
        }
        return best
    }

    /// The §5.2 floor. A scattered match counts only when it is spelled by chunks
    /// that each begin at a word start, where every chunk but the last is a whole
    /// word, ≥ 3 characters, or a single initial that follows only initials or
    /// whole words, and a last chunk shorter than 3 that is not a whole word
    /// follows an initial or a whole word. So `vsc`, `vsco`, `reflib`, `fxdoc`
    /// match; `tarvin` matches neither "Tartan-Diving" (mid-word jump) nor
    /// "Tarvis-Notes" (a lone letter after a partial word), and `corstan` does
    /// not match "Corstner_…_Algae-Networks" (`corst`+`a`+`n`). Returns NO unless
    /// the score beats `minScore`.
    private func chunked(
        _ qp: UnsafePointer<UInt8>, _ m: Int, _ s: Int, _ e: Int, _ bits: UInt64, _ name: Bool,
        _ minScore: Int32, _ pos: UnsafeMutablePointer<Int32>?, _ np: UnsafeMutablePointer<Int>?
    ) -> Int32 {
        // Cheap necessary conditions first: q[0] begins a word, and q is a
        // subsequence from there.
        var p = nextWS(s - 1, s, e, bits)
        while p < e && T[p] != qp[0] { p = nextWS(p, s, e, bits) }
        if p >= e { return NO }
        var k = 0
        while p < e {
            if T[p] == qp[k] { k += 1; if k == m { break } }
            p += 1
        }
        if k < m { return NO }
        return withUnsafeTemporaryAllocation(of: Int32.self, capacity: 64) { wsb -> Int32 in
            // Invariant: at most 64 word starts are written; W counts them.
            let ws = wsb.baseAddress!
            var W = 0
            var p = nextWS(s - 1, s, e, bits)
            while p < e && W < 64 {
                ws[W] = Int32(p)
                W += 1
                p = nextWS(p, s, e, bits)
            }
            if W == 0 { return NO }
            let states = m * W * 2
            return withUnsafeTemporaryAllocation(of: Int8.self, capacity: states * 3) { mb -> Int32 in
                // Invariant: memo, choiceL, choiceW are three disjoint `states`-long ranges.
                let memo = mb.baseAddress!
                memset(memo, 0xFF, states)
                let dp = ChunkDP(T: T, q: qp, m: m, ws: UnsafePointer(ws), W: W, s: s, e: e, bits: bits,
                                 memo: memo, choiceL: memo + states, choiceW: memo + 2 * states)
                var bestC = 100
                var bestW = -1
                for w in 0..<W where T[Int(ws[w])] == qp[0] {
                    let c = dp.solve(0, w, 1)
                    if c < bestC { bestC = c; bestW = w }
                }
                if bestC >= 100 { return NO }
                var sc: Int32
                if name && bestC == W {
                    sc = 85  // the chunks begin every word of the name: `vsc`, `vscode`
                } else if bestC == m {
                    sc = 70
                } else {
                    sc = max(36, 60 - 4 * Int32(bestC - 1))
                }
                if name && atNameStart(Int(ws[bestW]), s) { sc += 15 }
                if sc <= minScore { return NO }
                if let pos, let np {
                    var qi = 0
                    var w = bestW
                    var prevOK = 1
                    while true {
                        let key = (qi * W + w) * 2 + prevOK
                        let l = Int(dp.choiceL[key])
                        let start = Int(ws[w])
                        for j in 0..<l { pos[np.pointee + j] = Int32(start + j) }
                        np.pointee += l
                        let next = Int(dp.choiceW[key])
                        if next < 0 { break }
                        prevOK = (l == 1 || dp.isBoundary(start + l)) ? 1 : 0
                        qi += l
                        w = next
                    }
                }
                return sc
            }
        }
    }

    /// §5.3: token `t` (≥ 4 characters) against the name's words at
    /// Damerau–Levenshtein distance 1. A whole word scores 56–64 and a word prefix
    /// 41–49, by edit: transposition (the commonest slip, `tarvin`) above
    /// insertion/deletion above substitution, so `tarvin` prefers Tavrin to Garvin.
    func typo(_ t: Int, _ r: EntryRecord, _ pos: UnsafeMutablePointer<Int32>?, _ np: UnsafeMutablePointer<Int>?) -> Int32 {
        let m = Int(tLen[t])
        guard m >= 4 else { return NO }
        let qp = Q + Int(tOff[t])
        // Distance 1 introduces at most one character the name lacks.
        if (tMask[t] & ~r.nameMask).nonzeroBitCount > 1 { return NO }
        let s = Int(r.nameOffset)
        let e = s + Int(r.nameLength)
        let bits = r.nameStarts
        var best = NO
        var bestA = 0
        var bestL = 0
        var p = s
        while p < e {
            guard !Fold.isSeparator(T[p]), isWS(p, s, bits) else { p += 1; continue }
            var q2 = p + 1
            while q2 < e && !Fold.isSeparator(T[q2]) && !isWS(q2, s, bits) { q2 += 1 }
            let L = q2 - p
            var sc = NO
            var len = L
            let whole = abs(L - m) <= 1 ? editClass(qp, m, T + p, L) : 0
            if whole > 0 {
                sc = 52 + 4 * Int32(whole)
            } else {
                for k in (m - 1)...(m + 1) where k < L {
                    let c = editClass(qp, m, T + p, k)
                    if c > 0 { sc = 37 + 4 * Int32(c); len = k; break }
                }
            }
            if sc != NO {
                if atNameStart(p, s) { sc += 15 }
                if sc > best { best = sc; bestA = p; bestL = len }
            }
            p = q2
        }
        if best != NO, let pos, let np {
            for j in 0..<bestL { pos[np.pointee + j] = Int32(bestA + j) }
            np.pointee += bestL
        }
        return best
    }

    // MARK: top-K

    /// §5.7 total order: rank, newer mtime, shorter path, path bytes, entry index.
    func better(_ a: Cand, _ b: Cand) -> Bool {
        if a.rank != b.rank { return a.rank > b.rank }
        let ra = R[Int(a.entry)]
        let rb = R[Int(b.entry)]
        if ra.mtime != rb.mtime { return ra.mtime > rb.mtime }
        if ra.pathLength != rb.pathLength { return ra.pathLength < rb.pathLength }
        let c = memcmp(raw + Int(ra.rawOffset), raw + Int(rb.rawOffset), Int(ra.pathLength))
        if c != 0 { return c < 0 }
        return a.entry < b.entry
    }

    /// Bounded heap whose root is the worst kept candidate.
    @inline(__always)
    private func push(_ c: Cand, _ h: inout [Cand], _ k: Int) {
        if h.count < k {
            h.append(c)
            var i = h.count - 1
            while i > 0 {
                let p = (i - 1) / 2
                if better(h[p], h[i]) { h.swapAt(p, i); i = p } else { break }
            }
        } else if better(c, h[0]) {
            h[0] = c
            var i = 0
            let n = h.count
            while true {
                var w = i
                let l = 2 * i + 1
                let r = l + 1
                if l < n && better(h[w], h[l]) { w = l }
                if r < n && better(h[w], h[r]) { w = r }
                if w == i { break }
                h.swapAt(i, w)
                i = w
            }
        }
    }
}

/// Memoised minimum-chunk search behind `Scorer.chunked`.
private struct ChunkDP {
    let T: UnsafePointer<UInt8>
    let q: UnsafePointer<UInt8>
    let m: Int
    let ws: UnsafePointer<Int32>
    let W: Int
    let s: Int
    let e: Int
    let bits: UInt64
    let memo: UnsafeMutablePointer<Int8>
    let choiceL: UnsafeMutablePointer<Int8>
    let choiceW: UnsafeMutablePointer<Int8>

    func isWS(_ p: Int) -> Bool {
        if p == s { return true }
        let j = p - s
        if j < 64 && (bits >> UInt64(j)) & 1 != 0 { return true }
        return Fold.isSeparator(T[p - 1])
    }

    func isBoundary(_ p: Int) -> Bool {
        p >= e || Fold.isSeparator(T[p]) || isWS(p)
    }

    /// Fewest chunks spelling q[qi...] with the next chunk starting at word start
    /// `w`; `prevOK` is 1 when the previous chunk was an initial or a whole word
    /// (or there was none). 100 means impossible.
    func solve(_ qi: Int, _ w: Int, _ prevOK: Int) -> Int {
        let key = (qi * W + w) * 2 + prevOK
        if memo[key] >= 0 { return Int(memo[key]) }
        var best = 100
        var bl = 0
        var bw = -1
        let p = Int(ws[w])
        var maxL = 0
        while qi + maxL < m && p + maxL < e && T[p + maxL] == q[qi + maxL] { maxL += 1 }
        var l = maxL
        while l >= 1 {
            let end = p + l
            let whole = isBoundary(end)
            let strong = l >= 3 || whole
            if qi + l == m {
                if qi == 0 || strong || prevOK == 1 { best = 1; bl = l; bw = -1; break }
            } else if (l == 1 && prevOK == 1) || strong {
                let nextOK = (l == 1 || whole) ? 1 : 0
                // An initial is followed by the very next word: initials name
                // consecutive words (`vsc`), never a pick from a long sentence.
                let stop = l == 1 && !whole ? min(W, w + 2) : W
                var w2 = w + 1
                while w2 < stop {
                    let p2 = Int(ws[w2])
                    if p2 >= end && T[p2] == q[qi + l] {
                        let c = solve(qi + l, w2, nextOK) + 1
                        if c < best { best = c; bl = l; bw = w2 }
                    }
                    w2 += 1
                }
            }
            l -= 1
        }
        best = min(best, 100)
        memo[key] = Int8(best)
        choiceL[key] = Int8(bl)
        choiceW[key] = Int8(bw)
        return best
    }
}

/// Damerau–Levenshtein distance ≤ 1, classified: 0 farther, 1 substitution,
/// 2 insertion or deletion, 3 adjacent transposition, 4 equal.
@inline(__always)
private func editClass(_ a: UnsafePointer<UInt8>, _ la: Int, _ b: UnsafePointer<UInt8>, _ lb: Int) -> Int {
    if la == lb {
        var i = 0
        while i < la && a[i] == b[i] { i += 1 }
        if i == la { return 4 }
        if i + 1 < la && a[i] == b[i + 1] && a[i + 1] == b[i]
            && memcmp(a + i + 2, b + i + 2, la - i - 2) == 0 { return 3 }
        return memcmp(a + i + 1, b + i + 1, la - i - 1) == 0 ? 1 : 0
    }
    guard abs(la - lb) == 1 else { return 0 }
    let (x, lx, y) = la < lb ? (a, la, b) : (b, lb, a)
    var i = 0
    while i < lx && x[i] == y[i] { i += 1 }
    return memcmp(x + i, y + i + 1, lx - i) == 0 ? 2 : 0
}

extension Segment {
    /// §5.9: this segment narrowed to the entries strictly below directory `dir`
    /// (kernel spelling), and those of them directly in it. The test is per
    /// distinct parent: a parent qualifies when its folded path is `dir`'s fold or
    /// below it, and — because folding merges spellings such as `cafe` and `café` —
    /// when the path bytes of its first entry begin with `dir/`. Every other entry
    /// costs one table lookup, not a path comparison. The entries are visited in
    /// parallel chunks, each with its own copy of the parent table.
    func below(_ dir: String) -> (segment: Segment, direct: [Int32]) {
        let c = corpus
        let isRoot = dir == "/"
        let prefix = Array((isRoot ? "/" : dir + "/").utf8)
        let f = Fold.fold(dir)
        // 0 not below; 1 candidate, 2 candidate directly in `dir`; +2 once confirmed; 5 refuted.
        var verdict = [UInt8](repeating: 0, count: c.parents.count)
        var any = false
        c.folded.withUnsafeBufferPointer { fb in
            c.parents.withUnsafeBufferPointer { pb in
                f.withUnsafeBufferPointer { fp in
                    for p in 0..<pb.count {
                        let n = Int(pb[p].foldLength), o = Int(pb[p].foldOffset)
                        if isRoot { verdict[p] = n == 1 ? 2 : 1; any = true; continue }
                        // Invariant: o + n ≤ folded.count (validated records); f.count ≤ n is checked first.
                        guard n >= fp.count, memcmp(fb.baseAddress! + o, fp.baseAddress!, fp.count) == 0 else { continue }
                        if n == fp.count { verdict[p] = 2; any = true } else if fb[o + fp.count] == 0x2F { verdict[p] = 1; any = true }
                    }
                }
            }
        }
        guard any else { return (Segment(corpus: c, live: []), []) }
        let n = count
        let width = chunkSize * 8
        let chunks = (n + width - 1) / width
        var inside = [[Int32]](repeating: [], count: chunks)
        var direct = [[Int32]](repeating: [], count: chunks)
        withLiveEntries { idx in
            c.records.withUnsafeBufferPointer { rec in
                c.raw.withUnsafeBufferPointer { raw in
                    prefix.withUnsafeBufferPointer { pre in
                        inside.withUnsafeMutableBufferPointer { ib in
                            direct.withUnsafeMutableBufferPointer { db in
                                // Invariant: iteration k writes only ib[k], db[k] and its own table copy; entry
                                // indices come from `live` (checked at init); rawOffset + pathLength ≤ raw.count.
                                DispatchQueue.concurrentPerform(iterations: chunks) { k in
                                    var local = verdict
                                    var mine: [Int32] = [], here: [Int32] = []
                                    mine.reserveCapacity(min(n, (k + 1) * width) - k * width)
                                    for j in (k * width)..<min(n, (k + 1) * width) {
                                        let e = idx == nil ? j : Int(idx.unsafelyUnwrapped[j])
                                        let r = rec[e]
                                        let p = Int(r.parent)
                                        var v = local[p]
                                        if v == 0 || v == 5 { continue }
                                        if v <= 2 {
                                            let ok = Int(r.pathLength) > pre.count
                                                && memcmp(raw.baseAddress! + Int(r.rawOffset), pre.baseAddress!, pre.count) == 0
                                            v = ok ? v + 2 : 5
                                            local[p] = v
                                            if !ok { continue }
                                        }
                                        mine.append(Int32(e))
                                        if v == 4 { here.append(Int32(e)) }
                                    }
                                    ib[k] = mine
                                    db[k] = here
                                }
                            }
                        }
                    }
                }
            }
        }
        func concat(_ parts: [[Int32]]) -> [Int32] {
            var out: [Int32] = []
            out.reserveCapacity(parts.reduce(0) { $0 + $1.count })
            for part in parts { out.append(contentsOf: part) }
            return out
        }
        // Everything is below `dir` (a scope at or above every root): the segment as it is.
        if inside.reduce(0, { $0 + $1.count }) == n { return (self, concat(direct)) }
        return (Segment(corpus: c, trusted: concat(inside)), concat(direct))
    }

    private func withLiveEntries<T>(_ body: (UnsafeBufferPointer<Int32>?) -> T) -> T {
        guard let live else { return body(nil) }
        return live.withUnsafeBufferPointer { body($0) }
    }

    /// `live` drawn from an already checked segment of the same corpus.
    private init(corpus: Corpus, trusted live: [Int32]) {
        self.corpus = corpus
        self.live = live
    }
}
