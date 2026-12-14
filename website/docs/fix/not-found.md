---
title: It does not find a file
---

**First, ask the command line the same question.** `seek-cli query` answers exactly as the panel does:

```sh
seek-cli query "your words"
```

**If it is not there either, check that its folder is indexed.** `seek-cli doctor` prints what Seek indexes, what it leaves out and anything it could not read. The usual reasons:

- **The folder is protected and Seek lacks Full Disk Access.** `~/Documents`, `~/Desktop`, `~/Downloads` and iCloud Drive need it: [First run and permissions](/docs/start/first-run).
- **The folder is inside one Seek leaves out,** such as `~/Library`, a `node_modules` or a `.git` folder, or one in your `exclude`: [What gets indexed](/docs/understand/indexed). You can still <kbd>Tab</kbd> into the folder.
- **It is on an external or network volume.** Add the volume to `roots` in the [config file](/docs/tune/config).

**If the file is new,** it should be findable within two seconds. If it is not, choose **Rebuild Index** from the menu, which walks everything again.

**If it is found but ranked too low,** type more of its name, or open it once: Seek ranks it first for that search afterwards. [How ranking works](/docs/understand/ranking).
