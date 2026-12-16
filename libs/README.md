# libs

Shared source libraries: code a lab copies into its own tree, owns, and cites.

One directory per library.

```
libs/<library>/
```

Tools, bench gates, flash and synthesis wrappers, and the toolbox image live in
[tools](../tools/README.md).

## Libraries

- [led](led/README.md): a checkpoint language for bare-metal LEDs.

## Copying

Nothing imports this tree. A lab copies the library it needs into its own directory and owns that
copy, bugs included.

There is no version here, no lockfile, and no build that reads from `libs/`. A copy cites the
commit it came from, next to the work.

```
source: libs/led @ 9f2c1ab
```

Git addresses content by hash already, so that line is the whole lockfile. When the copy drifts
from the library, `git diff 9f2c1ab -- libs/led` shows how. Drift is a fork, not a conflict, and
nobody has to agree on a version.

A fix belongs in the copy that needed it. If the shared library should follow, replace it in its
own pull request.
