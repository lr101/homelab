# Monitoring

Monitoring answers two questions quickly: **is every app reachable right now?** and **are the servers and hard drives healthy?** All central monitoring tools run in [`medion/logging/`](../medion/logging/).

## The four tools (and when to use each)

| Tool | URL | What it answers |
| :--- | :--- | :--- |
| **Glance** | `https://home.lr-projects.de` | Quick bookmark page with green/red status dots for every public and private service. |
| **Uptime Kuma** | `https://uptime.medion.lr-projects.de` (VPN + SSO) | Detailed uptime history, response times, and outage alerts for every website and service. |
| **Grafana** | `https://grafana.medion.lr-projects.de` (VPN + SSO) | Deep dashboards for CPU, RAM, disk space, Docker containers, Synology NAS disks, DNS stats, and backup runs. |
| **Prometheus / InfluxDB** | `prometheus.medion...` / `influx.medion...` (VPN) | The underlying metric databases that feed Grafana (you rarely need to open them directly). |

## How metrics flow

```mermaid
flowchart LR
    T1["Telegraf<br/>(Medion, ThinkPad, Ionos)"] -->|CPU, RAM, Disk, Docker| Influx["InfluxDB<br/>(Medion)"]
    T2["Synology Telegraf<br/>(SNMP)"] -->|Disk Temp, Bad Sectors, RAID| Influx
    Backup["Autorestic<br/>(Nightly Backups)"] -->|Backup Size & Exit Code| Influx
    AdGuard["AdGuard Exporters<br/>(Ionos & Medion)"] -->|DNS Query & Block Metrics| Prom["Prometheus<br/>(Medion)"]
    Influx --> Grafana["Grafana Dashboards & Alerts"]
    Prom --> Grafana
```

- **Server metrics (Telegraf → InfluxDB):** Every 10 seconds, [`shared/telegraf/`](../shared/telegraf/) collects CPU, memory, swap, disk I/O, network stats, and Docker container metrics from Medion, ThinkPad, and Ionos.
- **NAS drive health (Synology Telegraf → InfluxDB):** [`synology/telegraf/telegraf.conf`](../synology/telegraf/telegraf.conf) polls the NAS every 60 seconds over SNMP for disk status, temperatures, bad sectors, and RAID health.
- **Backup health (Autorestic → InfluxDB):** Every nightly backup reports duration, added bytes, and `exit_code` (`0` = OK).
- **DNS stats (AdGuard Exporter → Prometheus):** [`medion/logging/prometheus/prometheus.yml`](../medion/logging/prometheus/prometheus.yml) scrapes AdGuard metrics every 15 seconds.

## Notifications

Alerts currently go by **email** to `info@lr-projects.de` (documented in [`notifications.md`](../notifications.md)) from Grafana, Uptime Kuma, Watchtower, Nextcloud, Pocket ID, and Monaserver. Moving push alerts to `ntfy` is planned for the future.

## Example: Diagnosing a slow or broken app (3-step triage)

Suppose **Nextcloud** (`https://nextcloud.lr-projects.de`) won't load or feels very slow:

1. **Check Uptime Kuma** (`https://uptime.medion.lr-projects.de`):
   - Is *only* Nextcloud red, or are *all* Medion services red?
   - If only Nextcloud is red, the Nextcloud container likely crashed or is restarting.
   - If every Medion service is red, Medion itself may be offline, rebooting, or disconnected from WireGuard.
2. **Check Grafana** (`https://grafana.medion.lr-projects.de`):
   - Open the host dashboard for **Medion**.
   - Check **CPU**, **Memory**, and **Disk Usage** (a 100% full disk causes databases and Docker containers to stop writing).
   - Check the **Backup** panel to make sure last night's backup didn't leave Nextcloud stuck in maintenance mode.
3. **Inspect the container logs** (via SSH or Cockpit at `https://admin.medion.lr-projects.de`):
   ```bash
   cd ~/homelab_templates/medion/nextcloud
   docker compose ps
   docker compose logs --tail=80 nextcloud
   ```

If everything on Medion is green but public access still fails, check **CrowdSec** on Ionos (`https://crowdsec.ionos.lr-projects.de`) to see whether an IP was temporarily banned.
