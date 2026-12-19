# Homelab Documentation

These guides explain how this homelab works and how to operate it day to day. They are written for anyone who knows their way around a computer and wants to use, change, or troubleshoot services without guessing.

## Start here

If you are new to the homelab, read these guides first:

1. [Devices and architecture](./devices.md) — What machines exist, what each one is good at, and where every app runs.
2. [VPN (WireGuard)](./vpn.md) — How to connect safely from outside the house, and why MTU matters on fiber.
3. [Connecting to devices](./connecting.md) — How to log into servers via browser (Cockpit/DSM) or terminal (SSH).
4. [SSO (Single Sign-On)](./sso.md) — How to sign in to every service with one passkey via Pocket ID.

## All guides

| Guide | What you will learn |
| :--- | :--- |
| [Devices and architecture](./devices.md) | Roles, capabilities, and workloads of ThinkPad, Medion, Dell, Ionos, and Synology NAS. |
| [Connecting to devices](./connecting.md) | Browser access (Cockpit & Synology DSM), SSH key setup, `~/.ssh/config` shortcuts, and `scp`. |
| [VPN (WireGuard)](./vpn.md) | Private network layout (`10.217.236.0/24`), adding devices, and fiber MTU lessons learned. |
| [DNS (AdGuard Home)](./dns.md) | Why AdGuard Home replaced Pi-hole, split-horizon DNS, and adding DNS rewrites. |
| [Making changes (Git & deploy)](./making-changes.md) | Repository structure, editing configs, pulling changes, and deploying with Docker Compose. |
| [Secret management](./secrets.md) | Where passwords and API keys live outside Git, and how to rotate them safely. |
| [Backup strategy](./backups.md) | Nightly encrypted 3-2-1 backups with Autorestic, database hooks, and restoring files. |
| [Monitoring](./monitoring.md) | Checking uptime, server health, NAS disks, and diagnosing slow or broken apps. |
| [SSO (Pocket ID)](./sso.md) | Passkey login, native OIDC vs. Traefik middleware, and group-based access. |
| [Reverse proxy, HTTPS & security](./reverse-proxy-and-security.md) | Automatic HTTPS with Traefik + Cloudflare DNS-01, and CrowdSec attack blocking. |
| [Updates & everyday operations](./updates-and-operations.md) | Automatic updates (Watchtower, delayed OS upgrades, Renovate), Cockpit, and troubleshooting. |

## Quick bookmarks

- **Dashboard (all links in one place):** `https://home.lr-projects.de` (or `https://home.thinkpad.lr-projects.de` over VPN)
- **Single Sign-On account:** `https://sso.lr-projects.de`
- **Uptime status:** `https://uptime.medion.lr-projects.de` (VPN only)
- **Dad's T3 Code:** `https://code-dad.dell.lr-projects.de` (VPN only)
