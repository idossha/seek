---
title: Bring your history from another launcher
---

**If you used Vicinae, Seek can start out knowing which apps you open most.** It reads Vicinae's usage file and seeds Seek's own history of opened items with its application visits. Nothing else is imported.

Quit Seek first; the import refuses to run while Seek is open.

```sh
seek-cli import vicinae --dry-run     # show what would be seeded
seek-cli import vicinae               # do it
```

- **Vicinae's file is only read,** never changed. `--file <path>` reads another copy of its `metadata.json`.
- **Apps are matched by bundle identifier;** ones Seek cannot find are counted and skipped.
- **Running it twice is harmless:** an existing count is never lowered.
