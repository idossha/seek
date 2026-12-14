---
title: Fix a typo without retyping
---

**Keep typing: a word with one letter wrong, missing, extra or swapped still finds its file.** `tarvin` finds Tavrin's papers. This works for words of four letters or more, and only after Seek finds nothing spelled exactly as you typed it, so a correct spelling always wins.

![A small dot at the corner of a row's icon marks a row found by correcting your spelling. (The picture is from the test harness, which marks a row as corrected on request.)](/shots/typo.png)

**A swapped pair of letters is the most forgiven.** Among corrected rows, a transposition (`tarvin` for `tavrin`) ranks before a missing or extra letter, which ranks before a wrong one.

**Seek learns your corrections.** Open a paper after searching `tavrin`, and `tarvin` brings that same paper first next time.

**Short words are not corrected.** One edit in a word of three letters or fewer would match nearly everything.
