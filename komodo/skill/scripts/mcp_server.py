#!/usr/bin/env python3
"""Minimal stdio MCP server around komodo.py for agents in T3 Code. Standard library only."""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path
from typing import Any

CLI = Path(__file__).with_name("komodo.py")

INSTRUCTIONS = """Operates homelab Docker Compose stacks on Medion and ThinkPad via Komodo (ai-operator RBAC).
Read the `komodo-ops` skill before deploying. Key rules:
- Tiers: `locked` (Tier-0, invisible), `prod` (Read + deploy-* only), `guarded` (Read + Logs + deploy-*/restart-*), `dev` (Write + Logs + Inspect + Terminal).
- For `prod` and `guarded` config changes, open a GitHub PR to `main` first; deploy only after the user merges.
- When a tool returns permission denied on a `prod` or `guarded` stack, NEVER bypass it. Present the temporary flexibility request to the user with the exact stack, permission, one-sentence reason, and Komodo UI steps (`Settings -> User Groups -> ai-operator`), and remind them to revoke it once finished.
- Never print or commit secret values."""

READ = {"readOnlyHint": True}
CHANGE = {"destructiveHint": False}
DESTROY = {"destructiveHint": True}

TOOLS: dict[str, tuple[str, dict[str, Any], list[str], dict[str, Any], Any]] = {
    "komodo_list": (
        "List all homelab stacks and curated procedures visible to ai-operator.",
        {},
        [],
        READ,
        lambda _a: ["list"],
    ),
    "komodo_status": (
        "Show status, server, and services of a Komodo stack.",
        {"stack": {"type": "string", "description": "Stack name, e.g. thinkpad-glance"}},
        ["stack"],
        READ,
        lambda a: ["status", a["stack"]],
    ),
    "komodo_logs": (
        "Fetch recent logs of a Komodo stack (allowed on guarded/dev; requires temporary Logs toggle on prod).",
        {
            "stack": {"type": "string", "description": "Stack name"},
            "tail": {"type": "integer", "description": "Number of log lines (default 100)"},
            "service": {"type": "string", "description": "Optional single compose service name"},
        },
        ["stack"],
        READ,
        lambda a: [
            "logs",
            a["stack"],
            f"--tail={int(a.get('tail', 100))}",
            *(["--service", a["service"]] if a.get("service") else []),
        ],
    ),
    "komodo_deploy": (
        "Deploy a stack from main (uses curated deploy-<stack> procedure on prod/guarded; direct DeployStack on dev).",
        {"stack": {"type": "string", "description": "Stack name"}},
        ["stack"],
        CHANGE,
        lambda a: ["deploy", a["stack"]],
    ),
    "komodo_restart": (
        "Restart a stack (uses curated restart-<stack> procedure on guarded; direct RestartStack on dev).",
        {"stack": {"type": "string", "description": "Stack name"}},
        ["stack"],
        CHANGE,
        lambda a: ["restart", a["stack"]],
    ),
    "komodo_run_procedure": (
        "Run a specific curated Komodo procedure by name.",
        {"procedure": {"type": "string", "description": "Procedure name, e.g. deploy-thinkpad-glance"}},
        ["procedure"],
        CHANGE,
        lambda a: ["run", a["procedure"]],
    ),
    "komodo_sync": (
        "Run the Komodo Resource Sync (`homelab-sync`) to pull latest komodo/resources.toml from merged main. Do not run while a temporary UI permission override is active.",
        {"sync": {"type": "string", "description": "Optional Resource Sync name (default: homelab-sync)"}},
        [],
        CHANGE,
        lambda a: ["sync", *([a["sync"]] if a.get("sync") else [])],
    ),
    "komodo_pull": (
        "Pull latest images for a dev stack.",
        {"stack": {"type": "string", "description": "Stack name"}},
        ["stack"],
        CHANGE,
        lambda a: ["pull", a["stack"]],
    ),
    "komodo_stop": (
        "Stop a dev stack. Only run when the user explicitly asks.",
        {"stack": {"type": "string", "description": "Stack name"}},
        ["stack"],
        DESTROY,
        lambda a: ["stop", a["stack"]],
    ),
    "komodo_inspect": (
        "Inspect a container on a dev stack (environment values are redacted).",
        {
            "stack": {"type": "string", "description": "Stack name"},
            "service": {"type": "string", "description": "Compose service name"},
            "container": {"type": "string", "description": "Optional container name/id"},
        },
        ["stack", "service"],
        READ,
        lambda a: [
            "inspect",
            a["stack"],
            a["service"],
            *(["--container", a["container"]] if a.get("container") else []),
        ],
    ),
    "komodo_check_rbac": (
        "Non-destructive check confirming Tier-0 stacks are hidden and listing visible stacks/procedures.",
        {},
        [],
        READ,
        lambda _a: ["check-rbac"],
    ),
}


def send(msg: dict[str, Any]) -> None:
    sys.stdout.write(json.dumps(msg) + "\n")
    sys.stdout.flush()


def handle(req: dict[str, Any]) -> None:
    method = req.get("method")
    req_id = req.get("id")
    params = req.get("params") or {}

    if method == "initialize":
        send(
            {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "protocolVersion": "2024-11-05",
                    "capabilities": {"tools": {}},
                    "serverInfo": {"name": "komodo-ops", "version": "1.0.0"},
                    "instructions": INSTRUCTIONS,
                },
            }
        )
        return

    if method == "notifications/initialized":
        return

    if method == "tools/list":
        tools = [
            {
                "name": name,
                "description": desc,
                "inputSchema": {"type": "object", "properties": props, "required": required},
                "annotations": hints,
            }
            for name, (desc, props, required, hints, _fn) in TOOLS.items()
        ]
        send({"jsonrpc": "2.0", "id": req_id, "result": {"tools": tools}})
        return

    if method == "tools/call":
        name = params.get("name", "")
        args = params.get("arguments") or {}
        if name not in TOOLS:
            send(
                {
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {"content": [{"type": "text", "text": f"Unknown tool: {name}"}], "isError": True},
                }
            )
            return
        cli_args = TOOLS[name][4](args)
        proc = subprocess.run(
            [sys.executable, str(CLI), *cli_args],
            capture_output=True,
            text=True,
            timeout=300,
        )
        text = (proc.stdout or "") + (("\n" + proc.stderr) if proc.stderr else "")
        send(
            {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "content": [{"type": "text", "text": text.strip() or "(no output)"}],
                    "isError": proc.returncode != 0,
                },
            }
        )
        return

    if req_id is not None:
        send(
            {
                "jsonrpc": "2.0",
                "id": req_id,
                "error": {"code": -32601, "message": f"Method not found: {method}"},
            }
        )


def main() -> None:
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            req = json.loads(line)
        except json.JSONDecodeError:
            continue
        handle(req)


if __name__ == "__main__":
    main()
