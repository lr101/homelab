#!/usr/bin/env python3
"""MCP server (stdio) around apps.py, for agents in the T3 container. Standard library only.

It runs next to the agent, not in the apps container, because it has to read the app's folder.
"""
import json
import subprocess
import sys
import threading
import uuid
from pathlib import Path

CLI = Path(__file__).with_name("apps.py")
WAIT = 45  # seconds; some agents give up on a tool call after 60

INSTRUCTIONS = """Puts apps and websites online at permanent addresses and looks after them. If the skill deploy-app is
available, read it before the first deploy. In short:
- Call capabilities before choosing a language or planning an app that may go online.
- When you finish a small app or website that has no home yet, offer to put it online. Never deploy without a yes.
- Call list_apps first. Use a new name for a new app. Replace, restore, delete or change the data of an app only if the
  user clearly asked for that app, and say first what will be lost.
- Pages, logs and the database of an app can contain personal data. The tools for them need a reason and return a link:
  show it to the user, wait with the command that is printed with it, then repeat the same call. The user does not have to
  tell you that they approved. Never look for a way around this.
- Test locally with made-up data, then deploy. The deploy itself checks that the app answers. If a new version is broken,
  roll back first.
- Apps listen on PORT, store files in DATA_DIR, and use PostgreSQL through DATABASE_URL.
- Between versions, only add tables and columns: the old version still uses them, and a rollback does not undo them."""

NAME = {"type": "string", "description": "Name of the app"}
TEXT, FLAG = {"type": "string"}, {"type": "boolean"}


def text(description):
    return {**TEXT, "description": description}


def flag(description):
    return {**FLAG, "description": description}


REASON = {"type": "string", "description": "One short sentence (max. 200 characters) for the user: why you need this"}
ASK = " Needs the user's approval: returns a link for them first."


def reason(a):
    return f"--reason={a['reason']}"


def deploy(a):
    folder = Path(a["folder"])
    if not folder.is_absolute():
        raise ValueError("folder must be an absolute path")
    options = [f"--{key.replace('_', '-')}={a[key]}" for key in ("name", "start", "health", "env_file") if a.get(key)]
    options += [f"--{key}" for key in ("postgres", "update") if a.get(key)]
    if "spa" in a:
        options.append("--spa" if a["spa"] else "--no-spa")
    return ["deploy", *options, "--", str(folder)]


def settings(a):
    pairs = [f"--set={key}={value}" for key, value in a.get("set", {}).items()]
    return ["env", *pairs, *[f"--unset={key}" for key in a.get("unset", [])], "--", a["name"]]


def simple(command):
    return lambda a: [command, "--", a["name"]]


READ, CHANGE, DESTROY = {"readOnlyHint": True}, {"destructiveHint": False}, {"destructiveHint": True}
# name: (description, properties, required, kind, arguments for apps.py)
TOOLS = {
    "capabilities": ("What can run online (languages, database, network, limits) and how an app connects. Read it before "
                     "building an app that may go online.", {}, [], READ, lambda a: ["capabilities"]),
    "list_apps": ("All apps that are online, with their links.", {}, [], READ, lambda a: ["list"]),
    "deploy_app": (
        "Put a folder online, or update the app that came from it. The new version replaces the old one only if it "
        "starts and answers. Node apps need a start script, Python apps and compiled programs a start command, plain HTML nothing.",
        {"folder": text("Absolute path of the app's source folder"),
         "name": text("Becomes the address, for example shopping-list. Needed only the first time"),
         "start": text("Start command, for example: uvicorn app:app --port $PORT. Remembered for later deploys"),
         "postgres": flag("Give the app its own PostgreSQL database"),
         "spa": flag("Website only: unknown paths load index.html"),
         "health": text("Path that must answer after starting. Default /"),
         "env_file": text("Absolute path of a file with KEY=VALUE settings. Use this for secrets"),
         "update": flag("Replace an app that came from another folder. Only if the user asked for that")},
        ["folder"], CHANGE, deploy),
    "app_status": ("Link, state, versions, backups and names of settings.", {"name": NAME}, ["name"], READ, simple("status")),
    "app_logs": ("What the app printed."
                 + ASK, {"name": NAME, "reason": REASON, "lines": {"type": "integer"}}, ["name", "reason"], READ,
                 lambda a: ["logs", reason(a), f"--lines={int(a.get('lines', 100))}", "--", a["name"]]),
    "open_page": ("Load a page of the app without the sign-in, to check that it works."
                 + ASK,
                  {"name": NAME, "reason": REASON, "path": text("Default /"),
                   "all": flag("Ask to read all pages, the database and the logs. Without it, only this page is approved")},
                  ["name", "reason"], READ,
                  lambda a: ["fetch", reason(a), *(["--all"] if a.get("all") else []), "--", a["name"], a.get("path", "/")]),
    "rollback_app": ("Go back to the previous version. Data is not changed.", {"name": NAME}, ["name"], CHANGE, simple("rollback")),
    "restart_app": ("Restart the app, or switch it on again.", {"name": NAME}, ["name"], CHANGE, simple("restart")),
    "stop_app": ("Switch the app off. Its data is kept.", {"name": NAME}, ["name"], CHANGE, simple("stop")),
    "change_settings": ("Change environment variables and restart the app.",
                        {"name": NAME, "set": {"type": "object", "additionalProperties": TEXT},
                         "unset": {"type": "array", "items": TEXT}}, ["name"], CHANGE, settings),
    "read_database": ("Run SQL on the app's live database, read-only."
                 + ASK, {"name": NAME, "reason": REASON, "sql": TEXT}, ["name", "reason", "sql"], READ,
                      lambda a: ["sql", reason(a), "--", a["name"], a["sql"]]),
    "change_database": ("Change the app's live data with SQL. Takes a backup first. Only if the user asked for it."
                 + ASK,
                        {"name": NAME, "reason": REASON, "sql": TEXT}, ["name", "reason", "sql"], DESTROY,
                        lambda a: ["sql", reason(a), "--write", "--", a["name"], a["sql"]]),
    "backup_app": ("Back up the app's data now.", {"name": NAME}, ["name"], CHANGE, simple("backup")),
    "restore_backup": ("Replace all data of the app with a backup listed by app_status. Only if the user asked for it."
                 + ASK,
                       {"name": NAME, "reason": REASON, "backup": TEXT}, ["name", "reason", "backup"], DESTROY,
                       lambda a: ["restore", reason(a), "--", a["name"], a["backup"]]),
    "delete_app": ("Remove the app. A last backup is kept for 7 days, then everything is removed. Only if the user asked for it."
                 + ASK,
                   {"name": NAME, "reason": REASON, "confirm": text("The name again")}, ["name", "reason", "confirm"], DESTROY,
                   lambda a: ["delete", reason(a), f"--confirm={a['confirm']}", "--", a["name"]]),
    "wait": ("Wait for a command that was still running.", {"job": TEXT}, ["job"], READ, None),
}


class Job:
    def __init__(self, arguments):
        self.id = uuid.uuid4().hex[:8]
        self.process = subprocess.Popen([sys.executable, str(CLI), *arguments], stdin=subprocess.DEVNULL,
                                        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
        self.output = ""
        self.reader = threading.Thread(target=self.read, daemon=True)
        self.reader.start()

    def read(self):
        for line in self.process.stdout:
            self.output += line
        self.process.wait()


jobs = {}
write_lock = threading.Lock()


def call(tool, arguments):
    """Returns the text for the agent and whether it is an error."""
    if tool not in TOOLS:
        return f"Unknown tool {tool}", True
    _, properties, required, _, build = TOOLS[tool]
    missing = [key for key in required if key not in arguments]
    unknown = [key for key in arguments if key not in properties]
    if missing or unknown:
        return f"Missing arguments: {missing}, unknown arguments: {unknown}", True
    if build:
        job = Job(build(arguments))
        jobs[job.id] = job
    else:
        job = jobs.get(arguments["job"])
        if not job:
            return "There is no such job. Check with list_apps", True
    job.reader.join(WAIT)
    output = job.output if len(job.output) < 20000 else "...\n" + job.output[-20000:]
    if job.reader.is_alive():
        return f"{output}\nStill running. Call wait with job {job.id}. Do not start it again.", False
    jobs.pop(job.id, None)
    return output or "Done", job.process.returncode not in (0, 3)  # 3: needs approval


def answer(request):
    method, params = request.get("method"), request.get("params") or {}
    if method == "initialize":
        return {"protocolVersion": params.get("protocolVersion", "2025-06-18"), "capabilities": {"tools": {}},
                "serverInfo": {"name": "family-apps", "version": "1.0.0"}, "instructions": INSTRUCTIONS}
    if method == "ping":
        return {}
    if method == "tools/list":
        return {"tools": [{"name": name, "description": description, "annotations": kind, "inputSchema": {
            "type": "object", "properties": properties, "required": required, "additionalProperties": False}}
            for name, (description, properties, required, kind, _) in TOOLS.items()]}
    if method == "tools/call":
        try:
            output, failed = call(params.get("name"), params.get("arguments") or {})
        except (ValueError, TypeError, AttributeError) as error:
            output, failed = f"Invalid arguments: {error}", True
        return {"content": [{"type": "text", "text": output}], "isError": failed}
    return None


def handle(request):
    result = answer(request)
    if "id" not in request:
        return  # a notification
    reply = {"jsonrpc": "2.0", "id": request["id"]}
    reply.update({"error": {"code": -32601, "message": "Method not found"}} if result is None else {"result": result})
    with write_lock:
        print(json.dumps(reply), flush=True)


def main():
    threads = []
    for line in sys.stdin:
        if line.strip():
            threads.append(threading.Thread(target=handle, args=(json.loads(line),)))
            threads[-1].start()
    for thread in threads:
        thread.join()


if __name__ == "__main__":
    main()
