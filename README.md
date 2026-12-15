# Seek

A keyboard launcher for macOS that finds applications, files and folders as you type, and nothing
else. Beta `0.1.0-beta.1`; macOS 14 or later, Apple silicon.

**[Website and manual](https://idossha.github.io/seek/)**, with a demo that runs in the browser.

## Install

```sh
scripts/install.sh
open ~/Applications/Seek.app
```

The script builds, signs and copies `Seek.app` to `~/Applications`; it changes nothing else. A
magnifying glass appears in the menu bar. Press **⌥Space** and type.

- **Full Disk Access.** Without it Seek cannot read `~/Documents`, `~/Desktop`, `~/Downloads` or
  iCloud Drive. Menu-bar item ▸ **Grant Full Disk Access…**, then switch Seek on.
- **Signing.** macOS ties that grant to the app's signature. Set `SEEK_SIGN_IDENTITY`, or keep one
  "Developer ID Application" identity in your keychain, so it survives a reinstall.
- **⌘Space.** Untick Spotlight's shortcut (System Settings ▸ Keyboard ▸ Keyboard Shortcuts…), set
  `"hotkey": "command+space"` in the config and restart Seek.
- **Start at login.** Menu-bar item ▸ **Launch at Login**.

## Keys

| Key | Does |
|---|---|
| `↩` | open the selected item |
| `⌘↩` | reveal it in Finder |
| `⌘C` | copy its path |
| `↓` `↑`, or `⌃N` `⌃P`, `⌃J` `⌃K` | move the selection |
| `↑` on the first row | recall past searches |
| `Tab` | search inside the selected folder |
| `Shift-Tab`, or `⌫` in an empty box | leave the folder |
| `⌘K` | every action for the item; type to filter |
| `⌘Y` | show or hide the preview pane |
| `⌘⌫` | move to the Trash, after one confirmation |
| `Esc` | hide |

`⌘K` adds Open With, Open in Terminal, Open in Editor, Copy Name and Search in Folder. Rows can be
dragged into other apps. Seek never deletes anything permanently.

## Config

`~/.config/seek/config.json`; menu-bar item ▸ **Open Config** creates it with the defaults. Every
key is optional, a bad value falls back to its default, and Seek reads the file at launch.

| Key | Default | Meaning |
|---|---|---|
| `hotkey` | `"option+space"` | modifiers and a key: `"command+space"`, `"control+option+k"` |
| `roots` | home, iCloud Drive, `~/Library/CloudStorage` | folders to index |
| `exclude` | `[]` | a path (`"~/scratch"`), a folder name (`"build"`) or a path ending (`"vendor/cache"`) |
| `maxResults` | `50` | hits per query |
| `font` | system font | a font family name |
| `terminal` | Ghostty if installed, else Terminal | command for **Open in Terminal** |
| `editor` | `nvim` in Ghostty if installed, else the file's default app | command for **Open in Editor** |

`terminal` and `editor` are lists of words, run directly and never through a shell; `{dir}` is the
folder and `{file}` the item's path:

```json
{
  "terminal": ["/usr/bin/open", "-a", "Terminal", "{dir}"],
  "editor": ["/opt/homebrew/bin/code", "--goto", "{file}"]
}
```

## Command line

`seek-cli` is inside the app, at `~/Applications/Seek.app/Contents/MacOS/seek-cli`.

- `seek-cli doctor` prints what is indexed, what cannot be read and any config problem. Read-only.
- `seek-cli query "<text>"` answers exactly as the panel does.
- `seek-cli import vicinae [--dry-run]` seeds your most-opened apps from Vicinae. Quit Seek first.

## When something is wrong

- **The hotkey does nothing:** another app owns it. The log says `already registered`; pick
  another `hotkey`.
- **A file is not found:** check Full Disk Access and `seek-cli doctor`, then menu ▸ **Rebuild
  Index**.
- **Log:** `~/Library/Application Support/Seek/seek.log`. It never holds what you typed or your
  file paths, so it is safe to share.

## Uninstall

Quit Seek, then delete `~/Applications/Seek.app`, `~/.config/seek/`,
`~/Library/Application Support/Seek/` and `~/Library/Caches/Seek/`, and remove Seek from System
Settings ▸ Privacy & Security ▸ Full Disk Access.

## Developing

`AGENTS.md` is the working manual and `docs/ARCHITECTURE.md` the contract; `docs/TESTING.md` covers
the tests (`scripts/test.sh fast` while editing, `scripts/test.sh all` before a commit). The
[website](https://idossha.github.io/seek/) is built from `website/`.
