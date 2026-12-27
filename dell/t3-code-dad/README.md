# T3 Code for Dad

A second T3 Code server on the Dell, at <https://code-dad.dell.lr-projects.de>.
It is built from `../t3-code` (same image, entrypoint, and Chrome sandbox
settings) but runs as its own container with its own data directories. It
shares no T3 sessions, agent logins, GitHub token, git identity, or workspace
with `code.dell.lr-projects.de`, and it has no `*.dev` preview routing.

Access: Pocket ID admits only members of the group `t3-code-papa`
(`oidc-auth-t3-dad`), and Traefik then signs the browser in to this T3 server
with the token in `T3_TOKEN_DAD` (`t3-token-dad`), so no pairing is needed. See
"Browser sign-in" in `../t3-code/README.md`. Neither the group
nor the token gives access to the other instance.

## First deployment

DNS: `code-dad.dell.lr-projects.de` must resolve to the same address as
`code.dell.lr-projects.de` (skip this if a `*.dell` wildcard record exists).
Traefik obtains the certificate through the existing `cloudflare` resolver.

On the Docker host, from this directory:

```sh
mkdir -p workspace t3-data codex-data claude-data/skills mise-data
sudo chown -R 1000:1000 workspace t3-data codex-data claude-data mise-data
[ -e apps.env ] || (umask 077; echo "POSTGRES_PASSWORD=$(openssl rand -hex 32)" > apps.env)
docker compose up -d --build
docker compose exec t3-code-dad t3 auth session issue --ttl 3650d --label traefik-proxy --token-only
```

Put the printed token into `../traefik/.env` as `T3_TOKEN_DAD=...` and recreate
Traefik (`docker compose -f ../traefik/docker-compose.yml up -d`). Then Dad
opens the URL, signs in with Pocket ID, and signs in to Codex or Claude in that
instance with his own account. Those logins persist in
`codex-data` and `claude-data`.

The stack also contains the containers for the apps Dad puts online. They need
the Pocket ID group and Traefik networks from
[`../family-apps/README.md`](../family-apps/README.md) first.

## Optional: GitHub and git identity

Without a token the container starts normally; Dad can still work on local
repositories. To let it push to GitHub as Dad, create `.env` here (it is
gitignored) with Dad's own fine-grained token and identity:

```sh
GH_TOKEN=github_pat_...
GIT_AUTHOR_NAME=...
GIT_AUTHOR_EMAIL=...
GIT_COMMITTER_NAME=...
GIT_COMMITTER_EMAIL=...
```

Without the `GIT_*` variables, commits use the image's system-wide identity
(`lr101-coding-bot`). Apply changes with `docker compose up -d`.

## Optional: Home Assistant operations (`komodo-ops`)

To let Dad's agents edit Home Assistant YAML config and redeploy `thinkpad-ha`:

1. Set `GH_TOKEN` in `.env` to a fine-grained GitHub token scoped only to
   `lr101/ha-config` (Contents: Read & Write), and clone
   `https://github.com/lr101/ha-config` into `workspace/ha-config`.
2. In Komodo UI (`https://komodo.medion.lr-projects.de`), create a non-admin
   Service User named `ai-dad`, generate an API key, and add
   `KOMODO_API_KEY` + `KOMODO_API_SECRET` to `.env`.
3. Recreate the container (`docker compose up -d`). The `ai-dad` RBAC group
   (defined in `komodo/stacks.toml`) restricts this key strictly to
   `thinkpad-ha` (`Read` + `Logs` + `deploy-thinkpad-ha` / `restart-thinkpad-ha`).

## Updating

Rebuild after changes to `../t3-code` (Docker reuses the cached layers from the
other instance's build):

```sh
docker compose up -d --build
```
