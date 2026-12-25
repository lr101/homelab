// Runs one person's apps: builds uploads, starts them, checks them, and points Caddy at them.
// Port 8080 serves the apps and the approval page, only to Traefik (which admits only signed-in
// Pocket ID users, and checks their group on the approval page). Port 9000 takes commands,
// only from the owner's T3 container. Commands that show or change live data wait until someone approves them on that page.
import { spawn } from 'node:child_process';
import crypto from 'node:crypto';
import dns from 'node:dns/promises';
import fs from 'node:fs';
import http from 'node:http';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { pipeline } from 'node:stream/promises';
import { setTimeout as sleep } from 'node:timers/promises';

import { CONTENT_POLICY, languageOf, listPage, messagePage, requestPage } from './approval-page.mjs';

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
const KEEP_DELETED = 7 * DAY; // the backups and log of a deleted app are purged this long after deletion
const NOBODY = 65534; // Caddy
const BUILDER = 65532; // builds: no access to any app's data, settings files or processes
const READER = 65533; // psql for approved reading: no access to any file or app
const CONFINE = new URL('confine.py', import.meta.url).pathname;
const isRoot = process.getuid() === 0; // false only in tests

if (!DOMAIN || !PG.PGHOST || !PG.PGPASSWORD || !process.env.APPS_WEB_HOST || !process.env.APPS_API_HOST) {
  console.error('APPS_DOMAIN, APPS_WEB_HOST, APPS_API_HOST, PGHOST and POSTGRES_PASSWORD must be set');
  process.exit(1);
}

// This container's own addresses: one in the network with Traefik, one in the network with T3.
const { address: WEB_IP } = await dns.lookup(process.env.APPS_WEB_HOST, 4);
const { address: API_IP } = await dns.lookup(process.env.APPS_API_HOST, 4);
const WEB_CIDR = process.env.APPS_WEB_CIDR // set only in tests
  ?? Object.values(os.networkInterfaces()).flat().find(i => i.address === WEB_IP)?.cidr;
if (!WEB_CIDR || WEB_IP === API_IP) {
  console.error('APPS_WEB_HOST and APPS_API_HOST must be names of this container in two different networks');
  process.exit(1);
}

class UserError extends Error {}
const at = (...parts) => path.join(ROOT, ...parts);
const APPROVE = 'approve'; // approve.<domain> is the approval page, so no app can have this name
const releaseDir = (name, release) => at('releases', name, release);
const hostOf = name => `${name}.${DOMAIN}`;
const stamp = () => new Date().toISOString().replace(/[:.]/g, '-');
const runAs = uid => (isRoot ? { uid, gid: uid } : {});

// ---- state -------------------------------------------------------------------------------------------------------

const STATE = at('state.json');
let state = { nextUid: 20000, apps: {}, deleted: {} }; // deleted: name -> when it was deleted (ms), until cleaned up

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
const readerName = name => `ro_${dbName(name)}`;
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
  await admin(`DROP ROLE IF EXISTS ${readerName(name)}`);
}

/** A login that can only read. The app's own login could switch a read-only session back to writing. */
async function readerPg(name) {
  const role = readerName(name);
  const password = crypto.randomBytes(24).toString('hex');
  const exists = (await admin(`SELECT 1 FROM pg_roles WHERE rolname = '${role}'`)).trim();
  await admin(`${exists ? 'ALTER' : 'CREATE'} ROLE ${role} LOGIN PASSWORD '${password}'`);
  await admin(`GRANT pg_read_all_data TO ${role}`);
  await admin(`GRANT CONNECT ON DATABASE ${dbName(name)} TO ${role}`);
  return { ...PG, PGUSER: role, PGPASSWORD: password, PGDATABASE: dbName(name), PGOPTIONS: '-c default_transaction_read_only=on' };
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

function buildEnv(name, app) {
  const dir = releaseDir(name, app.release);
  return {
    LANG: 'C.UTF-8', PYTHONUNBUFFERED: '1', ...app.env,
    PATH: `${dir}/.venv/bin:${dir}/node_modules/.bin:${process.env.PATH}`,
    HOME: at('builds', name),
    APP_URL: `https://${hostOf(name)}`,
  };
}

function appEnv(name, app) {
  return {
    ...buildEnv(name, app),
    HOME: at('home', name),
    DATA_DIR: at('data', name),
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
  // The output of an app that is already online can contain live data. A new app has none yet.
  throw new UserError(state.apps[name] ? `${reason}\nIts output is in the logs of ${name}, which need the user's approval.`
    : `${reason}\nIts last output:\n${tail(at('logs', `${name}.log`), 40).split(from).pop()}`);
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
  // The session cookie would let an app act as its visitor, for example on the approval page.
  return `{
  admin unix/${RUN}/caddy.sock
  auto_https off
  persist_config off
  servers {
    trusted_proxies static private_ranges
    trusted_proxies_unix
  }
}
(apps) {
  encode
  request_header Cookie "TraefikOidcAuth[^;]*(; )?" ""
  ${Object.entries(apps).map(site).join('\n')}
  handle {
    respond "There is no app at this address." 404
  }
}
http://:${WEB_PORT} {
  bind ${WEB_IP}
  @not_traefik {
    not {
      remote_ip ${WEB_CIDR}
      not remote_ip ${WEB_IP}
    }
  }
  @approve host ${hostOf(APPROVE)}
  route { # keeps this order; Caddy would otherwise run abort last
    abort @not_traefik
    handle @approve {
      reverse_proxy unix/${RUN}/approve.sock
    }
    handle {
      import apps
    }
  }
}
http:// {
  bind unix/${RUN}/pages.sock|0600
  import apps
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
  for (const socket of ['caddy.sock', 'pages.sock']) fs.rmSync(path.join(RUN, socket), { force: true });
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

/** The agent sees what a build prints, so a build gets nothing that leads to live data: it runs as another user, without
 * DATABASE_URL and DATA_DIR, and cannot connect to running apps. */
async function build(name, app, log) {
  // These two kinds of connection get past confine.py. The stack's docker-compose.yml switches them off.
  for (const setting of isRoot ? ['net/mptcp/enabled', 'net/ipv4/tcp_fastopen'] : []) {
    const file = `/proc/sys/${setting}`;
    if (fs.existsSync(file) && fs.readFileSync(file, 'utf8').trim() !== '0') {
      throw new UserError(`The server is not set up completely: ${setting} must be 0 (sysctls in docker-compose.yml).`);
    }
  }
  const ports = [PG.PGPORT, WEB_PORT, API_PORT, `${FIRST_PORT}-${FIRST_PORT + 999}`].join();
  const dir = releaseDir(name, app.release);
  const has = file => fs.existsSync(path.join(dir, file));
  const step = async (command, ...args) => {
    log(`$ ${command} ${args.join(' ')}\n`);
    try {
      await run('python3', ['-I', CONFINE, ports, command, ...args], { cwd: dir, log, seconds: BUILD_SECONDS,
        env: { npm_config_update_notifier: 'false', ...buildEnv(name, app) }, ...runAs(BUILDER) });
    } catch {
      throw new UserError(`${command} failed, see above. Builds have no DATABASE_URL, DATA_DIR or access to running apps: `
        + 'do such steps, for example migrations, when the app starts.');
    }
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
  if (name === APPROVE) throw new UserError(`The name ${APPROVE} is reserved.`);
  for (const [key, value] of Object.entries(options)) {
    if (!OPTION_CHECKS[key]?.(value)) throw new UserError(`Invalid option ${key}`);
  }
  const existing = state.apps[name];
  if (existing && existing.id !== options.id && !options.update) {
    throw new UserError(`${name} is already the name of another app. Choose another name, or pass --update to replace `
      + 'that app (its data stays).');
  }
  if (!existing) {
    if (state.deleted?.[name]) removeLeftovers(name); // a reused name must not inherit the old app's backups or log
    const { [name]: _gone, ...deleted } = state.deleted ?? {};
    saveState({ ...state, nextUid: state.nextUid + 1, deleted });
  }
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
    const dir = makeDir(releaseDir(name, app.release), BUILDER, 0o755);
    makeDir(at('builds', name), BUILDER, 0o755); // caches, and Python versions that the app uses
    makeDir(at('home', name), app.uid);
    makeDir(at('data', name), app.uid);
    if (isRoot) fs.chownSync(archive, BUILDER, BUILDER);
    await run('tar', ['-xzf', archive, '--no-same-owner', '--no-same-permissions'], { cwd: dir, ...runAs(BUILDER) });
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
    if (!existing) for (const part of ['releases', 'builds', 'home', 'data']) fs.rmSync(at(part, name), { recursive: true, force: true });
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
  const newDb = `new_${dbName(name)}`; // not app_*: that could be another app's database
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
  cleanupDeletedApps();
  for (const [name, app] of Object.entries(state.apps)) {
    const last = backupsOf(name).filter(b => b.endsWith('_daily')).at(-1);
    if (last && fs.statSync(at('backups', name, last)).ctimeMs > Date.now() - DAY) continue;
    await enqueue(() => state.apps[name] && backup(name, app, 'daily'))
      .catch(error => console.error(`Backup of ${name}:`, error));
  }
}

/** Removes everything a deleted app left behind for recovery: its backups folder and its log. */
function removeLeftovers(name) {
  fs.rmSync(at('backups', name), { recursive: true, force: true });
  for (const file of [`${name}.log`, `${name}.log.1`]) fs.rmSync(at('logs', file), { force: true });
}

/** A week after an app was deleted, purge its leftovers. Its database was already dropped at deletion. */
function cleanupDeletedApps() {
  const deleted = { ...state.deleted };
  let changed = false;
  for (const [name, when] of Object.entries(deleted)) {
    if (when > Date.now() - KEEP_DELETED) continue;
    removeLeftovers(name);
    delete deleted[name];
    changed = true;
    console.log(`Purged the leftovers of the deleted app ${name}.`);
  }
  if (changed) saveState({ ...state, deleted });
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
    // Never as root: psql can run shell commands.
    await run('psql', ['-X', '-v', 'ON_ERROR_STOP=1', '--single-transaction', '-f', '-'], {
      input: String(sql), log, seconds: 60, cwd: '/', ...runAs(write ? app.uid : READER),
      env: write ? appPg(name, app) : await readerPg(name),
    });
  },
  async logs(name, { lines }, log) { log(tail(at('logs', `${name}.log`), Number(lines) || 100)); },
  async fetch(name, { path: url, bytes }, log) { log(await loadPage(name, url, Number(bytes) || 3000)); },
  async delete(name, _, log) {
    const app = appOf(name);
    const kept = await backup(name, app, 'deleted');
    const next = structuredClone(state);
    delete next.apps[name];
    next.deleted = { ...next.deleted, [name]: Date.now() };
    await pointCaddy(next.apps);
    await stop(running.get(name));
    running.delete(name);
    saveState(next);
    windows.delete(name);
    for (const [id, request] of requests) if (request.name === name) requests.delete(id);
    if (app.dbPassword) await dropDb(name);
    for (const part of ['releases', 'builds', 'home', 'data']) fs.rmSync(at(part, name), { recursive: true, force: true });
    if (kept) log(`Its data is kept on the server as backup ${kept}, then removed 7 days after deletion.\n`);
  },
};

/** The page as visitors get it, through a socket that only this server can use. */
function loadPage(name, url, bytes) {
  return new Promise((resolve, reject) => {
    const headers = { host: hostOf(name), 'x-forwarded-proto': 'https' };
    http.get({ socketPath: path.join(RUN, 'pages.sock'), path: url, headers, timeout: 30_000 }, response => {
      let body = Buffer.alloc(0);
      const done = () => resolve(`Status ${response.statusCode}, ${response.headers['content-type']}\n${body.subarray(0, bytes)}\n`);
      response.on('data', chunk => {
        body = Buffer.concat([body, chunk]);
        if (body.length >= bytes) { done(); response.destroy(); }
      }).on('end', done).on('error', done);
    }).on('timeout', function () { this.destroy(new UserError('The page did not answer within 30 s.')); }).on('error', reject);
  });
}

// ---- approval ----------------------------------------------------------------------------------------------------

const MINUTE = 60_000;
const WINDOW = 60 * MINUTE;
const requests = new Map(); // id -> { name, what, reads, reason, status, until }
const windows = new Map(); // name -> Map of what may be read ('all' or a path) -> until when

const need = (ok, message) => { if (!ok) throw new UserError(message); };
/** Commands that show or change live data: whether they only read, and what the user is asked to approve.
 * Reading is approved for one page, or for everything: all pages, the database and the logs. */
const GATED = {
  logs: () => ({ reads: true, what: ['all'] }),
  fetch(name, { path: url, all }) {
    need(typeof url === 'string' && /^\/[\x21-\x7e]*$/.test(url), 'The path must start with / and contain no spaces.');
    return { reads: true, what: all ? ['all'] : ['page', url] };
  },
  sql(name, { sql, write }) {
    need(appOf(name).dbPassword, `${name} has no PostgreSQL database.`);
    need(typeof sql === 'string' && sql.trim(), 'There is no SQL.');
    return write ? { reads: false, what: ['write', sql] } : { reads: true, what: ['all'] };
  },
  restore(name, { id }) {
    need(backupsOf(name).includes(id), `${name} has no backup ${id}. See: status ${name}`);
    return { reads: false, what: ['restore', id] };
  },
  delete(name, { confirm }) {
    need(confirm === name, 'Repeat the name to confirm.');
    return { reads: false, what: ['delete', name] };
  },
};

class ApprovalNeeded extends UserError {
  constructor(message, url) { super(message); this.approval = url; }
}

function audit(text) {
  fs.appendFileSync(at('approvals.log'), `${new Date().toISOString()} ${text}\n`, { mode: 0o600 });
}

/** Returns if the user has approved exactly this command. Otherwise asks for it and throws. */
function checkApproval(name, action, body) {
  const { reads, what } = GATED[action](name, body);
  const now = Date.now();
  for (const [id, request] of requests) if (request.until < now) requests.delete(id);
  const record = `${name}: ${JSON.stringify(what)}`;
  const allowed = windows.get(name);
  if (reads && [allowed?.get('all'), allowed?.get(what[1])].some(until => until > now)) {
    return audit(`read ${name}: ${JSON.stringify([action, action === 'sql' ? body.sql : body.path])}`);
  }

  const known = [...requests].find(([, r]) => r.name === name && JSON.stringify(r.what) === JSON.stringify(what));
  let id = known?.[0];
  if (known?.[1].status === 'approved' && !reads) {
    requests.delete(id);
    return audit(`used once ${record}`);
  }
  if (known?.[1].status === 'refused') throw new UserError('The user refused this. Do not ask again or look for another way.');
  if (known?.[1].status !== 'pending') {
    const { reason } = body;
    need(typeof reason === 'string' && reason.trim().length > 4 && reason.trim().length <= 200, 'Say in one short sentence, at most 200 characters, why you need this (reason).');
    need([...requests.values()].filter(r => r.status === 'pending').length < 20, 'Too many open requests. Wait for the user.');
    id = crypto.randomBytes(12).toString('hex');
    requests.set(id, { name, what, reads, reason: reason.trim(), status: 'pending', until: now + 60 * MINUTE });
    audit(`asked ${record}`);
  }
  const url = `https://${hostOf(APPROVE)}/${id}`;
  throw new ApprovalNeeded(`This can show or change live data, so the user has to approve it: ${url}`, url);
}

async function approvalPage(req, res) {
  const lang = languageOf(req);
  const page = (status, html) => res.writeHead(status, {
    'content-type': 'text/html; charset=utf-8', 'cache-control': 'no-store', 'x-frame-options': 'DENY', 'referrer-policy': 'same-origin',
    'content-security-policy': CONTENT_POLICY,
  }).end(html);
  const id = req.url.slice(1);
  const request = requests.get(id);
  const open = request?.status === 'pending' && request.until > Date.now();

  if (req.method === 'POST') {
    // Another app's page must not be able to press the button for the user.
    if (req.headers.origin !== `https://${hostOf(APPROVE)}`) return page(403, messagePage(lang, 'failed'));
    if (!open) return page(410, messagePage(lang, 'gone'));
    let body = '';
    for await (const chunk of req) if ((body += chunk).length > 200) return page(400, messagePage(lang, 'failed'));
    const decision = new URLSearchParams(body).get('decision');
    if (!['allow', 'deny'].includes(decision)) return page(400, messagePage(lang, 'failed'));
    audit(`${decision} ${request.name}: ${JSON.stringify(request.what)}`);
    if (decision === 'allow' && request.reads) {
      const [kind, url] = request.what;
      const until = Date.now() + WINDOW;
      if (!windows.has(request.name)) windows.set(request.name, new Map());
      windows.get(request.name).set(url ?? 'all', until);
      for (const r of requests.values()) {
        if (r === request || (kind === 'all' && r.reads && r.name === request.name)) Object.assign(r, { status: 'approved', until });
      }
    } else {
      request.status = decision === 'deny' ? 'refused' : 'approved';
      request.until = Date.now() + WINDOW;
    }
    return page(200, messagePage(lang, decision === 'deny' ? 'refused' : 'approved'));
  }
  if (id === '') {
    const waiting = [...requests].filter(([, r]) => r.status === 'pending' && r.until > Date.now());
    return page(200, listPage(lang, waiting));
  }
  if (!open) return page(410, messagePage(lang, 'gone'));
  return page(200, requestPage(lang, request));
}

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
    res.end(`\n${JSON.stringify({ ok: false, error: error.message, approval: error.approval })}\n`);
  }
}

async function api(req, res) {
  const url = new URL(req.url, 'http://localhost');
  const json = (status, body) => res.writeHead(status, { 'content-type': 'application/json' }).end(JSON.stringify(body));
  if (url.pathname === '/health') return json(200, { ok: true });
  // Apps run in this container too. Only the T3 container may send commands.
  if (req.socket.remoteAddress === req.socket.localAddress && !process.env.APPS_TEST) return json(403, { error: 'Forbidden' });
  if (url.pathname === '/apps') return json(200, { domain: DOMAIN, apps: Object.entries(state.apps).map(describe) });

  const [, asked] = url.pathname.match(/^\/approvals\/(\w+)$/) ?? [];
  if (asked) {
    const request = requests.get(asked);
    return json(200, { status: request?.until > Date.now() ? request.status : 'gone' });
  }

  const [, name, action] = url.pathname.match(/^\/apps\/([a-z0-9](?:[a-z0-9-]{0,38}[a-z0-9])?)(?:\/([a-z]+))?$/) ?? [];
  if (!name) return json(400, { error: 'Names have 1 to 40 lowercase letters, digits or hyphens.' });
  if (req.method === 'GET') {
    const app = appOf(name);
    if (!action) return json(200, { ...describe([name, app]), versions: Object.keys(app.versions).sort(), backups: backupsOf(name) });
  }
  if (req.method === 'POST' && action === 'deploy') {
    const options = JSON.parse(Buffer.from(req.headers['x-options'] ?? 'e30=', 'base64').toString());
    const archive = await receive(req);
    return change(res, log => deploy(name, archive, options, log).finally(() => fs.rmSync(archive, { force: true })));
  }
  if (req.method === 'POST' && Object.hasOwn(ACTIONS, action ?? '')) {
    const body = await readJson(req);
    return change(res, log => {
      appOf(name);
      if (Object.hasOwn(GATED, action)) checkApproval(name, action, body);
      return ACTIONS[action](name, body, log);
    });
  }
  return json(404, { error: 'Unknown command' });
}

// ---- start and stop ----------------------------------------------------------------------------------------------

let shuttingDown = false;
if (fs.existsSync(STATE)) state = JSON.parse(fs.readFileSync(STATE, 'utf8'));
fs.mkdirSync(ROOT, { recursive: true });
fs.rmSync(at('uploads'), { recursive: true, force: true });
for (const dir of ['uploads', 'releases', 'builds', 'home', 'data', 'logs', 'backups']) fs.mkdirSync(at(dir), { recursive: true });
for (const dir of ['logs', 'backups']) fs.chmodSync(at(dir), 0o700);
fs.chmodSync(at('uploads'), 0o711);

// Before Caddy, which passes requests for the approval page on to this socket.
makeDir(RUN, NOBODY);
const APPROVE_SOCKET = path.join(RUN, 'approve.sock');
fs.rmSync(APPROVE_SOCKET, { force: true });
await new Promise(resolve => http.createServer((req, res) => {
  approvalPage(req, res).catch(error => { console.error(error); res.destroy(); });
}).listen(APPROVE_SOCKET, resolve));
fs.chmodSync(APPROVE_SOCKET, 0o600);
if (isRoot) fs.chownSync(APPROVE_SOCKET, NOBODY, NOBODY);

const caddy = await startCaddy();
for (const [name, app] of Object.entries(state.apps)) {
  if (app.stopped || app.type === 'static') continue;
  const proc = { name, app, port: await freePort(), crashes: 0 };
  running.set(name, proc);
  launch(proc);
}
await pointCaddy(state.apps);

const onRequest = (req, res) => {
  api(req, res).catch(error => {
    if (!(error instanceof UserError)) console.error(error);
    if (!res.headersSent) res.writeHead(400, { 'content-type': 'application/json' });
    res.end(JSON.stringify({ error: error.message }));
  });
};
for (const address of new Set([API_IP, '127.0.0.1'])) { // the second one is for the container's health check
  const server = http.createServer({ maxHeaderSize: 256 * 1024 }, onRequest);
  server.requestTimeout = 0;
  server.listen(API_PORT, address);
}
console.log(`Ready: ${Object.keys(state.apps).length} apps on ${DOMAIN}`);
cleanupDeletedApps(); // and again every hour inside dailyBackups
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
