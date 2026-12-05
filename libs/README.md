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

A fix belongs in the copy that needed it. If the material should stay current for
the next reader, replace the shelf copy in its own pull request.
