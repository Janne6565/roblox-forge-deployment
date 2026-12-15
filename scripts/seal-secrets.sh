#!/usr/bin/env bash
# Creates the SealedSecrets for Brixel (namespace roblox-forge). Run it yourself: values you type
# are never printed, random values (DB password, JWT secret, encryption key) are generated and never shown.
#
#   scripts/seal-secrets.sh init          first setup: all secrets
#   scripts/seal-secrets.sh set KEY       (re-)seal one backend key
#        KEY: FORGE_ADMIN_EMAILS | CLAUDE_CODE_OAUTH_TOKEN | ROBLOX_OAUTH_CLIENT_SECRET | GOOGLE_OAUTH_CLIENT_SECRET
#             | FORGE_MAIL_API_KEY | FORGE_ENCRYPTION_KEY (generated, nothing to type)
#   scripts/seal-secrets.sh remove KEY    drop a key that is no longer used
#        (e.g. FORGE_OAUTH_CLIENT_SECRET, ROBLOX_OPEN_CLOUD_API_KEY from the pre-Brixel setup)
#
# Needs kubeseal, kubectl (current context = the cluster), openssl and python3.
set -euo pipefail

NS=roblox-forge
BACKEND_SECRET=roblox-forge-backend-secrets
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT="$ROOT/overlays/main/sealed-secrets"

umask 077
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
CERT="$WORK/cert.pem"

fetch_cert() {
  kubeseal --fetch-cert > "$CERT"
}

random_secret() {
  openssl rand -hex 32
}

# Base64 of 32 random bytes: the AES-256 key for stored Roblox tokens.
random_key() {
  openssl rand -base64 32
}

# Reads a hidden value into the variable named $2.
ask() {
  local __ask_input
  read -rsp "$1: " __ask_input
  echo >&2
  printf -v "$2" '%s' "$__ask_input"
}

seal_file() { # name -> sealed yaml on stdout, plain secret yaml on stdin
  kubeseal --cert "$CERT" --format yaml
}

seal_raw() { # namespace name -> sealed value on stdout, plain value on stdin
  kubeseal --cert "$CERT" --raw --namespace "$1" --name "$2"
}

# Removes KEY from spec.encryptedData of a SealedSecret file.
remove_encrypted_key() { # file key
  python3 - "$1" "$2" <<'PY'
import sys
path, key = sys.argv[1:3]
lines = open(path, encoding="utf-8").read().splitlines()
start = next(i for i, line in enumerate(lines) if line.strip() == "encryptedData:")
indent = " " * (len(lines[start]) - len(lines[start].lstrip()) + 2)
kept = [line for i, line in enumerate(lines) if not (i > start and line.startswith(f"{indent}{key}:"))]
if len(kept) == len(lines):
    sys.exit(f"{key} is not in {path}")
open(path, "w", encoding="utf-8", newline="\n").write("\n".join(kept) + "\n")
PY
}

# Puts KEY: VALUE under spec.encryptedData of a SealedSecret file (replacing an existing KEY).
upsert_encrypted_key() { # file key value
  python3 - "$1" "$2" "$3" <<'PY'
import sys
path, key, value = sys.argv[1:4]
lines = open(path, encoding="utf-8").read().splitlines()
start = next(i for i, line in enumerate(lines) if line.strip() == "encryptedData:")
indent = " " * (len(lines[start]) - len(lines[start].lstrip()) + 2)
end = start + 1
while end < len(lines) and lines[end].startswith(indent):
    end += 1
entry = f"{indent}{key}: {value}"
for i in range(start + 1, end):
    if lines[i].startswith(f"{indent}{key}:"):
        lines[i] = entry
        break
else:
    lines.insert(end, entry)
open(path, "w", encoding="utf-8", newline="\n").write("\n".join(lines) + "\n")
PY
}

init() {
  if [[ -e "$OUT/backend-secrets.yaml" ]]; then
    echo "Secrets already exist. Use 'set KEY' to change a single value." >&2
    echo "(Re-running init would change the DB password, which Postgres only reads on first start.)" >&2
    exit 1
  fi
  fetch_cert

  local admin_emails claude_token roblox_secret mail_api_key ghcr_token ghcr_user
  read -rp "Admin e-mail(s), comma-separated (they sign up without invite code): " admin_emails
  [[ -n "$admin_emails" ]] || { echo "At least one admin e-mail is required." >&2; exit 1; }
  ask "Claude Code token (output of 'claude setup-token')" claude_token
  [[ -n "$claude_token" ]] || { echo "The Claude Code token is required." >&2; exit 1; }
  ask "Roblox OAuth client secret (Enter = set later)" roblox_secret
  ask "Mail Service API key, send-scoped (Enter = no mail)" mail_api_key
  read -rp "GitHub user for ghcr.io pulls [Janne6565]: " ghcr_user
  ghcr_user=${ghcr_user:-Janne6565}
  ask "GitHub token with read:packages (for image pulls)" ghcr_token
  [[ -n "$ghcr_token" ]] || { echo "The ghcr.io token is required." >&2; exit 1; }

  local db_password jwt_secret encryption_key
  db_password=$(random_secret)
  jwt_secret=$(random_secret)
  encryption_key=$(random_key)

  # Values go through a private temp file, not the command line.
  cat > "$WORK/backend.env" <<ENV
DATABASE_PASSWORD=$db_password
FORGE_JWT_SECRET=$jwt_secret
FORGE_ENCRYPTION_KEY=$encryption_key
FORGE_ADMIN_EMAILS=$admin_emails
CLAUDE_CODE_OAUTH_TOKEN=$claude_token
ROBLOX_OAUTH_CLIENT_SECRET=$roblox_secret
FORGE_MAIL_API_KEY=$mail_api_key
ENV
  kubectl create secret generic "$BACKEND_SECRET" -n "$NS" --dry-run=client -o yaml \
    --from-env-file="$WORK/backend.env" | seal_file > "$OUT/backend-secrets.yaml"

  printf 'POSTGRES_PASSWORD=%s\n' "$db_password" > "$WORK/postgres.env"
  kubectl create secret generic roblox-forge-postgres-secrets -n "$NS" --dry-run=client -o yaml \
    --from-env-file="$WORK/postgres.env" | seal_file > "$OUT/postgres-secrets.yaml"

  python3 - "$ghcr_user" "$ghcr_token" > "$WORK/dockerconfig.json" <<'PY'
import base64, json, sys
user, token = sys.argv[1:3]
auth = base64.b64encode(f"{user}:{token}".encode()).decode()
print(json.dumps({"auths": {"ghcr.io": {"username": user, "password": token, "auth": auth}}}))
PY
  kubectl create secret generic ghcr-pull-secret -n "$NS" --dry-run=client -o yaml \
    --type=kubernetes.io/dockerconfigjson --from-file=.dockerconfigjson="$WORK/dockerconfig.json" \
    | seal_file > "$OUT/ghcr-pull-secret.yaml"

  echo "Sealed: $OUT/{backend-secrets,postgres-secrets,ghcr-pull-secret}.yaml"
  [[ -n "$roblox_secret" ]] || echo "Roblox secret left empty: publishing stays off until 'set ROBLOX_OAUTH_CLIENT_SECRET'."
}

set_key() {
  local key=$1 secret_value sealed
  case "$key" in
    FORGE_ADMIN_EMAILS|CLAUDE_CODE_OAUTH_TOKEN|ROBLOX_OAUTH_CLIENT_SECRET|GOOGLE_OAUTH_CLIENT_SECRET|FORGE_MAIL_API_KEY|FORGE_ENCRYPTION_KEY) ;;
    *) echo "Unsupported key: $key" >&2; exit 1 ;;
  esac
  [[ -e "$OUT/backend-secrets.yaml" ]] || { echo "Run 'init' first." >&2; exit 1; }
  fetch_cert
  if [[ "$key" == FORGE_ENCRYPTION_KEY ]]; then
    # Changing it later makes stored Roblox tokens unreadable: users then reconnect Roblox.
    secret_value=$(random_key)
  elif [[ "$key" == FORGE_ADMIN_EMAILS ]]; then
    read -rp "Admin e-mail(s), comma-separated: " secret_value
  else
    ask "$key" secret_value
  fi
  [[ -n "$secret_value" ]] || { echo "Empty value, nothing changed." >&2; exit 1; }
  sealed=$(printf '%s' "$secret_value" | seal_raw "$NS" "$BACKEND_SECRET")
  upsert_encrypted_key "$OUT/backend-secrets.yaml" "$key" "$sealed"
  echo "Updated $key in $OUT/backend-secrets.yaml"
}

remove_key() {
  local key=$1
  [[ -e "$OUT/backend-secrets.yaml" ]] || { echo "Run 'init' first." >&2; exit 1; }
  remove_encrypted_key "$OUT/backend-secrets.yaml" "$key"
  echo "Removed $key from $OUT/backend-secrets.yaml"
}

case "${1:-}" in
  init) init ;;
  set) set_key "${2:?usage: seal-secrets.sh set KEY}" ;;
  remove) remove_key "${2:?usage: seal-secrets.sh remove KEY}" ;;
  *) sed -n '2,14p' "$0"; exit 1 ;;
esac
