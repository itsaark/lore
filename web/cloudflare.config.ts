// Static site on Cloudflare Workers. Deploy with `pnpm run deploy`.
export default {
  worker: {
    name: 'lore-web',
    compatibilityDate: '2026-12-01',
    workersDev: true,
    assets: { notFoundHandling: '404-page' }
  }
}
