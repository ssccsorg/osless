# libs

Reference material: utilities, harnesses, and gates worth copying.

One directory per function.

```
libs/<function>/
```

Nothing depends on this tree. A lab copies what it needs into its own directory
and owns that copy, bugs included.

There is no version here, no lockfile, and no build that reads from `libs/`. That
is deliberate. A shared dependency is a place where independent work waits on
other work, and a shelf cannot hold anyone up.

## Copying

A copy cites the commit it came from, next to the work.

```
source: libs/uart @ 9f2c1ab
```

Git addresses content by hash already, so that line is the whole lockfile. When
the copy drifts from the shelf, `git diff 9f2c1ab -- libs/uart` shows how. Drift
is a fork, not a conflict, and nobody has to agree on a version.

A fix belongs in the copy that needed it. If the shelf should follow, replace it
in its own pull request.
