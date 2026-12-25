# T3 Code for Maxim

Maxim's own T3 Code server on the Dell, at <https://maxim-ai.dell.lr-projects.de>. It is set up like
[`../t3-code-dad`](../t3-code-dad/README.md): built from `../t3-code`, with its own data directories, logins and workspace.

Access: Pocket ID admits only members of the group `t3-code-maxim` (`oidc-auth-t3-maxim`), checked on every request.
Traefik then signs the browser in to T3 with the token in `T3_TOKEN_MAXIM` (`t3-token-maxim`). Like
Dad's instance, it uses the Dell Traefik's shared Pocket ID client.

## T3 Code app

The app cannot sign in to Pocket ID. So the router `t3code-maxim-app` in
[`../traefik/dynamic/t3-code-app-ws.yml`](../traefik/dynamic/t3-code-app-ws.yml) sends its requests straight to T3, without
Pocket ID and without `T3_TOKEN_MAXIM`. T3 itself then accepts only paired devices. Browsers still need Pocket ID.

To connect a phone, which must be at home or on the VPN:

1. Open <https://maxim-ai.dell.lr-projects.de> in a browser and create a pairing link in **Settings → Sharing & access**.
   Or run this on the Dell, from this directory:
   ```sh
   docker compose exec --user node t3-code-maxim t3 auth pairing create \
     --base-url https://maxim-ai.dell.lr-projects.de --ttl 15m
   ```
2. In the app, add an environment and scan the QR code or paste the link. It works once and expires soon.

Removing Maxim from the Pocket ID group does not disconnect paired devices. Revoke them in **Settings → Sharing & access**.
If a T3 update breaks the app, check whether it uses new paths that the router does not cover.

## Security

The container is not a security boundary between family members: it shares the `frontend` network with the other T3
servers and can reach the home network and VPN. Only the logins of those services protect them.

## First deployment

1. In Pocket ID, create the group `t3-code-maxim` and add Maxim. Add this callback URL to the Dell Traefik's client (the
   one behind `admin.dell`), and allow the group there if the client is limited to certain groups:
   ```text
   https://maxim-ai.dell.lr-projects.de/oidc/callback
   ```
2. On the Dell, from this directory:
   ```sh
   mkdir -p workspace t3-data codex-data claude-data/skills mise-data
   sudo chown -R 1000:1000 workspace t3-data codex-data claude-data mise-data
   [ -e apps.env ] || (umask 077; echo "POSTGRES_PASSWORD=$(openssl rand -hex 32)" > apps.env)
   docker compose up -d --build
   docker compose exec t3-code-maxim t3 auth session issue --ttl 3650d --label traefik-proxy --token-only
   ```
3. Put the printed token into `../traefik/.env` as `T3_TOKEN_MAXIM=...` and recreate Traefik:
   ```sh
   docker compose -f ../traefik/docker-compose.yml up -d
   ```
4. Maxim opens the address, signs in with Pocket ID, then signs in to Claude or Codex with their own account.

The stack also contains the containers for the apps Maxim puts online. They need the Pocket ID group and Traefik networks
from [`../family-apps/README.md`](../family-apps/README.md) first.

## GitHub identity and updates

Both work as described for Dad's instance: an optional `.env` (see `.env.example`), and `docker compose up -d --build`
after changes to `../t3-code`.
