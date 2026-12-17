import { defineConfig } from 'astro/config';

export default defineConfig({
  output: 'static',
  site: process.env.ASTRO_SITE ?? 'https://tack.pages.dev',
  base: process.env.ASTRO_BASE ?? '/',
  compressHTML: true,
});
