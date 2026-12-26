# Devices and Architecture

The homelab splits workloads across five machines: four Linux hosts running Docker containers and one Synology NAS (Network Attached Storage) for storage and backups. Splitting services by hardware keeps heavy media or coding tasks from slowing down always-on essentials like smart home control.

## How the machines connect

Every machine joins an encrypted WireGuard VPN (Virtual Private Network) hosted on an Ionos VPS (Virtual Private Server) in the cloud.

```mermaid
graph TB
    Internet["Internet Users"] -->|HTTPS| Ionos["Ionos VPS<br/>Traefik + CrowdSec + WireGuard + AdGuard"]
    Clients["Phones & Laptops<br/>(on WireGuard VPN)"] -.->|Encrypted Tunnel| Ionos

    subgraph VPN["Private WireGuard Network (10.217.236.0/24)"]
        Ionos --- Medion["Medion Laptop<br/>GPU, Media, Cloud, SSO, Monitoring"]
        Ionos --- ThinkPad["ThinkPad Laptop<br/>Smart Home, Dashboard, Apps"]
        Ionos --- Dell["Dell Host<br/>T3 Code & Dev Previews"]
        Ionos --- NAS["Synology NAS<br/>RAID Storage & SFTP Backups"]
    end
```

- **Public services** (such as Nextcloud and Pocket ID) enter through Ionos, get checked by CrowdSec, and travel over WireGuard to the home server.
- **Private services** (such as Immich, Jellyfin, Grafana, and T3 Code) are reachable only when your device is on the VPN or home network.

## Device overview

| Device | VPN IP | Location | Role | Hardware strengths | Web admin |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Ionos** | `10.217.236.1` | Cloud VPS | Front door & VPN hub | Static public IP, low power/RAM footprint | `admin.ionos.lr-projects.de` |
| **ThinkPad** | `10.217.236.3` | Parents' basement | Always-on smart home & web apps | Quiet, low power, reliable 24/7 operation | — (SSH) |
| **Medion** | `10.217.236.12` | Parents' basement | Heavy apps, media & monitoring | NVIDIA GPU (hardware transcoding), ample RAM/CPU | `admin.medion.lr-projects.de` |
| **Synology NAS** | `10.217.236.18` | Parents' basement | Storage & backup target | Multi-disk RAID storage, SFTP, SMART/SNMP health monitoring | `nas.lr-projects.de` |
| **Dell** | `10.217.236.22` | Home | AI coding & dev sandboxes | High CPU & RAM headroom (up to 8 vCPU / 8 GB per coding container) | `admin.dell.lr-projects.de` |

## What runs on each device

For the full, auto-generated table of every container, port, and domain, see the root [README.md](../README.md).

### Ionos (Cloud VPS)

Acts as the public gateway because home fiber connections rarely have a reliable static IPv4 address.

- **WireGuard Server + WG-Portal**: Connects all home devices and mobile clients into `10.217.236.0/24`, with live peer management and Pocket ID SSO at `wg.ionos.lr-projects.de`.
- **Traefik + CrowdSec**: Public HTTPS reverse proxy with intrusion blocking and a management UI (`crowdsec.ionos.lr-projects.de`).
- **AdGuard Home**: Private DNS resolver (`dns.ionos.lr-projects.de`) for VPN clients and Ionos routing.
- **Shared agents**: Telegraf (metrics) and Watchtower (container updates).

### Medion (Main Server)

Handles the heaviest workloads, especially anything that benefits from its **NVIDIA GPU** (video transcoding and photo machine learning).

- **Media & photos**: **Immich** (`immich.medion.lr-projects.de`) with NVENC transcoding + **Immich Kiosk** slideshow (`diashow.medion.lr-projects.de`), and **Jellyfin** (`jellyfin.medion.lr-projects.de`) with GPU acceleration.
- **Personal cloud & finance**: **Nextcloud** (`nextcloud.lr-projects.de`) with Collabora/Euro Office and Elasticsearch search; **Actual Budget** (`budget.medion.lr-projects.de`).
- **Core infrastructure**: **Pocket ID** (`sso.lr-projects.de`) for Single Sign-On, **AdGuard Home** (`dns.medion.lr-projects.de`) for home DNS, and **Traefik** for local HTTPS.
- **Monitoring stack**: **Grafana**, **InfluxDB**, **Prometheus**, and **Uptime Kuma**.
- **Custom apps**: **Hiring Scraper / Radius** (`jobs.medion.lr-projects.de`) and **Stick-It Homepage** (`stick-it-home.medion.lr-projects.de`).
- **Shared agents**: Autorestic (backups), Telegraf, Watchtower.

### ThinkPad (Always-On Essentials)

Runs lightweight services that should stay up even when Medion or Dell are busy or rebooting.

- **Smart home**: **Home Assistant** (`ha.thinkpad.lr-projects.de`) backed by MariaDB, plus **Tempserver** (`temppi.thinkpad.lr-projects.de`) for room temperature and humidity sensors.
- **Homelab homepage**: **Glance** (`home.lr-projects.de`) showing bookmarks, news, and live service status.
- **App hosting**: **Stick-It Server** (`monaserver`) with **RustFS** (S3-compatible file storage) and **PostGIS** (spatial PostgreSQL database), plus **IWI Bulletin Board**.
- **Shared agents**: Traefik, Autorestic, Telegraf, Watchtower.

### Dell (Coding & Development)

Dedicated to interactive coding environments so heavy builds and browser sandboxes never starve household apps.

- **T3 Code**: Personal coding workspace (`code.dell.lr-projects.de`) plus wildcard dev previews (`*.dev.dell.lr-projects.de`). Browsers sign in with Pocket ID (group `homelab-admin`).
- **T3 Code for Dad**: Separate, isolated workspace (`code-dad.dell.lr-projects.de`) with its own login group (`t3-code-papa`), workspace, and browser sign-in—no pairing needed.
- **T3 Code for Maxim**: The same for Maxim (`maxim-ai.dell.lr-projects.de`, group `t3-code-maxim`).
- **Family apps**: Apps put online by the agents in T3 Code, at `*.apps.dell.lr-projects.de`, `*.papa.dell.lr-projects.de` and `*.maxim.dell.lr-projects.de`, open to every Pocket ID user. Each T3 Code has its own apps container and PostgreSQL. See [`dell/family-apps/`](../dell/family-apps/).
- **Traefik**: Handles local HTTPS, WebSocket headers, and Pocket ID group checks.

### Synology NAS (Storage & Backups)

Keeps backups physically separate from the laptops running the apps.

- **SFTP backup target**: Receives encrypted nightly Autorestic snapshots from Medion, ThinkPad, and Ionos.
- **Telegraf (with SNMP)**: Reports disk temperatures, bad sectors, and RAID health to InfluxDB/Grafana.
- **Automatic HTTPS**: Uses `acme.sh` with Cloudflare DNS-01 (see [synology/ACME_SETUP.md](../synology/ACME_SETUP.md)).

## Example: Finding where a service lives

Suppose **Immich** stops loading at `https://immich.medion.lr-projects.de`.

1. Look at the middle part of the URL: `immich.` **`medion`** `.lr-projects.de`. That tells you it runs on **Medion**.
2. Open the repo folder [`medion/immich-app/`](../medion/immich-app/) to see its `docker-compose.yml`.
3. To check its health or restart it, connect to **Medion** (via SSH or `https://admin.medion.lr-projects.de`—see [Connecting to devices](./connecting.md)).

Every private service follows this `<app>.<device>.lr-projects.de` naming convention so you always know which machine owns it.
