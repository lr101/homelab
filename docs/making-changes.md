# Making Changes (Git Workflow & Manual Deploy)

All homelab service configurations live in one Git repository (`github.com/lr101/homelab`). Every server keeps a local clone of this repository. To change a service, you edit the file in Git, push it, and then manually pull and deploy on the target server.

## Why manual pull and deploy?

- **No surprises:** Changes go live only when you explicitly run `docker compose up -d` on the machine.
- **Easy undo:** Every change is tracked in Git history, so rolling back takes one `git revert` or `git checkout`.
- **Self-updating docs:** Whenever a `docker-compose.yml` or `.autorestic.yml` changes on GitHub, a GitHub Actions workflow runs [`scripts/generate_readme.py`](../scripts/generate_readme.py) and updates the service tables in [`README.md`](../README.md) automatically.

## Repository layout

Folders match physical devices, and each subfolder is one Docker Compose stack:

```text
homelab/
├── dell/          # T3 Code, T3 Code Dad, T3 Code Maxim, Family Apps, Traefik
├── ionos/         # AdGuard Home, Traefik + CrowdSec, WG-Portal
├── medion/        # Immich, Jellyfin, Nextcloud, Pocket ID, Monitoring, AdGuard...
├── thinkpad/      # Home Assistant, Glance, Stick-It (monaserver), PostGIS, Traefik
├── synology/      # Telegraf SNMP config & ACME HTTPS notes
├── shared/        # Stacks deployed on multiple hosts (backup, telegraf, watchtower)
└── scripts/       # README generator, delayed OS updates
```

## Step-by-step example: Change a service and deploy it

Suppose you want to add a new bookmark to the Glance homepage (`thinkpad/glance/config/home.yml`).

### 1. Edit and push the change in Git

On your laptop (or in T3 Code):

```bash
# Make sure you have the latest version first
git pull

# Edit the file (for example, add a bookmark in thinkpad/glance/config/home.yml)
# Then review what you changed:
git diff

# Commit and push
git add thinkpad/glance/config/home.yml
git commit -m "chore(glance): add bookmark for Dad"
git push
```

> **Tip for bigger changes:** Create a branch (`git checkout -b my-change`), push it, and open a Pull Request on GitHub so you can review the diff before merging to `main`.

### 2. Pull and deploy on the target server

Connect to the server over SSH (see [Connecting to devices](./connecting.md)) or open the **Terminal** tab in its Cockpit web UI (such as `https://admin.medion.lr-projects.de`):

```bash
ssh <user>@thinkpad
cd ~/homelab_templates   # Folder where this repo is cloned on the host
git pull
```

Move into the service folder and apply the change:

```bash
cd thinkpad/glance
docker compose up -d
```

Docker Compose recreates only the containers whose config or image changed. If a service only reads a mounted config file and doesn't auto-reload it, restart that container:

```bash
docker compose restart
```

### 3. Verify it worked

Check container status and recent logs:

```bash
docker compose ps
docker compose logs --tail=50
```

Every container should show `Up` (or `Up (healthy)`), with no repeated crash errors in the logs.

## Everyday Docker Compose cheat sheet

Run these commands inside a service folder (such as `medion/jellyfin/`):

| Goal | Command |
| :--- | :--- |
| Start or apply config changes | `docker compose up -d` |
| Update to the latest container image | `docker compose pull && docker compose up -d` |
| Rebuild a custom Dockerfile (e.g., T3 Code) | `docker compose up -d --build` |
| Restart a misbehaving app | `docker compose restart` |
| Follow live logs (`Ctrl+C` to stop) | `docker compose logs -f --tail=100` |
| Stop a stack without deleting data | `docker compose down` |

## How to roll back a bad change

If a deployment breaks an app:

1. Check the last few commits: `git log -n 5 --oneline`.
2. Revert the bad commit on your workstation (`git revert <commit-hash> && git push`), or temporarily check out the previous file on the host.
3. Run `git pull` and `docker compose up -d` on the server.
4. For database or data corruption, restore from last night's snapshot using the [Backup strategy](./backups.md) guide.
