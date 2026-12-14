---
title: First run and permissions
---

**Open the app once, then summon it with ⌥Space.**

```sh
open ~/Applications/Seek.app
```

A magnifying glass appears in the menu bar. Press <kbd>⌥Space</kbd> (option and space): the panel opens on the screen under the pointer and lists what you opened recently. Type to search. Applications answer at once; files answer as the index loads, which takes a few seconds on the first launch and is immediate afterwards, from the saved index.

![An empty box lists what you opened recently, applications first, under a Recent label.](/shots/recents.png)

## Full Disk Access

**Without it Seek still runs, but cannot read some folders.** macOS protects `~/Documents`, `~/Desktop`, `~/Downloads`, iCloud Drive and similar places. The panel's footer and the menu-bar menu name each folder Seek could not read.

To grant it: menu-bar item ▸ **Grant Full Disk Access…**, then switch **Seek** on (use **+** to add `~/Applications/Seek.app` if it is not listed). The next time you summon the panel, Seek notices and indexes those folders on its own.

Seek never asks for any other permission, and changes no system setting on its own.

## The menu-bar menu

**Everything that is not a search lives here:** the index's state and counts, anything Seek could not read, **Rebuild Index**, **Open Config**, **Grant Full Disk Access…**, **Clear Search History**, **Launch at Login** and **Quit Seek**.
