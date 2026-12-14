// SeekAPI — the frozen interface between the engine (core/Sources/SeekCore) and
// anything that drives it (the AppKit shell, seek-cli, tests).
//
// FROZEN (docs/ARCHITECTURE.md §4, §14): changing this file requires editing the
// contract and appending to docs/DECISIONS.md in the same commit. Additive is the
// normal case, and an absent field must reproduce the previous behaviour.

import Foundation

/// What a hit is. Decides the row's badge and the tie-break order (§5.5).
public enum ItemKind: String, Sendable, Codable, CaseIterable {
    case app
    case directory
    case file
}

/// One question from the user.
public struct SearchQuery: Sendable, Equatable, Codable {
    /// Raw text as typed. The engine folds and tokenises it (§3).
    public var text: String
    /// Upper bound on `SearchResponse.hits`.
    public var limit: Int
    /// A directory to search inside (§5.9): only entries strictly below it are
    /// candidates, and empty `text` lists its direct children. `~`, a trailing
    /// slash, another letter case or normalisation are resolved by the engine.
    /// Nil (absent in JSON) searches everything, exactly as before the field existed.
    public var scope: String?

    public init(text: String, limit: Int = 50, scope: String? = nil) {
        self.text = text
        self.limit = limit
        self.scope = scope
    }
}

/// Which tier of §5 produced a hit (§5.3, §5.4).
public enum HitTier: String, Sendable, Codable, CaseIterable {
    /// Every token matched as typed (also every empty-query and folder-listing row).
    case strict
    /// A token matched only at edit distance 1 (§5.3): the query was corrected.
    case typo
    /// Some tokens matched nothing and were dropped (§5.4).
    case partial
}

/// One row of the answer.
public struct SearchHit: Sendable, Equatable, Codable, Identifiable {
    public var kind: ItemKind
    /// Absolute POSIX path, no trailing slash; for an app, the bundle path.
    /// Unique within a response.
    public var path: String
    /// What the row shows: a file or directory's last component, or an app's
    /// localised display name without `.app`.
    public var title: String
    /// UTF-16 code-unit offsets into `title` of the characters the query
    /// matched; ascending, unique. Empty when the match was only in the parent.
    public var titleMatches: [Int]
    /// Higher is better. Comparable only within one response.
    public var score: Int32
    /// Bundle identifier, for apps that have one.
    public var bundleID: String?
    /// The tier the hit came from; nil means unknown (a producer older than the field).
    public var tier: HitTier?
    /// The index's stored modification time of a file or directory, to the second;
    /// nil for apps and from producers older than the field.
    public var modified: Date?

    public var id: String { path }

    public init(
        kind: ItemKind,
        path: String,
        title: String,
        titleMatches: [Int] = [],
        score: Int32 = 0,
        bundleID: String? = nil,
        tier: HitTier? = nil,
        modified: Date? = nil
    ) {
        self.kind = kind
        self.path = path
        self.title = title
        self.titleMatches = titleMatches
        self.score = score
        self.bundleID = bundleID
        self.tier = tier
        self.modified = modified
    }
}

/// The answer to one `SearchQuery`.
public struct SearchResponse: Sendable, Equatable, Codable {
    public var query: SearchQuery
    /// In display order. A consumer never re-sorts, filters or re-scores.
    public var hits: [SearchHit]
    /// How many candidates matched before `limit` was applied.
    public var totalMatched: Int
    /// Wall-clock time the engine spent on this query.
    public var elapsedNanoseconds: UInt64

    public init(query: SearchQuery, hits: [SearchHit], totalMatched: Int, elapsedNanoseconds: UInt64) {
        self.query = query
        self.hits = hits
        self.totalMatched = totalMatched
        self.elapsedNanoseconds = elapsedNanoseconds
    }
}

/// Where the file index is in its life (§6.8).
public enum IndexState: String, Sendable, Codable {
    /// No snapshot loaded and no scan running.
    case empty
    /// A walk is in progress; searches run over what has been indexed so far.
    case scanning
    /// A complete generation is loaded.
    case ready
}

/// Health and size of the engine, for the footer, the status item and `doctor`.
public struct EngineStatus: Sendable, Equatable, Codable {
    public var state: IndexState
    public var fileCount: Int
    public var directoryCount: Int
    public var appCount: Int
    /// When the last complete walk finished; nil if there has never been one.
    public var lastFullScan: Date?
    /// Whether the FSEvents stream is running.
    public var watching: Bool
    /// Every directory the walk was denied (§6.7). Empty means nothing was hidden
    /// from the index by a permission.
    public var unreadableRoots: [String]

    public init(
        state: IndexState,
        fileCount: Int = 0,
        directoryCount: Int = 0,
        appCount: Int = 0,
        lastFullScan: Date? = nil,
        watching: Bool = false,
        unreadableRoots: [String] = []
    ) {
        self.state = state
        self.fileCount = fileCount
        self.directoryCount = directoryCount
        self.appCount = appCount
        self.lastFullScan = lastFullScan
        self.watching = watching
        self.unreadableRoots = unreadableRoots
    }
}

/// The engine as its drivers see it.
public protocol SearchEngine: AnyObject, Sendable {
    /// Runs one search. Safe to call concurrently; never waits for indexing.
    /// Returns nil when the calling task was cancelled before an answer was ready.
    func search(_ query: SearchQuery) async -> SearchResponse?

    /// Tells the engine the user chose `hit` for `query`, so frecency and
    /// query-prefix learning can use it (§5.6). Called before the item is opened.
    func recordActivation(_ hit: SearchHit, query: String)

    /// A consistent snapshot of the engine's state. Cheap; callable from any thread.
    func status() -> EngineStatus

    /// Starts a full walk in the background and returns immediately.
    func rebuildIndex()
}
