# Secret Management

Passwords, API tokens, and encryption keys are **never committed to Git**. Configuration files in this repository reference secrets via environment variables (like `${CLIENT_SECRET}`) while the real values live only on the server that needs them.

## Core rule: What stays out of Git

The root [`.gitignore`](../.gitignore) blocks secret and backup files across the entire repository:

- `**/.env` — Per-service passwords, tokens, and OIDC client secrets.
- `**/.autorestic.env` — Restic repository encryption passwords and InfluxDB tokens.
- `**/.backup`, `**/.restore`, `**/.autorestic.lock.yml` — Local backup dumps and state.
- Service-specific gitignores also exclude data folders, Home Assistant's `config/secrets.yaml`, Traefik's `cloudflare-acme.json`, and credential files like `firebase-token.json`.

## Where secrets live on each server

| Secret type | File location on the host | Used by |
| :--- | :--- | :--- |
| Service passwords & tokens | `<device>/<service>/.env` | Loaded via `env_file: .env` or `${VAR}` in `docker-compose.yml` |
| Backup encryption keys | `<device>/.autorestic.env` | Autorestic (next to `<device>/.autorestic.yml`) |
| Home Assistant secrets | `thinkpad/ha/config/secrets.yaml` | Referenced in `configuration.yaml` as `!secret <name>` |
| Traefik TLS & SSO secrets | `<device>/traefik/.env` | Cloudflare DNS API token, `SECRET_SALT`, Pocket ID `CLIENT_ID` / `CLIENT_SECRET` |
| SFTP backup SSH keys | `~/.ssh/` (mounted read-only into Autorestic) | Passwordless encrypted backups to the Synology NAS |

## Good habits when handling secrets

- **Restrict file permissions:** Keep every `.env` and key file readable only by its owner:
  ```bash
  chmod 600 .env
  ```
- **Avoid leaking secrets into shell history:** Use an editor (`nano .env`) or a helper script that prompts silently—for example, [`dell/traefik/set-dad-oidc.sh`](../dell/traefik/set-dad-oidc.sh) uses `read -rsp` so the secret never echoes to the screen or bash history.
- **Check `git status` before committing:** Never force-add (`git add -f`) a `.env`, `.key`, or `.json` token file.
- **Keep backup encryption passwords outside the homelab:** Autorestic backs up your `.env` files to the NAS in encrypted form. If a server dies completely, you need the `AUTORESTIC_*_RESTIC_PASSWORD` stored safely in a password manager (like Bitwarden/KeePass) to decrypt your backups!

## Example 1: Setting up a `.env` file for a service

Look at [`medion/logging/docker-compose.yml`](../medion/logging/docker-compose.yml). It references `${DOCKER_INFLUXDB_INIT_PASSWORD}` and `${GF_SECURITY_ADMIN_PASSWORD}` without storing the actual passwords in Git.

On Medion, create `medion/logging/.env`:

```dotenv
DOCKER_INFLUXDB_INIT_PASSWORD=replace-with-strong-password
GF_SECURITY_ADMIN_PASSWORD=replace-with-another-strong-password
```

Lock down permissions and start the stack:

```bash
chmod 600 .env
docker compose up -d
```

## Example 2: Rotating a secret (Dad's T3 Code token)

If you ever need to replace a token—for instance, `T3_TOKEN_DAD` on Dell:

1. Issue a new session token:
   ```bash
   docker exec t3-code-dad t3 auth session issue --ttl 3650d --label traefik-proxy --token-only
   ```
2. Update `T3_TOKEN_DAD=<new-token>` inside `dell/traefik/.env`.
3. Recreate Traefik so it reads the updated `.env` (note: `docker compose restart` does **not** reload `.env` changes—always use `up -d`!):
   ```bash
   cd ~/homelab_templates/dell/traefik
   docker compose up -d
   ```
4. Revoke the old token (`docker exec t3-code-dad t3 auth session revoke <old-id>`).

## Example 3: Home Assistant `secrets.yaml`

In [`thinkpad/ha/config/configuration.yaml`](../thinkpad/ha/config/configuration.yaml), sensitive values look like `!secret db_url` or `!secret sso_client_secret`. Define them in `thinkpad/ha/config/secrets.yaml` on ThinkPad:

```yaml
db_url: mysql://homeassistant:YOUR_DB_PASSWORD@mariadb/homeassistant?charset=utf8mb4
sso_client_id: your-pocket-id-client-id
sso_client_secret: your-pocket-id-client-secret
```
