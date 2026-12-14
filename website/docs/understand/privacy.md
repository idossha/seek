---
title: Privacy
---

**Seek works entirely on your Mac.** It has no network code: it sends nothing, checks for nothing and has no account.

## What it stores, and where

| Folder | What is in it |
|---|---|
| `~/.config/seek/` | `config.json`, your settings, only if you create it |
| `~/Library/Application Support/Seek/` | what you opened and how often, with the searches you opened it from; your search history; the preview setting; the log; the control socket |
| `~/Library/Caches/Seek/` | the saved index: names, folders, kinds and dates, never contents |

**Your searches, as typed, are kept in one file:** `history.json`, the last 200. Menu ▸ **Clear Search History** empties it. The record of what you opened keeps a lower-cased form of each search next to the item it found, which is how Seek learns.

**The log is safe to share.** `seek.log` records launches, the hotkey, Full Disk Access, index progress, how long each summon took and errors. It never contains what you typed or the paths of your files. It is capped at 2 MB.

## What it never does

- **Read a file's contents.** The index holds names and dates; the preview asks Quick Look for a picture and never downloads a cloud file.
- **Change a setting outside itself.** It does not take Spotlight's shortcut, quit another launcher or add a login item unless you click **Launch at Login**.
- **Change your files.** The one exception is **Move to Trash**, which asks first and moves to the Trash only.

## Removing it

Quit Seek (untick **Launch at Login** first if you ticked it), then delete `~/Applications/Seek.app` and the three folders above, and remove Seek from System Settings ▸ Privacy & Security ▸ Full Disk Access.

## This website

**These pages load nothing from anywhere else:** no fonts, scripts, analytics or cookies. The demo on the home page runs in your browser on a sample of invented names.
