# compose

Turns a scenario into the units it needs, and says which are ready.

Needs python3. Takes a manifest and prints one row per unit with `ready` or `missing`, and a count.
It does not run anything, build a unit, or know what a role does.

Pairs with every unit on the shelf: the manifest names them, and the planner checks the shelf
against it. A missing row is the next unit to write.
