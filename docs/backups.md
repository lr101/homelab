# Backup Strategy

The homelab runs automated, encrypted nightly backups using **Autorestic** (a declarative wrapper around **Restic**). Every critical service is backed up both locally and to a separate Synology NAS so a dead laptop drive never means lost photos, smart home config, or documents.

## How the 3-2-1 strategy works here

| Copy | Location | Purpose |
| :--- | :--- | :--- |
| **1. Live data** | Service folders on ThinkPad / Medion / Ionos | Active running apps |
| **2. Local backup** | `/backup` on the host (`local` backend) | Fast recovery from accidental file deletion or bad updates |
| **3. Separate device** | Synology NAS over SFTP (`nas:/backup_<device>`) | Survives full drive or laptop failure |

- **Schedule:** Runs nightly at **02:10** (`CRON_SCHEDULE=10 2 * * *` in [`shared/backup/docker-compose.yml`](../shared/backup/docker-compose.yml)).
- **Encryption & deduplication:** Restic encrypts all data before leaving the host and stores only changed chunks, keeping backups fast and compact.
- **Each device owns its plan:** `<device>/.autorestic.yml` lists exactly which folders to back up and which caches/temp files to skip (like Immich thumbnails or Elasticsearch indexes).

## Retention policy

Every host applies the same automatic cleanup (`forget: prune`):

- Keep the **last 5** snapshots
- Keep **7 daily** snapshots
- Keep **4 weekly** snapshots
- Keep **12 monthly** snapshots
- Keep **7 yearly** snapshots

## Consistent database & container hooks

Copying live database files while a database is writing can corrupt the backup. Before Restic runs, Autorestic executes helper hooks in [`shared/backup/hooks/`](../shared/backup/hooks/):

- **Nextcloud:** Turns Nextcloud maintenance mode **on**, dumps MariaDB (`mariadb-hook.py`), backs up the folder, then turns maintenance mode **off**.
- **Home Assistant:** Dumps its MariaDB database (`mariadb-hook.py`).
- **Stick-It & PostGIS:** Creates compressed PostgreSQL dumps (`postgres-hook.py`).
- **Docker image tags:** `docker-tags-hook.sh` saves the exact running container names, image tags, and digests into `.backup/docker-tags.txt` so you can recreate the exact software versions later.

## Backup monitoring

Every `.autorestic.yml` enables the built-in InfluxDB monitor (`monitors: stats`). After every run, Autorestic pushes snapshot duration, added size, file counts, and `exit_code` (`0` = success) to InfluxDB so **Grafana** can graph backup health and alert on failures.

## Step-by-step example: Restore a folder from backup

Suppose an update breaks Traefik's config on **ThinkPad** and you want to restore yesterday's copy from the NAS.

### 1. List available snapshots

SSH into ThinkPad and list snapshots (use `docker exec` while the `autorestic` container is running):

```bash
sudo docker container exec autorestic autorestic exec -av -- snapshots
```

Find the snapshot ID for the location you want (for example, `f291f55a` for `traefik`).

### 2. Restore into a temporary folder

Always restore into a new folder like `.restore` first—never overwrite live files blindly:

```bash
sudo docker container exec autorestic \
  autorestic restore -l traefik --from nas --to /data/.restore f291f55a
```

### 3. Fix permissions and inspect the restored files

```bash
sudo chown -R $USER:$USER ~/homelab_templates/thinkpad/.restore
ls -la ~/homelab_templates/thinkpad/.restore/data/traefik
```

### 4. Replace the broken files and restart the service

Once you verify the restored files look right, copy what you need into `thinkpad/traefik/` and run `docker compose up -d`. Delete `.restore` afterward.

## Adding a new service to backups

1. Add a new entry under `locations:` in `<device>/.autorestic.yml` (pointing `to: [local, nas]` and `monitors: [stats]`).
2. Exclude large regenerable caches (like `*/thumbs/*` or `*/cache/*`).
3. Test the config on the host:
   ```bash
   cd ~/homelab_templates/shared/backup
   sudo docker compose run --rm autorestic autorestic check
   ```
4. For detailed NAS SFTP setup, see [`shared/backup/SETUP_SYNOLOGY.md`](../shared/backup/SETUP_SYNOLOGY.md) and [`shared/backup/README.md`](../shared/backup/README.md).
