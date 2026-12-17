#!/usr/bin/env bash
# Stores the Pocket ID client for code-dad.dell in .env without echoing the secret.
set -euo pipefail
cd "$(dirname "$0")"
read -rp 'Client ID: ' id
read -rsp 'Client secret: ' secret; echo
grep -v -E '^DAD_CLIENT_(ID|SECRET)=' .env > .env.new
printf 'DAD_CLIENT_ID=%s\nDAD_CLIENT_SECRET=%s\n' "$id" "$secret" >> .env.new
chmod 600 .env.new && mv .env.new .env
docker compose up -d --force-recreate
echo "Saved. Traefik restarted."
