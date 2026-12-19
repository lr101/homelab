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

{{tables}}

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
