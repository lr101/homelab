# Family apps

Dad and Maxim ask their T3 Code agent to put an app online, and it appears at a permanent address:

| Address | Who can open it (Pocket ID group) | Stack |
| :--- | :--- | :--- |
| `https://<app>.papa.dell.lr-projects.de` | `apps-papa` | [`../t3-code-dad`](../t3-code-dad/) |
| `https://<app>.bruder.dell.lr-projects.de` | `apps-bruder` | [`../t3-code-maxim`](../t3-code-maxim/) |

Like everything on `*.dell`, these addresses work only at home or over the VPN.

## How it fits together

Each person's stack has three containers of its own. Nothing is shared between the two people.

```text
browser ─▶ Traefik (Pocket ID group) ─▶ apps container ─▶ PostgreSQL
                                             ▲
                         T3 Code (agent) ────┘ deploy commands
```

- **No access to the server:** none of these containers can control Docker. An agent can only send the commands in
  [`skill/SKILL.md`](skill/SKILL.md) to its own apps container.
- **Broken versions do not go online:** a new version is built and started next to the old one, and replaces it only if
  it answers. Agents cannot change files of running apps.
- **Each app is separate:** own system user, own data folder, own database and login. T3 has no database password.
- **Backups:** daily, and before every deploy or change to the data. The last 7 of each kind are kept.

| File | Purpose |
| :--- | :--- |
| `Dockerfile`, `server.mjs` | The apps container: builds, starts and checks apps, and sets up Caddy in front of them |
| `skill/` | Instructions and command for the agents, mounted read-only into both T3 containers |
| `tests/` | End-to-end tests without Docker |

## Setup

1. **Pocket ID** (<https://sso.lr-projects.de>): create the groups `apps-papa` and `apps-bruder` and add the right person
   to each. Add yourself to both if you want to see their apps. Then add these callback URLs to the client of the Dell's
   Traefik (the one behind `admin.dell`), and allow the groups there if the client is limited to certain groups:
   ```text
   https://*.papa.dell.lr-projects.de/oidc/callback
   https://*.bruder.dell.lr-projects.de/oidc/callback
   ```
2. **Traefik**, which creates the networks. It restarts briefly:
   ```sh
   cd ~/homelab_templates && git pull
   cd dell/traefik && docker compose up -d
   ```
3. **Each person's stack.** For Maxim, do the first deployment in [`../t3-code-maxim`](../t3-code-maxim/README.md)
   instead of the last line. Dad's T3 restarts, which interrupts running agents:
   ```sh
   cd ~/homelab_templates/dell/t3-code-dad      # then the same in ../t3-code-maxim
   sudo install -d -o 1000 -g 1000 claude-data claude-data/skills
   [ -e apps.env ] || (umask 077; echo "POSTGRES_PASSWORD=$(openssl rand -hex 32)" > apps.env)
   docker compose up -d --build
   ```
4. **Try it:** tell the agent in that T3 "Make a small page that says hello and put it online". Open the link in a private
   window. An account outside the group must be refused.

## Good to know

- **Backups stay on the Dell**, in `apps-data/backups`. Copy `apps-data` elsewhere to survive a broken disk. It contains
  the apps, their data and database dumps, but it belongs to root because it also holds passwords.
- **Do not change `POSTGRES_PASSWORD` later:** PostgreSQL only reads it on its first start.
- **Apps can reach the internet and the home network,** like T3 itself.
- **Limits per person:** 2 GB of memory for all apps, 512 MB for PostgreSQL. Change them in the stack's
  `docker-compose.yml`.
- **Updates:** `docker compose up -d --build` in the person's stack. Their apps restart. Keep PostgreSQL at version 17:
  a newer major version cannot read the existing files.

## Tests

```sh
python3 -m unittest discover -s dell/family-apps/tests -v
```
