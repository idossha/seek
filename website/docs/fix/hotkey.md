---
title: The hotkey does nothing
---

**Another app probably owns the combination.** Seek cannot take a shortcut that is already registered, and never takes one away.

1. **Look at the menu-bar menu,** or the log at `~/Library/Application Support/Seek/seek.log`. `hotkey: option+space: already registered` names the problem.
2. **Free the shortcut in the other app,** or pick another `hotkey` in the [config file](/docs/tune/config): [Change the hotkey](/docs/tune/hotkey).
3. **Quit Seek and open it again.** The log should read `hotkey: <your combination>: registered`.

**If the menu lists a problem with your hotkey's spelling,** Seek fell back to <kbd>⌥Space</kbd>; fix the value, using `command`, `option`, `control`, `shift` and a key joined with `+`.

**If there is no magnifying glass in the menu bar,** Seek is not running: `open ~/Applications/Seek.app`.
