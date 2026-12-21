# Stick-It (monaserver)

One container serves the web app, the API and the admin UI.

| URL | Who can open it |
| :--- | :--- |
| `https://stick-it.lr-projects.de` | Everyone (via Ionos) |
| `https://stick-it-admin.thinkpad.lr-projects.de` | WireGuard clients only |

## Admin UI

The admin UI has **no login**. Everyone who can open it can read user emails,
change accounts and send emails. The `allow-vpn-ips` middleware in
[`../traefik/dynamic/oidc-middleware.yml`](../traefik/dynamic/oidc-middleware.yml)
is what protects it, so:

- Never remove that middleware or route the admin hostname through Ionos.
- Turn on WireGuard to use it, also at home. LAN addresses get a `403`.
- Containers on the `frontend` network can reach its port 8083 directly.
  Attach only services you trust.

## Upgrade from the version with an admin login

The old image must not run without its `ADMIN_*` keys, so change `.env` only
after the new image is running.

Wait until MonaServer has released that version as `latest`, then:

1. Back up the database (see [Backups](../../docs/backups.md)).
2. Deploy Traefik's new middleware and the new image:

   ```bash
   cd ~/homelab_templates && git pull
   cd thinkpad/monaserver
   docker compose pull stick-it-server
   docker compose up -d
   docker compose logs --tail=50 stick-it-server
   ```

3. Check access: the admin URL opens over WireGuard and returns `403` from the
   home network without it.
4. In `.env`, rename `ADMIN_SESSION_HMAC_KEY` to `REPORT_HMAC_KEY` (keep the
   value), and remove `ADMIN_TOTP_ENCRYPTION_KEY`, `ADMIN_BOOTSTRAP_*` and
   `TOKEN_ADMIN_USERNAME`. Compare the rest with `.env.example`, then run
   `docker compose up -d` again.

Traefik reloads the middleware by itself. If the admin URL returns `404`, run
`docker compose restart` in `thinkpad/traefik`.
