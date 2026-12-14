---
title: Type less
---

**Type a few letters of the words you remember, in any order.** `2018 tavrin` and `tavrin 2018` are the same search, and every word you type must appear somewhere in the item's name or folder.

![Typing reef: each row's matched letters are bold; the folder or kind and the date sit on the right.](/shots/results.png)

## What counts as a good match

- **A whole word, or the start of one.** `reef` finds "Coral-Reefs" because "Reefs" starts with it.
- **Initials.** `vsc` finds *Visual Studio Code*: one letter for each word, in order.
- **Pieces of words.** `reflib` finds `reference_library`; each piece starts a word.
- **One or two letters** match only the starts of words in names, so `sa` lists *Safari* rather than every path with an "s" and an "a" in it.

**Capitals and accents do not matter.** `dorrfeld` finds `Dörrfeld`, however the name is stored on disk.

## What comes first

**The item whose name matches best comes first, and what you open often rises.** An application beats a file with a similar match, a name beats a folder path, and a short name that is mostly your words beats a long one that only contains them. [How ranking works](/docs/understand/ranking) has the details.

## When a word matches nothing

**Seek leaves it out rather than showing nothing.** `halberg et al 2026` still finds `Halberg_2026_Sediment-Flux-Steering.pdf`; rows found with a word left out come after the full matches and carry a small dash on their icon.

Try these in the panel on the [home page](/): `2018 tavrin`, `vsc`, `sa`, `halberg et al 2026`.
