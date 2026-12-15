# roblox-forge-deployment

Kustomize manifests for **Brixel** (formerly Roblox Forge) on `k3s-01`, served at
https://brixel.live (the old https://roblox-forge.jannekeipert.de and www.brixel.live redirect
there). ArgoCD (`roblox-forge` Application in
`cluster-deployment`) syncs `overlays/main` into the `roblox-forge` namespace.
Nothing here is applied by hand.

| Component | What |
|---|---|
| `base/backend` | Spring Boot backend incl. Claude Code CLI + Rojo; PVC `roblox-forge-worlds` for generated projects |
| `base/frontend` | nginx serving the SPA |
| `base/postgres` | PostgreSQL 18 StatefulSet |
| `overlays/main` | namespace, ingress (`/api` → backend, `/` → frontend, Let's Encrypt), image tags, SealedSecrets |

Image tags in `overlays/main/kustomization.yaml` are owned by CI: pushes to `main` in
`roblox-forge-backend` / `roblox-forge-frontend` build `main-<sha>` images and bump them here
(deploy key secret `DEPLOY_REPO_SSH_KEY`).

## Accounts

Brixel has its own accounts (e-mail + password). Sign-up is invite-only
(`FORGE_INVITE_REQUIRED=true`); the addresses in `FORGE_ADMIN_EMAILS` sign up without a code and
get the admin console (`/admin`), where they create invite codes, adjust per-user limits, grant
credits and watch the build queue. Authentik is no longer involved: the
`authentik-roblox-forge-blueprint.yaml` provider and the `ROBLOX_FORGE_OAUTH_CLIENT_SECRET` key in
`cluster-deployment` can be removed.

Mail goes through the in-cluster Mail Service. Mint a send-scoped key in the Mail Manager and seal
it with `scripts/seal-secrets.sh set FORGE_MAIL_API_KEY`; without it new accounts count as verified
and mails are only logged.

## Roblox OAuth (publishing)

Each user connects their own Roblox account and picks the experiences Brixel may publish to.
Register an OAuth 2.0 app in the Creator Hub (Credentials → OAuth 2.0 apps):

- Redirect URL: `https://brixel.live/api/v1/roblox/oauth/callback`
- Scopes: `openid`, `profile`, `universe:read`, `universe.place:write`, `asset:read`, `asset:write`

Put its client id into `ROBLOX_OAUTH_CLIENT_ID` (config map) and seal the client secret with
`scripts/seal-secrets.sh set ROBLOX_OAUTH_CLIENT_SECRET`. Until both are set, the app works but the
Roblox panels say publishing isn't set up.

## Google sign-in

"Continue with Google" uses the OAuth client "Brixel Web" in Google Cloud project
`brixel-517809` (redirect URIs `https://brixel.live/api/v1/auth/google/callback` and
`http://localhost:8080/api/v1/auth/google/callback`). Client id in the config map, secret via
`scripts/seal-secrets.sh set GOOGLE_OAUTH_CLIENT_SECRET`. While the consent screen is in testing
mode only listed test users can sign in; publish it under Audience for everyone.

## Secrets

All secrets are SealedSecrets, created with `scripts/seal-secrets.sh` (run it yourself; it never
prints a value).

Moving an existing pre-Brixel install over:

```sh
scripts/seal-secrets.sh set FORGE_ADMIN_EMAILS
scripts/seal-secrets.sh set FORGE_ENCRYPTION_KEY          # generated
scripts/seal-secrets.sh set ROBLOX_OAUTH_CLIENT_SECRET
scripts/seal-secrets.sh remove FORGE_OAUTH_CLIENT_SECRET
scripts/seal-secrets.sh remove ROBLOX_OPEN_CLOUD_API_KEY
```

Fresh setup: `claude setup-token`, then `scripts/seal-secrets.sh init`.

| SealedSecret | Keys |
|---|---|
| `roblox-forge-backend-secrets` | `DATABASE_PASSWORD`, `FORGE_JWT_SECRET`, `FORGE_ENCRYPTION_KEY`, `FORGE_ADMIN_EMAILS`, `CLAUDE_CODE_OAUTH_TOKEN`, `ROBLOX_OAUTH_CLIENT_SECRET`, `GOOGLE_OAUTH_CLIENT_SECRET`, `FORGE_MAIL_API_KEY` |
| `roblox-forge-postgres-secrets` | `POSTGRES_PASSWORD` (= `DATABASE_PASSWORD`) |
| `ghcr-pull-secret` | dockerconfigjson for ghcr.io (the images are private) |

The backend Deployment has `reloader.stakater.com/auto: "true"`, so a changed secret restarts it.
`FORGE_ENCRYPTION_KEY` encrypts stored Roblox tokens; changing it later means users reconnect Roblox.

## Claude subscription in the cluster

Generation runs the Claude Code CLI inside the backend pod with `CLAUDE_CODE_OAUTH_TOKEN`, i.e. on
your personal Claude subscription and its usage limits. Serving other people from a personal
subscription is not what it is meant for: fine for a short concept test with a few friends, but
before opening Brixel up, switch to `FORGE_GENERATION_PROVIDER=anthropic-api` with an API key
(billed per use), which the backend already supports. Credits and build limits cap how much each
account can use either way.
