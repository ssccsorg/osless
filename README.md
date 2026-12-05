# OSless · Bare Computing Guild

Exploring beyond OS abstractions.

Source for [osless.net](https://osless.net), and the repository the site describes.

The page is a summary for a visitor. This file is the working model for anyone
already inside it.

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

## Merge barrier

One required check, no approval. `check` reads the diff: the site rules when
`www/` changes, the build when a lab changes, nothing otherwise. See
[CONTRIBUTING.md](CONTRIBUTING.md).

## Index

```
www/                                the site, one HTML file and a text mirror
labs/metasmile/execution-witness/   external observer for timing and control flow
libs/                               shared material, currently empty
```

## The site

`www/index.html` is a single file with inline CSS, one plain text mirror, no
build, no runtime, and no client-side JavaScript. Edit `index.html` and
`manifest.txt` together, because the mirror is the same content in plain text.
The deployed CSP sets `script-src 'none'`.

```
python3 -m http.server 4321 --directory www
```

Open `http://127.0.0.1:4321/`.

## Verify

```
curl -sI https://osless-www.pages.dev/ | grep -i content-security-policy
curl -s https://osless-www.pages.dev/manifest.txt | head -3
```

The first prints a CSP containing `script-src 'none'`. The second prints
`OSLESS`, `osless.net`, and `kernel: none`.

## Deploy

Push to `main`. CI checks `www/` on pull requests and deploys it to Cloudflare
Pages `osless-www` on pushes, with `CF_PAGES_DEPLOY` and `CF_ACCOUNT_ID` from the
deployment environment, restricted to `main`. The custom domain is a proxied
CNAME from `osless.net` to `osless-www.pages.dev`.

DNS and HTTPS setup: `.github/workflows/cf-setup.yml`, run manually with
`CF_DNS_TOKEN` in the same environment.
