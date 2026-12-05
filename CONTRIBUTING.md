# Contributing

One required check, no approvals. A pull request merges when `check` is green,
and `check` reads every path.

The ethos behind these rules is in [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).

## The gate

`check` selects suites from the diff against the base branch.

| Changed | Runs |
|---|---|
| `www/` | the static site rules |
| `labs/<lab>/<topic>/` | `make lint`, `make test`, `make synth` there |
| anything else | nothing to build, and the check passes |

A failing check blocks the merge. It is the only required reviewer. Enable
auto-merge when you open the pull request and it lands without a second step.

```
gh pr merge --auto --squash --delete-branch
```

No approval is required. `CODEOWNERS` still requests a review on the shared
paths, which is a notification and not a gate.

The administrative bypass exists for a broken gate. If you use it, say why in the
commit message.

## Where work goes

```
labs/<lab>/<topic>/   yours, one directory per topic
libs/<function>/      a shelf you copy from, never link to
```

A lab owns its directory, including a failed experiment, which stays in the
record. A lab copies what it needs from `libs/` and cites the commit it came
from. A shared directory changes through its own pull request.

## Write access

Only a maintainer can press merge, so an outside pull request waits for that one
click. Ask for write access if you contribute regularly.

## The site

Edit `www/index.html` and `www/manifest.txt` together. The deployed CSP sets
`script-src 'none'`, so the site stays free of scripts, build steps, and external
assets.
