#!/usr/bin/env bash
# Runs once inside the VM (cloud-init). Installs a pinned Dokploy with its official installer.
set -euo pipefail

export DOKPLOY_VERSION=v0.31.13
export ADVERTISE_ADDR=10.231.150.10
config=/etc/dokploy/traefik/traefik.yml

if ! docker service inspect dokploy >/dev/null 2>&1; then
  curl -fsSL https://dokploy.com/install.sh -o /root/dokploy-install.sh
  sh /root/dokploy-install.sh
fi
# Dokploy only accepts sign-ins from origins it knows, and by default that is just its own IP address.
docker service update --quiet --env-add BETTER_AUTH_URL=https://dokploy.dell.lr-projects.de dokploy

for _ in $(seq 1 100); do
  [ -f "$config" ] && curl -fs -o /dev/null http://127.0.0.1:3000/api/health && ready=1 && break
  sleep 3
done
[ "${ready:-}" = 1 ] || { echo "Dokploy did not become ready" >&2; exit 1; }

# TLS ends at the Dell's Traefik. Trust its X-Forwarded-* headers so apps know they are on HTTPS.
python3 - "$config" <<'PY'
import sys, yaml
path = sys.argv[1]
with open(path) as f:
    config = yaml.safe_load(f)
config["entryPoints"]["web"]["forwardedHeaders"] = {"trustedIPs": ["10.231.150.1/32"]}
with open(path, "w") as f:
    yaml.safe_dump(config, f, sort_keys=False)
PY
docker restart dokploy-traefik
echo "Dokploy is ready"
