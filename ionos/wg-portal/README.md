# WireGuard Portal (WG-Portal v2.3.1)

Self-hosted WireGuard management UI on Ionos (`https://wg.ionos.lr-projects.de`), managing the host `wg0` interface live via Linux netlink (`wgctrl`) without restarting WireGuard or changing existing client configs.

## Architecture (Docker-Independent WireGuard Boot)

- **Boot ownership (`wg-quick@wg0`):** Systemd `wg-quick@wg0.service` stays enabled on the Ionos host (`core.restore_state: false` in WG-Portal). Even if Docker hangs or fails to start on reboot, `wg-quick@wg0` boots directly from `/etc/wireguard/wg0.conf`.
- **Staged + atomic config sync:** WG-Portal (`wgportal/wg-portal:v2.3.1`, pinned; Watchtower auto-updates disabled) writes staged configs to `./data/wg-staged/wg0.conf` (mounted at `/etc/wireguard` inside the container). A host systemd path watcher (`wg-portal-sync-wg0.path`) runs [wg-portal-sync-config.sh](./wg-portal-sync-config.sh), which:
  1. Serializes concurrent updates with `flock` and strips `SaveConfig = true` (so host `wg-quick down` never overwrites `/etc/wireguard/wg0.conf` on shutdown).
  2. Verifies server key identity, `wg-quick strip` syntax, and kernel `wg setconf` inside a disposable network namespace without touching live `wg0`.
  3. Atomically promotes the validated config to `/etc/wireguard/wg0.conf` (mode `0600`) and copies it to `./data/wg-validated/wg0.conf` for backup.
  - `wg-quick@wg0.service` has no dependency on Docker or `wg-portal-sync-wg0.path`; its last atomically promoted `/etc/wireguard/wg0.conf` stays usable even if both stop.

## Access, SSO & Recovery

- **VPN-only via Traefik:** Routed by `ionos/traefik/dynamic/ionos-services.yml` at `https://wg.ionos.lr-projects.de` with `allow-vpn-ips` (`10.217.236.0/24`).
- **Firewall:** Host UFW denies WAN IPv4/IPv6 access to ports `8888` and `8787`, allowing port `8888/tcp` only from Traefik's `frontend` Docker subnet.
- **Pocket ID SSO:** Enabled in [config/config.yml](./config/config.yml) with credentials in `.env` (callback URL: `https://wg.ionos.lr-projects.de/api/v0/auth/login/pocket-id/callback`). Users in a Pocket ID group matching `WG_PORTAL_OIDC_ADMIN_GROUP_REGEX` (default `^(admin|admins|vpn-admins)$`) are granted admin access.
- **Break-glass access:** Keep `core.disable_admin_user: false` so the local admin account in `.env` works if Medion (Pocket ID) is unreachable. If SSH to Ionos is reachable independently of WireGuard, tunnel via `ssh -L 8888:127.0.0.1:8888 <ionos-host>`; if SSH itself only runs over WireGuard, use the **Ionos VPS web console** for out-of-band recovery.

## Storage & Backups

- `config/config.yml`, `docker-compose.yml`, and `wg-portal-sync-config.sh` are tracked in Git (no secrets).
- `ionos/.autorestic.yml` runs `shared/backup/hooks/sqlite-hook.py` (SQLite Online Backup API) before each backup to snapshot `data/sqlite.db` -> `data/sqlite.db.snapshot` cleanly, excludes live `sqlite.db*` and `data/wg-staged/*`, and backs up `data/sqlite.db.snapshot`, `data/wg-validated/wg0.conf`, and `.env`.
- Because backups contain both the encrypted DB and its passphrase/keys, ensure strong Restic repository encryption keys are configured in `.autorestic.env`.
- **Do not hand-edit `/etc/wireguard/wg0.conf`** while WG-Portal is active; changes are synced one-way from WG-Portal's database.

## Non-Disruptive Rollback

To stop WG-Portal management **without** restarting `wg0` or dropping active SSH/VPN tunnels:

```bash
sudo systemctl disable --now wg-portal-sync-wg0.path
cd ionos/wg-portal && sudo docker compose down
```

The running kernel `wg0` interface stays up untouched and `/etc/wireguard/wg0.conf` retains the last validated config. Only reconcile live peers with `sudo bash -c 'wg syncconf wg0 <(wg-quick strip /etc/wireguard/wg0.conf)'` if needed; reserve a full `systemctl restart wg-quick@wg0` for Ionos console-assisted recovery.
