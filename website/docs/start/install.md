---
title: Build and install
---

**Seek is built from source on your Mac; there is no download yet.** You need macOS 14 or later on Apple silicon, and Xcode 26.3 with Swift 6.2, the version its tests run on.

From a checkout of the repository:

```sh
scripts/install.sh
```

**That builds a release, signs `Seek.app` and copies it to `~/Applications`.** Then it stops: it does not start Seek, add a login item, change any shortcut or touch the launcher you use now. `SEEK_INSTALL_DIR` puts it in another folder.

## Signing, and why it matters

**macOS remembers Full Disk Access by the app's signature.** The script signs with `SEEK_SIGN_IDENTITY` if you set it, else `CSC_NAME`, else the one "Developer ID Application" identity in your keychain if there is exactly one, else ad hoc. An ad-hoc build loses Full Disk Access on every reinstall, so set `SEEK_SIGN_IDENTITY` if you have an identity.

## Only the app bundle

```sh
scripts/bundle.sh
```

writes `dist/Seek.app` and copies nothing; use it when you want to put the app somewhere yourself.

## The command-line tool

`seek-cli` ships inside the bundle at `~/Applications/Seek.app/Contents/MacOS/seek-cli`. Link it onto your `PATH` if you like:

```sh
ln -s ~/Applications/Seek.app/Contents/MacOS/seek-cli ~/.local/bin/seek-cli
```

Next: [First run and permissions](/docs/start/first-run).
