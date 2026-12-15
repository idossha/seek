# Decision log

**How to read this.** Append-only and chronological: entries are `YYYY-MM-DD — decision — why —
alternatives rejected`, newest at the bottom. It records *why*, not what is true now —
`docs/ARCHITECTURE.md` is the only statement of the latter, and where the two disagree the contract wins
and this file is the history of how it got there. A later entry may supersede an earlier one, and says
so when it does. Every deviation from the contract, and every new dependency, lands here in the same
commit as the change.

Measurement provenance: `[M2Max]` = Apple M2 Max (8P+4E), 32 GB, macOS 15.7.3, APFS internal SSD;
`[S62]` = Swift 6.2.4 / Xcode 26.3.

---

## 2026-12-13 — founding decisions

- 2026-12-13 — **Seek exists, and does three things: apps, files, directories** — the user's launcher
  (Vicinae 2026, bound to ⌘Space) "often does not find the things I want"; its usage history shows
  file search as the most used command, mostly for papers by author and year (in the synthetic
  vocabulary: `tavrin 2018`, `halberg et al 2026`), with retries after misses (a transposed author
  name; a misspelling, then the right spelling) — a
  general launcher with clipboard, calculator and extensions rejected: every feature beyond finding is
  surface that has to stay fast and correct.
- 2026-12-13 — **Swift and SwiftPM over a Rust core behind FFI** — one toolchain the maintainers already use;
  the matcher must be custom regardless because order-independent tokens, diacritic folding and a typo
  tier are requirements (§5) — Rust + nucleo (the fastest known subsequence matcher) rejected: it
  covers the cheap third of the matcher and costs a static library, a bridging header and a second
  build in every script.
- 2026-12-13 — **Two SwiftPM packages (`core/`, `app/`) over one package with two targets** —
  `swift test` compiles every target in its package, so one package makes core tests build the AppKit
  shell and lets the shell's breakage fail the core's tests — one package rejected for
  that coupling.
- 2026-12-13 — **Own index over Spotlight's** — completeness is the product; `mdfind -name <author>`
  printed nothing for a paper `fd` found in the paper library (observed on a private index;
  reproduction case: `G12`) `[M2Max]`, and a
  walk of the default scope with `fd` took 2.1 s for 939,240 files and 111,230 directories `[M2Max]`,
  so a full own walk is affordable — `NSMetadataQuery` rejected: opaque scope, opaque ranking, and the
  observed miss.
- 2026-12-13 — **AppKit panel over SwiftUI** — the panel must not activate the app, must paint on the
  frame the hotkey fires, and must update a 50-row list per keystroke — SwiftUI rejected: no
  non-activating panel without dropping to AppKit anyway, and diffing cost per keystroke.
- 2026-12-13 — **Carbon hotkey over an event tap** — `RegisterEventHotKey` needs no TCC grant —
  `CGEventTap` rejected: Input Monitoring just to open a window.
- 2026-12-13 — **Default hotkey ⌥Space, not ⌘Space** — ⌘Space is held by the running launcher and
  §8.10 forbids Seek from taking it by changing another program's settings; the user moves it in
  config when they retire the other launcher — claiming ⌘Space at install rejected: it would silently
  break the tool the user still relies on while Seek is unproven.
- 2026-12-13 — **No third-party dependencies** — nothing in scope needs one — SQLite (frecency),
  a hotkey package and a fuzzy-match package each rejected as code we would have to audit to replace
  under a hundred lines.
- 2026-12-13 — **Budgets set before measurement** — §10's bars are targets chosen from perception
  (25 ms p95 is under two 60 Hz frames) and from the `fd` walk figure above; the phase that first
  measures each owes `docs/BENCHMARKS.md` the real number and may tighten, not loosen, a bar without a
  new entry here.

## 2026-12-13 — M1 matcher

- 2026-12-13 — **Dropped-token tier judged per entry, ranked by query characters explained (§5.4,
  amended)** — the literal rule ("retry without the tokens that have no match anywhere") never drops
  `et` or `al`: on the 60,000-entry golden fixture both match some word start (`_all_extracted`,
  `Alpha`, `Etienne`), so `halberg et al 2026` would return nothing and G4 fails; ranking entries that
  match a subset of the tokens by the characters those tokens hold puts `halberg` + `2026` (11) above
  `et` + `al` + `2026` (8) — pinned by relevance case `G4` and
  `MatcherTests.testDroppedTokensOnlyWhenFullQueryFindsNothing` — alternatives rejected: dropping
  tokens shorter than three characters (a stop-word list in disguise, wrong for `fx` or `3d`); trying
  every subset of tokens (2^n passes over a million entries).
- 2026-12-13 — **Typo tier also opens when the strict pass found nothing (§5.3, amended)** — one junk
  strict name match anywhere in the corpus disables the typo tier for that token under the literal
  rule, and a two-token query then falls through to the dropped tier: a two-word query with one
  misspelt word returned directories named by its correct word instead of the paper whose name holds
  both; with the extension the paper is rank 1 (restated on the synthetic corpus as relevance case
  `T-pair`, `sediment transprt`) — alternative rejected: keeping the
  literal trigger and hoping no name ever scatter-matches a misspelling, which fails as the index grows.
- 2026-12-13 — **The §5.2 floor is structural, not a numeric threshold (§5.2, specified)** — chunks
  that each begin at a word start, with the chunk-length rules now written in §5.2; a mid-word jump is
  never a match. A numeric score floor was considered and rejected: `tarvin` scatters through
  "Tartan-Diving" (t-a-r, skip, v-i-n mid-word) with a high score, which would keep the typo tier
  closed and fail G3; `corstan` scatters through "Corstner_…_Algae-Networks" (`corst`+`a`+`n`) the
  same way —
  pinned by `MatcherTests.testFloorRejectsJunkSubsequences`.
- 2026-12-13 — **Parents stored once and matched once per query (§6.3, consistent)** — each entry
  record points at a shared parent record; a query scores every distinct parent once into a table and
  each entry reads its parent's score. First measurement with per-entry parent text (and a first
  generator with 37 % directories, since corrected to ~7 %): 3-character queries p50 17.7 ms, 9–20
  characters p95 49.9 ms at 1,200,000 entries `[M2Max]` (bar missed); with
  shared parents and the bigram/word-start prefilter the bar passes (`docs/BENCHMARKS.md`) and the
  folded buffer shrinks from ~80 to ~31 bytes per entry — alternative rejected: caching the previous
  sibling's parent result, which depends on walk order the snapshot does not guarantee.

## 2026-12-13 — M2 index

- 2026-12-13 — **Symbolic links are indexed as file entries and never followed (§6.9, new)** — a link
  to `..` is a cycle and a link into another part of a root double-counts its target under a second
  path; the link itself stays findable — pinned by `WalkTests.testWalkScope` (`link-to-docs`, and
  `loop` inside the fixture's docs folder) — alternatives rejected: following links with a visited-inode set (still indexes the
  target twice, and `stat` through a link into a cloud folder can block on the provider); dropping
  links (a user who made `~/papers` → elsewhere would not find `papers`).
- 2026-12-13 — **The walk does not cross onto another device unless that directory is a root
  (§6.10, new)** — §1 keeps external and network volumes out by default and a configured root brings
  one in; on this machine iCloud Drive and `~/Library/CloudStorage/OneDrive-…` are on the
  home directory's APFS device (`stat -f %d` → 16777234 for all three; `mount` shows no File
  Provider mount under `~`) `[M2Max]`, so the rule cuts nothing in the default scope — alternative
  rejected: always crossing (a disk image or an SMB share mounted under `~` would be walked over the
  network on every rescan).
- 2026-12-13 — **Package bundles are recognised by a fixed extension list (§6.1, specified)** —
  `Scope.defaultBundleExtensions`, printed by `Scope.describe()` — alternatives rejected:
  `URLResourceKey.isPackageKey` per directory (a LaunchServices round trip per directory, and the
  answer changes with the installed apps, so the scope could not be printed); the bundle bit in
  FinderInfo (unset on most bundles).
- 2026-12-13 — **Walk with `getattrlistbulk` on N threads, per-thread builders merged at the end
  (§6.2)** — names, type, device and mtime per directory in one call; no file is opened. The default
  scope walks in 2.3–2.7 s for 611 k entries (8–24 threads, 2026-12-13 `[M2Max]`), inside §10 #3's
  10 s — alternatives rejected: `fts`/`readdir`+`lstat` (one syscall per entry); `FileManager`
  enumeration (allocates a URL per entry). The walk's transient peak footprint is about 2.4× the final
  corpus (318 MB for 611 k entries) because per-thread builders and the merged copy coexist; it is
  reported in `docs/BENCHMARKS.md`, not hidden.
- 2026-12-13 — **`fd`'s ~1.05 M entries was not the §6.1 scope (§10, corrected)** — that count did
  not apply the `target`+`CACHEDIR.TAG`, bundle-leaf and `.cargo/registry` rules; on the same tree the
  walk under §6.1 finds 611 k entries and the difference is 522 k entries under build-cache
  directories marked by `CACHEDIR.TAG`, 111 k inside a bundle leaf and 22 k in a package-manager cache
  (path diff of the two listings, 2026-12-13 `[M2Max]`). The §10 reference corpus (1.2 M) is unchanged.
- 2026-12-13 — **A generation is a list of segments searched as one corpus (§6.4, specified)** —
  base corpus with a live-index list excluding dead entries, plus a delta corpus rebuilt from a
  dictionary on each change; `matchSegments` takes the §5.3 typo trigger from the strict counts and
  name flags of all segments together, opens §5.4 only when no segment matched, and merges in the
  §5.7 order — so the M1 note that tier triggers are per corpus cannot split an answer. Pinned by
  `IndexEquivalenceTests` (random operations vs a fresh walk, three seeds, one under the default
  scope; a one-off 16-seed sweep also passed). Search with a 20,000-entry delta and 20,000 dead
  entries stays inside §10 #1 (`bench --delta 20000`, `docs/BENCHMARKS.md`) — alternatives rejected:
  rebuilding the whole corpus per change (seconds of refolding per file save); searching base and
  delta independently and concatenating (a typo hit in the delta could outrank a strict hit in the
  base, and the typo tier could open in one segment and not the other).
- 2026-12-13 — **Event flags are hints; each event path is re-read (§6.6, specified)** — FSEvents
  coalesces flags per path (a create and a delete in one batch arrive as one event with both bits),
  so the index trusts only `lstat`/`getattrlist`. A path that still resolves under another spelling is
  replaced by the stored name, and an ancestor's stale spelling by the `F_GETPATH` spelling of the
  parent — but only when the two differ by case or Unicode normalization, so a firmlinked alias can
  never send live entries to removal. Found by the property test: files created inside `alpha_dir2`
  just before a case flip to `ALPHA_DIR2` were indexed under the old spelling — alternative rejected:
  acting on flags (a coalesced created+removed file is either resurrected or lost).
- 2026-12-13 — **Snapshot checksum is a parallel 64-bit multiply–rotate hash, not CRC32 or SHA
  (§6.5)** — 216 MB at 1.2 M entries must load inside §10 #2's 300 ms; hashing 1 MiB chunks on all
  cores keeps the whole load to ~50 ms warm (`query --timing`, `docs/BENCHMARKS.md`). The hash
  detects bit rot and truncation; bounds checks on every record (not the hash) are what stop a crafted
  file — alternatives rejected: zlib CRC32 single-threaded (estimated, not measured: ~100–200 ms for the file alone at 1–2 GB/s);
  SHA-256 (cryptographic strength buys nothing for a local cache the user can delete).
- 2026-12-13 — **Snapshot written after a full walk, at stop, and at most every 30 minutes while
  dirty (§6.5)** — restart correctness comes from replaying FSEvents history since the stored event
  id (`WatcherTests.testResumeFromSnapshot`), so writing 125–216 MB after every change would only wear
  the SSD — alternative rejected: write-behind on every batch.
- 2026-12-13 — **`seek-cli` gains `index`, `query --timing` and `bench --real/--delta/--save-snapshot`
  (§9, extended)** — §10 #2 and #7 are measured from a process the shell can launch, not estimated;
  `--save-snapshot` refuses to run without `SEEK_HOME` so it can never write the real cache.

## 2026-12-13 — M3 catalog, frecency, config, engine

- 2026-12-13 — **Apps are one more segment of the searched generation, one entry per name (§5.5,
  §7.1, specified)** — an app is findable by its Finder name, its localised and plain
  `CFBundleDisplayName`/`CFBundleName` and its file name, so each distinct folded name is an entry with
  the bundle path; the app and frecent segments go into the same `matchSegments` call as the file
  segments, so the §5.3 typo trigger and the §5.4 dropped tier are decided over files and apps
  together; duplicate paths are collapsed afterwards, an app-segment hit winning — alternatives
  rejected: one entry per app with the names concatenated into its title (word-start initials and
  coverage would score across unrelated names: `vsc` against "Code Visual Studio Code"); searching
  apps separately and prepending them (an app typo hit could outrank a strict file hit, and the typo
  tier could open for apps but not files).
- 2026-12-13 — **`matchSegments(keepAll:)`: the app and frecent segments are scored whole (§5.6)** —
  a frecent file must count even when it is not in the textual top-N (`report-final-v7.pdf` among
  5,000 `rep` hits, `testFrecentFileFoundOutsideTheTextualTopN`); the frecent set is capped at 2,000
  paths and the app set is a few hundred entries, so returning all their hits costs a top-K the size
  of the segment, not of the corpus. Through the Engine with 138 apps and 2,000 frecent files the
  1.2 M bench still passes (`bench --engine`, `docs/BENCHMARKS.md`) — alternatives rejected: re-sorting
  only the returned top-N by frecency (the case above never surfaces); a per-query lookup of frecent
  paths in the base corpus (needs a path→index map per generation; a segment reuses the scan code).
- 2026-12-13 — **Frecency bonus `min(40, 15·log2(1 + w))` points, `w = count × 0.5^(age/14 d)`, inside
  the tier (§5.6, specified)** — one fresh activation (15 points) outweighs the 2 points a directory
  level costs and the mtime tie-break, so a once-opened file climbs among near-ties; the 40-point
  ceiling keeps it an adjustment (under half of one whole-word token's 84–100 points) — pinned by
  `FrecencyTests.testHalfLifeAndBonus` — alternatives rejected: a multiplicative bonus (scales with
  the text score, so it would matter most where text is already decisive); an unbounded linear count
  (a file opened 50 times would beat every better text match).
- 2026-12-13 — **Query-prefix learning: the typed query is a prefix of a recorded one; the best
  learned candidate moves to the top of its tier (§5.6, specified)** — `sa` → Safari then ranks Safari
  first for `sa` and `s`; "best" is `Σ count × decay` over matching recorded queries, ties by recency
  then path, so the order is total (§5.7) — alternatives rejected: exact-query match only (typing `s`
  first, as people do, would not benefit); crossing tiers (§5.3 promises every strict hit outranks
  every typo hit).
- 2026-12-13 — **Empty query returns the most frecent items, apps first (§5.6, new)** — a panel opened
  without typing shows what the user opens; with no history it shows nothing rather than an arbitrary
  slice of the index — alternative rejected: all apps alphabetically (a second, non-frecency ranking
  for one case).
- 2026-12-13 — **Config: a bad key takes its default and is named; a non-object file yields all
  defaults (§7.3, specified)** — one mistyped `maxResults` should not discard a valid `roots`; the
  file is never written, so the user's text survives for them to fix. `exclude` entries are classified
  by shape (absolute or `~` path, bare name, relative path with `/`) onto the three §6.1 rule kinds —
  pinned by `ConfigTests` — alternative rejected: separate `excludePaths`/`excludeNames` keys (the
  contract names one `exclude` key).
- 2026-12-13 — **A root that appears after start is picked up by `rebuildIndex()` (§7.3, closes the
  M2 limit in part)** — `rebuildIndex` re-resolves the configured roots and, when they differ from the
  running store's, replaces the store with one over the new roots and walks; otherwise it is the plain
  full walk. Still not automatic: nothing watches for a missing root to appear (FSEvents cannot stream
  a path that does not exist, and watching its parent would put e.g. all of `~/Library` under a
  stream) — alternative rejected: polling for the root (§6.6 excludes polling).
- 2026-12-13 — **App plists are parsed directly, not through `Bundle(path:)` (§7.1)** — Foundation
  keeps one `Bundle` per path for the process's lifetime, so a rescan after an app update would read
  the old Info.plist — alternative rejected: `NSWorkspace`/LaunchServices queries (AppKit, excluded
  from core by §2).
- 2026-12-13 — **`seek-cli query` runs through the Engine; `--json` is exactly the encoded
  `SearchResponse`; `doctor` reads only; `bench --engine` (§9, extended)** — probes run by hand and
  the M4 shell must see the same answer (apps, frecency, dedupe), so the CLI no longer searches the
  raw store; timing lines move to stderr under `--json` so stdout parses as one value; `doctor` loads
  the snapshot, config and frecency and probes FSEvents but never walks or writes, so it is safe to run
  against the real home; `bench --engine` measures §10 #1 with the app and frecent segments in every
  search — alternative rejected: wrapping the response with timing fields under `--json` (M2's shape),
  which made stdout something other than the contract type.
- 2026-12-13 — **Three ranking rules from the real-index probes (§5.2, §5.5, amended)** — probes
  taken from the user's search history on a private 611 k index (read-only, `SEEK_HOME` scratch)
  showed three classes of miss; each rule was kept only because every golden row (G1–G15, X1–X8, raw corpus and through the
  Engine) still passes:
  1. *Initials name consecutive words.* A misspelt author returned three notes whose
     sentence-long names hold its letters as word initials; with the rule no strict hit exists, the
     typo tier opens, and the probe answers with the author's folder and paper (before: not in the
     top 50; observed on a private index; reproduction case: `G6`, `corstan`). Pinned by
     `MatcherTests.testInitialsNameConsecutiveWords`.
  2. *An app's install depth does not count, and its kind bonus is 30 points (was 12).* `set` put
     System Settings at rank 36 (its "Settings" is a word-start prefix, 80, against files whose name
     starts with `set`, 107); after: rank 1. Depth alone moved `doc` (Docker 3 → 1), `out` (Outlook
     4 → 1), `pow` (PowerPoint 2 → 1), `team` (Teams 2 → 1) (observed on a private index;
     reproduction case: `A-slack`). Pinned by
     `MatcherTests.testAppKindBonusAndDepth` — alternative rejected: an apps-first tier (an app's
     scattered initials would beat a file named exactly as typed).
  3. *A name over 80 bytes loses 1 point per 4 bytes over (≤ 30).* Sentence-titled notes and session
     logs match many queries by one word; a one-word query ranked such a note above a short scan
     named by the same word (after: the scan is rank 1), another query lost a note from its top 3,
     and an author-year query moved its paper from rank 7 to 5 (observed on a private index;
     reproduction case: `L-1`, `permit`). Pinned by `MatcherTests.testLongNamesLoseToShortOnes` —
     alternative rejected: a penalty per unmatched name word (fails G12: the 7-word Ruzanski paper
     would lose to the 3-word `ruzanski_review_comments.md`).
  Not fixed, and not special-cased: `brask et al 2025` (a session log literally named "…brask et al
  2025…" is a strict hit, so the dropped-tier paper cannot appear — §5.4's strict-beats-dropped rule;
  tracked case `K-1`); `brask 2025` rank 1 is the directory `2025-06-11 Qualifying Exam - Brask`
  (both tokens whole words, shallower than the paper; tracked case `K-2`). Both reproduce on the
  synthetic corpus. Frecency (§5.6) is the remedy for both after one
  open. Latency is unchanged (`bench --entries 1200000`: all p50 3.53 ms, p95 6.75 ms).
- 2026-12-13 — **`seek-cli import vicinae` seeds frecency from the previous launcher's usage file
  (§9, new; §7.2)** — a user's launch habits live in Vicinae's `metadata.json`; without them
  Seek's empty query and frecency start blank for weeks. Only `applications:` keys are used (the
  `files:`/`clipboard:` keys are Vicinae-internal views, not paths), matched by bundle id through
  the §7.1 catalog; `visit_count` becomes `count`, `last_visited_at` becomes `lastUsed`. Merge takes
  the maximum of each, so running it twice, or after real use, never lowers anything. It refuses to
  write while Seek runs, because the running engine holds frecency in memory and would overwrite the
  file on its next activation. On a real usage file (`--dry-run`, `SEEK_HOME` scratch, 2026-12-13):
  45 application entries, 34 would be seeded, 11 unknown ids. Pinned by `ImportTests` — alternatives
  rejected: importing into the running app over `--ctl` (a write path into a running process for a
  one-time action); mapping by app name (renamed and localised apps would mismatch where bundle ids
  do not).
- 2026-12-13 — **The app runs on the real Engine; settings come from the config file; the engine
  starts after the panel and stops on quit (§8.12, new; §9)** — `main.swift` loads `Config` from its
  `SEEK_HOME`-aware path, fills the shell's hotkey, font and `maxResults`, and hands the shell an
  `Engine`; `SeekShell` still depends only on `SeekAPI` (§2), reaching start/stop/problems through a
  small `EngineLifecycle` protocol the executable conforms `Engine` to. The engine starts on a serial
  background queue after the socket, hotkey and status item exist (logged: panel and hotkey ready in
  0.8–1.1 ms, engine started in 25–27 ms, `[M2Max]`, `scripts/e2e-real.sh` log, 2026-12-13); quit
  (menu, SIGTERM, SIGINT) stops it on the same queue so the snapshot is written. `SEEK_HOTKEY` is
  gone: one source for the hotkey. `SEEK_ENGINE=fixture` keeps the shell-only e2e — alternatives
  rejected: `SeekShell` importing `SeekCore` (tests would then build the engine and the shell could
  reach past the frozen protocol); starting the engine before the panel (the app catalog scan alone
  would hold launch).
- 2026-12-13 — **Full Disk Access is detected by a read-probe of the system TCC database and
  re-checked at every summon; a grant triggers one rebuild (§8.9, specified)** — opening a
  TCC-protected file read-only answers "granted?" without any prompt (Full Disk Access has no consent
  dialog), costs one `open(2)`, and so fits inside the summon path (measured within the §10 #4
  figures below). The app cannot be notified of a grant, so the summon after the owner flips the
  switch is the first moment it can notice; rebuilding then indexes the newly readable places — pinned
  by `testFullDiskAccessGrantRebuildsOnce` — alternatives rejected: probing `~/Documents`
  (folder-level TCC may prompt); a timer (idle CPU, §10 #6, for an event that happens once).
- 2026-12-13 — **Status item: state, unreadable roots, problems, Rebuild, Open Config, Grant Full
  Disk Access…, Launch at Login, Quit (§8.8, amended); Open Config may create the config file
  (§7.3, narrowed)** — the owner needs to see in the menu why something is missing (unreadable roots,
  a malformed config) and to act on it. Open Config on a missing file writes every key at its default
  (roots in `~` form, identical to the built-in scope, so the snapshot stays valid) and opens it; an
  existing file is never written (`.withoutOverwriting`). Launch at Login uses `SMAppService.mainApp`
  and only the user's click changes it — refused in quiet mode and unreachable from `--ctl` (§8.10).
  `--ctl menu <title>` drives every other item under `SEEK_NULL_OPEN`, which now also records the
  Privacy-pane URL — alternative rejected: opening a missing config as an error (the owner would have
  to know the schema to start one).
- 2026-12-13 — **A content-free beta log `seek.log`, size-capped at 1 MB with one rotation (§8.11,
  new)** — the beta's questions are "did the hotkey register", "did it index everything", "is it
  fast": launch, hotkey result, FDA state, index transitions with counts and timings, summon times,
  problems and errors answer them. No query text or user paths, so the file can be pasted into a bug
  report — alternatives rejected: unified logging only (the owner would need `log show` predicates
  and it is pruned); logging queries for relevance tuning (a record of everything typed).
- 2026-12-13 — **Summon latency is measured from the hotkey delivery (Carbon callback) to window
  ordered front, and in quiet mode to just before `orderFront` (§10 #4, instrumented)** — the hotkey
  timestamp is taken in the Carbon handler before the main-queue hop, so the hop is inside the
  figure; `--ctl toggle` starts the clock at command receipt. Quiet-mode figures exclude window-server
  compositing, which only a live summon on the owner's screen can include — alternative rejected:
  driving the hotkey with synthesised key events (takes the screen, AGENTS.md rule 2).


## 2026-12-13 — M5 review findings

- 2026-12-13 — **A denied root stays in the scope and is reported; only a missing one is dropped
  (§6.7, amended)** — `Scope.normalized()` dropped every root `open(2)` refused, so a TCC-denied
  iCloud/CloudStorage root was neither walked nor listed in `unreadableRoots`, and doctor called it
  missing (reviewer's probe: roots `[a, locked]`, `locked` at mode 000 → roots `["a"]`, unreadable
  `[]`). Now `EACCES`/`EPERM` keeps the configured spelling and the walker records it — pinned by
  `testDeniedRootIsReportedAndIndexedOnceReadable` — alternative rejected: resolving the spelling by
  `realpath` (it fails on the same denial).
- 2026-12-13 — **Paths are compared by bytes in the incremental update (§6.6, amended)** — the
  base was looked up by bytes but the delta was a `[String: …]` and the event handler compared names
  with `String ==`, which is canonical equivalence: after `café.txt` NFC → NFD one file gave two hits,
  and after deleting it the NFC entry stayed (reviewer's probe, reproduced red by
  `testNormalizationOnlyRenameLeavesNoPhantom`). The delta is now keyed by `[UInt8]` and the handler
  compares UTF-8 bytes; the equivalence property test gained an NFC↔NFD rename operation and the word
  `café` — alternative rejected: normalising stored paths (§3 stores bytes exactly as the filesystem
  returned them, so `open` of a stored path always names the same file).
- 2026-12-13 — **Every walk error except "gone" is reported, and long paths are opened in pieces
  (§6.7, amended)** — the walker returned "ok" for any `open` failure but `EACCES`/`EPERM` and broke
  out of a failed `getattrlistbulk` silently, and the event handler took any `getattrlist` failure for
  a deletion; a directory chain past 1,024 bytes was indexed without its contents, `unreadable` 0, and
  its next event deleted it (reviewer's probe; red in `testPathsPastMaxPathLenAreIndexedAndKeptByEvents`).
  `Walker.openPath` opens a long path in whole components with `openat`; `Walker.at` runs `fstatat` /
  `getattrlistat` relative to the opened parent — alternatives rejected: keeping a parent descriptor
  per queued directory (a 600 k-directory walk would hold thousands of descriptors and hit `EMFILE`
  itself); `chdir` (process-wide, and the walk is multi-threaded).
- 2026-12-13 — **A bulk entry without a type is typed by `fstatat` (§6.2, amended)** — the type
  defaulted to 0 (`VNON`), so an entry the kernel returned with an error and no `OBJTYPE` was a file
  and, if it was a directory, its subtree was never walked. The kernel cannot be made to emit such an
  entry on demand, so `Walker.resolve` is tested directly with real children — alternative rejected:
  reporting the parent unreadable without looking (it would hide a directory that `fstatat` can read).
- 2026-12-13 — **A root of `/` is joined, governed and rescanned like any other (§6.1, amended)** —
  `"/" + "/" + name` produced `//…` paths that no FSEvents path matched, `governingRoot` tested
  `hasPrefix(r + "/")`, and `CorpusBuilder` refused `/` itself, so such a root never updated. The
  ancestor test is now `Scope.covers` (bytes; `/` covers everything) and the corpus accepts `/` named
  `/`, reversing the line of `testRejectsPathsTheRecordCannotHold` that pinned the refusal — tested on
  the functions, never by walking the real `/` — alternative rejected: refusing `/` as a root in the
  config (a whole-disk index is a legitimate, if slow, choice).
- 2026-12-13 — **A name that folds to nothing is indexed under its raw bytes (§3, amended)** —
  `CorpusBuilder.append` refused an empty folded name and the walker ignored the refusal, so a file
  named U+0301 was silently missing — alternative rejected: keeping the marks in the fold for such
  names only (two fold rules for one corpus; the raw bytes are already what the path stores).
- 2026-12-13 — **`Fold` decodes UTF-8 by Unicode's maximal-subpart rule (§4, clarified)** — it
  advanced one UTF-16 unit per invalid byte and accepted overlong encodings, while `title` is built by
  `String(decoding:)` (one U+FFFD per maximal invalid subsequence), so offsets drifted both ways and
  could exceed `title.utf16.count` (red for `E2 82`, `F0 9F 98`, `C0 80`, `E0 80 80`). APFS refuses
  such names; non-APFS roots can hold them — alternative rejected: decoding through `String` in the
  fold (an allocation per name on the walk's hot path).
- 2026-12-13 — **A batch of created directories is linear (§6.6, §10 #5, amended)** — each created
  directory was removed (a scan of every delta key) and re-walked with the full thread pool, including
  directories nested under one already walked in the batch: 4,000 directories with 4 files each took
  5.24 s in release with the writer queue blocked (`git clone`, unzip). Now the batch is sorted by path
  bytes, descendants of a re-walked directory are skipped, the delta keeps its keys in byte order so a
  subtree is one binary-searched range, and an event re-walk uses one thread: 0.45 s — pinned by
  `testBatchOfCreatedDirectoriesIsLinear` (generous debug bound) and the figure in `docs/BENCHMARKS.md`
  — alternatives rejected: a per-parent child map for the delta (two structures to keep consistent
  where one sorted array suffices at ≤ 20,000 keys); coalescing events by time (FSEvents already does,
  and a time window delays every single change).
- 2026-12-13 — **A changed-scope rebuild swaps the store after its walk, outside `writeLock` (§7.3,
  amended; §8.6)** — `rebuildIndex` held `writeLock` across `old.stop()` (which waits for a walk in
  progress) and swapped in an empty store at once, so file results went empty for a whole walk and
  `recordActivation` — called synchronously on Enter — could wait seconds (red: 1.85 s with a held
  walk). The app calls it automatically on the Full Disk Access grant. Now rebuilds run on their own
  serial queue, the old store is retired (no further snapshot writes, watcher stopped) and the fresh
  store replaces it after `waitForStart()`; `IndexStore.testWalkDelay` holds a walk open in tests —
  alternative rejected: keeping the old store watching until the swap (both would write the one
  snapshot file, and the old scope's file could land last).
- 2026-12-13 — **A hotkey that cannot be parsed or registered is a reported problem (§8.8,
  amended)** — the owner will edit `hotkey` to move to ⌘Space; a typo fell back to ⌥Space with only a
  log line, and a refused registration was visible only in the log and `--ctl status`'s `hotkey`
  note. Both now join the engine's problems in the menu, the footer and `--ctl status`. Quiet mode
  still registers nothing (AGENTS.md rule 2) but parses the spelling, so a test instance reports a bad
  value; the Carbon branch is tested through `Shell.hotkeyOutcome` with the registration's answer
  injected — alternative rejected: validating the hotkey in core's `Config` (the key table is Carbon's
  and lives in the AppKit package; §2 keeps core free of it).
- 2026-12-13 — **§10 #7 is a footprint bar in the steady state; the store returns freed pages
  (§10 #7, amended)** — after an in-app walk of 611 k entries the app read 661 MB resident against
  165 MB footprint (783 MB resident in integration). Two changes: the walk's merge releases each
  per-thread builder as it is copied and drops the partial generations before the swap, and
  `malloc_zone_pressure_relief` runs after a walk and after every compaction — 406 MB resident,
  133 MB footprint, peak footprint 304 → 278 MB (`docs/BENCHMARKS.md`, M5). The remaining resident
  excess is medium-zone pages malloc keeps as reusable (`vmmap`: 187.7 MB resident, 0.5 MB dirty) and
  shared-library text — memory the kernel takes back on demand and that is not the process's to
  shrink. The bar's number is unchanged; it now names the measure (footprint, as Activity Monitor
  shows it) and when (loaded, or 30 s after a walk); the transient walk peak is reported, not barred —
  alternatives rejected: keeping resident as the measure (it would make the bar depend on system-wide
  page residency and on malloc's reuse policy, not on Seek's data); raising the bar; disabling the
  medium allocator (`MallocMediumZone=0` must be set before the process starts, i.e. in the bundle's
  environment, for every allocation the app makes).
- 2026-12-13 — **The selection slides and the list scrolls smoothly; a selection move rebuilds
  nothing (§8.13, added)** — a beta complaint: moving through the list was not smooth.
  Every move ran `reloadData()` over all rows, `scrollRowToVisible` jumped a whole row, and
  `tableViewSelectionDidChange` reloaded every row again, so the per-row selection blinked from row
  to row. Now a selection-only change reconfigures two cells, one highlight view slides behind the
  rows, and the clip view's origin animates; durations 0.12 s (move) and 0.1 s (resize) are
  authored, chosen inside the 100–140 ms band the owner asked for. Key repeat: a move inside the
  previous move's duration snaps with a zero-duration group that replaces the running animation —
  alternatives rejected: retargeting a running animation from its presentation value (AppKit does
  not promise where a re-issued `animator()` starts, and at 30 repeats/s a 120 ms slide would trail
  by up to four rows); shortening each slide to the repeat interval (the same retarget question,
  for no visible gain over native-speed snapping); `setFrame(_:display:animate:)` for the resize
  (blocks the main thread). Animations are on only when the panel is shown, not quiet, and Reduce
  Motion is off (`MotionTests`).

## 2026-12-13 — engine support for the approved beta UX features

- 2026-12-13 — **`SearchQuery.scope`, `SearchHit.tier` and `SearchHit.modified` are added to the frozen
  interface (§4, §5.9 added, §9, §12, §14)** — the owner approved three UI features from beta use:
  Tab into a folder and search inside it, a subtle marker on corrected (typo-tier) rows, and a date at
  the right edge of file rows. Each needs a fact only the engine has: which entries lie below a
  folder, which tier produced a hit, and the stored mtime. All three are optional fields with default
  initialiser arguments, so absent reproduces the previous behaviour: the Engine's responses for 24
  golden queries without a scope, with the new fields stripped, are byte-identical to commit
  `6bfc784`'s (FNV-1a digests recorded in `testScopelessResponsesAreUnchanged`), and the app package
  builds and passes unchanged — alternatives rejected: a separate `searchInside(_:)` protocol member
  (a second entry point for one filter, and a breaking protocol change for every conformer, the
  app's `FixtureEngine` included); a `corrected: Bool` instead of the tier (the dropped-token tier
  is a second kind of "not what you typed" the UI may want to mark differently); a `stat` per hit for
  the date (the index already stores the mtime it ranks by, §5.7).
- 2026-12-13 — **A scope is a per-parent table, decided once per query; folded paths pick the
  candidates and path bytes confirm them (§5.9)** — parents are stored once per directory (§6.3),
  so the filter is one pass over ~86 k parent records plus one table lookup per entry, in parallel
  chunks. Folding alone would put `Café`'s contents into a search scoped to `Cafe`; bytes alone
  would need the raw parent path, which the parent record does not store, so each candidate parent
  is confirmed once against the bytes of one of its entries. Measured: `in ~` p50 6.80 ms, p95 9.92
  ms; `in lib` p50 4.26 ms, p95 12.61 ms on the 1.2 M reference corpus; 7.41 / 11.98 ms with a
  20,000-entry delta (`[M2Max]`, `docs/BENCHMARKS.md`) — inside §10 #1, with the least headroom of
  any row when the scope holds nearly every entry (the narrowing pass costs ≈ 3 ms there). Rejected:
  a per-entry path comparison (the first version, sequential, measured `in ~` p50 11.1 ms and
  `in lib` max 76 ms — §10 #1 missed); a per-scope cache across keystrokes (not needed to meet the
  bar; the obvious next step if the home-wide scope tightens).
- 2026-12-13 — **A scope inside a folder the walk skips is listed from disk, one level deep (§5.9)**
  — `node_modules`, `.git`, `~/Library` and package bundles appear in the list as entries (§6.1), so
  the user can Tab into them; answering from an index that holds none of their contents would
  dead-end. The engine reads the folder's direct children at query time (names, `lstat` kind and
  mtime), and searches and orders them by the same rules; deeper search there is not offered, so
  the cost is one directory read per query (≈ 1 ms for a `.git`, 11 ms for the 101 entries of
  `~/Library` on a private index, `[M2Max]`). Rejected: zero hits (the brief allowed it if
  disproportionate; it is not — 30 lines reusing the matcher on a one-segment corpus); a live
  recursive walk (unbounded cost per keystroke inside `node_modules`). A scope outside every root is
  not read from disk; it answers from the index only.

## 2026-12-13 — panel features approved from beta use

- 2026-12-13 — **A folder listing puts hidden entries after visible ones, within directories and
  within files (§5.9)** — Tab into a folder (§8.15) shows its listing first, and a home or project
  folder holds a dozen dot-files and dot-directories (`.git`, `.cache`, `.zshrc`) that are touched
  often, so newest-first put them above the folders and files the owner Tabbed in to see. Hidden is
  the name's first byte `.`, the same test the matcher's hidden penalty uses (§5.2); the key sits
  after "directories first" and before frecency, so a hidden file the owner opens often still leads
  the hidden files but never the visible ones. Pinned by `testHiddenEntriesListAfterVisibleOnes`
  (each hidden entry is the newest of its group, so only the new key can order it last). Typed text
  inside a scope is ranked by §5 unchanged (hidden components already lose points there).
  Alternatives rejected: leaving hidden entries out of the listing (`.git` is a folder the owner Tabs
  into, §5.9's from-disk case); sorting them last across kinds (a hidden directory under the last file
  breaks "directories first", which the owner relies on to scan a folder).
- 2026-12-13 — **A preview pane right of the list, thumbnails from Quick Look behind a protocol
  (§8.14)** — most file searches in beta use were for papers named `Author_Year_Title.pdf`, several by
  the same author; a first-page thumbnail answers "is this the paper I meant" before the open. The
  pane is 300 pt beside an unchanged 760 pt list column (1,060 pt total) so rows, truncation and the
  §8.13 highlight are untouched; while it shows, the list area is nine rows tall, because a 107 pt
  panel (one hit) has no room for a 180 pt thumbnail and a height that tracks the result count would
  move the pane on every keystroke. Thumbnails are `QLThumbnailGenerator` (QuickLookThumbnailing, a
  system framework — not a dependency in §14's sense), requested after a 0.15 s rest so key repeat
  (≈ 30 ms per step) queues nothing, cancelled on the next move, cached 24 deep. `--render` and the
  tests use a fixture source (#339966, 120 × 160 pt) so pixels are deterministic and no test reads the
  user's files; the fixture engine's shell runs use it too, since its paths are fictional and live
  under the real home. Alternatives rejected: `QLPreviewPanel` (a key window — it takes typing from
  the field); generating previews ourselves with PDFKit (reads file contents in-process, and only for
  PDFs); a pane below the list (halves the visible rows); requesting on every selection change
  (holding ↓ through 50 rows would queue 50 renders).
- 2026-12-13 — **Tab, Shift-Tab and Backspace drive a scope stack in the controller (§8.15)** — the
  engine already answers `SearchQuery.scope` (§5.9); the shell keeps the stack in `SearchController`,
  not the view, so `--ctl` reaches every transition (§8.1). Tab on a file scopes to its folder because
  "show me what is next to this" is the common follow-up to finding a file; on an app it does nothing,
  because an app bundle's contents are not what the owner looks for. Backspace pops only in an empty
  field, as in a shell breadcrumb; with text it is the field's. Alternatives rejected: a typed path
  prefix as the scope (path-anchored tokens are their own roadmap item); a scope that survives a hide
  (§8.4 "hiding clears the query" — a summon starts from the whole index).
- 2026-12-13 — **The recents label is a view, not a row (§8.16)** — §4 says rows are exactly
  `SearchResponse.hits`; a header row would shift every index `--ctl`, the highlight and ↩ use. Each
  summon of an empty box re-asks the engine, since the previous answer predates the activation that
  hid the panel.
- 2026-12-13 — **Search history is its own file in the shell, and ↑ / ↓ recall it through a pure
  state machine (§8.17, §3, §8.11)** — the shell already owns the activation moment and the field's
  text; the frecency file stores only normalised queries per path (§7.2), which cannot give back what
  was typed or its order. `history.json` lives beside frecency (`SEEK_HOME`-aware), mode 0600, 200
  entries, cleared from the status menu — and it is the one file holding query text, so §8.11's log
  rule stands. ↑ enters history only at the first row (or with no rows), so ↑ keeps moving the
  selection everywhere else; the ⌃ chords became their own `selectUp`/`selectDown` actions so ⌃P/⌃K
  at the top stop instead of recalling, which keeps the existing Emacs-style motion exactly as
  it was. Alternatives rejected: storing history in the core beside frecency (the core has no notion
  of "the field's text"; a second engine write per activation for a shell feature); recording every
  query typed (keystroke-level text the owner never acted on, and a privacy cost for no recall value);
  ↑ always recalling (breaks ↑ as a selection key inside a long list).
- 2026-12-13 — **The panel is centred on the screen at its current width, and the width follows ⌘Y
  alone (§8.2, §8.14)** — a screenshot of the installed build showed the panel spanning
  x ≈ 694…2134 px on a 2,419 px screen with the pane on: its centre ~200 px right of the screen's,
  because `show()` placed a 760 pt panel and the pane then grew it rightwards. Now `show()` reads the
  visible frame of the screen under the pointer and every relayout centres the frame on it, clamped
  inside; the width is 1,060 pt whenever the pane is on (an empty pane area with no selection) and
  760 pt when off, so results coming and going never move the panel sideways. A screen too narrow for
  1,060 pt gets 760 pt without the pane rather than a panel hanging off the edge. Pinned by
  `CentringTests` (injected screen rects; the layout file reports `window` and `screen`). Alternatives
  rejected: keeping the list column centred and letting the pane overhang (the reported defect);
  width that follows the selection (the panel jumps sideways as a query goes from no hits to hits);
  shrinking the pane to fit a narrow screen (a 760 pt list with a cramped pane helps neither).

## 2026-12-14 — last beta feature pass: actions, drag-out, row adornments, themes

- 2026-12-14 — **⌘K opens an in-panel action menu whose actions are variants of open, reveal and copy
  (§8.18, §1)** — the owner asked for Raycast-style actions; the non-goal "file operations beyond
  open, reveal and copy path" stands, so Open With, terminal, editor and the copy variants are in and
  trash, rename and move are not. The menu is a view in the panel, its state an `ActionMenu` in the
  AppKit-free controller, so the panel's keys and `--ctl` drive it like everything else (§8.1).
  Running an action goes through the same `record` as `↩`, so frecency and history need no second
  path. Esc backs out of Open With ▸ before closing (a submenu that Esc closes entirely loses the
  user's place); Search in Folder records nothing because it is Tab, not an open. Alternatives
  rejected: `NSMenu` (its own modal event loop — the hidden harness and the panel's keys cannot drive
  it); flattening Open With into the root list (a dozen app names drown nine actions); routing
  typed filter text through the search field (it would change the query and the list under the menu).
- 2026-12-14 — **Terminal and editor are argv templates run with `Process`, never a shell (§8.18,
  §7.3)** — real paths include spaces and parentheses, and any shell string built from a path
  is an injection the moment a name holds `$()` or a quote. Substitution is per element and single
  pass, so one path is always one argument and a file named `{dir}` is not expanded twice. Ghostty's
  CLI cannot launch the emulator on macOS (`ghostty +help`, read 2026-12-14 `[M2Max]`: "only actions
  are supported. Use `open -na Ghostty.app`"), so the default is `open -na /Applications/Ghostty.app
  --args --working-directory={dir}` (`-n`: a new window even when Ghostty runs) plus `-e nvim {file}` for the editor; without Ghostty, Terminal.app for a folder and the
  system opener for the editor. Validation lives in the core's `Config` so a malformed template is a
  config problem like the others. Alternatives rejected: `sh -c` with quoting (one escaping bug from a
  shell running an arbitrary file name); `/usr/bin/env` as the launcher (it reads a leading `NAME=`
  element as an assignment); AppleScript for Terminal.app (an Automation consent prompt on first use).
- 2026-12-14 — **Drag-out is the table's own drag source plus two seams (§8.19)** — `NSTableView`
  already starts a drag on motion and keeps click/double-click intact; supplying a file `NSURL` per
  row and the cell's icon and title as its dragging components is all it needs. A drop is counted as
  an activation (the owner dragging a paper into Slack is using it), recorded like `↩` including
  history. Focus leaving during a drag is ignored until the drag ends, because the panel hides on
  resign-key. Alternatives rejected: a custom mouse-tracking loop on the rows (re-implements what the
  table does, and breaks click-to-select); promising files (`NSFilePromiseProvider` — the items exist,
  a URL is the honest payload).
- 2026-12-14 — **Row adornments come from providers and a formatter, never from the view (§8.20)** —
  the running set from `NSWorkspace` notifications, re-read whole on each event (a few hundred
  bundle ids; a per-event delta miscounts two instances of one app); dates from one `RowDate` with an
  injected clock, switching from `Nd` to month-year at 30 days so the column stays at most eight
  characters; tier marks drawn on the icon's corner so they cannot move the title or change its
  truncation. Alternatives rejected: a per-row `NSRunningApplication` lookup (a scan per row per
  frame); a "typo" text badge beside the title (pushes the title, which is what the owner reads).
- 2026-12-14 — **Superseded 2026-12-14** (themes withdrawn; see "themes are withdrawn" below).
  **One token table defines every colour, per theme; Tokyo Night keeps its palette
  values even where they fall short of WCAG (§8.21)** — two themes over a dozen views would drift
  without a single table, and the source-reading test is what keeps a view from slipping in a
  colour. The palette's muted `#7a7f9a` measures 4.34:1 on `#1a1b26` and the placeholder 2.06:1
  (`testContrast` prints them); they are kept and named as exclusions, as are Apple's own greys and
  white-on-accent in `system`, because changing a user's chosen theme or the system look is not this
  pass's call. Marks on the selected row switch to the accent foreground, since yellow and green on
  the accent blue fall under 3:1. Alternatives rejected: an asset catalog (a bundle resource the
  SwiftPM test target cannot see, and no per-theme switch); lightening the muted colour to 4.5:1
  silently (the owner judges the palette by eye — see the checklist).

## 2026-12-14 — consistency pass and the testing suite

- 2026-12-14 — **Consistency pass: personal examples replaced by synthetic ones; no decision
  changed** — the fixtures, examples, queries and measured logs in this repository had been taken
  from the owner's disk and search history (real file and folder names, author names, project and tool
  names, a home path, usage counts of the previous launcher, machine observations). Every one is now
  an invented name from the one vocabulary `core/Sources/SeekCore/Synthetic.swift` defines
  (docs/TESTING.md, "Test data"); earlier entries of this log were edited in place only to swap those
  examples, and each kept its decision and its reasoning. Evidence that reproduces on the synthetic
  corpus is restated there by relevance case id; evidence that does not says "observed on a private
  index" with the case that reproduces the behaviour. `testScopelessResponsesAreUnchanged`'s digests
  were regenerated by running commit `6bfc784`'s code on today's corpus
  (`scripts/regen-scope-digests.sh`); the miss case and the empty query kept their digests, which is
  the check that the regeneration is faithful. `scripts/check-privacy.sh` keeps it so: generic
  patterns in CI, plus an untracked local denylist of the real terms — alternative rejected: keeping
  the real names in a private branch (the history of `main` is what gets shared).
- 2026-12-14 — **Relevance is a declarative cases file run through the Engine, not hand-written
  assertions (§12, rewritten)** — G1–G15 and X1–X8 keep their ids and intent; each category of §5
  gets at least one case; the known weaknesses above become `tracked` cases that print but never
  fail, so fixing one shows as a number moving. The cases live in a Swift raw string
  (`RelevanceCases.swift`) rather than a bundled resource, because `Bundle.module` would `fatalError`
  inside the app bundle's copy of `seek-cli`. The same runner backs `seek-cli eval`, which with
  `--real` runs a private cases file against the real index, so real-index probes stay outside the
  repository — alternatives rejected: a resource bundle (above); per-row XCTest methods (no
  per-category table, and every new case is code).
- 2026-12-14 — **Synthetic scoped cases search the file generation at matcher level** —
  `Engine.resolveScope` resolves `~` against the real home and asks the kernel for the folder's
  spelling (`F_GETPATH`), so a scope on a generated corpus would resolve on the wrong machine. The
  engine-level scope is still pinned on real temp trees (`ScopeTests`) — alternative rejected: an
  injectable home and resolver in `Engine` (a product change for a test's convenience).
- 2026-12-14 — **Tests are split by cost into targets; shared helpers live in one support target
  per package** — `SeekAPITests` + `SeekCoreTests` (unit, property, relevance: the loop run while
  editing) against `SeekCoreIntegrationTests` + `SeekCLITests` (real walks, FSEvents, fuzzing, the
  CLI as a process), selected by `swift test --filter`; `SeekTestSupport` and `SeekShellTestSupport`
  are regular targets that import XCTest (Swift 6.2 builds that, debug and release), so no test file
  carries its own copy of the corpus or the render helper. Property and fuzz tests are seeded; the
  seed is printed on failure and `SEEK_PROPERTY_SEED` re-runs one — alternatives rejected: one test
  target with name filters only (every iteration builds the slow suites); random seeds per run (a
  failure that cannot be replayed).
- 2026-12-14 — **CI runs each job through `scripts/ci-local.sh` on `macos-15` with Xcode 26.3; the
  benchmark is report-only there (§13, rewritten)** — one definition of every job, runnable on a Mac
  with the same command; the runner's default Xcode 16.4 (Swift 6.1) would also build, but 26.3 is
  the reference machine's toolchain. A shared VM cannot judge §10's bars, so the job uploads its table
  and never fails on latency — alternative rejected: a latency gate with a CI-specific bar (a second,
  looser number that would become the one people read).

## 2026-12-14 — themes withdrawn

- 2026-12-14 — **Themes are withdrawn: one system palette, no `theme` key (§8.21 rewritten in place,
  §7.3, §9; supersedes "One token table defines every colour, per theme")** — the owner tried
  `tokyo-night` and did not like it, and asked to "remove themes from code for now". What stays is
  what made the theme pass worth having: one token table (`Palette`, the former `system` values)
  that every view reads, `testNoViewHardCodesAColour`, `testContrast` and the pixel checks, the
  `font` key, the sRGB render fix, the action menu and the row adornments. A config file that still
  says `"theme"` is treated as §7.3 treats any unknown key — ignored, no problem
  (`testThemeIsAnUnknownKey`) — so a file written while themes existed keeps working without a
  message nobody can act on; `--render` likewise ignores a `theme` in its state. §8.21 keeps its number.
  Alternatives rejected: keeping the option with `system` as the only value (an option with one
  choice is configuration nobody can use); reporting `theme` as a problem (it would flag a file
  that was valid yesterday, and no other unknown key is reported); keeping the Tokyo Night table
  unreachable "for later" (dead code the contrast test would have to keep excusing).

## 2026-12-14 — the real-search layer

- 2026-12-14 — **The private real-index cases are a test layer, and their report is redacted by
  default (§9, §12)** — the owner's cases file now holds probes from their own search history, and
  the only proof that ranking works on their disk is that file against their index; leaving it a
  manual command meant it ran when someone remembered. `scripts/test.sh real` (and the last step of
  `all`) builds `seek-cli` in release, points `SEEK_HOME` at a scratch directory and runs `eval
  --real`; a gate failure fails the run, and a machine without the file — CI, every other machine —
  prints `SKIP` with the reason before building anything, so the CI job list is unchanged. Redaction
  is the default under `--real` because the output lands in agents' transcripts and logs: ids,
  categories, ranks and counts carry the verdict, while queries, paths and titles carry the owner's
  files; a category the file invented is free text and is aliased too. Alternatives rejected:
  redaction as an opt-in flag (the default run is the one that leaks); a separate script beside
  `e2e-real.sh` (it launches the app and measures summons — a different, slower question); copying
  the owner's config into the scratch home (the run would read user state; it uses the default
  scope, as `seek-cli eval --real` under a scratch `SEEK_HOME` always has).

## 2026-12-14 — ranking: short tokens, specificity, learning across tiers

Numbers in this section: `seek-cli eval` (release, synthetic corpus, 60,068 entries) and
`scripts/test.sh real` / `seek-cli eval --real` (the owner's private file, 22 cases, ids only),
`[M2Max]`, 2026-12-14. The cases were written first and run on the previous code: `SP-1` rank 5,
`SH-1` and `SH-2` not in the hits, the learned dropped-tier file not in the hits, `K-3` (restated)
rank 2; `SH-3`…`SH-6`, `SP-2`, `TY-1` already held.

- 2026-12-14 — **A missed token of one or two characters never hides an otherwise complete match
  (§5.10, new)** — `<author> et al <year>`: sentence-like notes contain all four words, fill the
  strict tier, and the paper (no `et`, no `al`) sat in a dropped tier that never opened, so no amount
  of opening it with that query could surface it. Now an entry matching every token of three or more
  characters is a dropped-tier hit beside strict and typo hits, first in that tier, and among such
  entries the short tokens count for nothing. `K-1` passes (not in the hits → rank 3) and is a gate
  case; synthetic twin `SH-1` (not in the hits → 3), private `R7` not in 1,000 hits → rank 111 cold
  (108 entries hold all four words), rank 1 after one activation on the twin (`SH-2`). Counter-cases
  written first and holding before and after: `v2 report` (both `v2` files first, strict), `ui kit`,
  `go notes`, `sa`. Alternatives rejected, measured on the twin and the private file: a stop-word list
  (per language; wrong for `go`, `ui`, `v2`); keeping such entries in the strict tier with short
  tokens scored at 50 / 25 / 10 / 0 % — `R7` reached rank 7 / 6 / 6 / 3 only, and at 10 % and 0 %
  `go notes` (SH-5) lost its target; counting short tokens' characters among the partial entries (the
  first try: `R7` at rank 1,407, behind every name where `al` opens a word).
- 2026-12-14 — **Specificity: with two or more tokens in the name, the share of the name's words they
  match adds up to 40 points (§5.11, new)** — `<author> <year>` ranked the paper named by those two
  words plus two more about 10th, below a folder and notes whose 10–15-word names hold both words and
  are shallower; nothing rewarded that the query is half of one name and a fifth of the others. Word
  share, not byte share (a year is a word as much as a title word), extension excluded. Weight sweep
  20 / 30 / 40 / 60 / 80 / 120 points: `SP-1` rank 2 / 2 / 1 / 1 / 1 / 1; private `R6` (rank 10 without the term) 4 at 30 points and 3
  from 40 up (the two above it are a same-named copy and a same-length name at the same depth);
  no gate case moved at any weight; 40 is the smallest that holds `SP-1`. One token is excluded:
  with one word the share measures mostly how short the name is, and G12 rules that a deeper short
  name containing the word loses — a single-token share at 40 points inverts G12 (`ruzanski_review`
  1/3 against the paper's 1/7, +5.7 points against a 2-point depth step). Alternatives rejected:
  strengthening the existing 0–6-point byte coverage (bytes rank a long title word above the year);
  an adjacency (phrase) bonus — it would separate `K-2-cold`'s folder from the paper, but no failing
  real case needs it and it is a second term to tune; left open in the roadmap.
- 2026-12-14 — **The learned candidate is rank 1 in whatever tier it matches (§5.6, changed from
  "top of its own tier")** — the rule that frecency never lifts a hit across tiers stands for the
  bonus; for the item the user chose under this very query (or one it prefixes) it made learning
  impossible exactly where it is needed: a file that matches with a dropped token beside strict hits
  was never even scored. Now it is scored on its own (it is always in the frecent or app segment, so
  that is a one-entry search) and placed first, keeping its own `SearchHit.tier`; a learned item that
  matches no token is still never shown, and the property test allows exactly that one addition.
  Pinned by `testLearnedCandidateInTheDroppedTierRanksFirst` (temp tree: the frecent segment holds
  only paths that exist, so this is not a synthetic relevance case) and `SH-2`, `K-2`. Alternative
  rejected: lifting every frecent partial match (frecency would then add non-learned partial hits,
  which is what "frecency never lifts a non-match" forbids).
- 2026-12-14 — **A typo's correction reaches what was learned under the right spelling; the typo
  tier's order between equal text scores is the user's (§5.3, §5.6)** — the misspelt author's papers
  tie on text, so the first was an mtime accident. Checked first: the frecency bonus already applied
  inside the typo tier (`TY-1` held before the change); the learned key did not reach it, because it is
  the typed query. Now, with no learned candidate for the typed query, a typo hit is learned when it is
  the learned candidate of the query as it corrected it (`Corpus.correctedQuery`: `tarvin` → `tavrin`).
  `K-3` restated: cold, one token carries no information to choose among one author's papers (G3 holds
  its rank, 3); learned under `tavrin`, the paper is first under `tarvin` above a paper opened three
  times (rank 2 → 1). Alternatives rejected: a "fewer path components" tie-break (depth is already in
  the text score, §5.2); mapping every frecency query through edit distance at lookup (a scan of every
  stored query per keystroke, and it would learn across unrelated near-spellings).
- 2026-12-14 — **`testScopelessResponsesAreUnchanged` pins the last ranking change's answers, not
  6bfc784's (§12, §14)** — it proved the §14 claim (absent `scope` reproduces the old answer byte for
  byte) when the fields were added; §5.10/§5.11 change every multi-token score, so the old digests can
  only fail, and commit 6bfc784 left the history when it was reset. The digests are now regenerated
  from the commit that changes ranking (`scripts/regen-scope-digests.sh <commit>`, default HEAD) and
  keep catching unintended changes to any of the 24 answers. Alternative rejected: deleting the test
  (the byte-level guard is what catches an accidental score change).

## 2026-12-14 — Move to Trash, behind one confirmation (§8.22; §1 and §8.10 narrowed)

- 2026-12-14 — **Seek moves a file or folder to the Trash, only on an explicit, confirmed user
  action** — the owner asked for a delete function in the ⌘K palette. §1's "file operations beyond
  open, reveal and copy path" and §8.10's "changes nothing on its own" are narrowed in place, not
  withdrawn: nothing else changes a file, and nothing ever deletes one. The design: the last ⌘K item
  of a file or folder opens a second menu level (Open With ▸'s mechanism, so the panel's keys and
  `--ctl` drive it) that names the item and says when it is a folder, Move to Trash selected over
  Cancel; ⌘⌫ opens the same level. `NSWorkspace.recycle` over `FileManager.trashItem`: recycle is
  the Finder's own move and is expected to keep Put Back, which `trashItem` is reported not to —
  not verified here, because no test may touch the real Trash; it is the owner's smoke checklist
  item 18. Refused: apps (and any `.app` bundle), the home folder, index roots, volume roots, the
  listed scope itself, and vanished items (dropped with a note). After a trash the row leaves at
  once and the selection moves to the row that takes its place; nothing is recorded as an
  activation. Checked while building it: frecency drops a vanished path at load and recents
  `lstat` each path, but the engine's frecent items are rebuilt only at the next activation, so a
  trashed favourite could come back in an answer within the session; the shell therefore keeps the
  paths it trashed out of answers while they stay gone. ⌘⌫ was the field's "delete to the line
  start"; it is now this key (plain ⌫ is unchanged). Pinned by `TrashTests`,
  `KeyMapTests.testContractKeys` and the trash step of `scripts/e2e-engine.sh`. Alternatives
  rejected: one-keystroke trash (a slip on a launcher's hottest keys must not move a file);
  permanent delete (no recovery, and nothing a launcher needs); trashing apps (removing an app has
  its own uninstall story, and an app row may stand for a system bundle); a system alert for the
  confirmation (it runs its own event loop, takes focus, and `--ctl` could not drive it — §8.18's
  reason for not using `NSMenu`).

## 2026-12-14 — no wall-clock latency bar in a debug-build unit test

- `testG13ShortQueryLatencySmoke`
  asserted the §10 #1 p95 bar (25 ms) on the debug-build fixture; on a hosted CI runner the median of
  five one-character queries was 33.7 ms `[CI macos-15, first hosted run of the fast job on this
  tree]` and the job failed with nothing wrong in the code. The test now guards only against a
  pathological slowdown (median ≤ 500 ms on any machine). The bar is unchanged and stays where §10
  puts it: a release-build percentile on the reference machine, printed by `seek-cli bench`, which
  CI runs report-only (§13). Alternatives rejected: a larger debug-build bar (still a number about
  the runner, not about Seek); skipping the test on CI (a hang would then pass).

## 2026-12-14 — a sample index for the website, exported by `seek-cli`

- 2026-12-14 — **`seek-cli sample` and `query --sample N`, additive (§9)** — the website's demo panel
  searches a small synthetic index in the browser, and the owner asked that it be exported through
  `seek-cli` (so its names are the repository's invented vocabulary, never typed by hand) and that the
  browser matcher be checked against the real engine on the same entries. `sample` prints the
  relevance runner's corpus (`evaluationCorpus`, seed 12) cut to N generated entries;
  `query --sample` answers through `RelevanceEval.syntheticEngine`, the engine the gate cases run
  on. Alternatives rejected: `bench --save-snapshot` plus a plain `query` (that path loads the real
  app catalog from `/Applications`, so the owner's installed apps would enter the fixture, and the
  bench corpus lacks the named entries the demo's example queries need); a Swift test that writes
  the fixture (the website would then depend on running the core's test suite to regenerate data).
  Pinned by `SampleCommandTests`.

## 2026-12-14 — a website, built with VitePress, tested headless

- 2026-12-14 — **`website/`: a landing page with a working demo panel and a short manual, built
  with VitePress 1.6.4 and a custom theme; tested with `@playwright/test` 1.66.0 and `node --test`**
  — the owner asked for a first website: one strong live view of the product, exhibits that work,
  and a quiet left-sidebar manual of short task pages, with real renders, real numbers and nothing
  from another host. Why each piece:
  - *VitePress 1.6.4* (the stable line; 2.0 is alpha) supplies Markdown, routing, code highlighting
    and a build that fails on a dead internal link; the layout and every component are our own
    (`website/.vitepress/theme/`), so the default theme's top bar, outline rail and search do not
    ship. A guard in `theme/pages.data.ts` fails the build for a page the hand-written sidebar does
    not list, and the other way round.
  - *The demo matcher* (`theme/matcher.ts`) is a TypeScript port of §3 and §5 over a 3,000-entry
    sample that `seek-cli sample` prints (previous entry). It is held to the engine by
    `tests/unit/agreement.test.ts` against `seek-cli query --sample` answers committed as a fixture
    (`website/scripts/export-sample.sh`): at this commit every row of every top 5 of 50 relevance
    queries is the engine's row, which is stricter than the 90 % top-1 the owner set — a weaker
    check passed with the app bonus removed.
  - *Facts on the site are extracted, not typed*: `website/scripts/extract.mjs` reads the key map
    (`Keys.swift`), the action menus (`Actions.swift`), the config keys (`Config.swift`), §10's bars
    and the figures in `docs/BENCHMARKS.md` into `website/data/product.json`; `--check` fails CI when
    any of them changes without the site.
  - *Screenshots* are `Seek --render panel` output against the fixture engine
    (`website/scripts/shots.sh`), light and dark, served as the committed PNGs.
  - *`@playwright/test` 1.66.0*, pinned exactly because it pins the headless Chromium, runs the
    browser tests headless against the production build; `node --test` (Node 26 runs TypeScript
    directly) runs the unit tests, so no test runner is added for them.
  Rejected: hand-written static HTML (no link check, no Markdown, a second templating scheme to
  maintain); VitePress's default theme (its top bar and look are what the owner asked to avoid);
  Astro or Next (more machinery for a static site of 26 pages); generating the manual from
  `README.md` and `docs/` (the owner asked for short task-named pages; the contract stays the source
  of truth and wins on disagreement); Vitest (node:test suffices); WebP encoding with `sharp` (a
  native dependency for a few hundred kilobytes of PNG); web fonts (the system font is the panel's
  own, and nothing may load from another host); analytics and a cookie banner. Publishing is a
  manual-only workflow (`.github/workflows/pages.yml`), not enabled while the repository is private.

## 2026-12-14 — the website is one short landing page and a seven-page manual

- **Decision**: the landing page keeps the working panel, four example searches, three claims
  (forgiving, fast, private) each with one link, and the install command; the manual is seven pages
  in a flat sidebar (Install, Search, Actions, Settings, How it works, Privacy, Troubleshooting),
  one per job, with the former task pages as their sections. — the owner saw the first version and
  asked for a simpler site: six landing sections and 25 pages in six groups made a reader scroll and
  click to learn what three sentences say. Removed with it: the four small exhibits, the key map,
  the pipeline diagram and the speed chart (the manual's tables carry the same facts from
  `website/data/product.json`), and the two screenshots that needed a caption admitting they were
  staged by the harness (the typo dot and the preview pane). This narrows the previous entry's
  "short task-named pages"; everything else there stands. The headless crawl now expects exactly
  eight pages. Rejected: keeping the 25 pages and only shortening the landing page (a sidebar of 25
  links is the larger half of the clutter); one single manual page (no link target per job, and the
  speed table and config table push the install steps off the first screen).

## 2026-12-14 — the repository is public and the website is published

- **Decision**: the repository is public, and `.github/workflows/pages.yml` deploys `website/` to
  GitHub Pages on a push to `main` that changes it (and by hand); `README.md` and the repository's
  homepage link the site. — the owner asked for both. The public repository is a new one holding
  only the scrubbed history: the first, private repository still served the pre-scrub commits by
  SHA after the history reset, and a public repository's activity log names a force-push's old
  SHA, so flipping its visibility would have published the names the scrub removed. It was renamed
  and stays private. This supersedes "not enabled while the repository is private" in the website
  entry above. Rejected: changing the old repository's visibility (above); deleting it (not asked
  for, and not reversible); a manual-only deploy (the published site would trail the manual it is
  built from); gating the deploy on the macOS CI jobs (hosted macOS runners queue for a quarter of
  an hour or are cancelled, and the site's own build already fails on stale data or a dead link).

## 2026-12-14 — an identity: the letter S and a caret, in four colours (§8.23)

**Superseded 2026-12-14** by "the mark is the search field, on dark red" below: the owner did not
like this mark. The single source, the built icon and the README card stand.

- **Decision**: Seek's mark is a geometric `S` and an amber text caret on a blue tile, with one
  source (`app/Resources/icon.svg`) for the app icon, the README and the website's mark; the app
  bundle gets `Seek.icns`, built by `scripts/bundle.sh`, and the README opens with the mark. — the
  owner asked for a professional design scheme, shown in the macOS icon and the GitHub README; the
  app had no icon (Finder and the Full Disk Access list showed the generic one). Why this mark: a
  magnifying glass is what every search tool uses and says nothing about Seek, while a letter with
  the caret still after it is the product's own claim, that a little typing is enough. Why arcs and
  not a font's `S`: the system font's licence does not cover logos, and a path renders the same
  everywhere. Why amber for the caret alone: one warm colour against the blue makes the caret the
  thing remembered, and keeping it off text avoids its low contrast on white [measured: 7.0:1 on
  Deep, 3.9:1 on Azure, 1.8:1 on white, WCAG relative luminance]. Why the icon is built, not committed: one source,
  and the renderer checks its own pixels (`scripts/icon.swift`). Rejected: recolouring the panel to
  the scheme (the owner removed themes on 2026-12-14, §8.21); a custom menu-bar glyph (the system
  symbol already adapts to the menu bar, and the owner did not ask); committing the `.icns` (a
  second copy that drifts from the SVG); a third-party SVG rasteriser (§14: AppKit reads SVG itself).
  The README becomes a landing card of under 50 lines, since the published manual now holds the
  key, config and troubleshooting detail it used to repeat.

## 2026-12-14 — the mark is the search field, on dark red (§8.23)

- **Decision**: the mark is a pill holding a lens and a caret — Seek's own box — on a tile from
  Crimson `#A31621` to Oxblood `#5C0A12`, the lens Oxblood and the caret Coral `#F0453A`. — the
  owner rejected the letter-and-caret mark, was shown eight directions rendered side by side, and
  chose the field, asking for "darker red with small accents"; the coral caret is the one accent
  [measured: 3.5:1 on Paper, WCAG relative luminance]. Supersedes the previous entry's mark and
  colours only. Rejected: a gold caret on a deeper tile and a coral lens with the coral caret, both
  shown beside it (the first is 2.6:1 on its cream field, the second spends the accent twice).
  Amended the same day: the owner found the coral caret too bright, so the caret is Crimson, the
  tile's own top colour [measured: 7.4:1 on Paper] — the accent is now a lighter red beside the
  Oxblood lens, not a second hue, and the scheme has four colours.

## 2026-12-14 — ↑ recalls a search only from an empty field (§8.17)

- **Decision**: `↑` enters history mode only when the field is empty (and the first row, or no
  row, is selected); with text in the field it is a selection move and at the first row does
  nothing. — the owner: "if something is already typed into search up arrow should not go back to
  history, only if empty search box". A typed query is work in progress; replacing it with an old
  search on one key press lost it behind the draft. Since the field is always empty on entry, the
  draft that `↓` restores is now always the empty field; `HistoryRecall` keeps its draft so the
  state machine is unchanged. Rejected: entering on `↑` at the first row with text and restoring the
  text on `↓` (the previous behaviour, which the owner found disruptive).

## 2026-12-14 — the website wears the mark's colours; its demo shows thumbnails and drag-out (§8.23)

- **Decision**: the site's tokens take the mark's scheme — Crimson links and selection, the
  Crimson-to-Oxblood tile as the demo's desk, a Paper-warmed page — and the demo panel gains the
  preview's thumbnail (after a 0.15 s rest, as §8.14) and drag-out of a row or the preview onto a
  drop target, with a dock pinned to the window's foot during a drag. — the owner asked the site
  to "utilize the color scheme of seek" and to show "thumbnails, drag and drop" in the live demo.
  Thumbnails are drawn from the file's name and a seed of its path, since the sample's files are
  invented and empty; the page says the app asks Quick Look. Contrast stays measured by the
  browser tests [measured: body and secondary text ≥ 4.5:1 in light and dark]. Supersedes §8.23's
  "the website keeps its measured text and link colours". Rejected: shipping real image files as
  sample thumbnails (the sample is generated, and images would be the one hand-made fixture);
  recolouring the app's panel (unchanged: it keeps the system palette, §8.21).
