---
name: komodo-ops
description: Inspect, deploy, restart, and troubleshoot homelab Docker Compose stacks on Medion and ThinkPad through Komodo. Use when the user asks to check container status or logs, deploy merged changes, restart a homelab service, or debug a running homelab stack.
---

# Operate Homelab Deployments via Komodo

Homelab stacks on **Medion** and **ThinkPad** are operated through **Komodo Core** (`https://komodo.medion.lr-projects.de`) using the scoped `ai-operator` API key.

Use the `komodo-ops` MCP tools (`komodo_list`, `komodo_status`, `komodo_logs`, `komodo_deploy`, `komodo_restart`, `komodo_run_procedure`, `komodo_sync`, `komodo_pull`, `komodo_stop`, `komodo_inspect`, `komodo_check_rbac`) if available, or run the CLI directly:

```sh
K="python3 $HOME/.agents/skills/komodo-ops/scripts/komodo.py"
$K list
$K status <stack>
$K logs <stack> --tail 100
$K deploy <stack>
$K restart <stack>
$K run <procedure>
$K sync                # run homelab-sync after a PR to main is merged
```

---

## Permission Tiers

Komodo enforces per-stack RBAC for `ai-operator` (configured in `komodo/stacks.toml`, auto-generated into `komodo/resources.toml`):

| Tier | Stacks | What you can do |
| :--- | :--- | :--- |
| **`locked` (Tier 0)** | `ionos/*`, `*/traefik`, `medion/pocket-id`, `medion/komodo`, `shared/*`, `dell/t3-code*` | Invisible (`None`). Always manual via SSH/Cockpit. Never ask to unlock Tier-0 stacks for routine work. |
| **`prod`** | `medion-immich`, `medion-nextcloud`, `medion-jellyfin`, `medion-logging`, `medion-adguard`, `thinkpad-ha`, `thinkpad-postgis` | `Read` status/services + `deploy-*` Procedure only (after human PR merge to `main`). No `Logs`, no `Restart`, no `Stop`/`Destroy`. |
| **`guarded`** | `medion-stick-it-homepage`, `thinkpad-glance`, `thinkpad-iwi-bulletinboard`, `thinkpad-kassensturz`, `thinkpad-monaserver`, `thinkpad-tempserver` | `Read` + `Logs` + `deploy-*` and `restart-*` Procedures. No `Stop`/`Destroy`, no `Write`/`Inspect`/`Terminal`. |
| **`dev`** | `medion-hiring-scraper` *(and future dev stacks)* | Full `Write` + `Logs` + `Inspect` + `Terminal` directly on the stack. |

---

## Temporary Flexibility (Ask the User When Blocked)

Sometimes debugging or fixing a `prod` or `guarded` stack genuinely needs a permission that `ai-operator` does not have by default—for example:
- **`Logs`** on a `prod` stack (`medion-immich`, `medion-nextcloud`, `thinkpad-ha`) to diagnose a crash,
- **`Execute`** (restart/pull) on a `prod` stack when a container is wedged,
- **`Inspect`** or **`Terminal`** on a `guarded` stack during an incident.

When you hit a permission error (or know a task needs temporary elevated access):

1. **First try everything allowed without escalation** (`status`, Git config files, local validation).
2. **Never try to bypass the block** (never sneak debug commands into `docker-compose.yml` or route around Komodo).
3. **Present a concise temporary-access request directly to the user** using this exact format:

   > **Temporary Komodo permission needed**
   > - **Stack:** `<stack-name>`
   > - **Permission:** `<Logs | Execute | Inspect | Terminal | Write>`
   > - **Why:** `<one short sentence explaining what you need to check or fix>`
   > - **How to enable (10 seconds):**
   >   1. Open <https://komodo.medion.lr-projects.de>
   >   2. Go to **Settings → User Groups → `ai-operator`**
   >   3. On **`<stack-name>`**, enable **`<permission>`** and click **Save**
   >   4. Reply here once enabled and I will continue.

4. **Always remind the user to revoke it when done:** In your final message after finishing the task, explicitly remind them to uncheck that temporary permission on `<stack-name>` in `ai-operator`.

---

## Operating Rules

1. **Git PR first for `prod` and `guarded` config changes.**
   - Edit `docker-compose.yml` or tracked config files on a branch, validate with `docker compose config --quiet`, and open a GitHub PR.
   - Wait for the user to merge to `main`, then run `deploy <stack>` (which pulls `main` via `pre_deploy` and runs `docker compose up -d`), and verify with `status <stack>`.
   - If only a mounted config file changed on an app without hot-reload, run `restart <stack>` afterwards (or ask for temporary `Execute` on `prod`).
2. **Respect secrets everywhere.**
   - Even on `dev` stacks where `Inspect` and `Terminal` are allowed, **never** print, log, or commit secret values, passwords, tokens, or `.env` contents (see `AGENTS.md`).
   - When adding a new secret variable, add `${VAR}` to `docker-compose.yml` and a placeholder to `.env.example`, and ask the user to add the value in Komodo Variables (or run `scripts/migrate-env-to-komodo.py`).
3. **Check `list` or `status` before acting.** Never stop or destroy a stack unless the user explicitly asked for it.
4. **Keep `komodo` changes declarative.** Permanent tier changes belong in `komodo/stacks.toml` (run `python3 scripts/generate_komodo.py` or let GitHub Actions regenerate `komodo/resources.toml` on push) via PR. Once the user merges the PR to `main`, run `sync` (`komodo_sync`) to apply it in Komodo. **Never run `sync` while a temporary UI permission override is active**, as `RunSync` resets `ai-operator` permissions back to Git.
