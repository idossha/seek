---
title: Settings
---

**Seek reads one file, `~/.config/seek/config.json`, and every key in it is optional.** Menu-bar item ▸ **Open Config** creates it with every default written out and opens it.

<ConfigTable />

```json
{
  "hotkey": "option+space",
  "exclude": ["~/scratch", "build"],
  "font": "Menlo"
}
```

**Restart Seek after editing:** menu ▸ **Quit Seek**, then open it again.

**A bad value never stops Seek.** It takes its default and is named as a problem in the menu and in the panel's footer.

## Hotkey {#hotkey}

**Modifiers and a key, joined with `+`.** The modifiers are `command`, `option`, `control` and `shift`; the default is `option+space`.

```json
{ "hotkey": "control+option+k" }
```

For <kbd>⌘Space</kbd>, Spotlight has to let go of it first: [Make it your ⌘Space](/docs/install#command-space).

## Leave folders out {#exclude}

```json
{ "exclude": ["~/scratch", "build", "vendor/cache"] }
```

- **A path** (`~/scratch`): that folder's contents.
- **A bare name** (`build`): the contents of every folder with that name.
- **A path ending** (`vendor/cache`): every folder whose path ends that way.

The folder itself stays findable, and you can still <kbd>Tab</kbd> into it. These add to the [built-in list](/docs/how-it-works#indexed).

## Import from Vicinae {#import}

**If you used Vicinae, Seek can start out knowing which apps you open most.** Quit Seek first, then:

```sh
seek-cli import vicinae --dry-run     # show what would be seeded
seek-cli import vicinae               # do it
```

Vicinae's file is only read, never changed.
