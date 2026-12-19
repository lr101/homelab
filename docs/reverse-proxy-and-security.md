# Reverse Proxy, HTTPS & Security

Every web service in this homelab uses a real HTTPS URL (`https://...lr-projects.de`) with a valid Let's Encrypt certificate—even private apps that are never exposed to the internet. **Traefik** handles routing and certificates on every Docker host, and **CrowdSec** protects the public gateway on Ionos.

## How Traefik works across the homelab

Each host runs its own Traefik reverse proxy on ports `80` and `443`:

- **Ionos Traefik** ([`ionos/traefik/`](../ionos/traefik/)): The public front door. It inspects incoming internet traffic with **CrowdSec**, terminates HTTPS, and forwards *only* explicitly allowed public services (like Nextcloud, Pocket ID, Glance, and Stick-It) over the WireGuard tunnel to Medion or ThinkPad.
- **Medion, ThinkPad & Dell Traefik**: Listen on the local/VPN network, automatically discover containers via Docker labels (`traefik.enable=true`), attach SSO middleware when requested, and proxy HTTPS traffic to the container's internal port.

## Automatic HTTPS without opening port 80

Normally, Let's Encrypt verifies domain ownership by connecting to your server on public port 80—which doesn't work for private VPN-only servers.

Instead, every Traefik instance uses the **Cloudflare DNS-01 challenge**:

1. Traefik asks Let's Encrypt for a certificate (for example, `immich.medion.lr-projects.de` or wildcard `*.dev.dell.lr-projects.de`).
2. Traefik uses a scoped Cloudflare API token (stored in `.env`) to create a temporary DNS TXT record automatically.
3. Let's Encrypt checks the TXT record and issues a trusted certificate, which Traefik renews automatically before it expires.

The Synology NAS uses the same Cloudflare DNS-01 approach via `acme.sh` (see [`synology/ACME_SETUP.md`](../synology/ACME_SETUP.md)).

## Public security: CrowdSec WAF & IP blocking

Public servers get scanned constantly by bots. On Ionos, every `websecure` (port 443) request passes through the **CrowdSec bouncer** plugin before reaching any app:

- **Community blocklists & log analysis:** CrowdSec reads Traefik's access logs (`/var/log/traefik/access.log`) and bans IPs that probe for vulnerabilities or brute-force logins.
- **AppSec (WAF):** Inspects HTTP requests in real time (`crowdsec:7422`) to block common web attacks (SQL injection, path traversal, exploit payloads).
- **VPN trusted range:** WireGuard IPs (`10.217.236.0/24`) are trusted, and admin routes on Ionos require **both** `allow-vpn-ips@file` and `oidc-auth@file`.

## Example 1: Expose a new private app with HTTPS

Add these labels to any container connected to the external `frontend` Docker network:

```yaml
services:
  notes:
    image: example/notes:latest
    networks:
      - frontend
    labels:
      - traefik.enable=true
      - traefik.docker.network=frontend
      - traefik.http.routers.notes.rule=Host(`notes.medion.lr-projects.de`)
      - traefik.http.routers.notes.entrypoints=websecure
      - traefik.http.routers.notes.tls=true
      - traefik.http.routers.notes.tls.certresolver=cloudflare
      - traefik.http.routers.notes.middlewares=oidc-auth@file
      - traefik.http.services.notes.loadbalancer.server.port=3000
```

Run `docker compose up -d`. Within seconds, Traefik requests a certificate and serves the app at `https://notes.medion.lr-projects.de` behind Pocket ID SSO.

## Example 2: Unban someone blocked by CrowdSec

If a family member gets a `403 Forbidden` page on Nextcloud from a shared Wi-Fi or after too many wrong login attempts:

1. Connect to WireGuard and open **CrowdSec Manager**: `https://crowdsec.ionos.lr-projects.de`.
2. Open the **Decisions** (or **IP Management**) tab and search for their public IP address.
3. Delete the active ban decision.
4. To prevent future false positives for a trusted static IP, add it under **Allowlists** (never modify Traefik's `allow-vpn-ips` middleware; see [`ionos/traefik/README.md`](../ionos/traefik/README.md)).
