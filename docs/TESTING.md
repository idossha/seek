# Testing Seek

The operator's manual for every test layer: what each proves and cannot prove, where it lives, the
exact command and how long it takes. The rules it serves are `docs/ARCHITECTURE.md` §9 (the
`--render` / `--ctl` surface), §12 (Rule 0, the relevance evaluation, the named tests) and §13 (CI).

**Rule 0.** An expected value comes from a fixture the test wrote, or from an independent reader of
the contract — never from a previous run of the code under test. A relevance claim is a rank from the
evaluation; a speed claim is a percentile from `seek-cli bench` in release; a UI claim is a number from
the layout file, a `--ctl` reply or a pixel read from the PNG — never "the screenshot looks right".

**The screen rule.** UI checks run against a hidden app. Every launch of the app or the bundle sets
`SEEK_QUIET=1`; nothing presses keys, moves the pointer, or really opens a file (`SEEK_NULL_OPEN=1`).

## Commands

| Command | Runs | Measured 2026-12-14 `[M2Max]`, loaded machine |
|---|---|---|
| `scripts/test.sh fast` | core unit + property + relevance (`SeekAPITests`, `SeekCoreTests`), prints the relevance table | 59 tests in ≈ 10 s after a warm build |
| `scripts/test.sh all` | `scripts/ci-local.sh guards core-fast core-slow app-offscreen`: guards, every core and app test, both hidden end-to-end scripts; then the real-search layer | see the layer table |
| `scripts/test.sh real` | the real-search layer alone: the private cases file against the real index, redacted | ≈ 25 s with the file (release build warm, 612 k entries); instant `SKIP` without it |
| `scripts/test.sh coverage` | `scripts/coverage.sh`: both packages with coverage, per-file and per-target table, floors | ≈ 90 s |
| `scripts/ci-local.sh [job…]` | the CI jobs exactly as `.github/workflows/ci.yml` runs them | see §13 |
| `swift test --package-path core --filter <Class>/<test>` | one test while iterating | — |
| `core/.build/debug/seek-cli eval` | the relevance evaluation as a command (`--cases <file>`, `--real`, `--redact` / `--show-paths`, `--json`) | ≈ 4 s debug |

## The layers

| Layer | Proves | Cannot prove | Lives in | Command | Runtime |
|---|---|---|---|---|---|
| Unit | each function's rule on a fixture it wrote: fold, matcher scores and tiers, snapshot format, config and frecency parsing, catalog parsing | ranking on a realistic corpus; anything about real disks | `core/Tests/SeekCoreTests`, `core/Tests/SeekAPITests` | `scripts/test.sh fast` | part of ≈ 10 s |
| Property | the §3–§5 invariants over seeded random corpora and queries (below) | a specific rank; behaviour outside the generators' vocabulary | `core/Tests/SeekCoreTests/PropertyTests.swift`; `IndexEquivalenceTests` (integration) | `scripts/test.sh fast` | ≈ 3 s |
| Relevance | every gate case of the cases file holds through the `Engine`; prints top-1, top-3, MRR per category | that the real index ranks the same (only `--real` with a private file can) | `core/Sources/SeekCore/Relevance*.swift`, `RelevanceTests` | `scripts/test.sh fast`, `seek-cli eval` | ≈ 5 s |
| Robustness / fuzz | snapshot bytes, hostile queries and the tolerant JSON files never crash, never hang, report problems as §7 says | inputs outside the mutators (a crafted file aimed at a specific check) | `core/Tests/SeekCoreIntegrationTests/RobustnessTests.swift`, `app/Tests/SeekShellTests/RobustnessTests.swift` | `swift test --package-path core --filter RobustnessTests` | ≈ 2 s core, < 1 s app |
| Integration | the index on real temp trees: walk, exclusions, FSEvents, snapshot round trip, incremental = fresh walk, scope on real folders; the CLI as a process | TCC-protected folders and the user's real volumes | `core/Tests/SeekCoreIntegrationTests`, `core/Tests/SeekCLITests` | `scripts/ci-local.sh core-slow` | ≈ 45 s |
| UI offscreen | the panel's layout, pixels, keys, menus and flows through a quiet `PanelController` and `--render` | compositing, focus, the live hotkey, real `open` | `app/Tests/SeekShellTests` | `swift test --package-path app` | ≈ 6 s (+ build) |
| End to end, hidden | the bundled binary over `--ctl`: fixture engine, then the real engine on a temp tree | the user's home directory (that is `e2e-real.sh`, owner only) | `scripts/e2e-quiet.sh`, `scripts/e2e-engine.sh` | `scripts/ci-local.sh app-offscreen` (builds a debug bundle) | ≈ 10 s each after the bundle |
| Real search | every `gate` case of the owner's private cases file holds on the real index of their machine, through a release `seek-cli eval --real` with `SEEK_HOME` in a scratch directory; prints the per-category table and the tracked cases' ranks, redacted to case ids (a gate failure fails `test.sh all`) | anything in CI or on another machine (no cases file there: `SKIP` with the reason); cases that record activations (skipped, they would write frecency); the owner's config (`SEEK_HOME` makes the run use the default scope) | `scripts/test.sh` (`real()`), `core/Sources/seek-cli/Eval.swift` | `scripts/test.sh real` (also the last step of `all`) | ≈ 25 s |
| Performance | §10 percentiles on the 1.2 M reference corpus, in release | anything on a debug build or a shared runner | `core/Sources/seek-cli/main.swift` | `swift build -c release --package-path core && core/.build/release/seek-cli bench --entries 1200000` | ≈ 1 min per run |

Runtimes are wall-clock on `[M2Max]` while another workload held five or more cores (load average
8–14); an idle machine is faster. The fast loop is the one to run after every edit; the rest before
a commit (AGENTS.md).

## Determinism rules

Every test answers the same on every machine, every run:

- **Seeded randomness.** Generators use `SeededRandom` (SplitMix64) with a seed written in the test.
  Property and fuzz tests run a fixed list of seeds (`propertySeeds`), print the seed in every
  failure message with the command that re-runs it, and `SEEK_PROPERTY_SEED=<n>` runs only that seed.
- **Injected clocks.** The Engine takes `clock:` (the relevance runner fixes it at 1,800,000,000 s);
  row dates take `now`; the catalog takes the preferred languages. Nothing reads the wall clock or
  the locale to decide an answer.
- **Temporary directories.** Every test that touches a file writes its own tree under the system
  temp directory and points `SEEK_HOME` there (`TempTree` in `core/Tests/SeekTestSupport/Support.swift`;
  a process-wide fallback temp `SEEK_HOME` is set the first time, so a test can never reach
  `~/Library/Caches/Seek`). Watcher tests use FSEvents on those trees only and poll with a deadline
  instead of sleeping.
- **No dependence on the machine.** Not on the home directory (the synthetic home is `/Users/user`;
  paths a test needs to exist are created in its temp tree), the installed apps (fake bundles are
  written; the only real one assumed is `Finder.app`, which every Mac has), the time zone, the
  locale, the network or a real `open`.
- **Shared support, no copies.** `SeekTestSupport` (core) and `SeekShellTestSupport` (app) hold the
  temp tree, the evaluation fixture, the fake-bundle writer, the seed helpers and the render-to-files
  helper; no test file carries its own copy of the corpus.

### What is not deterministic

- `testWatcherReflectsChanges` and the other FSEvents tests depend on the kernel's event delivery;
  they poll with deadlines (2 s for §10 #5, generous in debug), so they are bounded, not exact.
- `testQuickLookThumbnailsARealPNG` depends on the Quick Look service; it skips with the reason
  printed when the service returns nothing.
- Latency (`bench`) depends on load; every figure in `docs/BENCHMARKS.md` states the load.

## Test data

Every name in a fixture, a doc example or a test is invented. One vocabulary, defined once in
`core/Sources/SeekCore/Synthetic.swift` (`SyntheticTree`): a researcher's home `/Users/user` with a
paper library `~/Research/reference_library/<Topic>/<Subtopic>/Author_Year_Title.pdf` (earth- and
ocean-science topics, invented surnames), code under `~/Projects/<group>/<project>`, dotfiles, and
apps under `/Applications` and `/System/Applications`. Public product names appear only where they
are functional (Safari, Visual Studio Code, Slack, Ghostty, Finder). The named entries the cases need
(`SyntheticTree.named`) carry the properties the tests rely on:

| Property | Named entries |
|---|---|
| a transposition typo target and a substitution near-namesake | `Tavrin_2018_…` (query `tarvin`) and `Garvin_*` |
| several papers by one author, other years, extracted figures holding the name, a commentary naming the author | `Tavrin_2015/2016/2018_…`, `_all_extracted/Tavrin_2018_…__p03_fig1.png`, `Pellam_2018_…_Tavrin-Commentary.pdf` |
| precomposed and decomposed names, an accented author with an unaccented spelling elsewhere | `D\u00F6rrfeld_2010_…`, `Do\u0308rrfeld_2015_…`, `Dorrfeld_Lab_Visit_Notes.txt` |
| dropped tokens | `Halberg_2026_Sediment-Flux-Steering.pdf` (query `halberg et al 2026`) |
| initials that scatter through a near-name | `Corsten_*` against `Corstner_2014_Algae-Networks.pdf` |
| a deep path and a shallow paper with the same word | `Ruzanski_2025_…` against its notes and figures |
| an app whose display name differs from its file name | the fake bundles of `AppCatalogTests`; `PolyGlyph.app` (`pg`, camel case) |
| a long prose name against a short one | a 105-byte note and `expired-permit-scan.png` |
| the known weaknesses | `Brask_2025_…` with a session log and a shallow folder of the same words |
| a four-word paper against a folder and 10–13-word notes holding the same two words, one of them `velkner et al 2023` literally (§5.10, §5.11; the private R6/R7 shape) | `Velkner_2023_Shelf-Collapse.pdf` and the `2023 … velkner …` notes |
| a two-character token that is the point of the query | `field_report_v2.pdf` / `field_report.pdf`, `ui-kit`, `go-notes.md` |

The shell's fixture (`app/Sources/SeekShell/FixtureEngine.swift`) repeats a few of these names, since
SeekShell may not import SeekCore (§2). **Privacy rule:** nothing in the repository may name a real
file, person, account or machine; `scripts/check-privacy.sh` enforces it (below). Real-index probes
live in a private cases file outside the repository.

### Private real-index cases

`seek-cli eval --real` and `scripts/e2e-real.sh` read a cases file in the same format as the built-in
one, by default `~/.config/seek/eval-cases.json` (override: `--cases <file>`, or `SEEK_EVAL_CASES` for
the script). It is the owner's, created by hand, never tracked and never written by a tool or a test;
without it `e2e-real.sh` prints `SKIP` with the reason and exits 0. Format:

```json
{"version": 1, "cases": [
  {"id": "R1", "category": "exact-words", "severity": "gate", "query": "<words>",
   "expect": {"path": "~/<path of the file>", "within": 1}},
  {"id": "R2", "category": "known-weakness", "severity": "tracked", "query": "<words>",
   "expect": {"title": "<file name>", "within": 3}}
]}
```

Run it with `SEEK_HOME` at a scratch directory (`SEEK_HOME=<scratch> seek-cli eval --real`), because
building the index writes its snapshot there — or let `scripts/test.sh real` do both (release build,
scratch home, `SEEK_EVAL_CASES` honoured). Under `--real` the report is **redacted**: case ids,
categories (a category the file invented prints as `category-N`), ranks and counts — no query, path or
title, so the run can be pasted into an agent's transcript or a log. `--show-paths` prints them for the
owner's own terminal; `--redact` redacts any run (how `EvalCommandTests` pins the redaction on a temp
cases file and the synthetic corpus).

## Unit (core)

`swift test --package-path core --filter 'SeekAPITests|SeekCoreTests'` (or `scripts/test.sh fast`).

| File | Pins |
|---|---|
| `MatcherTests.swift` | §5 rules on hand-made corpora: word-start, whole-word and coverage scores, the structural floor, initials of consecutive words, typo-tier edits and their order, dropped tokens, app kind bonus and depth, long names, `titleMatches` in UTF-16 including decomposed names and emoji |
| `FoldTests.swift` | §3: precomposed, decomposed and unaccented spellings fold to the same bytes; offsets; tokens |
| `PropertyTests.swift` | see "Property" |
| `RelevanceTests.swift` | see "Relevance" |
| `ImportWallTests.swift` | §2: no AppKit/SwiftUI/Cocoa under `core/`, with its pattern driven red |
| `SnapshotTests.swift` | `testSnapshotCorruption` (§6.5: truncation at 20 offsets, flipped bytes in each region, a future version, a corrupt file through the store → reason + rebuild); a valid checksum with out-of-bounds records is refused; round trip |
| `ConfigTests.swift` | `testConfigTolerance` (§7.3: malformed files and bad keys → defaults + a problem, bytes and mtime untouched), key semantics and `exclude` classification, `~` expansion, the default scope equals §6.1's, `SEEK_HOME` locations (§3), launch templates, `theme` ignored as an unknown key |
| `FrecencyTests.swift` | `testFrecencyTolerance` (§7.2: malformed and mode-000 files → empty + a problem, left as they were), atomic round trip dropping vanished paths, half-life and bonus arithmetic from the §5.6 formulas, the learned-candidate rule, bounds |
| `AppCatalogTests.swift` | `testCatalogEnumeratesFakeBundles` (§7.1) on fake bundles it writes: display name ≠ file name, localised by `.strings` and `.loctable`, nested, too deep, inside a bundle, no Info.plist, broken plist |
| `SeekAPITests/SeekAPITests.swift` | §4 JSON: round trip; JSON without `scope`, `tier`, `modified` decodes, and values without them encode exactly as before |

## Property

`core/Tests/SeekCoreTests/PropertyTests.swift`, seeds `1, 2, 3, 20261214`. Each property is a sentence
of the contract:

- token order carries no meaning (§5.1): a query and its reversed tokens give the same hits;
- folding is idempotent and spelling-blind (§3): `fold(fold(s)) = fold(s)`; NFC, NFD and case
  variants fold alike;
- `titleMatches` are in bounds and strictly ascending UTF-16 offsets (§4);
- determinism (§5.7): a query asked twice, and on a corpus built in a shuffled order, answers the same;
- a scope narrows and changes nothing else (§5.9): scoped strict hits are exactly the unscoped strict
  hits below the folder, in the same order;
- tiers never interleave (§5.3, §5.4): strict, then typo, then partial — and the generator is checked
  to reach the typo tier;
- frecency never lifts a non-match (§5.6), checked over every hit with real files on disk;
- the index equals a fresh walk after random operations (§6.4, §6.6):
  `IndexEquivalenceTests.testIncrementalEqualsFreshWalk` (integration target, seeds
  `20261213` and `1`, plus `2` under the default scope).

## Relevance

The cases file is `RelevanceSuite.builtInJSON` in `core/Sources/SeekCore/RelevanceCases.swift`
(version 1). A case: `id`, `category`, `severity` (`gate` fails the run, `tracked` is reported only),
`query` or `queries`, optional `scope`, `limit` and `activations` (`[{path, query, count}]` recorded
on a fresh engine first), `expect` and a `note`. An expectation names a target (`path`, `title`,
`titlePrefix`, `titleContains`, `kind`) that must be within rank `within` (default 1), and may add
`tier`, `noHits`, `sameTopAs` / `sameHitsAs` (another case), `everyHitContains`, `wordStartsOnly` or
`deterministic`. The suite is validated on load (version, unique ids, one query, a checkable
expectation, references that exist).

`RelevanceEval.runSynthetic` builds the evaluation corpus (60,000 generated entries plus the named
ones, seed 12) and an Engine over it with a fixed clock and a temporary state directory; scoped cases
search the file generation (`docs/DECISIONS.md`, 2026-12-14). Every query runs twice; every scoped
hit must lie below the scope. The report prints one row per category (cases, gate pass, tracked pass,
ranked queries, top-1, top-3, MRR), the overall line, every failure with its top 3, and `PASS` or
`FAIL`. `RelevanceTests` also checks that every named path is in the corpus, that §12's ids and every
category have a case, and drives the runner and the validator red with deliberately wrong cases.

The metrics on 2026-12-14, after §5.10/§5.11 and learning across tiers: 59 cases, gate 58/58, tracked
0/1 (`K-2-cold`); top-1 0.796, top-3 1.000, MRR 0.886 over 54 ranked queries. Over the 43 queries
ranked before that change (the cold forms of `K-2` and `K-3`): top-1 0.767 → 0.767, top-3 0.977 →
1.000, MRR 0.857 → 0.864. A ranking change is judged by these numbers moving, case by case.
Cases that need a frecent path to exist on disk (a learned candidate outside every textual tier) are
Engine tests on a temp tree instead, because the evaluation corpus is not on disk
(`testLearnedCandidateInTheDroppedTierRanksFirst`).

## Robustness and fuzz

Seeded and bounded; each case asserts its own time bound in a debug build.

- **Snapshot bytes** (`RobustnessTests.testMutatedSnapshotsAreRefusedOrExact`, seeds 11–13, 180
  mutations): truncation at a random length, 1–8 flipped bytes, a spliced block of up to 512 bytes.
  Each load is refused with a reason, or loads exactly the written corpus; never a crash; < 2 s each.
- **Hostile queries** (`testHostileQueriesAnswerInBoundedTime`): 10,000 characters of one word,
  separators only, combining marks only, 5,000 tokens, whitespace, and random bytes decoded as UTF-8
  (invalid sequences arrive as U+FFFD). Every one answers, inside 5 s, with `titleMatches` inside the
  title.
- **Tolerant JSON**: config (`testConfigNeverCrashesAndReportsProblems`: anything that is not a JSON
  object carries a problem and keeps defaults), frecency (`testFrecencyNeverCrashesAndLeavesTheFile`:
  undecodable → empty plus a problem, the file left byte-identical), and in the app `history.json` and
  `state.json` (`StateFileRobustnessTests`). The mutator applies 1–4 byte edits to a valid file, or
  writes random bytes.

## Integration (core)

`swift test --package-path core --filter 'SeekCoreIntegrationTests|SeekCLITests'` (or
`scripts/ci-local.sh core-slow`).

| File | Pins |
|---|---|
| `WalkTests.swift` | `testWalkScope` (§6.1, §6.9, §6.10: every exclusion rule; excluded directories and bundles are entries, their contents are not; nested cloud roots walked once; links not followed), `testUnreadableReported` (§6.7, `chmod 000`), `testPartialGenerationsDuringFirstWalk` (§6.8), the printed scope |
| `IndexEquivalenceTests.swift` | `testIncrementalEqualsFreshWalk` (+ `…UnderDefaultScope`): random creates, deletes, renames, subtree moves, case-only and NFC↔NFD renames, mtime changes, excluded directories, bundles and links; events simulated as FSEvents reports them (coalesced, shuffled, duplicated); after every batch, every entry and every query answer equals a fresh walk's. `testSegmentsSearchAsOneCorpus` |
| `WatcherTests.swift` | `testWatcherReflectsChanges` (§6.6, §10 #5: within 2 s, prints change-to-searchable times), `testCaseOnlyRename`, `testRealEventsEqualFreshWalk`, `testResumeFromSnapshot` |
| `EngineTests.swift` | the Engine (§4): every app name findable, an `.app` the walk indexed appears once as `app`, `testAppsAnswerBeforeTheWalk` and `testStartReturnsWithAppsLoaded` (§6.8), the empty query, `testLearnedQueryPrefixRanksFirst`, bonus never adds a non-match, `testFrecentFileFoundOutsideTheTextualTopN` (§5.6), determinism with a fixed clock (§5.7), cancellation → nil, status, problems, `testCatalogRescansOnFSEvents` |
| `ScopeTests.swift` | `testScopelessResponsesAreUnchanged` (digests of the last ranking change's responses for 24 queries on today's corpus; a ranking decision regenerates them with `scripts/regen-scope-digests.sh <commit>` after committing, then amends); `SearchQuery.scope` on a temp tree (§5.9); `testTierThroughTheEngine`; `modified` |
| `ReviewFindingsTests.swift` | the M5 review findings, each written red first: a denied root stays in the scope and is reported (§6.7); an NFC→NFD rename leaves no phantom (§6.6); paths past 1,024 bytes are indexed and kept by events, and `EMFILE` is reported; 4,000 created directories in one batch (§10 #5; the release figure is `swift test -c release -Xswiftc -enable-testing --package-path core --filter ReviewFindingsTests/testBatch`); a root of `/` on the functions; a rebuild never blocks `recordActivation`; names that fold to nothing (§3); `titleMatches` for invalid UTF-8 (§4); an entry without a type (§6.2) |
| `RobustnessTests.swift` | see "Robustness and fuzz" |
| `SeekCLITests/ImportTests.swift` | `seek-cli import vicinae` (§9): the merge on a fixture; the built binary with a temp `SEEK_HOME` — dry run writes nothing, a running instance is refused, the Vicinae file's bytes and mtime unchanged |
| `SeekCLITests/EvalCommandTests.swift` | `seek-cli eval` (§9): built-in suite exits 0 with a decodable JSON report and writes nothing; a failing gate case exits 1; a missing or invalid cases file exits 2 with the reason |

## Environment variables

| Variable | Effect |
|---|---|
| `SEEK_HOME` | One directory for every state file (§3), including the control socket `ctl.sock` and the null-open record `seek-actions.jsonl`. Always a temp dir in tests. Keep it short: a socket path holds 104 bytes. |
| `SEEK_QUIET=1` | No window is ordered front or made key, no status item, **no global hotkey registered**. `--ctl toggle` flips the panel's shown state without putting it on screen. |
| `SEEK_NULL_OPEN=1` | Open, reveal and copy-path append `{"action":…,"path":…}` lines to `$SEEK_HOME/seek-actions.jsonl` instead of acting; the action menu's terminal/editor append `{"action":"launch","argv":[…]}`, Open With `{"action":"openWith","path","app"}`, the copy variants `{"action":"copy","text"}`. |
| `SEEK_ENGINE=fixture` | The app runs on `FixtureEngine` instead of the real `Engine` (shell-only e2e). `--render` always uses the fixture. |
| `SEEK_INSTALL_DIR` | `scripts/install.sh` target folder (default `~/Applications`). Agents always point it into a scratch directory. |
| `SEEK_SIGN_IDENTITY` | Codesigning identity for `bundle.sh` / `install.sh`; `-` forces ad hoc. Agents always set `-` and never let `install.sh` look in the keychain. |

The hotkey, font and `maxResults` come from `$SEEK_HOME/config.json` (§7.3). The app writes its log
to `$SEEK_HOME/seek.log` (§8.11).


## UI offscreen (app)

`swift test --package-path app`.

| File | Pins |
|---|---|
| `ShellLogicTests.swift` | §8.4 key table (`KeyMapTests`: every binding, Tab / Shift-Tab / Backspace / ⌘Y, the chords left to the field, `--ctl key` names through the same function), hotkey parser against Carbon's `kVK_*` constants, `testSupersededSearchDiscarded` (§8.5; the fixture ignores cancellation so only the shell's discard can pass it), first row selected after every update, activation recorded before the opener runs (§8.6), dry run acts on nothing, footer presence, `~` abbreviation, the null-open record format |
| `LayoutTests.swift` | `testFooterNamesUnreadableRootsAndProblems` (§8.9: exact footer text for a ready index with unreadable roots and a config problem); `testLayoutPanel` (§8.2–8.3): nine visible of >9 hits in engine order, selected row, emphasised ranges equal `titleMatches`, footer only for non-ready status, panel attributes, and the selected row's pixel equal to the resolved accent colour; decomposed-Unicode emphasis; dark vs light |
| `MotionTests.swift` | §8.13 through a quiet `PanelController`: a selection move does no full reload and reconfigures exactly two cells; the highlight's frame equals the selected row's `rect(ofRow:)`; N rapid moves land on row N fully visible with only the first animated, with animations on and off; a snap cancels a running scroll and slide; Reduce Motion starts no animation; summon never animates |
| `PreviewTests.swift` | §8.14 from the layout file and PNG: pane frame right of the 760 pt list, panel width with and without the pane, file/folder/app text lines, the thumbnail's size and centre pixel (fixture colour) with a margin pixel that is not; live panel: holding ↓ requests one thumbnail, a 1 s thumbnail delays neither a move nor a query, no thumbnail for a dataless file, the cache, ⌘Y persisted in `state.json` and tolerant; one real Quick Look thumbnail of a generated PNG (skips with a printed reason if the service returns nothing) |
| `ActionMenuTests.swift` | §8.18: the action list per kind, the filter, the default and resolved argv templates, single-pass substitution, hostile paths through a real `Process` (`/usr/bin/touch` in a temp dir), program resolution; through a quiet panel: the menu's keys, Esc / ⌘K closing only the menu, ↩ recording exactly as a plain ↩, every file action's recorded plan, Open With ▸, Search in Folder as Tab, folder and app actions; `--ctl` cmd-k / filter / dry-run argv / activate over a socket |
| `TrashTests.swift` | §8.22: Move to Trash per kind; the confirmation level from `--render`; `↩`, `Esc`, Cancel; `⌘⌫` routing (and nothing when empty, hidden or inside the menu); every refusal; a vanished row dropped with a note; row removal and selection; a failure on the status line; `--ctl` cmd-backspace, dry run and the recorded trash. Fixture files are created in a temp home; no opener touches the real Trash (the real `recycle` is checklist item 18) |
| `DragTests.swift` | §8.19 seams without a drag session: file URL on a private named pasteboard, focus loss ignored during a drag, drop records and hides, cancel stays, the table's data source and the preview image share the seam |
| `PaletteTests.swift` | §8.20–8.21: `testRowDateFormatter`; dates, running dot, tier marks and title frames from the layout file; the live running provider; token roles; `testContrast` (prints each excluded pair's ratio); `testNoViewHardCodesAColour` with a red self-test; pixels of highlight, menu card, menu selection, dot and mark in both appearances; a render state's `theme` ignored; the menu's layout; Menlo everywhere (`testMonospacedFontLaysOutEverywhere`). `--render` draws in sRGB whatever display is attached, so the translucent `system` colours blend the same on every machine |
| `CentringTests.swift` | §8.2: the panel's screen frame is centred on the injected visible frame with the pane on, off, with zero rows, on an offset screen and after ⌘Y both ways; results changing never change its x or width; a 1,000 pt screen gives 760 pt without the pane |
| `FolderScopeTests.swift` | §8.15 through the controller on the fixture engine (which honours `scope`): Tab on a folder lists it and typing searches inside only, deeper Tab, Shift-Tab and empty-field Backspace pop, Tab on a file → its folder, on an app → nothing, hiding clears; `key tab` / `shift-tab` / `backspace` over the socket; the chip's text, tooltip, frame and placeholder; §8.16 the "Recent" label only for an empty unscoped box with history |
| `RobustnessTests.swift` | `StateFileRobustnessTests`: seeded mutations of `history.json` and `state.json` (byte flips, deletions, insertions, truncation, random bytes) → no crash; undecodable → nothing plus a "malformed" problem; the file left byte-identical |
| `HistoryTests.swift` | §8.17: every `HistoryRecall` transition; order, de-duplication, cap 200; ↑ / ↓ / ⌃ chords / typing / Tab / ↩ through the panel; what is remembered (not dry runs, not empty text); `history.json` round trip, mode 0600, malformed and unreadable files → empty plus a problem, left as they were; Clear Search History over `--ctl menu` |
| `ControlTests.swift` | `--ctl` over a real socket in a temp `SEEK_HOME` against an in-process quiet shell |
| `IntegrationTests.swift` | M4 seams, in-process quiet shell over a real socket: `testStaleSocketDoesNotBlockLaunch` (§8.12), `testMenuAndFooterNameUnreadableRootsAndProblems` (§8.8–8.9, exact menu titles and footer text from a fixture status), `testFullDiskAccessGrantRebuildsOnce` (§8.9, injected probe), `testToggleReportsSummonTime` (§10 #4), `testMenuActionsThroughTheNullOpener` (Open Config creates the defaults only when absent, never overwrites; Privacy-pane URL recorded; Launch at Login and Quit refused from `--ctl`), `testEngineStartsAfterLaunchAndStopsOnQuit`, `testFullDiskAccessProbe`, `testLogIsSizeCapped` (§8.11), `testUnparsableHotkeyIsReportedAsAProblem` and `testFailedHotkeyRegistrationIsAProblem` (§8.8: menu, footer, `--ctl status`) |

### `--render`

```sh
Seek --render panel --state '<json>' --out panel.png [--layout panel.json]
```

`--state` (every key optional):
`{"query":"e","selected":2,"appearance":"dark","font":"Menlo","status":{"state":"scanning","fileCount":1234,"unreadableRoots":["/Users/me/Documents"]},"problems":["config …: invalid value for maxResults"],"preview":false,"scopes":["~/Documents/Papers"],"recent":["Safari","notes.md"]}`
— `preview` defaults to on (the app's default); `scopes` are entered in order (outermost first);
`running` (bundle ids shown as running), `tiers` (`{"Safari":"typo"}`),
`now` (seconds since 1970 for row dates; default the fixture's reference time) and `menu`
(`{"filter":"copy","selected":1,"openWith":false}` opens the ⌘K menu on the selected row) are optional
too. `screen` is the visible frame (`{"x","y","width","height"}`, Cocoa points) the panel is centred on
(default 1440 × 875 at the origin); `recent` names fixture titles the engine reports as recent for an empty box. The preview pane uses
`FixturePreviewSource` with no rest delay, so a render never calls Quick Look.

The process sets activation policy `.prohibited`, builds the real `PanelController` against a
`FixtureEngine` in quiet mode, renders the content view with `cacheDisplay`, converts it to sRGB,
writes the files and exits. The panel window exists (AppKit lays out nothing without one) but is
never ordered onto a screen.

Layout file, all frames in top-left-origin points of the panel: `panel`, `scale` (pixels per point
in the PNG), `style` (borderless, nonactivating, floating, allSpaces, fullScreenAuxiliary,
cornerRadius, panelInstances), `field` (frame, text, font), `totalHits`, `visibleRowCount`,
`selectedRow`, `rows[]` (index, frame, title, subtitle, kind, `emphasized` as UTF-16
`[location, length]` read back from the drawn label, selected), `highlight` (the sliding selection
view's frame, absent with no selection; animations are off, so it is the final frame), `footer` (absent when hidden),
`previewOn`, `preview` (absent when not drawn: `frame`, `thumbnail` {frame of the image box,
imageWidth, imageHeight, isThumbnail}, `name`, `details` and `children` as {frame, lines}), `scope`
(the chip: frame, text, path, tooltip, depth), `recentLabel` (frame, text), `field.placeholder`,
`menu` (frame, header, filter, depth, selected, items with frames), per row `titleFrame`, `kindFrame`,
`date`/`dateFrame`, `running`/`runningFrame`, `tierMark`/`tierMarkFrame`; `tokens` (every
token resolved); `texts` (every visible text element: name, text, frame, font family, line height,
intrinsic width); `window` (the panel's frame on the screen) and `screen` (the visible frame it was centred on), `colors` (text, secondaryText, selection, selectedText resolved in the rendered appearance;
`backgroundSample` read from the PNG).

Known offscreen differences: the vibrancy background renders as a flat grey (nothing behind it to
blur), and icons are kind placeholders (`--render` never loads icons from disk, so the image does
not depend on the machine).

### `--ctl`

```sh
Seek --ctl status                 # engine status, shown, quiet, hotkey note, panelInstances, visibleWindows, menu titles, fullDiskAccess, problems, scopes, historyMode, preview
Seek --ctl query <text…>          # types into the field, waits, returns {"query","selected","shown","scopes","historyMode","preview","hits":[…]}
Seek --ctl key <name>             # down up ctrl-n ctrl-j ctrl-p ctrl-k return cmd-return cmd-c escape tab shift-tab backspace cmd-y cmd-k
                                  # waits for the search the key started; replies like query, plus action/path
Seek --ctl activate [--dry-run]   # opens the selected row (recorded under SEEK_NULL_OPEN); dry run acts on nothing
                                  # with the ⌘K menu open: runs its selected action; replies with argv / text / app
                                  # (query <text> with the menu open sets its filter; replies carry "menu")
Seek --ctl toggle                 # show/hide; under SEEK_QUIET only the state flips; a show reports summonMs (§10 #4)
Seek --ctl menu <title>           # a status-item action: "Rebuild Index", "Open Config", "Clear Search History", "Grant Full Disk Access…"
                                  # (Launch at Login and Quit Seek are refused); under SEEK_NULL_OPEN opens are recorded
```

`key` names go through the same `KeyMap` function a real keystroke does. `key backspace` with text
deletes the last character, as the field would; in an empty field with a scope it pops the scope. A reply starting `error:`
exits 1; no running instance exits 1 with "Seek is not running".


## End to end, hidden

### `scripts/e2e-quiet.sh`

Launches `dist/Seek.app/Contents/MacOS/Seek` (or the binary given as `$1`) with `SEEK_QUIET=1
SEEK_NULL_OPEN=1 SEEK_ENGINE=fixture` and a `mktemp -d` `SEEK_HOME`, drives `query a` → `key down` → `activate
--dry-run` → `activate`, and asserts the recorded line names the fixture's second hit; asks the
window server (`scripts/onscreen-windows.swift`, `CGWindowListCopyWindowInfo`) that the process has
zero on-screen windows while the panel is shown; checks the panel was created once across toggles
and that a second launch toggles the first and exits (§8.7). It kills only the PIDs it started and
removes its temp dir. Prints `e2e-quiet: OK …` or `e2e-quiet: FAIL: …` with the app log.

### `scripts/e2e-engine.sh` — the real engine on a temp tree

Every launch in this and the next script is the binary run directly as a child of the shell
(`dist/Seek.app/Contents/MacOS/Seek &`), never `open`: launched by `open`, the app becomes its own
TCC subject and macOS could put a permission prompt on the user's screen; as a child it inherits the
shell's access.

A `mktemp -d` base holds `h/` (`SEEK_HOME`) and `t/` (the tree; `config.json` sets `roots` to it).
Plants a stale `ctl.sock` (bound, never listened on), launches with `SEEK_QUIET=1 SEEK_NULL_OPEN=1`,
waits for `ready`, and asserts: 124 files counted, no problems; `query quokka` ranks
`quokka.txt` in the tree's `docs` folder, then `archive/2019/quokka-field-survey-notes.txt`; `key down` → `activate
--dry-run` records nothing → `activate` records the second file and writes `frecency.json`; `query
quokka` now ranks it first; a file created in the tree answers `query wombat` within 2 s (prints the
time); `query burrow` → `key tab` scopes to the folder with an empty field and lists `burrow/sub`
then `burrow/numbat-inside.txt`, `query numbat` returns only the file inside, `key shift-tab` pops
(§8.15); `history.json` holds exactly `quokka`; `menu "Grant Full Disk Access…"` records the
Privacy-pane URL; §8.18: `key cmd-k` on the top `quokka` hit, `query terminal` filters to "Open Folder in
Terminal", `activate --dry-run` reports the default terminal argv (Ghostty's when
`/Applications/Ghostty.app` exists, else Terminal.app's) and records nothing, `activate` records that
argv as a `launch` line and hides; §8.22: `query numbat outside` → `key cmd-backspace` opens the
confirmation (Move to Trash, Cancel), `activate --dry-run` names `archive/numbat-outside.txt` and
records nothing, `activate` records `{"action":"trash","path":…}`, keeps the panel shown, drops the
row, and the file is still there (the null opener touches nothing); SIGTERM quits with the socket removed and `index.snapshot` written; after relaunch
`lastFullScan` is unchanged (no walk) and both answers hold, and `key up` in an empty box enters
history mode with `quokka` searched, `key down` restores the empty draft (§8.17); `seek.log` has an
`index: ready` line and contains neither query nor any tree path.
Prints `e2e-engine: OK …` or `e2e-engine: FAIL: …` with the app log.

### `scripts/e2e-real.sh` — the owner's home directory, and the quiet-mode numbers

```sh
SEEK_HOME=<scratch dir> scripts/e2e-real.sh
```

Owner only. Needs the private cases file (above); without it, `SKIP` and exit 0. Refuses without
`SEEK_HOME` or with one of Seek's real state folders. Default roots (the home directory); only the
snapshot and logs are written, into `SEEK_HOME`; nothing is activated. Asks every case with a
`query` and an `expect.path` through `--ctl query` and fails on a `gate` case outside its `within`;
prints case numbers, never the queries. `--ctl status` must be `ready` (prints the counts). Then
(skip with `MEASURE=0`): 50 summons via `--ctl toggle`, printing p50/p95/max of `summonMs` — handler
to just before `orderFront`, because quiet mode never orders a window front — and the process's CPU
time over 60 s idle with the panel hidden, and its resident size. Finally `seek.log` must contain none
of the queries. Figures go to `docs/BENCHMARKS.md`, labelled quiet-mode.

## Performance

`swift build -c release --package-path core && core/.build/release/seek-cli bench --entries 1200000`,
plus `--delta 20000` and `--engine` (with `SEEK_HOME` at a scratch directory). Exits non-zero when a
§10 bar is missed; a missed bar is reported in `docs/BENCHMARKS.md` with the load, never relaxed.
Real-machine probes (read-only, never in a test): `SEEK_HOME=<scratch> seek-cli index --rebuild`,
`seek-cli query --timing <text>`, `seek-cli doctor`, `seek-cli bench --real`; `bench --entries 1200000
--save-snapshot` then `query --timing` measures §10 #2 and #7 at the reference size.

## Guards

Each prints one line, exits 0 clean / 1 violation / 2 cannot check, and has `--self-test`, which
plants each kind of violation in a temporary tree and must see red before CI trusts the guard.

| Guard | Fails when | Self-test |
|---|---|---|
| `scripts/check-privacy.sh` | a tracked or unignored file holds `/Users/<name>` (other than the placeholders `user`, `u`, `x`, `me`, …), an e-mail address, a code-signing team id, or any term of the untracked local denylist `.privacy-denylist` (one term per line, case-insensitive; listed in `.gitignore`; never scanned itself). `website/` sources are scanned; its ignored install and build output are not, and a term inside a lockfile's `integrity` hash is not a finding | home path, e-mail, two team-id forms, a denylist term and a home path in a website page red; placeholders, the denylist itself, ignored website output and a lockfile hash clean; no repository = 2 |
| `scripts/check-doc-paths.sh` | a backticked repository path in `AGENTS.md`, `README.md` or `docs/*.md` does not exist (placeholders with `<`, `*`, `{`, `$` are skipped) | clean tree green, planted missing path red, no tree = 2 |
| `scripts/icon.sh --check` | `website/public/mark.svg` is not the tile crop of `app/Resources/icon.svg` (§8.23). The app icon itself is checked where it is built: `scripts/icon.swift` exits 1, failing `scripts/bundle.sh`, unless a corner pixel is transparent and the tile, field, lens and caret pixels hold the scheme's colours | none of its own: a text comparison of a generated file |
| `scripts/check-frozen-interface.sh [base]` | `core/Sources/SeekAPI/SeekAPI.swift` changed since `base` (default `HEAD~1`, working tree included) without `docs/ARCHITECTURE.md` and `docs/DECISIONS.md` | interface alone red, without the decision log red, complete change green, bad base = 2 |
| `ImportWallTests.testImportWall` | a file under `core/` imports AppKit, SwiftUI or Cocoa | its regular expression is checked against planted import lines |

The denylist is the owner's: create `.privacy-denylist` at the repository root with the real names
that must never appear (it stays local; CI checks the generic patterns only).

## Website

`website/` has its own tests (2026-12-14), run by `scripts/ci-local.sh website` on Linux in CI:

| Layer | Command (in `website/`) | Proves |
|---|---|---|
| Unit | `npm run test:unit` | the demo matcher follows §3 and §5 on the G and K cases; its answers on the 3,000-entry sample equal `seek-cli query --sample` row by row for 50 relevance queries (`website/tests/unit/agreement.test.ts`); `website/scripts/extract.mjs` catches a key binding, config key, menu title or benchmark figure the site does not know |
| Browser, headless | `npm run build && npx playwright test` | the demo's first row and emphasised offsets equal the engine's; ↓/↑/⌃N/⌃P/⌃J/⌃K, Tab scope and its chip, ⇧Tab/⌫, ⌘K and its filter, ↩ learning and ↑ recall work; body text ≥ 4.5:1 in light and dark; a crawl of every page makes zero requests off localhost and finds no dead link or console error; keyboard-only use with a visible focus; reduced motion stops the slide |

Chromium runs headless only; no test opens a window. The sample and engine answers are regenerated
by `website/scripts/export-sample.sh` (its `--check` runs in `guards`, which has Swift); the
screenshots by `website/scripts/shots.sh` (hidden `--render`, an invented `HOME`).

## Coverage

`scripts/coverage.sh` runs both packages with `--enable-code-coverage` and prints line coverage per
source file and per target from `llvm-cov export`, then fails when a package is under its floor. The
floors are the measured value rounded down to the nearest 5 % — core 85 %, app 85 % — and are raised
only after a measurement. 2026-12-14: core 87.2 % of 6,088 lines (SeekCore 97.6 %, SeekAPI 100 %,
seek-cli 6.3 %: the CLI's tests run the binary as a separate process, whose profile is not collected),
app 89.6 % of 2,937 lines (SeekShell). Coverage is reported, not chased: a test without an assertion
that matters is not added to move it.

## CI

`.github/workflows/ci.yml`, one `scripts/ci-local.sh <job>` per job; what each job proves and what CI
cannot say is §13 of the contract.

### `scripts/bundle.sh`

Builds release and writes `dist/Seek.app` (`dev.seek.Seek`, version from `VERSION`, `LSUIElement`,
Documents/Desktop/Downloads usage strings) with `seek-cli` in `Contents/MacOS`. Signs with
`SEEK_SIGN_IDENTITY` (or `CSC_NAME`), hardened runtime, no network timestamp; without one, or with
`-`, it signs ad hoc and warns that TCC grants will not survive a rebuild. Agents run it ad hoc only.
It installs nothing.

### `scripts/install.sh`

`bundle.sh` with the resolved identity (`SEEK_SIGN_IDENTITY`, `CSC_NAME`, the single Developer ID
Application identity in the keychain, else ad hoc with the Full Disk Access warning), then copies the
bundle to `${SEEK_INSTALL_DIR:-~/Applications}/Seek.app`, verifies the signature, prints next steps
and stops — no launch, login item, hotkey, config or other-launcher change. Agents test it only as
`SEEK_INSTALL_DIR=<scratch> SEEK_SIGN_IDENTITY=- scripts/install.sh`: never a real identity, never
the keychain, never the real `~/Applications`.

## The owner's manual smoke checklist (not provable hidden)

These need a real screen, keyboard and focus, so no test covers them. The owner runs them by hand,
on the installed app (`scripts/install.sh`, then `open ~/Applications/Seek.app`); an agent never does.
Keep `tail -f ~/Library/Application\ Support/Seek/seek.log` open in a terminal.

1. **Hotkey fires.** The log shows `hotkey: option+space: registered` (or the OSStatus if taken).
   Press ⌥Space: the panel appears on the screen under the pointer.
2. **Latency.** Each summon logs `summon: N ms, handler to window ordered front`; read ten of them —
   the bar is 50 ms (§10 #4). The panel should feel instant; typing should never lag a keystroke.
3. **Focus.** The field has focus on summon; the app you were in stays frontmost (non-activating);
   `Esc` hides and returns typing to it; reopening shows an empty field; clicking another app hides
   the panel (focus-loss hide).
4. **Open / reveal / copy.** `↩` opens the selected app or file; `⌘↩` reveals it in Finder; `⌘C`
   copies its path (paste it somewhere). Arrows and ⌃N/⌃P/⌃J/⌃K move the selection.
5. **Frecency.** Open something found by a two-letter query; summon again, type the same two
   letters: it is first.
6. **Multi-display.** With the pointer on the second display, summon: the panel opens there.
7. **Full-screen Space.** Over a full-screen app, and on another desktop Space, summon: the panel
   appears over it without switching Space.
8. **Menu-bar item.** State and counts; with Full Disk Access off, the "Can't read …" line and the
   footer name the folders; **Grant Full Disk Access…** opens the Privacy pane; after switching Seek
   on, the next summon logs `full disk access: granted` and `index: rebuild (full disk access
   granted)`. **Open Config** creates and opens the config. **Launch at Login** ticks and unticks.
   **Quit Seek** quits (the log ends with `quit: engine stopped`).
9. **Smooth list (§8.13).** Type `e`, then tap ↓ a few times and hold ↓ / ⌃J: the highlight slides on
   taps, keeps pace with key repeat without trailing, the list glides when it scrolls, and `↩` while
   holding opens the row the highlight is on; trackpad scrolling is free and does not snap back;
   the panel grows and shrinks briefly as results change. With Reduce Motion on, all of it is instant.
10. **Your launcher still works.** ⌘Space still opens Vicinae throughout.
11. **Preview (§8.14).** Search a paper: the pane shows its first page after a moment, with kind,
    size, date and folder; the name wraps rather than overflowing. Hold ↓ through a list of PDFs: the
    highlight keeps pace and thumbnails appear only where you stop. A folder shows its item count and
    first entries; an app its icon and version. An online-only iCloud/OneDrive file shows metadata
    and no thumbnail, and does not start downloading. `⌘Y` hides the pane (the panel narrows to its
    old width) and the choice survives Quit and relaunch. Judge: thumbnail size and crispness on your
    display, the pane's typography, whether 300 pt is enough for long names, and whether the
    nine-row height with few results looks right. With the pane on, the panel is centred on the screen (also on a second
    display) and does not move sideways as you type; `⌘Y` narrows and re-centres it.
12. **Tab into a folder (§8.15).** Find a folder, `Tab`: a chip names it, the box empties and the
    list shows its contents (folders first, dot-files after the visible ones); type to search inside
    it; `Tab` on a sub-folder goes deeper; `Shift-Tab` and `⌫` in the empty box go back up; `Esc` and
    a new summon start unscoped. Hover the chip: the full path. `Tab` on a file scopes to its folder;
    on an app nothing happens.
13. **Recents (§8.16).** Summon with an empty box: a small "Recent" label over the items you opened.
14. **History (§8.17).** Open something found by typed text; summon, `↑`: that text is back and
    searched; `↑` again for older ones; `↓` past the newest returns to what you typed. `⌃P` at the top
    does nothing. Menu ▸ **Clear Search History** empties it (`↑` then does nothing).

15. **Actions (§8.18).** Select a file, `⌘K`: the card lists its actions; `↓`/`⌃J` move, type `term` to
    filter, `Esc` closes only the card. **Open Folder in Terminal** opens a new Ghostty window in the
    file's folder (or Terminal.app without Ghostty); **Open in Editor** opens a Ghostty window running
    `nvim` on the file — try it on a file whose name has spaces, an apostrophe and parentheses: nvim
    must open that exact file. **Open With ▸** lists the apps you expect, default first; pick one.
    **Copy Path with ~** and **Copy Name** paste what they say, and the panel stays. On a folder:
    **Open in Terminal**; on an app: **Copy Bundle Identifier**. Afterwards the item ranks higher.
16. **Drag out (§8.19).** Drag a PDF row into a Slack message or a mail draft: the drag shows the icon
    and name, the panel stays while you drag, the file attaches and the panel hides on drop. Drag the
    preview picture into a Finder window (it copies there). Start a drag and press `Esc` / drop it back
    on the panel: the panel stays open. Drag an app row into the Dock or a Finder window. A single
    click still selects and a double-click opens.
17. **Row details and font (§8.20, §8.21).** Running apps have a dot left of their icon, which
    appears and disappears as you launch and quit them while the panel is open. Files show `3h`,
    `2d`, `Nov 2026` at the right. Misspell a paper's author (swap two letters): its row shows a small dot on
    the icon's corner; `<author> et al <year>` shows a short dash on partial matches. Set
    `"font": "Menlo"`, quit and reopen: every text is in Menlo (field, rows, chip, preview, card,
    footer) with nothing cut off. Judge: the dot and mark sizes in light and dark mode.

18. **Move to Trash (§8.22) — the one real trash; no test does this.** Make a scratch file
    (`touch ~/Desktop/seek-trash-check.txt`), find it, `⌘⌫`: the card asks `Move
    “seek-trash-check.txt” to the Trash?` with Move to Trash selected and Cancel below; `Esc` backs
    out and nothing moves. `⌘⌫` again, `↩`: the row leaves at once, the panel stays, and the file is in
    the Trash. In Finder's Trash, right-click it: **Put Back** must be offered and return it to the
    Desktop (this is what `NSWorkspace.recycle` was chosen for; if Put Back is missing, report it). A
    folder's card says "the folder"; an app, your home folder and an indexed folder have no Move to
    Trash in `⌘K`.
