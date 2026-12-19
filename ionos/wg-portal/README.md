# WireGuard Portal (WG-Portal v2.3.1)

Self-hosted WireGuard management UI on Ionos (`https://wg.ionos.lr-projects.de`), managing the host `wg0` interface live via Linux netlink (`wgctrl`) without restarting WireGuard or changing existing client configs.

## Architecture (Docker-Independent WireGuard Boot)

- **Boot ownership (`wg-quick@wg0`):** Systemd `wg-quick@wg0.service` stays enabled on the Ionos host (`core.restore_state: false` in WG-Portal). Even if Docker hangs or fails to start on reboot, `wg-quick@wg0` boots directly from `/etc/wireguard/wg0.conf`.
- **Staged + atomic config sync:** WG-Portal (`wgportal/wg-portal:v2.3.1`, pinned; Watchtower auto-updates disabled) writes staged configs to `./data/wg-staged/wg0.conf` (mounted at `/etc/wireguard` inside the container). A host systemd path watcher (`wg-portal-sync-wg0.path`) runs [wg-portal-sync-config.sh](./wg-portal-sync-config.sh), which:
  1. Strips `SaveConfig = true` (so host `wg-quick down` never overwrites `/etc/wireguard/wg0.conf` on shutdown).
  2. Verifies server key identity, `wg-quick strip` syntax, and (when root + `ip netns` is available) `wg setconf` inside a disposable network namespace without touching live `wg0`.
  3. Atomically promotes the validated config to `/etc/wireguard/wg0.conf` (mode `0600`) and copies it to `./data/wg-validated/wg0.conf` for backup.
  - `wg-quick@wg0.service` has no dependency on Docker or `wg-portal-sync-wg0.path`; its last atomically promoted `/etc/wireguard/wg0.conf` stays usable even if both stop.

## Safe Sandbox Test on a Separate Port (`wg1` / `51821/udp`)

To test the entire migration, Pocket ID login, live peer updates, and atomic `wg1.conf` sync on Ionos **without touching production `wg0`**:

```bash
# 1. Create wg1 (51821/udp, 10.217.237.0/24), open UFW 51821/udp, run full migration,
#    save a ready-to-scan test client config + QR code, and verify wg0 is untouched
sudo ./scripts/migrate-wireguard-to-wg-portal.sh --test-sandbox

# 2. When finished testing, remove wg1/test DB/UFW rule (keeps .env with your OIDC creds!)
sudo ./scripts/migrate-wireguard-to-wg-portal.sh --cleanup-test-sandbox
```

*(Override defaults with `--test-interface`, `--test-port`, and `--test-subnet` if needed; `wg0`, `51820`, and `10.217.236.0/24` are blocked by safety guards.)*

## One-Shot Migration from `wg-quick@wg0`

Run on the Ionos VPS from the repository root while `wg0` is up:

```bash
# 1. Dry run first: checks kernel == disk parity and shows detected settings/peers
sudo ./scripts/migrate-wireguard-to-wg-portal.sh --dry-run

# 2. Run the live migration (prompts for Pocket ID OIDC credentials)
sudo ./scripts/migrate-wireguard-to-wg-portal.sh
```

What the script checks and performs:
1. **Strict kernel-vs-disk parity check:** Compares `wg show wg0 dump` against `/etc/wireguard/wg0.conf` (server key, listen port, peer public keys, PSK hashes, and `AllowedIPs`) and aborts if disk-only or kernel-only peers exist.
2. **Pre-launch firewall check:** Verifies UFW default incoming is `deny`/`reject`, rejects public `8888`/`8787` rules, and allows only Traefik's `frontend` Docker subnet to reach port `8888/tcp`.
3. **Backup & safe `.env` generation:** Backs up `/etc/wireguard/wg0.conf` (`chmod 600`), prompts for Pocket ID OIDC credentials, and atomically writes a properly quoted `.env` (`mode 600`) without ever `source`-ing it in Bash.
4. **Live import & interface hardening:** Imports live `wg0` via netlink, explicitly enables `SaveConfig: true`, fixes `PeerDefNetwork` to exclude the `/32` host IP (and verifies `/api/v1/peer/prepare/wg0` is collision-free), applies allowlisted defaults/hooks without mutating physical interface fields, and renames imported peers.
5. **Atomic promotion & invariant verification:** Installs `wg-portal-sync-wg0.path`, atomically promotes the validated `/etc/wireguard/wg0.conf`, and verifies pre-migration kernel == post-migration kernel == promoted `/etc/wireguard/wg0.conf` (exiting nonzero on any mismatch).

## Access, SSO & Recovery

- **VPN-only via Traefik:** Routed by `ionos/traefik/dynamic/ionos-services.yml` at `https://wg.ionos.lr-projects.de` with `allow-vpn-ips` (`10.217.236.0/24`).
- **Pocket ID SSO:** Enabled in `config/config.yml` (credentials prompted during migration and stored in `.env`). Create the Pocket ID client (`https://sso.lr-projects.de`) with callback URL:
  `https://wg.ionos.lr-projects.de/api/v0/auth/login/pocket-id/callback`
  After migration, test an actual Pocket ID sign-in to confirm `preferred_username` and `groups` claims match `WG_PORTAL_OIDC_ADMIN_GROUP_REGEX` (default `^(admin|admins|vpn-admins)$`) and that non-admin users do not receive admin rights.
- **Break-glass access:** Keep `core.disable_admin_user: false` so the local admin account in `.env` works if Medion (Pocket ID) is unreachable. If SSH to Ionos is reachable independently of WireGuard, tunnel via `ssh -L 8888:127.0.0.1:8888 <ionos-host>`; if SSH itself only runs over WireGuard, use the **Ionos VPS web console** for out-of-band recovery.

## Storage & Backups

- `config/config.yml`, `docker-compose.yml`, and `wg-portal-sync-config.sh` are tracked in Git (no secrets).
- `ionos/.autorestic.yml` runs `shared/backup/hooks/sqlite-hook.py` (SQLite Online Backup API) before each backup to snapshot `data/sqlite.db` -> `data/sqlite.db.snapshot` cleanly, excludes live `sqlite.db*` and `data/wg-staged/*`, and backs up `data/sqlite.db.snapshot`, `data/wg-validated/wg0.conf`, and `.env`.
- Because backups contain both the encrypted DB and its passphrase/keys, verify strong Restic repository encryption keys are set in `.autorestic.env` and test a restore before relying on backups.
- **Do not hand-edit `/etc/wireguard/wg0.conf`** while WG-Portal is active; changes are synced one-way from WG-Portal's database.

## Non-Disruptive Rollback

To stop WG-Portal management **without** restarting `wg0` or dropping active SSH/VPN tunnels:

```bash
sudo systemctl disable --now wg-portal-sync-wg0.path
cd ionos/wg-portal && docker compose down
```

The running kernel `wg0` interface stays up untouched and `/etc/wireguard/wg0.conf` retains the last validated config. Only reconcile live peers with `sudo bash -c 'wg syncconf wg0 <(wg-quick strip /etc/wireguard/wg0.conf)'` if needed; reserve a full `systemctl restart wg-quick@wg0` for Ionos console-assisted recovery.
