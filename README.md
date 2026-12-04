# osless

Source for [osless.net](https://osless.net). One HTML file with inline CSS, one
plain-text mirror, no build, no runtime, no client-side JavaScript.

```
www/index.html      the page
www/manifest.txt    the same content as plain text
www/_headers        Cloudflare Pages security and cache headers
```

Edit `index.html` and `manifest.txt` together. The deployed CSP sets
`script-src 'none'`.

Preview:

```
python3 -m http.server 4321 --directory www
```

Open `http://127.0.0.1:4321/`.

Deploy: push to `main`. CI checks `www/` on pull requests and deploys it to
Cloudflare Pages `osless-www` on pushes with `CF_PAGES_DEPLOY` and
`CF_ACCOUNT_ID`. The custom domain is a proxied CNAME from `osless.net` to
`osless-www.pages.dev`.

DNS and HTTPS setup: `.github/workflows/cf-setup.yml`, run manually with
`CF_DNS_TOKEN`.
