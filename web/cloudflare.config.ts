// Static site on Cloudflare Workers. Deploy with `pnpm run deploy`.
export default {
  worker: {
    name: 'lore-web',
    compatibilityDate: '2026-12-01',
    workersDev: true,
    domains: ['abiographer.com', 'www.abiographer.com'],
    assets: { notFoundHandling: '404-page' }
  }
}
