# What can run online, and how it connects

## Languages

| Language | How |
|---|---|
| JavaScript, TypeScript (Node 26) | `package.json` with a `start` script. The server runs `npm ci`, `npm run build` if that script exists, then `npm start`. Node runs simple TypeScript files directly |
| Python 3.13 | `requirements.txt` or `pyproject.toml`, installed with uv. Pass the start command once: `--start 'uvicorn app:app --port $PORT'` |
| React, Vue, Svelte and other website builds | `package.json` with a `build` script and no `start` script. `dist/`, `build/` or `out/` is served |
| Plain HTML | `index.html`. Use `--spa` if unknown paths should load it |
| Go, Rust, C, C++ | Compile in your own container for Linux x86-64 (Go: `CGO_ENABLED=0`), then deploy the program: `--start ./app` |
| Flutter | `flutter build web` in your own container, then deploy the result as a website |

Not available: Java, PHP, Ruby, C#, Docker, other databases, and system packages such as ffmpeg.

For compiled programs and Flutter, copy the result into a folder of its own, such as `/workspace/NAME/deploy`, and always
deploy that one. Build tools empty their output folder and would delete `.deploy-app.json`.

## What the app must do

- Listen on the port in `PORT`. It changes on every start.
- Answer `/` without an error and without changing data: every start is checked there. Use `--health /path` if `/` cannot.
- Store everything that must last in `DATA_DIR` (files, SQLite) or PostgreSQL. The app's own folder is read-only and
  replaced on every deploy.
- Create missing tables and run migrations at startup, not in the build. Builds have no `DATABASE_URL` or `DATA_DIR` and
  cannot connect to running apps. The first deploy starts with an empty database.
- Commit `package-lock.json`, and give exact versions in `requirements.txt`. Otherwise an update can break the app.

Set by the server: `PORT`, `DATA_DIR`, `DATABASE_URL` (with PostgreSQL) and `APP_URL`, the public address. Other settings
come from `deploy --env-file` or `env`. `.env` files and keys are never uploaded.

## Database

- `deploy --postgres` creates a PostgreSQL 17 database for this app only. Connect with
  `DATABASE_URL` (`postgres://user:password@host:5432/name`, no TLS). Use it when several people write at once or the data
  matters. For something small, one SQLite file in `DATA_DIR` is enough.
- Only the app itself can connect. From your container, use the commands or tools for SQL, which need the user's approval.
  Tools such as pgAdmin cannot reach it.
- Extensions that need no superuser work, for example `pgcrypto` and `pg_trgm`. PostGIS and pgvector are not installed.
- A website without a server cannot store shared data.

- Do not log personal data. Logs are kept on the server and are read to find errors.

## Network

- The app can call the internet and the home network. WebSockets work.
- Visitors come in over HTTPS at `https://NAME.<domain>` only. No other ports, and no public access: people must be at home
  or on the VPN, and sign in with Pocket ID. So webhooks from outside services cannot reach an app.
- Everyone with a Pocket ID account can open every app, and the app does not learn who they are. If an app holds personal
  data or people need to be told apart, build a login into the app.

## Limits

- There is no scheduler. Use a timer inside the app and store when it last ran, because the app restarts on every deploy.
  During a deploy, the old and new version run together for a few seconds, so a job must not do harm if it runs twice.
- All apps of a person share 1.5 to 2 GB of memory. An app that crashes is restarted automatically.
- The name `approve` is reserved.
- An upload can have 500 MB, a build 15 minutes, and a new version has 60 seconds to answer.
- Wishes beyond this, such as other addresses, public access or more memory, go to the server's owner.
