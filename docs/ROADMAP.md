# Roadmap

What Seek does today, and what is still open. The contract is `docs/ARCHITECTURE.md`; every decision
behind a line here is in `docs/DECISIONS.md`.

## What exists

**Scaffold.** Two SwiftPM packages; the frozen `SeekAPI` types (§4); the contract, decision log and
agent instructions.

**Matcher (M1).** Fold, tokens and word starts (§3); flat corpus storage with shared parent records
(§6.3); strict, typo and dropped-token tiers with a total order (§5); parallel top-K scan with
cancellation; `seek-cli bench`. The relevance cases G1–G15 plus X1–X8 pass on a 60,000-entry fixture;
§10 #1 is met at 1,200,000 entries (figures in `docs/BENCHMARKS.md`).

**Shell (S).** Panel, table, keys, opener, hotkey parser and Carbon registration, single instance,
status item (§8.1–8.8), on a fixture engine; `--render` with a layout file and `--ctl` over a socket,
hidden under `SEEK_QUIET=1` (§9); `scripts/bundle.sh` and `scripts/e2e-quiet.sh`. Not yet proved, and
left to the owner's manual check in `docs/TESTING.md`: the hotkey firing, focus behaviour of the live
panel, and the real opener.

**Index (M2).** Parallel names-only walk of the stated scope, symlinks not followed, devices not
crossed (§6.1–6.2, §6.7, §6.9–6.10); segmented immutable generations with incremental updates that
equal a fresh walk, pinned by a randomised property test (§6.4); checksummed, bounds-checked snapshot
(§6.5); FSEvents with resume from the stored event id (§6.6); `seek-cli index` and `query --timing`.
Measured on this machine: 611 k entries walked in 3.1 s, 27 ms from launch to first answer, a change
searchable in about 0.1 s (`docs/BENCHMARKS.md`). Known limit: a root created after launch is picked up
by Rebuild Index, not automatically.

**Engine (M3).** `Engine` implementing `SearchEngine`: apps and files in one search with tiers decided
together, one hit per path (§5.5); app catalog by enumeration with localised names (§7.1); frecency
with a 14-day half-life, query-prefix learning and frecent paths scored in full (§5.6, §7.2); tolerant
JSON config (§7.3); `seek-cli query`, `index`, `bench`, `doctor` (§9). The relevance cases run
through the Engine. On a private index, the author, author-year and app queries probed returned the
expected item first. Open ranking cases, recorded in `docs/DECISIONS.md` and tracked as relevance
cases `K-1` and `K-2`: an author-et-al-year query and an author-year query are outranked by a long
session-log name and a shallow folder that contain the words literally.

**Integration (M4).** The app runs on the real `Engine`; launch does not wait for the index and quit
writes the snapshot (§8.12); status menu, Full Disk Access detection with a rebuild on grant (§8.8,
§8.9); a log without queries or paths (§8.11); `seek-cli import vicinae`; `scripts/install.sh`,
`e2e-engine.sh`, `e2e-real.sh`. Proved hidden on this machine: a private author-year case at rank 1
through the bundled app, idle CPU 0.18 %, summon path 0.4 ms p95 excluding the window server. Not proved: the
hotkey and live panel (owner's checklist in `docs/TESTING.md`); `install.sh` with a real identity.

**Review findings (M5).** The core was reviewed by an agent that wrote none of it; all eleven findings
are fixed, each pinned by a test that failed first (`ReviewFindingsTests`, and two in the app's
`IntegrationTests`): a denied root is reported and stays in the scope, and a rebuild keeps answering
from the old index (§6.7, §7.3); renames are compared by bytes (§6.6); every walk error but "gone" is
reported and long paths are opened in pieces (§6.7); a batch of 4,000 new directories is searchable in
0.45 s (§10 #5); a root of `/`, names that fold to nothing, untyped entries and invalid UTF-8 titles
(§6.1, §6.2, §3, §4); hotkey problems are shown in the menu (§8.8). §10 #7 now names physical
footprint in the steady state as the measure: 133–143 MB on this machine's 611 k entries.

**Beta panel features (2026-12-13).** From beta use: a preview pane with Quick Look
thumbnails, toggled with ⌘Y (§8.14); Tab into a folder with a scope chip, Shift-Tab / Backspace to
leave, hidden entries listed last (§8.15, §5.9); a "Recent" label on the empty box (§8.16); shell-style
search history on ↑ / ↓ with Clear Search History (§8.17). Proved hidden by the layout file, pixel reads
and `--ctl` (`PreviewTests`, `FolderScopeTests`, `HistoryTests`, `scripts/e2e-engine.sh`). Not proved:
how the pane, chip and label look on a real display (owner's checklist items 11–14).

**Final beta pass (2026-12-14).** The panel is centred on the screen under the pointer at its
current width, which follows ⌘Y alone (§8.2, §8.14); ⌘K action menu with Open With, terminal and
editor argv templates (Ghostty defaults) and copy variants (§8.18); drag a row or the preview out as a
file (§8.19); running-app dot, relative dates and tier marks on rows (§8.20); a token-table palette,
contrast-tested, and any font family including monospaced (§8.21; the `tokyo-night` theme shipped in
this pass was withdrawn the same day — one system palette, no `theme` key). Proved hidden by
`CentringTests`, `ActionMenuTests`, `DragTests`, `PaletteTests.swift`, `testLaunchTemplates` and
`scripts/e2e-engine.sh`. Not proved: the real drag gesture, a real Ghostty/Terminal/editor launch and
the dot and mark sizes by eye (owner's checklist items 15–17).

**Testing suite (2026-12-14).** Personal fixtures and examples replaced by one invented vocabulary;
a declarative relevance evaluation (`RelevanceTests`, `seek-cli eval`, private `--real` cases);
seeded property and fuzz tests; test targets split by cost with shared support targets;
`scripts/test.sh`, `scripts/coverage.sh` (floors 85 % / 85 %), privacy, doc-path and
frozen-interface guards with self-tests; CI (`.github/workflows/ci.yml`, §13), every job runnable
through `scripts/ci-local.sh`. Not proved: the workflow on GitHub's runners (it has never run there);
§10 #1 on the new corpus on an idle machine (`docs/BENCHMARKS.md`).

**Ranking: short tokens, specificity, learning across tiers (2026-12-14).** A missed one- or
two-character token no longer hides an otherwise complete match (§5.10); among names matching two or
more tokens the one that is mostly the query ranks higher (§5.11); the learned candidate is rank 1 in
whatever tier it matches, and a typo's correction reaches what was learned under the right spelling
(§5.6). `K-1` and the restated `K-2`, `K-3` are gate cases; the private `R6` reaches its target
(rank 10 → 3). Proved by `RelevanceTests` (58/58 gate), the new `MatcherTests` and
`testLearnedCandidateInTheDroppedTierRanksFirst`, and `scripts/test.sh real`.

**Real-search layer (2026-12-14).** `scripts/test.sh real`, the last step of `scripts/test.sh all`:
the owner's private cases file against the real index in release, scratch `SEEK_HOME`, report
redacted to case ids (`seek-cli eval --real`; `--show-paths` opts out). Proved by
`EvalCommandTests` (redaction on a temp cases file, the SKIP path) and by the owner's run (20/20 gate
cases). Not proved: anything in CI, which has no cases file.

**Move to Trash (2026-12-14).** ⌘K ▸ Move to Trash for files and folders, and ⌘⌫, open one
confirmation level; ↩ moves the item to the Trash through `NSWorkspace.recycle`, the row leaves and
the panel stays (§8.22; §1 and §8.10 narrowed). Proved by `TrashTests` and `scripts/e2e-engine.sh`,
all through the null opener. Not proved: the real move and Put Back (owner's checklist item 18).

## What is next

### Beta (owner's hands-on check)

- **The checklist in `docs/TESTING.md`** (items 1–17) — the hotkey firing, live summon time, focus,
  open / reveal / copy, multi-display and full-screen Spaces have never been exercised on a visible
  screen. Done when the owner has run it and the misses are listed here.
- **Open ranking case** — `K-2-cold`: cold, a shallow folder whose name holds the same two words as
  a third of it outranks the paper whose name they are two fifths of (§5.11 cannot separate them; one
  activation does, `K-2`). Done when a signal that tells them apart without a word list passes it
  with every gate case holding, or beta use shows one activation is enough. The private `R7` reaches
  rank 111 cold (108 sentence-like names hold all four words) and rank 1 after one activation on its
  synthetic twin (`SH-2`); same criterion.
- **Online-only cloud folders report as unreadable** (the provider returns EDEADLK on listing).
  Done when it is known whether they list once downloaded.

Phases are built in order. A phase is done when every "Done when" line is proved by a command and its printed output.

### Later (not scheduled)

- Path-anchored tokens (`projects/docs`); System Settings panes; a signed, notarised release.
