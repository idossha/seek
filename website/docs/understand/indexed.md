---
title: What gets indexed
---

**Your home folder, iCloud Drive, your cloud storage folders and your applications, by name.** Seek reads names, kinds and dates; it never opens a file to read what is inside, so a file that lives only in the cloud is never downloaded.

## Left out, by a list you can read

Seek does not descend into these; each folder itself is still listed, so you can find it and <kbd>Tab</kbd> into it:

- `~/Library`, except iCloud Drive and `~/Library/CloudStorage`, which are indexed;
- the Trash;
- folders named `node_modules`, `.git`, `.build`, `.venv`, `venv`, `__pycache__`, `.cache`, `DerivedData`, `site-packages`, `.tox`, `Pods`, `.npm`, `.rustup`, and `.cargo/registry`;
- a `target` folder that holds a `CACHEDIR.TAG` file;
- the inside of package bundles such as `.app`, `.photoslibrary`, `.framework`, `.bundle` and `.xcarchive`, each of which is one item.

**You can add to the list** with `exclude`, or index other places with `roots`: [Leave folders out](/docs/tune/exclude). [`seek-cli doctor`](/docs/fix/doctor) prints the list in effect.

**External and network volumes are not indexed** unless you add one to `roots`.

## Applications

**Every app in `/Applications`, `~/Applications` and the system's application folders,** two folders deep, under the name Finder shows in your language, its other names and its file name.

## Kept current

**A file system watcher updates the index as files change,** within two seconds, and catches up on what changed while Seek was not running. The index is saved to `~/Library/Caches/Seek` when Seek quits, so the next launch answers at once; a saved index that is damaged is thrown away and rebuilt, never trusted.

**Menu ▸ Rebuild Index** walks everything again.
