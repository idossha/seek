---
title: Speed and how it is measured
---

**Every speed target is a bar written in the design, and every figure is measured, never estimated.** The figures come from release builds on the reference machine, an Apple M2 Max (8 performance and 4 efficiency cores, 32 GB, macOS 15.7), and are recorded with their date and commit in the repository's `docs/BENCHMARKS.md`.

<SpeedTable />

## How search time is measured

**`seek-cli bench` times 64 queries of 1 to 20 characters, ten runs each after a warm-up, on a generated test index of 1,200,000 entries** whose paths average 80 bytes, about twice the 611 thousand entries of the reference machine's home folder. It prints the median (p50), the 95th percentile (p95) and the maximum per query length, and exits with an error when a bar is missed.

**A missed bar is reported, not relaxed.** Measured again under heavy load, three-letter searches missed the 8 ms median bar; until a re-run on an idle machine, that bar is not claimed for the current test index.

## The others

- **Launch to first answer** is timed from process start to the first answered search, with the index loaded from its saved copy.
- **Full walk** is the time to index the reference machine's home folder from nothing.
- **Change to searchable** is the time from creating a file to finding it.
- **Idle CPU** is averaged over 60 seconds with the panel hidden.
- **Memory** is the physical footprint, the figure Activity Monitor shows, in the steady state.
- **Hotkey to visible panel** is not yet measured end to end; only the part before the window is drawn is.

Reproduce the search figures from a checkout with:

```sh
swift build -c release --package-path core
core/.build/release/seek-cli bench --entries 1200000
```
