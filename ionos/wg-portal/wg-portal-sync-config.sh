#!/usr/bin/env bash
set -euo pipefail
umask 077

# Atomically validates and promotes a WG-Portal staged config (data/wg-staged/<iface>.conf)
# to /etc/wireguard/<iface>.conf with SaveConfig stripped so host wg-quick@<iface> never
# rewrites the boot config on shutdown and never sees a truncated/partial file.

SKIP_NETNS=false
if [[ "${1:-}" == "--skip-netns" ]]; then
  SKIP_NETNS=true
  shift
fi

if [[ $# -lt 2 || $# -gt 3 ]]; then
  echo "Usage: $0 [--skip-netns] <staged_conf> <target_conf> [validated_backup_copy]" >&2
  exit 1
fi

STAGED_CONF="$1"
TARGET_CONF="$2"
VALIDATED_COPY="${3:-}"

if [[ ! -s "$STAGED_CONF" ]]; then
  echo "Refusing to promote missing or empty staged config: ${STAGED_CONF}" >&2
  exit 1
fi

TARGET_DIR="$(dirname "$TARGET_CONF")"
TARGET_BASE="$(basename "$TARGET_CONF")"

# wg-quick requires basename matching ^[a-zA-Z0-9_=+.-]{1,15}\.conf$
if [[ ! "$TARGET_BASE" =~ ^[a-zA-Z0-9_=+.-]{1,15}\.conf$ ]]; then
  echo "Target filename '${TARGET_BASE}' is not a valid wg-quick interface config name." >&2
  exit 1
fi

# Serialize concurrent promotions (e.g. rapid systemd .path triggers)
LOCK_FILE="${TARGET_DIR}/.${TARGET_BASE}.sync.lock"
exec 9>"$LOCK_FILE"
flock -x 9

# Private temp directory on the target filesystem so the candidate keeps the exact
# valid wg-quick filename (e.g. wg0.conf) AND rename(2) into TARGET_CONF is atomic.
TMP_DIR="$(mktemp -d "${TARGET_DIR}/.${TARGET_BASE}.tmp.XXXXXX")"
chmod 700 "$TMP_DIR"
TMP_CANDIDATE="${TMP_DIR}/${TARGET_BASE}"
TMP_STRIPPED="${TMP_DIR}/stripped.conf"
NETNS_NAME=""

cleanup() {
  if [[ -n "$NETNS_NAME" ]]; then
    ip netns del "$NETNS_NAME" >/dev/null 2>&1 || true
  fi
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

# 1. Strip SaveConfig directive and assert required structural fields & server key identity
python3 - "$STAGED_CONF" "$TARGET_CONF" "$TMP_CANDIDATE" <<'PYEOF'
import os
import re
import subprocess
import sys

staged_path, target_path, out_path = sys.argv[1:4]

with open(staged_path, "r", encoding="utf-8") as f:
    raw_lines = f.readlines()

def derive_pubkey(privkey: str) -> str:
    res = subprocess.run(
        ["wg", "pubkey"],
        input=privkey.strip() + "\n",
        text=True,
        capture_output=True,
        check=True,
    )
    return res.stdout.strip()

def extract_interface_privkey(path: str) -> str:
    if not os.path.isfile(path):
        return ""
    section = None
    with open(path, "r", encoding="utf-8") as f:
        for line in f:
            s = line.strip()
            if s.startswith("[") and s.endswith("]"):
                section = s[1:-1].strip().lower()
                continue
            if section == "interface" and "=" in s and not s.startswith("#"):
                k, v = [p.strip() for p in s.split("=", 1)]
                if k.lower() == "privatekey":
                    return v
    return ""

section = None
out_lines = []
seen = {"privatekey": "", "address": False, "listenport": False}

for line in raw_lines:
    stripped = line.strip()
    if stripped.startswith("[") and stripped.endswith("]"):
        section = stripped[1:-1].strip().lower()
        out_lines.append(line)
        continue
    if section == "interface" and "=" in stripped and not stripped.startswith("#"):
        k, v = [p.strip() for p in stripped.split("=", 1)]
        kl = k.lower()
        if kl == "saveconfig":
            # Prevent host wg-quick down from overwriting /etc/wireguard/<iface>.conf on shutdown
            continue
        if kl == "privatekey":
            seen["privatekey"] = v
        elif kl == "address" and v:
            seen["address"] = True
        elif kl == "listenport" and re.fullmatch(r"\d+", v):
            seen["listenport"] = True
    out_lines.append(line)

if not seen["privatekey"] or not seen["address"] or not seen["listenport"]:
    raise SystemExit("Staged config is missing required [Interface] fields (PrivateKey, Address, or ListenPort).")

staged_pub = derive_pubkey(seen["privatekey"])
existing_priv = extract_interface_privkey(target_path)
if existing_priv:
    existing_pub = derive_pubkey(existing_priv)
    if staged_pub != existing_pub:
        raise SystemExit(
            f"Refusing to promote staged config: server PublicKey mismatch ({staged_pub} != {existing_pub})."
        )

fd = os.open(out_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w", encoding="utf-8") as f:
    f.writelines(out_lines)
    f.flush()
    os.fsync(f.fileno())
PYEOF

chmod 600 "$TMP_CANDIDATE"

# 2. Validate wg-quick syntax via wg-quick strip (filename is literally <iface>.conf)
if ! wg-quick strip "$TMP_CANDIDATE" > "$TMP_STRIPPED" 2>&1; then
  echo "Candidate config failed wg-quick strip:" >&2
  cat "$TMP_STRIPPED" >&2
  exit 1
fi

# 3. Validate kernel WireGuard parsing in a disposable network namespace (fail closed!)
if [[ "$SKIP_NETNS" == false ]]; then
  if [[ "$EUID" -ne 0 ]]; then
    echo "Refusing to promote without kernel netns validation (must run as root, or pass --skip-netns in tests)." >&2
    exit 1
  fi
  if ! command -v ip >/dev/null 2>&1; then
    echo "Refusing to promote: 'ip' command is required for disposable netns validation." >&2
    exit 1
  fi

  NETNS_NAME="wg-validate-$$"
  if ! ip netns add "$NETNS_NAME"; then
    echo "Refusing to promote: failed to create disposable netns '${NETNS_NAME}'." >&2
    exit 1
  fi
  if ! ip -n "$NETNS_NAME" link add wgtest type wireguard; then
    echo "Refusing to promote: failed to create test WireGuard interface in disposable netns." >&2
    exit 1
  fi
  if ! ip netns exec "$NETNS_NAME" wg setconf wgtest "$TMP_STRIPPED"; then
    echo "Refusing to promote: candidate config failed kernel wg setconf validation in disposable netns." >&2
    exit 1
  fi
  ip netns del "$NETNS_NAME"
  NETNS_NAME=""
fi

# 4. Atomically promote into place (same filesystem -> atomic rename)
mv -f "$TMP_CANDIDATE" "$TARGET_CONF"
chmod 600 "$TARGET_CONF"

# Optional validated copy for Autorestic (inside ionos/wg-portal/data)
if [[ -n "$VALIDATED_COPY" ]]; then
  mkdir -p "$(dirname "$VALIDATED_COPY")"
  chmod 700 "$(dirname "$VALIDATED_COPY")"
  TMP_COPY="$(mktemp "$(dirname "$VALIDATED_COPY")/.validated.tmp.XXXXXX")"
  cp -p "$TARGET_CONF" "$TMP_COPY"
  chmod 600 "$TMP_COPY"
  mv -f "$TMP_COPY" "$VALIDATED_COPY"
fi
