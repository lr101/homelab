# Family apps

Ask the agent in T3 Code to put an app online, and it appears at a permanent address:

| Address | Who can approve access to live data (Pocket ID group) | Stack |
| :--- | :--- | :--- |
| `https://<app>.apps.dell.lr-projects.de` | `homelab-admin` | [`../t3-code`](../t3-code/) |
| `https://<app>.papa.dell.lr-projects.de` | `apps-papa` | [`../t3-code-dad`](../t3-code-dad/) |
| `https://<app>.maxim.dell.lr-projects.de` | `apps-maxim` | [`../t3-code-maxim`](../t3-code-maxim/) |

**The apps have no sign-in: everyone on the VPN can open every app** and see or change what it offers. The `allow-vpn-ips`
middleware in [`../traefik/dynamic/oidc-middleware.yml`](../traefik/dynamic/oidc-middleware.yml) is what protects them, so
never remove it or route these addresses through Ionos. Turn on WireGuard to open them, also at home: LAN addresses get a
`403`. Only the approval page `approve.…` (see below) asks for a Pocket ID sign-in.

## How it fits together

Each person's stack has its own T3, apps and PostgreSQL containers. Their apps and data are never shared.

```text
browser ─▶ Traefik (VPN only) ─▶ apps container ─▶ PostgreSQL
                                      ▲
       T3 Code (agent) ─▶ relay ──────┘ commands only
```

- **No access to the server:** the apps containers cannot control Docker. An agent can only send the commands in
  [`skill/SKILL.md`](skill/SKILL.md) to its own apps container.
- **No direct access for agents:** T3 and the apps container share no network. The relay passes on only the port for
  commands, so an agent cannot open an app's own port.
- **Broken versions do not go online:** a new version is built and started next to the old one, and replaces it only if
  it answers. Agents cannot change files of running apps.
- **Each app is separate:** own system user, own data folder, own database and login. T3 has no database password.
- **Live data needs approval:** an agent that wants to load a page, read logs, use the database, restore a backup or delete
  an app gets a link to `https://approve.<papa|maxim|apps>.dell.lr-projects.de`. There, the user signs in with Pocket ID,
  sees what the agent wants and why, and decides. Reading is allowed for 1 hour, either one page or everything (all pages,
  the database and the logs); every change of data needs its own approval. The page does not show SQL, the log does. `apps-data/approvals.log` records this.
  The agent notices the decision and continues by itself.
- **Builds see no live data:** they run as another system user, without the database login and data folder, and cannot
  connect to running apps. They do get the app's settings.
- **Backups:** daily, and before every deploy or change to the data. The last 7 of each kind are kept.
- **Deleting an app** drops its database at once and keeps a last backup and the log for 7 days for recovery, then
  removes them too, so nothing of the app is left afterwards.

| File | Purpose |
| :--- | :--- |
| `Dockerfile`, `server.mjs` | The apps container: builds, starts and checks apps, and sets up Caddy in front of them |
| `relay.mjs` | Passes commands from T3 on to the apps container |
| `confine.py` | Keeps builds from connecting to running apps |
| `approval-page.mjs` | The page for approving access to live data |
| `skill/` | Instructions, command and MCP server for the agents, mounted read-only into the T3 containers |
| `skill/capabilities.md` | What can run and how it connects. Update it when the `Dockerfile` or limits change |
| `tests/` | End-to-end tests without Docker |

## Setup

1. **Pocket ID** (<https://sso.lr-projects.de>): create the groups `apps-papa` and `apps-maxim` and add the right person
   to each. They decide who can approve requests, not who can open the apps. Then add these callback URLs to the client
   of the Dell's Traefik (the one behind `admin.dell`), and allow the groups there if the client is limited to certain groups:
   ```text
   https://approve.apps.dell.lr-projects.de/oidc/callback
   https://approve.papa.dell.lr-projects.de/oidc/callback
   https://approve.maxim.dell.lr-projects.de/oidc/callback
   ```
2. **Traefik**, which creates the networks. It restarts briefly:
   ```sh
   cd ~/homelab_templates && git pull
   cd dell/traefik && docker compose up -d
   ```
3. **Each person's stack.** For Maxim, do the first deployment in [`../t3-code-maxim`](../t3-code-maxim/README.md)
   instead of the last line. Each T3 restarts, which interrupts running agents:
   ```sh
   cd ~/homelab_templates/dell/t3-code-dad      # then the same in ../t3-code-maxim and ../t3-code
   sudo install -d -o 1000 -g 1000 claude-data claude-data/skills
   [ -e apps.env ] || (umask 077; echo "POSTGRES_PASSWORD=$(openssl rand -hex 32)" > apps.env)
   docker compose up -d --build
   ```
   In `../t3-code`, also run `sudo install -d -o 1000 -g 1000 skills/deploy-app` before the last line.
4. **Try it:** tell the agent in that T3 "Make a small page that says hello and put it online". Open the link with
   WireGuard on: the page appears without a sign-in. With WireGuard off, it must not open. `https://approve.<…>` must ask
   for a sign-in and refuse an account outside the group.

## MCP server

The skill's commands are also available as MCP tools, which show agents which of them change data. Each T3 container adds
the server `family-apps` to Claude Code and Codex when it starts (`../t3-code/entrypoint.sh`). It appears in new threads.
It runs in the T3 container because it reads the app's folder there.

## What the approval does not stop

- **Deploys need no approval, and deployed code can use the app's data.** An agent that ignores its rules could deploy code
  that sends data somewhere.
- **Do not sign in to Pocket ID in T3's built-in browser.** Agents can use that browser and approve their own requests.
- Opening a page can also trigger something in some apps, so the hour for reading is not strictly read-only for pages.
- Everyone in the group of an app address can approve requests for those apps.
- **Any device on the VPN can open the apps**, so an agent that controls a browser on one can see their pages without
  approval. T3's own containers are not VPN clients and get a `403`.

## Good to know

- **Backups stay on the Dell**, in `apps-data/backups`. Copy `apps-data` elsewhere to survive a broken disk. It contains
  the apps, their data and database dumps, but it belongs to root because it also holds passwords.
- **Do not change `POSTGRES_PASSWORD` later:** PostgreSQL only reads it on its first start.
- **Apps can reach the internet and the home network,** like T3 itself.
- **Memory limits** for T3, all apps together, and PostgreSQL: 3 GB, 1.5 GB and 384 MB for Dad and Maxim, 8 GB, 2 GB and
  512 MB in `../t3-code`. Change them in the stack's `docker-compose.yml`.
- **Updates:** `docker compose up -d --build` in the person's stack. Their apps restart. Keep PostgreSQL at version 17:
  a newer major version cannot read the existing files.

## Tests

```sh
python3 -m unittest discover -s dell/family-apps/tests -v
```
