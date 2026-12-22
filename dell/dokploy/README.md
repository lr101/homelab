# Dokploy for family apps

Dad and Maxim ask their T3 Code agent to put an app online, and it appears at a permanent address:

| Address | Who can open it (Pocket ID group) |
| :--- | :--- |
| `https://<app>.papa.dell.lr-projects.de` | `apps-papa` |
| `https://<app>.bruder.dell.lr-projects.de` | `apps-bruder` |
| `https://dokploy.dell.lr-projects.de` (dashboard) | `homelab-admin`, then a Dokploy login |

Like everything on `*.dell`, these addresses work only at home or over the VPN.

## How it fits together

```text
browser ─▶ Dell Traefik ─▶ Pocket ID group check ─▶ dokploy-traefik ─▶ app
agent   ─▶ Dell Traefik ─▶ API key, few calls    ─▶ dokploy
```

Everything runs in Docker on the Dell. Dokploy starts the apps as Docker Swarm services, on a "swarm" of this one machine.

- **Groups are checked in the Dell's Traefik** (`../traefik/dynamic/dokploy.yml`), on every request, so removing someone
  works at once.
- **API keys reach only the calls the deploy skill needs.** Compose stacks and deleting apps are blocked.

> [!WARNING]
> This setup trusts the people and agents who deploy. Dokploy controls the Dell's Docker, so its owner account is as
> powerful as root on the Dell. A member's API key can also mount host folders such as `/home` into an app, including the
> `.env` files there. The deploy skill never does this, but the key allows it.

## Setup

### 1. Pocket ID

At <https://sso.lr-projects.de>:

1. Create the groups `apps-papa` and `apps-bruder` and add the right person to each. Add yourself to both if you want to
   see their apps.
2. Open the OIDC client of the **Dell's Traefik** (the one behind `admin.dell`) and add these callback URLs:
   ```text
   https://*.papa.dell.lr-projects.de/oidc/callback
   https://*.bruder.dell.lr-projects.de/oidc/callback
   https://dokploy.dell.lr-projects.de/oidc/callback
   ```
3. If that client is limited to certain groups, allow the two new groups as well.

### 2. The Dell

```sh
cd ~/homelab_templates && git pull
(cd dell/traefik && docker compose up -d)     # adds the dokploy-edge network; Traefik restarts briefly

# Once: single-machine Swarm, reachable only from the Dell itself, and the network for the apps
docker swarm init --advertise-addr 127.0.0.1 --listen-addr 127.0.0.1
docker network create --driver overlay --attachable dokploy-network

cd dell/dokploy
(umask 077; printf 'POSTGRES_PASSWORD=%s\nBETTER_AUTH_SECRET=%s\n' "$(openssl rand -hex 32)" "$(openssl rand -hex 32)" > .env)
docker compose up -d
```

Run the `.env` line only once: a new password locks Dokploy out of its database. Existing containers are not affected by
Swarm. If `swarm init` complains about `live-restore`, remove that option from `/etc/docker/daemon.json` first.

### 3. Dokploy

Open <https://dokploy.dell.lr-projects.de>. **The first account becomes the owner**, so create yours right away.

1. Create the projects `papa` and `bruder`.
2. **Settings → Users → Invite member**, once per person: role **Member**, **Initial password**. No mail is sent, so any
   address works as the login name.
3. Edit each member's **Permissions**:
   - **Capabilities**: Services → create, and API & CLI. Leave everything else off.
   - **Projects**: only their own project and its environment.
4. Create a key per member: sign out, sign in as that member, **Settings → Profile → Add API key**. Never use your own
   owner key for an agent.

### 4. Check

```sh
docker compose ps        # all four containers are up, dokploy is healthy
docker run --rm --network frontend curlimages/curl -m 5 http://dokploy:3000    # must fail: only Traefik gets there
```

Then open `https://test.papa.dell.lr-projects.de` in a private window. An account outside `apps-papa` must be refused; a
member sees `404 page not found` until an app exists.

## The deploy skill

The skill `deploy-app` reads its connection from `/workspace/.deploy-app/config.json` inside the T3 container
(`chmod 600`, owned by UID 1000):

```json
{
  "url": "https://dokploy.dell.lr-projects.de",
  "api_key": "KEY_OF_THE_MEMBER",
  "apps_domain": "papa.dell.lr-projects.de"
}
```

To give it to someone, on the Dell. For Dad use `t3-code-dad` and `papa.dell.lr-projects.de`, for Maxim `t3-code-maxim`
and `bruder.dell.lr-projects.de`, each with that person's own key:

```sh
cd ~/homelab_templates/dell
box=t3-code-maxim
for agent in claude codex; do
  sudo mkdir -p $box/$agent-data/skills
  sudo cp -r t3-code/skills/deploy-app $box/$agent-data/skills/
  sudo chown -R 1000:1000 $box/$agent-data/skills
done
sudo install -d -m 700 -o 1000 -g 1000 $box/workspace/.deploy-app
sudo install -m 600 -o 1000 -g 1000 /dev/null $box/workspace/.deploy-app/config.json
sudo nano $box/workspace/.deploy-app/config.json
```

## Good to know

- **Backups:** none yet. Dokploy's settings are in `postgres-data/` and `/etc/dokploy`, app data in Docker volumes.
- **Do not run `docker volume prune --all`** on the Dell: it deletes the data of apps that are stopped.
- **Dokploy's Docker cleanup is limited on purpose** (`docker-no-prune.sh`). By default it deletes every stopped container
  and unused image on the machine each night, including those of other stacks.
- **Apps are not isolated.** An app can call other apps directly, without Pocket ID, and can reach the home network. Give
  an app with sensitive data its own login.
- **Shared origin:** Dokploy lets a member enter any address, so one could place an app under the other's domain. The
  group check still applies there. The skill only uses its own domain.
- **Use Applications, not Compose or templates,** in the dashboard: `dokploy-traefik` only knows the routes of Applications.
  Leave **Settings → Web Server** alone: its Traefik options would claim ports 80 and 443.
- **Deleting an app** is done in the dashboard. Its data volume stays until it is removed.
- **Updating Dokploy:** change the image version in `docker-compose.yml`, then `docker compose up -d`. The update button in
  the dashboard does not work here.

## Remove

This deletes all apps. Their data stays in Docker volumes.

```sh
docker service ls                                     # must list only Dokploy's apps
docker service rm $(docker service ls -q)
docker compose down
docker network rm dokploy-network && docker swarm leave --force
sudo rm -r /etc/dokploy postgres-data docker-config
```
