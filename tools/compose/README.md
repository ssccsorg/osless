# compose

Turns a scenario into the units it needs, and says which are ready.

Needs python3 and a git checkout. Takes a manifest and prints one row per unit with `ready` or
`missing`, and a count. `--json` emits the same rows. `--lock` emits each row with the content
behind it: the tree oid of `tools/<unit>` at HEAD, and the blob and mode of every file in it.

A copy of a unit elsewhere compares against that tree, so a citation survives a rebase of the
tools tree and does not depend on where the copy lives. A ready row with no tree fails the command,
because a lock that cannot be checked is not a lock.

It does not run anything, build a unit, know what a role does, or fetch a missing unit.

Pairs with every unit in the tools tree: the manifest names them, and the planner checks the tree
against it. A missing row is the next unit to write.

`gap.json` names a unit that is not in the tools tree, so the missing path is exercised by a file
rather than by the tree happening to be short. `test_plan.py` checks the table, the gap, and the
tree of every ready row:

    python3 test_plan.py
