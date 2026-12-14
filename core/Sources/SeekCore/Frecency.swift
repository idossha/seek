// Frecency (docs/ARCHITECTURE.md §7.2, §5.6): one JSON file
// `{ "<path>": { "count": n, "lastUsed": <seconds since 1970>, "queries": { "<query>": n } } }`,
// written atomically (temp file + rename), loaded tolerantly (unreadable → empty
// and a reported problem), entries for vanished paths dropped at load.
//
// A value type: the Engine keeps one under its lock and replaces it per activation.
// Every time-dependent answer takes `now`, so tests inject a clock (§5.7 holds with
// a fixed one).

import Foundation

public struct Frecency: Sendable, Equatable {
    public struct Entry: Sendable, Equatable, Codable {
        public var count: Int
        /// Seconds since 1970.
        public var lastUsed: Double
        /// Normalised query (`Frecency.normalize`) → times this path was chosen for it.
        public var queries: [String: Int]

        public init(count: Int, lastUsed: Double, queries: [String: Int] = [:]) {
            self.count = count
            self.lastUsed = lastUsed
            self.queries = queries
        }
    }

    public private(set) var entries: [String: Entry]
    /// Why the file was not used; nil when it was read or is absent.
    public var problem: String?

    public static let halfLife: Double = 14 * 24 * 3600
    /// Bonus ceiling, in the matcher's tenths of a token point (§5.6): under half of
    /// one whole-word token's score (84–100 points), so it stays an adjustment.
    public static let maxBonus = 400
    /// Bounds that keep the file and the frecent segment small (§5.6: "a few thousand").
    static let maxEntries = 2000
    static let maxQueriesPerEntry = 32

    public init(entries: [String: Entry] = [:], problem: String? = nil) {
        self.entries = entries
        self.problem = problem
    }

    // MARK: file

    /// Reads `url`. Absent → empty, no problem. Unreadable or malformed → empty and
    /// `problem` set; the file is left as it is. Entries whose path `exists` denies are dropped.
    public static func load(_ url: URL, exists: (String) -> Bool = Frecency.pathExists) -> Frecency {
        guard FileManager.default.fileExists(atPath: url.path) else { return Frecency() }
        guard let data = FileManager.default.contents(atPath: url.path) else {
            return Frecency(problem: "frecency \(url.path) is unreadable; history is empty this session")
        }
        guard let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) else {
            return Frecency(problem: "frecency \(url.path) is malformed; history is empty this session")
        }
        let kept = decoded.filter { $0.key.hasPrefix("/") && $0.value.count > 0 && exists($0.key) }
        return Frecency(entries: kept)
    }

    /// Writes atomically (temp file in the same directory, then rename).
    public func save(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        try enc.encode(entries).write(to: url, options: .atomic)
    }

    public static func pathExists(_ p: String) -> Bool {
        var st = stat()
        return lstat(p, &st) == 0
    }

    // MARK: learning

    /// Folded tokens joined by one space — the form queries are stored and compared in.
    public static func normalize(_ query: String) -> String {
        Fold.tokens(query).map { String(decoding: $0, as: UTF8.self) }.joined(separator: " ")
    }

    /// Records that `path` was chosen for `query` at `now`.
    public mutating func record(_ path: String, query: String, now: Date) {
        var e = entries[path] ?? Entry(count: 0, lastUsed: 0)
        e.count += 1
        e.lastUsed = now.timeIntervalSince1970
        let q = Frecency.normalize(query)
        if !q.isEmpty {
            e.queries[q, default: 0] += 1
            if e.queries.count > Frecency.maxQueriesPerEntry {
                // shortcut: drops the least-used query (ties by text); upgrade to per-query recency if it matters.
                if let worst = e.queries.min(by: { ($0.value, $1.key) < ($1.value, $0.key) }) {
                    e.queries.removeValue(forKey: worst.key)
                }
            }
        }
        entries[path] = e
        if entries.count > Frecency.maxEntries {
            let t = now
            if let worst = entries.min(by: { (weight($0.value, t), $1.key) < (weight($1.value, t), $0.key) }) {
                entries.removeValue(forKey: worst.key)
            }
        }
    }

    // MARK: scoring (§5.6)

    /// `count × 0.5^(age / 14 days)`; a future `lastUsed` counts as age 0.
    public func weight(_ e: Entry, _ now: Date) -> Double {
        Double(e.count) * Frecency.decay(e.lastUsed, now)
    }

    static func decay(_ lastUsed: Double, _ now: Date) -> Double {
        let age = max(0, now.timeIntervalSince1970 - lastUsed)
        return pow(0.5, age / Frecency.halfLife)
    }

    /// The rank bonus for `path`: `min(maxBonus, 150 × log2(1 + weight))` — 150 for
    /// one fresh activation, 88 after one half-life, 400 at about six fresh ones.
    public func bonus(_ path: String, now: Date) -> Int32 {
        guard let e = entries[path] else { return 0 }
        let w = weight(e, now)
        return Int32(min(Double(Frecency.maxBonus), (150 * log2(1 + w)).rounded(.down)))
    }

    /// The learned answer for `query` (§5.6): among entries with a recorded query
    /// that the normalised `query` is a prefix of, the one with the largest
    /// `Σ count(recorded query) × decay(lastUsed)`; ties to the later `lastUsed`,
    /// then the smaller path. Nil for an empty query or when nothing was learned.
    public func learned(for query: String, now: Date) -> String? {
        let q = Frecency.normalize(query)
        guard !q.isEmpty else { return nil }
        var best: (path: String, score: Double, last: Double)?
        for (path, e) in entries {
            let n = e.queries.reduce(0) { $1.key.hasPrefix(q) ? $0 + $1.value : $0 }
            guard n > 0 else { continue }
            let s = Double(n) * Frecency.decay(e.lastUsed, now)
            if let b = best {
                if s < b.score || (s == b.score && (e.lastUsed < b.last || (e.lastUsed == b.last && path > b.path))) {
                    continue
                }
            }
            best = (path, s, e.lastUsed)
        }
        return best?.path
    }

    /// Paths by descending weight, ties by path (the empty query, §5.6).
    public func ranked(now: Date) -> [String] {
        entries.map { ($0.key, weight($0.value, now)) }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
            .map(\.0)
    }
}
