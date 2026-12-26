# Komodo Core (Medion)

Central multi-host Docker Compose control plane (`https://komodo.medion.lr-projects.de`, VPN-only).

For the full multi-host rollout plan, RBAC tiers (`prod` / `guarded` / `dev`), secret migration steps, and per-server Claude Code prompts, see [`docs/komodo-migration-plan.md`](../../docs/komodo-migration-plan.md).

## Design notes

- **Tier 0 (never self-managed):** All containers in this stack carry `komodo.skip=true` and are deployed manually on Medion with `docker compose up -d`.
- **Native OIDC (no Traefik `oidc-auth` middleware):** Traefik proxies `komodo.medion.lr-projects.de` directly to port `9120` so Periphery outbound WebSockets and scoped AI API keys are not intercepted by Traefik's browser OIDC redirect. Browser sign-in is protected by Komodo's native Pocket ID OIDC client (restricted in Pocket ID to `homelab-admin`).
- **Manual upgrades only:** No Watchtower label so Core (`:2`) and remote Periphery agents stay on matching versions.
- **Backups:** Covered by `medion/.autorestic.yml` (`postgres-hook.py` dump of `komodo-postgres` + `./backups` TOML snapshots + `./keys` Ed25519 keypair).

## Quick bootstrap on Medion

1. **Pocket ID (`https://sso.lr-projects.de`):** Create an OIDC client for Komodo:
   - Callback URL: `https://komodo.medion.lr-projects.de/auth/oidc/callback`
   - Allowed group: `homelab-admin`
2. **Create `.env`:**
   ```sh
   cd ~/homelab_templates/medion/komodo
   cp .env.example .env
   chmod 600 .env
   # Fill in KOMODO_DATABASE_PASSWORD, KOMODO_JWT_SECRET, KOMODO_INIT_ADMIN_PASSWORD,
   # KOMODO_OIDC_CLIENT_ID, KOMODO_OIDC_CLIENT_SECRET
   ```
3. **Start Komodo Core:**
   ```sh
   docker compose up -d
   docker compose ps
   ```
4. **Enable your Pocket ID admin user:** Sign in once via Pocket ID at `https://komodo.medion.lr-projects.de`, then sign in with the bootstrap local admin account to enable and grant Admin to your Pocket ID user.
5. **Connect servers:** Create Onboarding Keys in Komodo UI (`Settings → Onboarding`) and install Periphery on Medion, ThinkPad (and optionally Dell) following [`docs/komodo-migration-plan.md`](../../docs/komodo-migration-plan.md).

## Disaster recovery (if Medion / Komodo Core dies)

- **Zero runtime impact:** All containers on ThinkPad, Dell, Medion, and Ionos keep running normally without Komodo Core.
- **Manual Compose still works immediately:** Because every stack uses `files_on_host = true` in `~/homelab_templates/<host>/<stack>` and Komodo writes the rendered `.env` into each stack's directory on deploy, you can immediately SSH into any host and run `git pull && docker compose up -d` manually.
- **Restoring Komodo Core:** Restore `./medion/komodo` from Autorestic (`nas:/backup_medion`), restore the `komodo-postgres` dump from `.backup/`, start `docker compose up -d`, and re-run the `komodo/resources.toml` Resource Sync.
