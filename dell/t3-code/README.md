# T3 Code with a sandboxed browser

The entrypoint starts the local PostgreSQL cluster as root, then switches to
`node` (UID/GID 1000) before running bootstrap, GitHub authentication, T3, and
agents. Chrome's sandbox stays enabled. The image includes Chrome's shared
libraries and fonts; T3 downloads its own matching browser on first use.

`T3CODE_NO_BROWSER=true` only suppresses automatically opening the T3 UI at
startup. It does not disable agent browser tabs. The Compose service explicitly
sets `T3CODE_SERVER_BROWSER_SANDBOX=1`; the entrypoint rejects `0`.

## Migrate an existing deployment

Back up the persisted directories and stop the service before changing ownership.
Run these commands from this directory on the Docker host, after pulling this
change:

```sh
docker compose stop t3-code
sudo mkdir -p workspace t3-data codex-data codex-data-eli claude-data mise-data
sudo chown -R 1000:1000 workspace t3-data codex-data codex-data-eli claude-data mise-data
docker compose up -d --build t3-code
```

The bind-mount source directories are unchanged, so existing sessions, worktrees,
and logins remain on disk. Their container destinations now use `/home/node`.
Compatibility symlinks from `/root/.t3`, `/root/.codex`, `/root/.codex_p`, and
`/root/.agents` preserve previously saved absolute paths. `/root` permits traversal
but not directory listing by other users. New processes use `/home/node` as HOME.
Remove stale `/root` overrides for HOME, CODEX_HOME, or T3CODE_HOME in `.env` or
custom bootstrap scripts, and make any custom paths writable by UID 1000.

If `/workspace/bootstrap-codex.sh` exists, it must be executable and work as
`node`. Move any root-only package installation into the Dockerfile. Git identity
and the credential helper are configured system-wide so they apply to `node`.
The startup script reports unwritable persisted directories instead of recursively
changing workspace ownership on every restart. The skills mount only needs to be
readable by `node`.

The bundled preview database helper can still administer local development
PostgreSQL through `sudo -n -u postgres -- psql`. The sudo rule permits only
`/usr/bin/psql` as `postgres`, not commands as root. This is database superuser
access (including PostgreSQL's ability to execute commands as the postgres OS
user); the development database is not isolated from agents. Root hosts retain
the helper's existing `runuser` behavior.

## Antigravity

Install it once in T3 under Settings → Providers → Antigravity. The image links
`~/.local/bin` and `~/.cache/antigravity` to `t3-data/tools/antigravity`, so the
install and its updates survive recreating the container.

## Browser sign-in

Traefik signs browsers in, so they need no pairing:

1. A Pocket ID middleware admits only members of one group. Its session cookie lasts 180 days.
2. A token middleware then sends a long-lived T3 session token (`Authorization: Bearer …`) to T3 and drops browser
   cookies, so a stale T3 cookie cannot override it.

| Address | Pocket ID middleware | Group | Token middleware | Variable in Traefik's `.env` |
| :--- | :--- | :--- | :--- | :--- |
| `code.dell` (this instance) | `oidc-auth-t3-own` | `homelab-admin` | `t3-token-own` | `T3_TOKEN_OWN` |
| `code-dad.dell` | `oidc-auth-t3-dad` | `t3-code-papa` | `t3-token-dad` | `T3_TOKEN_DAD` |
| `maxim-ai.dell` | `oidc-auth-t3-maxim` | `t3-code-maxim` | `t3-token-maxim` | `T3_TOKEN_MAXIM` |

If the variable is empty, Traefik leaves requests unchanged and T3's normal pairing applies after Pocket ID.
Anyone admitted by Pocket ID gets full T3 access, so keep the group membership
tight. The Traefik dashboard shows middleware settings, including the tokens,
so its dashboard and API are restricted to the Pocket ID group `homelab-admin`.

### Set up or rotate the token

1. Once only: in Pocket ID, add this callback URL to the Dell Traefik's client (the one behind `admin.dell`), and allow
   the group there if the client is limited to certain groups:
   ```text
   https://code.dell.lr-projects.de/oidc/callback
   ```
2. On the Dell, issue a token (for the other instances, use the container `t3-code-dad` or `t3-code-maxim`):
   ```sh
   docker exec --user node t3-code-server t3 auth session issue --ttl 3650d --label traefik-proxy --token-only
   ```
3. Put it in `../traefik/.env` as `T3_TOKEN_OWN=...` and recreate Traefik so it reads the new environment:
   ```sh
   docker compose -f ../traefik/docker-compose.yml up -d
   ```
4. Once only: run `docker compose up -d t3-code` here to apply the router label. This restarts T3 and stops running agents.

The token appears as `traefik-proxy` in T3's connections. After rotating, revoke the old one. Revoking the one in use
signs the browsers out until a new one is set:

```sh
docker exec --user node t3-code-server t3 auth session list
docker exec --user node t3-code-server t3 auth session revoke <session-id>
```

## Mobile and desktop apps

The app cannot sign in to Pocket ID. So the router `t3code-app` in
[`../traefik/dynamic/t3-code-app-ws.yml`](../traefik/dynamic/t3-code-app-ws.yml) sends its requests straight to T3,
without Pocket ID and without `T3_TOKEN_OWN`. T3 itself then accepts only paired devices, and devices paired earlier
stay connected. That file also explains why the router sets `X-Forwarded-Proto`.

`code.dell.lr-projects.de` is VPN only: the internal DNS resolves it to the
Dell's WireGuard address, while public DNS points at IONOS, which has no route
for it. The phone must be on WireGuard and use the internal DNS. Pair the app
with `t3 pair` (or "Pair device" in the web UI) and scan the QR code.

Removing someone from the Pocket ID group does not disconnect paired devices. Revoke them in **Settings → Sharing & access**.
If a T3 update breaks the app, check whether it uses new paths that the router does not cover.

## Docker and host sandbox requirements

`seccomp-browser.json` is vendored from Docker's default profile at
[moby/profiles commit 9ee3204](https://github.com/moby/profiles/blob/9ee3204f0d0cfa19ca2c6a7b0fcf5a2b353954ae/seccomp/default.json),
under the adjacent Apache-2.0 license. The only change adds an allow rule for
`clone`, `setns`, and `unshare`, following
[Playwright's sandboxed Chromium guidance](https://playwright.dev/docs/docker#crawling-and-scraping).
Other syscall filtering remains, including the `clone3` ENOSYS fallback needed
by modern libc. The service does not use privileged mode, SYS_ADMIN,
seccomp-unconfined, or host IPC. A private 1 GiB `/dev/shm` supports Chromium.

The Docker host must allow unprivileged user namespaces. If Chrome reports
`Operation not permitted` or `No usable sandbox`, check the host's AppArmor policy
and namespace limits as well as seccomp. On Ubuntu, an administrator may need a
container AppArmor profile that allows user namespaces while retaining the
usual Docker rules. Running `t3 browser setup` inside a container cannot change
the host's container security policy. Do not disable AppArmor globally or turn
off Chrome's sandbox to work around a denied namespace operation. See
[T3's browser host setup guide](https://github.com/pingdotgg/t3code/blob/main/docs/user/remote-access.md#browser-host-setup).

## Verify after deployment

```sh
# The server and agents must run as node, although initialization used root.
docker compose exec t3-code ps -eo user,pid,ppid,args
# Diagnose installed browser libraries/fonts and host sandbox restrictions.
docker compose exec --user node t3-code t3 browser setup
```

Open a browser tab in T3 and navigate to a page. Confirm it renders, then inspect
the Chrome command line in the process listing: it must not contain `--no-sandbox`.
The first tab needs network access to download Chrome. The diagnostic alone does
not prove Docker permits a browser launch; verify an actual tab on the target
host. These settings protect Chrome's browser processes; agent permission modes
and filesystem sandboxing are configured separately in T3.

## Local checks

On Linux with root/chroot access, run from the repository root:

```sh
python3 -m unittest discover -s dell/t3-code/tests -v
sh -n dell/t3-code/entrypoint.sh
bash -n dell/t3-code/skills/serve-dev-worktree/scripts/prepare_monaserver_preview_db.sh
```

The startup tests use a disposable chroot and real UID changes. PostgreSQL and
GitHub CLI are stand-ins; they do not prove a Docker build or Chrome launch.

## Shared agent skills

Compose mounts `./skills` at `/home/node/.agents/skills`. The folder is not
tracked in git: agents and installers change it in place. Both Codex profiles
use that directory. The entrypoint runs `skills/.pstack/link-harnesses.sh`
as node to expose the same files to harnesses with separate skill directories.
Existing entries win. Run the script again after adding skills to a running
container, then start a fresh thread.

The local skills are `install-dependencies` and `serve-dev-worktree`. `deploy-app`
is mounted from [`../family-apps`](../family-apps/README.md), which also explains
the apps and PostgreSQL containers in this stack. `komodo-ops` is mounted from
[`../../komodo/skill`](../../komodo/skill/SKILL.md) (create the mount point first
with `sudo install -d -o 1000 -g 1000 skills/komodo-ops`).
The other 60 come from [Cursor pstack](https://github.com/cursor/plugins/tree/67f6abcbeaa4b549c30f7fd7074424b3f747dcab/harness/pstack/claude-code)
under the MIT license in `skills/.pstack/LICENSE`. The generated Claude tree
includes the Cursor instructions and conditional Claude guidance. Its skill
folders sit directly in the shared mount. Documentation and agents live in
`.pstack`, with links adjusted for that layout, unprefixed Claude commands
and inherited agent models. Keep those adaptations when updating upstream.

Invoke `poteto-help` or `poteto-mode` explicitly. Most upstream skills opt
out of automatic invocation. If a picker hides them, ask the harness to read
`~/.agents/skills/poteto-mode/SKILL.md` and follow it. Model selection and
Cursor-specific tools depend on the harness.
