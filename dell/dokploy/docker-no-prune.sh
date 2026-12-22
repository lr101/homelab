#!/bin/sh
# Mounted over `docker` inside the Dokploy container. Dokploy cleans up the whole Docker host, every night by default,
# but this host also runs the homelab. Only untagged images and build cache may be removed.
case "$1 $2" in
  "image prune") exec /usr/bin/docker image prune --force ;;
  "container prune" | "system prune" | "volume prune" | "network prune")
    echo "Skipped on this shared host: docker $*"
    exit 0
    ;;
esac
exec /usr/bin/docker "$@"
