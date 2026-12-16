# Contributing

One required check, no approvals. A pull request merges when `check` is green.

The ethos behind these rules is in [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).

## Where work goes

```
labs/<lab>/<topic>/   yours, one directory per topic
tools/<function>/     shared tools and the toolbox image, copied and cited
libs/<library>/       shared source libraries, copied and cited
```

A topic that needs a pre-built environment adds `container/` beside its code and
keeps it to its own compose project. The naming and isolation rules are in
[labs/README.md](labs/README.md).

`labs/<lab>/` is yours. Create a topic under it whenever you want: no approval
stands in the way of starting one, and a failed experiment stays in the record.

## The gate

`check` selects suites from the diff against the base branch.

| Changed | Runs |
|---|---|
| `www/` | the static site rules |
| `labs/<lab>/<topic>/` | `make lint`, `make test`, `make synth` there |
| anything else, or a directory without a `Makefile` | nothing to build, and the check passes |

A failing check blocks the merge. It is the only required reviewer. Enable
auto-merge when you open the pull request and it lands without a second step.

```
gh pr merge --auto --squash --delete-branch
```

`CODEOWNERS` requests a review on the shared paths. That is a notification and
not a gate, and any review beyond it is yours to ask for.

The administrative bypass exists for a broken gate. If you use it, say why in the
commit message.

## Shared material

A lab copies what it needs from `tools/` or `libs/` and cites the commit it came from. A shared
tool unit, library, or directory changes through its own pull request. Reaching into shared
material from another lab is the interference this layout exists to prevent.

## Write access

Only a maintainer can press merge, so an outside pull request waits for that one
click. Ask for write access if you contribute regularly.

## License

A contribution is accepted under the license of the path it touches: Apache-2.0
for code, tools, and harnesses, CERN-OHL-P v2 for hardware designs and
interfaces, CC BY 4.0 for documentation and records. See
[LICENSING.md](LICENSING.md). There is no CLA and no copyright assignment.

## The site

`www/index.html` is the whole site. The deployed CSP sets `script-src 'none'`, so
the site stays free of scripts, build steps, and external assets.
