// Runs one person's apps: builds uploads, starts them, checks them, and points Caddy at them.
// Port 8080 serves the apps (Traefik checks Pocket ID first). Port 9000 takes commands from the owner's T3 container.
import { spawn } from 'node:child_process';
import crypto from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import net from 'node:net';
import path from 'node:path';
import { pipeline } from 'node:stream/promises';
import { setTimeout as sleep } from 'node:timers/promises';

const ROOT = process.env.APPS_ROOT ?? '/srv/apps';
const DOMAIN = process.env.APPS_DOMAIN;
const WEB_PORT = Number(process.env.APPS_WEB_PORT ?? 8080);
const API_PORT = Number(process.env.APPS_API_PORT ?? 9000);
const HEALTH_SECONDS = Number(process.env.APPS_HEALTH_SECONDS ?? 60);
const RUN = process.env.APPS_RUN ?? '/run/family-apps';
const PG = {
  PGHOST: process.env.PGHOST, PGPORT: process.env.PGPORT ?? '5432',
  PGUSER: 'postgres', PGPASSWORD: process.env.POSTGRES_PASSWORD, PGDATABASE: 'postgres',
};
const MAX_UPLOAD = 500 * 1024 ** 2;
const BUILD_SECONDS = 15 * 60;
const KEEP_RELEASES = 3;
const KEEP_BACKUPS = 7; // of each kind
const DAY = 24 * 3600 * 1000;
const NOBODY = 65534;
const isRoot = process.getuid() === 0; // false only in tests

if (!DOMAIN || !PG.PGHOST || !PG.PGPASSWORD) {
  console.error('APPS_DOMAIN, PGHOST and POSTGRES_PASSWORD must be set');
  process.exit(1);
}

class UserError extends Error {}
const at = (...parts) => path.join(ROOT, ...parts);
const releaseDir = (name, release) => at('releases', name, release);
const hostOf = name => `${name}.${DOMAIN}`;
const stamp = () => new Date().toISOString().replace(/[:.]/g, '-');
const runAs = uid => (isRoot ? { uid, gid: uid } : {});

// ---- state -------------------------------------------------------------------------------------------------------

const STATE = at('state.json');
let state = { nextUid: 20000, apps: {} };

function saveState(next) {
  fs.writeFileSync(`${STATE}.new`, JSON.stringify(next, null, 2), { mode: 0o600 });
  fs.renameSync(`${STATE}.new`, STATE);
  state = next;
}

function appOf(name) {
  const app = state.apps[name];
  if (!app) throw new UserError(`There is no app called ${name}. Use list to see all apps.`);
  return app;
}

function makeDir(dir, uid, mode = 0o700) {
  fs.mkdirSync(dir, { recursive: true });
  fs.chmodSync(dir, mode);
  if (isRoot) fs.chownSync(dir, uid, uid);
  return dir;
}

// ---- running commands --------------------------------------------------------------------------------------------

function killGroup(pid, signal) {
  try { process.kill(-pid, signal); } catch (error) { if (error.code !== 'ESRCH') throw error; }
}

/** Runs a command to its end. Throws with the end of its output when it fails. */
function run(command, args, { log, input, seconds = 600, env = {}, ...options } = {}) {
  return new Promise((resolve, reject) => {
    const child = spawn(command, args, {
      ...options, detached: true, env: { PATH: process.env.PATH, LANG: 'C.UTF-8', ...env },
      stdio: [input === undefined ? 'ignore' : 'pipe', 'pipe', 'pipe'],
    });
    let output = '';
    const collect = chunk => {
      log?.(chunk.toString());
      output = (output + chunk).slice(-(1024 ** 2));
    };
    child.stdout.on('data', collect);
    child.stderr.on('data', collect);
    const timer = setTimeout(() => {
      collect(`\nStopped after ${seconds} seconds.\n`);
      killGroup(child.pid, 'SIGKILL');
    }, seconds * 1000);
    child.on('error', error => { clearTimeout(timer); reject(error); });
    child.on('close', code => {
      clearTimeout(timer);
      if (code === 0) resolve(output);
      else if (log) reject(new UserError(`${path.basename(command)} failed, see above.`));
      else reject(new UserError(`${path.basename(command)} failed:\n${output.trim().split('\n').slice(-40).join('\n')}`));
    });
    if (input !== undefined) child.stdin.on('error', () => {}).end(input);
  });
}

// ---- databases ---------------------------------------------------------------------------------------------------

const dbName = name => `app_${name.replaceAll('-', '_')}`;
const admin = sql => run('psql', ['-XAtq', '-v', 'ON_ERROR_STOP=1', '-c', sql], { env: PG });
const appPg = (name, app) => ({ ...PG, PGUSER: dbName(name), PGPASSWORD: app.dbPassword, PGDATABASE: dbName(name) });

async function createEmptyDb(name, database) {
  await admin(`CREATE DATABASE ${database} OWNER ${dbName(name)}`);
  await admin(`REVOKE CONNECT ON DATABASE ${database} FROM PUBLIC`);
}

async function createDb(name, app) {
  app.dbPassword = crypto.randomBytes(24).toString('hex');
  await admin(`CREATE ROLE ${dbName(name)} LOGIN PASSWORD '${app.dbPassword}'`);
  await createEmptyDb(name, dbName(name));
}

async function dropDb(name) {
  await admin(`DROP DATABASE IF EXISTS ${dbName(name)} WITH (FORCE)`);
  await admin(`DROP ROLE IF EXISTS ${dbName(name)}`);
}

// ---- app processes -----------------------------------------------------------------------------------------------

const running = new Map(); // name -> process serving this app
const FIRST_PORT = Number(process.env.APPS_FIRST_PORT ?? 20000); // apps get the 1000 ports from here on
let lastPort = FIRST_PORT;

function freePort() {
  return new Promise((resolve, reject) => {
    lastPort = lastPort >= FIRST_PORT + 999 ? FIRST_PORT : lastPort + 1;
    const port = lastPort;
    const probe = net.createServer();
    probe.once('error', () => freePort().then(resolve, reject));
    probe.listen(port, () => probe.close(() => resolve(port)));
  });
}

function appendLog(name, text) {
  const file = at('logs', `${name}.log`);
  fs.appendFileSync(file, text, { mode: 0o600 });
  if (fs.statSync(file).size > 5 * 1024 ** 2) fs.renameSync(file, `${file}.1`);
}

function tail(file, lines) {
  let text = '';
  for (const part of [`${file}.1`, file]) if (fs.existsSync(part)) text += fs.readFileSync(part, 'utf8');
  return text.split('\n').slice(-lines - 1).join('\n');
}

function appEnv(name, app) {
  const dir = releaseDir(name, app.release);
  return {
    LANG: 'C.UTF-8', PYTHONUNBUFFERED: '1', ...app.env,
    PATH: `${dir}/.venv/bin:${dir}/node_modules/.bin:${process.env.PATH}`,
    HOME: at('home', name),
    DATA_DIR: at('data', name),
    APP_URL: `https://${hostOf(name)}`,
    ...(app.dbPassword && {
      DATABASE_URL: `postgres://${dbName(name)}:${app.dbPassword}@${PG.PGHOST}:${PG.PGPORT}/${dbName(name)}`,
    }),
  };
}

function launch(proc) {
  const { name, app, port } = proc;
  // If memory runs out, an app is killed before this server is.
  const child = spawn('sh', ['-c', 'echo 500 > /proc/self/oom_score_adj; exec sh -c "$0"', app.start], {
    cwd: releaseDir(name, app.release), detached: true, stdio: ['ignore', 'pipe', 'pipe'], ...runAs(app.uid),
    env: { NODE_ENV: 'production', ...appEnv(name, app), PORT: String(port), HOST: '127.0.0.1' },
  });
  proc.child = child;
  proc.startedAt = Date.now();
  child.stdout.on('data', chunk => appendLog(name, chunk));
  child.stderr.on('data', chunk => appendLog(name, chunk));
  proc.exited = new Promise(resolve => {
    child.on('error', error => { appendLog(name, `${error.message}\n`); resolve(); });
    child.on('exit', resolve);
  }).then(() => {
    if (child.pid) killGroup(child.pid, 'SIGKILL'); // whatever the app left behind
    proc.child = null;
    if (proc.stopping || proc.trial) return;
    if (Date.now() - proc.startedAt > 60_000) proc.crashes = 0;
    const wait = Math.min(2 ** proc.crashes++, 60);
    appendLog(name, `[server] The app stopped by itself. Restarting in ${wait} s.\n`);
    proc.timer = setTimeout(() => launch(proc), wait * 1000);
  });
}

async function stop(proc) {
  if (!proc) return;
  proc.stopping = true;
  clearTimeout(proc.timer);
  if (!proc.child) return;
  killGroup(proc.child.pid, 'SIGTERM');
  const timer = setTimeout(() => proc.child && killGroup(proc.child.pid, 'SIGKILL'), 8000);
  await proc.exited;
  clearTimeout(timer);
}

function request(name, port, url) {
  return new Promise(resolve => {
    const headers = { host: hostOf(name), 'x-forwarded-proto': 'https' };
    http.get({ host: 'localhost', port, path: url, headers, timeout: 10_000 }, response => {
      response.resume();
      resolve(response.statusCode);
    }).on('timeout', function () { this.destroy(); }).on('error', () => resolve(null));
  });
}

/** Starts a second copy of the app and returns it once it answers. */
async function startTrial(name, app) {
  const proc = { name, app, port: await freePort(), crashes: 0, trial: true };
  const from = `[server] Starting release ${app.release}\n`;
  appendLog(name, from);
  launch(proc);
  const health = app.health ?? '/';
  let status = null;
  for (const deadline = Date.now() + HEALTH_SECONDS * 1000; proc.child && Date.now() < deadline; await sleep(500)) {
    status = await request(name, proc.port, health);
    if (status && status < 500) {
      await sleep(1500); // catches apps that crash right after starting
      if (!proc.child) break;
      proc.trial = false;
      return proc;
    }
  }
  const crashed = !proc.child;
  await stop(proc);
  const reason = crashed ? 'The app stopped by itself.'
    : status ? `${health} answered with error ${status}.`
      : `Nothing answered within ${HEALTH_SECONDS} s. The app must listen on the port in the PORT variable.`;
  throw new UserError(`${reason}\nIts last output:\n${tail(at('logs', `${name}.log`), 40).split(from).pop()}`);
}

// ---- Caddy -------------------------------------------------------------------------------------------------------

const CADDYFILE = path.join(RUN, 'Caddyfile');
const CADDY_ENV = { HOME: RUN, XDG_CONFIG_HOME: RUN, XDG_DATA_HOME: RUN };

function caddyfile(apps, ports) {
  const site = ([name, app]) => {
    let body;
    if (app.stopped) body = 'respond "This app is switched off." 503';
    else if (app.type === 'static') {
      const files = app.spa ? '{path} /index.html' : '{path} {path}/ {path}.html';
      body = `root * ${path.join(releaseDir(name, app.release), app.root)}
      header Cache-Control no-cache
      try_files ${files}
      file_server {
        hide .*
      }`;
    } else if (ports[name]) body = `reverse_proxy localhost:${ports[name]} {
        lb_try_duration 3s
      }`;
    else body = 'respond "This app is starting or broken." 503';
    return `
    @${name} host ${hostOf(name)}
    handle @${name} {
      ${body}
    }`;
  };
  return `{
  admin unix/${RUN}/caddy.sock
  auto_https off
  persist_config off
  servers {
    trusted_proxies static private_ranges
  }
}
:${WEB_PORT} {
  encode
  ${Object.entries(apps).map(site).join('\n')}
  handle {
    respond "There is no app at this address." 404
  }
}
`;
}

const portsNow = () => Object.fromEntries([...running].map(([name, proc]) => [name, proc.port]));

async function pointCaddy(apps, ports = portsNow()) {
  fs.writeFileSync(CADDYFILE, caddyfile(apps, ports));
  await run('caddy', ['reload', '--config', CADDYFILE, '--adapter', 'caddyfile', '--address', `unix/${RUN}/caddy.sock`],
    { env: CADDY_ENV, seconds: 30 });
}

async function startCaddy() {
  makeDir(RUN, NOBODY);
  fs.rmSync(path.join(RUN, 'caddy.sock'), { force: true });
  fs.writeFileSync(CADDYFILE, caddyfile(state.apps, {}));
  const child = spawn('caddy', ['run', '--config', CADDYFILE, '--adapter', 'caddyfile'], {
    stdio: ['ignore', 'inherit', 'inherit'], env: { PATH: process.env.PATH, ...CADDY_ENV }, ...runAs(NOBODY),
  });
  child.on('error', error => { console.error(error); process.exit(1); });
  child.on('exit', () => { if (!shuttingDown) { console.error('Caddy stopped'); process.exit(1); } });
  for (let i = 0; i < 100 && !fs.existsSync(path.join(RUN, 'caddy.sock')); i++) await sleep(100);
  return child;
}

// ---- changes to apps ---------------------------------------------------------------------------------------------

/** The only way an app changes: start the new version, check it, switch over, stop the old one. */
async function activate(name, app) {
  const next = structuredClone(state);
  next.apps[name] = app;
  const trial = app.stopped || app.type === 'static' ? null : await startTrial(name, app);
  const ports = portsNow();
  delete ports[name];
  if (trial) ports[name] = trial.port;
  try {
    await pointCaddy(next.apps, ports);
    saveState(next);
  } catch (error) {
    await stop(trial);
    await pointCaddy(state.apps).catch(console.error);
    throw error;
  }
  const old = running.get(name);
  if (trial) running.set(name, trial); else running.delete(name);
  await stop(old);
}

async function build(name, app, log) {
  const dir = releaseDir(name, app.release);
  const has = file => fs.existsSync(path.join(dir, file));
  const step = async (command, ...args) => {
    log(`$ ${command} ${args.join(' ')}\n`);
    await run(command, args, { cwd: dir, log, seconds: BUILD_SECONDS, env: { npm_config_update_notifier: 'false', ...appEnv(name, app) }, ...runAs(app.uid) });
  };
  app.root = '.';
  let start = app.startOption;
  if (has('requirements.txt')) {
    await step('uv', 'venv', '--quiet');
    await step('uv', 'pip', 'install', '-r', 'requirements.txt');
  } else if (has('pyproject.toml')) await step('uv', 'sync', '--no-dev');
  if (has('package.json')) {
    const { scripts = {} } = JSON.parse(fs.readFileSync(path.join(dir, 'package.json'), 'utf8'));
    await step('npm', has('package-lock.json') ? 'ci' : 'install', '--include=dev', '--no-audit', '--no-fund');
    if (scripts.build) await step('npm', 'run', 'build');
    if (scripts.start) start ??= 'npm start';
    if (!start) app.root = ['dist', 'build', 'out', '.'].find(d => has(`${d}/index.html`));
  }
  if (!start && (!app.root || !has(`${app.root}/index.html`) || has('requirements.txt') || has('pyproject.toml'))) {
    throw new UserError('Cannot tell how to start this app. Add a "start" script to package.json, pass --start, '
      + 'or provide an index.html.');
  }
  app.type = start ? 'server' : 'static';
  app.start = start;
  // From here on the code is read-only, for the app too. Data belongs in DATA_DIR, which survives updates.
  if (isRoot) await run('chown', ['-hR', '0:0', dir]);
  await run('chmod', ['-R', 'u+w,go-w,a+rX', dir]);
  // What a rollback needs to start this version again. The oldest versions are dropped.
  const { type, start: command, root, spa, health } = app;
  const versions = Object.entries({ ...app.versions, [app.release]: { type, start: command, root, spa, health } });
  app.versions = Object.fromEntries(versions.sort().slice(-KEEP_RELEASES));
}

function pruneReleases(name, app) {
  for (const release of fs.readdirSync(at('releases', name))) {
    if (!app.versions[release]) fs.rmSync(releaseDir(name, release), { recursive: true, force: true });
  }
}

const OPTION_CHECKS = {
  id: v => typeof v === 'string', update: v => typeof v === 'boolean', spa: v => typeof v === 'boolean',
  postgres: v => v === true, start: v => typeof v === 'string' && v.trim(),
  health: v => typeof v === 'string' && /^\/[^\s]*$/.test(v), env: v => typeof v === 'object',
};

async function deploy(name, archive, options, log) {
  for (const [key, value] of Object.entries(options)) {
    if (!OPTION_CHECKS[key]?.(value)) throw new UserError(`Invalid option ${key}`);
  }
  const existing = state.apps[name];
  if (existing && existing.id !== options.id && !options.update) {
    throw new UserError(`${name} is already the name of another app. Choose another name, or pass --update to replace `
      + 'that app (its data stays).');
  }
  if (!existing) saveState({ ...state, nextUid: state.nextUid + 1 });
  const app = existing ? structuredClone(existing) : { uid: state.nextUid - 1, env: {}, createdAt: stamp() };
  app.id = options.id ?? app.id ?? crypto.randomUUID();
  app.release = app.updatedAt = stamp();
  app.stopped = false;
  app.spa = options.spa ?? app.spa ?? false;
  app.health = options.health ?? app.health;
  app.startOption = options.start ?? app.startOption;
  app.env = checkedEnv({ ...app.env, ...options.env });

  let ownDb = false;
  try {
    const dir = makeDir(releaseDir(name, app.release), app.uid, 0o755);
    makeDir(at('home', name), app.uid);
    makeDir(at('data', name), app.uid);
    if (isRoot) fs.chownSync(archive, app.uid, app.uid);
    await run('tar', ['-xzf', archive, '--no-same-owner', '--no-same-permissions'], { cwd: dir, ...runAs(app.uid) });
    if (options.postgres && !app.dbPassword) {
      ownDb = true;
      await createDb(name, app);
      log('Created a PostgreSQL database.\n');
    }
    await build(name, app, log);
    if (existing) await backup(name, existing, 'before-deploy');
    log('Starting the new version and checking it...\n');
    await activate(name, app);
  } catch (error) {
    fs.rmSync(releaseDir(name, app.release), { recursive: true, force: true });
    if (ownDb) await dropDb(name).catch(console.error);
    if (!existing) for (const part of ['releases', 'home', 'data']) fs.rmSync(at(part, name), { recursive: true, force: true });
    if (error instanceof UserError) {
      error.message += existing ? '\n\nNothing changed: the previous version is still online.' : '\n\nThe app was not created.';
    }
    throw error;
  }
  pruneReleases(name, app);
}

function checkedEnv(env) {
  for (const [key, value] of Object.entries(env)) {
    if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(key) || typeof value !== 'string') throw new UserError(`Invalid setting ${key}`);
    if (['PORT', 'HOST', 'DATA_DIR', 'DATABASE_URL', 'APP_URL', 'PATH', 'HOME'].includes(key)) {
      throw new UserError(`${key} is set by the server and cannot be changed`);
    }
  }
  return env;
}

// ---- backups -----------------------------------------------------------------------------------------------------

function backupsOf(name) {
  const dir = at('backups', name);
  return fs.existsSync(dir) ? fs.readdirSync(dir).filter(b => !b.endsWith('.partial')).sort() : [];
}

async function backup(name, app, kind) {
  const data = at('data', name);
  if (!app.dbPassword && !fs.readdirSync(data).length) return null;
  const id = `${stamp()}_${kind}`;
  const target = at('backups', name, id);
  const partial = `${target}.partial`;
  fs.mkdirSync(partial, { recursive: true, mode: 0o700 });
  const proc = running.get(name);
  // Files such as SQLite databases are copied while the app is frozen, so the copy is consistent.
  if (proc?.child) killGroup(proc.child.pid, 'SIGSTOP');
  try {
    await run('cp', ['-a', '--reflink=auto', data, path.join(partial, 'data')]);
  } finally {
    if (proc?.child) killGroup(proc.child.pid, 'SIGCONT');
  }
  if (app.dbPassword) await run('pg_dump', ['-Fc', '-f', path.join(partial, 'db.dump')], { env: appPg(name, app) });
  fs.renameSync(partial, target);
  const same = backupsOf(name).filter(b => b.endsWith(`_${kind}`));
  for (const old of same.slice(0, -KEEP_BACKUPS)) fs.rmSync(at('backups', name, old), { recursive: true, force: true });
  return id;
}

async function restore(name, id, log) {
  const app = appOf(name);
  if (!backupsOf(name).includes(id)) throw new UserError(`${name} has no backup ${id}. See: status ${name}`);
  const source = at('backups', name, id);
  const dump = path.join(source, 'db.dump');
  const restoreDb = app.dbPassword && fs.existsSync(dump);
  const newDb = `${dbName(name)}_new`;
  const data = at('data', name);
  // Everything is restored next to the live data first, so a broken backup changes nothing.
  if (restoreDb) {
    await admin(`DROP DATABASE IF EXISTS ${newDb} WITH (FORCE)`);
    await createEmptyDb(name, newDb);
    await run('pg_restore', ['--no-owner', '--exit-on-error', '-d', newDb, dump], { env: appPg(name, app) });
  }
  fs.rmSync(`${data}.new`, { recursive: true, force: true });
  await run('cp', ['-a', '--reflink=auto', path.join(source, 'data'), `${data}.new`]);
  if (isRoot) await run('chown', ['-hR', `${app.uid}:${app.uid}`, `${data}.new`]);

  if (!app.stopped) await activate(name, { ...app, stopped: true });
  try {
    const safety = await backup(name, app, 'before-restore');
    if (safety) log(`The state until now is kept as backup ${safety}\n`);
    if (restoreDb) {
      await admin(`DROP DATABASE ${dbName(name)} WITH (FORCE)`);
      await admin(`ALTER DATABASE ${newDb} RENAME TO ${dbName(name)}`);
    }
    fs.rmSync(data, { recursive: true, force: true });
    fs.renameSync(`${data}.new`, data);
  } finally {
    if (!app.stopped) await activate(name, app);
  }
}

async function dailyBackups() {
  for (const [name, app] of Object.entries(state.apps)) {
    const last = backupsOf(name).filter(b => b.endsWith('_daily')).at(-1);
    if (last && fs.statSync(at('backups', name, last)).ctimeMs > Date.now() - DAY) continue;
    await enqueue(() => state.apps[name] && backup(name, app, 'daily'))
      .catch(error => console.error(`Backup of ${name}:`, error));
  }
}

// ---- commands ----------------------------------------------------------------------------------------------------

const ACTIONS = {
  async stop(name) { await activate(name, { ...appOf(name), stopped: true }); },
  async start(name) { await activate(name, { ...appOf(name), stopped: false }); },
  async env(name, { set = {}, unset = [] }) {
    const app = structuredClone(appOf(name));
    app.env = checkedEnv({ ...app.env, ...set });
    for (const key of unset) delete app.env[key];
    await activate(name, app);
  },
  async rollback(name, _, log) {
    const app = appOf(name);
    const older = Object.keys(app.versions).sort().filter(r => r < app.release).at(-1);
    if (!older) throw new UserError(`${name} has no older version to go back to.`);
    await backup(name, app, 'before-deploy');
    await activate(name, { ...structuredClone(app), start: undefined, ...app.versions[older], release: older, stopped: false });
    log(`Back on version ${older}. Data was not changed.\n`);
  },
  async backup(name, _, log) {
    log(`Backup: ${await backup(name, appOf(name), 'manual') ?? 'nothing to back up'}\n`);
  },
  async restore(name, { id }, log) { await restore(name, String(id), log); },
  async sql(name, { sql, write }, log) {
    const app = appOf(name);
    if (!app.dbPassword) throw new UserError(`${name} has no PostgreSQL database.`);
    if (write) log(`Backup: ${await backup(name, app, 'before-sql')}\n`);
    // As the app's user: psql can run shell commands.
    await run('psql', ['-X', '-v', 'ON_ERROR_STOP=1', '--single-transaction', '-f', '-'], {
      input: String(sql), log, seconds: 60, cwd: '/', ...runAs(app.uid),
      env: { ...appPg(name, app), ...(!write && { PGOPTIONS: '-c default_transaction_read_only=on' }) },
    });
  },
  async delete(name, { confirm }, log) {
    const app = appOf(name);
    if (confirm !== name) throw new UserError('Repeat the name to confirm.');
    const kept = await backup(name, app, 'deleted');
    const next = structuredClone(state);
    delete next.apps[name];
    await pointCaddy(next.apps);
    await stop(running.get(name));
    running.delete(name);
    saveState(next);
    if (app.dbPassword) await dropDb(name);
    for (const part of ['releases', 'home', 'data']) fs.rmSync(at(part, name), { recursive: true, force: true });
    if (kept) log(`Its data is kept on the server as backup ${kept}\n`);
  },
};

const describe = ([name, app]) => ({
  name, url: `https://${hostOf(name)}`, type: app.type, postgres: Boolean(app.dbPassword), release: app.release,
  state: app.stopped ? 'stopped' : app.type === 'static' || running.get(name)?.child ? 'running' : 'crashed, restarting',
  settings: Object.keys(app.env),
});

let queue = Promise.resolve();
/** One change at a time. */
function enqueue(job) {
  const result = queue.then(job);
  queue = result.catch(() => {});
  return result;
}

async function readJson(req) {
  let body = '';
  for await (const chunk of req) if ((body += chunk).length > 1024 ** 2) throw new UserError('Request too large');
  return body ? JSON.parse(body) : {};
}

async function receive(req) {
  const file = at('uploads', crypto.randomUUID());
  let size = 0;
  try {
    await pipeline(req, async function* (source) {
      for await (const chunk of source) {
        if ((size += chunk.length) > MAX_UPLOAD) throw new UserError('The upload is larger than 500 MB.');
        yield chunk;
      }
    }, fs.createWriteStream(file, { mode: 0o600 }));
  } catch (error) {
    fs.rmSync(file, { force: true });
    throw error;
  }
  return file;
}

/** Streams progress as text. The last line is JSON and says whether it worked. */
async function change(res, job) {
  res.writeHead(200, { 'content-type': 'text/plain; charset=utf-8' });
  const log = text => res.write(text);
  try {
    await enqueue(() => job(log));
    res.end('\n{"ok":true}\n');
  } catch (error) {
    if (!(error instanceof UserError)) console.error(error);
    res.end(`\n${JSON.stringify({ ok: false, error: error.message })}\n`);
  }
}

async function api(req, res) {
  const url = new URL(req.url, 'http://localhost');
  const json = (status, body) => res.writeHead(status, { 'content-type': 'application/json' }).end(JSON.stringify(body));
  if (url.pathname === '/health') return json(200, { ok: true });
  // Apps run in this container too. Only the T3 container may send commands.
  if (req.socket.remoteAddress === req.socket.localAddress && !process.env.APPS_TEST) return json(403, { error: 'Forbidden' });
  if (url.pathname === '/apps') return json(200, { domain: DOMAIN, apps: Object.entries(state.apps).map(describe) });

  const [, name, action] = url.pathname.match(/^\/apps\/([a-z0-9](?:[a-z0-9-]{0,38}[a-z0-9])?)(?:\/([a-z]+))?$/) ?? [];
  if (!name) return json(400, { error: 'Names have 1 to 40 lowercase letters, digits or hyphens.' });
  if (req.method === 'GET') {
    const app = appOf(name);
    if (!action) return json(200, { ...describe([name, app]), versions: Object.keys(app.versions).sort(), backups: backupsOf(name) });
    if (action === 'logs') return res.end(tail(at('logs', `${name}.log`), Number(url.searchParams.get('lines')) || 100));
  }
  if (req.method === 'POST' && action === 'deploy') {
    const options = JSON.parse(Buffer.from(req.headers['x-options'] ?? 'e30=', 'base64').toString());
    const archive = await receive(req);
    return change(res, log => deploy(name, archive, options, log).finally(() => fs.rmSync(archive, { force: true })));
  }
  if (req.method === 'POST' && Object.hasOwn(ACTIONS, action ?? '')) {
    const body = await readJson(req);
    return change(res, log => ACTIONS[action](name, body, log));
  }
  return json(404, { error: 'Unknown command' });
}

// ---- start and stop ----------------------------------------------------------------------------------------------

let shuttingDown = false;
if (fs.existsSync(STATE)) state = JSON.parse(fs.readFileSync(STATE, 'utf8'));
fs.mkdirSync(ROOT, { recursive: true });
fs.rmSync(at('uploads'), { recursive: true, force: true });
for (const dir of ['uploads', 'releases', 'home', 'data', 'logs', 'backups']) fs.mkdirSync(at(dir), { recursive: true });
for (const dir of ['logs', 'backups']) fs.chmodSync(at(dir), 0o700);
fs.chmodSync(at('uploads'), 0o711);

const caddy = await startCaddy();
for (const [name, app] of Object.entries(state.apps)) {
  if (app.stopped || app.type === 'static') continue;
  const proc = { name, app, port: await freePort(), crashes: 0 };
  running.set(name, proc);
  launch(proc);
}
await pointCaddy(state.apps);

const server = http.createServer({ maxHeaderSize: 256 * 1024 }, (req, res) => {
  api(req, res).catch(error => {
    if (!(error instanceof UserError)) console.error(error);
    if (!res.headersSent) res.writeHead(400, { 'content-type': 'application/json' });
    res.end(JSON.stringify({ error: error.message }));
  });
});
server.requestTimeout = 0;
server.listen(API_PORT, () => console.log(`Ready: ${Object.keys(state.apps).length} apps on ${DOMAIN}`));
setInterval(dailyBackups, 3600 * 1000);
setTimeout(dailyBackups, 60_000);

for (const signal of ['SIGTERM', 'SIGINT']) {
  process.on(signal, async () => {
    if (shuttingDown) return;
    shuttingDown = true;
    await Promise.all([...running.values()].map(stop));
    caddy.kill();
    process.exit(0);
  });
}
