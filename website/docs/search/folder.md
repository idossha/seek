---
title: Search inside a folder
---

**Select a folder and press <kbd>Tab</kbd>: the box clears, a chip names the folder, and the list shows what is inside it.** Type to search only there.

![After Tab on Papers, the chip names the folder, the box reads Search in Papers, and the list shows its contents, folders first.](/shots/scope.png)

- <kbd>Tab</kbd> on a file searches inside the file's folder.
- <kbd>Tab</kbd> on a folder inside goes one level deeper.
- <kbd>⇧Tab</kbd>, or <kbd>⌫</kbd> in an empty box, goes back up one level.
- <kbd>Esc</kbd> hides the panel and forgets the folder.

**An empty box lists the folder's own items:** folders first, then files, visible before hidden, then what you open most, then the newest.

**It works in folders Seek does not index.** Tab into a `node_modules` or `.git` folder and Seek reads that one folder from disk, so you are never stuck in an empty list.

The menu's **Search in Folder** (for a file) and **Search Inside** (for a folder) do the same.
