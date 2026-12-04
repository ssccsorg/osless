# osless

Source for [osless.net](https://osless.net), the home of OSless: an open space
for developers who build and verify systems without an operating system.

The site is one static HTML file with inline CSS and one plain-text mirror.
There is no build, no framework, no runtime, and no client-side JavaScript.
`www/` is the deployable directory.

## Structure

```
www/index.html      the page
www/manifest.txt    the same content as plain text
www/_headers        Cloudflare Pages security and cache headers
www/favicon.svg     icon
www/og.svg          social card source
www/og.png          social card, 1200x630
www/robots.txt
www/sitemap.xml
```

The page and `manifest.txt` state the same content. Change both together.

## Preview

Any static file server works. There is nothing to install.

```
python3 -m http.server 4321 --directory www
```

Open `http://127.0.0.1:4321/` and `http://127.0.0.1:4321/manifest.txt`.

The `_headers` file is applied by Cloudflare Pages, so a plain local server
does not enforce it. The deployed page sets `script-src 'none'`; adding a
script requires changing that policy.

## Deploy

Cloudflare Pages project `osless-www`, served at `https://osless.net`.
`.github/workflows/deploy.yml` runs a static check on pull requests and
deploys `www/` on pushes to `main`.

The Pages project is attached to `osless.net`. If the custom domain is
recreated, add a proxied CNAME for `osless.net` to `osless-www.pages.dev`.

CI deploy needs `CF_PAGES_DEPLOY` and `CF_ACCOUNT_ID` repository secrets. The
workflow skips the deploy step with a warning until both exist. The token is
whitespace-normalized before use.
