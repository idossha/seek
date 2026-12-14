---
title: Leave folders out
---

**Add the folders you never want in results to `exclude` in the [config file](/docs/tune/config).** Three forms:

```json
{ "exclude": ["~/scratch", "build", "vendor/cache"] }
```

- **A path** (`~/scratch`, or a full path): that folder's contents.
- **A bare name** (`build`): the contents of every folder with that name.
- **A path ending** (`vendor/cache`): every folder whose path ends that way.

**The folder itself stays findable;** only what is inside it is left out. You can still <kbd>Tab</kbd> into it, and Seek reads it from disk then.

**These are added to the built-in list,** which you cannot switch off: see [What gets indexed](/docs/understand/indexed). To index different places altogether, set `roots`.

Restart Seek after editing.
