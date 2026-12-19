# DNS (AdGuard Home)

**DNS** (Domain Name System) translates human-readable addresses like `immich.medion.lr-projects.de` into IP addresses. The homelab uses **AdGuard Home** for both private hostname routing and network-wide ad/tracker blocking.

## Why AdGuard Home instead of Pi-hole?

This homelab previously used Pi-hole, then migrated to **AdGuard Home** for four practical reasons:

- **Cleaner Docker setup:** Single container with two mounted folders (`workdir` and `confdir`) and no extra DHCP/FTL quirks.
- **Built-in wildcard DNS rewrites:** One rule like `*.medion.lr-projects.de → <Medion IP>` routes every service on a machine automatically.
- **Easy metrics:** Pairs cleanly with `adguard-exporter` so query volume and block rates appear in Prometheus and Grafana.
- **Consistent security:** The web UI sits behind Traefik and Pocket ID SSO just like every other admin tool.

## Two AdGuard Home instances

We run two AdGuard Home instances so home devices and VPN clients always have a nearby resolver:

| Instance | Web UI (VPN + SSO) | Who uses it | Primary job |
| :--- | :--- | :--- | :--- |
| **Ionos** | `https://dns.ionos.lr-projects.de` | WireGuard VPN clients (`10.217.236.1`) & Ionos Traefik | Resolves `*.thinkpad`, `*.medion`, `*.dell`, and `*.ionos` to their WireGuard VPN IPs |
| **Medion** | `https://dns.medion.lr-projects.de` | Home LAN devices | Blocks ads at home and resolves internal services directly on the local network |

## How split-horizon DNS works

The same domain family (`*.lr-projects.de`) resolves differently depending on where you are:

```text
Public internet (Cloudflare DNS)
  nextcloud.lr-projects.de  ──▶  Ionos public IP  ──▶  Ionos Traefik ──▶ Medion
  code.dell.lr-projects.de  ──▶  Ionos public IP  ──▶  404 (not publicly routed!)

On WireGuard VPN (Ionos AdGuard Home)
  code.dell.lr-projects.de  ──▶  10.217.236.22 (Dell)   ──▶  Dell Traefik   ──▶ T3 Code
  immich.medion.lr-projects.de ▶ 10.217.236.12 (Medion) ──▶  Medion Traefik ──▶ Immich
```

**Why this is useful:** You get real HTTPS URLs for private apps without opening them to the internet. If someone outside the VPN tries `https://immich.medion.lr-projects.de`, they cannot reach it.

## Example 1: Add a DNS rewrite for a new device or app

Suppose you add a new service on Dell at `notes.dell.lr-projects.de`:

1. Check if a wildcard rewrite (`*.dell.lr-projects.de`) already exists. If it does, you don't need to add anything!
2. Otherwise, open `https://dns.ionos.lr-projects.de` (and `https://dns.medion.lr-projects.de` for home LAN).
3. Go to **Filters → DNS rewrites → Add DNS rewrite**.
4. Enter:
   - **Domain:** `notes.dell.lr-projects.de` (or `*.dell.lr-projects.de`)
   - **Answer:** the target machine's VPN IP (on Ionos) or LAN IP (on Medion).
5. Click **Save**, then test from a terminal:

```bash
nslookup notes.dell.lr-projects.de 10.217.236.1
```

## Example 2: Unblock a website that AdGuard blocked

Sometimes a shopping link or newsletter link fails to open because AdGuard Home blocks a tracking domain.

1. Open `https://dns.medion.lr-projects.de` (at home) or `https://dns.ionos.lr-projects.de` (on VPN).
2. Click **Query Log**.
3. Look for the red **Blocked** entry matching the site you just tried to open.
4. Click **Unblock** next to that domain. (Or use **Dashboard → Disable protection** for a quick 1-minute test.)

## Docker DNS quirk (and our fix)

By default, Docker containers cannot always reach a DNS container running on the same host. We solve this Docker-wide in `/etc/docker/daemon.json` (see [`ionos/adguard/README.md`](../ionos/adguard/README.md) and [`medion/README.md`](../medion/README.md)):

```json
{
  "dns": ["172.17.0.1", "8.8.8.8"]
}
```

On hosts where AdGuard runs locally (like Ionos), UFW also allows Docker subnets to reach port 53:

```bash
sudo ufw allow from 172.16.0.0/12 to any port 53
sudo systemctl restart docker
```

On Medion, `/etc/docker/daemon.json` points containers to Ionos WireGuard DNS first (`10.217.236.1`) with Google DNS (`8.8.8.8`, `8.8.4.4`) as fallback.
