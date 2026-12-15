---
title: How it works
---

**Seek walks your folders once, keeps that index current from the system's change events, and answers every search from memory.**

## What gets indexed {#indexed}

**Your home folder, iCloud Drive, your cloud storage folders and your applications, by name.** Seek reads names, kinds and dates; it never opens a file to read what is inside.

It does not descend into these, though each folder itself is still listed and you can <kbd>Tab</kbd> into it:

- `~/Library` (except iCloud Drive and `~/Library/CloudStorage`) and the Trash;
- folders named `node_modules`, `.git`, `.build`, `.venv`, `venv`, `__pycache__`, `.cache`, `DerivedData`, `site-packages`, `.tox`, `Pods`, `.npm`, `.rustup`, and `.cargo/registry`;
- the inside of bundles such as `.app` and `.photoslibrary`, each of which is one item.

Add your own with `exclude`, or index other places such as an external volume with `roots`: [Settings](/docs/settings#exclude).

**New and changed files are searchable within two seconds.** The index is saved when Seek quits, so the next launch answers at once.

## Ranking {#ranking}

**The order comes from the text first, then from what you open, then from the date.** The same index and the same search always give the same order.

1. **Exact matches** come first: every word you typed appears in the name or folder path, in any order.
2. **Corrected matches,** where a word of four or more letters is one edit away, come after every exact match.
3. **Partial matches,** where one of your words matched nothing, come last.

**Inside a tier the better match wins.** A whole word beats the start of a word, which beats letters inside one; a match in the name beats one in the folder path; a name that is mostly your words beats a long one that only contains them. In a near-tie an application comes before a folder, and a folder before a file.

**What you open rises.** Each open earns a bonus that halves every 14 days, and what you opened for a search comes first for that search.

## Speed {#speed}

**Every speed target is a bar written in the design, and every figure is measured on a release build.** The reference machine is an Apple M2 Max with 32 GB.

<SpeedTable />

A missed bar is reported, not relaxed. Reproduce the search figures from a checkout:

```sh
swift build -c release --package-path core
core/.build/release/seek-cli bench --entries 1200000
```

<!-- Sources: docs/ARCHITECTURE.md §5, §6, §10; docs/BENCHMARKS.md. -->
