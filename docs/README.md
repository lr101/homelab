# Homelab Documentation

## New here? Start with Getting Started

If you don't know where to begin, follow the **[Getting Started Guide](./getting-started.md)**. It walks you step by step through connecting to the VPN, setting up your passkey login, opening apps, and configuring SSH—without needing to read everything else first.

## What do you want to do?

- **Get set up for the first time (VPN, passkey, SSH):** [Getting Started](./getting-started.md)
- **Open a server in your browser or terminal:** [Connecting to devices](./connecting.md)
- **Fix something that won't load:** [Troubleshooting playbook](./updates-and-operations.md#quick-troubleshooting-playbook) & [Monitoring](./monitoring.md)
- **Change a service or restart a container:** [Making changes (Git & deploy)](./making-changes.md)
- **Recover deleted or broken files:** [Backup strategy](./backups.md#step-by-step-example-restore-a-folder-from-backup)
- **Unblock a site or add a private hostname:** [DNS (AdGuard Home)](./dns.md)

## Reference guides

### Using & connecting
- [Getting Started](./getting-started.md) — First-time walkthrough from VPN and passkeys to SSH and your first deploy.
- [Devices and architecture](./devices.md) — What each machine does (Ionos, ThinkPad, Medion, Dell, Synology NAS) and what runs on it.
- [Connecting to devices](./connecting.md) — Browser access (Cockpit & Synology DSM), SSH keys, `~/.ssh/config` shortcuts, and `scp`.
- [VPN (WireGuard)](./vpn.md) — Private network (`10.217.236.0/24`), adding phones/laptops, and fiber MTU lessons learned.
- [SSO (Pocket ID)](./sso.md) — Passkey sign-in, OIDC vs. Traefik middleware, and group-based access.

### Operating & changing
- [Making changes (Git & deploy)](./making-changes.md) — Repo layout, editing configs, pulling changes, and Docker Compose commands.
- [Komodo & AI-operated deployments](./komodo.md) — Architecture, `prod`/`guarded`/`dev` RBAC tiers, workflows, design Q&A, and setup lessons learned.
- [Komodo migration plan](./komodo-migration-plan.md) — Step-by-step rollout checklist, secret migration helper, and per-server Claude Code prompts.
- [Secret management](./secrets.md) — Keeping `.env` files, keys, and tokens safely out of Git, and rotating secrets.
- [Backup strategy](./backups.md) — Nightly encrypted 3-2-1 backups with Autorestic, DB hooks, and restoring snapshots.
- [Monitoring](./monitoring.md) — Glance, Uptime Kuma, Grafana, InfluxDB, Prometheus, and NAS drive health.
- [Updates & everyday operations](./updates-and-operations.md) — Watchtower, 96-hour delayed OS upgrades, Renovate, Cockpit, and troubleshooting.

### Networking & security under the hood
- [DNS (AdGuard Home)](./dns.md) — Why AdGuard replaced Pi-hole, split-horizon DNS, rewrites, and Docker DNS fixes.
- [Reverse proxy, HTTPS & security](./reverse-proxy-and-security.md) — Traefik, automatic Cloudflare DNS-01 HTTPS, and CrowdSec WAF/blocking.

## Quick bookmarks

- **Dashboard (all links in one place):** `https://home.lr-projects.de`
- **Single Sign-On account:** `https://sso.lr-projects.de`
- **Uptime status (VPN):** `https://uptime.medion.lr-projects.de`
- **Komodo deployments (VPN, admin):** `https://komodo.medion.lr-projects.de`
- **Dad's T3 Code (VPN):** `https://code-dad.dell.lr-projects.de`
- **Maxim's T3 Code (VPN):** `https://maxim-ai.dell.lr-projects.de`
