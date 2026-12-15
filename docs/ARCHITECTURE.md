# Seek — Architecture Contract

> A keyboard launcher for one Mac: a hotkey opens a panel, and typing fuzzy-finds applications, files
> and directories. Nothing else. macOS 14+, Apple silicon.

This file is the **contract**. Deviating from it requires editing this file in the same commit and
appending an entry to `docs/DECISIONS.md`. Section numbers are cited from code comments and tests — do not
renumber.

Measured figures live in `docs/BENCHMARKS.md` (written by the phase that first measures one); this file
states the *rules*, and quotes a number only where the number is the reason for a rule.

Two words are used precisely: **guarantee** — enforced by code, with a test that fails if it stops being
true; **current behaviour** — true today, but nothing pins it.

---

## 1. Stack decisions (settled)

| Concern | Decision | Why |
|---|---|---|
| Language / build | **Swift 5.10 language mode, SwiftPM, two packages (`core/`, `app/`)** | One toolchain for engine and shell, already familiar to the maintainers; SwiftPM builds only the products a package asks for, so `core` is provably AppKit-free. A Rust core over FFI (nucleo matcher) rejected — nucleo has no typo tolerance or diacritic folding, so the matcher is custom either way, and FFI adds a second toolchain to every build. |
| UI | **AppKit: one borderless `NSPanel` + `NSTableView`** | A launcher is one window whose latency is the product; AppKit gives a non-activating panel and synchronous first paint. SwiftUI rejected — list diffing on every keystroke and no control over panel activation. |
| Hotkey | **Carbon `RegisterEventHotKey`** | Needs no Accessibility or Input Monitoring grant. A `CGEventTap` rejected — requires a TCC grant just to open the panel. |
| Index | **Own in-memory index: parallel directory walk + binary snapshot + FSEvents** | The user's complaint is missed files; the index must be complete and its scope stated (§6). Spotlight's `NSMetadataQuery`/`mdfind` rejected — it is the engine being replaced, `mdfind -name` returned nothing for files that exist on this machine `[M2Max]`, and its ranking is not ours to fix. |
| Matcher | **Own fuzzy matcher over flat byte storage** | Must be order-independent across tokens, diacritic-insensitive and typo-tolerant (§5); no library does all three. |
| Storage | **Snapshot: versioned binary file. Frecency and config: JSON** | Snapshot is a rebuildable cache read at launch; JSON for the two small files a human may read. SQLite rejected — a dependency and a query layer for data that is scanned linearly. |
| Dependencies | **None beyond the macOS SDK** | Every dependency is a build, a licence and an update to carry; nothing here needs one. |
| Tests | **XCTest on `core`; analytic layout/pixel assertions on a hidden app; a benchmark command that prints numbers** | An agent cannot judge a picture or a "feels fast"; it can judge a number. |

**Non-goals:** file-content search; clipboard history; calculator; snippets; emoji; web search; window
switching; extensions or plugins; System Settings panes as results; file operations beyond open, reveal
and copy path — except moving a file or folder to the Trash on an explicit, confirmed user action
(§8.22; narrowed, not withdrawn, 2026-12-14: no permanent delete, rename, move or copy); network and external volumes by default (a configured root *is* in scope); sandboxing and
App Store distribution; Intel and macOS < 14.

---

## 2. Repository layout

```
seek/
  core/                 # SwiftPM package. No AppKit import anywhere (guarantee, §12 import-wall test).
    Sources/SeekAPI/    # Frozen value types + the SearchEngine protocol (§4). Nothing else.
    Sources/SeekCore/   # Matcher, index, watcher, app catalog, frecency, config, Engine.
    Sources/seek-cli/   # Headless CLI over SeekCore: query, index, bench, doctor (§9).
    Tests/              # XCTest; fixtures are generated in-test or by a committed script.
  app/                  # SwiftPM package. The AppKit shell; depends on core by path.
    Sources/Seek/       # Panel, hotkey, table, actions, status item, --render and --ctl (§8, §9).
  scripts/              # bundle.sh, install.sh, bench.sh — each stops before anything irreversible.
  docs/                 # this contract, DECISIONS.md, ROADMAP.md, operator's manuals.
```

Two packages, not two targets: `swift test` builds every target of the package it runs in, so a single
package would make the core's tests compile the AppKit shell.

---

## 3. Shared conventions

* **Path.** An absolute POSIX path, UTF-8, no trailing slash, exactly as the filesystem returned it
  (no normalisation of the stored bytes). Shown to the user with the home prefix abbreviated to `~`.
* **Fold.** The form text is matched in: Unicode canonical decomposition, combining marks removed,
  lowercased. `Dörrfeld`, `Dorrfeld` and `DÖRRFELD` (precomposed or decomposed) fold identically.
  Both query and candidate are folded; nothing is matched unfolded. A name whose fold is empty (only combining marks) is
  stored with its raw bytes, ASCII-lowercased, as its folded name, so it is still an entry
  (`testNameThatFoldsToNothingIsIndexed`).
* **Token.** A query is split on whitespace into tokens. Token order carries no meaning.
* **Word start.** The first character of a name, any character after one of `/ _ - . space ( [`, and a
  lowercase→uppercase transition (`fooBar` → `B`), evaluated on the unfolded text.
* **Name / parent.** The last path component, and everything before it. An app's name is its
  localised display name without `.app`.
* **State.** `SEEK_HOME` overrides every location below, as one directory holding all of them.
  Default: config `~/.config/seek/config.json`; frecency `~/Library/Application Support/Seek/`;
  snapshot `~/Library/Caches/Seek/`. The app's control socket `ctl.sock`, its log `seek.log`
  (§8.11), its search history `history.json` (§8.17) and its preferences `state.json` (§8.14) live
  beside the frecency file. The two shell files are JSON, written atomically with mode 0600, and
  loaded tolerantly like frecency (§7.2): absent is the default; unreadable or malformed is the
  default plus a problem listed in the menu, footer and `--ctl status`, and the file is left as it
  is until the next write replaces it. Tests always set `SEEK_HOME` to a temporary directory and never
  read or write the defaults.
* **Time.** Durations in budgets are wall-clock on the reference machine (§10).

---

## 4. Data model (`core/Sources/SeekAPI/SeekAPI.swift`, frozen)

The file is the definition; this section is its meaning.

* `ItemKind` — `app`, `directory`, `file`.
* `SearchQuery { text, limit, scope? }` — `limit` caps `hits`; default 50. `scope` is a directory to
  search inside (§5.9); absent searches everything, exactly as before the field existed
  (`testScopelessResponsesAreUnchanged`).
* `SearchHit { kind, path, title, titleMatches, score, bundleID?, tier?, modified? }` — `path` is unique within a
  response. `title` is what the row shows. `titleMatches` are UTF-16 code-unit offsets into `title`,
  ascending and unique, of the characters the query matched (empty when the match was only in the
  parent path); for a title that is not valid UTF-8 they count one unit per maximal invalid
  subsequence, as `String(decoding:)` does (`testTitleMatchesFollowStringDecodingForInvalidUTF8`).
  `score` is higher-is-better and comparable only within one response. `tier` (`HitTier`: `strict`,
  `typo`, `partial`) is the §5 tier that produced the hit — `typo` when a token matched only at edit
  distance 1 (§5.3), `partial` when tokens were dropped (§5.4, §5.10); empty-query and folder-listing rows are
  `strict`; absent means unknown (an older producer). `modified` is the index's stored modification
  time of a file or directory, to the second, read from the record (no `stat` per hit); absent for
  apps and from older producers.
* The three optional fields are additive (2026-12-13): JSON without them decodes with them `nil`, a
  value without them encodes exactly as before, and consumers that ignore unknown keys are unaffected
  (`SeekAPITests.testAdditiveFieldsAreAbsentInOldJSON`); a `SeekAPI` built before them decodes the
  new JSON, since synthesized `Codable` ignores unknown keys. Adding a `HitTier` case later is not
  additive: this version's decoder would reject the unknown value.
* `SearchResponse { query, hits, totalMatched, elapsedNanoseconds }` — `hits` are in display order.
  The UI never re-sorts, filters or re-scores them.
* `EngineStatus { state, fileCount, directoryCount, appCount, lastFullScan?, watching,
  unreadableRoots }` — `unreadableRoots` lists every directory the walk was denied; an index that
  could not read a place says so rather than appearing complete.
* `SearchEngine` — `search(_:) async -> SearchResponse?` returns `nil` when the task was cancelled;
  `recordActivation(_:query:)`; `status()`; `rebuildIndex()`. `search` is safe to call concurrently and
  never blocks on indexing.

---

## 5. Matching and ranking

Rules:

1. **Every token must match, in any order, anywhere in the folded path.** A candidate matches a token
   when the token's characters appear in order (a subsequence) in the candidate's name or parent.
   Requiring token order is excluded — `2018 tavrin` and `tavrin 2018` are the same question.
2. **A name match outranks a parent match, and a tight match outranks a scattered one.** Score rewards,
   in descending weight: the token equals a whole word of the name; starts at a word start;
   is contiguous; matches word-start initials (`vsc` → *Visual Studio Code*); is in the name at all.
   It penalises gaps, depth below the root, and hidden components. A scattered subsequence whose score
   falls under a floor is not a match — unbounded subsequence matching is excluded because on a
   million 80-byte paths nearly every short token "matches" nearly everything. The floor is
   structural: a non-contiguous match must be spelled by chunks that each begin at a word start; every
   chunk but the last is a whole word, three or more characters, or a single initial that follows only
   initials or whole words; a last chunk shorter than three that is not a whole word must follow an
   initial or a whole word (`vsc`, `vscode`, `reflib` match; `tarvin` → "Tartan-Diving", `corstan` →
   "Corstner_…_Algae-Networks" do not). A chunk that is a single initial is followed by the very
   next word: initials name consecutive words (`vsc` → *Visual Studio Code*, not *Visual Basic Studio
   Code*), so `corstan` cannot be picked letter by letter out of a sentence-long note name. A deeper
   entry loses to a shallower one with the same token matches even when its name is shorter (G12);
   an app's install depth does not count (`/System/Library/CoreServices/Finder.app` is not a worse
   Finder). A name longer than 80 bytes is prose — a note or log titled by a sentence — and loses one
   point per 4 bytes over (at most 30 points), so a short name matching the same word ranks above it.
3. **Typo tolerance is a fallback tier, never a competitor.** When a token of four or more characters
   has no strict match in any name, it may match a name word at Damerau–Levenshtein distance 1
   (one substitution, insertion, deletion or adjacent transposition). Every typo-tier hit ranks below
   every strict hit of the same query. Always-on edit distance is excluded — it floods short queries.
   When the strict pass finds no hit at all, every token of four or more characters may use the typo
   tier, so a misspelling is tried before any token is dropped (§5.4). Within the tier a transposition
   outranks an insertion or deletion, which outranks a substitution (`tarvin` → Tavrin before Garvin).
   Between typo hits of equal text score — one author's papers under a one-token misspelling, where
   the query carries no information to choose — the order is the user's: the frecency bonus (§5.6) is
   part of the rank in this tier as in every other, then a learned candidate (§5.6, reached through the
   correction) is first, then §5.7. Depth is already in the text score (§5.2), so "fewer path
   components" is not a separate tie-break (2026-12-14).
4. **Tokens that match nothing are dropped before the query fails.** If the full token set yields no
   hits, the query is retried without the tokens that have no match anywhere (`halberg et al 2026` →
   `halberg 2026`); those hits rank as a lower tier. An entry that misses only tokens of one or two
   characters joins this tier even when the full query has hits (§5.10). Returning nothing while a subset of the words names
   exactly one file is the failure this product exists to remove. "Match nothing" is judged per
   entry, not per corpus: the tier holds entries that match some but not all tokens, ranked first by
   how many query characters their matched tokens hold, then by text score — so `et` and `al`, which
   match some word start somewhere in a million entries, still drop out of `halberg et al 2026` because
   `halberg` + `2026` explain more of the query than `et` + `al` + `2026`.
5. **Kinds share one list; text relevance decides, then kind breaks near-ties: app, directory, file.**
   Separate modes or prefixes for files are excluded: one box, one list. The kind bonus is 30 points
   for an app, 6 for a directory, 0 for a file (a token scores 36–115) — so an app matched at a word
   start outranks a file whose name starts with the query word (`set` → *System Settings* over
   `set up easy ssh.md`), and loses to any file whose match is better by more than 30 points. Apps are
   one more segment of the searched generation, one entry per distinct name (§7.1), so §5.3/§5.4 tier
   decisions are taken over files and apps together; a path appears once per response, and an `.app`
   the walk also indexed appears as kind `app`.
6. **Frecency adjusts, text decides.** An item the user opened through Seek gains a bonus that decays
   with age (§7); it reorders hits of comparable text score and never lifts a non-match into the list.
   A query the user previously resolved to an item (`sa` → Safari) ranks that item first for that
   exact query prefix. Precisely:
   * *Weight* `w = count × 0.5^(age / 14 days)` (a future `lastUsed` counts as age 0). *Bonus*
     `min(40, 15 × log2(1 + w))` points, added to a hit's text score inside its tier — the typo and
     dropped tiers included: 15 for one fresh activation, ≈ 8.8 after one half-life, the 40-point
     ceiling at about six fresh ones. The bonus never moves a hit across a tier (§5.3, §5.4) and is
     applied only to hits; only the learned candidate (below) crosses tiers.
   * *Scored directly.* The frecent paths (at most 2,000; the least weighty is evicted) are one more
     segment of every search, scored in full and not cut by the limit, so a file opened once is found
     even when it is outside the textual top-N of a million entries (`testFrecentFileFoundOutsideTheTextualTopN`).
     A frecent path deleted since is not shown.
   * *Query-prefix learning.* Each activation records its query normalised (folded tokens joined by
     one space). For a query `q`, the *learned candidate* is the item with a recorded query of which
     normalised `q` is a prefix that maximises `Σ count(recorded query) × 0.5^(age / 14 days)`; ties go
     to the later `lastUsed`, then the smaller path. If it matches the query in any tier it is rank 1,
     whatever tier it matched in (it keeps that tier's `SearchHit.tier`); it is scored on its own
     when the passes did not reach its tier — a dropped-token match (§5.4) beside strict hits — so a
     file the user opened under a query can always be surfaced by that query again
     (`testLearnedCandidateInTheDroppedTierRanksFirst`; changed 2026-12-14 from "top of its own tier",
     under which a dropped-tier file could never be learned). A learned candidate that matches no token
     is not shown. So after `sa` → Safari, both `sa` and `s` rank Safari first, until another item
     becomes the best learned candidate for `s` (`testLearnedQueryPrefixRanksFirst`). `saf` is not a
     prefix of `sa` and is ranked by text + bonus.
   * *Through a correction.* When the typed query has no learned candidate and the response has typo
     hits, a typo hit is the learned candidate when it is the learned candidate of the query as that
     hit corrected it — each typo token replaced by the folded name word, or word prefix, it matched
     (`Corpus.correctedQuery`). So a paper opened under `tavrin` is rank 1 for `tarvin`, above a more
     often opened paper by the same author (relevance case `K-3`).
   * *Empty query.* The most frecent items that still exist, apps first, each group by descending
     weight; nothing when there is no history.
7. **Modification time breaks remaining ties** — newer first, then shorter path, then byte order — so
   the order is total and reproducible (guarantee: same index + same query → same hits).
8. **Every query length meets §10's budget.** One- and two-character queries match at word starts of
   names only; the full path is not scanned for them. The same holds for a one- or two-character token
   inside a longer query.
9. **A scope narrows the candidates; it changes nothing else.** With `SearchQuery.scope` set, only
   entries strictly below that directory are candidates — the directory itself is not a hit, and an app
   of the catalog is one only when its bundle path is below it. Every rule above applies inside the
   scope unchanged: tiers, typo, dropped tokens, frecency, learning, the total order.
   * *Resolution.* The scope is resolved once per query to the spelling the index stores: `~` and
     `~/…` expand to the home directory, then the kernel's path for the directory is taken
     (`F_GETPATH`, as for the roots, §6.1), which resolves a trailing slash, `..`, symbolic links,
     letter case and Unicode normalisation. A scope that is not an existing directory (missing, a
     file, relative) answers zero hits and `totalMatched` 0, never an error.
   * *Mechanism.* The test is per distinct parent record (§6.3), decided once per query: a parent
     qualifies when its folded path is the scope's fold or below it, confirmed by the path bytes of
     one of its entries (folding merges `cafe` and `café`; the bytes do not —
     `testFoldedTwinFoldersAreToldApart`). Each entry then costs one table lookup. A per-entry path
     comparison is excluded — it would put a string compare on a million entries into every keystroke.
   * *Empty text lists the folder.* Its direct children only, directories first; within directories
     and within files, visible entries before hidden ones (a name starting with `.`), then by
     frecency weight (§5.6), then newest modification time, then folded name, then path bytes; cut
     to `limit`; `totalMatched` is the number of direct children (`testEmptyTextListsTheFolder`,
     `testHiddenEntriesListAfterVisibleOnes`).
   * *A folder whose contents the walk skips* (§6.1: an excluded name, path or suffix, a package
     bundle, a `CACHEDIR.TAG` directory — at the scope or above it, below a root) cannot be answered
     from the index. Its direct children are read from disk at query time (names, kinds and mtimes
     from `lstat`, as the walk records them) and treated as a one-level index: empty text lists them
     in the order above, typed text is matched against them by §5, and nothing deeper is searched
     (`testExcludedFolderIsListedFromDisk`). So Tab into `node_modules` or `.git` never dead-ends.
     Answering zero hits there was rejected: the user can see the folder in the list and Tab into it.
     A scope outside every root is not read from disk: it answers from the index (entries of a root
     below it, apps below it) or with zero hits.
   * The responses carry no marker telling a disk-listed folder from an indexed one: the rows mean the
     same thing either way.
10. **A token of one or two characters is weak evidence: missing it never hides an otherwise
    complete match** (2026-12-14). An entry that matches every token of three or more characters (and
    the query has one) but misses a token of one or two characters is a dropped-tier hit (`partial`,
    §5.4) even when the strict or typo pass found hits; it ranks after them, and first within the
    dropped tier, where among such entries the short tokens count for nothing (`al` opening "Albedo"
    is no evidence for `et al`). Matched, a short token scores as before, so `v2 report` puts the
    files with `v2` first, then the reports without it. A query of short tokens only, and a sole
    short token, are unchanged (§5.8). Length decides, not a word list: a stop-word list is per
    language and wrong for `go`, `ui`, `v2`. Mechanism: the strict pass tests the longer tokens first,
    so "only short tokens missed" costs no second scan (`testMissingOnlyShortTokensIsAPartialHitAfterTheFullMatches`,
    `testShortTokensCountForNothingAmongPartialHits`; cases `K-1`, `SH-*`). Excluded: letting a missed
    short token cost nothing in the strict tier — a sentence-long note that holds `et al` literally
    then still wins on the matched words' scores, and a scale-down of short tokens that would let the
    paper win (measured to rank 3 at best on the private twin) loses `go notes` (SH-5).
11. **Specificity: among names matching two or more tokens, the name that is mostly the query
    ranks higher** (2026-12-14). When two or more tokens match in the name, the score gains
    `40 × matched tokens ÷ name words` points (at most 40), where name words are the §3 word starts
    that are not separators, without a file's extension (the bytes after its last dot, 1–8 of them).
    So `<author> <year>` finds `<Author>_<year>_<two words>.pdf` (half its name) above a shallower
    folder or a note whose 10–15-word name also holds both words (case `SP-1`). With one token the term
    is off: a single word's share of a name measures mostly the name's length, and §5.2 (G12) rules
    that a short deeper name containing the word loses to the shallower paper
    (`testSpecificityRewardsANameThatIsMostlyTheQuery`). The 0–6-point character coverage of §5.2
    stays as it was.

---

## 6. Index

Rules:

1. **Scope is stated, complete inside itself, and visible.** Default roots: the home directory.
   Never descended: `~/Library` except `~/Library/Mobile Documents/com~apple~CloudDocs` and
   `~/Library/CloudStorage/*`; `.Trash`; directories named `node_modules`, `.git`, `.build`, `.venv`,
   `venv`, `__pycache__`, `.cache`, `DerivedData`, `site-packages`, `.tox`, `Pods`, `.npm`, `.rustup`;
   `.cargo/registry`; a `target` directory containing `CACHEDIR.TAG`; and any directory that is a
   package bundle (`.app`, `.photoslibrary`, `.framework`, `.bundle`, `.xcarchive`, …), which is
   indexed as one leaf. An excluded directory is itself indexed as an entry; only its contents are
   skipped. Roots and exclusions are config (§7); `seek-cli doctor` prints the effective scope
   (`Scope.describe()`). A silent heuristic scope is excluded — "not found" must be explainable from a
   printed rule. Mechanism: iCloud Drive and `~/Library/CloudStorage` are roots of their own (inside
   the excluded `~/Library`, so walked once), and every root is itself an entry; a package bundle is
   recognised by a fixed, printed extension list (`Scope.defaultBundleExtensions`), not by a
   LaunchServices lookup whose answer depends on which apps are installed. Pinned by `testWalkScope`.
   A root of `/` is supported: its children are `/name`, it governs every absolute path, its name
   rules start at the first component, a `MustScanSubDirs` on `/` rescans, and `/` is itself an entry
   named `/`; "is at or below" is one byte-wise function, `Scope.covers`
   (`testSlashRootJoinsAndGovernsWithoutDoubleSlash`, `testMustScanOnSlashRescans`).
2. **The walk reads names and attributes, never contents.** `getattrlistbulk`/`readdir` only, so a
   cloud placeholder is never downloaded and a million files cost seconds, not minutes. A bulk entry that
   carries `ATTR_CMN_ERROR` or lacks its object type is re-read with `fstatat` (one syscall, on that
   entry only), so a directory is never indexed as a file and left undescended; an entry that cannot
   be read at all reports its directory (§6.7) (`testEntryWithoutTypeIsTypedByLstat`).
3. **Storage is flat.** Paths live in contiguous byte buffers with fixed-width per-entry records; no
   per-entry heap object, `String` or `URL`. A million `String`s is the allocation and pointer-chasing
   cost the query budget cannot afford.
4. **A search scans an immutable generation.** Updates build the next generation and swap it in
   atomically; a reader never takes a lock a writer holds while it works, and a search never waits for
   a scan. Mechanism: every mutation runs on one serial writer queue; the only lock a reader takes
   guards the generation *reference* (a pointer copy, nothing else runs under it). A generation is a
   list of segments searched as one corpus — normally the last full walk's corpus with dead entries
   excluded, plus a small delta corpus — and every per-corpus decision of §5 (the §5.3 typo trigger,
   the §5.4 dropped tier, the §5.7 merge order) is taken over all segments together, so the answer
   equals that of one corpus holding the same entries (`testSegmentsSearchAsOneCorpus`,
   `testIncrementalEqualsFreshWalk`).
5. **The snapshot is a cache, and a bad one is discarded, never trusted and never fatal.** It carries a
   magic, a format version and a checksum; a missing, truncated, corrupt or version-mismatched file
   yields an empty index and a background rebuild. Writes are temp-file-plus-rename.
   Mechanism: the header's section sizes must add up to the file size exactly; a 64-bit checksum
   covers every byte; every record's offsets and lengths are checked against the buffer they index
   before the matcher's unsafe code sees them, so a file with a valid checksum and a bad offset is
   still refused (`testSnapshotCorruption`, `testValidChecksumButOutOfBoundsRecordIsRefused`). It is
   written after a full walk, at `stop`, and at most every 30 minutes while changes are unsaved — the
   persisted event id lets a restart replay anything newer, so a fresher file buys only disk writes.
6. **FSEvents keeps it live, and resumes across restarts.** The stream uses file-level events and the
   persisted last event id; on `MustScanSubDirs`, a dropped history, a volume UUID change or a
   snapshot older than 24 h the affected subtree (or everything) is rescanned. Polling is excluded.
   Event flags are hints, never truth (FSEvents coalesces them): each event path is re-read from the
   filesystem — gone means the path and its subtree are removed; a directory that was created,
   renamed or is not yet indexed is re-walked; anything else updates its own entry; the parent
   directory's mtime is refreshed. A path that still resolves under another spelling (a case-only
   rename on a case-insensitive volume, of the entry or of an ancestor) is replaced by the spelling
   the kernel stores. Spellings are compared, and the delta is keyed, by path bytes, never by `String`
   equality, which treats NFC and NFD spellings as one: a normalisation-only rename is a rename
   (`testNormalizationOnlyRenameLeavesNoPhantom`; the property test generates such renames of files
   and of ancestor directories). A batch is applied in path-byte order, and a path below a directory already
   re-walked in the same batch is skipped (the walk read the tree after every event in the batch
   happened), so a batch costs time linear in its size: 4,000 new directories with 16,000 files are
   searchable in 0.45 s, release `[M2Max]` (`testBatchOfCreatedDirectoriesIsLinear`, §10 #5). Events under an excluded directory are dropped after string checks only.
7. **Denied is reported.** A directory the process may not read (TCC or POSIX) is recorded in
   `EngineStatus.unreadableRoots`; the walk continues. A configured root that exists but cannot be opened stays in the
   scope under its configured spelling, so it is an entry and is reported; only a root that does not
   exist (`ENOENT`/`ENOTDIR`) is dropped (`testDeniedRootIsReportedAndIndexedOnceReadable`). Dropping
   a denied root is excluded: before Full Disk Access the default iCloud and CloudStorage roots would
   vanish from the scope with nothing in the menu to say why. Every failure to open or list a directory is
   reported except `ENOENT`, `ENOTDIR` and `ELOOP` (it went away or became a link since it was listed);
   `EMFILE`, `EIO`, `ETIMEDOUT` and the rest lose content, so they are reported like a denial
   (`testOpenFailureOtherThanDenialIsReported`). Path length is not a failure: a path of `MAXPATHLEN`
   (1,024) bytes or more is opened in whole-component pieces with `openat` and examined with the `*at`
   calls, by the walk and by the event handler alike, and only `ENOENT`/`ENOTDIR` on an event path
   means "gone" (`testPathsPastMaxPathLenAreIndexedAndKeptByEvents`).
8. **First run is usable immediately.** Apps are available before the file walk finishes; searches
   during a scan run over what has been indexed so far and `state` is `scanning`. Mechanism:
   `Engine.start()` starts the store (snapshot load or walk on its own queue), enumerates the apps
   synchronously and returns, so the first search after `start()` answers apps whatever the store's
   state (`testAppsAnswerBeforeTheWalk`, `testStartReturnsWithAppsLoaded`).
9. **Symbolic links are entries and are never followed.** A link is indexed as a file entry (whatever
   it points at) by `lstat`/`getattrlistbulk` semantics; the walk does not descend through it.
   Following links is excluded: a link to `..` is a cycle, and a link into another part of a root
   indexes the same files twice under two paths. Pinned by `testWalkScope`.
10. **The walk never crosses onto another device unless that device's directory is itself a root.**
   A mount point inside a root is an entry; its contents are skipped (the same rule as an excluded
   directory). Crossing is excluded because §1 puts external and network volumes out of scope by
   default and a configured root is how one is brought in. On the reference machine iCloud Drive and
   `~/Library/CloudStorage/OneDrive-…` (File Provider) are on the home directory's own APFS device
   (`stat -f %d` printed 16777234 for all three, 2026-12-13 `[M2Max]`), so the rule does not cut them.

---

## 7. App catalog, frecency, config

1. **Apps are found by enumeration, not by Spotlight.** `/Applications`, `~/Applications`,
   `/System/Applications`, `/System/Applications/Utilities`, `/System/Library/CoreServices/Applications`
   and `/System/Library/CoreServices/Finder.app`, descending two levels into non-bundle subdirectories.
   An app is matched on its localised display name, its bundle name and its file name.
   The catalog is rescanned when FSEvents reports a change under those directories.
   Mechanism: a directory listing (links to an app count; nothing inside a bundle is listed); per
   bundle, the names are the one Finder shows (`FileManager.displayName`, `.app` removed — the row's
   title), `CFBundleDisplayName` and `CFBundleName` from `InfoPlist.strings` or `InfoPlist.loctable`
   for the user's preferred language, the same keys from `Info.plist`, and the file name; distinct
   names after folding each become one entry with the bundle path. Plists are parsed directly, not
   through `Bundle(path:)`, which caches a bundle per path for the life of the process and would answer
   a rescan with the version first seen. A bundle with no or a broken `Info.plist` is still listed,
   under its file name. FSEvents bursts are coalesced into one rescan 0.5 s after the first event.
   Pinned by `testCatalogEnumeratesFakeBundles` and `testCatalogRescansOnFSEvents`.
2. **Frecency is one JSON file of `path → {count, lastUsed, queries}`**, written atomically, loaded
   tolerantly (an unreadable file is treated as empty and reported by `doctor`). The bonus is a
   function of count and age with a half-life of 14 days. Entries for paths that no longer exist are
   dropped at load. `lastUsed` is seconds since 1970; `queries` maps a normalised query to the times
   the path was chosen for it (at most 32 per path). The file is written by `recordActivation` before
   it returns (§8.6); an unreadable or malformed file is left as it is and overwritten only by the next
   activation. Arithmetic in §5.6; pinned by `testFrecencyTolerance`.
3. **Config is one JSON file; absent keys take defaults; an unknown key is ignored and a malformed
   file is reported and replaced by defaults in memory, never rewritten.** Keys: `hotkey`
   (default `option+space`), `roots`, `exclude`, `maxResults`, `font`, `terminal`, `editor`.
   `roots` (non-empty array of paths, `~` expanded) replaces §6.1's default roots; §6.1's exclusions
   still apply. `exclude` adds to them: an absolute or `~` path excludes that directory's contents, a
   bare name any directory of that name, a relative path with a `/` any directory ending in it.
   `maxResults` (1–1000, default 50) is the `SearchQuery.limit` the panel asks for; `font` (a family
   name, default the system font); `terminal` and `editor` (argv templates, §8.18: a non-empty array
   of strings whose first element is a non-empty program name holding no placeholder, with `{dir}` or
   `{file}` somewhere; `null` or absent is the shell's default; anything else is the default plus a
   problem — pinned by `testLaunchTemplates`). A `theme` key (withdrawn 2026-12-14, §8.21) is an
   unknown key like any other: ignored, no problem (`testThemeIsAnUnknownKey`). A key of the wrong type takes its default and is named in the
   problem; a file that is not a JSON object yields all defaults and a problem. The file is never
   rewritten; the one write Seek makes is creating it, with every key at its default, when the user
   clicks Open Config (§8.8) and no file exists. The problem is
   `Config.problem`, printed by `doctor` and read by the app. A root that does not exist is dropped at
   start and picked up by `rebuildIndex()` once it exists (the engine re-resolves the roots and
   replaces the index when they changed). Pinned by `testConfigTolerance`. The replacement index is
   swapped in only when its first full walk is complete — searches answer from the old one until then
   (`testRebuildKeepsAnsweringFromTheOldIndexUntilTheNewWalkIsDone`) — and the old one is retired
   without blocking and never writes the snapshot again. A rebuild takes no lock that
   `recordActivation` takes, so Enter never waits for a walk (`testRecordActivationDoesNotWaitForARebuild`).

---

## 8. App — UX contract

1. **Every UI action is a call on `SearchEngine` or the `Opener` protocol; the view computes nothing.**
   Anything a key does is reachable from `--ctl` (§9), which is how it is tested.
2. **The panel.** Borderless, non-activating, floating, on the screen under the pointer, on every
   Space and over full-screen apps. It is horizontally centred on that screen's visible frame at
   whatever width it has — on summon and after every width change, which grows or shrinks it
   symmetrically about the centre with the top edge fixed (§8.13's motion rules apply) — and clamped
   inside the visible frame (`CentringTests`; the layout file reports the panel's screen frame and the
   visible frame it was laid out against). One text field; below it at most nine visible rows of a 50-hit
   list, and right of the list the preview pane (§8.14); a one-line footer showing index state when
   it is not `ready`. Created once at launch and
   shown or hidden — never rebuilt per summon.
3. **A row.** Icon, title with matched characters emphasised from `titleMatches`, the parent path
   abbreviated with `~`, and the kind. Icons load asynchronously and are cached; a row never waits
   for its icon.
4. **Keys.** `↓`/`⌃N`/`⌃J` and `↑`/`⌃P`/`⌃K` move the selection (`↑` at the first row of an empty
   field and `↓` in history mode recall searches instead, §8.17; the `⌃` chords only ever move the selection); `↩`
   opens; `⌘↩` reveals in Finder; `⌘C` copies the path; `Tab` scopes to a folder and `Shift-Tab` —
   or `Backspace` in an empty field — pops one level (§8.15); `⌘Y` turns the preview pane on or off
   (§8.14); `⌘K` opens and closes the action menu (§8.18), and while it is open the arrows, the `⌃`
   chords, `↩`, `Esc`, `⌘K` and `Backspace` drive the menu and typed text filters it; `⌘⌫` opens Move
   to Trash's confirmation for the selected row (§8.22; it no longer clears the field to its start,
   and does nothing inside the menu, with no row or with the panel hidden); `Esc` or loss
   of focus hides (not during a drag, §8.19). Hiding clears the query, the folder scope and history mode.
   The first row is selected after every result update. The table is `KeyMap`, one function shared
   by the panel's key handler and `--ctl key` (`KeyMapTests`).
5. **Typing is never blocked.** Each keystroke cancels the outstanding search and starts another on a
   background executor; a response for a superseded query is discarded (guarantee, §12).
6. **Activation is recorded before it is performed**, so frecency survives an opener that hangs.
7. **Single instance.** A second launch asks the first to toggle the panel and exits.
8. **Status item.** A menu-bar item with: index state and counts; what cannot be read
   (`unreadableRoots`) and every engine problem (`Engine.problems`: malformed config, unreadable
   frecency, refused snapshot), one disabled line each; Rebuild Index; Open Config (creates the file
   with the defaults when absent, §7.3, then opens it); Grant Full Disk Access… (opens System
   Settings ▸ Privacy & Security ▸ Full Disk Access, checked when granted); Launch at Login
   (`SMAppService.mainApp`, changed only by the user's click, never in quiet mode and never from
   `--ctl`); Quit. The menu is rebuilt each time it opens. Every action is reachable from `--ctl
   menu <title>` (§9) except Launch at Login and Quit. Pinned by
   `testMenuAndFooterNameUnreadableRootsAndProblems` and `testMenuActionsThroughTheNullOpener`.
   A `hotkey` the config spells so it cannot be parsed (⌥Space is then used), and a hotkey Carbon
   refuses to register, are problems like the engine's: listed in the menu, in `--ctl status`'s
   `problems` and in the footer, not only logged. The spelling is parsed in quiet mode too
   (`testUnparsableHotkeyIsReportedAsAProblem`, `testFailedHotkeyRegistrationIsAProblem`).
9. **Permissions are asked for once, explained, and never assumed.** With Full Disk Access absent the
   app still runs; the footer and `doctor` name what cannot be read. The bundle is signed with a
   stable identity when one is configured, because TCC keys a grant on the signature and an ad-hoc
   build loses it on every rebuild.
   Mechanism: Full Disk Access is detected by opening a TCC-protected file
   (`/Library/Application Support/com.apple.TCC/TCC.db`) read-only — Full Disk Access never raises a
   consent prompt, so the probe cannot put anything on screen. It is probed at launch and again at
   the start of every summon; when it flips from absent to present the app calls `rebuildIndex()`
   once, so the newly readable places are indexed without a restart. The footer and the status item
   name every unreadable root, `~`-abbreviated, and every engine problem. Pinned by
   `testFullDiskAccessGrantRebuildsOnce` and `testFooterNamesUnreadableRootsAndProblems`. An absent
   snapshot (first launch) is not a problem; a corrupt or mismatched one is
   (`testAbsentSnapshotIsNotAProblem`).
10. **Seek changes no system setting on its own.** It does not disable Spotlight's shortcut, quit
    another launcher, or register itself as a login item unless the user runs the command that does.
    Nor does it change a file on its own: Seek moves an item to the Trash only on an explicit,
    confirmed user action (§8.22; narrowed, not withdrawn, 2026-12-14).
11. **A log file for diagnosis, without content.** `seek.log` beside the frecency file (§3), mode
    0600, rotated to `seek.log.1` past 1 MB, so it never exceeds 2 MB. It records launch and
    version, the hotkey registration result (registered, or the OSStatus when the combination is
    taken), Full Disk Access state, index state changes with counts and time since launch, each
    summon's handler-to-front time (§10 #4), engine problems, quit, and errors. It never records
    query text or the paths of the user's files. The one place query text is stored is the search
    history file (§8.17), which the owner can clear from the menu; the frecency file keeps the
    normalised queries it learns from (§7.2). Pinned by `testLogIsSizeCapped` and
    `scripts/e2e-engine.sh` (greps the log for the queries and tree paths it used).
12. **Launch is not held by the index; quit writes the snapshot.** The socket, panel, hotkey and
    status item are ready before the engine starts; the engine (app catalog, snapshot load, walk,
    watchers) starts on a background queue, and searches answer from whatever is loaded (§6.8).
    Quit — the menu, SIGTERM or SIGINT — stops the engine on the same queue, which writes the
    snapshot when it changed, then removes the socket. A stale `ctl.sock` left by a crash is not a
    running instance: connecting to it fails, so the launch unlinks it and binds
    (`testStaleSocketDoesNotBlockLaunch`, `testEngineStartsAfterLaunchAndStopsOnQuit`).
13. **Moving through the list is smooth and never slower.** The selected index changes at once; only
    its presentation animates. One layer-backed highlight view behind the rows slides to the selected
    row's frame (0.12 s, ease-out); rows draw no selection of their own, and only the old and new
    selected rows are reconfigured for their text colour — the list is rebuilt (`reloadData`) only
    when the hits change. A selection outside the visible rows scrolls the clip view to it with the
    same animation; wheel and trackpad scrolling stay native and never snap back to the selection.
    A move arriving within 0.12 s of the previous one (key repeat) snaps both the highlight and the
    scroll, cancelling any running animation, so the presentation is never more than one step
    behind and animations never queue; `↩` acts on the selected index, not on where an animation is.
    When the result count changes on a shown panel its height animates (0.1 s) from the fixed top
    edge; new rows are laid out at once, and a summon is never animated. With Reduce Motion
    (`accessibilityDisplayShouldReduceMotion`) nothing animates; quiet mode and `--render` animate
    nothing, and the layout file reports the highlight's frame. Pinned by `MotionTests` and the
    highlight assertion in `testLayoutPanel`. Excluded: per-row selection backgrounds (they blink row
    to row) and `NSWindow.setFrame(_:display:animate:)` (it blocks the main thread for the resize).
14. **The preview pane shows the selected item before it is opened.** Right of the list, 300 pt wide;
    the list column keeps its 760 pt. The panel's width is a function of the `⌘Y` toggle alone: with
    the pane on it is 1,060 pt whenever it is shown — the field spans the full width, and the pane's
    area is simply empty when no row is selected — and with it off exactly 760 pt, as before the pane
    existed; so typing never moves the panel sideways, only `⌘Y` does, and it re-centres (§8.2). When
    the 1,060 pt size does not fit the screen's visible frame the panel falls back to 760 pt without
    the pane (the `preview` preference is unchanged). The pane is drawn only when a row is selected;
    while it is drawn the list area is nine rows tall whatever the result count, so the pane has room
    and the panel does not change height as results change. Its width change follows §8.13 (animated
    0.1 s on a shown panel about the fixed centre and top edge, never on summon, nothing under Reduce
    Motion). Content by kind — file: a thumbnail, then name, kind
    (the system's type description for the extension), size, modification date and the
    `~`-abbreviated folder; directory: its icon, item count and the first 12 children's names, from a
    scoped empty-text search through the engine (§5.9; the view computes nothing, §8.1); app: its large
    icon, version and bundle identifier. Thumbnails come from Quick Look (`QLThumbnailGenerator`,
    QuickLookThumbnailing, part of macOS) behind the `PreviewSource` protocol: generated off the main
    thread, cached (24 entries, least recently used, keyed by path and mtime), cancelled when the
    selection moves on, and requested only after the selection has rested 0.15 s, so holding `↓`
    queues no work. Metadata shows at once from the hit and one `lstat` (an app's Info.plist for its
    version); a slow or failed thumbnail leaves it visible and never delays typing or selection
    (§8.5). Seek never reads a file's contents for the pane, and a cloud placeholder (`SF_DATALESS`)
    gets no thumbnail, so previewing never downloads. `⌘Y` turns the pane on or off; the choice is
    `preview` in `state.json` (§3), default on. `--render` and the tests use `FixturePreviewSource` (a
    solid #339966 image of 120 × 160 pt, fixed facts) and never call Quick Look; the fixture engine's
    shell runs use it too, since its paths are fictional. Pinned by `PreviewTests`. Excluded: a
    full Quick Look panel (`QLPreviewPanel` takes key focus from the field) and reading the file to
    draw a preview ourselves.
15. **Tab scopes the search to a folder.** `Tab` on a directory row pushes it onto a scope stack;
    on a file row, the file's folder (unless it already is the scope); on an app row nothing happens.
    The text clears and the list shows the folder's contents (`SearchQuery.scope`, empty text, §5.9);
    typing then searches inside it. `Shift-Tab`, or `Backspace` in an empty field, pops one level;
    popping the last returns to the unscoped search with empty text; `Backspace` with text is the
    field's. Hiding clears the stack. A compact chip at the left of the field shows the innermost
    folder's name (at most 220 pt, truncated in the middle) with the `~`-abbreviated path as its
    tooltip, and the placeholder reads "Search in <name>". `↩`, `⌘↩` and `⌘C` act on the selected row
    as always. Pinned by `FolderScopeTests` and `scripts/e2e-engine.sh`. Excluded: a path typed into
    the field (`projects/docs`) as the way in — path-anchored tokens stay on the roadmap.
16. **An empty box shows the recents under a label.** With no text and no scope the engine answers
    the most frecent items (§5.6); the panel shows them with a "Recent" label above the list — a
    label view like the footer, not a row, so the rows remain exactly `SearchResponse.hits`. No
    history, no list. Each summon of an empty box asks again (frecency changes after an activation).
    Pinned by `testRecentLabelOnAnEmptyBoxOnly`.
17. **↑ and ↓ recall previous searches.** The history is the field's text at the moment a hit was
    opened, revealed or copied with non-empty text; most recent first, a repeat moves to the front, at
    most 200, in `history.json` (§3) — the only file that stores query text (§8.11). **Clear Search
    History** in the status menu empties it. `↑` with an empty field and the first row selected (or
    no rows) enters history mode: the empty field is kept as the draft and the most recent entry is
    shown and searched. With text in the field `↑` never enters it — it moves the selection up, and
    at the first row does nothing. In history mode `↑` goes older (stopping at the oldest) and `↓` newer, and `↓` past the
    newest restores the draft and leaves. Any other action leaves history mode keeping the recalled
    text as ordinary text: typing or deleting edits it, `⌃J`/`⌃N`/`⌃K`/`⌃P` move the selection, `Tab`
    scopes, `↩`/`⌘↩`/`⌘C` act on the selected row. `⌃P`/`⌃K` at the first row do not enter it.
    Outside history mode `↓` moves the selection. The mode is a pure state machine
    (`HistoryRecall`: entries, draft, cursor), and a recalled text runs through the same search path
    as typing (§8.5). Pinned by `HistoryTests` and `scripts/e2e-engine.sh` (activate, restart, `↑`).
18. **⌘K opens an action menu for the selected row, drawn in the panel and driven by the panel's
    keys.** A raised card (280 pt wide, right of the list column, under the field; the panel grows to
    hold it) lists the row's actions: a file — Open · Reveal in Finder · Open With ▸ · Open Folder in
    Terminal · Open in Editor · Copy Path · Copy Path with `~` · Copy Name · Search in Folder; a
    directory — Open in Finder · Open in Terminal · Search Inside · Copy Path · Copy Path with `~` ·
    Copy Name; an app — Open · Reveal in Finder · Copy Bundle Identifier (when it has one) · Copy
    Path. Every one is a variant of open, reveal or copy (§1 stands), and a file or folder adds Move
    to Trash last where §8.22 offers it. `↓`/`↑`/`⌃J`/`⌃K`/`⌃N`/`⌃P`
    move, `↩` runs, typed text filters by case-insensitive substring (`Backspace` edits the filter),
    `⌘K` closes the menu and `Esc` closes it (from Open With ▸ it first backs out one level); the
    panel stays either way, and other keys are swallowed while the menu is open. Open With ▸ is a
    second level listing the applications LaunchServices offers for the file, the default first
    (`AppChooser`). Running an action records the activation exactly as `↩` does — frecency on the
    engine, then the text in the history (§8.6, §8.17), through one `SearchController.record` — and
    then performs it through `Opener` and hides the panel, except a copy (the panel stays). Search in
    Folder / Search Inside are `Tab` (§8.15): nothing is recorded and the panel stays. The menu's
    state (`ActionMenu`: levels, filter, selection) and every action live in the AppKit-free
    `SearchController`; the view draws it (§8.1). *Terminal and editor.* Config `terminal` and
    `editor` (§7.3) are argv templates; `{dir}` (a directory itself, a file's folder) and `{file}`
    (the item's path) are substituted inside each element in one left-to-right pass, so a path that
    contains `{dir}` is never substituted again, and the result is run as an argv (`Process`, the
    program absolute or found on `PATH` plus `/opt/homebrew/bin` and `/usr/local/bin`) — never a shell
    string, never `sh -c`, so a path with spaces, quotes or `$()` arrives as one argument
    (`testLaunchPassesHostilePathsAsOneArgument` runs `/usr/bin/touch` on such names). Defaults: when
    `/Applications/Ghostty.app` exists, terminal `["/usr/bin/open", "-na", "/Applications/Ghostty.app",
    "--args", "--working-directory={dir}"]` and editor the same plus `["-e", "nvim", "{file}"]`
    (Ghostty's `--help`: its CLI cannot launch the emulator on macOS, `open -na … --args` is the
    supported way, and config keys are flags); otherwise `["/usr/bin/open", "-a", "Terminal",
    "{dir}"]` and `["/usr/bin/open", "{file}"]`. Under `SEEK_NULL_OPEN=1` the argv is recorded, never
    run. Excluded: a system `NSMenu` (it runs its own event loop, so neither the panel's keys nor
    `--ctl` could drive it); file mutations (§1). Pinned by `ActionMenuTests` and
    `scripts/e2e-engine.sh`.
19. **A row or the preview image drags out as a file.** Dragging a row (any row, not only the
    selected one) or the preview's image into another app carries the item's file URL — an app as its
    bundle — on the drag pasteboard; the drag image is the row's icon and name (the cell's
    `imageView`/`textField` dragging components). Losing key status during a drag does not hide the
    panel; the drag's end decides: a drop records the activation as `↩` does (frecency and history,
    §8.6) and hides, a cancel leaves the panel shown (taking key status back if the drag moved it) and
    records nothing. A click without movement keeps §8.4's behaviour (click selects, double-click
    opens). The seams are `PanelController.pasteboardWriter(for:)`, `dragBegan(_:)` and
    `dragEnded(dropped:)`, which `NSTableView`'s drag data source and the preview's `DragImageView`
    both call, so tests drive them without a drag session. Pinned by `DragTests`; the real gesture is
    on the owner's checklist.
20. **Rows carry three adornments the view does not compute.** *Running dot*: a 6 pt dot left of an
    app row's icon when the app is running, answered by bundle identifier from a `RunningApps`
    provider (the app's re-reads `NSWorkspace.runningApplications` on each launch/terminate
    notification and redraws only the visible rows; tests and `--render` use a fixed set). *Date*:
    `SearchHit.modified` at the right edge of a file or directory row, under the kind, as `RowDate`
    text — `now` under a minute (and for a future time), `Nm`, `Nh`, `Nd` under 30 days, then
    month and year in the user's locale (`Nov 2026`); absent for apps and for a nil `modified`; one
    formatter with an injected clock (`testRowDateFormatter`). *Tier mark*: on the icon's top-right
    corner, a dot for `.typo` (a spelling was corrected) and a short bar for `.partial` (words were
    dropped); nothing for `.strict` or nil. Dot and mark sit left of the title's x, so the title's
    frame and its middle truncation are exactly those of an unmarked row
    (`testDatesRunningDotAndTierMarksFromTheLayout`, `testLongTitleWithAMarkStillTruncatesInItsColumn`).
    On the selected row the marks take the accent foreground colour.
21. **The palette is one typed token table, with one value per token.** `Palette` (`Palette.swift`)
    maps the tokens text, secondaryText, placeholder (text role), surface, raisedSurface, accent,
    selection (surface role), accentForeground (text drawn on accent/selection), separator, running
    and tierMark (non-text) to the system's dynamic colours over the popover material, so the panel
    follows the system's light or dark appearance (the `surface` token is the colour the material is
    measured against, not drawn). There is no theme option: the `theme` config key and the
    `tokyo-night` palette were withdrawn 2026-12-14 (the owner tried it and did not want it). Every
    view reads tokens; no other source file names a colour (`testNoViewHardCodesAColour` reads the
    sources; the preview fixture's image colour is the named exclusion). Contrast (`testContrast`,
    WCAG 2.x, translucent tokens composited first): every text token on every surface it is drawn on
    ≥ 4.5:1 and the dot and marks ≥ 3:1, in both system appearances, except the pairs the test names
    — Apple's own secondary/placeholder greys and white-on-accent. The config `font` applies to every text
    element (field, rows, chip, preview, menu, footer); with a monospaced family every text frame is at
    least the font's line height, rows stay 40 pt and the date column stays right-aligned
    (`testMonospacedFontLaysOutEverywhere`, Menlo). Pinned by `PaletteTests.swift`.
22. **Move to Trash, behind one confirmation, for files and folders only** (2026-12-14). The ⌘K
    menu of a file or folder row ends with Move to Trash; `↩` on it opens a second menu level (the
    Open With ▸ mechanism) titled `Move “<name>” to the Trash?` — `Move the folder “<name>” to the
    Trash?` for a folder — with Move to Trash selected and Cancel below. `↩` confirms; `Esc` and
    Cancel back out one level. `⌘⌫` on a selected row opens that same level directly. Nothing trashes
    in one keystroke, and a trash is never a permanent delete. *Not offered* (`TrashPolicy`): an app
    (or any `.app` bundle), the home folder, an index root, a volume root (`/`, `/Volumes/<name>`), the
    scope itself while its folder is listed (§8.15), and anything that no longer exists — `⌘⌫` or the
    confirmation on such a row drops it with a note; on a refused row `⌘⌫` puts the reason on the
    status line. *Mechanism*: `Opener.trash`, in the app `NSWorkspace.recycle` (the Finder's move,
    which keeps Put Back; `FileManager.trashItem` was the alternative). *Failure*: the reason shows on
    the status line (the footer, until the next search) and nothing else happens. *After a trash*:
    the panel stays open, the row leaves at once and the selection moves to the row that takes its
    place; the index catches up through its watcher, and until then (and until the engine's frecent
    items are rebuilt at the next activation) the shell keeps every path it trashed out of the answers
    while the path stays gone. Frecency drops the path at its next load (vanished paths,
    `testRoundTripDropsVanishedPaths`; recents `lstat` each path); the search history holds texts, not
    paths. No activation and no history entry is recorded. Under `SEEK_NULL_OPEN=1` the trash is
    recorded and nothing is touched. Excluded: one-keystroke trash, permanent delete, and trashing
    apps (an app's removal has its own uninstall story). Pinned by `TrashTests` and
    `scripts/e2e-engine.sh`; the one real `recycle` is on the owner's smoke checklist (docs/TESTING.md).
23. **One identity: the search field** (2026-12-14). Seek's mark is its own box — a pill holding a
    lens and a text caret — on a dark red tile. Its one source is `app/Resources/icon.svg`, on the
    macOS icon grid (1024 canvas, 824 tile, radius 185). The field is a 680 × 240 pill; the lens is
    a circle and a line and the caret a bar, so nothing in it is a font glyph: no typeface's licence
    applies and no font needs to be installed to render it. The scheme has four colours:

    | Name | Value | Job |
    |---|---|---|
    | Crimson | `#A31621` | the tile, top of its vertical gradient; the caret |
    | Oxblood | `#5C0A12` | the tile, bottom; the lens |
    | Paper | `#FFF7F2` | the field |
    | Shade | `#2A0408` at 35 % | the field's shadow, 12 below it |

    Contrast: Paper on the tile is 7.4:1 at the top and 13.2:1 at the bottom, and the caret on
    Paper is 7.4:1; the lens, the darker of the two, stays the heavier element. Derived,
    never edited by hand: `scripts/bundle.sh` builds `Contents/Resources/Seek.icns` through
    `scripts/icon.sh --icns` (`scripts/icon.swift` renders each size with AppKit, offscreen, and
    exits 1 unless a corner is transparent and the tile, the field, the lens and the caret hold
    these colours); `scripts/icon.sh` writes `website/public/mark.svg`, the same drawing cropped to
    the tile, and `--check` fails the guards job when it is stale. `README.md` shows the source
    itself. The scheme stops at the mark: the panel keeps the system palette (§8.21), the menu-bar
    item keeps the system's magnifying-glass symbol, which follows the menu bar's own appearance.
    The website wears the scheme: Crimson for links and the demo's selection (a lighter red of the
    same hue, `#FF8F97`, for links on the dark page), the tile's gradient as the desk the demo
    panel sits on, and neutrals warmed toward Paper; its body and secondary text still meet 4.5:1
    in both appearances, measured by its browser tests. The website's demo shows a file's preview
    with a stand-in thumbnail drawn from the name (the sample's files have no contents) once the
    selection rests 0.15 s, and lets a row or the preview drag out onto a drop target (§8.14,
    §8.19).

---

## 9. Automation and test surface

* `seek-cli query <text> [--limit N] [--scope <dir>] [--json] [--timing]` — one search through the
  `Engine` (files, apps, frecency) against the real or `SEEK_HOME` index; `--scope` sets
  `SearchQuery.scope` (§5.9; `""` as the text lists the folder); `--json` prints exactly the encoded
  `SearchResponse`; `--timing` prints process start to answer and memory (§10 #2, #7), to stderr
  under `--json`.
* `seek-cli index [--rebuild] [--root <dir>]… [--json]` — build, or refresh from FSEvents history,
  the snapshot; prints counts, unreadable directories, wall time and memory.
* `seek-cli bench [--entries N] [--real] [--delta N] [--engine] [--save-snapshot] [--json]` —
  synthetic-corpus and (with `--real`) real-index latency percentiles, optionally with an N-entry
  delta segment, or through the `Engine` with the corpus's apps and 2,000 frecent files (`--engine`);
  on the synthetic corpus also the same queries scoped to the home directory and to the paper
  library (rows `in ~`, `in lib`, §5.9); exits non-zero when a §10 bar is missed.
* `seek-cli eval [--cases <file>] [--real] [--redact | --show-paths] [--json]` — the relevance evaluation (§12). With no
  arguments, the built-in cases on the synthetic corpus, in a temporary state directory; `--cases`
  reads a cases file instead; `--real` runs a cases file (default `~/.config/seek/eval-cases.json`,
  private, never in the repository) against the real index built from the configured scope, skipping
  cases that need activations; it reads the scope only, but the index writes its snapshot under
  `SEEK_HOME`, so run it with `SEEK_HOME` pointed at a scratch directory (AGENTS.md). Prints the per-category table, top-1, top-3 and MRR, or the
  report as JSON; exit 0, 1 when a gate case fails, 2 when the cases file is missing or invalid.
  Under `--real` the report is redacted to case ids, categories (a category not in the built-in
  suite prints as `category-N`), ranks and counts — no query, path or title; `--show-paths` opts out
  and `--redact` applies it to any run (`testRedactKeepsQueriesPathsAndPrivateCategoriesOut`).
  `scripts/test.sh real` runs it in release with a scratch `SEEK_HOME` and is the last layer of
  `scripts/test.sh all`; without the file it prints `SKIP` with the reason.
* `seek-cli doctor` — effective scope, configured roots that are missing, unreadable roots, snapshot
  age and validity, config and frecency problems, app count, and whether an FSEvents stream starts on
  the roots and the snapshot's history is resumable. Reads only.
* `seek-cli sample [--entries N]` and `seek-cli query <text> --sample N` (2026-12-14, additive) —
  the website's demo index. `sample` prints `SyntheticTree.evaluationCorpus(entries: N, seed: 12)`
  (default N 3,000, plus the named entries of §12; every name invented) as JSON, one item per line;
  `query --sample N` answers over the same entries through the `Engine` exactly as the relevance
  runner does (apps as the app segment, fixed clock, temporary state; a scoped query through the
  file generation), reading and writing no snapshot, config, frecency or real app. Absent the
  flag, `query` is unchanged. Pinned by `SampleCommandTests`; the website's matcher is checked
  against `query --sample` answers (`website/`, §13).
* `seek-cli import vicinae [--file <metadata.json>] [--dry-run]` — seeds frecency (§7.2) from the
  previous launcher's usage file (default `~/.local/share/vicinae/metadata.json`): only its
  `applications:<bundle-id>` entries, mapped through the app catalog (§7.1) by bundle identifier,
  unknown ids counted and skipped. Merges — an existing count is never lowered, learned queries are
  kept — and refuses to write while a Seek instance answers on its control socket. The Vicinae file
  is only read. Pinned by `SeekCLITests.ImportTests`.
* `Seek --render <surface> --state <json> --out <png> [--layout <json>]` — builds the real view
  hierarchy offscreen against a fixture engine, writes the image and a layout file of frames, strings,
  colours, the selected row and the selection highlight's frame (§8.13), then exits. No window is ordered onto a screen.
  The state may set `preview` (§8.14), `scopes` (§8.15), `recent` (§8.16), `screen` (the visible
  frame the panel is centred on, §8.2), `menu` (open, `filter`, `selected`, `openWith`, §8.18; `trash`,
  Move to Trash's confirmation level, §8.22),
  `running` (bundle ids), `tiers` (title → tier) and `now` (the clock, default
  `FixtureEngine.referenceNow`, §8.20); the layout file reports `window` (the panel's screen frame) and
  `screen`, the menu (frame, header, filter, depth, items with frames and the selected one), per row
  the title/kind/date frames, `date`, `running` and `tierMark`, every resolved token (§8.21),
  every text element's frame, font family and line height (`texts`), the panel's width, `previewOn`, the pane (frame; thumbnail box, image size and whether it
  is a thumbnail; name, detail lines and children with their frames), the scope chip (text, path,
  tooltip, depth, frame), the "Recent" label and the field's placeholder.
* `Seek --ctl <command>` — a Unix socket to a running instance: `query`, `key`, `status`, `toggle`,
  `activate --dry-run`, `menu <title>` (a status-item action, §8.8). `toggle` reports `summonMs`,
  the handler-to-front time of a summon (§10 #4; in quiet mode up to, not including, `orderFront`);
  `status` reports the engine status, Full Disk Access, engine problems and the menu's titles.
  `key` names include `tab`, `shift-tab`, `backspace` (pops a scope in an empty field, otherwise
  deletes the last character as the field would), `cmd-y`, `cmd-k` (§8.18; with the menu open the
  movement keys, `return` and `escape` drive it) and `cmd-backspace` (§8.22); with the menu open
  `query <text>` sets its filter and `activate [--dry-run]` runs its selected action, replying with
  the action's title and its `argv` (terminal, editor), `text` (a copy), `app` (Open With) or `path`
  (on the trash confirmation's item: what is, or would be, moved to the Trash) — a dry run performs
  and records nothing; every panel reply carries `menu` while it is open; `query`, `key` and `activate` answer
  with the panel's state after the command (text, selection, hits); every reply, `status` included,
  carries the scope stack (`scopes`), `historyMode` and `preview` (on or off).
  The app runs on the real `Engine`; `SEEK_ENGINE=fixture` selects the fixture engine for shell-only
  end-to-end runs. With `SEEK_QUIET=1` the instance never orders a window front; with
  `SEEK_NULL_OPEN=1` activations are recorded to a file instead of performed, and so is a trash
  (`{"action":"trash","path":…}`; the item stays where it is, §8.22).

---

## 10. Performance budgets

Reference machine: `[M2Max]` = Apple M2 Max, 8P+4E, 32 GB, macOS 15.7. Reference corpus: 1,200,000
entries, mean path length 80 bytes (`fd` counted ~1.05 M entries under the home directory without the
§6.1 `target`, bundle and `.cargo/registry` rules; the default scope as §6.1 states it is 611 k entries
`[M2Max]`, 2026-12-13, `docs/BENCHMARKS.md`).

| # | Metric | Bar |
|---|---|---|
| 1 | Search latency, any query length 1–20, reference corpus | p50 ≤ 8 ms, p95 ≤ 25 ms |
| 2 | Launch to first answerable query, valid 1 M-entry snapshot | ≤ 300 ms |
| 3 | Full walk of the default scope on this machine | ≤ 10 s |
| 4 | Hotkey to panel visible | ≤ 50 ms |
| 5 | Filesystem change to searchable | ≤ 2 s |
| 6 | Idle CPU with the panel hidden | ≤ 0.5 % averaged over 60 s |
| 7 | Memory (physical footprint), 1 M entries, steady state | ≤ 250 MB |

§10 #7 is measured as `phys_footprint` (`task_info` `TASK_VM_INFO`; Activity Monitor's Memory column),
in the steady state: with the index loaded from the snapshot, and 30 s after an in-process full walk.
Resident size is reported beside it but is not the bar: it also counts pages malloc has freed and
marked reusable (reclaimed by the kernel on demand, never written to swap) and touched pages of the
shared system libraries, so after a walk it reads 406 MB against a 133 MB footprint for the same
611 k-entry index (`docs/BENCHMARKS.md`). A walk's transient peak (≈ 2× the corpus: the partial
generations and the merged copy coexist briefly) is reported, not barred. After a walk and after
every compaction the store returns freed pages to the OS (`malloc_zone_pressure_relief`).

---

## 11. Conventions

* Swift 5 language mode; no force-unwrap or `try!` outside tests; `unsafe` pointer code only inside
  the matcher and storage, each block with the invariant that makes it safe.
* Commit messages: Conventional Commits; the subject states the defect or the new truth; no AI
  co-author trailers.
* Every feature lands with tests per §12.
* No third-party dependencies (§14).

---

## 12. Verification

**Rule 0.** An expected value is derived from a fixture whose contents the test wrote, and read back
from the output. A latency claim is a printed percentile from `seek-cli bench`. A UI claim is a number
from the layout file or a pixel read from the rendered image — never "the screenshot looks right".

**Relevance evaluation** (`core/Sources/SeekCore/Relevance.swift`, cases in
`core/Sources/SeekCore/RelevanceCases.swift`; run by `RelevanceTests` and `seek-cli eval`). A
declarative, versioned cases file: each case has an id, a category, a query (or several), an
expectation and a severity. A `gate` case must hold; a `tracked` case is a known weakness — measured
and printed, never failing. The runner sends every query through the `Engine` (apps as the catalog
segment, a fixed clock, a temporary state directory), asks each twice, and prints a per-category table
with top-1, top-3 and mean reciprocal rank; any failing gate case fails the run. The corpus is
`SyntheticTree.evaluationCorpus` — ≥ 50,000 generated paths shaped like a researcher's home directory
plus the named entries the cases need, every name invented (docs/TESTING.md, "Test data"). The ids
G1–G15 and X1–X8 keep their meaning across vocabulary changes; the names below are the current
fixture's. `~` is the fixture's home.

| # | Query | Must hold |
|---|---|---|
| G1 | `tavrin 2018` | rank 1 is `…/Coral-Reefs/Tavrin_2018_Precise-Reef-Bleaching-Maps_Accepted-Manuscript.pdf` (strict), above its extracted figures, other years and a commentary naming the author |
| G2 | `2018 tavrin` | the same hits as G1 |
| G3 | `tarvin` | the G1 file is in the top 3 (typo tier, adjacent transposition) |
| G4 | `halberg et al 2026` | a `Halberg_2026_*.pdf` is in the top 3 (dropped tokens) |
| G5 | `dorrfeld` | a `Dörrfeld_*` file is in the top 3, for both precomposed and decomposed names and queries |
| G6 | `corstan` | a `Corsten_*` file is in the top 5 |
| G7 | `saf` | rank 1 is the app Safari |
| G8 | `vsc` | rank 1 is the app Visual Studio Code |
| G9 | `poly` | rank 1 is the app PolyGlyph |
| G10 | `fx-too` | a path whose name starts `FX-Toolbox` or `fx-toolbox` is rank 1 |
| G11 | `reference lib` | rank 1 is the directory `~/Research/reference_library` |
| G12 | `ruzanski` | rank 1 is `Ruzanski_2025_Low-Cost-3D-Printed-Autosampler.pdf`, above any deeper file that merely contains the word |
| G13 | `s` | completes within §10 #1 and rank 1 is an app |
| G14 | `zzzzqqqq` | zero hits |
| G15 | any query, run twice | identical hits (§5.7) |
| X1 | `quan 2024` | rank 1 is the paper, above its supplement and figure |
| X2 | `vs` … `visual stu` | Visual Studio Code is rank 1 at every keystroke; `code` keeps it in the top 10 |
| X3 | `autosamp ruzanski 2025` | rank 1 is the G12 paper (title, author and year tokens) |
| X4 | `tavrin` | every hit contains `tavrin`: a correct spelling never opens the typo tier |
| X5 | `fx`, `sa`, `s` | every hit matches at word starts of its name (§5.8) |
| X6 | `quillnotes` | the app first, then the directory, then the file of the same name (§5.5) |
| X7 | `salinity` | rank 1's name contains the word whole |
| X8 | `halberg 2026` | strict hits only, each containing both words: the dropped tier opens only when the full query finds nothing (or, §5.10, for an entry that misses only a one- or two-character token) |
| K-1 | `brask et al 2025` | `Brask_2025_Glacier-Melt-Feedback.pdf` is in the top 3, tier `partial`, beside the strict hits of a note holding all four words (§5.10; added 2026-12-14) |
| SP-1 | `velkner 2023` | rank 1 is `Velkner_2023_Shelf-Collapse.pdf`, above a shallower folder and notes whose long names hold both words (§5.11; added 2026-12-14) |
| SH-3 | `v2 report` | `field_report_v2.pdf` is in the top 2 and strict: a matched short token still counts (§5.10; added 2026-12-14) |
| K-3 | `tarvin`, after the G1 file was opened under `tavrin` and another Tavrin paper three times under other words | rank 1 is the G1 file (§5.6, learned through the correction; added 2026-12-14) |

Further gate cases cover each category the table does not: insertion and deletion typos, a word that
matches nothing, camel-case initials, an app over a file starting with its name, a directory by two
words, a long prose name against a short one (§5.2), the scope (§5.9: unchanged ranking, the tiers
inside it, nothing from outside), frecency (§5.6: a learned prefix, an opened file over its near-tie,
never a non-match) and a second no-match, short tokens (§5.10: the paper beside a note that holds
`et al`, and `v2`, `ui`, `go`, `sa` where the short token is the point), specificity (§5.11), and
learning through a typo's correction (§5.6). The one `tracked` case is the weakness left in
`docs/DECISIONS.md`: cold, a shallow folder named by the same two words as a third of its name beats
the paper whose name they are two fifths of (`K-2-cold`); one activation fixes it (`K-2`).
`seek-cli eval --real` runs a private cases file against the real index; it is never in the repository.

**Named tests that must exist:**

| Test | What it pins |
|---|---|
| `testImportWall` | §2: no file under `core/` imports AppKit, SwiftUI or Cocoa (reads source off disk) |
| `testSnapshotCorruption` | §6.5: truncation at 20 offsets and a flipped byte each load as empty, without a crash |
| `testWalkScope` | §6.1: each exclusion rule, on a temp tree; excluded directories appear as entries, their contents do not |
| `testWatcherReflectsChanges` | §6.6: create, rename, delete and directory delete on a temp tree become searchable/unsearchable within §10 #5 |
| `testUnreadableReported` | §6.7: a `chmod 000` directory appears in `unreadableRoots` and the walk completes |
| `testSupersededSearchDiscarded` | §8.5: a slow first search never overwrites a later one |
| `testFoldEquivalence` | §3: precomposed, decomposed and unaccented spellings fold to the same bytes |
| `testConfigTolerance` / `testFrecencyTolerance` | §7.2–7.3: malformed files yield defaults and a reported problem |
| `testLayoutPanel` | §8.2–8.3: row count, selected row, emphasised ranges equal to `titleMatches`, from the layout file |
| `testFooterNamesUnreadableRootsAndProblems` | §8.9: with a ready index the footer names each unreadable root and each engine problem, from the layout file |
| `testFullDiskAccessGrantRebuildsOnce` | §8.9: a grant seen at summon triggers exactly one `rebuildIndex()` |
| `testStaleSocketDoesNotBlockLaunch` | §8.12: a socket file with no listener is not a running instance; the new instance binds |
| `testAbsentSnapshotIsNotAProblem` | §8.9: a first launch reports no problem |
| `PropertyTests` | §3, §4, §5: seeded properties — token-order invariance, fold idempotence and equivalence, `titleMatches` ascending and in bounds, determinism across insertion order, scoped strict hits = unscoped ones below the folder, tiers never interleave in a generation's answer (strict, typo, partial), frecency never lifts a non-match (the one addition is the query's learned candidate, which matches some token, §5.6); the seed is printed and `SEEK_PROPERTY_SEED` re-runs one |
| `RobustnessTests` (core) / `StateFileRobustnessTests` (app) | §6.5, §7.2, §7.3, §8.14, §8.17: seeded truncated, flipped and spliced snapshots; hostile queries; mutated config, frecency, history and state files — no crash, bounded time, problems reported, files left as they were |
| `testIncrementalEqualsFreshWalk` | §6.4, §6.6: after random creates, deletes, renames, subtree moves, case-only renames and mtime changes (events simulated, coalesced, shuffled, duplicated) every query answers exactly as a fresh walk of the same tree |
| `testRealEventsEqualFreshWalk` | §6.6: the same property through the real FSEvents stream |
| `testSegmentsSearchAsOneCorpus` | §6.4: base + delta segments with dead entries answer like one corpus of the live entries, tiers included |
| `testResumeFromSnapshot` | §6.6: changes made while stopped appear after a restart from the snapshot, without a full walk |
| `testPartialGenerationsDuringFirstWalk` | §6.8: partial generations are published and searchable while the first walk runs |
| `testCatalogEnumeratesFakeBundles` | §7.1: localised (`.strings`, `.loctable`), nested, too-deep, in-bundle, no-plist and broken-plist bundles on a temp tree |
| `testCatalogRescansOnFSEvents` | §7.1: an app added or removed after start is reflected through FSEvents |
| `testAppsAnswerBeforeTheWalk` | §6.8: apps answer from an engine whose store has not walked |
| `testLearnedQueryPrefixRanksFirst` | §5.6: `sa` → Safari ranks Safari first for `sa` and `s`; the best learned candidate wins; survives restart |
| `testLearnedCandidateInTheDroppedTierRanksFirst` | §5.6: a file learned under a query it matches only with a dropped token, beside strict hits, is rank 1 and keeps tier `partial` |
| `testFrecentFileFoundOutsideTheTextualTopN` | §5.6: a file opened once, outside the textual top 50 of 5,000 hits, is rank 1 |
| `RelevanceTests` | §12: every gate case of the built-in suite through the `Engine`; the suite covers G1–G15, X1–X8 and every category; every named path exists in the corpus; the runner's failure kinds and the suite validator driven red |
| `testScopelessResponsesAreUnchanged` | §4, §12, §14: for 24 golden queries, the Engine's response without a scope (`tier`, `modified` stripped) is byte-identical to the last commit that changed ranking on purpose (first proved against `6bfc784`, before the fields existed; since 2026-12-14 regenerated with each ranking decision by `scripts/regen-scope-digests.sh <commit>`) |
| `testScopedSearchIsStrictlyBelowTheFolder` | §5.9: only entries below the scope, the folder itself excluded, apps by bundle path; trailing slash, letter case, `..` and `~` resolve to the same scope |
| `testScopeKeepsTheTiers` | §5.9, §5.3, §5.4: typo and dropped-token hits inside a scope, nothing from outside it |
| `testFoldedTwinFoldersAreToldApart` | §5.9: `Cafe` and `Café` fold alike and are separate scopes; a decomposed spelling resolves to the stored one |
| `testScopeThatIsNotAnIndexedFolderHasNoHits` | §5.9: a missing, file or relative scope answers zero hits |
| `testEmptyTextListsTheFolder` | §5.9: direct children, directories first, frecency, newest, name; `totalMatched` = children; `limit` cuts |
| `testHiddenEntriesListAfterVisibleOnes` | §5.9: in a folder listing, hidden directories follow visible directories and hidden files follow visible files, even when newer |
| `testExcludedFolderIsListedFromDisk` | §5.9: a `node_modules` scope lists its children from disk, matches typed text one level deep, and lists the next level on a further scope |
| `testTierThroughTheEngine` | §4: `tarvin` → G1 is `typo`, `tavrin 2018` is `strict`, `halberg et al 2026` is `partial` |
| `testModifiedIsTheStoredMtime` | §4: `modified` equals the record's mtime; apps carry none |
| `KeyMapTests` | §8.4: every binding of the table, the new ones (`Tab`, `Shift-Tab`, `Backspace`, `⌘Y`, `⌘K`) and the chords left to the field; `--ctl key` names go through the same function |
| `testFilePreviewLayoutAndThumbnailPixels` | §8.14: pane frame right of the 760 pt list, panel width with and without it, name/kind/size/date/folder lines, the thumbnail's size and its centre pixel equal to the fixture colour |
| `testDirectoryPreviewListsTheFolderThroughTheEngine` / `testAppPreview` | §8.14: item count and first children from a scoped search; version and bundle identifier |
| `testHoldingDownRequestsAtMostOneThumbnail` | §8.14: rapid moves request nothing while moving and one thumbnail when the selection rests |
| `testSlowThumbnailDelaysNeitherAMoveNorAQuery` | §8.14, §8.5: with a 1 s thumbnail pending, a move and a query complete at once and the late image never lands on another row |
| `testCloudPlaceholderGetsNoThumbnail` / `testToggleIsPersistedTolerantly` | §8.14: no thumbnail for a dataless file; ⌘Y persists in `state.json`, a malformed file means on plus a problem |
| `testQuickLookThumbnailsARealPNG` | §8.14: the real `QuickLookPreviewSource` on a generated PNG (skipped, with the reason, when Quick Look returns nothing) |
| `testTabStacksAndPopsWithShiftTabAndBackspace` | §8.15: push, deeper push, Shift-Tab and empty-field Backspace pops, Backspace with text left to the field |
| `testTabOnAFileScopesToItsFolderAndOnAnAppDoesNothing` / `testScopeChipLayout` | §8.15: file → its folder, app → nothing; chip text, tooltip, frame left of the field, placeholder |
| `CentringTests` | §8.2, §8.14: `window.midX == screen.midX` with the pane on, off, with zero rows, on an offset screen, after `⌘Y` both ways and while results change; a screen narrower than 1,060 pt gives 760 pt without the pane |
| `testRecentLabelOnAnEmptyBoxOnly` | §8.16: "Recent" above the recents, not a row; absent for typed text, a scope or no history |
| `ActionMenuTests` | §8.18: the list per kind; filter; default argv; substitution never rescans; `testLaunchPassesHostilePathsAsOneArgument`; the menu's keys through the panel; `testMenuReturnRecordsFrecencyAndHistoryLikePlainReturn`; every file action's recorded plan and whether it hides; Open With ▸ and Esc; Search in Folder as Tab; directory and app actions; `--ctl` cmd-k, filter, dry-run argv, activate |
| `TrashTests` | §8.22: Move to Trash last for files and folders, never apps; the confirmation level from `--render` (title, folder wording, Move to Trash selected over Cancel); `↩` confirms, `Esc` and Cancel back out; `⌘⌫` opens the same level and nothing else (empty, hidden, inside the menu); each refusal; a vanished row dropped with a note; the row leaves and the next takes the selection; a failure on the status line only; `--ctl` cmd-backspace, dry run, the recorded trash with the file left in place |
| `DragTests` | §8.19: the pasteboard's file URL (file, folder, app bundle) from a private pasteboard; focus loss during a drag does not hide; a drop records and hides; a cancel stays and records nothing; the table's data source and the preview image use the same seam |
| `AdornmentTests` | §8.20: `testRowDateFormatter` (injected clock and locale); dates, running dot and tier marks from the layout file; marks never move the title; the live provider redraws the dot |
| `PaletteTests.swift` | §8.21: roles; `testContrast`; `testNoViewHardCodesAColour` with its red self-test; pixels of the highlight, menu card, menu selection, running dot and typo mark in both appearances; a render state's `theme` ignored; the menu's layout; `testMonospacedFontLaysOutEverywhere` |
| `testLaunchTemplates` / `testThemeIsAnUnknownKey` | §7.3: `terminal`, `editor` taken when valid; shell strings, empty arrays, templates without a placeholder or with one as the program → default plus a problem; `theme`, whatever its value, ignored with no problem |
| `HistoryRecallTests` / `testUpAtTheFirstRowEntersAndWalksTheHistory` / `testUpWithTextInTheFieldNeverEntersHistory` / `testOtherActionsLeaveHistoryKeepingTheText` | §8.17: every transition of the state machine and its wiring to ↑ (an empty field only), ↓, the ⌃ chords, typing, Tab and ↩ |
| `testHistoryTolerance` / `testActivationWithTextIsRememberedAndPersisted` | §8.17, §3: order, cap, de-duplication, mode 0600, restart; malformed and unreadable files → empty plus a problem, left as they were |

---

## 13. CI

`.github/workflows/ci.yml` runs on pull requests and on pushes to `main`, on `macos-15` runners with
Xcode 26.3 selected (Swift 6.2; macOS 15), except `website`, which needs only Node and runs on Linux. Each job is one `scripts/ci-local.sh <job>` call, so every
job runs locally with the same command; each has a timeout stating why it is that long; a newer run
for the same branch or PR cancels the older one. No job reads a secret, signs, releases or pushes.

| Job | The sentence it proves |
|---|---|
| `guards` | The tree names no real account, address, signing team or (locally) denylisted term (`website/` sources included); every repository path cited in `AGENTS.md`, `README.md` and `docs/*.md` exists; `SeekAPI.swift` did not change without this file and `docs/DECISIONS.md`; `core/` imports no AppKit; the website's sample index and engine answers are current, and its mark is the one the icon source gives (§8.23). Each guard first proves it can fail (`--self-test`). |
| `core-fast` | The unit, property and relevance tests of the engine pass (`scripts/test.sh fast`). |
| `core-slow` | The engine's integration tests pass: real temp-tree walks, FSEvents, the snapshot round trip, index equivalence, the fuzzers, and the CLI as a process. |
| `app-offscreen` | The shell's tests pass against offscreen renders and the fixture engine, and the two hidden end-to-end scripts pass on a debug bundle. Skips, with the printed reason, only when the session has no window server. |
| `relevance` | Every gate case of the built-in relevance suite holds through a release `seek-cli eval`; the metrics table is uploaded as an artifact. |
| `bench` | Report only: `seek-cli bench` on a reduced 300,000-entry corpus ran and its table is uploaded. |
| `website` | On `ubuntu-latest` (Node, no Swift): the site installs from its lockfile; the key table, menus, config keys and speed figures it shows equal what `website/scripts/extract.mjs --check` reads from the Swift sources, this file's §10 and `docs/BENCHMARKS.md`; the demo matcher's unit tests pass, agreement with `seek-cli query --sample` among them; the build passes (it fails on a dead internal link or a page missing from the sidebar); the headless browser tests pass on the built site. That the sample index and engine answers are current is checked in `guards` (`website/scripts/export-sample.sh --check` needs Swift). Publishing is a separate workflow (`pages.yml`): a push to `main` that changes `website/` runs the same build and deploys it to GitHub Pages. |

**What CI can and cannot say.** It can say the code builds with the pinned toolchain, every test and
guard passes on a clean macOS image, and the relevance metrics of the synthetic corpus. It cannot say
that a §10 bar is met — hosted runners are shared virtual machines, so latency and memory are judged
only on the reference machine in a release build (docs/BENCHMARKS.md); that ranking is right on a
real index (`seek-cli eval --real` and `scripts/e2e-real.sh` run only on the owner's machine with
the private cases file); or anything about the live panel — focus, the hotkey, compositing, real
`open` — which the owner's manual checklist in `docs/TESTING.md` covers. The private-term denylist is
local, so in CI the privacy guard checks the generic patterns only.

---

## 14. Interface and dependency freeze

**Frozen. Changing any of these requires an edit to this file and a `docs/DECISIONS.md` entry in the
same commit:**

1. `core/Sources/SeekAPI/SeekAPI.swift` — §4.

Additive changes are the normal case and are still edits: a new optional field, a new protocol member
with a default implementation. **Absent must always reproduce the previous behaviour.**

**Dependency freeze.** There are no third-party dependencies. Adding one is a coordinated change with
a line in `docs/DECISIONS.md` and a row here. The website (`website/`, 2026-12-14) is a separate npm
package that nothing in `core/` or `app/` builds against or ships; its two development dependencies,
VitePress 1.6.4 and `@playwright/test` 1.66.0, are pinned exactly in `website/package.json` with a
committed lockfile and recorded in `docs/DECISIONS.md`; they are not rows here. The website is not
part of this contract: where a page and this file disagree, this file wins and the page is wrong.

| Dependency | Purpose |
|---|---|
| — | — |
