# osless

Source for [osless.net](https://osless.net), the landing page for the open
community building and verifying systems without an operating system.

The site is an Astro project under `www/`.

## Develop

```
cd www
npm install
npm run dev
npm run build
npm run check
```

## Deploy

Cloudflare Pages project `osless-www`, served at `https://osless.net`.
`.github/workflows/deploy.yml` builds on pull requests and deploys `www/dist`
on pushes to `main`.

The Pages project is attached to `osless.net`. If the custom domain is
recreated, add a proxied CNAME for `osless.net` to `osless-www.pages.dev`.

CI deploy needs `CF_PAGES_DEPLOY` and `CF_ACCOUNT_ID` repository secrets.
