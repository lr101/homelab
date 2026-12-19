#!/usr/bin/env bash
set -euo pipefail
umask 077

# One-shot, zero-downtime migration from host wg-quick@wg0 to WG-Portal v2.3.1.
#
# Architecture (Docker-independent WireGuard boot):
#   - Host systemd wg-quick@<iface>.service remains ENABLED as boot owner.
#   - WG-Portal runs with core.restore_state=false and writes staged configs to
#     ionos/wg-portal/data/wg-staged/<iface>.conf (container /etc/wireguard).
#   - A host systemd .path/.service watcher runs ionos/wg-portal/wg-portal-sync-config.sh
#     to strip SaveConfig, validate via wg-quick strip + disposable netns wg setconf,
#     and atomically promote to /etc/wireguard/<iface>.conf (mode 0600).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
WG_PORTAL_DIR="${REPO_ROOT}/ionos/wg-portal"
SYNC_SCRIPT="${WG_PORTAL_DIR}/wg-portal-sync-config.sh"

WG_INTERFACE="wg0"
WG_CONFIG=""
PUBLIC_ENDPOINT=""
DEFAULT_DNS=""
ADMIN_USER="admin@lr-projects.de"
OIDC_BASE_URL="https://sso.lr-projects.de"
OIDC_CLIENT_ID=""
OIDC_CLIENT_SECRET=""
OIDC_CLIENT_SECRET_FILE=""
OIDC_ADMIN_GROUP_REGEX='^(admin|admins|vpn-admins)$'
OIDC_CALLBACK_URL="https://wg.ionos.lr-projects.de/api/v0/auth/login/pocket-id/callback"
DRY_RUN=false
RESUME=false
ALLOW_UNMANAGED_FIREWALL=false
TEST_SANDBOX=false
CLEANUP_TEST_SANDBOX=false
TEST_INTERFACE="wg1"
TEST_PORT="51821"
TEST_SUBNET="10.217.237.0/24"
API_BASE="http://127.0.0.1:8888/api/v1"

usage() {
  cat <<EOF
Usage: sudo $0 [options]

Migrates an active host WireGuard interface (wg-quick@wg0) to ionos/wg-portal (WG-Portal v2.3.1)
without changing any server/client keys or dropping active VPN tunnels.

Options:
  --interface <name>                 WireGuard interface name (default: wg0)
  --config <path>                    Custom wg-quick config path (ONLY allowed with --dry-run)
  --endpoint <host|ip>               Public endpoint host/IP for future peers (default: auto-detect)
  --dns <ip>                         Default DNS server for future peers (default: server VPN IP)
  --admin-user <email>               Initial WG-Portal admin username (default: admin@lr-projects.de)
  --oidc-base-url <url>              Pocket ID OIDC issuer URL (default: https://sso.lr-projects.de)
  --oidc-client-id <id>              Pocket ID OIDC client ID (prompted interactively if omitted)
  --oidc-client-secret-file <path>   File containing Pocket ID OIDC client secret (prompted if omitted)
  --oidc-admin-group-regex <re>      Regex matching admin OIDC groups (default: ^(admin|admins|vpn-admins)$)
  --dry-run                          Parse config, check invariants, and exit without making changes
  --resume                           Resume a previous migration after verifying DB/kernel identity
  --allow-unmanaged-firewall         Proceed if UFW is inactive (assumes external firewall blocks 8888/8787)
  --test-sandbox                     Create isolated test interface (wg1, 51821/udp, 10.217.237.0/24),
                                     open UFW port, run full migration on it, and verify wg0 is untouched
  --cleanup-test-sandbox             Tear down test sandbox (wg1, sync unit, UFW rule, test DB) while
                                     preserving ionos/wg-portal/.env and leaving production wg0 untouched
  --test-interface <name>            Interface name for --test-sandbox / --cleanup-test-sandbox (default: wg1)
  --test-port <port>                 UDP port for --test-sandbox / --cleanup-test-sandbox (default: 51821)
  --test-subnet <cidr>               IPv4 /24 subnet for --test-sandbox (default: 10.217.237.0/24)
  -h, --help                         Show this help message
EOF
}

log()  { printf '\033[1;34m[INFO]\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m[ OK ]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[WARN]\033[0m %s\n' "$*"; }
err()  { printf '\033[1;31m[ERR ]\033[0m %s\n' "$*" >&2; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --interface)                WG_INTERFACE="$2"; shift 2 ;;
    --config)                   WG_CONFIG="$2"; shift 2 ;;
    --endpoint)                 PUBLIC_ENDPOINT="$2"; shift 2 ;;
    --dns)                      DEFAULT_DNS="$2"; shift 2 ;;
    --admin-user)               ADMIN_USER="$2"; shift 2 ;;
    --oidc-base-url)            OIDC_BASE_URL="$2"; shift 2 ;;
    --oidc-client-id)           OIDC_CLIENT_ID="$2"; shift 2 ;;
    --oidc-client-secret-file)  OIDC_CLIENT_SECRET_FILE="$2"; shift 2 ;;
    --oidc-admin-group-regex)   OIDC_ADMIN_GROUP_REGEX="$2"; shift 2 ;;
    --dry-run)                  DRY_RUN=true; shift ;;
    --resume)                   RESUME=true; shift ;;
    --allow-unmanaged-firewall) ALLOW_UNMANAGED_FIREWALL=true; shift ;;
    --test-sandbox)             TEST_SANDBOX=true; shift ;;
    --cleanup-test-sandbox)     CLEANUP_TEST_SANDBOX=true; shift ;;
    --test-interface)           TEST_INTERFACE="$2"; shift 2 ;;
    --test-port)                TEST_PORT="$2"; shift 2 ;;
    --test-subnet)              TEST_SUBNET="$2"; shift 2 ;;
    -h|--help)                  usage; exit 0 ;;
    *)                          err "Unknown argument: $1"; usage; exit 1 ;;
  esac
done

if [[ "$TEST_SANDBOX" == true && "$CLEANUP_TEST_SANDBOX" == true ]]; then
  err "Cannot combine --test-sandbox and --cleanup-test-sandbox."
  exit 1
fi

# Capture production wg0 fingerprint (so sandbox create/cleanup can prove wg0 was untouched)
snapshot_prod_wg0() {
  local conf_sha="absent"
  local live_sha="inactive"
  if [[ -f /etc/wireguard/wg0.conf ]]; then
    conf_sha="$(sha256sum /etc/wireguard/wg0.conf | awk '{print $1}')"
  fi
  if command -v wg >/dev/null 2>&1 && wg show wg0 >/dev/null 2>&1; then
    # Hash only static config fields (ignore dynamic endpoint/handshake/rx/tx counters)
    live_sha="$(wg show wg0 dump | awk -F'\t' 'NR==1 {print $1,$2,$3,$4} NR>1 {print $1,$2,$4,$8}' | sha256sum | awk '{print $1}')"
  fi
  printf '%s:%s' "$conf_sha" "$live_sha"
}

validate_sandbox_params() {
  if [[ "$TEST_INTERFACE" == "wg0" ]]; then
    err "Refusing to use production interface 'wg0' for test sandbox. Use e.g. --test-interface wg1."
    exit 1
  fi
  if [[ ! "$TEST_INTERFACE" =~ ^[a-zA-Z0-9_=+.-]{1,15}$ ]]; then
    err "Invalid test interface name: ${TEST_INTERFACE}"
    exit 1
  fi
  if [[ "$TEST_PORT" == "51820" || ! "$TEST_PORT" =~ ^[0-9]+$ || "$TEST_PORT" -lt 1024 || "$TEST_PORT" -gt 65535 ]]; then
    err "Test port must be a valid non-production UDP port (1024-65535, not 51820): ${TEST_PORT}"
    exit 1
  fi
  if [[ "$TEST_SUBNET" == "10.217.236.0/24" ]]; then
    err "Refusing to use production subnet 10.217.236.0/24 for test sandbox."
    exit 1
  fi
}

if [[ "$CLEANUP_TEST_SANDBOX" == true ]]; then
  validate_sandbox_params
  if [[ "$EUID" -ne 0 ]]; then
    err "--cleanup-test-sandbox must be run as root (use sudo)."
    exit 1
  fi

  PROD_BEFORE="$(snapshot_prod_wg0)"
  WAN_IFACE="$(ip -4 route show default | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')"
  WAN_IFACE="${WAN_IFACE:-eth0}"

  log "Cleaning up WG-Portal test sandbox (${TEST_INTERFACE}, ${TEST_PORT}/udp)..."
  if [[ -f "${WG_PORTAL_DIR}/docker-compose.yml" ]]; then
    (cd "$WG_PORTAL_DIR" && docker compose down) || true
  fi

  for unit in \
    "wg-portal-sync-${TEST_INTERFACE}.path" \
    "wg-portal-sync-${TEST_INTERFACE}.service" \
    "wg-quick@${TEST_INTERFACE}.service"; do
    systemctl disable --now "$unit" >/dev/null 2>&1 || true
  done

  rm -f \
    "/etc/systemd/system/wg-portal-sync-${TEST_INTERFACE}.path" \
    "/etc/systemd/system/wg-portal-sync-${TEST_INTERFACE}.service"
  systemctl daemon-reload

  rm -f \
    "/etc/wireguard/${TEST_INTERFACE}.conf" \
    "/etc/wireguard/${TEST_INTERFACE}.conf.pre-wg-portal."*.bak \
    "/etc/wireguard/.${TEST_INTERFACE}.conf.sync.lock"

  rm -rf \
    "${WG_PORTAL_DIR}/data/sqlite.db" \
    "${WG_PORTAL_DIR}/data/sqlite.db-wal" \
    "${WG_PORTAL_DIR}/data/sqlite.db-shm" \
    "${WG_PORTAL_DIR}/data/sqlite.db.snapshot" \
    "${WG_PORTAL_DIR}/data/wg-staged" \
    "${WG_PORTAL_DIR}/data/wg-validated" \
    "${WG_PORTAL_DIR}/data/test-client-${TEST_INTERFACE}.conf"

  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
    ufw delete allow "${TEST_PORT}/udp" >/dev/null 2>&1 || true
    ufw route delete allow in on "$TEST_INTERFACE" out on "$WAN_IFACE" >/dev/null 2>&1 || true
    ok "Removed test UFW rules (${TEST_PORT}/udp and route ${TEST_INTERFACE} -> ${WAN_IFACE})"
  fi

  PROD_AFTER="$(snapshot_prod_wg0)"
  if [[ "$PROD_BEFORE" != "$PROD_AFTER" ]]; then
    err "WARNING: production wg0 fingerprint changed during cleanup (${PROD_BEFORE} -> ${PROD_AFTER})!"
    exit 1
  fi

  ok "Test sandbox '${TEST_INTERFACE}' cleaned up. Production wg0 untouched."
  ok "Preserved ${WG_PORTAL_DIR}/.env so OIDC credentials are ready for: sudo $0"
  exit 0
fi

PROD_WG0_BEFORE=""
TEST_CLIENT_CONF=""
if [[ "$TEST_SANDBOX" == true ]]; then
  validate_sandbox_params
  WG_INTERFACE="$TEST_INTERFACE"
  WG_CONFIG="/etc/wireguard/${WG_INTERFACE}.conf"
  PROD_WG0_BEFORE="$(snapshot_prod_wg0)"

  if [[ "$DRY_RUN" == true ]]; then
    log "Test sandbox dry-run plan (no changes will be made):"
    echo "  Test interface:  ${TEST_INTERFACE}"
    echo "  Test UDP port:   ${TEST_PORT}/udp"
    echo "  Test subnet:     ${TEST_SUBNET}"
    echo "  Production wg0:  untouched (verified by pre/post fingerprint)"
    ok "Dry run complete."
    exit 0
  fi

  if [[ "$EUID" -ne 0 ]]; then
    err "--test-sandbox must be run as root (use sudo)."
    exit 1
  fi

  if [[ -f "$WG_CONFIG" ]] || wg show "$WG_INTERFACE" >/dev/null 2>&1; then
    err "Test interface '${WG_INTERFACE}' or '${WG_CONFIG}' already exists."
    err "Run 'sudo $0 --cleanup-test-sandbox --test-interface ${WG_INTERFACE} --test-port ${TEST_PORT}' first."
    exit 1
  fi

  if [[ -f "${WG_PORTAL_DIR}/data/sqlite.db" ]]; then
    err "Existing database found at ${WG_PORTAL_DIR}/data/sqlite.db. Clean up sandbox or back up DB first."
    exit 1
  fi

  WAN_IFACE="$(ip -4 route show default | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')"
  WAN_IFACE="${WAN_IFACE:-eth0}"
  if [[ -z "$PUBLIC_ENDPOINT" ]]; then
    PUBLIC_ENDPOINT="$(curl -4 -fsS --connect-timeout 3 --max-time 5 https://ifconfig.me 2>/dev/null || true)"
  fi

  log "Creating isolated test WireGuard interface '${WG_INTERFACE}' (${TEST_PORT}/udp, ${TEST_SUBNET})..."

  SUBNET_IPS="$(python3 - "$TEST_SUBNET" <<'PYEOF'
import ipaddress, sys
net = ipaddress.ip_network(sys.argv[1], strict=True)
if net.version != 4 or net.prefixlen > 29:
    raise SystemExit("Test subnet must be an IPv4 CIDR of /29 or larger (e.g. 10.217.237.0/24)")
hosts = list(net.hosts())
print(f"{hosts[0]} {hosts[1]} {net}")
PYEOF
  )"
  read -r TEST_SERVER_IP TEST_CLIENT_IP TEST_CIDR <<< "$SUBNET_IPS"

  SRV_PRIV="$(wg genkey)"
  SRV_PUB="$(printf '%s\n' "$SRV_PRIV" | wg pubkey)"
  CLI_PRIV="$(wg genkey)"
  CLI_PUB="$(printf '%s\n' "$CLI_PRIV" | wg pubkey)"
  CLI_PSK="$(wg genpsk)"

  mkdir -p /etc/wireguard
  chmod 700 /etc/wireguard
  install -m 600 /dev/null "$WG_CONFIG"
  cat > "$WG_CONFIG" <<EOF
# PublicKey: ${SRV_PUB}

[Interface]
Address = ${TEST_SERVER_IP}/32,${TEST_CIDR}
ListenPort = ${TEST_PORT}
PrivateKey = ${SRV_PRIV}
MTU = 1400
PostUp = ufw route allow in on ${WG_INTERFACE} out on ${WAN_IFACE}
PostUp = iptables -t nat -I POSTROUTING -o ${WAN_IFACE} -j MASQUERADE
PostUp = ip6tables -t nat -I POSTROUTING -o ${WAN_IFACE} -j MASQUERADE
PostUp = iptables -I FORWARD -i ${WG_INTERFACE} -o ${WG_INTERFACE} -j ACCEPT
PostUp = ip6tables -I FORWARD -i ${WG_INTERFACE} -o ${WG_INTERFACE} -j ACCEPT

PreDown = ufw route delete allow in on ${WG_INTERFACE} out on ${WAN_IFACE}
PreDown = iptables -t nat -D POSTROUTING -o ${WAN_IFACE} -j MASQUERADE
PreDown = ip6tables -t nat -D POSTROUTING -o ${WAN_IFACE} -j MASQUERADE
PreDown = iptables -D FORWARD -i ${WG_INTERFACE} -o ${WG_INTERFACE} -j ACCEPT
PreDown = ip6tables -D FORWARD -i ${WG_INTERFACE} -o ${WG_INTERFACE} -j ACCEPT

Table = auto

# Client: test-client
[Peer]
PublicKey = ${CLI_PUB}
PresharedKey = ${CLI_PSK}
AllowedIPs = ${TEST_CLIENT_IP}/32
EOF
  chmod 600 "$WG_CONFIG"

  mkdir -p "${WG_PORTAL_DIR}/data"
  chmod 700 "${WG_PORTAL_DIR}/data"
  TEST_CLIENT_CONF="${WG_PORTAL_DIR}/data/test-client-${WG_INTERFACE}.conf"
  install -m 600 /dev/null "$TEST_CLIENT_CONF"
  cat > "$TEST_CLIENT_CONF" <<EOF
[Interface]
Address = ${TEST_CLIENT_IP}/32
PrivateKey = ${CLI_PRIV}
DNS = ${TEST_SERVER_IP}
MTU = 1400

[Peer]
PublicKey = ${SRV_PUB}
PresharedKey = ${CLI_PSK}
Endpoint = ${PUBLIC_ENDPOINT:-<YOUR_IONOS_PUBLIC_IP>}:${TEST_PORT}
AllowedIPs = 0.0.0.0/0, ::/0
PersistentKeepalive = 25
EOF
  chmod 600 "$TEST_CLIENT_CONF"

  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
    ufw allow "${TEST_PORT}/udp" comment "wg-portal test sandbox ${WG_INTERFACE}" >/dev/null
    ok "Opened UFW ${TEST_PORT}/udp for test sandbox"
  fi

  systemctl enable --now "wg-quick@${WG_INTERFACE}" >/dev/null
  ok "Started test interface '${WG_INTERFACE}' (client config saved to ${TEST_CLIENT_CONF})"
fi

CANONICAL_CONFIG="/etc/wireguard/${WG_INTERFACE}.conf"
if [[ -n "$WG_CONFIG" && "$WG_CONFIG" != "$CANONICAL_CONFIG" && "$DRY_RUN" == false ]]; then
  err "--config override is only allowed with --dry-run. Live migration requires ${CANONICAL_CONFIG}."
  exit 1
fi
WG_CONFIG="${WG_CONFIG:-$CANONICAL_CONFIG}"

if [[ -n "$OIDC_CLIENT_SECRET_FILE" ]]; then
  if [[ ! -r "$OIDC_CLIENT_SECRET_FILE" ]]; then
    err "Cannot read --oidc-client-secret-file: ${OIDC_CLIENT_SECRET_FILE}"
    exit 1
  fi
  OIDC_CLIENT_SECRET="$(tr -d '\r\n' < "$OIDC_CLIENT_SECRET_FILE")"
fi

# ---------------------------------------------------------------------------
# 1. Preflight checks
# ---------------------------------------------------------------------------
log "Running preflight checks..."

if [[ "$DRY_RUN" == false && "$EUID" -ne 0 ]]; then
  err "This script must be run as root (use sudo)."
  exit 1
fi

for bin in docker wg wg-quick curl python3 openssl ip; do
  if ! command -v "$bin" >/dev/null 2>&1; then
    err "Required command not found: $bin"
    exit 1
  fi
done

if ! docker compose version >/dev/null 2>&1; then
  err "Docker Compose v2 plugin ('docker compose') is required."
  exit 1
fi

for required_file in \
  "${WG_PORTAL_DIR}/docker-compose.yml" \
  "${WG_PORTAL_DIR}/config/config.yml" \
  "${SYNC_SCRIPT}"; do
  if [[ ! -f "$required_file" ]]; then
    err "Required file not found: ${required_file}"
    exit 1
  fi
done

if [[ ! -f "$WG_CONFIG" ]]; then
  err "Existing WireGuard config not found: $WG_CONFIG"
  exit 1
fi

if ! wg show "$WG_INTERFACE" >/dev/null 2>&1; then
  err "WireGuard interface '${WG_INTERFACE}' is not active. Start it first so WG-Portal can import it live."
  exit 1
fi

if [[ -f "${WG_PORTAL_DIR}/data/sqlite.db" && "$RESUME" == false ]]; then
  err "Existing database found at ${WG_PORTAL_DIR}/data/sqlite.db."
  err "Refusing to overwrite. Pass --resume to verify identity and resume, or restore from backup."
  exit 1
fi

if [[ "$RESUME" == true && ! -f "${WG_PORTAL_DIR}/data/sqlite.db" ]]; then
  err "--resume was passed, but ${WG_PORTAL_DIR}/data/sqlite.db does not exist."
  exit 1
fi

WAN_IFACE="$(ip -4 route show default | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')"
WAN_IFACE="${WAN_IFACE:-eth0}"

if [[ -z "$PUBLIC_ENDPOINT" ]]; then
  PUBLIC_ENDPOINT="$(curl -4 -fsS --connect-timeout 3 --max-time 5 https://ifconfig.me 2>/dev/null || true)"
fi

if [[ -z "$PUBLIC_ENDPOINT" ]]; then
  warn "Could not auto-detect public IP. Pass --endpoint <ip-or-host> or set it later in the UI."
fi

# ---------------------------------------------------------------------------
# 2. Capture exact pre-migration kernel state & verify disk == kernel parity
# ---------------------------------------------------------------------------
log "Capturing live kernel state and comparing with ${WG_CONFIG}..."

PRE_MIGRATION_JSON="$(python3 - "$WG_CONFIG" "$WG_INTERFACE" "$WAN_IFACE" "$PUBLIC_ENDPOINT" "$DEFAULT_DNS" "$DRY_RUN" <<'PYEOF'
import hashlib
import ipaddress
import json
import re
import subprocess
import sys

conf_path, wg_iface, wan_iface, pub_endpoint, dns_override, dry_run_str = sys.argv[1:7]
is_dry_run = dry_run_str == "true"

def sha256_or_none(val: str) -> str:
    if not val or val == "(none)":
        return ""
    return hashlib.sha256(val.encode("utf-8")).hexdigest()

def normalize_cidrs(raw: str) -> list[str]:
    items = []
    for part in raw.split(","):
        p = part.strip()
        if not p or p == "(none)":
            continue
        items.append(str(ipaddress.ip_network(p, strict=False)))
    return sorted(items)

def derive_pubkey(privkey: str) -> str:
    res = subprocess.run(
        ["wg", "pubkey"],
        input=privkey.strip() + "\n",
        text=True,
        capture_output=True,
        check=True,
    )
    return res.stdout.strip()

# A. Read live kernel WireGuard state via `wg show <iface> dump`
dump_out = subprocess.check_output(["wg", "show", wg_iface, "dump"], text=True)
dump_lines = [ln for ln in dump_out.splitlines() if ln.strip()]
if not dump_lines:
    raise SystemExit(f"wg show {wg_iface} dump returned empty output")

iface_cols = dump_lines[0].split("\t")
kernel_privkey, kernel_pubkey, kernel_port_str = iface_cols[0], iface_cols[1], iface_cols[2]
kernel_port = int(kernel_port_str)
kernel_peers = {}
for ln in dump_lines[1:]:
    cols = ln.split("\t")
    pk, psk, allowed = cols[0], cols[1], cols[3]
    kernel_peers[pk] = {
        "psk_sha256": sha256_or_none(psk),
        "allowed_ips": normalize_cidrs(allowed),
    }

# Read live IP addresses and MTU from `ip -j addr show dev <iface>` (required in live mode - H6)
live_addrs = []
live_mtu = None
try:
    ip_out = subprocess.check_output(
        ["ip", "-j", "addr", "show", "dev", wg_iface],
        text=True,
        stderr=subprocess.PIPE,
    )
    ip_info = json.loads(ip_out)
    if not ip_info:
        raise RuntimeError(f"ip addr show returned no entries for {wg_iface}")
    live_mtu = ip_info[0].get("mtu")
    for ai in ip_info[0].get("addr_info", []):
        if ai.get("local") and ai.get("prefixlen") is not None:
            live_addrs.append(f"{ai['local']}/{ai['prefixlen']}")
    if not live_addrs or live_mtu is None:
        raise RuntimeError(f"Incomplete live state for {wg_iface}: addrs={live_addrs}, mtu={live_mtu}")
except Exception as exc:
    if not is_dry_run:
        raise SystemExit(f"Failed to capture required live interface state for '{wg_iface}': {exc}")

# B. Parse disk wg0.conf
with open(conf_path, "r", encoding="utf-8") as f:
    lines = f.readlines()

section = None
disk_iface = {
    "addresses": [],
    "listen_port": None,
    "private_key": "",
    "mtu": None,
    "post_up_raw": [],
    "pre_down_raw": [],
    "post_down_raw": [],
}
disk_peers = []
current_peer = None
pending_comment = None

for raw in lines:
    line = raw.strip()
    if not line:
        continue
    if line.startswith("#"):
        comment = line.lstrip("#").strip()
        m = re.match(r"^(?:Client|Peer|Name)\s*:\s*(.+)$", comment, re.IGNORECASE)
        if m:
            pending_comment = m.group(1).strip()
        elif not re.match(r"^PublicKey\s*:", comment, re.IGNORECASE):
            pending_comment = comment
        continue

    if line.startswith("[") and line.endswith("]"):
        if current_peer:
            disk_peers.append(current_peer)
            current_peer = None
        section = line[1:-1].strip().lower()
        if section == "peer":
            current_peer = {
                "name": pending_comment or "",
                "public_key": "",
                "psk_sha256": "",
                "allowed_ips_raw": "",
                "allowed_ips": [],
            }
        pending_comment = None
        continue

    if "=" not in line:
        continue
    key, val = [p.strip() for p in line.split("=", 1)]
    k = key.lower()

    if section == "interface":
        if k == "address":
            disk_iface["addresses"].extend([a.strip() for a in val.split(",") if a.strip()])
        elif k == "listenport":
            disk_iface["listen_port"] = int(val)
        elif k == "privatekey":
            disk_iface["private_key"] = val
        elif k == "mtu":
            disk_iface["mtu"] = int(val)
        elif k == "postup":
            disk_iface["post_up_raw"].append(val)
        elif k == "predown":
            disk_iface["pre_down_raw"].append(val)
        elif k == "postdown":
            disk_iface["post_down_raw"].append(val)
    elif section == "peer" and current_peer is not None:
        if k == "publickey":
            current_peer["public_key"] = val
        elif k == "presharedkey":
            current_peer["psk_sha256"] = sha256_or_none(val)
        elif k == "allowedips":
            current_peer["allowed_ips_raw"] = val
            current_peer["allowed_ips"] = normalize_cidrs(val)

if current_peer:
    disk_peers.append(current_peer)

# C. Compare kernel vs disk invariants BEFORE migration (H3)
mismatches = []
if not disk_iface["private_key"]:
    mismatches.append("Disk config is missing [Interface] PrivateKey")
else:
    disk_pubkey = derive_pubkey(disk_iface["private_key"])
    if kernel_pubkey and disk_pubkey != kernel_pubkey:
        mismatches.append(f"Server PublicKey differs: disk={disk_pubkey} kernel={kernel_pubkey}")

if disk_iface["listen_port"] is not None and kernel_port and disk_iface["listen_port"] != kernel_port:
    mismatches.append(f"ListenPort differs: disk={disk_iface['listen_port']} kernel={kernel_port}")

disk_peer_map = {}
for p in disk_peers:
    pk = p["public_key"]
    if not pk:
        mismatches.append("Disk config contains a [Peer] without PublicKey")
        continue
    if pk in disk_peer_map:
        mismatches.append(f"Duplicate peer PublicKey in disk config: {pk[:16]}...")
    disk_peer_map[pk] = {
        "psk_sha256": p["psk_sha256"],
        "allowed_ips": p["allowed_ips"],
    }

disk_only = sorted(set(disk_peer_map) - set(kernel_peers))
kernel_only = sorted(set(kernel_peers) - set(disk_peer_map))
if disk_only:
    mismatches.append(f"{len(disk_only)} peer(s) exist on disk but NOT in kernel (apply with wg syncconf first): {[p[:16] for p in disk_only]}")
if kernel_only:
    mismatches.append(f"{len(kernel_only)} peer(s) exist in kernel but NOT on disk: {[p[:16] for p in kernel_only]}")

for pk in sorted(set(disk_peer_map) & set(kernel_peers)):
    if disk_peer_map[pk]["psk_sha256"] != kernel_peers[pk]["psk_sha256"]:
        mismatches.append(f"PresharedKey differs between disk and kernel for peer {pk[:16]}...")
    if disk_peer_map[pk]["allowed_ips"] != kernel_peers[pk]["allowed_ips"]:
        mismatches.append(
            f"AllowedIPs differs for peer {pk[:16]}...: disk={disk_peer_map[pk]['allowed_ips']} kernel={kernel_peers[pk]['allowed_ips']}"
        )

if mismatches:
    for msg in mismatches:
        print(f"PARITY_ERROR: {msg}", file=sys.stderr)
    raise SystemExit(2)

# D. Determine server IP, peer allocation pool (excluding /32 and /128 host addresses - C3), and DNS
server_ip = ""
peer_def_networks = []
for addr in disk_iface["addresses"]:
    net_iface = ipaddress.ip_interface(addr)
    if net_iface.version == 4 and not server_ip:
        if net_iface.network.prefixlen == 32 or net_iface.ip != net_iface.network.network_address:
            server_ip = str(net_iface.ip)
    if (net_iface.version == 4 and net_iface.network.prefixlen < 32) or (
        net_iface.version == 6 and net_iface.network.prefixlen < 128
    ):
        cidr = str(net_iface.network)
        if cidr not in peer_def_networks:
            peer_def_networks.append(cidr)

if not server_ip and disk_iface["addresses"]:
    server_ip = str(ipaddress.ip_interface(disk_iface["addresses"][0]).ip)

if not peer_def_networks:
    raise SystemExit(
        f"Could not determine a peer allocation CIDR (non-/32) from Interface Addresses: {disk_iface['addresses']}"
    )

default_dns = dns_override or server_ip

# E. Strict firewall hook translation (M1)
def make_idempotent_iptables(cmd: str) -> str:
    m = re.match(r"^(ip6?tables\b.*?)(\s+-[IA]\s+)(.+)$", cmd)
    if not m:
        return cmd
    prefix, action, rest = m.groups()
    check_rest = re.sub(r"^(\S+)\s+\d+\s+", r"\1 ", rest)
    inner = f"{prefix} -C {check_rest} 2>/dev/null || {prefix}{action}{rest}"
    # Make ip6tables rules non-fatal so hosts without IPv6 NAT tables never fail wg-quick up
    if prefix.startswith("ip6tables"):
        return f"({inner}) 2>/dev/null || true"
    return inner

def make_safe_down(cmd: str) -> str:
    return f"{cmd} 2>/dev/null || true"

post_up_cmds = []
pre_down_cmds = []
post_down_cmds = []
had_ufw_route = False
ufw_allow_re = re.compile(rf"^ufw\s+route\s+allow\s+in\s+on\s+{re.escape(wg_iface)}\s+out\s+on\s+(\S+)$")
ufw_del_re = re.compile(rf"^ufw\s+route\s+delete\s+allow\s+in\s+on\s+{re.escape(wg_iface)}\s+out\s+on\s+(\S+)$")
ufw_wan_ifaces = []

for cmd in disk_iface["post_up_raw"]:
    m = ufw_allow_re.match(cmd)
    if m:
        had_ufw_route = True
        if m.group(1) not in ufw_wan_ifaces:
            ufw_wan_ifaces.append(m.group(1))
        continue
    if re.match(r"^ufw\b", cmd):
        raise SystemExit(f"Unsupported UFW PostUp rule cannot be safely translated: {cmd}")
    post_up_cmds.append(make_idempotent_iptables(cmd))

for cmd in disk_iface["pre_down_raw"]:
    if ufw_del_re.match(cmd):
        continue
    if re.match(r"^ufw\b", cmd):
        raise SystemExit(f"Unsupported UFW PreDown rule cannot be safely translated: {cmd}")
    pre_down_cmds.append(make_safe_down(cmd))

for cmd in disk_iface["post_down_raw"]:
    if ufw_del_re.match(cmd):
        continue
    if re.match(r"^ufw\b", cmd):
        raise SystemExit(f"Unsupported UFW PostDown rule cannot be safely translated: {cmd}")
    post_down_cmds.append(make_safe_down(cmd))

# Add equivalent idempotent FORWARD rules for recognized ufw route allow directives
for target_wan in ufw_wan_ifaces:
    fwd_out = f"iptables -I FORWARD -i {wg_iface} -o {target_wan} -j ACCEPT"
    fwd_in = f"iptables -I FORWARD -i {target_wan} -o {wg_iface} -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT"
    post_up_cmds.insert(0, make_idempotent_iptables(fwd_in))
    post_up_cmds.insert(0, make_idempotent_iptables(fwd_out))
    pre_down_cmds.append(make_safe_down(f"iptables -D FORWARD -i {wg_iface} -o {target_wan} -j ACCEPT"))
    pre_down_cmds.append(
        make_safe_down(f"iptables -D FORWARD -i {target_wan} -o {wg_iface} -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT")
    )

listen_port = disk_iface["listen_port"] or kernel_port
endpoint_full = f"{pub_endpoint}:{listen_port}" if pub_endpoint else ""

result = {
    "interface": wg_iface,
    "server_pubkey": kernel_pubkey,
    "server_ip": server_ip,
    "addresses": disk_iface["addresses"],
    "live_addresses": sorted(live_addrs),
    "peer_def_networks": peer_def_networks,
    "listen_port": listen_port,
    "mtu": disk_iface["mtu"],
    "live_mtu": live_mtu,
    "default_dns": default_dns,
    "default_endpoint": endpoint_full,
    "post_up": "; ".join(post_up_cmds),
    "pre_down": "; ".join(pre_down_cmds),
    "post_down": "; ".join(post_down_cmds),
    "had_ufw_route": had_ufw_route,
    "ufw_wan_ifaces": ufw_wan_ifaces or [wan_iface],
    "peers": [
        {
            "name": p["name"],
            "public_key": p["public_key"],
            "psk_sha256": p["psk_sha256"],
            "allowed_ips": p["allowed_ips"],
            "allowed_ips_raw": p["allowed_ips_raw"],
        }
        for p in disk_peers
    ],
    "kernel_peers": kernel_peers,
}
print(json.dumps(result))
PYEOF
)"

python3 - "$PRE_MIGRATION_JSON" <<'PYEOF'
import json, sys
data = json.loads(sys.argv[1])
print("")
print("  Verified kernel == disk WireGuard state:")
print(f"    Interface:         {data['interface']}")
print(f"    Server PublicKey:  {data['server_pubkey'][:20]}...")
print(f"    Server IP / DNS:   {data['server_ip']} / {data['default_dns']}")
print(f"    Peer Alloc Pool:   {', '.join(data['peer_def_networks'])}")
print(f"    Listen Port:       {data['listen_port']}")
print(f"    Config MTU:        {data['mtu'] if data['mtu'] is not None else '(not set in config)'}")
print(f"    Default Endpoint:  {data['default_endpoint'] or '(unset - set in UI)'}")
print(f"    Peers (matched):   {len(data['peers'])}")
for idx, p in enumerate(data["peers"], 1):
    name = p["name"] or "(unnamed)"
    print(f"      {idx:2d}. {name:<24} {p['allowed_ips_raw']:<18} {p['public_key'][:16]}...")
print("")
PYEOF

if [[ "$DRY_RUN" == true ]]; then
  ok "Dry run complete (kernel/disk parity verified). No files or services were modified."
  exit 0
fi

# ---------------------------------------------------------------------------
# 3. Verify --resume database identity & peer parity (H5) & back up original wg0.conf
# ---------------------------------------------------------------------------
if [[ "$RESUME" == true ]]; then
  log "Verifying existing SQLite database matches live kernel '${WG_INTERFACE}' (interface + peers)..."
  python3 - "${WG_PORTAL_DIR}/data/sqlite.db" "$WG_INTERFACE" "$PRE_MIGRATION_JSON" <<'PYEOF'
import json, sqlite3, sys
db_path, iface_id, pre_raw = sys.argv[1:4]
pre = json.loads(pre_raw)
with sqlite3.connect(db_path, timeout=10.0) as conn:
    cur = conn.execute("SELECT public_key FROM interfaces WHERE identifier = ?", (iface_id,))
    row = cur.fetchone()
    if not row:
        raise SystemExit(f"Resume failed: interface '{iface_id}' not found in {db_path}")
    if row[0] != pre["server_pubkey"]:
        raise SystemExit(f"Resume failed: DB public key ({row[0]}) != live kernel public key ({pre['server_pubkey']})")
    db_peers = {
        r[0]
        for r in conn.execute(
            "SELECT public_key FROM peers WHERE interface_identifier = ?", (iface_id,)
        ).fetchall()
        if r[0]
    }
kernel_peers = set(pre["kernel_peers"].keys())
if db_peers != kernel_peers:
    raise SystemExit(
        f"Resume failed: DB peer set ({len(db_peers)}) != live kernel peer set ({len(kernel_peers)}). "
        "Reconcile or rebuild portal DB before resuming."
    )
print(f"  Database interface & {len(db_peers)} peers match live kernel.")
PYEOF
  ok "Resume identity and peer parity check passed"
fi

# Preserve original pre-migration backup across retries
EXISTING_ORIG_BAK="$(find /etc/wireguard -maxdepth 1 -name "${WG_INTERFACE}.conf.pre-wg-portal.*.bak" 2>/dev/null | sort | head -n 1 || true)"
if [[ "$RESUME" == true && -n "$EXISTING_ORIG_BAK" ]]; then
  BACKUP_CONF="$EXISTING_ORIG_BAK"
  ok "Preserving original pre-migration backup: ${BACKUP_CONF}"
else
  TIMESTAMP="$(date +%Y%m%d-%H%M%S)"
  BACKUP_CONF="/etc/wireguard/${WG_INTERFACE}.conf.pre-wg-portal.${TIMESTAMP}.bak"
  install -m 600 "$WG_CONFIG" "$BACKUP_CONF"
  ok "Backed up ${WG_CONFIG} -> ${BACKUP_CONF} (mode 600)"
fi

if [[ "$(sysctl -n net.ipv4.ip_forward 2>/dev/null || echo 0)" != "1" ]]; then
  log "Enabling net.ipv4.ip_forward=1..."
  sysctl -w net.ipv4.ip_forward=1 >/dev/null
fi
if ! grep -Eq '^\s*net\.ipv4\.ip_forward\s*=\s*1' /etc/sysctl.conf /etc/sysctl.d/*.conf 2>/dev/null; then
  printf 'net.ipv4.ip_forward=1\n' > /etc/sysctl.d/99-wireguard.conf
  sysctl --system >/dev/null
  ok "Persisted net.ipv4.ip_forward=1 in /etc/sysctl.d/99-wireguard.conf"
fi

# ---------------------------------------------------------------------------
# 4. Enforce IPv4 & IPv6 firewall rules for ports 8888/8787 BEFORE launching WG-Portal (H4)
# ---------------------------------------------------------------------------
log "Checking and enforcing host firewall rules for ports 8888/8787 before starting WG-Portal..."

if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
  UFW_VERBOSE="$(ufw status verbose)"
  if echo "$UFW_VERBOSE" | grep -Eq 'Default:\s*allow\s*\(incoming\)'; then
    err "UFW default incoming policy is ALLOW! Port 8888 would be exposed to the public internet."
    err "Set 'sudo ufw default deny incoming' before migrating."
    exit 1
  fi

  # Detect Traefik's 'frontend' Docker network subnet and all local Docker bridge subnets
  FRONTEND_SUBNET="$(docker network inspect frontend -f '{{(index .IPAM.Config 0).Subnet}}' 2>/dev/null || true)"
  DOCKER_SUBNETS="$(docker network ls -q 2>/dev/null | xargs -r docker network inspect -f '{{range .IPAM.Config}}{{.Subnet}} {{end}}' 2>/dev/null || true)"
  DOCKER_SUBNETS="${DOCKER_SUBNETS} ${FRONTEND_SUBNET} 172.17.0.0/16 10.217.236.0/24"

  # Audit ALL UFW ALLOW IN rules (IPv4 & IPv6, ranges, interface-specific, destination-IP, app profiles)
  # Fail closed on any unrecognized To target (e.g. destination IP without port or unexpanded app profile)
  python3 - "$UFW_VERBOSE" "$DOCKER_SUBNETS" <<'PYEOF'
import ipaddress
import re
import sys

ufw_out, safe_subnets_raw = sys.argv[1:3]
safe_nets = []
for tok in safe_subnets_raw.split():
    try:
        safe_nets.append(ipaddress.ip_network(tok.strip(), strict=False))
    except ValueError:
        pass

in_rules = False
bad_rules = []

def is_safe_internal_iface(iface: str) -> bool:
    return bool(re.fullmatch(r"(lo|docker0|br-[a-z0-9]+|wg[a-z0-9_.-]*)", iface))

def rule_may_expose_portal_ports(to_field: str) -> bool:
    t = to_field.strip().lower()
    # Check and strip interface qualifier ("on docker0", "on eth0", etc.)
    m_if = re.search(r"\s+on\s+(\S+)$", t)
    if m_if:
        if is_safe_internal_iface(m_if.group(1)):
            return False
        t = t[:m_if.start()].strip()
    # Strip trailing (v6)
    t = re.sub(r"\s+\(v6\)$", "", t).strip()
    # Strip UFW's expanded application profile annotation ONLY when preceded by an explicit port spec
    # e.g. "51820/udp (wireguard)" -> "51820/udp", "80,443/tcp (Nginx Full)" -> "80,443/tcp"
    m_app = re.fullmatch(r"([0-9,:]+(?:/(?:tcp|udp|any))?)\s+\([^()]+\)", t)
    if m_app:
        t = m_app.group(1).strip()

    # Strip optional leading destination IP/CIDR when followed by a port spec (e.g. "203.0.113.10 8888/tcp")
    tokens = t.split()
    if len(tokens) >= 2:
        try:
            ipaddress.ip_network(tokens[0], strict=False)
            t = " ".join(tokens[1:])
        except ValueError:
            pass
    elif len(tokens) == 1:
        # Bare destination IP/CIDR with no port allows ALL ports!
        try:
            ipaddress.ip_network(tokens[0], strict=False)
            return True
        except ValueError:
            pass

    if t in ("anywhere", "any"):
        return True

    # Must be strictly explicit port(s) or port range(s) (e.g. "22/tcp", "80,443/tcp", "8000:9000/tcp");
    # fail closed on unexpanded named application profiles or unknown syntax!
    m = re.fullmatch(r"([0-9,:]+)(?:/(tcp|udp|any))?", t)
    if not m:
        return True
    port_spec, proto = m.group(1), m.group(2)
    if proto == "udp":
        return False
    for item in port_spec.split(","):
        if ":" in item:
            parts = item.split(":", 1)
            if not (parts[0].isdigit() and parts[1].isdigit()):
                return True
            lo, hi = int(parts[0]), int(parts[1])
            if lo <= 8888 <= hi or lo <= 8787 <= hi:
                return True
        elif item.isdigit():
            if int(item) in (8888, 8787):
                return True
        else:
            return True
    return False

def source_is_safe(from_field: str) -> bool:
    f = re.sub(r"\s+\(v6\)$", "", from_field.strip())
    f = re.sub(r"\s+#.*$", "", f).strip()
    if f.lower() in ("anywhere", "any"):
        return False
    try:
        net = ipaddress.ip_network(f, strict=False)
        if net.is_loopback:
            return True
        for safe_net in safe_nets:
            if net.version == safe_net.version and net.subnet_of(safe_net):
                return True
    except ValueError:
        return False
    return False

for line in ufw_out.splitlines():
    if line.startswith("--"):
        in_rules = True
        continue
    if not in_rules or not line.strip():
        continue
    parts = re.split(r"\s{2,}", line.strip())
    if len(parts) < 3:
        continue
    to_col, action_col, from_col = parts[0], parts[1], parts[2]
    if "ALLOW IN" in action_col.upper():
        if rule_may_expose_portal_ports(to_col) and not source_is_safe(from_col):
            bad_rules.append(line.strip())

if bad_rules:
    print("Unsafe or unverified UFW ALLOW IN rule(s) that may expose port 8888 or 8787:", file=sys.stderr)
    for r in bad_rules:
        print(f"  {r}", file=sys.stderr)
    raise SystemExit(1)
PYEOF

  # Prepend WAN IPv4 & IPv6 DENY rules BEFORE existing ALLOW rules (H4)
  for deny_port in 8888 8787; do
    if ! ufw prepend deny in on "$WAN_IFACE" to any port "$deny_port" proto tcp comment "Block WAN to wg-portal ${deny_port}" >/dev/null 2>&1; then
      ufw insert 1 deny in on "$WAN_IFACE" to any port "$deny_port" proto tcp comment "Block WAN to wg-portal ${deny_port}" >/dev/null
    fi
  done

  # Verify WAN DENY rules are present for IPv4 (and IPv6 if IPV6=yes in /etc/default/ufw)
  UFW_AFTER="$(ufw status verbose)"
  UFW_IPV6_ENABLED=false
  if grep -Eq '^\s*IPV6\s*=\s*yes' /etc/default/ufw 2>/dev/null; then
    UFW_IPV6_ENABLED=true
  fi
  python3 - "$UFW_AFTER" "$WAN_IFACE" "$UFW_IPV6_ENABLED" <<'PYEOF'
import re, sys
ufw_out, wan_iface, ipv6_enabled_str = sys.argv[1:4]
ipv6_enabled = ipv6_enabled_str == "true"

for port in ("8888", "8787"):
    v4_re = re.compile(rf"^{port}/tcp\s+on\s+{re.escape(wan_iface)}\s+DENY\s+IN\s+Anywhere\b", re.MULTILINE)
    v6_re = re.compile(rf"^{port}/tcp\s+\(v6\)\s+on\s+{re.escape(wan_iface)}\s+DENY\s+IN\s+Anywhere\s+\(v6\)", re.MULTILINE)
    if not v4_re.search(ufw_out):
        raise SystemExit(f"Failed to verify IPv4 UFW WAN DENY rule for {port}/tcp on {wan_iface}")
    if ipv6_enabled and not v6_re.search(ufw_out):
        raise SystemExit(f"Failed to verify IPv6 UFW WAN DENY rule for {port}/tcp on {wan_iface}")
PYEOF
  ok "Verified prepended WAN (${WAN_IFACE}) DENY rules for ports 8888/8787 (IPv4$([[ "$UFW_IPV6_ENABLED" == true ]] && echo ' + IPv6'))"

  # Permit Traefik's 'frontend' Docker network to reach host.docker.internal:8888
  if [[ -n "$FRONTEND_SUBNET" ]]; then
    ufw allow from "$FRONTEND_SUBNET" to any port 8888 proto tcp comment 'Traefik frontend to wg-portal' >/dev/null
    ok "Allowed Traefik frontend subnet (${FRONTEND_SUBNET}) -> port 8888/tcp in UFW"
  else
    warn "Docker network 'frontend' not found; verify Traefik can reach host.docker.internal:8888."
  fi

  # Ensure persistent host UFW route rules if original config used ufw route allow
  while IFS= read -r target_wan; do
    [[ -n "$target_wan" ]] || continue
    ufw route allow in on "$WG_INTERFACE" out on "$target_wan" >/dev/null
    ok "Ensured persistent host UFW route rule: in on ${WG_INTERFACE} out on ${target_wan}"
  done < <(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print("\n".join(d["ufw_wan_ifaces"] if d["had_ufw_route"] else []))' "$PRE_MIGRATION_JSON")
else
  if [[ "$ALLOW_UNMANAGED_FIREWALL" == false ]]; then
    err "UFW is not active. Because wg-portal binds :8888 in host network mode, port 8888 must be blocked on WAN."
    err "Enable UFW (with default deny incoming) or re-run with --allow-unmanaged-firewall if an external firewall blocks 8888/8787."
    exit 1
  fi
  warn "Proceeding with --allow-unmanaged-firewall: ensure your external firewall blocks 8888/tcp and 8787/tcp on WAN (IPv4 & IPv6)."
fi

# ---------------------------------------------------------------------------
# 5. Prepare directories & write/read .env safely via Python dotenv (no Bash source! - C1, M2)
# ---------------------------------------------------------------------------
mkdir -p "${WG_PORTAL_DIR}/data/wg-staged" "${WG_PORTAL_DIR}/data/wg-validated"
chmod 700 "${WG_PORTAL_DIR}/data" "${WG_PORTAL_DIR}/data/wg-staged" "${WG_PORTAL_DIR}/data/wg-validated"

ENV_FILE="${WG_PORTAL_DIR}/.env"

read_dotenv_json() {
  python3 - "$1" <<'PYEOF'
import json, os, sys
path = sys.argv[1]
env = {}
if os.path.isfile(path):
    with open(path, "r", encoding="utf-8") as f:
        for raw in f:
            line = raw.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            k = k.strip()
            v = v.strip()
            if len(v) >= 2 and v[0] == "'" and v[-1] == "'":
                v = v[1:-1]
            elif len(v) >= 2 and v[0] == '"' and v[-1] == '"':
                v = v[1:-1].replace('\\"', '"').replace('\\\\', '\\')
            env[k] = v
print(json.dumps(env))
PYEOF
}

write_dotenv_atomic() {
  local target="$1"
  python3 - "$target" <<'PYEOF'
import json, os, sys, tempfile

target = sys.argv[1]
data = json.loads(os.environ["DOTENV_PAYLOAD_JSON"])

def quote_dotenv(key: str, val: str) -> str:
    # Reject characters that break single-quoted dotenv or envsubst-into-double-quoted YAML in config.yml
    for forbidden in ("\n", "\r", "'", '"', "\\"):
        if forbidden in val:
            raise ValueError(
                f"Value for {key} contains unsupported character {forbidden!r} for YAML envsubst/dotenv."
            )
    return f"'{val}'"

lines = [
    "# Managed by scripts/migrate-wireguard-to-wg-portal.sh",
    f"WG_PORTAL_ADMIN_USER={quote_dotenv('WG_PORTAL_ADMIN_USER', data['WG_PORTAL_ADMIN_USER'])}",
    f"WG_PORTAL_ADMIN_PASSWORD={quote_dotenv('WG_PORTAL_ADMIN_PASSWORD', data['WG_PORTAL_ADMIN_PASSWORD'])}",
    f"WG_PORTAL_ADMIN_API_TOKEN={quote_dotenv('WG_PORTAL_ADMIN_API_TOKEN', data['WG_PORTAL_ADMIN_API_TOKEN'])}",
    f"WG_PORTAL_DB_ENCRYPTION_PASSPHRASE={quote_dotenv('WG_PORTAL_DB_ENCRYPTION_PASSPHRASE', data['WG_PORTAL_DB_ENCRYPTION_PASSPHRASE'])}",
    "",
    "# Pocket ID OIDC",
    f"WG_PORTAL_OIDC_BASE_URL={quote_dotenv('WG_PORTAL_OIDC_BASE_URL', data['WG_PORTAL_OIDC_BASE_URL'])}",
    f"WG_PORTAL_OIDC_CLIENT_ID={quote_dotenv('WG_PORTAL_OIDC_CLIENT_ID', data['WG_PORTAL_OIDC_CLIENT_ID'])}",
    f"WG_PORTAL_OIDC_CLIENT_SECRET={quote_dotenv('WG_PORTAL_OIDC_CLIENT_SECRET', data['WG_PORTAL_OIDC_CLIENT_SECRET'])}",
    f"WG_PORTAL_OIDC_ADMIN_GROUP_REGEX={quote_dotenv('WG_PORTAL_OIDC_ADMIN_GROUP_REGEX', data['WG_PORTAL_OIDC_ADMIN_GROUP_REGEX'])}",
    "",
]

os.umask(0o077)
fd, tmp_path = tempfile.mkstemp(prefix=".env.tmp.", dir=os.path.dirname(target))
try:
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write("\n".join(lines))
        f.flush()
        os.fsync(f.fileno())
    os.chmod(tmp_path, 0o600)
    os.replace(tmp_path, target)
except Exception:
    try:
        os.unlink(tmp_path)
    except OSError:
        pass
    raise
PYEOF
}

EXISTING_ENV_JSON="$(read_dotenv_json "$ENV_FILE")"
if [[ -f "$ENV_FILE" ]]; then
  chmod 600 "$ENV_FILE"
fi

# Read values via stdin (never argv! - H3)
get_env_val() {
  printf '%s' "$EXISTING_ENV_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin).get(sys.argv[1], ""))' "$1"
}

CUR_ADMIN_USER="$(get_env_val WG_PORTAL_ADMIN_USER)"
CUR_ADMIN_PASS="$(get_env_val WG_PORTAL_ADMIN_PASSWORD)"
CUR_API_TOKEN="$(get_env_val WG_PORTAL_ADMIN_API_TOKEN)"
CUR_DB_PASS="$(get_env_val WG_PORTAL_DB_ENCRYPTION_PASSPHRASE)"
CUR_OIDC_BASE="$(get_env_val WG_PORTAL_OIDC_BASE_URL)"
CUR_OIDC_ID="$(get_env_val WG_PORTAL_OIDC_CLIENT_ID)"
CUR_OIDC_SECRET="$(get_env_val WG_PORTAL_OIDC_CLIENT_SECRET)"
CUR_OIDC_REGEX="$(get_env_val WG_PORTAL_OIDC_ADMIN_GROUP_REGEX)"

# On --resume, refuse to regenerate missing secrets/passphrases for an existing DB (H5)
if [[ "$RESUME" == true ]]; then
  if [[ ! -f "$ENV_FILE" ]]; then
    err "Resume failed: ${ENV_FILE} is missing. Restore the original .env matching data/sqlite.db."
    exit 1
  fi
  for req_pair in \
    "WG_PORTAL_ADMIN_USER:${CUR_ADMIN_USER}" \
    "WG_PORTAL_ADMIN_PASSWORD:${CUR_ADMIN_PASS}" \
    "WG_PORTAL_ADMIN_API_TOKEN:${CUR_API_TOKEN}" \
    "WG_PORTAL_DB_ENCRYPTION_PASSPHRASE:${CUR_DB_PASS}" \
    "WG_PORTAL_OIDC_CLIENT_ID:${CUR_OIDC_ID}" \
    "WG_PORTAL_OIDC_CLIENT_SECRET:${CUR_OIDC_SECRET}"; do
    rkey="${req_pair%%:*}"
    rval="${req_pair#*:}"
    if [[ -z "$rval" ]]; then
      err "Resume failed: ${rkey} is missing in ${ENV_FILE}. Refusing to regenerate credentials for existing DB."
      exit 1
    fi
  done
fi

ADMIN_USER="${CUR_ADMIN_USER:-$ADMIN_USER}"
ADMIN_PASS="${CUR_ADMIN_PASS:-$(openssl rand -base64 24 | tr -dc 'A-Za-z0-9' | head -c 24)}"
API_TOKEN="${CUR_API_TOKEN:-$(openssl rand -hex 32)}"
DB_PASSPHRASE="${CUR_DB_PASS:-$(openssl rand -hex 32)}"
OIDC_BASE_URL="${CUR_OIDC_BASE:-$OIDC_BASE_URL}"
OIDC_CLIENT_ID="${OIDC_CLIENT_ID:-$CUR_OIDC_ID}"
OIDC_CLIENT_SECRET="${OIDC_CLIENT_SECRET:-$CUR_OIDC_SECRET}"
OIDC_ADMIN_GROUP_REGEX="${CUR_OIDC_REGEX:-$OIDC_ADMIN_GROUP_REGEX}"

if [[ -z "$OIDC_CLIENT_ID" || -z "$OIDC_CLIENT_SECRET" ]]; then
  echo ""
  log "Pocket ID OIDC Setup"
  echo "  Create an OIDC client in Pocket ID (${OIDC_BASE_URL}) with callback URL:"
  echo "    ${OIDC_CALLBACK_URL}"
  echo ""

  if [[ ! -t 0 ]]; then
    err "OIDC credentials are required. Pass --oidc-client-id and --oidc-client-secret-file, or run interactively."
    exit 1
  fi

  read -r -p "OIDC Base URL [${OIDC_BASE_URL}]: " input_base_url
  OIDC_BASE_URL="${input_base_url:-$OIDC_BASE_URL}"

  while [[ -z "$OIDC_CLIENT_ID" ]]; do
    read -r -p "Pocket ID Client ID: " OIDC_CLIENT_ID
    [[ -n "$OIDC_CLIENT_ID" ]] || warn "Client ID cannot be empty."
  done

  while [[ -z "$OIDC_CLIENT_SECRET" ]]; do
    read -r -s -p "Pocket ID Client Secret: " OIDC_CLIENT_SECRET
    echo ""
    [[ -n "$OIDC_CLIENT_SECRET" ]] || warn "Client Secret cannot be empty."
  done

  read -r -p "Admin group regex [${OIDC_ADMIN_GROUP_REGEX}]: " input_admin_regex
  OIDC_ADMIN_GROUP_REGEX="${input_admin_regex:-$OIDC_ADMIN_GROUP_REGEX}"
fi

# Reject unchanged .env.example placeholder values (M2)
for pair in \
  "WG_PORTAL_ADMIN_PASSWORD:${ADMIN_PASS}" \
  "WG_PORTAL_ADMIN_API_TOKEN:${API_TOKEN}" \
  "WG_PORTAL_DB_ENCRYPTION_PASSPHRASE:${DB_PASSPHRASE}" \
  "WG_PORTAL_OIDC_CLIENT_ID:${OIDC_CLIENT_ID}" \
  "WG_PORTAL_OIDC_CLIENT_SECRET:${OIDC_CLIENT_SECRET}"; do
  key="${pair%%:*}"
  val="${pair#*:}"
  if [[ "$val" == change-me-* || "$val" == your-pocket-id-* ]]; then
    err "Refusing to use placeholder value for ${key}. Replace placeholder secrets in ${ENV_FILE}."
    exit 1
  fi
done

DOTENV_PAYLOAD_JSON="$(
  WG_PORTAL_ADMIN_USER="$ADMIN_USER" \
  WG_PORTAL_ADMIN_PASSWORD="$ADMIN_PASS" \
  WG_PORTAL_ADMIN_API_TOKEN="$API_TOKEN" \
  WG_PORTAL_DB_ENCRYPTION_PASSPHRASE="$DB_PASSPHRASE" \
  WG_PORTAL_OIDC_BASE_URL="$OIDC_BASE_URL" \
  WG_PORTAL_OIDC_CLIENT_ID="$OIDC_CLIENT_ID" \
  WG_PORTAL_OIDC_CLIENT_SECRET="$OIDC_CLIENT_SECRET" \
  WG_PORTAL_OIDC_ADMIN_GROUP_REGEX="$OIDC_ADMIN_GROUP_REGEX" \
  python3 -c 'import json, os; keys=["WG_PORTAL_ADMIN_USER","WG_PORTAL_ADMIN_PASSWORD","WG_PORTAL_ADMIN_API_TOKEN","WG_PORTAL_DB_ENCRYPTION_PASSPHRASE","WG_PORTAL_OIDC_BASE_URL","WG_PORTAL_OIDC_CLIENT_ID","WG_PORTAL_OIDC_CLIENT_SECRET","WG_PORTAL_OIDC_ADMIN_GROUP_REGEX"]; print(json.dumps({k: os.environ[k] for k in keys}))'
)"

DOTENV_PAYLOAD_JSON="$DOTENV_PAYLOAD_JSON" write_dotenv_atomic "$ENV_FILE"
ok "Wrote ${ENV_FILE} atomically (mode 600, safely quoted for Docker Compose)"

STAGED_CONF="${WG_PORTAL_DIR}/data/wg-staged/${WG_INTERFACE}.conf"
VALIDATED_COPY="${WG_PORTAL_DIR}/data/wg-validated/${WG_INTERFACE}.conf"

# Ensure any pre-existing watcher and running sync service are cleanly stopped before migration (H1)
for unit in "wg-portal-sync-${WG_INTERFACE}.path" "wg-portal-sync-${WG_INTERFACE}.service"; do
  if systemctl is-active --quiet "$unit" 2>/dev/null; then
    log "Stopping existing ${unit} before migration..."
    systemctl stop "$unit"
    if systemctl is-active --quiet "$unit" 2>/dev/null; then
      err "Failed to stop ${unit}; aborting to prevent premature config promotion."
      exit 1
    fi
  fi
done
rm -f "$STAGED_CONF"

# ---------------------------------------------------------------------------
# 6. Start WG-Portal v2.3.1 and wait for live kernel import
# ---------------------------------------------------------------------------
log "Pulling and starting WG-Portal v2.3.1..."
(
  cd "$WG_PORTAL_DIR"
  docker compose pull
  docker compose up -d
)

log "Waiting for WG-Portal API (Basic Auth) and '${WG_INTERFACE}' import (60s wall-clock deadline)..."
DEADLINE=$((SECONDS + 60))
READY=false
while (( SECONDS < DEADLINE )); do
  if WG_PORTAL_API_USER="$ADMIN_USER" WG_PORTAL_API_TOKEN="$API_TOKEN" \
    python3 - "$API_BASE" "$WG_INTERFACE" <<'PYEOF'
import base64, os, sys, urllib.parse, urllib.request
api_base, wg_iface = sys.argv[1:3]
creds = base64.b64encode(f"{os.environ['WG_PORTAL_API_USER']}:{os.environ['WG_PORTAL_API_TOKEN']}".encode()).decode()
req = urllib.request.Request(f"{api_base}/interface/by-id/{urllib.parse.quote(wg_iface, safe='')}")
req.add_header("Authorization", f"Basic {creds}")
req.add_header("Accept", "application/json")
with urllib.request.urlopen(req, timeout=3) as resp:
    raise SystemExit(0 if resp.status == 200 else 1)
PYEOF
  then
    READY=true
    break
  fi
  sleep 1
done

if [[ "$READY" != true ]]; then
  err "WG-Portal did not expose '${WG_INTERFACE}' on ${API_BASE} within 60 seconds."
  err "Live '${WG_INTERFACE}' and '${WG_CONFIG}' were NOT modified."
  err "Check logs: docker compose -f ${WG_PORTAL_DIR}/docker-compose.yml logs"
  exit 1
fi
ok "WG-Portal is UP and imported '${WG_INTERFACE}'"

# ---------------------------------------------------------------------------
# 8. Configure interface (SaveConfig=true, PeerDefNetwork, hooks) & rename peers (C2, C3, H2, H4, L1)
# ---------------------------------------------------------------------------
log "Updating interface defaults, SaveConfig=true, PeerDefNetwork, hooks, and peer names via REST API..."

WG_PORTAL_API_USER="$ADMIN_USER" WG_PORTAL_API_TOKEN="$API_TOKEN" \
python3 - "$API_BASE" "$PRE_MIGRATION_JSON" <<'PYEOF'
import base64
import copy
import ipaddress
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

api_base, pre_raw = sys.argv[1:3]
pre = json.loads(pre_raw)
wg_iface = pre["interface"]

creds = base64.b64encode(
    f"{os.environ['WG_PORTAL_API_USER']}:{os.environ['WG_PORTAL_API_TOKEN']}".encode("utf-8")
).decode("ascii")
auth_header = f"Basic {creds}"

def api_req(method: str, path: str, payload=None):
    url = f"{api_base}{path}"
    data = json.dumps(payload).encode("utf-8") if payload is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Authorization", auth_header)
    req.add_header("Accept", "application/json")
    if data is not None:
        req.add_header("Content-Type", "application/json")
    with urllib.request.urlopen(req, timeout=15) as resp:
        body = resp.read().decode("utf-8")
        return json.loads(body) if body else None

iface_path = f"/interface/by-id/{urllib.parse.quote(wg_iface, safe='')}"
orig_iface = api_req("GET", iface_path)
if not isinstance(orig_iface, dict):
    raise SystemExit("Unexpected interface GET response from WG-Portal API.")

# Verify all expected WG-Portal v2.3.1 v1 fields exist explicitly (L1)
REQUIRED_KEYS = [
    "SaveConfig",
    "PeerDefNetwork",
    "PeerDefEndpoint",
    "PeerDefDns",
    "PeerDefMtu",
    "PeerDefPersistentKeepalive",
    "PeerDefAllowedIPs",
    "DisplayName",
    "PostUp",
    "PreDown",
    "PostDown",
]
missing_keys = [k for k in REQUIRED_KEYS if k not in orig_iface]
if missing_keys:
    raise SystemExit(f"WG-Portal API schema mismatch: missing expected interface keys {missing_keys}")

# Strictly allowlisted non-physical fields only (H4 - never touch Addresses, ListenPort, PrivateKey, Mtu, Disabled)
ALLOWED_MUTATIONS = set(REQUIRED_KEYS)
updated_iface = copy.deepcopy(orig_iface)

updated_iface["DisplayName"] = f"Ionos WireGuard ({wg_iface})"
updated_iface["SaveConfig"] = True                              # C2: enable automatic config persistence
updated_iface["PeerDefNetwork"] = pre["peer_def_networks"]      # C3: exclude /32 host address from peer pool
if pre["default_endpoint"]:
    updated_iface["PeerDefEndpoint"] = pre["default_endpoint"]
if pre["default_dns"]:
    updated_iface["PeerDefDns"] = [pre["default_dns"]]
if pre["mtu"] is not None:
    updated_iface["PeerDefMtu"] = pre["mtu"]
updated_iface["PeerDefPersistentKeepalive"] = 25
updated_iface["PeerDefAllowedIPs"] = ["0.0.0.0/0", "::/0"]
if pre["post_up"]:
    updated_iface["PostUp"] = pre["post_up"]
if pre["pre_down"]:
    updated_iface["PreDown"] = pre["pre_down"]
if pre["post_down"]:
    updated_iface["PostDown"] = pre["post_down"]

# Enforce allowlist before sending PUT (H4)
changed_keys = {k for k in set(orig_iface) | set(updated_iface) if orig_iface.get(k) != updated_iface.get(k)}
disallowed = changed_keys - ALLOWED_MUTATIONS
if disallowed:
    raise SystemExit(f"Refusing interface PUT: unexpected physical/non-allowlisted fields changed: {sorted(disallowed)}")

api_req("PUT", iface_path, updated_iface)

# Re-GET and assert persistence & allocation settings took effect (C2, C3, H2)
verified_iface = api_req("GET", iface_path)
if verified_iface.get("SaveConfig") is not True:
    raise SystemExit("Verification failed: SaveConfig is not True after interface PUT.")
if verified_iface.get("PeerDefNetwork") != pre["peer_def_networks"]:
    raise SystemExit(
        f"Verification failed: PeerDefNetwork={verified_iface.get('PeerDefNetwork')} != {pre['peer_def_networks']}"
    )
if pre["post_up"] and verified_iface.get("PostUp") != pre["post_up"]:
    raise SystemExit("Verification failed: PostUp was not persisted on interface.")
print(f"  Verified interface SaveConfig=True, PeerDefNetwork={verified_iface['PeerDefNetwork']}")

# Verify prospective next peer IP allocation is inside PeerDefNetwork and collision-free
prepared_peer = api_req("GET", f"/peer/prepare/{urllib.parse.quote(wg_iface, safe='')}")
prep_addrs = prepared_peer.get("Addresses") or []
alloc_nets = [ipaddress.ip_network(c, strict=False) for c in pre["peer_def_networks"]]
server_ips = {ipaddress.ip_interface(a).ip for a in pre["addresses"]}
peer_nets = [
    ipaddress.ip_network(cidr, strict=False)
    for p in pre["peers"]
    for cidr in p["allowed_ips"]
]

if not prep_addrs:
    raise SystemExit("Verification failed: /peer/prepare returned no prospective Addresses.")
for pa in prep_addrs:
    ip_obj = ipaddress.ip_interface(pa).ip
    if not any(ip_obj.version == n.version and ip_obj in n for n in alloc_nets):
        raise SystemExit(
            f"Verification failed: prospective peer IP {ip_obj} is outside PeerDefNetwork {pre['peer_def_networks']}!"
        )
    if ip_obj in server_ips:
        raise SystemExit(f"Verification failed: prospective peer IP {ip_obj} collides with server address!")
    for pnet in peer_nets:
        if ip_obj.version == pnet.version and ip_obj in pnet:
            raise SystemExit(f"Verification failed: prospective peer IP {ip_obj} collides with existing peer range {pnet}!")
print(f"  Verified prospective new peer allocation is in-pool and collision-free: {prep_addrs}")

# Rename imported peers strictly and verify persisted names via re-GET
name_by_pubkey = {p["public_key"]: p["name"] for p in pre["peers"] if p["public_key"] and p["name"]}
remote_peers = api_req("GET", f"/peer/by-interface/{urllib.parse.quote(wg_iface, safe='')}") or []

remote_pubkeys = {p.get("PublicKey") or p.get("Identifier") for p in remote_peers if isinstance(p, dict)}
expected_pubkeys = set(pre["kernel_peers"].keys())
if remote_pubkeys != expected_pubkeys:
    raise SystemExit(
        f"Verification failed: WG-Portal peer set ({len(remote_pubkeys)}) != kernel peer set ({len(expected_pubkeys)})."
    )

for peer in remote_peers:
    pubkey = peer.get("PublicKey") or peer.get("Identifier") or ""
    peer_id = peer.get("Identifier") or pubkey
    desired_name = name_by_pubkey.get(pubkey)
    if not desired_name:
        continue
    if "DisplayName" not in peer:
        raise SystemExit("WG-Portal peer schema mismatch: missing DisplayName field.")
    if peer.get("DisplayName") == desired_name:
        continue
    peer["DisplayName"] = desired_name
    api_req("PUT", f"/peer/by-id/{urllib.parse.quote(peer_id, safe='')}", peer)

# Re-GET peers and verify every renamed peer actually persisted
verified_peers = api_req("GET", f"/peer/by-interface/{urllib.parse.quote(wg_iface, safe='')}") or []
verified_by_pk = {(p.get("PublicKey") or p.get("Identifier")): p for p in verified_peers if isinstance(p, dict)}
renamed = 0
for pubkey, desired_name in name_by_pubkey.items():
    vp = verified_by_pk.get(pubkey)
    if not vp or vp.get("DisplayName") != desired_name:
        actual = vp.get("DisplayName") if vp else "(missing)"
        raise SystemExit(
            f"Verification failed: peer {pubkey[:16]}... DisplayName='{actual}', expected '{desired_name}'."
        )
    renamed += 1

print(f"  Verified all {len(verified_peers)} peers in WG-Portal (verified persisted names: {renamed})")
PYEOF

# ---------------------------------------------------------------------------
# 8. Wait for fresh staged config, verify full invariants BEFORE promotion, promote, & enable watcher
# ---------------------------------------------------------------------------
log "Waiting for WG-Portal to write fresh staged config ${STAGED_CONF}..."
STAGED_DEADLINE=$((SECONDS + 20))
while (( SECONDS < STAGED_DEADLINE )); do
  if [[ -s "$STAGED_CONF" ]]; then
    break
  fi
  sleep 1
done

if [[ ! -s "$STAGED_CONF" ]]; then
  err "WG-Portal did not write a fresh ${STAGED_CONF} within 20s even though SaveConfig=true."
  err "Live '${WG_INTERFACE}' and original '${WG_CONFIG}' were NOT modified."
  exit 1
fi

verify_config_invariants() {
  local conf_file="$1"
  local require_mode_and_no_saveconfig="$2"

  python3 - "$WG_INTERFACE" "$conf_file" "$require_mode_and_no_saveconfig" "$PRE_MIGRATION_JSON" <<'PYEOF'
import hashlib
import ipaddress
import json
import os
import stat
import subprocess
import sys

wg_iface, conf_path, strict_promoted_str, pre_raw = sys.argv[1:5]
strict_promoted = strict_promoted_str == "true"
pre = json.loads(pre_raw)

def sha256_or_none(val: str) -> str:
    if not val or val == "(none)":
        return ""
    return hashlib.sha256(val.encode("utf-8")).hexdigest()

def normalize_cidrs(raw: str) -> list[str]:
    out = []
    for part in raw.split(","):
        p = part.strip()
        if not p or p == "(none)":
            continue
        out.append(str(ipaddress.ip_network(p, strict=False)))
    return sorted(out)

def normalize_addrs(addrs: list[str]) -> list[str]:
    out = []
    for a in addrs:
        for p in a.split(","):
            s = p.strip()
            if s:
                out.append(str(ipaddress.ip_interface(s)))
    return sorted(set(out))

def normalize_hook(val: str) -> str:
    return "; ".join([seg.strip() for seg in val.split(";") if seg.strip()])

def derive_pubkey(privkey: str) -> str:
    return subprocess.check_output(["wg", "pubkey"], input=privkey.strip() + "\n", text=True).strip()

# 1. Verify post-migration live kernel matches pre-migration kernel (keys, port, peers, addrs, MTU)
dump_out = subprocess.check_output(["wg", "show", wg_iface, "dump"], text=True)
dump_lines = [ln for ln in dump_out.splitlines() if ln.strip()]
iface_cols = dump_lines[0].split("\t")
post_pubkey, post_port = iface_cols[1], int(iface_cols[2])
post_kernel_peers = {}
for ln in dump_lines[1:]:
    cols = ln.split("\t")
    post_kernel_peers[cols[0]] = {
        "psk_sha256": sha256_or_none(cols[1]),
        "allowed_ips": normalize_cidrs(cols[3]),
    }

if post_pubkey != pre["server_pubkey"]:
    raise SystemExit("INVARIANT FAILURE: live kernel server PublicKey changed!")
if post_port != pre["listen_port"]:
    raise SystemExit(f"INVARIANT FAILURE: live kernel ListenPort changed ({pre['listen_port']} -> {post_port})!")
if post_kernel_peers != pre["kernel_peers"]:
    raise SystemExit("INVARIANT FAILURE: live kernel peers/PSKs/AllowedIPs changed during migration!")

if pre["live_addresses"] or pre["live_mtu"] is not None:
    ip_out = subprocess.check_output(["ip", "-j", "addr", "show", "dev", wg_iface], text=True)
    ip_info = json.loads(ip_out)
    post_live_addrs = sorted(
        f"{ai['local']}/{ai['prefixlen']}"
        for ai in ip_info[0].get("addr_info", [])
        if ai.get("local") and ai.get("prefixlen") is not None
    )
    post_live_mtu = ip_info[0].get("mtu")
    if pre["live_addresses"] and post_live_addrs != pre["live_addresses"]:
        raise SystemExit(f"INVARIANT FAILURE: live addresses changed ({pre['live_addresses']} -> {post_live_addrs})!")
    if pre["live_mtu"] is not None and post_live_mtu != pre["live_mtu"]:
        raise SystemExit(f"INVARIANT FAILURE: live MTU changed ({pre['live_mtu']} -> {post_live_mtu})!")

# 2. Parse candidate/promoted config and assert full boot invariants (H6)
if strict_promoted:
    st = os.stat(conf_path)
    if stat.S_IMODE(st.st_mode) != 0o600:
        raise SystemExit(f"INVARIANT FAILURE: {conf_path} mode is {oct(stat.S_IMODE(st.st_mode))}, expected 0600")

section = None
conf_priv = ""
conf_port = None
conf_mtu = None
conf_addrs = []
conf_postup = []
conf_predown = []
conf_postdown = []
conf_has_saveconfig = False
conf_peers = {}
cur_peer = None

with open(conf_path, "r", encoding="utf-8") as f:
    for raw in f:
        s = raw.strip()
        if not s or s.startswith("#"):
            continue
        if s.startswith("[") and s.endswith("]"):
            if cur_peer and cur_peer["pk"]:
                conf_peers[cur_peer["pk"]] = {
                    "psk_sha256": cur_peer["psk"],
                    "allowed_ips": cur_peer["allowed"],
                }
            section = s[1:-1].strip().lower()
            cur_peer = {"pk": "", "psk": "", "allowed": []} if section == "peer" else None
            continue
        if "=" not in s:
            continue
        k, v = [p.strip() for p in s.split("=", 1)]
        kl = k.lower()
        if section == "interface":
            if kl == "privatekey":
                conf_priv = v
            elif kl == "listenport":
                conf_port = int(v)
            elif kl == "mtu":
                conf_mtu = int(v)
            elif kl == "address":
                conf_addrs.append(v)
            elif kl == "postup" and v:
                conf_postup.append(v)
            elif kl == "predown" and v:
                conf_predown.append(v)
            elif kl == "postdown" and v:
                conf_postdown.append(v)
            elif kl == "saveconfig":
                conf_has_saveconfig = True
        elif section == "peer" and cur_peer is not None:
            if kl == "publickey":
                cur_peer["pk"] = v
            elif kl == "presharedkey":
                cur_peer["psk"] = sha256_or_none(v)
            elif kl == "allowedips":
                cur_peer["allowed"] = normalize_cidrs(v)

if cur_peer and cur_peer["pk"]:
    conf_peers[cur_peer["pk"]] = {
        "psk_sha256": cur_peer["psk"],
        "allowed_ips": cur_peer["allowed"],
    }

if not conf_priv or derive_pubkey(conf_priv) != pre["server_pubkey"]:
    raise SystemExit(f"INVARIANT FAILURE: {conf_path} server key does not match live kernel!")
if conf_port != pre["listen_port"]:
    raise SystemExit(f"INVARIANT FAILURE: {conf_path} ListenPort mismatch ({conf_port} != {pre['listen_port']})!")
if normalize_addrs(conf_addrs) != normalize_addrs(pre["addresses"]):
    raise SystemExit(
        f"INVARIANT FAILURE: {conf_path} Address mismatch ({normalize_addrs(conf_addrs)} != {normalize_addrs(pre['addresses'])})!"
    )
if pre["mtu"] is not None:
    if conf_mtu != pre["mtu"]:
        raise SystemExit(f"INVARIANT FAILURE: {conf_path} MTU mismatch ({conf_mtu} != {pre['mtu']})!")
elif conf_mtu is not None and conf_mtu != pre["live_mtu"]:
    raise SystemExit(
        f"INVARIANT FAILURE: {conf_path} unexpected MTU ({conf_mtu}, expected omitted or live MTU {pre['live_mtu']})!"
    )
if conf_peers != pre["kernel_peers"]:
    raise SystemExit(f"INVARIANT FAILURE: {conf_path} peers/PSKs/AllowedIPs do not match live kernel!")

# Unconditional hook comparisons (including when expected hook is empty - H6)
expected_postup = normalize_hook(pre["post_up"])
actual_postup = normalize_hook("; ".join(conf_postup))
if actual_postup != expected_postup:
    raise SystemExit(f"INVARIANT FAILURE: {conf_path} PostUp mismatch:\n  expected: {expected_postup!r}\n  actual:   {actual_postup!r}")

expected_predown = normalize_hook(pre["pre_down"])
actual_predown = normalize_hook("; ".join(conf_predown))
if actual_predown != expected_predown:
    raise SystemExit(f"INVARIANT FAILURE: {conf_path} PreDown mismatch:\n  expected: {expected_predown!r}\n  actual:   {actual_predown!r}")

expected_postdown = normalize_hook(pre["post_down"])
actual_postdown = normalize_hook("; ".join(conf_postdown))
if actual_postdown != expected_postdown:
    raise SystemExit(f"INVARIANT FAILURE: {conf_path} PostDown mismatch:\n  expected: {expected_postdown!r}\n  actual:   {actual_postdown!r}")

if strict_promoted and conf_has_saveconfig:
    raise SystemExit(f"INVARIANT FAILURE: {conf_path} still contains SaveConfig directive!")

print(
    f"  Verified {conf_path}: {len(conf_peers)} peers, server key, addresses, MTU, PostUp/PreDown/PostDown, and live kernel match."
)
PYEOF
}

# Capture a single private immutable snapshot so invariant validation and promotion
# operate on the exact same bytes (eliminating TOCTOU race with WG-Portal writes - H1)
STAGED_SNAPSHOT="$(mktemp "${WG_PORTAL_DIR}/data/.staged-snap.XXXXXX")"
trap 'rm -f "$STAGED_SNAPSHOT"' EXIT
install -m 600 "$STAGED_CONF" "$STAGED_SNAPSHOT"

log "Verifying full invariants on immutable staged snapshot BEFORE touching ${WG_CONFIG}..."
verify_config_invariants "$STAGED_SNAPSHOT" "false"

log "Validating (wg-quick strip + disposable netns) and atomically promoting snapshot -> ${WG_CONFIG}..."
"$SYNC_SCRIPT" "$STAGED_SNAPSHOT" "$WG_CONFIG" "$VALIDATED_COPY"
rm -f "$STAGED_SNAPSHOT"
trap - EXIT
ok "Atomically promoted validated boot config to ${WG_CONFIG} (mode 600)"

log "Re-verifying full post-promotion invariants on ${WG_CONFIG} and live kernel..."
verify_config_invariants "$WG_CONFIG" "true"

# Ensure wg-quick@<iface>.service is enabled for Docker-independent boot
if ! systemctl is-enabled "wg-quick@${WG_INTERFACE}" >/dev/null 2>&1; then
  systemctl enable "wg-quick@${WG_INTERFACE}" >/dev/null
  ok "Enabled wg-quick@${WG_INTERFACE}.service for Docker-independent boot"
else
  ok "wg-quick@${WG_INTERFACE}.service remains enabled for Docker-independent boot"
fi

# Install and enable the ongoing systemd watcher ONLY AFTER initial validation & promotion succeeded (H1)
log "Installing ongoing atomic sync watcher (wg-portal-sync-${WG_INTERFACE}.path)..."
cat > "/etc/systemd/system/wg-portal-sync-${WG_INTERFACE}.service" <<EOF
[Unit]
Description=Validate and atomically promote WG-Portal staged config for ${WG_INTERFACE}

[Service]
Type=oneshot
ExecStart="${SYNC_SCRIPT}" "${STAGED_CONF}" "${WG_CONFIG}" "${VALIDATED_COPY}"
EOF

cat > "/etc/systemd/system/wg-portal-sync-${WG_INTERFACE}.path" <<EOF
[Unit]
Description=Watch WG-Portal staged WireGuard config for ${WG_INTERFACE}

[Path]
PathChanged=${STAGED_CONF}
MakeDirectory=yes

[Install]
WantedBy=multi-user.target
EOF

chmod 644 "/etc/systemd/system/wg-portal-sync-${WG_INTERFACE}.service" "/etc/systemd/system/wg-portal-sync-${WG_INTERFACE}.path"
systemctl daemon-reload
systemctl enable --now "wg-portal-sync-${WG_INTERFACE}.path" >/dev/null
ok "Enabled wg-portal-sync-${WG_INTERFACE}.path for ongoing atomic syncs"

ok "All migration invariants passed!"

if [[ "$TEST_SANDBOX" == true ]]; then
  PROD_WG0_AFTER="$(snapshot_prod_wg0)"
  if [[ "$PROD_WG0_BEFORE" != "$PROD_WG0_AFTER" ]]; then
    err "INVARIANT FAILURE: production wg0 fingerprint changed during test sandbox (${PROD_WG0_BEFORE} -> ${PROD_WG0_AFTER})!"
    exit 1
  fi
  ok "Verified production wg0 and /etc/wireguard/wg0.conf are 100% untouched!"
fi

# ---------------------------------------------------------------------------
# 9. Summary
# ---------------------------------------------------------------------------
cat <<EOF

========================================================================
  WG-Portal v2.3.1 Migration Complete$([[ "$TEST_SANDBOX" == true ]] && echo ' (TEST SANDBOX)')
========================================================================
  Web UI (over VPN):   https://wg.ionos.lr-projects.de
  Break-glass tunnel:  ssh -L 8888:127.0.0.1:8888 <ionos-non-vpn-host>
  OIDC SSO:            ${OIDC_BASE_URL} (callback: ${OIDC_CALLBACK_URL})
  Break-glass admin:   ${ADMIN_USER} (password in ${ENV_FILE})
  Boot ownership:      systemd wg-quick@${WG_INTERFACE} (Docker-independent)
  Atomic sync unit:    wg-portal-sync-${WG_INTERFACE}.path
  Promoted host conf:  ${WG_CONFIG}
  Original backup:     ${BACKUP_CONF}
EOF

if [[ "$TEST_SANDBOX" == true ]]; then
  cat <<EOF
  Test client conf:    ${TEST_CLIENT_CONF}

  Sandbox test checklist:
    1. Import ${TEST_CLIENT_CONF} on a phone/laptop and confirm handshake on ${TEST_PORT}/udp.
    2. Sign in to https://wg.ionos.lr-projects.de with Pocket ID and add/revoke a peer on '${WG_INTERFACE}'.
    3. Confirm /etc/wireguard/${WG_INTERFACE}.conf updates automatically without dropping active tunnels.
    4. When done testing, clean up sandbox (keeps .env, leaves wg0 untouched) and migrate wg0:
         sudo $0 --cleanup-test-sandbox --test-interface ${TEST_INTERFACE} --test-port ${TEST_PORT}
         sudo $0 --dry-run
         sudo $0
========================================================================
EOF
  if command -v qrencode >/dev/null 2>&1 && [[ -f "$TEST_CLIENT_CONF" ]]; then
    echo ""
    log "QR code for ${TEST_CLIENT_CONF}:"
    qrencode -t ansiutf8 < "$TEST_CLIENT_CONF"
  fi
else
  cat <<EOF

  Next steps:
    1. Ensure DNS for wg.ionos.lr-projects.de points to Ionos (Traefik auto-reloaded).
    2. Test a Pocket ID login and confirm admin vs non-admin group mapping.
    3. Non-disruptive management rollback (keeps live ${WG_INTERFACE} & SSH up):
         sudo systemctl disable --now wg-portal-sync-${WG_INTERFACE}.path
         cd ${WG_PORTAL_DIR} && docker compose down
       (Only reconcile peers with:
         sudo bash -c 'wg syncconf ${WG_INTERFACE} <(wg-quick strip ${WG_CONFIG})'
        if needed; reserve a full wg-quick restart for Ionos console-assisted recovery.)
========================================================================
EOF
fi
