---
title: Change the hotkey
---

**Set `hotkey` in the [config file](/docs/tune/config): modifiers and a key, joined with `+`.** The modifiers are `command`, `option`, `control` and `shift`.

```json
{ "hotkey": "control+option+k" }
```

The default is `option+space`. Restart Seek after editing.

**If another app already owns the combination,** Seek cannot take it: the menu and the panel's footer say so, and the log reads `hotkey: <your combination>: already registered`. **If Seek cannot read your spelling,** it keeps <kbd>⌥Space</kbd> and lists the problem in the same places.

To use <kbd>⌘Space</kbd>, Spotlight has to let go of it first: [Make it your ⌘Space](/docs/start/command-space).
