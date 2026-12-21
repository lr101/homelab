# Agent rules for this repository

## Secrets: never read or print them

This repository is checked out on the servers next to the real secrets. They are
plaintext files that Git ignores:

- `**/.env`, `**/*.env` (for example `kiosk.env`, `.autorestic.env`)
- `thinkpad/ha/config/secrets.yaml`, `**/cloudflare-acme.json`, token JSON files
- `~/.ssh/`

Do not open, `cat`, `grep`, copy, diff, or back up these files, and do not paste
their contents into commits, PRs, issues, logs or chat. To learn which variables
a service needs, read its `.env.example` and the `${VAR}` references in its
`docker-compose.yml`.

Also avoid commands that print resolved secrets:

- `docker compose config` (prints the compose file with every `${VAR}` filled in).
  Use `docker compose config --quiet` to validate, or
  `docker compose config --no-interpolate` to see the structure.
- `docker inspect`, `docker exec <c> env` / `printenv`, `cat /proc/*/environ`.
  Use `docker ps`, `docker compose ps` and `docker logs` instead.

If a task really needs a secret value (rotation, debugging auth), stop and ask
the user to run the command themselves. See [docs/secrets.md](docs/secrets.md).

When you add a variable to a service, add it to that service's `.env.example`
with a placeholder value. Never put the real value in it.
