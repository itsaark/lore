import { defineConfig } from 'astro/config'
import sitemap from '@astrojs/sitemap'

export default defineConfig({
  site: 'https://abiographer.com',
  integrations: [sitemap()],
  build: { inlineStylesheets: 'never' },
  vite: { build: { assetsInlineLimit: 0 } }
})
