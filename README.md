# roblox-forge-deployment

Kustomize manifests for **Roblox Forge** on `k3s-01`, served at
https://roblox-forge.jannekeipert.de. ArgoCD (`roblox-forge` Application in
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

## Sign-in

The backend runs with `FORGE_AUTH_MODE=authentik`: every page needs a sign-in via
sso.jannekeipert.de, and only members of the Authentik group **`roblox-forge-admins`** get in.
The provider/application/group are declared in `cluster-deployment`
(`infrastructure/authentik-roblox-forge-blueprint.yaml`). Add yourself to the group in the
Authentik admin UI.

## Secrets

All secrets are SealedSecrets, created with `scripts/seal-secrets.sh` (run it yourself; it never
prints a value):

```sh
claude setup-token                 # long-lived token for your Claude subscription
scripts/seal-secrets.sh init       # asks for that token, the Roblox key (optional) and a ghcr read token
scripts/seal-secrets.sh set ROBLOX_OPEN_CLOUD_API_KEY   # later, once the Roblox key exists
```

| SealedSecret | Keys |
|---|---|
| `roblox-forge-backend-secrets` | `DATABASE_PASSWORD`, `FORGE_JWT_SECRET`, `FORGE_OAUTH_CLIENT_SECRET`, `CLAUDE_CODE_OAUTH_TOKEN`, `ROBLOX_OPEN_CLOUD_API_KEY` |
| `roblox-forge-postgres-secrets` | `POSTGRES_PASSWORD` (= `DATABASE_PASSWORD`) |
| `ghcr-pull-secret` | dockerconfigjson for ghcr.io (the images are private) |
| `authentik-secrets` (in `cluster-deployment`) | `ROBLOX_FORGE_OAUTH_CLIENT_SECRET` (= `FORGE_OAUTH_CLIENT_SECRET`) |

The backend Deployment has `reloader.stakater.com/auto: "true"`, so a changed secret restarts it.

## Claude subscription in the cluster

Generation runs the Claude Code CLI inside the backend pod with `CLAUDE_CODE_OAUTH_TOKEN`, i.e. on
your Claude subscription and its usage limits. Keep it a personal tool: the sign-in gate is what
stops others from spending your quota.
