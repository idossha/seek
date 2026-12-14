---
title: The config file
---

**Seek reads one file, `~/.config/seek/config.json`, and every key in it is optional.** Menu-bar item ▸ **Open Config** creates it with every default written out, if it does not exist, and opens it. Seek never rewrites the file after that.

<ConfigTable />

```json
{
  "hotkey": "option+space",
  "exclude": ["~/scratch", "build"],
  "maxResults": 50,
  "font": "Menlo"
}
```

**Restart Seek after editing:** menu ▸ **Quit Seek**, then open it again.

**A bad value never stops Seek.** A key of the wrong type, or a value out of range, takes its default and is named as a problem in the menu, in the panel's footer and in [`seek-cli doctor`](/docs/fix/doctor). A file that is not valid JSON gives all defaults and one problem. An unknown key is ignored.

**`SEEK_HOME` moves everything.** Set it, and the config, history, frecency, log and saved index all live in that one folder instead.
