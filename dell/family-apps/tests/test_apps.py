"""Runs server.mjs and the skill's command against a throwaway PostgreSQL and Caddy; no Docker needed.

As a normal user: python3 -m unittest discover -s dell/family-apps/tests -v
Needs node, npm, caddy, and PostgreSQL's server programs. Not covered here: separate system users per app, which need root.
"""
import glob
import json
import os
import secrets
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.error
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
    `proto=${q.headers['x-forwarded-proto']} flavor=${process.env.FLAVOR} admin=${process.env.POSTGRES_PASSWORD}`);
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

    def apps(self, *args, ok=True):
        result = subprocess.run([sys.executable, CLI, *map(str, args)], env=self.env, capture_output=True, text=True)
        output = result.stdout + result.stderr
        self.assertEqual(result.returncode == 0, ok, output)
        return output

    def page(self, name, path="/"):
        request = urllib.request.Request(f"http://127.0.0.1:{self.web}{path}",
                                         headers={"Host": f"{name}.{DOMAIN}", "X-Forwarded-Proto": "https"})
        try:
            return urllib.request.urlopen(request, timeout=10).read().decode()
        except urllib.error.HTTPError as error:
            return f"{error.code} {error.read().decode()}"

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
        self.assertEqual(self.page("shop"), "v1 db=1 file=1 proto=https flavor=red admin=undefined")
        for broken, message in {
            "process.exit(3)": "stopped by itself",
            "require('http').createServer((q, r) => { r.statusCode = 500; r.end() }).listen(process.env.PORT); return": "error 500",
            "setInterval(() => {}, 1000); return": "must listen on the port",
            "this is not javascript": "SyntaxError",
        }.items():
            self.node_app("shop", "v2", broken)
            output = self.apps("deploy", app, ok=False)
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

    def test_failed_first_deploy_leaves_nothing(self):
        app = self.node_app("oops", "v1", "process.exit(1)")
        self.assertIn("not created", self.apps("deploy", app, "--name", "oops", "--postgres", ok=False))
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
        self.apps("sql", "notes", "DELETE FROM visits; CREATE TABLE extra ()", "--write")
        self.page("notes", "/visit"), self.page("notes", "/visit")
        self.assertIn("db=2 file=3", self.page("notes"))
        saved = next(line.strip() for line in self.apps("status", "notes").splitlines() if "before-sql" in line)
        self.assertIn("before-restore", self.apps("restore", "notes", saved))
        self.assertIn("db=1 file=1", self.page("notes"))
        self.assertIn("does not exist", self.apps("sql", "notes", "SELECT * FROM extra", ok=False))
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
            self.assertEqual(result["isError"], not ok, result)
            return result["content"][0]["text"]

        self.assertIn("list_apps", ask("initialize", protocolVersion="2025-06-18")["instructions"])
        tools = {t["name"]: t for t in ask("tools/list")["tools"]}
        self.assertTrue(tools["delete_app"]["annotations"]["destructiveHint"])
        self.assertIn("DATABASE_URL", tool("capabilities"))
        app = self.node_app("viamcp", "v1")
        self.assertIn("https://viamcp.", tool("deploy_app", folder=str(app), name="viamcp", postgres=True))
        self.assertIn("v1 db=0", tool("open_page", name="viamcp"))
        self.assertIn("v1 db=1", tool("open_page", name="viamcp", path="/visit"))
        self.assertIn("read-only", tool("read_database", ok=False, name="viamcp", sql="DELETE FROM visits"))
        self.assertIn("DELETE 1", tool("change_database", name="viamcp", sql="-- comment first\nDELETE FROM visits"))
        tool("change_settings", name="viamcp", set={"FLAVOR": "a b=c"})
        self.assertIn("flavor=a b=c", tool("open_page", name="viamcp"))
        tool("restart_app", name="viamcp")
        self.assertIn("viamcp", tool("list_apps"))
        for name, arguments in {"deploy_app": {"folder": "relative"}, "app_logs": {"name": "viamcp", "lines": "x"},
                                "stop_app": {}, "app_status": {"name": "--help"}, "nonsense": {}}.items():
            tool(name, ok=False, **arguments)
        self.assertIn("404", self.page("nonsense"))
        tool("delete_app", ok=False, name="viamcp", confirm="no")
        tool("delete_app", name="viamcp", confirm="viamcp")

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
