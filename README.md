# osless

Source for [osless.net](https://osless.net), the home of OSless: an open-source
technical community for systems that run without an operating system. The site
covers bare-metal runtimes, direct state, and reproducible execution contracts.

The site is an Astro project under `www/`. Astro is the build step. The shipped
page is static HTML, CSS, and a small amount of vanilla JavaScript. It loads no
fonts, no frameworks, and no third-party resources.

## Structure

This is a monorepo. The site lives in `www/`; RFCs, target manifests, build
notes, and failure logs live beside it as the community record grows. One
history and one CI keep the site and the record in step. Split `www/` into its
own repository only if the site needs an independent release cadence or
contributor base.

## Develop

```
cd www
npm install
npm run dev
npm run build
npm run preview
npm run check
```

## Deploy

Cloudflare Pages project `osless-www`, served at `https://osless.net`.
`.github/workflows/deploy.yml` checks pull requests and deploys `www/dist` on
pushes to `main`.

The Pages project is attached to `osless.net`. If the custom domain is
recreated, add a proxied CNAME for `osless.net` to `osless-www.pages.dev`.

CI deploy needs `CF_PAGES_DEPLOY` and `CF_ACCOUNT_ID` repository secrets. The
workflow skips the deploy step with a warning until both exist.
