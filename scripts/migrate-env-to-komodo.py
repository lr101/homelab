#!/usr/bin/env python3
"""Push a host `.env` file into Komodo secret Variables without printing values.

Run this script yourself on Medion or ThinkPad (never ask an AI agent to run it
with real secrets). It reads `<stack>/.env`, creates or updates each key as a
Komodo Variable (`is_secret = true`) prefixed with `<PREFIX>_`, and prints ONLY
the safe `environment = \"\"\"...\"\"\"` block with `[[PLACEHOLDER]]` references for
`komodo/resources.toml`.

Example:
    python3 scripts/migrate-env-to-komodo.py \
        --url https://komodo.medion.lr-projects.de \
        --env-file thinkpad/tempserver/.env \
        --prefix THINKPAD_TEMPSERVER \
        --dry-run
"""

from __future__ import annotations

import argparse
import getpass
import json
import os
import re
import sys
import urllib.error
import urllib.request
from pathlib import Path


KEY_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")


def parse_env_file(path: Path) -> list[tuple[str, str]]:
    entries: list[tuple[str, str]] = []
    for raw_line in path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("export "):
            line = line[len("export ") :].strip()
        if "=" not in line:
            continue
        key, val = line.split("=", 1)
        key = key.strip()
        val = val.strip()
        if not KEY_RE.match(key):
            print(f"Skipping invalid key name: {key!r}", file=sys.stderr)
            continue
        if len(val) >= 2 and val[0] == val[-1] and val[0] in ("'", '"'):
            val = val[1:-1]
        entries.append((key, val))
    return entries


def komodo_write(url: str, endpoint: str, api_key: str, api_secret: str, payload: dict) -> tuple[int, str]:
    req = urllib.request.Request(
        f"{url.rstrip('/')}/write/{endpoint}",
        data=json.dumps(payload).encode("utf-8"),
        headers={
            "Content-Type": "application/json",
            "X-API-KEY": api_key,
            "X-API-SECRET": api_secret,
        },
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=20) as resp:
            return resp.status, ""
    except urllib.error.HTTPError as err:
        # Never print raw response bodies in case Komodo echoes values.
        return err.code, err.reason


def upsert_secret(url: str, api_key: str, api_secret: str, name: str, value: str, description: str) -> str:
    status, reason = komodo_write(
        url,
        "CreateVariable",
        api_key,
        api_secret,
        {
            "name": name,
            "value": value,
            "description": description,
            "is_secret": True,
        },
    )
    if 200 <= status < 300:
        return "created"

    # If the variable already exists, update its value and ensure is_secret = true.
    status_val, reason_val = komodo_write(
        url,
        "UpdateVariableValue",
        api_key,
        api_secret,
        {"name": name, "value": value},
    )
    if not (200 <= status_val < 300):
        raise RuntimeError(
            f"Failed to create ({status} {reason}) or update ({status_val} {reason_val}) variable {name}"
        )
    komodo_write(
        url,
        "UpdateVariableIsSecret",
        api_key,
        api_secret,
        {"name": name, "is_secret": True},
    )
    return "updated"


def main() -> int:
    parser = argparse.ArgumentParser(description="Migrate a .env file into Komodo secret Variables.")
    parser.add_argument("--url", default="https://komodo.medion.lr-projects.de", help="Komodo Core base URL")
    parser.add_argument("--env-file", required=True, type=Path, help="Path to the .env file to migrate")
    parser.add_argument("--prefix", required=True, help="Prefix for Komodo variable names (e.g. THINKPAD_TEMPSERVER)")
    parser.add_argument("--dry-run", action="store_true", help="List variable names and TOML snippet without calling Komodo")
    args = parser.parse_args()

    if not args.env_file.is_file():
        print(f"Error: {args.env_file} does not exist.", file=sys.stderr)
        return 1

    prefix = args.prefix.strip().rstrip("_").upper()
    entries = parse_env_file(args.env_file)
    if not entries:
        print("No KEY=VALUE entries found.", file=sys.stderr)
        return 1

    api_key = ""
    api_secret = ""
    if not args.dry_run:
        api_key = os.environ.get("KOMODO_API_KEY") or input("Komodo Admin X-API-KEY: ").strip()
        api_secret = os.environ.get("KOMODO_API_SECRET") or getpass.getpass("Komodo Admin X-API-SECRET: ").strip()
        if not api_key or not api_secret:
            print("Error: both API key and API secret are required.", file=sys.stderr)
            return 1

    keys: list[str] = []
    for key, val in entries:
        var_name = f"{prefix}_{key}"
        keys.append(key)
        if args.dry_run:
            print(f"[dry-run] would upsert secret variable: {var_name}")
        else:
            action = upsert_secret(
                args.url,
                api_key,
                api_secret,
                var_name,
                val,
                description=f"Migrated from {args.env_file}",
            )
            print(f"[{action}] {var_name}")

    print("\n--- Safe snippet for komodo/stacks.toml (no secret values) ---")
    print(f"env_prefix = {json.dumps(prefix)}")
    print(f"env_vars = {json.dumps(keys)}")
    print("# Then run: python3 scripts/generate_komodo.py (or push and let GitHub Actions regenerate resources.toml)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
