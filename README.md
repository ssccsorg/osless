# OSless · Bare Computing Paradigm

Exploring beyond OS abstractions.

[![Gitter](https://img.shields.io/matrix/osless:gitter.im?server_fqdn=matrix.org&logo=matrix&label=Gitter)](https://matrix.to/#/#osless:gitter.im)

Source for [osless.net](https://osless.net), and the repository the site describes.
The page is the summary for a visitor. This file is the working model.

## The model

```
labs/<lab>/<topic>/    one person or group, one directory per topic
tools/<capability>/    shared tools, gates, and the toolbox image
libs/<library>/        shared source libraries
labs-space/            the projection of lab records, served at space.osless.net
```

`labs/<lab>/` is yours. Each topic under it is a directory you create and answer
for. Starting one needs no approval, and nobody edits another person's directory.

Names sort lexicographically, so nothing needs renumbering and a new topic never
collides with an old one. Recency lives in the commit history, not in the name.

A failed experiment stays in the record. The failure saves the next reader more
time than a clean result.

What a contribution is judged by is in [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).

## Copy and cite

A unit or library is copied. Take what you need into your directory, own that copy
including its bugs, and cite the commit it came from.

```
source: tools/console @ 9f2c1ab
```

A gate is not copied. A lab that edits its own verifier can pass itself, so a gate
runs at a pinned commit and a verdict cites both sides.

```
gate:   9f2c1ab
lab:    3d7e0f1
result: pass
```

Two labs compare because they cite the same gate, not because they share a
dependency tree. Independent work stays independent and is measured on one
instrument.

Three rules follow.

- A unit names a capability first. A shared file carries no part name; an
  implementation for one part sits under the part's official name,
  `tools/toolchain/esp32-s3`, not a vendor's product line.
- A build reads only from its own directory. Nothing outside is an input.
- Shared material changes through its own pull request.

## Tools and image

A unit in `tools/` or a library in `libs/` is source a lab copies and owns. Put a file there when a
lab would open it, edit it, and answer for the copy.

The toolbox image is an environment: one image with the compilers, emulators, and flashers installed.
Put a program there when a lab would install it and never read it.

The two are pinned differently. A unit has no version, and the commit is the lockfile. The image
has a digest, and the digest is the lockfile. A fix in a copy stays in the copy; a fix in the image
reaches every lab at once.

## Why one repository

Monorepo is the wrong word. There is no shared build and no dependency graph, so
the cross-project refactor that justifies one does not apply here.

What one repository buys is comparison. Two labs can disagree about everything and
still be measured on the same gate, because a record names the gate commit and the
lab commit. Separate repositories cannot do that without a shared release process.

The cost is real. CI grows with each directory, copy and cite duplicates fixes, and
discovery depends on this index staying current. Split a lab out when it needs its
own release cadence or access boundary; pool when the value is a shared gate.

## Merge on green

One required check, no approval. `check` reads the diff: the site rules under
`www/`, the lab's own build when a lab changes, nothing otherwise. See
[CONTRIBUTING.md](CONTRIBUTING.md).

## Index

```
www/                                the site, one HTML file
labs/metasmile/execution-witness/   external observer for timing and control flow
labs/README.md                      record format and target contract
tools/                              shared tools, gates, and the toolbox image
libs/                               shared source libraries, copied and cited
labs-space/                         the projection of lab records, and its tests
CODE_OF_CONDUCT.md                  what a contribution is judged by
CONTRIBUTING.md                     the gate and the paths
LICENSING.md                        the three licenses and their paths
```

## The site

`www/index.html` is a single file with inline CSS, no build, no runtime, and no
client-side JavaScript. The deployed CSP sets `script-src 'none'`, so nothing in
the page can execute. `python3 -m http.server 4321 --directory www` serves it.

## Supporting infrastructure

The project's source is `labs/`. Everything else is support: `tools/` carries the shared tools, the
bench gate, and the toolbox image, `libs/` carries the shared source libraries, `www/` and
`labs-space/` serve the record, and `.github/` and the root script run the checks. A copied
upstream snapshot or reference implementation inside a lab is vendored and marked
`linguist-vendored` in `.gitattributes`. None of the support paths or vendored copies is counted in
any measure of the project's code volume.

## Publishing

A merge to `main` publishes `www/` to Cloudflare Pages under the `osless-www`
project. The deploy job runs in an environment restricted to `main` and reads the
account and token from that environment, so another branch cannot reach them.
`osless.net` is a proxied CNAME to the Pages host.

DNS and HTTPS are configured by a manual workflow,
`.github/workflows/cf-setup.yml`, which reads its own token from the same
environment.

## License

Code, tools, and harnesses are Apache-2.0. Hardware designs, boards, pinouts, and
gate or interface definitions are CERN-OHL-P v2. Documentation and experiment
records are CC BY 4.0. The split and the full texts are in
[LICENSING.md](LICENSING.md).
