# libs

Shared equipment: utilities, harnesses, and gates more than one lab uses.

One directory per function, so a consumer finds it without asking.

```
libs/<function>/
```

A lab copies what it needs and promotes only when a second lab would otherwise
copy it. Promotion is its own pull request, with the command, the measurement,
and the failure the material is known not to catch.

A shared directory changes through its own pull request. Reaching into it from
another lab's work is the interference this layout exists to prevent.
