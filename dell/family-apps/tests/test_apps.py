"""Runs server.mjs and the skill's command against a throwaway PostgreSQL and Caddy; no Docker needed.

As a normal user: python3 -m unittest discover -s dell/family-apps/tests -v
Needs node, npm, caddy, and PostgreSQL's server programs. Not covered here: separate system users per app, which need root.
"""
import glob
import http.client
import json
import os
import re
import secrets
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
CLI = HERE / "skill/scripts/apps.py"
PG_BIN = (sorted(glob.glob("/usr/lib/postgresql/*/bin")) or [""])[-1]
DOMAIN = "test.example"

# Counts visits in PostgreSQL and in DATA_DIR. BROKEN is replaced to make bad versions.
SERVER_JS = """
const http = require('http'), fs = require('fs'), { execFileSync } = require('child_process');
const sql = q => execFileSync('psql', [process.env.DATABASE_URL, '-XAtqc', q]).toString().trim();
if (process.env.DATABASE_URL) sql('CREATE TABLE IF NOT EXISTS visits (at timestamptz)');
/*BROKEN*/
http.createServer((q, r) => {
  if (q.url === '/crash') process.exit(1);
  if (q.url === '/visit') { sql('INSERT INTO visits VALUES (now())'); fs.appendFileSync(process.env.DATA_DIR + '/v', 'x'); }
  const count = process.env.DATABASE_URL ? sql('SELECT count(*) FROM visits') : '-';
  const file = process.env.DATA_DIR + '/v';
  r.end(`VERSION db=${count} file=${fs.existsSync(file) ? fs.readFileSync(file).length : 0} ` +
    `proto=${q.headers['x-forwarded-proto']} cookie=${q.headers.cookie} flavor=${process.env.FLAVOR} admin=${process.env.POSTGRES_PASSWORD}`);
}).listen(process.env.PORT);
"""


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


@unittest.skipUnless(os.geteuid() != 0 and PG_BIN and shutil.which("caddy"), "needs PostgreSQL, Caddy and a normal user")
class AppsTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.temp.cleanup)
        cls.dir = Path(cls.temp.name)
        cls.pg_port, cls.web, cls.api = free_port(), free_port(), free_port()
        password = secrets.token_hex()
        (cls.dir / "pw").write_text(password)
        subprocess.run([f"{PG_BIN}/initdb", "-D", cls.dir / "pg", "-U", "postgres", "-A", "scram-sha-256",
                        "--pwfile", cls.dir / "pw", "--no-sync"], check=True, capture_output=True)
        cls.pg = subprocess.Popen([f"{PG_BIN}/postgres", "-D", cls.dir / "pg", "-p", str(cls.pg_port), "-k", cls.dir,
                                   "-c", "fsync=off"], stderr=open(cls.dir / "pg.log", "w"))
        cls.addClassCleanup(lambda: (cls.pg.terminate(), cls.pg.wait()))
        cls.env = {**os.environ, "APPS_ROOT": str(cls.dir / "srv"), "APPS_RUN": str(cls.dir / "run"), "APPS_DOMAIN": DOMAIN,
                   "APPS_WEB_PORT": str(cls.web), "APPS_API_PORT": str(cls.api), "APPS_HEALTH_SECONDS": "5", "APPS_TEST": "1",
                   # Stand-ins for the networks: T3 is 127.0.0.1, Traefik is 127.0.0.3
                   "APPS_API_HOST": "127.0.0.1", "APPS_WEB_HOST": "127.0.0.2", "APPS_WEB_CIDR": "127.0.0.3/32",
                   "APPS_FIRST_PORT": str(21000 + os.getpid() % 10 * 1000),  # test runs side by side must not share ports
                   "PGHOST": "127.0.0.1", "PGPORT": str(cls.pg_port), "POSTGRES_PASSWORD": password,
                   "APPS_URL": f"http://127.0.0.1:{cls.api}"}
        while subprocess.run([f"{PG_BIN}/pg_isready", "-qh", "127.0.0.1", "-p", str(cls.pg_port)]).returncode:
            time.sleep(0.1)
        cls.start_server()
        cls.addClassCleanup(lambda: cls.stop_server())

    @classmethod
    def start_server(cls, **env):
        cls.server = subprocess.Popen(["node", HERE / "server.mjs"], env={**cls.env, **env},
                                      stdout=open(cls.dir / "out.log", "a"), stderr=subprocess.STDOUT)
        for _ in range(100):
            try:
                return urllib.request.urlopen(f"{cls.env['APPS_URL']}/health").read()
            except OSError:
                time.sleep(0.1)
        raise AssertionError((cls.dir / "out.log").read_text())

    @classmethod
    def stop_server(cls):
        cls.server.terminate()
        cls.server.wait(20)

    def apps(self, *args, ok=True, decision="allow"):
        """Runs the agent's command. Where it needs approval, the user decides and the agent repeats it."""
        args = list(map(str, args))
        if args[0] in ("fetch", "logs", "sql", "restore", "delete"):
            args.insert(1, "--reason=Checking <b>this</b> for you")
        result = self.run_command(*args)
        if result.returncode == 3 and decision:
            self.assertEqual(self.decide(self.link_in(result.stdout), decision), 200)
            result = self.run_command(*args)
        output = result.stdout + result.stderr
        self.assertEqual(result.returncode == 0, ok, output)
        return output

    def run_command(self, *args):
        return subprocess.run([sys.executable, CLI, *args], env=self.env, capture_output=True, text=True)

    def link_in(self, output):
        return re.search(rf"https://approve\.{DOMAIN}(/\w+)", output)[1]

    def visit(self, host, path="/", method="GET", body=None, source="127.0.0.3", **headers):
        """A request as Traefik passes it on."""
        connection = http.client.HTTPConnection("127.0.0.2", self.web, timeout=10, source_address=(source, 0))
        headers = {"Host": f"{host}.{DOMAIN}", "X-Forwarded-Proto": "https", **{k.replace("_", "-"): v for k, v in headers.items()}}
        try:
            connection.request(method, path, body, headers)
            response = connection.getresponse()
            return response.status, response.read().decode()
        finally:
            connection.close()

    def decide(self, link, decision, origin=f"https://approve.{DOMAIN}"):
        return self.visit("approve", link, "POST", f"decision={decision}", Origin=origin)[0]

    def page(self, name, path="/"):
        status, body = self.visit(name, path)
        return body if status < 400 else f"{status} {body}"

    def folder(self, name, **files):
        folder = self.dir / "src" / name
        folder.mkdir(parents=True, exist_ok=True)
        for file, text in files.items():
            (folder / file.replace("__", ".")).write_text(text)
        return folder

    def node_app(self, name, version, broken=""):
        return self.folder(name, server__js=SERVER_JS.replace("VERSION", version).replace("/*BROKEN*/", broken),
                           package__json=json.dumps({"name": "x", "scripts": {"start": "node server.js"}}))

    def test_static_site(self):
        site = self.folder("site", index__html="one", about__html="about")
        (site / ".env").write_text("SECRET=1")
        self.assertIn("https://site.test.example", self.apps("deploy", site, "--name", "site"))
        self.assertEqual(self.page("site"), "one")
        self.assertEqual(self.page("site", "/about"), "about")
        self.assertTrue(self.page("site", "/missing").startswith("404"))
        self.assertTrue(self.page("site", "/.env").startswith("404"))
        self.assertFalse(list((self.dir / "srv/releases/site").glob("*/.env")))
        self.folder("site", index__html="two")
        self.apps("deploy", site, "--spa")
        self.assertEqual(self.page("site"), "two")
        self.assertEqual(self.page("site", "/missing"), "two")
        self.apps("rollback", "site")
        self.assertEqual(self.page("site"), "one")
        self.assertTrue(self.page("site", "/missing").startswith("404"))
        self.apps("stop", "site")
        self.assertIn("503", self.page("site"))
        self.apps("start", "site")
        self.assertIn("Status 200", self.apps("fetch", "site"))

    def test_broken_versions_leave_the_old_one_online(self):
        app = self.node_app("shop", "v1")
        self.apps("deploy", app, "--name", "shop", "--postgres", "--env", "FLAVOR=red")
        self.page("shop", "/visit")
        self.assertEqual(self.page("shop"), "v1 db=1 file=1 proto=https cookie=undefined flavor=red admin=undefined")
        for broken, message in {
            "process.exit(3)": "stopped by itself",
            "require('http').createServer((q, r) => { r.statusCode = 500; r.end() }).listen(process.env.PORT); return": "error 500",
            "setInterval(() => {}, 1000); return": "must listen on the port",
            "this is not javascript": "SyntaxError",
        }.items():
            self.node_app("shop", "v2", broken)
            output = self.apps("deploy", app, ok=False)
            if message == "SyntaxError":  # printed by the app, so it could be live data
                self.assertNotIn(message, output)
                self.assertIn("need the user's approval", output)
                self.assertIn(message, self.apps("logs", "shop"))
            else:
                self.assertIn(message, output)
            self.assertIn("previous version is still online", output)
            self.assertIn("v1 db=1", self.page("shop"))
        self.folder("shop", package__json=json.dumps({"scripts": {"build": "exit 1", "start": "node server.js"}}))
        self.assertIn("previous version is still online", self.apps("deploy", app, ok=False))
        self.node_app("shop", "v2")
        self.apps("deploy", app)
        self.assertIn("v2 db=1 file=1", self.page("shop"))
        self.apps("rollback", "shop")
        self.assertIn("v1 db=1 file=1", self.page("shop"))
        self.assertIn("no older version", self.apps("rollback", "shop", ok=False))

        self.assertIn("stopped by itself", self.apps("env", "shop", "--set", "NODE_OPTIONS=--bad", ok=False))
        self.assertIn("flavor=red", self.page("shop"))
        self.apps("env", "shop", "--set", "FLAVOR=blue")
        self.assertIn("flavor=blue", self.page("shop"))
        self.assertNotIn("blue", self.apps("status", "shop"))
        self.assertIn("set by the server", self.apps("env", "shop", "--set", "PORT=1", ok=False))

        self.page("shop", "/crash")
        time.sleep(2.5)
        self.assertIn("v1", self.page("shop"))
        self.assertIn("Restarting in", self.apps("logs", "shop"))

    def test_failed_build_sees_no_live_data(self):
        self.apps("deploy", self.node_app("live", "v1"), "--name", "live", "--postgres", "--env", "FLAVOR=red")
        state = json.loads((self.dir / "srv/state.json").read_text())["apps"]["live"]
        first = int(self.env["APPS_FIRST_PORT"])
        ports = [p for p in range(first, first + 1000) if self.answers(p)]
        self.assertTrue(ports)  # the running app
        (self.dir / "src/live/build.js").write_text("""
            const net = require('net'), e = process.env;
            console.log(`url=${e.DATABASE_URL} data=${e.DATA_DIR} flavor=${e.FLAVOR} home=${e.HOME}`);
            const own = net.createServer(s => s.end()).listen(0, '127.0.0.1', async () => {
              for (const port of [PORTS, own.address().port]) await new Promise(done => net.connect(port, '127.0.0.1')
                .on('connect', () => { console.log(`port ${port} open`); done(); })
                .on('error', error => { console.log(`port ${port} ${error.code}`); done(); }));
              process.exit(e.FLAVOR === 'fail' ? 1 : 0);
            });""".replace("PORTS", ", ".join(map(str, [*ports, self.pg_port, self.api]))))
        package = self.dir / "src/live/package.json"
        package.write_text(json.dumps({"name": "x", "scripts": {"start": "node server.js", "build": "node build.js"}}))
        output = self.apps("deploy", self.dir / "src/live")
        self.assertIn("url=undefined data=undefined flavor=red", output)
        self.assertIn("builds/live", output)
        self.assertNotIn(state["dbPassword"], output)
        for port in [*ports, self.pg_port, self.api]:
            self.assertIn(f"port {port} EACCES", output)
        self.assertEqual(output.count(" open"), 1)  # its own port
        self.assertIn("v1 db=0", self.page("live"))
        self.assertIn("when the app starts", self.apps("deploy", self.dir / "src/live", "--env", "FLAVOR=fail", ok=False))
        self.assertIn("flavor=red", self.page("live"))

    def answers(self, port):
        with socket.socket() as s:
            return s.connect_ex(("127.0.0.1", port)) == 0

    def test_failed_first_deploy_leaves_nothing(self):
        app = self.node_app("oops", "v1", "process.exit(1)")
        output = self.apps("deploy", app, "--name", "oops", "--postgres", ok=False)
        self.assertIn("not created", output)
        self.assertIn("Its last output", output)  # a new app has no live data
        self.assertNotIn("oops", self.apps("list"))
        self.assertIn("404", self.page("oops"))
        self.node_app("oops", "v1")
        self.apps("deploy", app, "--name", "oops", "--postgres")
        self.assertIn("v1 db=0", self.page("oops"))

    def test_sql_backup_restore_delete(self):
        app = self.node_app("notes", "v1")
        self.apps("deploy", app, "--name", "notes", "--postgres")
        self.page("notes", "/visit")
        self.assertIn("1", self.apps("sql", "notes", "SELECT count(*) FROM visits"))
        self.assertIn("read-only", self.apps("sql", "notes", "DELETE FROM visits", ok=False))
        for escape in ("SET SESSION CHARACTERISTICS AS TRANSACTION READ WRITE; COMMIT; DELETE FROM visits",
                       "SET transaction_read_only = off; DELETE FROM visits"):
            self.assertIn("permission denied", self.apps("sql", "notes", escape, ok=False))
        self.apps("sql", "notes", "DELETE FROM visits; CREATE TABLE extra ()", "--write")
        self.page("notes", "/visit"), self.page("notes", "/visit")
        self.assertIn("db=2 file=3", self.page("notes"))
        saved = next(line.strip() for line in self.apps("status", "notes").splitlines() if "before-sql" in line)
        self.assertIn("before-restore", self.apps("restore", "notes", saved))
        self.assertIn("db=1 file=1", self.page("notes"))
        self.assertIn("does not exist", self.apps("sql", "notes", "SELECT * FROM extra", ok=False))
        self.apps("deploy", self.node_app("notes-new", "v1"), "--name", "notes-new", "--postgres")
        self.page("notes-new", "/visit")
        self.apps("restore", "notes", saved)
        self.assertIn("db=1", self.page("notes-new"))  # its database is app_notes_new
        self.assertIn("no backup", self.apps("restore", "notes", "../../x", ok=False))
        self.assertIn("db=1 file=1", self.page("notes"))

        # An app's login reaches only its own database.
        state = json.loads((self.dir / "srv/state.json").read_text())
        self.apps("deploy", self.node_app("other", "v1"), "--name", "other", "--postgres")
        url = f"postgres://app_notes:{state['apps']['notes']['dbPassword']}@127.0.0.1:{self.pg_port}"
        for database, code in {"app_notes": 0, "app_other": 2}.items():
            self.assertEqual(subprocess.run(["psql", f"{url}/{database}", "-c", ""], capture_output=True).returncode, code)

        self.apps("delete", "notes", "--confirm", "nots", ok=False)
        self.apps("delete", "notes", "--confirm", "notes")
        self.assertIn("404", self.page("notes"))
        self.assertTrue(list((self.dir / "srv/backups/notes").glob("*_deleted/db.dump")))

    def test_approval(self):
        app = self.node_app("private", "v1")
        self.apps("deploy", app, "--name", "private", "--postgres")
        self.page("private", "/visit")
        asks = {"fetch": ["private"], "logs": ["private"], "sql": ["private", "SELECT 1"], "delete": ["private", "--confirm=private"]}
        for command, args in asks.items():
            output = self.apps(command, *args, ok=False, decision=None)
            self.assertIn("APPROVAL NEEDED", output)
            self.assertNotIn("v1", output)
        links = {command: self.link_in(self.apps(command, *args, ok=False, decision=None)) for command, args in asks.items()}
        self.assertEqual(links["logs"], links["sql"])  # both ask to read everything
        self.assertEqual(len(set(links.values())), 3)  # repeating a command does not ask twice
        self.assertEqual(self.link_in(self.apps("fetch", "private", "--all", ok=False, decision=None)), links["sql"])
        change = ["sql", "private", "DELETE FROM visits", "--write"]
        links["write"] = self.link_in(self.apps(*change, ok=False, decision=None))

        # What the user sees. The agent's words are only text.
        body = self.visit("approve", links["sql"], Accept_Language="de-DE")[1]
        for text in ("1 Stunde", "Alle Seiten", "Datenbank", "Protokolle", "&#60;b&#62;this"):
            self.assertIn(text, body)
        self.assertNotIn("<b>this", body)
        self.assertNotIn("SELECT", body)
        self.assertNotIn("DELETE FROM", self.visit("approve", links["write"])[1])
        body = self.visit("approve", links["delete"], Accept_Language="de-DE")[1]
        for text in ("<h1>App löschen?</h1>", ">Löschen</button>", ">private<"):
            self.assertIn(text, body)
        body = self.visit("approve", links["fetch"])[1]
        self.assertIn("Read page?", body)
        self.assertNotIn("Database", body)
        self.assertIn(links["logs"], self.visit("approve", "/")[1])

        # Only the user's click on that page counts.
        for source in ("127.0.0.1", "127.0.0.2"):  # T3, and the apps container itself
            for host in ("approve", "private"):
                with self.assertRaises((http.client.HTTPException, OSError)):
                    self.visit(host, source=source)
        for origin in (f"https://private.{DOMAIN}", "null", ""):
            self.assertEqual(self.decide(links["sql"], "allow", origin), 403)
        self.assertEqual(self.decide(links["delete"], "window"), 400)
        self.assertIn("reserved", self.apps("deploy", app, "--name", "approve", "--update", ok=False))

        # One page means this path, as often as needed, and nothing else.
        self.assertEqual(self.decide(links["fetch"], "allow"), 200)
        self.assertEqual(self.decide(links["fetch"], "allow"), 410)
        for _ in range(2):
            self.assertIn("proto=https", self.apps("fetch", "private", decision=None))
        for other in (["fetch", "private", "/visit"], ["fetch", "private", "/?a=1"], ["fetch", "private", "all"],
                      ["logs", "private"], ["sql", "private", "SELECT 1"]):
            self.apps(*other, ok=False, decision=None)
        for command, body in {"sql": {"sql": "SELECT 1"}, "logs": {}, "fetch": {"all": True}}.items():
            request = urllib.request.Request(f"{self.env['APPS_URL']}/apps/private/{command}", method="POST",
                                             data=json.dumps({**body, "path": "/", "reason": "Trying"}).encode())
            with urllib.request.urlopen(request) as answer:  # the approved path does not open other commands
                self.assertIn('"approval":"https', answer.read().decode())
        self.apps("fetch", "private", "/no", ok=False, decision="deny")
        self.assertIn("refused", self.apps("fetch", "private", "/no", ok=False, decision=None))

        # A change means this command, one time.
        self.assertEqual(self.decide(links["write"], "allow"), 200)
        self.apps("sql", "private", "DELETE FROM visits WHERE true", "--write", ok=False, decision=None)
        self.apps(*change, decision=None)
        self.apps(*change, ok=False, decision=None)

        # Everything means reading in this app, and nothing else.
        self.assertEqual(self.decide(links["logs"], "allow"), 200)
        self.apps("fetch", "private", "/visit?any=path", decision=None)
        self.apps("logs", "private", decision=None)
        self.apps("sql", "private", "SELECT * FROM visits", decision=None)
        self.apps(*change, ok=False, decision=None)
        self.apps("delete", "private", "--confirm=private", ok=False, decision=None)
        self.apps("deploy", self.folder("public", index__html="x"), "--name", "public")
        self.apps("fetch", "public", ok=False, decision=None)
        log = (self.dir / "srv/approvals.log").read_text()
        self.assertIn("allow private", log)
        self.assertIn("SELECT * FROM visits", log)

        # Apps never see the visitor's sign-in.
        self.assertIn("cookie=a=1; b=2 ", self.visit("private", Cookie="a=1; TraefikOidcAuthAppsPapa.Session.0=x; b=2")[1])

    def test_waiting_for_the_decision(self):
        self.apps("deploy", self.node_app("slow", "v1"), "--name", "slow", "--postgres")
        change = ["sql", "slow", "DELETE FROM visits", "--write"]
        for command, decision, message in (["fetch", "slow"], "allow", "Approved"), (change, "allow", "Approved"), (["logs", "slow"], "deny", "refused"):
            output = self.apps(*command, ok=False, decision=None)
            link = self.link_in(output)
            self.assertIn(f"wait {link[1:]}", output)
            waiting = subprocess.Popen([sys.executable, CLI, "wait", link[1:]], env=self.env, text=True,
                                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            time.sleep(1)
            self.assertIsNone(waiting.poll())
            self.assertEqual(self.decide(link, decision), 200)
            self.assertIn(message, waiting.communicate(timeout=10)[0])
            self.assertEqual(waiting.returncode == 0, decision == "allow")
            self.apps(*command, ok=decision == "allow", decision=None)
        self.assertIn("nobody answered", self.run_command("wait", "abc").stderr)

    def test_relay(self):
        relay = subprocess.Popen(["node", HERE / "relay.mjs"], stdout=subprocess.PIPE, text=True,
                                 env={**self.env, "RELAY_HOST": "127.0.0.4"})
        self.addCleanup(lambda: (relay.kill(), relay.wait(), relay.stdout.close()))
        self.assertIn("127.0.0.4", relay.stdout.readline())
        env = {**self.env, "APPS_URL": f"http://127.0.0.4:{self.api}"}
        site = self.folder("relayed", index__html="hello", big__bin=secrets.token_hex(4_000_000))  # does not compress away
        for command in (["deploy", site, "--name", "relayed"], ["list"]):
            result = subprocess.run([sys.executable, CLI, *command], env=env, capture_output=True, text=True)
            self.assertIn("https://relayed.", result.stdout, result.stderr)
        self.assertEqual(self.page("relayed"), "hello")

    def test_deleted_app_leftovers_are_purged_after_a_week(self):
        self.apps("deploy", self.node_app("gone", "v1"), "--name", "gone", "--postgres")
        self.page("gone", "/visit")
        self.apps("delete", "gone", "--confirm", "gone", "--reason", "test the cleanup of deleted apps")
        backups = self.dir / "srv/backups/gone"
        log = self.dir / "srv/logs/gone.log"
        self.assertTrue(list(backups.glob("*_deleted/db.dump")))  # a last backup, with the database dump
        self.assertTrue(log.exists())
        self.assertIn("gone", json.loads((self.dir / "srv/state.json").read_text())["deleted"])

        self.stop_server(); self.start_server()  # not a week old yet: still kept
        self.assertTrue(backups.exists())

        state = json.loads((self.dir / "srv/state.json").read_text())
        state["deleted"]["gone"] -= 8 * 24 * 3600 * 1000  # pretend it was deleted eight days ago
        (self.dir / "srv/state.json").write_text(json.dumps(state))
        self.stop_server(); self.start_server()  # purged at startup
        self.assertFalse(backups.exists())
        self.assertFalse(log.exists())
        self.assertNotIn("gone", json.loads((self.dir / "srv/state.json").read_text()).get("deleted", {}))

        # A new app reusing a deleted app's name does not inherit its old backups.
        self.apps("deploy", self.node_app("reuse", "v1"), "--name", "reuse", "--postgres")
        self.page("reuse", "/visit")
        self.apps("delete", "reuse", "--confirm", "reuse", "--reason", "test name reuse")
        self.apps("deploy", self.node_app("reuse", "v2"), "--name", "reuse", "--postgres")
        self.assertIn("db=0", self.page("reuse"))  # a fresh database, not the old data
        self.assertFalse(list((self.dir / "srv/backups/reuse").glob("*_deleted")))
        self.assertNotIn("reuse", json.loads((self.dir / "srv/state.json").read_text()).get("deleted", {}))

    def test_names_do_not_collide(self):
        self.apps("deploy", self.folder("a", index__html="a"), "--name", "same")
        other = self.folder("b", index__html="b")
        self.assertIn("already the name", self.apps("deploy", other, "--name", "same", ok=False))
        self.assertEqual(self.page("same"), "a")
        self.apps("deploy", other, "--name", "same", "--update")
        self.assertEqual(self.page("same"), "b")
        self.apps("deploy", other, "--name", "../x", ok=False)

    def test_copied_folder_does_not_replace_the_original(self):
        site = self.folder("original", index__html="original")
        self.apps("deploy", site, "--name", "original")
        copy = shutil.copytree(site, self.dir / "src/copy")
        (copy / "index.html").write_text("copy")
        self.assertIn("is a copy of", self.apps("deploy", copy, ok=False))
        self.assertIn("is a copy of", self.apps("deploy", copy, "--name", "original", ok=False))
        self.assertEqual(self.page("original"), "original")
        self.apps("deploy", copy, "--name", "variant")
        self.assertEqual([self.page("original"), self.page("variant")], ["original", "copy"])

    def test_mcp(self):
        server = subprocess.Popen([sys.executable, CLI.with_name("mcp_server.py")], env=self.env, text=True,
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        self.addCleanup(lambda: (server.stdin.close(), server.wait(), server.stdout.close()))

        def ask(method, **params):
            server.stdin.write(json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}) + "\n")
            server.stdin.flush()
            return json.loads(server.stdout.readline())["result"]

        def tool(tool_name, /, ok=True, **arguments):
            result = ask("tools/call", name=tool_name, arguments=arguments)
            output = result["content"][0]["text"]
            if "APPROVAL NEEDED" in output:
                self.assertFalse(result["isError"])
                self.assertEqual(self.decide(self.link_in(output), "allow"), 200)
                return tool(tool_name, ok, **arguments)
            self.assertEqual(result["isError"], not ok, result)
            return output

        self.assertIn("list_apps", ask("initialize", protocolVersion="2025-06-18")["instructions"])
        tools = {t["name"]: t for t in ask("tools/list")["tools"]}
        self.assertTrue(tools["delete_app"]["annotations"]["destructiveHint"])
        self.assertIn("DATABASE_URL", tool("capabilities"))
        app = self.node_app("viamcp", "v1")
        self.assertIn("https://viamcp.", tool("deploy_app", folder=str(app), name="viamcp", postgres=True))
        self.assertIn("v1 db=0", tool("open_page", reason="for a test", name="viamcp"))
        self.assertIn("v1 db=1", tool("open_page", reason="for a test", name="viamcp", path="/visit"))
        self.assertIn("read-only", tool("read_database", reason="for a test", ok=False, name="viamcp", sql="DELETE FROM visits"))
        self.assertIn("DELETE 1", tool("change_database", reason="for a test", name="viamcp", sql="-- comment first\nDELETE FROM visits"))
        tool("change_settings", name="viamcp", set={"FLAVOR": "a b=c"})
        self.assertIn("flavor=a b=c", tool("open_page", reason="for a test", name="viamcp"))
        tool("restart_app", name="viamcp")
        self.assertIn("viamcp", tool("list_apps"))
        for name, arguments in {"deploy_app": {"folder": "relative"}, "app_logs": {"name": "viamcp", "reason": "for a test", "lines": "x"},
                                "stop_app": {}, "app_status": {"name": "--help"}, "nonsense": {}}.items():
            tool(name, ok=False, **arguments)
        self.assertIn("404", self.page("nonsense"))
        tool("delete_app", reason="for a test", ok=False, name="viamcp", confirm="no")
        tool("delete_app", reason="for a test", name="viamcp", confirm="viamcp")

    def test_z_restart_brings_apps_back(self):
        self.apps("deploy", self.node_app("stay", "v1"), "--name", "stay")
        self.stop_server()
        self.start_server()
        time.sleep(1)
        self.assertIn("v1", self.page("stay"))
        self.stop_server()
        self.start_server(APPS_TEST="")
        self.assertIn("Forbidden", self.apps("list", ok=False))  # commands from inside the container


if __name__ == "__main__":
    unittest.main()
