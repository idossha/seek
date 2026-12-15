---
title: Install
---

**Seek is built from source on your Mac; there is no download yet.** You need macOS 14 or later on Apple silicon, and Xcode 26.3 (Swift 6.2).

From a checkout of the repository:

```sh
scripts/install.sh
```

That builds a release, signs `Seek.app` and copies it to `~/Applications`. It does not start Seek, add a login item or change any shortcut.

**Sign with a real identity if you have one.** macOS remembers Full Disk Access by the app's signature, and an ad-hoc build loses it on every reinstall. Set `SEEK_SIGN_IDENTITY`, or keep exactly one "Developer ID Application" identity in your keychain, and the script signs with it.

## First run {#first-run}

```sh
open ~/Applications/Seek.app
```

A magnifying glass appears in the menu bar. Press <kbd>⌥Space</kbd>: the panel opens and lists what you opened recently. Type to search.

![An empty box lists what you opened recently, applications first, under a Recent label.](/shots/recents.png)

**Everything that is not a search lives in the menu-bar menu:** the index's state, **Rebuild Index**, **Open Config**, **Grant Full Disk Access…**, **Clear Search History**, **Launch at Login** and **Quit Seek**.

## Full Disk Access {#full-disk-access}

**Without it Seek still runs, but cannot read `~/Documents`, `~/Desktop`, `~/Downloads` or iCloud Drive.** The panel's footer names each folder it could not read.

To grant it: menu-bar item ▸ **Grant Full Disk Access…**, then switch **Seek** on. Seek notices the next time you summon it. It asks for no other permission.

## Make it your ⌘Space {#command-space}

**Seek never takes a shortcut from another app; you move ⌘Space yourself.**

1. Free the shortcut: System Settings ▸ Keyboard ▸ Keyboard Shortcuts… ▸ Spotlight, and untick "Show Spotlight search". If another launcher owns it, change it there.
2. Set the hotkey in the [config file](/docs/settings):

   ```json
   { "hotkey": "command+space" }
   ```

3. Quit Seek from its menu and open it again.

If the shortcut does nothing, see [Troubleshooting](/docs/troubleshooting#hotkey).
