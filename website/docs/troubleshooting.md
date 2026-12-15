---
title: Troubleshooting
---

## It does not find a file {#not-found}

**Check that its folder is indexed.** The usual reasons it is not:

- **Seek lacks Full Disk Access,** which `~/Documents`, `~/Desktop`, `~/Downloads` and iCloud Drive need: [Full Disk Access](/docs/install#full-disk-access).
- **The folder is inside one Seek leaves out,** such as `~/Library` or a `node_modules`: [What gets indexed](/docs/how-it-works#indexed).
- **It is on an external or network volume.** Add the volume to `roots` in the [config file](/docs/settings).

**If the file is new** and not found within two seconds, choose **Rebuild Index** from the menu.

**If it is found but ranked too low,** open it once: Seek ranks it first for that search afterwards.

## The hotkey does nothing {#hotkey}

**Another app probably owns the combination.** Seek cannot take a shortcut that is already registered.

1. Look at the menu-bar menu, or the log at `~/Library/Application Support/Seek/seek.log`: `hotkey: option+space: already registered` names the problem.
2. Free the shortcut in the other app, or pick another [hotkey](/docs/settings#hotkey).
3. Quit Seek and open it again.

**If there is no magnifying glass in the menu bar,** Seek is not running: `open ~/Applications/Seek.app`.

## seek-cli doctor {#doctor}

**`seek-cli doctor` prints how Seek sees your Mac, and changes nothing:** the folders indexed and left out, folders it could not read, the saved index's state, and problems with the config file.

```sh
~/Applications/Seek.app/Contents/MacOS/seek-cli doctor
```

`seek-cli query "<words>"` answers exactly as the panel does.
