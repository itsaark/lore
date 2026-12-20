# Lore

Lore is a privacy-first iPhone journal that turns voice notes into a private iCloud-synced transcript archive and grounded biography entries.

## Repository layout

- `lore/`, `lore.xcodeproj`, `loreTests/`, `loreUITests/`: the iOS application and tests
- `backend/`: the request-ephemeral Lore Processing API, deployed independently to Vercel
- `web/`: the public website at abiographer.com, an Astro static site on Cloudflare Workers
- `architecture.md`: system architecture and product boundaries
- `backend-delivery-plan.md`: requirements, acceptance criteria, and verification gates for remote processing
- `production-runbook.md`: Production-only deployment, verification, rotation, rollback, and incident procedures
- `inference-strategy.md`: remote provider, retention, cost, and latency strategy
- `vision.md`: product vision and near-term scope

Lore intentionally uses a monorepo while the product and team are small. The iOS app, API, and future web app remain separate deployable units, but keeping them in one repository makes contract changes, privacy reviews, and end-to-end pull requests easier to verify.

## Vercel projects

Create Vercel projects by importing this GitHub repository. Do not create a disconnected CLI-owned project.

### Processing API

- Git repository: this repository
- Production branch: `main`
- Root directory: `backend`
- Framework preset: Other
- Node.js version: 24.x
- Project name: `lore`

The API project owns only API domains and server-side secrets. See `backend/README.md` for environment variables and verification commands.

## Website

`web/` is an Astro static site deployed to Cloudflare Workers as `lore-web`. It has its own deploy command and holds no backend credentials. See `web/README.md`.

## Production remote processing

The iOS app contains a provider-neutral HTTPS client. Fireworks and Groq keys stay in Vercel and are never added to the Xcode project.

Simulator builds cannot use App Attest and therefore cannot call Production processing routes. A physical-device Debug build signed by the Lore Apple account uses Apple's development App Attest environment and can exercise the complete Production backend without TestFlight.

All physical-device builds use the source-controlled Production API origin and App Attest-backed, short-lived installation sessions. If the origin changes, update `LoreRemoteServices.productionOrigin` in `RemoteProcessingRuntime.swift`. If App Attest is unsupported or enrollment fails, recording may remain available but processing is deferred; Lore never falls back to a credential embedded in the app.
