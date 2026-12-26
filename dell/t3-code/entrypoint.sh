#!/bin/sh
set -eu

# Chrome's sandbox cannot run as root. Only initialize the system service here;
# bootstrap scripts, credentials, T3, and its agents run as node below.
if [ "$(id -u)" = 0 ]; then
    if ! pg_isready -q -h 127.0.0.1 -p 5432; then
        cluster="$(pg_lsclusters --no-header | awk 'NR == 1 { print $1 ":" $2 }')"
        version="${cluster%%:*}"
        name="${cluster#*:}"

        if [ -z "$version" ] || [ "$version" = "$name" ]; then
            echo "No PostgreSQL cluster found" >&2
            exit 1
        fi

        pg_ctlcluster --skip-systemctl-redirect "$version" "$name" start
        pg_isready -h 127.0.0.1 -p 5432
    fi
    exec setpriv --reuid=node --regid=node --init-groups \
        env HOME=/home/node USER=node LOGNAME=node "$0" "$@"
fi

if [ "${T3CODE_SERVER_BROWSER_SANDBOX:-1}" = 0 ]; then
    echo "Chrome sandboxing must remain enabled; remove T3CODE_SERVER_BROWSER_SANDBOX=0" >&2
    exit 1
fi

# setpriv runs T3 as node with HOME=/home/node. Keep persisted state and tools writable by
# that user; see README.md for the one-time bind-mount migration.
for directory in "$HOME/.t3" "$HOME/.codex" "$HOME/.codex_p" /workspace /opt/mise; do
    if [ ! -w "$directory" ]; then
        echo "$directory must be writable by $(id -un); follow the README migration" >&2
        exit 1
    fi
done

# Targets of the image's ~/.local/bin and ~/.cache/antigravity symlinks, so an
# Antigravity install survives recreating the container.
mkdir -p "$HOME/.t3/tools/antigravity/bin" "$HOME/.t3/tools/antigravity/cache"

if [ -f /workspace/bootstrap-codex.sh ]; then
    /workspace/bootstrap-codex.sh
fi
if [ -f "$HOME/.agents/skills/.pstack/link-harnesses.sh" ]; then
    sh "$HOME/.agents/skills/.pstack/link-harnesses.sh"
fi
# A token is optional (e.g. a second user's instance); without one, skip gh's
# credential helper instead of failing startup.
if [ -n "${GH_TOKEN:-}${GITHUB_TOKEN:-}" ]; then
    gh auth setup-git
fi

# Give Claude and both Codex profiles the tools of the apps container (../family-apps). Other settings stay as they are,
# and a failure here never keeps T3 from starting. Codex hides APPS_URL from MCP servers unless it is passed on.
if [ -n "${APPS_URL:-}" ]; then
    apps_mcp="$HOME/.agents/skills/deploy-app/scripts/mcp_server.py"
    timeout 20 claude mcp add --scope user family-apps -e "APPS_URL=$APPS_URL" -- python3 "$apps_mcp" >/dev/null 2>&1 || true
    for profile in "$HOME/.codex" "$HOME/.codex_p"; do
        CODEX_HOME="$profile" timeout 20 codex mcp add family-apps --env "APPS_URL=$APPS_URL" -- python3 "$apps_mcp" \
            >/dev/null 2>&1 || echo "Could not add the family-apps MCP server to $profile" >&2
    done
fi

# Register the komodo-ops MCP server when scoped ai-operator credentials are configured.
komodo_mcp="$HOME/.agents/skills/komodo-ops/scripts/mcp_server.py"
if [ -n "${KOMODO_API_KEY:-}" ] && [ -n "${KOMODO_API_SECRET:-}" ] && [ -f "$komodo_mcp" ]; then
    komodo_addr="${KOMODO_ADDRESS:-https://komodo.medion.lr-projects.de}"
    timeout 20 claude mcp add --scope user komodo-ops \
        -e "KOMODO_ADDRESS=$komodo_addr" \
        -e "KOMODO_API_KEY=$KOMODO_API_KEY" \
        -e "KOMODO_API_SECRET=$KOMODO_API_SECRET" \
        -- python3 "$komodo_mcp" >/dev/null 2>&1 || true
    for profile in "$HOME/.codex" "$HOME/.codex_p"; do
        CODEX_HOME="$profile" timeout 20 codex mcp add komodo-ops \
            --env "KOMODO_ADDRESS=$komodo_addr" \
            --env "KOMODO_API_KEY=$KOMODO_API_KEY" \
            --env "KOMODO_API_SECRET=$KOMODO_API_SECRET" \
            -- python3 "$komodo_mcp" \
            >/dev/null 2>&1 || echo "Could not add the komodo-ops MCP server to $profile" >&2
    done
fi

exec "$@"
