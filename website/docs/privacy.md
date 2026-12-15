---
title: Privacy
---

**Seek works entirely on your Mac.** It has no network code: it sends nothing, checks for nothing and has no account.

## What it stores, and where

| Folder | What is in it |
|---|---|
| `~/.config/seek/` | `config.json`, your settings, only if you create it |
| `~/Library/Application Support/Seek/` | what you opened and the searches you opened it from; your search history; the log |
| `~/Library/Caches/Seek/` | the saved index: names, folders, kinds and dates, never contents |

**Your searches are kept in one file,** `history.json`, the last 200. Menu ▸ **Clear Search History** empties it.

**The log is safe to share.** It records launches, timings and errors, never what you typed or the paths of your files.

## What it never does

- **Read a file's contents.** The index holds names and dates only.
- **Change a setting outside itself.** It does not take Spotlight's shortcut or add a login item unless you click **Launch at Login**.
- **Change your files.** The one exception is **Move to Trash**, which asks first.

## Removing it

Quit Seek, delete `~/Applications/Seek.app` and the three folders above, and remove Seek from System Settings ▸ Privacy & Security ▸ Full Disk Access.

## This website

**These pages load nothing from anywhere else:** no fonts, scripts, analytics or cookies. The demo on the home page runs in your browser on invented names.
