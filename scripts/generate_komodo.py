#!/usr/bin/env python3
"""Generate `komodo/resources.toml` from `komodo/stacks.toml`.

Standard library only (Python 3.11+ `tomllib`).

Usage:
    python3 scripts/generate_komodo.py          # write komodo/resources.toml
    python3 scripts/generate_komodo.py --check  # fail if resources.toml is out of date
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import tomllib
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent
STACKS_PATH = REPO_ROOT / "komodo" / "stacks.toml"
OUTPUT_PATH = REPO_ROOT / "komodo" / "resources.toml"

PROCEDURE_EXECUTIONS: dict[str, tuple[str, str]] = {
    "deploy": ("Deploy", "DeployStack"),
    "restart": ("Restart", "RestartStack"),
    "pull": ("Pull", "PullStack"),
    "stop": ("Stop", "StopStack"),
}

VALID_LEVELS = {"None", "Read", "Execute", "Write"}
VALID_SPECIFIC = {"Logs", "Inspect", "Terminal", "Attach", "Processes"}
VALID_TARGET_TYPES = {"Stack", "Procedure", "ResourceSync", "Server", "Deployment", "Build", "Repo", "Action"}


def toml_str(value: str) -> str:
    return json.dumps(value)


def toml_str_list(values: list[str]) -> str:
    return "[" + ", ".join(toml_str(v) for v in values) + "]"


def detect_file_paths(rel_dir: str, explicit: list[str] | None) -> list[str]:
    dir_path = REPO_ROOT / rel_dir
    if not dir_path.is_dir():
        raise ValueError(f"Stack directory does not exist in repo: {rel_dir}")
    if explicit:
        for fp in explicit:
            if not (dir_path / fp).is_file():
                raise ValueError(f"Compose file not found: {rel_dir}/{fp}")
        return explicit
    for candidate in ("docker-compose.yml", "docker-compose.yaml", "compose.yml", "compose.yaml"):
        if (dir_path / candidate).is_file():
            return [candidate]
    raise ValueError(f"No docker-compose.yml/.yaml found in {rel_dir}")


def detect_project_name(rel_dir: str, file_paths: list[str], explicit: str | None) -> str:
    if explicit:
        return explicit
    # Match Docker Compose default: top-level `name:` in the compose file, else folder basename.
    for fp in file_paths:
        text = (REPO_ROOT / rel_dir / fp).read_text(encoding="utf-8")
        match = re.search(r"(?m)^name:\s*['\"]?([A-Za-z0-9][A-Za-z0-9_-]*)['\"]?\s*$", text)
        if match:
            return match.group(1)
    return Path(rel_dir).name.lower()


def render(config: dict[str, Any]) -> str:
    meta = config.get("meta", {})
    repo_root = meta.get("repo_root", "/srv/homelab").rstrip("/")
    git_branch = meta.get("git_branch", "main")
    ai_group = meta.get("ai_user_group", "ai-operator")
    ai_users = meta.get("ai_users", ["ai-operator"])
    resource_sync = (meta.get("resource_sync") or "").strip()

    tiers: dict[str, dict[str, Any]] = config.get("tiers", {})
    if not tiers:
        raise ValueError("komodo/stacks.toml must define at least one [tiers.<name>] section")

    for tier_name, tier_cfg in tiers.items():
        level = tier_cfg.get("stack_level")
        if level not in VALID_LEVELS:
            raise ValueError(f"Invalid stack_level {level!r} in tier {tier_name!r}")
        for sp in tier_cfg.get("stack_specific", []):
            if sp not in VALID_SPECIFIC:
                raise ValueError(f"Invalid stack_specific {sp!r} in tier {tier_name!r}")
        for proc in tier_cfg.get("procedures", []):
            if proc not in PROCEDURE_EXECUTIONS:
                raise ValueError(f"Unsupported procedure {proc!r} in tier {tier_name!r}")
        if "auto_pull" in tier_cfg and not isinstance(tier_cfg["auto_pull"], bool):
            raise ValueError(f"Invalid auto_pull {tier_cfg['auto_pull']!r} in tier {tier_name!r}; expected bool")

    stacks: list[dict[str, Any]] = config.get("stack", [])
    seen_names: set[str] = set()
    pre_deploy_cmd = f'runuser -u "$(stat -Lc %U {repo_root})" -- git -C {repo_root} pull --ff-only origin {git_branch}'

    lines: list[str] = [
        "# AUTO-GENERATED FILE — DO NOT EDIT DIRECTLY.",
        "# Edit `komodo/stacks.toml` and run `python3 scripts/generate_komodo.py`",
        "# (or let `.github/workflows/generate-komodo.yml` regenerate it on push).",
        "#",
        "# Komodo Resource Sync settings:",
        "#   Repo: lr101/homelab  Branch: main  Path: komodo/resources.toml",
        "#   include_resources = true, include_user_groups = true, include_variables = false",
        "",
        "# ==============================================================================",
        "# STACKS",
        "# ==============================================================================",
        "",
    ]

    procedures: list[tuple[str, str, str, str, list[str]]] = []
    stack_perms: list[tuple[str, str, str, list[str]]] = []
    proc_perms: list[tuple[str, str]] = []

    for s in stacks:
        name = s["name"]
        if name in seen_names:
            raise ValueError(f"Duplicate stack name: {name}")
        seen_names.add(name)

        server = s["server"]
        rel_dir = s["dir"].strip("/")
        tier_name = s["tier"]
        if tier_name not in tiers:
            raise ValueError(f"Stack {name!r} references unknown tier {tier_name!r}")
        tier = tiers[tier_name]

        file_paths = detect_file_paths(rel_dir, s.get("file_paths"))
        project_name = detect_project_name(rel_dir, file_paths, s.get("project_name"))
        tags = list(dict.fromkeys([server, tier_name, *s.get("extra_tags", [])]))

        # Per-stack permission overrides (optional) on top of the tier defaults
        stack_level = s.get("stack_level", tier["stack_level"])
        if stack_level not in VALID_LEVELS:
            raise ValueError(f"Invalid stack_level {stack_level!r} on stack {name!r}")

        extra_specific = s.get("extra_specific", [])
        for sp in extra_specific:
            if sp not in VALID_SPECIFIC:
                raise ValueError(f"Invalid extra_specific {sp!r} on stack {name!r}")
        stack_specific = list(dict.fromkeys([*tier.get("stack_specific", []), *extra_specific]))

        extra_procedures = s.get("extra_procedures", [])
        for proc in extra_procedures:
            if proc not in PROCEDURE_EXECUTIONS:
                raise ValueError(f"Unsupported extra_procedures {proc!r} on stack {name!r}")
        stack_procedures = list(dict.fromkeys([*tier.get("procedures", []), *extra_procedures]))

        auto_pull = s.get("auto_pull", tier.get("auto_pull", True))
        if not isinstance(auto_pull, bool):
            raise ValueError(f"Invalid auto_pull {auto_pull!r} on stack {name!r}; expected bool")

        lines.extend(
            [
                "[[stack]]",
                f"name = {toml_str(name)}",
                f"tags = {toml_str_list(tags)}",
                "[stack.config]",
                f"server = {toml_str(server)}",
                f"project_name = {toml_str(project_name)}",
                f"auto_pull = {'true' if auto_pull else 'false'}",
                "files_on_host = true",
                f"run_directory = {toml_str(f'{repo_root}/{rel_dir}')}",
                f"file_paths = {toml_str_list(file_paths)}",
            ]
        )

        env_vars: list[str] = s.get("env_vars", [])
        if env_vars:
            env_file_path = s.get("env_file_path", ".env")
            env_prefix = (s.get("env_prefix") or name.upper().replace("-", "_")).rstrip("_")
            lines.append(f"env_file_path = {toml_str(env_file_path)}")
            lines.append('environment = """')
            for var in env_vars:
                lines.append(f"{var}=[[{env_prefix}_{var}]]")
            lines.append('"""')

        pre_deploy_extra = (s.get("pre_deploy_extra") or "").strip()
        stack_pre_deploy = f"{pre_deploy_cmd} && {pre_deploy_extra}" if pre_deploy_extra else pre_deploy_cmd

        lines.extend(
            [
                "[stack.config.pre_deploy]",
                f"path = {toml_str(repo_root)}",
                f"command = {toml_str(stack_pre_deploy)}",
            ]
        )

        post_deploy = (s.get("post_deploy") or "").strip()
        if post_deploy:
            post_deploy_path = (s.get("post_deploy_path") or f"{repo_root}/{rel_dir}").strip()
            lines.extend(
                [
                    "[stack.config.post_deploy]",
                    f"path = {toml_str(post_deploy_path)}",
                    f"command = {toml_str(post_deploy)}",
                ]
            )

        lines.append("")

        stack_perms.append((tier_name, name, stack_level, stack_specific))

        for proc_kind in stack_procedures:
            stage_name, exec_type = PROCEDURE_EXECUTIONS[proc_kind]
            proc_name = f"{proc_kind}-{name}"
            procedures.append((proc_name, stage_name, exec_type, name, tags))
            proc_perms.append((tier_name, proc_name))

    lines.extend(
        [
            "# ==============================================================================",
            "# CURATED PROCEDURES (generated from tier policy)",
            "# ==============================================================================",
            "",
        ]
    )

    for proc_name, stage_name, exec_type, stack_name, tags in procedures:
        lines.extend(
            [
                "[[procedure]]",
                f"name = {toml_str(proc_name)}",
                f"tags = {toml_str_list(tags)}",
                "[[procedure.config.stage]]",
                f"name = {toml_str(stage_name)}",
                "enabled = true",
                f"executions = [{{ execution.type = {toml_str(exec_type)}, execution.params.stack = {toml_str(stack_name)} }}]",
                "",
            ]
        )

    lines.extend(
        [
            "# ==============================================================================",
            "# RBAC USER GROUP (generated from tier policy)",
            "# ==============================================================================",
            "",
            "[[user_group]]",
            f"name = {toml_str(ai_group)}",
            f"users = {toml_str_list(ai_users)}",
            "permissions = [",
        ]
    )

    for tier_name in tiers:
        tier_stacks = [entry for entry in stack_perms if entry[0] == tier_name]
        tier_procs = [entry for entry in proc_perms if entry[0] == tier_name]
        if not tier_stacks and not tier_procs:
            continue
        lines.append(f"  # --- {tier_name.upper()} tier ---")
        for _t, stack_name, level, specific in tier_stacks:
            if specific:
                lines.append(
                    f'  {{ target.type = "Stack", target.id = {toml_str(stack_name)}, '
                    f"level = {toml_str(level)}, specific = {toml_str_list(specific)} }},"
                )
            else:
                lines.append(
                    f'  {{ target.type = "Stack", target.id = {toml_str(stack_name)}, '
                    f"level = {toml_str(level)} }},"
                )
        for _t, proc_name in tier_procs:
            lines.append(
                f'  {{ target.type = "Procedure", target.id = {toml_str(proc_name)}, level = "Execute" }},'
            )

    if resource_sync:
        lines.append("  # --- Resource Sync (Execute only; pulls merged main without Write access) ---")
        lines.append(
            f'  {{ target.type = "ResourceSync", target.id = {toml_str(resource_sync)}, level = "Execute" }},'
        )

    lines.append("]")
    lines.append("")

    known_procs = {p[0] for p in procedures}
    extra_groups: list[dict[str, Any]] = config.get("user_group", [])
    seen_groups = {ai_group}
    for group in extra_groups:
        gname = group["name"]
        if gname in seen_groups:
            raise ValueError(f"Duplicate user_group name: {gname}")
        seen_groups.add(gname)

        gusers = group.get("users", [])
        gperms = group.get("permissions", [])
        lines.extend(
            [
                "[[user_group]]",
                f"name = {toml_str(gname)}",
                f"users = {toml_str_list(gusers)}",
                "permissions = [",
            ]
        )
        for perm in gperms:
            ttype = perm["target_type"]
            tid = perm["target_id"]
            level = perm["level"]
            specific = perm.get("specific", [])
            if ttype not in VALID_TARGET_TYPES:
                raise ValueError(f"Invalid target_type {ttype!r} in user_group {gname!r}")
            if level not in VALID_LEVELS:
                raise ValueError(f"Invalid level {level!r} in user_group {gname!r}")
            for sp in specific:
                if sp not in VALID_SPECIFIC:
                    raise ValueError(f"Invalid specific {sp!r} in user_group {gname!r}")
            if ttype == "Stack" and tid not in seen_names:
                raise ValueError(f"user_group {gname!r} references unknown Stack {tid!r}")
            if ttype == "Procedure" and tid not in known_procs:
                raise ValueError(f"user_group {gname!r} references unknown Procedure {tid!r}")

            if specific:
                lines.append(
                    f'  {{ target.type = {toml_str(ttype)}, target.id = {toml_str(tid)}, '
                    f"level = {toml_str(level)}, specific = {toml_str_list(specific)} }},"
                )
            else:
                lines.append(
                    f'  {{ target.type = {toml_str(ttype)}, target.id = {toml_str(tid)}, '
                    f"level = {toml_str(level)} }},"
                )
        lines.append("]")
        lines.append("")

    return "\n".join(lines)


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate komodo/resources.toml from komodo/stacks.toml")
    parser.add_argument("--check", action="store_true", help="Exit non-zero if komodo/resources.toml is out of date")
    args = parser.parse_args()

    config = tomllib.loads(STACKS_PATH.read_text(encoding="utf-8"))
    rendered = render(config)
    # Sanity-parse the generated TOML to guarantee valid syntax before writing.
    tomllib.loads(rendered)

    if args.check:
        current = OUTPUT_PATH.read_text(encoding="utf-8") if OUTPUT_PATH.exists() else ""
        if current != rendered:
            print(
                "komodo/resources.toml is out of date with komodo/stacks.toml.\n"
                "Run: python3 scripts/generate_komodo.py",
                file=sys.stderr,
            )
            return 1
        print("OK: komodo/resources.toml is up to date.")
        return 0

    OUTPUT_PATH.write_text(rendered, encoding="utf-8")
    print(f"Generated {OUTPUT_PATH.relative_to(REPO_ROOT)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
