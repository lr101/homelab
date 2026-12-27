# Komodo Multi-Host Migration Plan (AI-Safe Operations)

This plan sets up **Komodo Core v2** on **Medion** with **Komodo Periphery** agents on **Medion** and **ThinkPad** so AI agents in T3 Code (on Dell) can safely operate homelab deployments with per-stack permission tiers (`prod`, `guarded`, `dev`), Git-reviewed configuration changes, and centralized secret management—without ever accessing host `.env` files, `docker inspect`, container shells, or Tier-0 infrastructure.

---

## 1. Permission Tiers (`locked` / `prod` / `guarded` / `dev`)

All stack definitions, tier policies, curated Procedures, and AI RBAC rules are configured in [`komodo/stacks.toml`](../komodo/stacks.toml), which auto-generates [`komodo/resources.toml`](../komodo/resources.toml) via [`scripts/generate_komodo.py`](../scripts/generate_komodo.py) (and `.github/workflows/generate-komodo.yml` on push).

| Tier | Stacks | AI Permissions (`ai-operator`) | What AI **can** do | What AI **cannot** do |
| :--- | :--- | :--- | :--- | :--- |
| **`locked` (Tier 0)** | `ionos/*` (no Periphery), `*/traefik`, `medion/pocket-id`, `medion/komodo`, `shared/*`, `dell/t3-code*` | **`None`** (not registered in Komodo) | Nothing (completely invisible) | Cannot touch VPN, SSO, reverse proxies, backups, Komodo itself, or T3 Code |
| **`prod`** | `medion-immich`, `medion-nextcloud`, `medion-jellyfin`, `medion-logging`, `medion-adguard`, `thinkpad-ha`, `thinkpad-postgis` | **Stack:** `Read` (no `Logs`)<br>**Procedures:** `Execute` on `deploy-*` only | Check container status/health; trigger `deploy-*` after you merge a PR to `main` | Read logs, restart/stop/destroy, edit compose/env, `inspect`, `exec` |
| **`guarded`** | `medion-stick-it-homepage`, `thinkpad-glance`, `thinkpad-iwi-bulletinboard`, `thinkpad-kassensturz`, `thinkpad-monaserver`, `thinkpad-tempserver` | **Stack:** `Read` + `Logs`<br>**Procedures:** `Execute` on `deploy-*` and `restart-*` | Check status, read container logs, deploy merged `main` PRs, restart stack | Stop/destroy stack, edit compose/env, `inspect`, `exec` |
| **`dev`** | `medion-hiring-scraper` *(+ any future dev stacks)* | **Stack:** `Write` + `Logs` + `Inspect` + `Terminal` | Full compose/env iteration, deploy, pull, restart, stop, logs, container inspect, and exec on the dev stack | Cannot touch Tier-0, `prod`, or `guarded` stacks (and still follows `AGENTS.md` secret rules) |

### Getting "a little more flexibility sometimes"

- **Skill-guided escalation ([`komodo/skill/SKILL.md`](../komodo/skill/SKILL.md)):** Whenever an agent hits a permission block on a `prod` or `guarded` stack (for example, needing `Logs` on `medion-immich` or temporary `Execute`/`Terminal` on a `guarded` stack), the `komodo-ops` skill instructs it to present a short temporary-access request with the exact stack, permission, reason, and 10-second Komodo UI steps (`Settings → User Groups → ai-operator`), and to remind you to revoke it once finished.
- **Permanent tier change or per-stack override:** Change a stack's `tier = "dev" | "guarded" | "prod"`, adjust `[tiers.<name>]`, or add per-stack `extra_specific` / `extra_procedures` / `stack_level` overrides in [`komodo/stacks.toml`](../komodo/stacks.toml), push (GitHub Actions auto-regenerates [`komodo/resources.toml`](../komodo/resources.toml) on the branch before merge), merge the PR, and run Resource Sync.
- **Config edits on `prod`/`guarded` still always go through Git PRs:** Because `ai-operator` never has `Write` on `prod` or `guarded` stacks, all `docker-compose.yml` and tracked config changes are reviewed by you in a GitHub PR before `main` can be deployed.

---

## 2. What Happens If Komodo Core (or Medion) Dies?

Komodo is a **control plane only**, not a runtime dependency:

1. **Zero container downtime:** Every running container on ThinkPad, Dell, Medion, and Ionos keeps running normally if Komodo Core stops or Medion reboots.
2. **Immediate fallback to plain `docker compose`:** Because all stacks use `files_on_host = true` in `/srv/homelab/<host>/<stack>` (symlinked to `~/homelab_templates`) and Komodo writes the rendered `.env` to disk on deploy, you can immediately SSH into any host and run:
   ```sh
   cd ~/homelab_templates && git pull
   cd <host>/<stack> && docker compose up -d
   ```
   Zero lock-in—every stack works identically with or without Komodo.
3. **Full recovery of Komodo Core:**
   - `medion/.autorestic.yml` backs up `./komodo` nightly to local storage and Synology NAS (`nas:/backup_medion`), including a consistent `pg_dump` of `komodo-postgres` plus Komodo's `./backups` TOML snapshots and `./keys`.
   - Stack definitions, Procedures, and RBAC live in Git ([`komodo/resources.toml`](../komodo/resources.toml)).
   - Keep `KOMODO_DATABASE_PASSWORD`, `KOMODO_JWT_SECRET`, and your break-glass local admin password in your external password manager (Bitwarden/KeePass).

---

## 3. Secret Migration Strategy (Zero Secrets in Git or AI Context)

Per [`AGENTS.md`](../AGENTS.md), **neither T3 nor local Claude Code ever reads or prints `.env` files**.

- **Phase 1 (Deploy first, keep host `.env` files):** In [`komodo/stacks.toml`](../komodo/stacks.toml), every stack's `env_vars` starts commented out so the generated [`komodo/resources.toml`](../komodo/resources.toml) does not overwrite existing host `.env` files.
- **Phase 2 (Migrate secrets stack by stack):** Run [`scripts/migrate-env-to-komodo.py`](../scripts/migrate-env-to-komodo.py) **yourself** on the host (first with `--dry-run`, then live using a temporary admin API key):
  - The script reads `<stack>/.env` locally, pushes every key to Komodo as a Variable with `is_secret = true` (named `<HOST>_<STACK>_<KEY>`), and prints ONLY the safe `env_vars = [...]` snippet (no secret values!).
  - Paste/uncomment `env_vars` in [`komodo/stacks.toml`](../komodo/stacks.toml), push (or run `python3 scripts/generate_komodo.py`), merge, sync, deploy the stack, and verify it stays healthy.
  - Recommended migration order: **`dev`** (`medion-hiring-scraper`) → **`guarded`** (`thinkpad-tempserver`, `thinkpad-monaserver`) → **`prod`** (`medion-logging`, `thinkpad-postgis`, `medion-immich`, `medion-adguard`, `medion-nextcloud`, `thinkpad-ha`).
- **Files that intentionally stay on the host** (not single-`.env` files):
  - `medion/immich-app/kiosk.env` (Komodo renders one `env_file_path` per stack; `kiosk.env` stays on Medion unless later folded into `.env`).
  - `thinkpad/ha/config/secrets.yaml` (YAML file read by Home Assistant).
  - `thinkpad/monaserver/firebase-token.json` (mounted JSON credential file).
  - Tier-0 `.env` files (`*/traefik/.env`, `medion/pocket-id/.env`, `medion/komodo/.env`, `shared/*/.env`, `dell/t3-code*/.env`).

---

## 4. Phased Rollout Order

1. **Merge this branch to `main`** on GitHub so Medion, ThinkPad, and Dell can `git pull` the new files (`medion/komodo/`, `medion/.autorestic.yml`, `komodo/resources.toml`, `scripts/migrate-env-to-komodo.py`).
2. **Pocket ID (manual, 2 min):** Create an OIDC client in `https://sso.lr-projects.de` for Komodo:
   - Callback URL: `https://komodo.medion.lr-projects.de/auth/oidc/callback`
   - Restrict client access to group `homelab-admin`.
3. **Medion:** Run Prompt 1 with your local Claude Code on Medion (creates `/srv/homelab`, boots `medion/komodo`, installs Medion Periphery).
4. **Komodo Bootstrap (manual, 3 min):**
   - Sign in once via Pocket ID at `https://komodo.medion.lr-projects.de`, then use the bootstrap local admin login to grant Admin to your Pocket ID account.
   - Create Onboarding Keys (`Settings → Onboarding`) for `medion` and `thinkpad`.
   - Create the `ai-operator` Service User (non-admin!) and generate its API key (`X-API-KEY` / `X-API-SECRET`).
   - Add a **Resource Sync** pointing to `komodo/resources.toml` on `main` (`include_resources = true`, `include_user_groups = true`, `include_variables = false`) and run Sync.
5. **ThinkPad:** Run Prompt 2 with your local Claude Code on ThinkPad (creates `/srv/homelab`, installs ThinkPad Periphery outbound to `https://komodo.medion.lr-projects.de`).
6. **Verify + Migrate Secrets:** Test one `dev` deploy (`medion-hiring-scraper`), then run `scripts/migrate-env-to-komodo.py` yourself stack-by-stack.
7. **Dell (T3 Code):** Run Prompt 3 with your local Claude Code on Dell (connects T3 using ONLY the scoped `ai-operator` API key—never admin—and verifies RBAC boundaries).
8. **Ionos:** **Skip completely.** Do not install Periphery on Ionos so WireGuard, CrowdSec, and public Traefik stay air-gapped.

---

## 5. Prompts for Local Claude Code on Each Server

> Every prompt below respects [`AGENTS.md`](../AGENTS.md) and `.claude/settings.json`: Claude Code will never read or print `.env` files, and will stop and ask you whenever a secret or onboarding key needs to be entered.

### Prompt 1 — Medion (Komodo Core + Medion Periphery)

```text
We are setting up Komodo Core v2 and Komodo Periphery on Medion following
`docs/komodo-migration-plan.md` and `medion/komodo/README.md`.

Strictly follow AGENTS.md: NEVER read, print, cat, or inspect any `.env` file or secret.

Please do the following steps in order, stopping to ask me whenever a secret or
manual UI step is needed:

1. Pull the latest `main` branch in `~/homelab_templates` and verify `git status` is clean.
2. Create a stable symlink `/srv/homelab` pointing to the absolute path of
   `~/homelab_templates` (`sudo ln -sfn "$(pwd)" /srv/homelab`) and verify
   `stat -Lc %U /srv/homelab` returns the repo owner user and
   `runuser -u "$(stat -Lc %U /srv/homelab)" -- git -C /srv/homelab status -sb` works.
3. Validate `medion/komodo/docker-compose.yml` with `docker compose config --quiet`
   (after checking whether `medion/komodo/.env` exists; if it does not exist yet,
   STOP and tell me to copy `medion/komodo/.env.example` to `.env`, `chmod 600 .env`,
   fill in the DB/JWT/admin/Pocket-ID secrets, and confirm before starting).
4. Once I confirm `medion/komodo/.env` is ready, start the stack with
   `docker compose -f medion/komodo/docker-compose.yml up -d`, check `docker compose ps`
   and `docker compose logs --tail=50`, and confirm `komodo-postgres`, `komodo-ferretdb`,
   and `komodo-core` are all healthy and reachable via `https://komodo.medion.lr-projects.de`.
5. Pause and ask me to:
   - Log into Komodo via Pocket ID and enable my Pocket ID user as Admin.
   - Generate an Onboarding Key in Komodo UI for server `medion`.
6. Once I provide the command / onboarding confirmation (or tell me the exact one-line
   command to run myself so the onboarding key never enters chat!), install Komodo
   Periphery v2 as a systemd service connecting outbound to
   `https://komodo.medion.lr-projects.de` as `medion`, verify `systemctl status periphery`
   is active, and confirm `medion` shows Connected in Komodo.
7. Validate `medion/.autorestic.yml` syntax (do NOT print `.autorestic.env`) so the new
   `komodo` backup location is ready for the next nightly backup.
```

### Prompt 2 — ThinkPad (ThinkPad Periphery)

```text
We are connecting ThinkPad to Komodo Core (running on Medion at
`https://komodo.medion.lr-projects.de`) following `docs/komodo-migration-plan.md`.

Strictly follow AGENTS.md: NEVER read, print, cat, or inspect any `.env` file,
`secrets.yaml`, or `firebase-token.json`.

Please do the following steps in order:

1. Pull the latest `main` branch in `~/homelab_templates` and verify `git status` is clean.
2. Create the stable symlink `/srv/homelab` pointing to `~/homelab_templates`
   (`sudo ln -sfn "$(pwd)" /srv/homelab`) and verify:
   - `stat -Lc %U /srv/homelab` returns the repo owner user
   - `runuser -u "$(stat -Lc %U /srv/homelab)" -- git -C /srv/homelab pull --ff-only origin main` succeeds cleanly
   - All compose files referenced in `komodo/resources.toml` for `thinkpad` exist under `/srv/homelab/thinkpad/...`.
3. Verify ThinkPad can reach `https://komodo.medion.lr-projects.de` over WireGuard
   (`curl -fsSI https://komodo.medion.lr-projects.de`).
4. Give me the exact one-line `setup-periphery.py` command to run myself (so the
   Onboarding Key does not need to be pasted into chat) that installs Komodo Periphery v2
   as a systemd service connecting outbound to `https://komodo.medion.lr-projects.de`
   as `thinkpad`.
5. After I run it, verify `systemctl status periphery` is active and check its logs
   for any connection or permission errors.
```

### Prompt 3 — Dell (Enable `komodo-ops` in T3 Code with the Scoped `ai-operator` Key)

```text
We are enabling the already-configured `komodo-ops` skill and MCP server in
`dell/t3-code` using ONLY the scoped non-admin `ai-operator` Service User API key,
following `docs/komodo-migration-plan.md`.

Strictly follow AGENTS.md: NEVER read, print, or commit any `.env` file or API secret.

Please do the following steps in order:

1. Pull `main` in `~/homelab_templates` and verify Dell can reach
   `https://komodo.medion.lr-projects.de` over WireGuard.
2. Create the read-only skill mount point on Dell if it does not exist yet:
   `sudo install -d -o 1000 -g 1000 ~/homelab_templates/dell/t3-code/skills/komodo-ops`
3. Validate `dell/t3-code/docker-compose.yml` with `docker compose config --quiet`.
4. Stop and ask me to add `KOMODO_API_KEY` and `KOMODO_API_SECRET` from the scoped
   non-admin `ai-operator` Service User (NOT an admin key!) into
   `dell/t3-code/.env`. Do NOT add Komodo keys to `t3-code-dad` or `t3-code-maxim`,
   and do NOT install Komodo Periphery on Dell.
5. Once I confirm `dell/t3-code/.env` is updated, recreate `t3-code` with
   `docker compose -f dell/t3-code/docker-compose.yml up -d`.
6. Run `docker exec --user node t3-code-server python3 /home/node/.agents/skills/komodo-ops/scripts/komodo.py check-rbac`
   and confirm:
   - `tier0_leaked` is empty (`ok: true`)
   - `prod` stacks allow `status` and reject `logs`
   - `guarded` stacks allow `status` and `logs`
   - `dev` stack (`medion-hiring-scraper`) allows full `Write`/`Logs`/`Inspect`/`Terminal`.
```

---

## 6. Optional: Temporary Admin Handoff vs. GitOps Setup

You do **not** need to give T3 a permanent admin account to finish setup—[`komodo/resources.toml`](../komodo/resources.toml) already defines all 14 stacks, 19 curated Procedures, and the `ai-operator` RBAC group declaratively in Git:

1. **Recommended (Zero admin key shared with AI):**
   - You create one **Resource Sync** in Komodo UI pointing at `komodo/resources.toml` on `main` and click **Execute Sync**.
   - Every stack, Procedure, and RBAC permission is created automatically from Git, and you review every future change as a Git PR.
   - You run [`scripts/migrate-env-to-komodo.py`](../scripts/migrate-env-to-komodo.py) yourself on Medion/ThinkPad so secrets go straight from `.env` → Komodo without touching any LLM.

2. **Alternative (If you want me in T3 to configure & test Komodo for you directly):**
   - Create a **temporary** admin API key in Komodo UI labeled `temp-setup-t3`, give it to this thread via secret delivery (never paste permanently into `.env`), let me configure/verify the Resource Sync, servers, and `ai-operator` RBAC via Komodo's API, **and then immediately revoke `temp-setup-t3`** in Komodo UI once you've verified everything looks right.
   - Even in this mode, still run `scripts/migrate-env-to-komodo.py` yourself on Medion/ThinkPad so your service `.env` secrets stay out of T3.
