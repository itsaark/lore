# Lore

Run these commands from `web/` with Node 24 and pnpm.

```sh
pnpm install --frozen-lockfile
pnpm dev
```

Use `pnpm astro check` for type checks and `pnpm build` to generate the static site in `dist/`. Run `pnpm preview` to serve the build locally.

## TestFlight

Set `testflightUrl` in `src/config.ts` to the public invitation URL and rebuild. An empty string shows “Coming soon to TestFlight” as plain text. A URL turns all three placements into “Join the beta” links.

## Deploy

The site is a static Cloudflare Worker named `lore-web`, configured in `cloudflare.config.ts`. Sign in once with `cf auth login`, then run `pnpm run deploy`. It is separate from the Vercel project that hosts the API.

## Sample life and screenshots

June is fictional. Her days and memories are written in `demo/build-life.py`; run it to regenerate `demo/life.json`, which both the site and the app read. Images are in `demo/images/`, matched by filename.

To retake the app screenshots, run a Debug build in an iPhone Pro Max simulator with:

```sh
xcrun simctl launch booted cascadianpines.lore -LoreDemoLife "$PWD/demo/life.json" -LoreDemoScreen week -AppleLocale "en_US@fw=mon"
```

Screens: `week`, `month`, `days`, `day:2026-12-20`, `memory:boats`, `life:year:1994-06-01`, `story`, `transcript:boats`, `recording`. Demo mode uses an in-memory store and never opens the real journal or iCloud. June's "today" is 2026-12-20, so the days need new dates before retaking the calendar screens later. Save 1320 × 2868 PNGs over the files in `src/assets/screens/`; the Phone component draws the bezel.
