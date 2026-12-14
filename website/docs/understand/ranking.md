---
title: How ranking works
---

**Seek decides the order from the text first, then from what you open, then from the date.** The same index and the same search always give the same order.

## Every word must match

**Each word you type must appear, letters in order, in the item's name or its folder path; the order of the words does not matter.** A match that is too scattered (letters picked from the middle of unrelated words) is not a match: every piece must start a word, so `reflib` finds `reference_library` but `tarvin` does not find "Tartan-Diving".

## Three tiers, never mixed

1. **Exact matches** come first.
2. **Corrected matches,** where a word of four or more letters is one edit away from a word in the name, come only after every exact match. A swapped pair of letters beats a missing or extra one, which beats a wrong one.
3. **Partial matches,** where some of your words matched nothing, come last, ordered by how much of your search they explain. A one- or two-letter word you typed is weak evidence: missing it never hides an otherwise complete match.

## Inside a tier, the better match wins

**A whole word beats the start of a word, which beats a run of letters inside one, which beats initials, and a match in the name beats one in the folder path.** Gaps, deeper folders and hidden folders cost a little; a name longer than 80 bytes, usually a note titled with a sentence, costs a little more.

**A name that is mostly your words ranks higher.** With two or more words, `halberg 2026` puts `Halberg_2026_Sediment-Flux-Steering.pdf`, half of whose name you typed, above a long note that happens to contain both words.

**Kind breaks near-ties: application, then folder, then file.** An application gets 30 points and a folder 6, on a scale where one word scores 36 to 115, so an app wins a close call and loses a clear one.

## What you open rises

**Every item you open earns a bonus that halves every 14 days,** up to 40 points: about six fresh opens. It reorders close matches; it never lifts something that does not match, and never moves an item to a higher tier.

**What you opened for a search comes first for that search.** Open *Safari* after typing `sa`, and `sa` and `s` both rank Safari first, until you open something else for `s` more often. The learned item comes first even from the partial tier, and a paper opened for `tavrin` comes first for the typo `tarvin` too.

**An empty box lists what you opened most and most recently,** applications first.

## Ties

**When everything else is equal, the newer item comes first,** then the one with the shorter path.

<!-- Sources: docs/ARCHITECTURE.md §5.1–§5.7, §5.10, §5.11. -->
