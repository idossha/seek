---
title: Open a folder in your terminal or editor
---

**Select a folder and choose Open in Terminal from <kbd>⌘K</kbd>; on a file, Open Folder in Terminal opens its folder.** **Open in Editor** opens a file in your editor.

**You choose the commands in the [config file](/docs/tune/config).** Each is a list of words. `{dir}` becomes the folder (a file's own folder) and `{file}` the item's path, inside whichever word they appear in:

```json
{
  "terminal": ["/usr/bin/open", "-a", "Terminal", "{dir}"],
  "editor": ["/usr/bin/open", "{file}"]
}
```

Those two are the defaults when the Ghostty terminal is not installed: Terminal at the folder, and the file's own default app. With Ghostty in `/Applications`, both default to it (the editor runs `nvim` in it).

**Seek runs the list directly, never through a shell.** A path with spaces, quotes or `$` arrives as one word and nothing in it is ever run. The first word is the program: a full path, or a name found in `/usr/bin`, `/bin`, `/usr/sbin`, `/sbin`, `/opt/homebrew/bin` or `/usr/local/bin`.

Restart Seek after editing the config.
