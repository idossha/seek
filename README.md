<p align="center">
  <img src="app/Resources/icon.svg" width="128" alt="Seek">
</p>

<h1 align="center">Seek</h1>

<p align="center">
  A keyboard launcher for macOS that finds apps, files and folders as you type, and nothing else.<br>
  <a href="https://idossha.github.io/seek/"><b>Try the demo and read the manual</b></a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="website/public/shots/results.dark.png">
    <img src="website/public/shots/results.png" width="640" alt="Seek's panel after typing reef: matched letters are bold in each result.">
  </picture>
</p>

## Install

Beta, built from source. Needs macOS 14 or later, Apple silicon and Xcode 26.3.

```sh
git clone https://github.com/idossha/seek.git && cd seek
scripts/install.sh
open ~/Applications/Seek.app
```

Press **⌥Space** and type. To search Documents, Desktop, Downloads and iCloud Drive, choose
**Grant Full Disk Access…** from the menu-bar item.

## Use

`↩` opens, `⌘↩` reveals in Finder, `Tab` searches inside a folder and `⌘K` lists every other action.
The manual covers the rest: [search](https://idossha.github.io/seek/docs/search),
[actions](https://idossha.github.io/seek/docs/actions),
[settings](https://idossha.github.io/seek/docs/settings),
[troubleshooting](https://idossha.github.io/seek/docs/troubleshooting) and
[privacy](https://idossha.github.io/seek/docs/privacy).

## Develop

Start with `AGENTS.md`; `docs/ARCHITECTURE.md` is the contract and `docs/TESTING.md` covers the tests.
