// @ts-check
import { defineConfig } from 'astro/config';

// osless.net is served by the Cloudflare Pages project osless-www.
export default defineConfig({
  site: 'https://osless.net',
  compressHTML: true,
  build: {
    inlineStylesheets: 'auto',
  },
});
