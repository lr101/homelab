#!/bin/sh
set -eu

shared="$HOME/.agents/skills"
# Keep existing user files and provider-managed directories intact.
link_entry() {
    target="$2/${1##*/}"
    if [ ! -e "$target" ] && [ ! -L "$target" ]; then
        ln -s "$1" "$target"
    fi
}

# Codex, Cursor, OpenCode, FX and Muse read the shared directory directly.
for dir in "$HOME/.claude/skills" "$HOME/.pi/agent/skills" \
           "$HOME/.kiro/skills" "$HOME/.gemini/skills" \
           "$HOME/.gemini/antigravity/skills"; do
    mkdir -p "$dir"
    [ ! "$dir" -ef "$shared" ] || continue
    link_entry "$shared/.pstack" "$dir"
    for file in "$shared"/*/SKILL.md; do
        [ -f "$file" ] || continue
        link_entry "${file%/*}" "$dir"
    done
done

mkdir -p "$HOME/.claude/agents"
for agent in "$shared"/.pstack/agents/*.md; do
    link_entry "$agent" "$HOME/.claude/agents"
done
