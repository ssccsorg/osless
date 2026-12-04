# osless

Source for [osless.net](https://osless.net). One HTML file with inline CSS, one
plain-text mirror, no build, no runtime, no client-side JavaScript.

## Files

```
www/index.html      the page
www/manifest.txt    the same content as plain text
www/_headers        Cloudflare Pages security and cache headers
```

Edit `index.html` and `manifest.txt` together. The deployed CSP sets
`script-src 'none'`.

## Run

```
python3 -m http.server 4321 --directory www
```

Open `http://127.0.0.1:4321/`.

## Verify

```
curl -sI https://osless-www.pages.dev/ | grep -i content-security-policy
curl -s https://osless-www.pages.dev/manifest.txt | head -3
```

The first command prints a CSP containing `script-src 'none'`. The second prints
`OSLESS`, `osless.net`, and `kernel: none`.

## Deploy

Push to `main`. CI checks `www/` on pull requests and deploys it to Cloudflare
Pages `osless-www` on pushes with `CF_PAGES_DEPLOY` and `CF_ACCOUNT_ID` from the
`cloudflare-pages` environment, restricted to `main`. The custom domain is a
proxied CNAME from `osless.net` to `osless-www.pages.dev`.

DNS and HTTPS setup: `.github/workflows/cf-setup.yml`, run manually with
`CF_DNS_TOKEN` in the same environment.

## Contribute

Open a PR from a branch and self-merge once the check passes. Workflow changes
need the owner's review. There is no required folder structure. See
[CONTRIBUTING.md](CONTRIBUTING.md).
