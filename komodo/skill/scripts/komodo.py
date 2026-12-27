#!/usr/bin/env python3
"""Zero-dependency CLI for operating homelab stacks via Komodo Core's HTTP API.

Reads KOMODO_ADDRESS, KOMODO_API_KEY, and KOMODO_API_SECRET from the environment.
Never prints credentials or raw secret values.
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import urllib.error
import urllib.request
from typing import Any


DEFAULT_ADDRESS = "https://komodo.medion.lr-projects.de"
DEFAULT_SYNC = "homelab-sync"
TIER0_NAMES = ("traefik", "pocket-id", "komodo", "wg-portal", "backup", "t3-code")


class KomodoError(RuntimeError):
    def __init__(self, status: int, message: str) -> None:
        super().__init__(message)
        self.status = status


def _config() -> tuple[str, str, str]:
    addr = (os.environ.get("KOMODO_ADDRESS") or DEFAULT_ADDRESS).rstrip("/")
    key = os.environ.get("KOMODO_API_KEY", "").strip()
    secret = os.environ.get("KOMODO_API_SECRET", "").strip()
    if not key or not secret:
        raise KomodoError(
            0,
            "KOMODO_API_KEY and KOMODO_API_SECRET are not configured in this container.",
        )
    return addr, key, secret


def api_call(group: str, endpoint: str, params: dict[str, Any] | None = None, timeout: int = 120) -> Any:
    addr, key, secret = _config()
    url = f"{addr}/{group}/{endpoint}"
    body = json.dumps(params or {}).encode("utf-8")
    req = urllib.request.Request(
        url,
        data=body,
        headers={
            "Content-Type": "application/json",
            "X-API-KEY": key,
            "X-API-SECRET": secret,
        },
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            raw = resp.read().decode("utf-8", errors="replace").strip()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as err:
        detail = ""
        try:
            detail = err.read().decode("utf-8", errors="replace").strip()
        except Exception:
            detail = err.reason
        if err.code in (401, 403) or "permission" in detail.lower() or "unauthorized" in detail.lower():
            raise KomodoError(err.code, f"Permission denied ({err.code}) calling {group}/{endpoint}: {detail}")
        raise KomodoError(err.code, f"Komodo HTTP {err.code} calling {group}/{endpoint}: {detail}")
    except urllib.error.URLError as err:
        raise KomodoError(0, f"Could not reach Komodo at {addr}: {err.reason}")


def _escalation_hint(stack: str, permission: str) -> str:
    addr = (os.environ.get("KOMODO_ADDRESS") or DEFAULT_ADDRESS).rstrip("/")
    group = (os.environ.get("KOMODO_USER_GROUP") or "ai-operator").strip()
    return (
        f"\nPermission denied for `{permission}` on stack `{stack}`.\n"
        f"Ask the user for temporary flexibility:\n"
        f"  1. Open {addr}\n"
        f"  2. Settings -> User Groups -> {group}\n"
        f"  3. Temporarily enable `{permission}` on `{stack}` and click Save\n"
        f"  4. Remember to remind the user to revoke `{permission}` after finishing."
    )


def _list_procedures_map() -> dict[str, dict[str, Any]]:
    try:
        procs = api_call("read", "ListProcedures", {})
        if isinstance(procs, list):
            return {p.get("name", ""): p for p in procs if isinstance(p, dict)}
    except KomodoError:
        pass
    return {}


def _tag_names_map() -> dict[str, str]:
    try:
        tags = api_call("read", "ListTags", {})
        if isinstance(tags, list):
            out: dict[str, str] = {}
            for t in tags:
                if not isinstance(t, dict):
                    continue
                tid = t.get("_id")
                if isinstance(tid, dict):
                    tid = tid.get("$oid")
                tid = tid or t.get("id")
                name = t.get("name")
                if tid and name:
                    out[str(tid)] = str(name)
            return out
    except KomodoError:
        pass
    return {}


def _resolve_tags(raw_tags: Any, tag_map: dict[str, str]) -> list[str]:
    if not isinstance(raw_tags, list):
        return []
    return [tag_map.get(str(t), str(t)) for t in raw_tags]


def cmd_list(_args: argparse.Namespace) -> int:
    stacks = api_call("read", "ListStacks", {})
    procs = _list_procedures_map()
    tag_map = _tag_names_map()

    print("=== Visible Stacks ===")
    if isinstance(stacks, list) and stacks:
        for s in sorted(stacks, key=lambda x: x.get("name", "")):
            name = s.get("name", "?")
            info = s.get("info", {}) if isinstance(s.get("info"), dict) else {}
            state = info.get("state") or s.get("state") or "unknown"
            tags = ",".join(_resolve_tags(s.get("tags", []), tag_map))
            tag_str = f" [{tags}]" if tags else ""
            print(f"- {name}: {state}{tag_str}")
    else:
        print("(none)")

    print("\n=== Executable Procedures ===")
    if procs:
        for name in sorted(procs):
            print(f"- {name}")
    else:
        print("(none)")
    return 0


def cmd_status(args: argparse.Namespace) -> int:
    stack = api_call("read", "GetStack", {"stack": args.stack})
    services = api_call("read", "ListStackServices", {"stack": args.stack})
    tag_map = _tag_names_map()
    info = stack.get("info", {}) if isinstance(stack, dict) else {}
    config = stack.get("config", {}) if isinstance(stack, dict) else {}
    out = {
        "name": stack.get("name", args.stack) if isinstance(stack, dict) else args.stack,
        "tags": _resolve_tags(stack.get("tags", []), tag_map) if isinstance(stack, dict) else [],
        "server_id": config.get("server_id"),
        "project_name": config.get("project_name"),
        "run_directory": config.get("run_directory"),
        "state": info.get("state"),
        "status": info.get("status"),
        "services": services,
    }
    print(json.dumps(out, indent=2, default=str))
    return 0


def cmd_logs(args: argparse.Namespace) -> int:
    try:
        res = api_call(
            "read",
            "GetStackLog",
            {
                "stack": args.stack,
                "services": args.service or [],
                "tail": args.tail,
            },
        )
    except KomodoError as err:
        if err.status in (401, 403) or "permission" in str(err).lower():
            print(_escalation_hint(args.stack, "Logs"), file=sys.stderr)
            return 2
        raise

    if isinstance(res, dict):
        stdout = res.get("stdout", "")
        stderr = res.get("stderr", "")
        if stdout:
            print(stdout, end="" if stdout.endswith("\n") else "\n")
        if stderr:
            print(stderr, file=sys.stderr, end="" if stderr.endswith("\n") else "\n")
        if not stdout and not stderr:
            print(json.dumps(res, indent=2, default=str))
    else:
        print(res)
    return 0


def cmd_procedures(_args: argparse.Namespace) -> int:
    procs = _list_procedures_map()
    for name in sorted(procs):
        print(name)
    return 0


def cmd_run_procedure(args: argparse.Namespace) -> int:
    res = api_call("execute", "RunProcedure", {"procedure": args.procedure}, timeout=300)
    print(json.dumps(res, indent=2, default=str))
    return 0


def cmd_sync(args: argparse.Namespace) -> int:
    sync_name = args.sync or os.environ.get("KOMODO_RESOURCE_SYNC") or DEFAULT_SYNC
    try:
        res = api_call("execute", "RunSync", {"sync": sync_name}, timeout=180)
        print(json.dumps(res, indent=2, default=str))
        return 0
    except KomodoError as err:
        if err.status in (401, 403) or "permission" in str(err).lower():
            addr = (os.environ.get("KOMODO_ADDRESS") or DEFAULT_ADDRESS).rstrip("/")
            print(
                f"\nPermission denied to run ResourceSync `{sync_name}`.\n"
                f"Ensure `homelab-sync` has been synced once manually after granting `Execute` on ResourceSync `{sync_name}` to `ai-operator` at {addr}.",
                file=sys.stderr,
            )
            return 2
        raise


def _smart_stack_action(stack: str, action: str, proc_prefix: str, execute_endpoint: str) -> int:
    procs = _list_procedures_map()
    proc_name = f"{proc_prefix}-{stack}"
    if proc_name in procs:
        res = api_call("execute", "RunProcedure", {"procedure": proc_name}, timeout=300)
        print(json.dumps({"via": f"procedure:{proc_name}", "result": res}, indent=2, default=str))
        return 0
    try:
        res = api_call("execute", execute_endpoint, {"stack": stack}, timeout=300)
        print(json.dumps({"via": f"direct:{execute_endpoint}", "result": res}, indent=2, default=str))
        return 0
    except KomodoError as err:
        if err.status in (401, 403) or "permission" in str(err).lower():
            print(_escalation_hint(stack, f"Execute ({action})"), file=sys.stderr)
            return 2
        raise


def cmd_deploy(args: argparse.Namespace) -> int:
    return _smart_stack_action(args.stack, "deploy", "deploy", "DeployStack")


def cmd_restart(args: argparse.Namespace) -> int:
    return _smart_stack_action(args.stack, "restart", "restart", "RestartStack")


def cmd_pull(args: argparse.Namespace) -> int:
    try:
        res = api_call("execute", "PullStack", {"stack": args.stack}, timeout=300)
        print(json.dumps(res, indent=2, default=str))
        return 0
    except KomodoError as err:
        if err.status in (401, 403) or "permission" in str(err).lower():
            print(_escalation_hint(args.stack, "Execute (pull)"), file=sys.stderr)
            return 2
        raise


def cmd_stop(args: argparse.Namespace) -> int:
    try:
        res = api_call("execute", "StopStack", {"stack": args.stack}, timeout=120)
        print(json.dumps(res, indent=2, default=str))
        return 0
    except KomodoError as err:
        if err.status in (401, 403) or "permission" in str(err).lower():
            print(_escalation_hint(args.stack, "Execute (stop)"), file=sys.stderr)
            return 2
        raise


def cmd_inspect(args: argparse.Namespace) -> int:
    try:
        res = api_call(
            "read",
            "InspectStackContainer",
            {
                "stack": args.stack,
                "service": args.service,
                "container": args.container or args.service,
            },
        )
    except KomodoError as err:
        if err.status in (401, 403) or "permission" in str(err).lower():
            print(_escalation_hint(args.stack, "Inspect"), file=sys.stderr)
            return 2
        raise

    # Redact Config.Env values defensively so inspect never dumps secrets into chat.
    if isinstance(res, dict) and isinstance(res.get("Config"), dict) and isinstance(res["Config"].get("Env"), list):
        res["Config"]["Env"] = [
            f"{entry.split('=', 1)[0]}=<REDACTED>" if "=" in entry else entry
            for entry in res["Config"]["Env"]
        ]
    print(json.dumps(res, indent=2, default=str))
    return 0


def cmd_check_rbac(_args: argparse.Namespace) -> int:
    stacks = api_call("read", "ListStacks", {})
    names = [s.get("name", "") for s in stacks] if isinstance(stacks, list) else []
    leaked = [n for n in names if any(t in n.lower() for t in TIER0_NAMES)]
    procs = sorted(_list_procedures_map().keys())
    report = {
        "visible_stacks_count": len(names),
        "visible_stacks": sorted(names),
        "visible_procedures_count": len(procs),
        "tier0_leaked": leaked,
        "ok": len(leaked) == 0,
    }
    print(json.dumps(report, indent=2))
    return 0 if report["ok"] else 1


def main() -> int:
    parser = argparse.ArgumentParser(description="Komodo homelab operations CLI")
    sub = parser.add_subparsers(dest="command", required=True)

    sub.add_parser("list", help="List visible stacks and procedures").set_defaults(func=cmd_list)

    p_status = sub.add_parser("status", help="Show stack status and services")
    p_status.add_argument("stack")
    p_status.set_defaults(func=cmd_status)

    p_logs = sub.add_parser("logs", help="Fetch stack container logs")
    p_logs.add_argument("stack")
    p_logs.add_argument("--tail", type=int, default=100)
    p_logs.add_argument("--service", action="append", default=[])
    p_logs.set_defaults(func=cmd_logs)

    sub.add_parser("procedures", help="List executable procedures").set_defaults(func=cmd_procedures)

    p_run = sub.add_parser("run", help="Run a curated procedure")
    p_run.add_argument("procedure")
    p_run.set_defaults(func=cmd_run_procedure)

    p_sync = sub.add_parser("sync", help="Run the Komodo Resource Sync from merged main (default: homelab-sync)")
    p_sync.add_argument("sync", nargs="?", default="")
    p_sync.set_defaults(func=cmd_sync)

    p_deploy = sub.add_parser("deploy", help="Deploy a stack (uses deploy-<stack> procedure when available)")
    p_deploy.add_argument("stack")
    p_deploy.set_defaults(func=cmd_deploy)

    p_restart = sub.add_parser("restart", help="Restart a stack (uses restart-<stack> procedure when available)")
    p_restart.add_argument("stack")
    p_restart.set_defaults(func=cmd_restart)

    p_pull = sub.add_parser("pull", help="Pull images for a dev stack")
    p_pull.add_argument("stack")
    p_pull.set_defaults(func=cmd_pull)

    p_stop = sub.add_parser("stop", help="Stop a dev stack")
    p_stop.add_argument("stack")
    p_stop.set_defaults(func=cmd_stop)

    p_inspect = sub.add_parser("inspect", help="Inspect a container on a dev stack (env values redacted)")
    p_inspect.add_argument("stack")
    p_inspect.add_argument("service")
    p_inspect.add_argument("--container", default="")
    p_inspect.set_defaults(func=cmd_inspect)

    sub.add_parser("check-rbac", help="Verify Tier-0 stacks are hidden and print visible scope").set_defaults(
        func=cmd_check_rbac
    )

    args = parser.parse_args()
    try:
        return args.func(args)
    except KomodoError as err:
        print(str(err), file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
