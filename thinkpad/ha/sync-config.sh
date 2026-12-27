#!/usr/bin/env bash
# Sync Home Assistant YAML configuration from https://github.com/lr101/ha-config
# into ./config without touching local runtime state (secrets.yaml, .storage/,
# custom_components/, etc.). Validates config inside the running homeassistant
# container and automatically rolls back on failure.
set -euo pipefail

HA_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${REPO_ROOT:-/srv/homelab}"
HA_CONFIG_REPO="${HA_CONFIG_REPO:-https://github.com/lr101/ha-config.git}"
HA_CONFIG_BRANCH="${HA_CONFIG_BRANCH:-main}"
HA_CONTAINER="${HA_CONTAINER:-homeassistant}"

CLONE_DIR="${HA_DIR}/ha-config"
TARGET_DIR="${HA_DIR}/config"
MANIFEST_FILE="${HA_DIR}/.ha-config-managed-files"
CHANGED_MARKER="${HA_DIR}/.ha-config-changed"

if [ "${1:-}" = "--post-deploy" ]; then
  if [ -f "$CHANGED_MARKER" ]; then
    rm -f "$CHANGED_MARKER"
    echo "Home Assistant config changed: restarting ${HA_CONTAINER} container..."
    docker restart "$HA_CONTAINER"
  else
    echo "No Home Assistant config changes detected; skipping ${HA_CONTAINER} restart."
  fi
  exit 0
fi

if [ -d "$REPO_ROOT" ]; then
  REPO_USER="$(stat -Lc %U "$REPO_ROOT")"
  REPO_GROUP="$(stat -Lc %G "$REPO_ROOT")"
else
  REPO_USER="$(stat -Lc %U "$HA_DIR")"
  REPO_GROUP="$(stat -Lc %G "$HA_DIR")"
fi

run_as_repo_user() {
  if [ "$(id -un)" = "$REPO_USER" ]; then
    "$@"
  else
    runuser -u "$REPO_USER" -- "$@"
  fi
}

fix_owner() {
  if [ "$(id -u)" -eq 0 ]; then
    chown "$REPO_USER:$REPO_GROUP" "$1"
  fi
}

rm -f "$CHANGED_MARKER"

if [ ! -d "$TARGET_DIR" ]; then
  mkdir -p "$TARGET_DIR"
  fix_owner "$TARGET_DIR"
fi

echo "Syncing Home Assistant config from ${HA_CONFIG_REPO} (${HA_CONFIG_BRANCH})..."
if [ ! -d "$CLONE_DIR/.git" ]; then
  run_as_repo_user git clone --branch "$HA_CONFIG_BRANCH" "$HA_CONFIG_REPO" "$CLONE_DIR"
else
  run_as_repo_user git -C "$CLONE_DIR" fetch origin "$HA_CONFIG_BRANCH"
  run_as_repo_user git -C "$CLONE_DIR" checkout "$HA_CONFIG_BRANCH"
  run_as_repo_user git -C "$CLONE_DIR" pull --ff-only origin "$HA_CONFIG_BRANCH"
fi

BACKUP_DIR="$(mktemp -d)"
trap 'rm -rf "$BACKUP_DIR"' EXIT
BACKUP_PREV="${BACKUP_DIR}/prev"
CREATED_LIST="${BACKUP_DIR}/created.list"
NEW_MANIFEST="${BACKUP_DIR}/new.manifest"
mkdir -p "$BACKUP_PREV"
: > "$CREATED_LIST"
: > "$NEW_MANIFEST"

rollback() {
  echo "Rolling back Home Assistant config changes..." >&2
  if [ -d "$BACKUP_PREV" ]; then
    while IFS= read -r -d '' prev_file; do
      rel="${prev_file#${BACKUP_PREV}/}"
      mkdir -p "$(dirname "${TARGET_DIR}/${rel}")"
      cp -a "$prev_file" "${TARGET_DIR}/${rel}"
    done < <(find "$BACKUP_PREV" -type f -print0)
  fi
  if [ -s "$CREATED_LIST" ]; then
    while IFS= read -r rel; do
      [ -n "$rel" ] && rm -f "${TARGET_DIR}/${rel}"
    done < "$CREATED_LIST"
  fi
  rm -f "$CHANGED_MARKER"
}

is_meta_file() {
  local rel="$1"
  case "$rel" in
    .gitignore|.gitattributes|README.md|AGENTS.md|LICENSE|LICENSE.*|.github/*|.git/*)
      return 0
      ;;
  esac
  return 1
}

is_forbidden_secret_file() {
  local rel="$1"
  local base
  base="$(basename "$rel")"
  case "$base" in
    secrets.yaml|*secret*.yaml|.env|*.env)
      return 0
      ;;
  esac
  return 1
}

declare -A NEW_FILES=()
CHANGED=0

while IFS= read -r -d '' rel; do
  [ -z "$rel" ] && continue

  if [[ "$rel" == /* || "$rel" == *".."* ]]; then
    echo "ERROR: Refusing unsafe path in ha-config: $rel" >&2
    exit 1
  fi

  if is_meta_file "$rel"; then
    continue
  fi

  if is_forbidden_secret_file "$rel"; then
    echo "ERROR: Refusing to sync secret file committed in ha-config: $rel" >&2
    echo "Remove $rel from ha-config; secrets must remain only on ThinkPad." >&2
    exit 1
  fi

  NEW_FILES["$rel"]=1
  printf '%s\n' "$rel" >> "$NEW_MANIFEST"
done < <(run_as_repo_user git -C "$CLONE_DIR" ls-files -z)

LC_ALL=C sort -o "$NEW_MANIFEST" "$NEW_MANIFEST"

# Copy new/updated files
while IFS= read -r rel; do
  [ -z "$rel" ] && continue
  src="${CLONE_DIR}/${rel}"
  dst="${TARGET_DIR}/${rel}"

  if [ ! -f "$dst" ] || ! cmp -s "$src" "$dst"; then
    if [ -e "$dst" ]; then
      mkdir -p "${BACKUP_PREV}/$(dirname "$rel")"
      cp -a "$dst" "${BACKUP_PREV}/${rel}"
      echo "  updated: ${rel}"
    else
      printf '%s\n' "$rel" >> "$CREATED_LIST"
      echo "  added:   ${rel}"
    fi
    dst_dir="$(dirname "$dst")"
    if [ ! -d "$dst_dir" ]; then
      mkdir -p "$dst_dir"
      fix_owner "$dst_dir"
    fi
    cp "$src" "$dst"
    fix_owner "$dst"
    CHANGED=1
  fi
done < "$NEW_MANIFEST"

# Remove files previously managed by ha-config that were deleted from the repo
if [ -f "$MANIFEST_FILE" ]; then
  while IFS= read -r old_rel; do
    [ -z "$old_rel" ] && continue
    if [ -z "${NEW_FILES[$old_rel]+x}" ]; then
      dst="${TARGET_DIR}/${old_rel}"
      if [ -f "$dst" ]; then
        mkdir -p "${BACKUP_PREV}/$(dirname "$old_rel")"
        cp -a "$dst" "${BACKUP_PREV}/${old_rel}"
        rm -f "$dst"
        echo "  removed: ${old_rel}"
        CHANGED=1
      fi
    fi
  done < "$MANIFEST_FILE"
fi

# Validate config inside running Home Assistant container before committing
if [ "$CHANGED" -eq 1 ] && [ "${SKIP_HA_CHECK_CONFIG:-0}" != "1" ]; then
  if [ "$(docker inspect -f '{{.State.Running}}' "$HA_CONTAINER" 2>/dev/null || echo false)" = "true" ]; then
    echo "Validating Home Assistant configuration via hass --script check_config..."
    if ! docker exec "$HA_CONTAINER" hass --script check_config --config /config; then
      echo "ERROR: Home Assistant configuration check failed!" >&2
      rollback
      exit 1
    fi
    echo "Configuration check passed."
  else
    echo "Container ${HA_CONTAINER} is not running; skipping live check_config."
  fi
fi

cp "$NEW_MANIFEST" "$MANIFEST_FILE"
fix_owner "$MANIFEST_FILE"

if [ "$CHANGED" -eq 1 ]; then
  touch "$CHANGED_MARKER"
  fix_owner "$CHANGED_MARKER"
  echo "Home Assistant config synced with changes."
else
  echo "Home Assistant config is already up to date."
fi
