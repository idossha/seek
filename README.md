# Seek

A keyboard launcher for macOS that fuzzy-finds applications, files and directories — and nothing else.
Beta `0.1.0-beta.1`. macOS 14+, Apple silicon.

`docs/ARCHITECTURE.md` is the contract, `docs/ROADMAP.md` says what exists and what is next,
`docs/TESTING.md` is the test manual (every layer, its command and runtime; `scripts/test.sh fast`
for the quick loop, `scripts/test.sh all` before a commit) and `AGENTS.md` the working manual.

## Install

```sh
scripts/install.sh
```

Builds release, assembles and signs `Seek.app`, copies it to `~/Applications/Seek.app`
(`SEEK_INSTALL_DIR` changes the folder) and stops. It does not start Seek, add a login item, change
any hotkey or touch your current launcher.

Signing: `SEEK_SIGN_IDENTITY`, else `CSC_NAME`, else the single "Developer ID Application"
identity in your keychain if there is exactly one (the script says which), else ad hoc. **Ad hoc
means Full Disk Access is lost on every reinstall** — macOS keys the grant on the signature. Set
`SEEK_SIGN_IDENTITY` to keep it.

`seek-cli` is inside the bundle: `~/Applications/Seek.app/Contents/MacOS/seek-cli`. Link it onto
your `PATH` if you like: `ln -s ~/Applications/Seek.app/Contents/MacOS/seek-cli ~/.local/bin/seek-cli`.

## First launch

```sh
open ~/Applications/Seek.app
```

A magnifying glass appears in the menu bar. Press **⌥Space** (option+space). The panel opens on
the screen under the pointer and lists what you opened recently; type to search. Apps answer at
once; files answer as the index loads (a few seconds on the first launch, instantly afterwards from
the snapshot).

If ⌥Space does nothing, another app owns it: the log says `hotkey: option+space: already
registered` — pick another `hotkey` in the config.

## Keys

| Key | Does |
|---|---|
| `↩` | open the selected item |
| `⌘↩` | reveal it in Finder |
| `⌘C` | copy its path |
| `↓` / `⌃N` / `⌃J` | next row |
| `↑` / `⌃P` / `⌃K` | previous row |
| `↑` on the first row | recall your previous searches (see below) |
| `Tab` | search inside the selected folder (on a file: inside its folder) |
| `Shift-Tab`, or `⌫` in an empty box | leave the folder (one level) |
| `⌘Y` | show or hide the preview pane |
| `⌘K` | actions for the selected item (see below) |
| `⌘⌫` | move the selected file or folder to the Trash — asks first (see below) |
| `Esc` | hide (clears the text, the folder and the recall) |

**Actions (⌘K).** A small list of what you can do with the selected item opens over the results.
`↓`/`↑` (or `⌃J`/`⌃K`/`⌃N`/`⌃P`) move, `↩` runs, typing filters the list, `Esc` or `⌘K` closes it and
the panel stays. Running one counts as opening the item (it rises in your results and its search is
remembered); copies keep the panel open, everything else hides it.

| Item | Actions |
|---|---|
| File | Open · Reveal in Finder · Open With ▸ (the apps macOS offers, default first; `Esc` backs out) · Open Folder in Terminal · Open in Editor · Copy Path · Copy Path with `~` · Copy Name · Search in Folder · Move to Trash |
| Folder | Open in Finder · Open in Terminal · Search Inside · Copy Path · Copy Path with `~` · Copy Name · Move to Trash |
| App | Open · Reveal in Finder · Copy Bundle Identifier · Copy Path |

**Move to Trash** asks once: the card names the item (and says when it is a folder), with Move to
Trash selected and Cancel below; `↩` moves it to the Trash, `Esc` backs out. The row disappears and
the panel stays; it is in the Trash, never deleted. It is not offered for apps, your home folder, the
folders Seek indexes, volumes, or the folder you are listing. Seek never deletes anything
permanently, and never renames or moves anything else.

**Drag out.** Drag a file, folder or app row — or the preview picture — into another app (a Slack
message, a mail, a browser upload, a Finder window). The panel stays while you drag and hides when
you drop; a cancelled drag leaves it open. A click still just selects; a double-click opens.

**Row details.** Files and folders show when they last changed at the right (`3h`, `2d`, `Nov 2026`).
A small dot left of an app means it is running. A small mark on the icon's corner means Seek
corrected your spelling for that row (a dot) or matched it with some of your words left out (a dash).

**Preview.** The pane right of the list shows the selected item: a file's first page or picture
(from Quick Look), kind, size, date and folder; a folder's item count and first entries; an app's
version. It waits until the selection rests, so holding `↓` stays fast, and it never downloads an
iCloud or OneDrive file that is only in the cloud. `⌘Y` turns it off; Seek remembers the choice.

**Search inside a folder.** `Tab` on a folder lists it — a chip at the left of the box names it —
and typing then searches only inside it. `Tab` on a folder inside goes deeper; `Shift-Tab` (or `⌫` in
an empty box) goes back up one level.

**Search history.** When you open, reveal or copy something, the text you searched with is
remembered (the last 200). `↑` on the first row shows the most recent search; keep pressing `↑` for
older ones, `↓` for newer ones, and `↓` past the newest gives back what you had typed. Any other key
leaves history and keeps the text. It is stored in
`~/Library/Application Support/Seek/history.json` — the only place Seek keeps your searches as
typed (frecency keeps a lower-cased form of each query next to the item it found); menu-bar item ▸
**Clear Search History** empties it.

## Full Disk Access

Without it Seek still runs, but cannot read `~/Documents`, `~/Desktop`, `~/Downloads`, iCloud Drive
and similar places; the panel's footer and the menu say which. To grant it: menu-bar item ▸
**Grant Full Disk Access…** ▸ switch **Seek** on (use **+** to add `~/Applications/Seek.app` if it
is not listed). The next time you summon the panel Seek notices the grant and re-indexes on its own.

## Config

`~/.config/seek/config.json`. Menu-bar item ▸ **Open Config** creates it with every default
written out if it does not exist. Every key is optional; a bad value falls back to its default and
is shown as a problem in the menu and footer. Restart Seek after editing (menu ▸ Quit Seek, then
open it again).

| Key | Default | Meaning |
|---|---|---|
| `hotkey` | `"option+space"` | `command`, `option`, `control`, `shift` + a key: `"control+option+k"`, `"command+space"` |
| `roots` | your home folder, iCloud Drive, `~/Library/CloudStorage` | folders to index (`~` allowed) |
| `exclude` | `[]` | added to the built-in exclusions: a path (`"~/scratch"`), a folder name (`"build"`), or a path ending (`"vendor/cache"`) |
| `maxResults` | `50` | hits per query (1–1000) |
| `font` | system font | a font family name, e.g. `"Menlo"`, `"SF Mono"` |
| `terminal` | see below | what **Open in Terminal** runs |
| `editor` | see below | what **Open in Editor** runs |

```json
{
  "hotkey": "option+space",
  "exclude": ["~/scratch", "build"],
  "maxResults": 50,
  "font": "Menlo"
}
```

**Terminal and editor.** Each is a command as a list of words. `{dir}` is replaced by the folder
(a file's own folder) and `{file}` by the item's path, inside whichever word they appear in. Seek
runs the list directly, never through a shell, so a path with spaces, quotes or `$` arrives as one
word and nothing in it is ever run. The first word is the program (a full path, or a name found on
`/usr/bin:/bin:/usr/sbin:/sbin`, `/opt/homebrew/bin` or `/usr/local/bin`). Defaults when
`/Applications/Ghostty.app` exists:

```json
{
  "terminal": ["/usr/bin/open", "-na", "/Applications/Ghostty.app", "--args", "--working-directory={dir}"],
  "editor": ["/usr/bin/open", "-na", "/Applications/Ghostty.app", "--args", "--working-directory={dir}", "-e", "nvim", "{file}"]
}
```

Without Ghostty: `["/usr/bin/open", "-a", "Terminal", "{dir}"]` and `["/usr/bin/open", "{file}"]`
(the file's default app). Another terminal and editor, for example:

```json
{
  "terminal": ["/usr/bin/open", "-na", "WezTerm", "--args", "start", "--cwd", "{dir}"],
  "editor": ["/opt/homebrew/bin/code", "--goto", "{file}"]
}
```

## Moving to ⌘Space (retiring the old launcher)

Seek never changes another app's shortcut. When you are ready:

1. In Vicinae, remove or change its ⌘Space shortcut (or quit Vicinae and stop it from launching at
   login).
2. If Spotlight still owns ⌘Space: System Settings ▸ Keyboard ▸ Keyboard Shortcuts… ▸ Spotlight ▸
   uncheck "Show Spotlight search".
3. Set `"hotkey": "command+space"` in the config, then quit and reopen Seek.
4. Check the log: `hotkey: command+space: registered`.

To start Seek at login: menu-bar item ▸ **Launch at Login**.

## Import launch history from Vicinae

Seeds Seek's frecency with the apps you opened in Vicinae (only its app visits; it reads Vicinae's
file and never changes it). Quit Seek first — it refuses while Seek runs.

```sh
seek-cli import vicinae --dry-run     # what would be seeded
seek-cli import vicinae               # do it
```

`--file <path>` reads another copy of `metadata.json`. Existing counts are never lowered, so running it
twice is harmless.

## When something is wrong

- **Log:** `~/Library/Application Support/Seek/seek.log` (rotated to `seek.log.1` at 1 MB). Launch,
  hotkey result, Full Disk Access state, index progress, how long each summon took. It never contains
  what you typed or your file paths, so it is safe to share. (What you typed is only in
  `history.json`, see Keys.)
- **Doctor:** `seek-cli doctor` prints the effective scope, what cannot be read, snapshot age,
  config and frecency problems, app count and FSEvents health. It only reads.
- **Something not found:** `seek-cli query "<text>"` answers exactly as the panel does; `seek-cli
  doctor` shows whether its folder is in scope. Menu ▸ **Rebuild Index** re-walks everything.
- **Ranking you want to keep:** write the query and the file you expect into your own cases file,
  `~/.config/seek/eval-cases.json` (format in `docs/TESTING.md`, "Private real-index cases"), and run
  `SEEK_HOME=$(mktemp -d) seek-cli eval --real`; it prints which cases hold. The file stays yours.

## Uninstall

Quit Seek (menu ▸ Quit Seek; if you enabled Launch at Login, untick it first), then delete:

| What | Where |
|---|---|
| The app (and `seek-cli` inside it) | `~/Applications/Seek.app` |
| Config | `~/.config/seek/` |
| Frecency, search history, preview setting, log, control socket | `~/Library/Application Support/Seek/` |
| Index snapshot | `~/Library/Caches/Seek/` |
| Your `seek-cli` link, if you made one | `~/.local/bin/seek-cli` |

Then remove Seek from System Settings ▸ Privacy & Security ▸ Full Disk Access.
