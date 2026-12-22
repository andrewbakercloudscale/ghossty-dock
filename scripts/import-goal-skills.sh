#!/bin/bash
# Copies the skills Goals offers into Resources/goals/skills, each from its
# repo at the commit pinned below, with its licence beside it. Read every
# script before changing a pin: thousands of Macs run them.
#
#     scripts/import-goal-skills.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/Resources/goals/skills"

# name  repo  commit  path of the skill in the repo
PINS=(
    "ios-simulator-skill https://github.com/conorluddy/ios-simulator-skill 86fb9ba90a438bd2ee7ab640165bd77da396d941 ios-simulator-skill/skills/ios-simulator-skill"
    "android-emulator-skill https://github.com/fluxxion82/android-emulator-skill 7c52454b28e10d26173b096156ca3a481ddd7952 android-emulator-skill/skills/android-emulator-skill"
)

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$OUT"
for pin in "${PINS[@]}"; do
    read -r name repo commit path <<<"$pin"
    git -C "$tmp" init -q "$name"
    git -C "$tmp/$name" fetch -q --depth 1 "$repo" "$commit"
    git -C "$tmp/$name" checkout -q FETCH_HEAD
    rm -rf "${OUT:?}/$name"
    cp -R "$tmp/$name/$path" "$OUT/$name"
    cp "$tmp/$name/LICENSE.md" "$OUT/$name/LICENSE.md"
    # Codex's manifest: Claude Code doesn't read it.
    rm -rf "$OUT/$name/agents"
    find "$OUT/$name" \( -name __pycache__ -o -name .DS_Store \) -prune -exec rm -rf {} +
    printf '%s @ %s\n' "$repo" "$commit" >"$OUT/$name/.source"
    echo "$name: $(find "$OUT/$name" -type f | wc -l | tr -d ' ') files"
done
