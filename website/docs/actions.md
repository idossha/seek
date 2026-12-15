---
title: Actions
---

**Three keys cover nearly everything: <kbd>↩</kbd> opens, <kbd>⌘↩</kbd> shows the item in Finder, <kbd>⌘C</kbd> copies its path.** The first row is always selected, so typing and pressing <kbd>↩</kbd> opens the best match.

<KeyTable />

## The action menu {#menu}

**Press <kbd>⌘K</kbd> for everything else you can do with the selected item.** Type to filter the list, so <kbd>⌘K</kbd>, `cop`, <kbd>↩</kbd> copies the path; <kbd>Esc</kbd> closes it.

![The action menu for a file: Open, Reveal in Finder, Open With, the terminal and editor actions, the copies, Search in Folder and Move to Trash.](/shots/menu.png)

<MenuTable />

## Terminal and editor {#terminal}

**Open in Terminal opens a folder (or a file's folder) in your terminal; Open in Editor opens a file in your editor.** You choose both commands in the [config file](/docs/settings), as a list of words where `{dir}` is the folder and `{file}` the item's path:

```json
{
  "terminal": ["/usr/bin/open", "-a", "Terminal", "{dir}"],
  "editor": ["/usr/bin/open", "{file}"]
}
```

Seek runs the list directly, never through a shell, so a path with spaces or `$` arrives as one word.

## Move to Trash {#trash}

**Press <kbd>⌘⌫</kbd>, or choose Move to Trash from <kbd>⌘K</kbd>, and confirm once.**

![The confirmation card asks whether to move the file to the Trash, with Move to Trash selected and Cancel below.](/shots/trash.png)

**It goes to the Trash, never further.** Seek never deletes anything permanently. It is not offered for applications, your home folder, the folders Seek indexes or the folder you are searching inside.

## Preview {#preview}

**A pane right of the list shows the selected item before you open it:** a file's first page, kind, size and date; a folder's first items; an app's icon and version. <kbd>⌘Y</kbd> turns it off or on.

Previewing never downloads a file that is only in the cloud.

## Drag {#drag}

**Drag any row into another app, as you would drag the file from Finder.** The panel stays open while you drag and hides when you drop.
