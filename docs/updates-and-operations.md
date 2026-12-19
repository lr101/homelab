# Updates & Everyday Operations

Keeping a homelab reliable means applying security patches promptly without waking up to surprise breakages. This homelab splits updates into three safe layers and provides browser-based admin panels so everyday tasks don't always require SSH.

## Three layers of updates

| Layer | Tool | Schedule / Behavior |
| :--- | :--- | :--- |
| **1. Docker containers** | **Watchtower** ([`shared/watchtower/`](../shared/watchtower/)) | Runs nightly at **03:00**. Updates **only** containers labeled `com.centurylinklabs.watchtower.enable=true`, cleans up old images, and emails a summary to `info@lr-projects.de`. Sensitive or custom apps (like databases or custom builds) stay `manual`. |
| **2. Linux OS packages** | **Delayed Upgrades** ([`scripts/setup-delayed-updates.py`](../scripts/setup-delayed-updates.py)) | Installs **security updates immediately** (`unattended-upgrades` on Debian, `dnf5-automatic` on Fedora), while quarantining non-security package updates for **96 hours (4 days)** so broken upstream releases are caught before hitting our servers. |
| **3. Pinned versions in Git** | **Renovate** ([`renovate.json`](../renovate.json)) | Watches Dockerfiles, GitHub Actions, and pinned image tags in the repository and opens Pull Requests when newer major/minor versions come out. |

### Checking OS update status on a server

```bash
sudo delayed-upgrades status      # Show packages waiting in the 96-hour quarantine
sudo delayed-upgrades check       # Preview eligible updates without installing
journalctl -u delayed-upgrades.service -n 30
```

See [`scripts/AUTOMATIC_DELAYED_UPDATES.md`](../scripts/AUTOMATIC_DELAYED_UPDATES.md) for installation and details.

## Browser-based server administration (Cockpit)

You don't need to remember SSH commands to check CPU usage, read system logs, or reboot a host. Three hosts expose **Cockpit** behind VPN + Pocket ID SSO:

- **Medion:** `https://admin.medion.lr-projects.de`
- **Dell:** `https://admin.dell.lr-projects.de`
- **Ionos:** `https://admin.ionos.lr-projects.de`
- **Synology NAS (DSM):** `https://nas.lr-projects.de`

Inside Cockpit, you can inspect live CPU/RAM graphs, check disk space, browse systemd logs, open an in-browser **Terminal**, or safely reboot the machine.

## Quick troubleshooting playbook

Keep this checklist handy when something stops working:

| Problem | Most likely cause | What to do |
| :--- | :--- | :--- |
| **Private URL (`.medion`, `.thinkpad`, `.dell`) won't load at all** | WireGuard VPN is off, or device isn't using internal DNS (`10.217.236.1`). | Turn WireGuard **On** and retry. Check `nslookup immich.medion.lr-projects.de`. |
| **VPN is connected, pings work, but HTTPS pages hang or uploads stall** | WireGuard MTU is too high for the fiber/mobile link. | Lower `MTU` in the WireGuard client config (try `1360` or `1280`). See [VPN](./vpn.md). |
| **Browser shows `502 Bad Gateway` or `404`** | Target container crashed, is starting up, or isn't attached to the `frontend` network. | Check `docker compose ps` and `docker compose logs --tail=50` in that service's folder. |
| **Public site shows `403 Forbidden`** | CrowdSec banned your current public IP. | Check `https://crowdsec.ionos.lr-projects.de` over VPN and remove the active decision. |
| **Medion has no internet/DNS right after a reboot** | Reboot overwrote `/etc/resolv.conf`. | Run `sudo systemctl restart wg-quick@wg0` on Medion. |
| **Sign-in loop or "Access denied" at Pocket ID** | Your Pocket ID user isn't in the required group (e.g., `t3-code-papa`). | Check group membership in `https://sso.lr-projects.de`. |

## Example: Safely restarting a stuck app (no SSH client needed)

Suppose **Jellyfin** freezes while playing a movie:

1. Connect to WireGuard and open Cockpit on Medion: `https://admin.medion.lr-projects.de`.
2. Sign in with Pocket ID, then click **Terminal** in the left sidebar.
3. Run:
   ```bash
   cd ~/homelab_templates/medion/jellyfin
   docker compose restart
   docker compose logs --tail=30
   ```
4. Refresh `https://jellyfin.medion.lr-projects.de`.

## Useful maintenance reminders

- **Check disk space occasionally:** `df -h` (especially on Medion where Immich photos and Nextcloud files grow).
- **Reclaim unused Docker cache safely** (only removes stopped/unused images, never active volumes):
  ```bash
  docker image prune -f
  ```
- **Verify backups quarterly:** Practice restoring one small file from the NAS using the [Backup strategy](./backups.md) guide so you know your encryption password and restore workflow still work before an emergency happens.
