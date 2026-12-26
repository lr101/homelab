# Homelab Templates

This repository contains setup templates, configuration files, and operational guides for my homelab environment. It serves as a centralized location for maintaining and versioning infrastructure-as-code configurations.

## Start here

New to the homelab? Follow the **[Getting Started Guide](./docs/getting-started.md)**—it takes you step by step through:

1. **Connecting to the VPN** so private apps are reachable ([VPN guide](./docs/vpn.md))
2. **Setting up your Passkey** to sign in once everywhere ([SSO guide](./docs/sso.md))
3. **Logging into servers** via browser (Cockpit/DSM) or SSH ([Connecting guide](./docs/connecting.md))
4. **Making changes & recovering safely** with Git, Docker Compose, and backups ([Making changes](./docs/making-changes.md))

See the full **[Documentation Index](./docs/README.md)** for task shortcuts and reference guides (devices, AdGuard DNS, secrets, backups, monitoring, Traefik/CrowdSec, and troubleshooting).

## Applications

### Thinkpad

| Group | Name  | Domain | Ports | Backup | Update | SSO |
| :--- | :---  | :----- | :--- | :----: | :----: | :--: |
| **glance** | Glance | [home](https://home.thinkpad.lr-projects.de) | - | ✅ | ✅ | - |
| **ha** | Homeassistant | [ha](https://ha.thinkpad.lr-projects.de) | - | ✅ | ✅ | ✅ |
|  | Mariadb | - | `3306` | ✅ | ✅ | - |
| **iwi_bulletinboard** | App | - | - | - | ✅ | - |
| **kassensturz** | Kassensturz | [kassensturz](https://kassensturz.thinkpad.lr-projects.de) | - | ✅ | ✅ | ✅ |
| **monaserver** | Stick It Server | [stick-it](https://stick-it.thinkpad.lr-projects.de), [stick-it-admin](https://stick-it-admin.thinkpad.lr-projects.de) | - | ✅ | manual | - |
|  | Rustfs | [minio](https://minio.lr-projects.de), [s3-admin](https://s3-admin.thinkpad.lr-projects.de) | - | ✅ | manual | - |
| **postgis** | Db | - | - | ✅ | ✅ | - |
| **tempserver** | Tempserver | [temppi](https://temppi.thinkpad.lr-projects.de) | `8081` | ✅ | manual | - |
| **traefik** | Reverse Proxy | [traefik](https://traefik.thinkpad.lr-projects.de) | `443, 80` | ✅ | ✅ | ✅ |
| **backup** | Autorestic | - | - | - | ✅ | - |
| **telegraf** | Telegraf | - | - | - | ✅ | - |
| **watchtower** | Watchtower | - | - | - | manual | - |


### Medion

| Group | Name  | Domain | Ports | Backup | Update | SSO |
| :--- | :---  | :----- | :--- | :----: | :----: | :--: |
| **actual-budget** | Actual Server | [budget](https://budget.medion.lr-projects.de) | - | - | ✅ | - |
| **adguard** | Adguardhome | [dns](https://dns.medion.lr-projects.de) | `53` | ✅ | ✅ | ✅ |
|  | Adguard Exporter | - | - | ✅ | ✅ | - |
| **hiring_scraper** | Db | - | - | ✅ | manual | - |
|  | Migrate | - | - | ✅ | manual | - |
|  | App | [jobs](https://jobs.medion.lr-projects.de) | - | ✅ | manual | - |
|  | Worker | - | - | ✅ | manual | - |
|  | Discovery Worker | - | - | ✅ | manual | - |
|  | Search Snapshot Worker | - | - | ✅ | manual | - |
|  | Profile Match Worker | - | - | ✅ | manual | - |
|  | Semantic Search Worker | - | - | ✅ | manual | - |
|  | Job Analysis Worker | - | - | ✅ | manual | - |
|  | Llm | - | - | ✅ | manual | - |
|  | Llm Reranker | - | - | ✅ | manual | - |
|  | Application Preparation Worker | - | - | ✅ | manual | - |
| **immich-app** | Immich Server | [immich](https://immich.medion.lr-projects.de) | - | ✅ | ✅ | ✅ |
|  | Immich Machine Learning | - | - | ✅ | ✅ | - |
|  | Redis | - | - | ✅ | ✅ | - |
|  | Database | - | - | ✅ | ✅ | - |
|  | Immich Kiosk | [diashow](https://diashow.medion.lr-projects.de) | - | ✅ | ✅ | ✅ |
| **jellyfin** | Jellyfin | [jellyfin](https://jellyfin.medion.lr-projects.de) | `8096` | ✅ | ✅ | ✅ |
| **komodo** | Postgres | - | - | ✅ | manual | - |
|  | Ferretdb | - | - | ✅ | manual | - |
|  | Core | [komodo](https://komodo.medion.lr-projects.de) | - | ✅ | manual | ✅ |
| **logging** | Influxdb | [influx](https://influx.medion.lr-projects.de) | - | ✅ | ✅ | - |
|  | Grafana | [grafana](https://grafana.medion.lr-projects.de) | - | ✅ | ✅ | ✅ |
|  | Prometheus | [prometheus](https://prometheus.medion.lr-projects.de) | - | ✅ | ✅ | - |
|  | Uptime Kuma | [uptime](https://uptime.medion.lr-projects.de) | - | ✅ | ✅ | ✅ |
| **nextcloud** | Nextcloud | [nextcloud](https://nextcloud.medion.lr-projects.de) | - | ✅ | ✅ | ✅ |
|  | Cron | - | - | ✅ | ✅ | - |
|  | Elasticsearch | - | - | ✅ | ✅ | - |
|  | Database | - | - | ✅ | ✅ | - |
|  | Redis | - | - | ✅ | ✅ | - |
|  | Euro Office | [office](https://office.lr-projects.de) | - | ✅ | ✅ | - |
| **pocket-id** | Pocket Id | [sso](https://sso.medion.lr-projects.de) | - | ✅ | ✅ | - |
| **stick-it-homepage** | App | [stick-it-home](https://stick-it-home.medion.lr-projects.de) | - | ✅ | manual | - |
| **traefik** | Reverse Proxy | [traefik](https://traefik.medion.lr-projects.de) | `443, 80` | ✅ | ✅ | ✅ |
| **backup** | Autorestic | - | - | - | ✅ | - |
| **telegraf** | Telegraf | - | - | - | ✅ | - |
| **watchtower** | Watchtower | - | - | - | manual | - |


### Ionos

| Group | Name  | Domain | Ports | Backup | Update | SSO |
| :--- | :---  | :----- | :--- | :----: | :----: | :--: |
| **adguard** | Adguardhome | [dns](https://dns.ionos.lr-projects.de) | `53` | ✅ | ✅ | ✅ |
|  | Adguard Exporter | - | - | ✅ | ✅ | - |
| **traefik** | Traefik | - | `443, 80` | ✅ | ✅ | ✅ |
|  | Crowdsec | - | - | ✅ | ✅ | - |
|  | Crowdsec Manager | [crowdsec](https://crowdsec.ionos.lr-projects.de) | - | ✅ | ✅ | ✅ |
| **wg-portal** | Wg Portal | [wg](https://wg.ionos.lr-projects.de) | - | ✅ | manual | ✅ |
| **telegraf** | Telegraf | - | - | - | ✅ | - |
| **watchtower** | Watchtower | - | - | - | manual | - |


### Dell

| Group | Name  | Domain | Ports | Backup | Update | SSO |
| :--- | :---  | :----- | :--- | :----: | :----: | :--: |
| **t3-code** | T3 Code | [code](https://code.dell.lr-projects.de), [*](https://*.dev.dell.lr-projects.de) | - | - | ✅ | ✅ |
|  | T3 Code Apps | - | - | - | manual | ✅ |
|  | T3 Code Apps Relay | - | - | - | manual | - |
|  | T3 Code Postgres | - | - | - | manual | - |
| **t3-code-dad** | T3 Code Dad | [code-dad](https://code-dad.dell.lr-projects.de) | - | - | manual | ✅ |
|  | T3 Code Dad Apps | - | - | - | manual | ✅ |
|  | T3 Code Dad Apps Relay | - | - | - | manual | - |
|  | T3 Code Dad Postgres | - | - | - | manual | - |
| **t3-code-maxim** | T3 Code Maxim | [maxim-ai](https://maxim-ai.dell.lr-projects.de) | - | - | manual | ✅ |
|  | T3 Code Maxim Apps | - | - | - | manual | ✅ |
|  | T3 Code Maxim Apps Relay | - | - | - | manual | - |
|  | T3 Code Maxim Postgres | - | - | - | manual | - |
| **traefik** | Reverse Proxy | [traefik](https://traefik.dell.lr-projects.de) | `443, 80` | - | ✅ | ✅ |




## Homelab setup

The homelab uses a WireGuard VPN hosted on an Ionos VPS with a public IP to securely connect remote devices (ThinkPad, Medion, Dell, Synology NAS, and mobile devices) in a private network (`10.217.236.0/24`).

**Internet Access:** External clients connect via HTTPS to the public IP, where Traefik and CrowdSec inspect and route allowed public services over the encrypted VPN tunnel.

**Internal Access:** Clients connected to the VPN use AdGuard Home DNS and access private services directly without exposing them to the public internet.

Network Architecture:

```mermaid
graph TB
    subgraph Internet["🌐 Internet"]
        Users["External Users<br/>VPN Clients"]
    end
    
    subgraph Ionos["Ionos VPS - Public IP"]
        PublicIP["Public IP Address"]
        WGServer["WireGuard Server"]
        TraefikProxy["Traefik + CrowdSec"]
    end
    
    subgraph VPN["🔒 WireGuard VPN Network (10.217.236.0/24)"]
        TP["💻 ThinkPad<br/>Home Assistant, Glance,<br/>Stick-It, PostGIS"]
        MD["💾 Medion<br/>Immich, Jellyfin, Nextcloud,<br/>Pocket ID, Monitoring, AdGuard"]
        DL["🖥️ Dell<br/>T3 Code & Dev Previews"]
        NAS["📦 Synology NAS<br/>Backups & Storage"]
        Mobile["📱 Mobile & Client Devices"]
    end
    
    Users -->|HTTPS| PublicIP
    PublicIP --> TraefikProxy
    TraefikProxy -->|Routes Public Services| WGServer
    WGServer -->|Encrypted Tunnel| VPN
    Mobile -.->|VPN Connection| WGServer
```




## Purpose

The goal of this repository is to:
- Maintain version control of configuration files
- Document setup procedures
- Backup setup procedures
- Share deployment configs with friends :)

## Getting Started

Each application folder contains the used setup (mostly docker-compose.yml) and the used configuration files with exempted secrets.
