# Benchmarks

Measured numbers for the bars in `docs/ARCHITECTURE.md` §10; the bars themselves live there and only
there. Every figure below carries its machine tag, command, date and commit, and is pasted from the
command's output, never retyped from memory.

Provenance: `[M2Max]` = Apple M2 Max (8P+4E), 32 GB, macOS 15.7.3; Swift 6.2.4 (Xcode 26.3),
release build. Measurements were taken on a working machine with other programs running (load
average stated per run); nothing was stopped for them.

**Vocabulary change, 2026-12-14.** The synthetic corpus and the 64-query set were renamed into an
invented vocabulary (docs/DECISIONS.md, "consistency pass"). The shape is unchanged (1,200,000
entries, 86,311 parents, mean path 83.0 bytes, against 86,298 and 83.2 before), but every figure dated
before 2026-12-14 was measured on the previous names; the 2026-12-14 section below re-measures the
three reference rows on the new corpus, side by side with the previous commit under the same load.

## §10 #1 — search latency, query lengths 1–20, reference corpus

Command (from the repository root):

```sh
swift build -c release --package-path core && core/.build/release/seek-cli bench --entries 1200000
```

Corpus: `SyntheticTree`, seed 20261213 — 1,200,000 entries, 86,298 distinct parent directories, mean
path 83.2 bytes (the reference corpus of §10 asks for ≈ 80). Query set: 64 fixed queries covering every
length bucket, with hits, misses, multi-token, typo-tier (`grosmark`, `seabrds`, `sediment transprt`)
and dropped-token (`hualing et al 2021`) cases; one warm-up then 10 timed runs each. Times are the full
`Corpus.search` call: all tiers, top-50 selection and `SearchHit` construction with `titleMatches`.

2026-12-13, commit `ad8f230`, `[M2Max]`:

```
corpus: 1200000 entries (86298 distinct parent directories), mean path 83.2 bytes, built in 3.17 s (seed 20261213)
bar (§10 #1): p50 <= 8 ms, p95 <= 25 ms for every query length 1-20
length   queries  samples   p50 ms   p95 ms   max ms  verdict
1             10      100     2.92     4.31     4.50  ok
2             10      100     2.99     3.88     4.23  ok
3             10      100     4.46     6.57     6.79  ok
4             10      100     4.11     5.75     6.17  ok
5-8            9       90     2.71     4.50     4.98  ok
9-20          15      150     4.39    12.59    13.19  ok
all           64      640     3.28     6.48    13.19  ok
PASS
```

A second run at the same commit a minute later printed overall p50 3.39 ms, p95 6.43 ms, max 13.05 ms.
The slowest bucket (9–20, p95 12.6 ms) was driven by its two-word typo query and `lua telescope`: a
strict pass that finds nothing followed by the typo pass.

M1 estimated ≈ 216 MB of buffers for this corpus from the record widths; §10 #7 below measures it.

### Re-measured on the invented vocabulary (2026-12-14)

Same commands, release build, `[M2Max]`, **under heavy load**: another user's simulation was running on
five or more cores the whole time (load average 8.2–14.5, against 2.3–3.6 for the rows above). To
separate the load from the change, each command was run on this tree and on the previous commit
(`54bfcfa`, old vocabulary) back to back, alternating. The `all` rows:

| Command | This tree (p50 / p95 / max ms) | Previous commit, same load | Verdict printed |
|---|---|---|---|
| `bench --entries 1200000`, run 1 | 5.67 / 12.50 / 24.25 | 5.53 / 11.08 / 21.21 | both FAIL (rows below) |
| `bench --entries 1200000`, run 2 | 5.78 / 11.83 / 23.42 | 5.57 / 11.08 / 23.59 | both FAIL |
| `bench --entries 1200000 --delta 20000` | 6.09 / 12.71 / 24.59 | 6.23 / 12.71 / 24.00 | both FAIL |
| `bench --entries 1200000 --engine` | 6.08 / 13.13 / 22.21 | 6.14 / 11.45 / 24.55 | both FAIL |

**§10 #1 missed under this load, on both trees** — reported, not relaxed. The rows that missed:

```
this tree, plain run 2:   3      10  100  8.20 10.32 10.87  MISSED   in ~  64  640  9.85 17.05 27.56  MISSED
previous,  plain run 2:   3      10  100  7.64 10.85 11.31  ok       in ~  64  640  9.98 14.85 29.67  MISSED
this tree, --delta:       3      10  100  8.41 11.29 11.75  MISSED   9-20  15  150  8.42 21.02 24.59  MISSED
previous,  --delta:       3      10  100  8.21 11.89 12.20  MISSED   9-20  15  150  8.29 22.09 24.00  MISSED
this tree, --engine:      3      10  100  9.65 13.43 17.88  MISSED   in ~  64  640  8.84 16.43 26.23  MISSED
previous,  --engine:      (3: ok)                                    in ~  64  640  9.60 15.45 28.03  MISSED
```

Read: the previous commit misses the same bars under the same load (`in ~` max, the 3-character
p50, 9–20 under a delta), and the `all` rows of the two trees are within the run-to-run spread, so the
vocabulary change did not move latency measurably. The bucket-3 p50 (8.2–9.7 ms) sits just over the
8 ms bar on both; its queries changed with the vocabulary (`ice`, `map`, `gis` replace three-letter
pieces of the old names). A re-run on an idle machine is owed before §10 #1 can be called met again
on the new corpus; until then the 2026-12-13 figures above are the last idle measurement.

### With a delta (§6.6)

`bench --delta 20000` kills 20,000 random base entries and searches a second, 20,000-entry delta
segment as one generation (`matchSegments`) — the largest delta the store keeps before compacting.
2026-12-13, commit `08ace9c`, `[M2Max]`, load average 2.3–3.2:

```
delta: 20000 base entries dead, 20000 entries in a delta segment; searched as one generation of 1200000
length   queries  samples   p50 ms   p95 ms   max ms  verdict
1             10      100     3.17     4.59     4.70  ok
2             10      100     3.16     4.18     4.32  ok
3             10      100     4.76     7.36     7.50  ok
4             10      100     4.53     7.09    25.77  ok
5-8            9       90     3.29     5.81     6.15  ok
9-20          15      150     5.67    15.06    15.76  ok
all           64      640     3.60     8.13    25.77  ok
PASS
```

The same commit's plain gate (`bench --entries 1200000`) printed `all 64 640 3.30 6.47 13.00 ok PASS`,
so the delta costs ≈ 0.3 ms at p50 and 1.7 ms at p95 overall. The single 25.8 ms sample (bucket 4) is
one outlier of 100; that bucket's p95 is 7.1 ms.

### On the real index

`SEEK_HOME=<scratch> seek-cli bench --real` (the snapshot from §10 #3 below; 611,161 entries, 62,119
parents, mean path 104.7 bytes), same commit and date:

```
1             10      100     1.41     1.62     1.75  ok
2             10      100     1.21     1.53     1.59  ok
3             10      100     2.50     3.36     3.49  ok
4             10      100     2.58     3.35     3.39  ok
5-8            9       90     1.93     3.82     4.19  ok
9-20          15      150     3.92     7.17     7.78  ok
all           64      640     2.01     5.93     7.78  ok
PASS
```

### Through the Engine (M3)

`SEEK_HOME=<scratch> seek-cli bench --entries 1200000 --engine`: the same corpus and queries, each search
a full `Engine.search` — the file segment (1,199,862 entries with the corpus's 138 apps moved out), the
138 apps as the app segment, and 2,000 frecent files scored whole in every search (§5.6), then dedupe,
bonus, learned-item lift and `SearchHit` construction. 2026-12-13, commit `e3c660f`, `[M2Max]`, load
average 2.8–3.3:

```
through the Engine: 138 apps as the app segment, 2000 frecent paths scored directly (§5.6)
bar (§10 #1): p50 <= 8 ms, p95 <= 25 ms for every query length 1-20
length   queries  samples   p50 ms   p95 ms   max ms  verdict
1             10      100     3.61     5.74     5.94  ok
2             10      100     3.55     4.98     5.13  ok
3             10      100     4.75     6.94     7.11  ok
4             10      100     4.30     6.13     6.78  ok
5-8            9       90     3.03     4.91     5.28  ok
9-20          15      150     4.60    13.34    14.01  ok
all           64      640     3.86     6.84    14.01  ok
PASS
```

The plain gate at the same commit, a minute earlier: `all 64 640 3.38 6.60 13.52 ok PASS` — the Engine
costs ≈ 0.5 ms at p50 and 0.25 ms at p95 overall. **Bar met.**

### Inside a folder (§5.9)

The same command also prints the 64 queries scoped to the synthetic home directory (`in ~`: 1,199,862
of 1,200,000 entries are below it, so the narrowing pass builds the largest live list) and to the paper
library (`in lib`: 398,182 entries). Times are `Generation.search` with the scope as the index spells
it — the narrowing pass, all tiers and `SearchHit` construction; the Engine adds one `open` +
`F_GETPATH`. 2026-12-13, the commit that adds §5.9, `[M2Max]`:

```
all           64      640     3.54     6.63    13.78  ok
in ~          64      640     6.80     9.92    30.89  ok
in lib        64      640     4.26    12.61    17.45  ok
PASS
```

With `--delta 20000`: `all 3.74 / 8.33`, `in ~ 7.41 / 11.98`, `in lib 4.91 / 14.41` (p50 / p95 ms,
PASS); with `--engine` (scoped rows still through the generation): `in ~ 6.38 / 9.46`, `in lib
4.29 / 12.64`, PASS. The narrowing pass alone, measured in a release test build: 2.9 ms for `~`,
1.6 ms for the library. A first, sequential version measured `in ~` p50 11.09 ms and `in lib` max
76 ms (§10 #1 missed) and was replaced. **Bar met**; `in ~` under a delta has the least headroom of
any row (0.6 ms at p50).

On a private index (`SEEK_HOME=<scratch>`, 611,764 entries): `query --scope <paper library> ""`
answered in 0.93 ms (15 children), one author query in that scope in 0.95 ms, a `.git` folder listed
from disk in 1.29 ms, `~/Library` (101 children, from disk) in 11.13 ms.

### After §5.10, §5.11 and learning across tiers (2026-12-14)

Same three commands, release build, `[M2Max]`, again **under heavy load** (load average 10.3–17.7
throughout; another workload held most cores). Each command ran on this tree and on the previous
commit's binary (`91b0eb1`, built before the change) back to back, alternating which went first,
three rounds each. The `all` rows, p50 / p95 / max ms:

| Command | Round | This tree | Previous commit | Load (1 min, this tree / previous) |
|---|---|---|---|---|
| `bench --entries 1200000` | 1 | 7.14 / 15.84 / 30.77 | 5.77 / 12.24 / 21.69 | 14.93 / 16.37 |
| | 2 | 6.14 / 13.23 / 24.35 | 5.65 / 12.69 / 32.10 | 16.55 / 16.35 |
| | 3 | 6.26 / 12.67 / 27.34 | 6.74 / 16.07 / 86.20 | 16.18 / 15.25 |
| | mean | 6.51 / 13.91 | 6.05 / 13.67 | |
| `--delta 20000` | 1 | 6.83 / 15.52 / 29.68 | 7.49 / 17.46 / 35.81 | 10.59 / 10.96 |
| | 2 | 7.99 / 16.90 / 35.29 | 6.26 / 13.18 / 24.26 | 10.30 / 12.10 |
| | 3 | 6.71 / 14.27 / 30.39 | 6.79 / 17.79 / 31.31 | 13.73 / 14.19 |
| | mean | 7.18 / 15.56 | 6.85 / 16.14 | |
| `--engine` | 1 | 6.26 / 13.65 / 24.70 | 7.16 / 15.48 / 28.14 | 15.17 / 16.49 |
| | 2 | 6.77 / 13.61 / 31.93 | 6.51 / 13.05 / 24.77 | 17.69 / 16.03 |
| | 3 | 6.57 / 16.13 / 30.52 | 6.11 / 12.49 / 22.38 | 15.38 / 14.47 |
| | mean | 6.53 / 14.46 | 6.59 / 13.67 | |

Mean change, this tree against the previous commit: plain +7.6 % p50, +1.8 % p95; delta +4.8 %,
−3.6 %; engine −0.9 %, +5.8 % — inside the 10 % line, and smaller than one binary's own run-to-run
spread under this load (the previous commit's plain p95 ranges 12.24–16.07). A first version of
the change measured worse (delta p50 +19 %, p95 +11 %, over three rounds at load 13–15, the
bucket-3 p50 consistently 1–2 ms higher): the strict pass walked the tokens twice for every query.
It now takes one pass when the query has no token of one or two characters, as before; the table
above is that version. §10 #1 was missed again in the 3-character bucket on both trees (p50
7.45–11.63 ms against the 8 ms bar), as in the section above — reported, not relaxed; the idle
re-run is still owed.

## §10 #3 — full walk of the default scope

Command: `SEEK_HOME=<scratch>/seek-m2 core/.build/release/seek-cli index --rebuild`
(release build; `SEEK_HOME` a scratch directory, so nothing is written under `~/Library/Caches/Seek`).
The walk is read-only. 2026-12-13, commit `08ace9c`, `[M2Max]`, two runs:

```
roots: ~, ~/Library/Mobile Documents/com~apple~CloudDocs, ~/Library/CloudStorage   (home path abbreviated)
mode: full walk (--rebuild)
entries: 611161 (545651 files, 65510 directories)
unreadable directories: 0
wall time: 3.07 s
peak memory: resident 690.5 MB, footprint 312.6 MB; after: resident 690.5 MB, footprint 169.2 MB
snapshot: …/seek-m2/index.snapshot (125.0 MB)
```

Second run: 611,161 entries, 3.09 s, peak footprint 315.2 MB. The wall time includes starting FSEvents
and writing the 125 MB snapshot; the walk alone took 2.3–2.7 s (8, 16 and 24 threads, same day).
**Bar ≤ 10 s: met.** Unreadable directories: none — this shell has Full Disk Access, so the TCC case
(§6.7) did not occur here; it is pinned by `testUnreadableReported` with a `chmod 000` directory.

Why 611 k and not the 1.27 M `fd` counted: `fd -H -I` with the name exclusions lists 1,269,915 paths
under `~`; the difference to the walk is 522 k entries under build-cache directories that hold a
`CACHEDIR.TAG`, 111 k inside a bundle leaf and 22 k in a package-manager cache — all excluded by §6.1.

Memory during the walk: the peak *footprint* is 313–315 MB (≈ 2.4× the final corpus: per-thread
builders and the merged copy coexist); the peak *resident* figure (690–700 MB) also counts freed pages
malloc keeps as reusable, which the OS reclaims under pressure and does not charge to the process.
After the walk the process's footprint is 168–169 MB. A refresh from FSEvents history instead of a
walk (`seek-cli index` with a valid snapshot) took 0.05 s.

## §10 #2 — launch to first answered query

`seek-cli query --timing` prints the time from the kernel's process start time (`kinfo_proc.p_starttime`,
so dyld and runtime start-up are included) to the moment the first answer's data exists, after loading
the snapshot, verifying its size and checksum, bounds-checking every record and searching. Warm page
cache (the file was just written); a cold-cache figure was not measured (it needs `purge`, i.e. root).
2026-12-13, commit `08ace9c`, `[M2Max]`:

| Snapshot | Entries | File | Query | Launch to answer |
|---|---|---|---|---|
| real default scope | 611,161 | 125.0 MB | three private queries | 26.3 / 29.2 / 26.2 ms |
| synthetic (`bench --entries 1200000 --save-snapshot`) | 1,200,000 | 215.7 MB | the G1 query ×3 | 50.6 / 50.6 / 49.9 ms |

**Bar ≤ 300 ms on a 1 M-entry snapshot: met** (the 1.2 M synthetic snapshot stands in for 1 M; the real
scope on this machine is 611 k).

Through the Engine (M3: `query` builds an `Engine`, whose `start()` enumerates the apps while the store
loads the snapshot on its own queue, then searches files, apps and frecency). 2026-12-13, commit
`e3c660f`, `[M2Max]`, warm page cache:

| Snapshot | Entries | Query | Launch to answer |
|---|---|---|---|
| real default scope | 611,163 (+129 apps) | three private queries / `saf` | 27.4 / 29.9 / 27.8 / 30.0 ms |
| synthetic 1.2 M (`--save-snapshot`; 2,000 frecent files in that `SEEK_HOME`) | 1,200,000 | the G1 query ×4 | 56.3 / 53.2 / 53.2 / 55.5 ms |

The app enumeration alone takes ≈ 57 ms for 129 apps (`seek-cli doctor` prints it); it overlaps the
snapshot load. The first run after a rebuild of the binary printed 212.6 ms (binary pages not yet
cached). **Bar: met.**

## §10 #5 — filesystem change to searchable

`WatcherTests.testWatcherReflectsChanges` (debug build; real FSEvents stream, latency 0.1 s, temp tree)
polls a search until the change shows and prints the elapsed time. 2026-12-13, commit `08ace9c`:

```
change-to-searchable: create visible after 75 ms
change-to-searchable: rename visible after 100 ms
change-to-searchable: delete visible after 98 ms
change-to-searchable: directory create visible after 101 ms
change-to-searchable: directory move visible after 98 ms
change-to-searchable: directory delete visible after 101 ms
```

**Bar ≤ 2 s: met** on a small tree; the stream's 0.1 s latency dominates. Not measured: a change inside
a directory subtree of tens of thousands of entries (a moved project), which re-walks that subtree.

**A batch of created directories (M5).** `ReviewFindingsTests.testBatchOfCreatedDirectoriesIsLinear`:
4,000 new sibling directories with 4 files each, applied as one 20,000-event batch (`applySync`, the
writer queue's whole cost from the first event to the published generation). Release build,
`swift test -c release -Xswiftc -enable-testing --package-path core --filter
ReviewFindingsTests/testBatch`, 2026-12-13 `[M2Max]`:

| Code | Batch applied in |
|---|---|
| before the fix (`c548f9f`) | 5.239 s |
| after (sorted batch, descendants of a re-walked directory skipped, delta keys in byte order, one-thread re-walk) | 0.450 s |

**Bar ≤ 2 s: met** for this batch (the reviewer measured 0.89 / 1.95 / 4.65 s at 1,000 / 2,000 / 4,000
directories before the fix). The debug-build test bound is 20 s (the pre-fix debug run had not finished
after 180 s).

## §10 #7 — resident memory with the index loaded

`seek-cli query --timing`, same runs as §10 #2. Footprint is what the OS charges the process.

| Index | Entries | Resident | Footprint |
|---|---|---|---|
| real default scope | 611,161 | 130.6–130.9 MB | 128.9–129.2 MB |
| synthetic reference corpus | 1,200,000 | 221.9 MB | 220.3–220.4 MB |

**Bar ≤ 250 MB at 1 M entries: met, with a thin margin.** The 1.2 M figure is the snapshot's buffers
(215.7 MB: raw paths ≈ 100 MB, folded names and parents ≈ 38 MB, 64-byte entry records 77 MB,
16-byte parent records 1.4 MB) plus ≈ 5 MB of process. A running store adds, once changes arrive, the
path-sorted index (4 bytes per entry), the live-entry list while entries are dead (4 bytes per entry)
and the delta (≤ 20,000 entries): ≈ 10 MB at 1.2 M. Real paths are longer than synthetic ones (mean
104.7 vs 83.2 bytes), so a real 1 M-entry index would be ≈ 211 MB by linear scaling of the 611 k figure.

Through the Engine (M3), same runs as §10 #2 above (commit `e3c660f`):

| Index | Entries | Resident | Footprint |
|---|---|---|---|
| real default scope | 611,163 + 129 apps | 154.1–154.8 MB | 137.7–138.4 MB |
| synthetic reference corpus | 1,200,000 + 2,000 frecent | 247.8–248.2 MB | 231.4–231.8 MB |

The Engine adds ≈ 11 MB of footprint and ≈ 24 MB of resident over the store alone (M2: 220.4 / 221.9 MB
at 1.2 M): the app enumeration loads LaunchServices (`FileManager.displayName`) and its shared pages
count as resident. **At 1.2 M entries the resident figure is 248 MB — under the 250 MB bar by 2 MB.**
The bar is stated at 1 M; scaling the corpus part linearly gives ≈ 210 MB resident at 1 M, but the
margin at the reference size is now thin and is reported here rather than relaxed.

Not yet measured: §10 #4, #6 (M4).

### After an in-app full walk (M5)

The app now walks in-process on first launch, after Rebuild Index, after the Full Disk Access grant
and whenever the snapshot is older than 24 h. Measured on the bundled release app
(`scripts/bundle.sh`), launched directly with `SEEK_QUIET=1 SEEK_NULL_OPEN=1` and an empty scratch
`SEEK_HOME` (so it walks the real home read-only), sampling `ps -o rss` (resident) and
`footprint -p` (phys_footprint) every 0.5 s until `--ctl status` reads `ready`, then for 30 s more.
Real default scope, 611,214 entries + apps, 2026-12-13 `[M2Max]`:

| Code | Before the walk | Peak footprint | 30 s after: resident | 30 s after: footprint |
|---|---|---|---|---|
| before (`5e31373`) | 70.6 MB / 46 MB | 304 MB | 660.9 MB | 165 MB |
| after (builders released as merged, partial generations dropped before the swap, freed pages returned) | 67.1 MB / 46 MB | 278 MB | 406.1 MB | 133 MB |
| after, next launch from that snapshot | — | 143 MB | 173.7 MB | 143 MB |

`vmmap -summary` 5 s after the walk (after the fix) attributes the gap between resident and footprint
to `MALLOC_MEDIUM (empty)` — 187.7 MB resident, 0.5 MB dirty: freed medium-zone pages malloc keeps
as reusable, which `malloc_zone_pressure_relief` does not unmap — and to `__TEXT` of the shared system
libraries (181.6 MB resident, shared with every process). **Bar (now stated as footprint, §10 #7):
met — 133 MB after a walk, 143 MB loaded, at 611 k entries;** the 1.2 M synthetic figure through the
Engine above (231.4–231.8 MB footprint) still holds. The 783 MB resident seen in integration was this
same reusable-page effect.

## §10 #4 — hotkey to panel visible (quiet-mode figure)

**Quiet mode only.** An agent may not put a window on the owner's screen (AGENTS.md rule 2), so
this measures the summon path from the `--ctl toggle` handler to just *before* `orderFront`: the
Full Disk Access probe, the status read, the table reload and the relayout. It excludes the
`orderFront` call itself and window-server compositing. The live figure — Carbon hotkey callback to
window ordered front — is written to `seek.log` on every real summon (`summon: … ms, handler to
window ordered front`); the owner reads it there after the manual smoke check.

Command (bundle from `scripts/bundle.sh`, the owner's home directory, scratch `SEEK_HOME`, index
loaded from the snapshot; the queries come from the private cases file, docs/TESTING.md):

```sh
SEEK_HOME=<scratch> scripts/e2e-real.sh
```

2026-12-13, commit `c048200`, `[M2Max]`, load average 1.2–2.7, real index 545,675 files and 65,512
folders, 129 apps:

```
e2e-real: summon, handler to before orderFront (quiet), n=50: p50 0.27 ms, p95 0.38 ms, max 0.57 ms, min 0.25 ms
```

Two earlier runs the same evening on the same sources (bundle built from the uncommitted tree that
became `72437c5`): p50 0.26 ms, p95 1.45 ms, max 2.59 ms (straight after a full walk); p50 0.27 ms,
p95 2.46 ms, max 3.37 ms (from the snapshot). Bar: ≤ 50 ms.

## §10 #6 — idle CPU with the panel hidden (quiet instance)

The same run, after the 50 summons, panel hidden, 5 s settle: CPU time of the process (`ps -o
time`) over 60 s of wall time. The instance holds the real index and its FSEvents stream on the home
directory is live, so the user's own file activity is in the figure.

2026-12-13, commit `c048200`, `[M2Max]`:

```
e2e-real: idle, panel hidden: 0.11 s CPU over 60.1 s wall = 0.183 % (bar 0.5 %)
e2e-real: resident 205 MB
```

Earlier runs on the same sources: 0.316 % (0.19 s / 60.1 s) straight after the first full walk;
0.033 % (0.02 s / 60.1 s) from the snapshot. The spread is the home directory's own FSEvents
traffic. Bar: ≤ 0.5 %.

**Resident memory after a first walk in the app.** The run that walked the home directory itself
(no snapshot yet) reported 783 MB resident after the walk; the two runs that loaded the snapshot
reported 184 MB and 205 MB. §10 #7 (≤ 250 MB) holds after a snapshot load, but not after a full walk
in the running app — first launch, a snapshot older than 24 h (§6.6), Rebuild Index, or the walk a
Full Disk Access grant triggers: the walk's transient buffers are not returned to the system. Open
(M4 report; not yet a roadmap line).
