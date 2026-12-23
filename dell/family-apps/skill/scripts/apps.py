#!/usr/bin/env python3
"""Puts apps online through this person's apps container. Standard library only; see ../SKILL.md."""
import argparse
import base64
import fnmatch
import http.client
import json
import os
import re
import sys
import tarfile
import tempfile
import time
import urllib.parse
import uuid
from pathlib import Path

SERVER = os.environ.get("APPS_URL", "")
MARKER = ".deploy-app.json"
CAPABILITIES = Path(__file__).resolve().parents[1] / "capabilities.md"
SKIP_DIRS = {".git", "node_modules", ".venv", "venv", "__pycache__", ".claude", ".codex", ".t3", ".next"}
SKIP_FILES = [".env", ".env.*", "*.env", "*.pem", "*.key", "id_rsa*", "id_ed25519*", ".DS_Store", MARKER]
KEEP_FILES = {".env.example"}
MAX_BYTES = 500 * 1024 * 1024


def fail(message):
    sys.exit(f"Error: {message}")


def send(method, path, body=None, headers=None):
    if not SERVER:
        fail("APPS_URL is not set: this machine has no apps container")
    url = urllib.parse.urlsplit(SERVER)
    connection = http.client.HTTPConnection(url.hostname, url.port, timeout=1800)
    try:
        connection.request(method, path, body, headers or {})
        response = connection.getresponse()
    except OSError as error:
        fail(f"cannot reach the apps container: {error}")
    if response.status >= 400:
        try:
            fail(json.loads(response.read())["error"])
        except (ValueError, KeyError):
            fail(f"the apps container answered with {response.status}")
    return response


def get(path):
    return json.loads(send("GET", path).read())


def change(path, body=None, headers=None):
    """Prints progress as it arrives. The last line says whether it worked."""
    last = ""
    if not hasattr(body, "read"):
        body = json.dumps(body or {})
    for raw in send("POST", path, body, headers):
        if last.strip():
            print(last, end="", flush=True)
        last = raw.decode(errors="replace")
    try:
        result = json.loads(last)
    except ValueError:
        fail("the connection broke off. Check with: list")
    if result.get("approval"):
        print(f"""APPROVAL NEEDED. {result['error']}
1. Give the user this link in a message they can see. Never open it yourself.
2. Run this command, which ends when they have decided. In the background if that wakes you up, otherwise with a long timeout:
   python3 {Path(__file__).resolve()} wait {result['approval'].rsplit('/', 1)[1]}
3. If they approved, repeat exactly the same command.""", flush=True)
        sys.exit(3)
    if not result["ok"]:
        fail(result["error"])


def skipped(filename):
    return filename not in KEEP_FILES and any(fnmatch.fnmatch(filename, p) for p in SKIP_FILES)


def pack(folder, target):
    total = count = 0
    with tarfile.open(fileobj=target, mode="w:gz", compresslevel=6) as archive:
        for root, dirs, files in os.walk(folder):
            dirs[:] = sorted(d for d in dirs if d not in SKIP_DIRS and not Path(root, d).is_symlink())
            for filename in sorted(files):
                path = Path(root, filename)
                if skipped(filename):
                    continue
                if path.is_symlink() or not path.is_file():
                    print(f"Skipped {path.relative_to(folder)}: not a regular file")
                    continue
                total += path.stat().st_size
                count += 1
                if total > MAX_BYTES:
                    fail("the folder is larger than 500 MB: move build output and large files out of it")
                archive.add(path, str(path.relative_to(folder)), recursive=False)
    if not count:
        fail(f"{folder} has no files to upload")
    print(f"Uploading {count} files ({total / 1e6:.1f} MB)", flush=True)


def settings(pairs, file=None):
    lines = Path(file).read_text().splitlines() if file else []
    lines = [l.strip().removeprefix("export ") for l in lines if l.strip() and not l.strip().startswith("#")]
    values = {}
    for number, line in enumerate(lines + pairs, 1):
        key, separator, value = line.partition("=")
        if not separator or not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", key.strip()):
            fail(f"setting {number} does not look like KEY=VALUE")  # never print the line: it may be a secret
        value = value.strip()
        if len(value) > 1 and value[0] == value[-1] and value[0] in "\"'":
            value = value[1:-1]
        values[key.strip()] = value
    return values


def deploy(args):
    folder = Path(args.folder).resolve()
    if not folder.is_dir():
        fail(f"{folder} is not a folder")
    marker = folder / MARKER
    known = json.loads(marker.read_text()) if marker.exists() else {}
    name = args.name or known.get("name")
    if not name:
        fail("pass --name: it becomes the address")
    if known.get("name") == name and known.get("folder", str(folder)) != str(folder) and not args.update:
        fail(f"this folder is a copy of {known['folder']}, which is online as {name}. For a separate app, pass a new "
             "--name. If the folder was moved, or should replace that app, pass --update")
    # A new name from the same folder is a new app.
    app_id = known["id"] if known.get("name") == name else str(uuid.uuid4())
    options = {"id": app_id}
    for key in ("start", "health"):
        if getattr(args, key):
            options[key] = getattr(args, key)
    for key in ("postgres", "update"):
        if getattr(args, key):
            options[key] = True
    if args.spa is not None:
        options["spa"] = args.spa
    env = settings(args.env or [], args.env_file)
    if env:
        options["env"] = env
    with tempfile.TemporaryFile() as archive:
        pack(folder, archive)
        size = archive.tell()
        archive.seek(0)
        change(f"/apps/{name}/deploy", archive, {
            "Content-Length": str(size), "X-Options": base64.b64encode(json.dumps(options).encode()).decode()})
    marker.write_text(json.dumps({"name": name, "id": app_id, "folder": str(folder)}) + "\n")
    print(f"Online: {get(f'/apps/{name}')['url']}")


def fetch(args):
    """The page as the app sends it, without the sign-in."""
    change(f"/apps/{args.name}/fetch", {"path": args.path, "bytes": args.bytes, "all": args.all, "reason": args.reason})


def wait(args):
    """Until the user has decided. The server forgets unanswered requests after an hour."""
    while (status := get(f"/approvals/{args.id}")["status"]) == "pending":
        time.sleep(2)
    if status == "refused":
        fail("the user refused. Accept it: do not ask again or look for another way")
    if status != "approved":
        fail("nobody answered within an hour, or the request was used already. Ask the user before you request it again")
    print("Approved. Repeat exactly the same command now.")


def show_list(_):
    found = get("/apps")
    print(f"Apps are at https://NAME.{found['domain']}")
    for app in found["apps"]:
        print(f"{app['name']:<24} {app['state']:<20} {app['url']}")


def show_status(args):
    app = get(f"/apps/{args.name}")
    for key, value in app.items():
        if isinstance(value, list):
            value = "".join(f"\n  {item}" for item in value) or "none"
        print(f"{key}: {value}")


def sql(args):
    change(f"/apps/{args.name}/sql", {"sql": args.sql if args.sql != "-" else sys.stdin.read(), "write": args.write,
                                       "reason": args.reason})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(required=True, metavar="COMMAND")

    def command(name, action, text, app=True, approval=False):
        text += " [needs the user's approval]" if approval else ""
        sub = commands.add_parser(name, help=text, description=text)
        if approval:
            sub.add_argument("--reason", required=True, help="one short sentence for the user (max. 200 characters): why you need this")
        if app:
            sub.add_argument("name")
        sub.set_defaults(action=action)
        return sub

    sub = command("deploy", deploy, "put a folder online, or update the app that came from it", app=False)
    sub.add_argument("folder")
    sub.add_argument("--name", help="becomes the address; needed only the first time")
    sub.add_argument("--start", help="command that starts the server, for example: python server.py")
    sub.add_argument("--postgres", action="store_true", help="give the app its own PostgreSQL database (DATABASE_URL)")
    sub.add_argument("--spa", action=argparse.BooleanOptionalAction, help="static site: unknown paths load index.html")
    sub.add_argument("--health", help="path that must answer after starting (default /)")
    sub.add_argument("--env", action="append", metavar="KEY=VALUE")
    sub.add_argument("--env-file", metavar="FILE")
    sub.add_argument("--update", action="store_true", help="replace an app that came from another folder")

    command("list", show_list, "all apps", app=False)
    command("wait", wait, "wait until the user has approved or refused a request", app=False).add_argument("id")
    command("status", show_status, "state, link, versions, backups and names of settings")
    command("capabilities", lambda _: print(CAPABILITIES.read_text()), "what can run and how it connects", app=False)
    sub = command("logs", lambda a: change(f"/apps/{a.name}/logs", {"lines": a.lines, "reason": a.reason}), "output of the app", approval=True)
    sub.add_argument("--lines", type=int, default=100)
    sub = command("fetch", fetch, "load a page of the app without the sign-in", approval=True)
    sub.add_argument("path", nargs="?", default="/")
    sub.add_argument("--bytes", type=int, default=3000)
    sub.add_argument("--all", action="store_true", help="ask to read everything: all pages, the database and the logs")
    for name, text in {"start": "switch on", "restart": "stop and start again", "stop": "switch off; data is kept",
                       "rollback": "go back to the previous version; data is not changed",
                       "backup": "back up the data now"}.items():
        command(name, lambda a, n=name: (change(f"/apps/{a.name}/{'start' if n == 'restart' else n}"), print("Done")), text)
    sub = command("restore", lambda a: (change(f"/apps/{a.name}/restore", {"id": a.backup, "reason": a.reason}), print("Done")),
                  "replace the data with a backup listed by status", approval=True)
    sub.add_argument("backup")
    sub = command("env", lambda a: (change(f"/apps/{a.name}/env", {"set": settings(a.set or [], a.file), "unset": a.unset or []}),
                                    print("Done")), "change settings and restart")
    sub.add_argument("--set", action="append", metavar="KEY=VALUE")
    sub.add_argument("--file", metavar="FILE")
    sub.add_argument("--unset", action="append", metavar="KEY")
    sub = command("sql", sql, "run SQL on the app's live database; read-only without --write", approval=True)
    sub.add_argument("sql", help="the statement, or - to read it from standard input")
    sub.add_argument("--write", action="store_true", help="allow changes; takes a backup first")
    sub = command("delete", lambda a: (change(f"/apps/{a.name}/delete", {"confirm": a.confirm, "reason": a.reason}), print("Deleted")),
                  "remove the app", approval=True)
    sub.add_argument("--confirm", required=True, metavar="NAME", help="the name again")

    args = parser.parse_args()
    args.action(args)


if __name__ == "__main__":
    main()
