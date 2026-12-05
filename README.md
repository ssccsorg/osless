# OSless · Bare Computing Guild

Exploring beyond OS abstractions.

Source for [osless.net](https://osless.net), and the repository the site describes.

The page is a summary for a visitor. This file is the working model.

## The model

Two folders.

```
labs/<lab>/<topic>/    one person or group, one directory per topic
libs/<function>/       reference material, one directory per function
```

Names sort lexicographically. No numbering, nothing to renumber, and a new topic
never collides with an old one. Recency is not in the name; the commit history
carries it.

A lab owns its directory and answers for it. There is no approval gate on
`labs/`. A failed experiment stays in the record, because the failure saves the
next reader more time than a clean result.

What a contribution is judged by is stated in
[CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).

## Shared material

There are two kinds, and the difference matters.

A utility is copied. A lab takes what it needs into its own directory, owns that
copy including its bugs, and cites the commit it came from.

```
source: libs/uart @ 9f2c1ab
```

Nothing links to `libs/`, no build reads from it, and there is no version to
agree on. Drift is a fork, not a conflict.

A gate is not copied. A lab that edits its own verifier can pass itself, so a
gate runs at a pinned commit and a verdict cites both sides.

```
gate:   9f2c1ab
lab:    3d7e0f1
result: pass
```

Comparable results across separate labs come from citing the same gate, not from
a shared dependency tree. That is what lets independent work stay independent and
still be measured on one instrument.

Three rules follow.

- A shelf entry names a function, not a board or a vendor. `libs/uart`, not
  `libs/esp32-uart`; the part belongs to the lab that chose it.
- A lab build reads only from its own directory. Nothing outside it is an input,
  so a change elsewhere cannot silently alter a result.
- Shared material changes through its own pull request. Reaching into it from
  another lab's work is the interference this layout exists to prevent.

## Why one repository

Monorepo is the wrong word for this, and the discipline it normally implies is
refused on purpose. There is no shared build and no dependency graph, so the
atomic cross-project refactor that justifies a monorepo does not apply here.

What one repository buys is comparison. Two labs can disagree about everything
and still be measured on the same gate, because a record names the gate commit
and the lab commit. A result from one room is legible in another without either
room adopting the other's code. Separate repositories cannot do that without a
shared release process, and a shared release process is exactly the dependency
this layout exists to avoid.

So: a commons with private rooms. The rooms cost nothing to enter, and the
commons is only the gate, the shelf, and this index.

The cost is real.

- CI grows with the number of rooms. The check reads the diff, so a room pays for
  its own changes, but shared material has no suite and drifts untested.
- Copy and cite means duplicated fixes. A correction in one room's copy does not
  reach another room until someone carries it.
- Discovery is manual. The index below is the only map, so it has to stay
  current.
- One maintainer with an administrative bypass is a bus factor of one.

Pool when the value is comparison and a shared gate. Split a room into its own
repository when it needs its own release cadence or its own access boundary.
Both choices are legitimate. This one optimises for the first.

## Merge barrier

One required check, no approval. `check` reads the diff: the site rules when
`www/` changes, the build when a lab changes, nothing otherwise. See
[CONTRIBUTING.md](CONTRIBUTING.md).

## Index

```
www/                                the site, one HTML file and a text mirror
labs/metasmile/execution-witness/   external observer for timing and control flow
libs/                               shared material, currently empty
CODE_OF_CONDUCT.md                  what a contribution is judged by
CONTRIBUTING.md                     the gate and the paths
```

## The site

`www/index.html` is a single file with inline CSS, no build, no runtime, and no
client-side JavaScript. `manifest.txt` carries the same content in plain text.
The deployed CSP sets `script-src 'none'`, so nothing in the page can execute.
`python3 -m http.server 4321 --directory www` serves it.

## Publishing

A merge to `main` publishes `www/` to Cloudflare Pages under the `osless-www`
project. The deploy job runs in an environment restricted to `main` and takes
the account and token from that environment, so another branch cannot read them.
`osless.net` is a proxied CNAME to the Pages host.

DNS and HTTPS are configured by a manual workflow,
`.github/workflows/cf-setup.yml`, which reads its own token from the same
environment.
