---
title: seek-cli doctor
---

**`seek-cli doctor` prints how Seek sees your Mac, and changes nothing.**

```sh
seek-cli doctor
```

It reports:

- **the scope:** the folders indexed and the rules that leave folders out;
- **configured folders that do not exist,** and folders that could not be read;
- **the saved index:** its age, and whether it is valid;
- **problems** with the config file or the record of what you opened;
- **how many applications** were found;
- **the file system watcher:** whether it starts on your folders, and whether it can catch up on changes made while Seek was not running.

**It is read-only.** It never writes the config, the index or anything else, so it is safe to run while Seek is open.

`seek-cli` lives inside the app: `~/Applications/Seek.app/Contents/MacOS/seek-cli`. [Build and install](/docs/start/install) shows how to put it on your `PATH`.

## The other commands that help

- **`seek-cli query "<words>"`** answers exactly as the panel does.
- **The log,** `~/Library/Application Support/Seek/seek.log`, records launches, the hotkey, Full Disk Access, index progress and errors, and nothing you typed.
