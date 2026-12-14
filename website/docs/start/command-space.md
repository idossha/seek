---
title: Make it your ⌘Space
---

**Seek never takes a shortcut away from another app; you move ⌘Space yourself, when you are ready.** Until then it listens on <kbd>⌥Space</kbd>.

1. If another launcher owns <kbd>⌘Space</kbd>, remove or change its shortcut there, or quit it and stop it launching at login.
2. If Spotlight still owns it: System Settings ▸ Keyboard ▸ Keyboard Shortcuts… ▸ Spotlight, and untick "Show Spotlight search".
3. Set the hotkey in the [config file](/docs/tune/config):

   ```json
   { "hotkey": "command+space" }
   ```

4. Quit Seek from its menu and open it again.
5. Check the log, `~/Library/Application Support/Seek/seek.log`, for `hotkey: command+space: registered`.

**To start Seek at login,** choose **Launch at Login** in its menu. Seek adds itself only when you click that.

If the shortcut does nothing, see [The hotkey does nothing](/docs/fix/hotkey).
