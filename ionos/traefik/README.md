# Traefik setup

## Crowdsec

### Frontend (`crowdsec-manager`)

[CrowdSec Manager](https://github.com/hhftechnology/crowdsec_manager) is deployed alongside `traefik` and `crowdsec` in `docker-compose.yml` and exposed at `https://crowdsec.ionos.lr-projects.de`.

**Access & Security**
- No host ports are published; traffic enters only via Traefik.
- Protected by both `allow-vpn-ips@file` (WireGuard VPN `10.217.236.0/24` only) and `oidc-auth@file` (Pocket ID SSO).
- Ensure `https://crowdsec.ionos.lr-projects.de/oidc/callback` is allowed in the Ionos Traefik Pocket ID client (if not already covered by a wildcard) and that `crowdsec.ionos.lr-projects.de` resolves to Ionos over VPN.

**Managing Exceptions & Viewing Data**
- **Allowlists (recommended for IP/CIDR exceptions):** Managed via CrowdSec's native LAPI allowlists (`cscli allowlists`). These apply immediately without reloading and bypass both LAPI decisions/community blocklists and AppSec (WAF) rules.
- **CrowdSec Whitelists:** Writes parser-level whitelists to `/etc/crowdsec/parsers/s02-enrich/mywhitelists.yaml` (persisted in `./crowdsec/allowlist/`). When using the Whitelist tab, only add to **CrowdSec** — `TRAEFIK_DYNAMIC_CONFIG` is intentionally not pointed at `oidc-middleware.yml` so Traefik whitelist writes cannot accidentally modify the `allow-vpn-ips` `sourceRange`.
- **Active Bans / Decisions:** Adding an allowlist only prevents *new* decisions; remove any pre-existing ban for an IP from the **Decisions** or **IP Management** view.
- **Requests & Data Overview:** View alerts, active decisions, CrowdSec metrics, Hub/AppSec rules, and Traefik access log request analytics (top IPs, status codes, HTTP methods, live log streaming) via the Dashboard and Logs tabs.

**Deploy / Apply**
```bash
cd ionos/traefik
docker compose up -d
```


## Docker Network

To remove docker network source masquerading, which can remove the source IP, set the following option:

```json
// /etc/docker/daemon.json
{
  "userland-proxy": false
}
```


