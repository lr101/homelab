---
name: deploy-app
description: Put an app or website online at its own permanent address, with an optional PostgreSQL database, and look after apps that are already online. Use when the user asks in any words or language to put something online, deploy, publish, host or share what they built ("put this online", "stell das online", "mach das live"), to update, fix, undo, stop, check or delete an online app, or asks about its data. Not for temporary previews of a git worktree. Always use it before touching anything about an online app.
---

# Put apps online

Apps run in a separate container, next to a PostgreSQL server. You reach them only through the MCP tools of `family-apps`
(`deploy_app`, `list_apps`, `open_page`, ...) if you have them, or else through this command. Both do the same:

```sh
A="python3 $HOME/.agents/skills/deploy-app/scripts/apps.py"
$A deploy FOLDER --name shopping-list    # first time; later just: $A deploy FOLDER
$A list
$A status NAME          # link, versions, backups, names of settings
$A logs NAME
$A fetch NAME /path     # load a page without the sign-in
$A rollback NAME        # previous version; does not change data
$A restart NAME
```

Most users are not developers. Do the technical work yourself, speak their language, and answer with the link instead of
build details.

## Rules that keep apps working

1. **Run `$A list` first.** Use a new name for a new app. Never pass `--update`, `delete`, `restore` or `sql --write`
   unless the user clearly asked for exactly that app to be replaced or its data changed. Say first what will be lost.
2. **Work on the source folder, then deploy.** Keep one folder per app in `/workspace` and do not delete it: the server
   does not give the source back. There is no way to edit a running app, and none is needed. The file `.deploy-app.json`
   ties the folder to its app: keep it. To build a variant from a copy of the folder, deploy the copy with a new `--name`.
3. **Test locally before you deploy.** Start the app with `PORT` and `DATA_DIR` set and open it. Use the PostgreSQL in
   your own container (`127.0.0.1`) for development, never the live data.
4. **Read the result.** `deploy` starts the new version next to the old one and switches only if it answers. If it fails,
   the old version is still online: fix the cause and deploy again. Do not work around the check, for example with a
   `--health` page that always succeeds.
5. **Check after each deploy** with `$A fetch NAME` and `$A logs NAME`. If something is broken, run `$A rollback NAME`
   first and look for the cause afterwards.
6. **Change the database carefully.** For a moment, the old and new version use it together, and a rollback does not undo
   changes to it. So only add tables and columns. Remove or rename in a later deploy, when nothing uses the old ones.
7. **Leave other apps alone.** A task about one app never needs changes to another.

## What an app must do

| Found in the folder | What happens |
|---|---|
| `package.json` | `npm ci`, `npm run build` if that script exists, then `npm start`. Without a `start` script, `dist/`, `build/` or `out/` is served as a website |
| `requirements.txt` or `pyproject.toml` | Installed with uv. Pass the start command once: `--start 'uvicorn app:app --port $PORT'` |
| `index.html` only | Served as it is. Use `--spa` if unknown paths should load `index.html` |

- Listen on the port in `PORT`. It changes on every start.
- Answer `/` without an error and without changing data: every start is checked there. Use `--health /path` if `/` cannot.
- Store everything that must last in `DATA_DIR` (files, SQLite) or PostgreSQL. The app's own folder is read-only and
  replaced on every deploy.
- Create missing tables at startup, so the first deploy works on an empty database.
- Commit `package-lock.json`, and give exact versions in `requirements.txt`. Otherwise an update can break the app.
- Node 26 and Python 3.13 are available. Docker, other databases and system packages are not.
- All apps of a person share 1.5 to 2 GB of memory. An app that crashes is restarted automatically.

## Database and settings

- `deploy --postgres` creates a database for this app only and sets `DATABASE_URL`. Use it when several people write at
  once or the data matters. For something small, one SQLite file in `DATA_DIR` is enough. A website without a server
  cannot store shared data.
- `$A sql NAME "SELECT ..."` reads the live database. Changes need `--write`, which takes a backup first.
- `.env` files and keys are never uploaded. Set secrets with `$A env NAME --file FILE` or `--set KEY=VALUE`, and do not
  repeat them in your answer. `PORT`, `DATA_DIR`, `DATABASE_URL` and `APP_URL` are set for you.

## Backups

Data is backed up daily, and before every deploy, `restore`, `sql --write` and `delete`; the last 7 of each are kept.
`$A backup NAME` makes one now. `$A restore NAME BACKUP` replaces all data of the app, so everything entered since then is
gone from the app. The copies are on the same machine, so important data also needs an export.

## Who can open an app

Only people the server's owner has allowed, after signing in, and only at home or over the VPN. Everyone allowed sees the
same app; it has no users of its own unless you build that. Send wishes for other addresses, public access or more memory
to the server's owner.
