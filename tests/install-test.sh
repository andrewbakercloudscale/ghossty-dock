#!/usr/bin/env bash

# Tests the install.sh step that edits ~/.claude/settings.json, against
# throwaway home folders: it must work on a new Mac and beside settings you
# already have, and a second run must change nothing. Pass another install.sh
# to test that one, such as the one in a release zip.

SCRIPT_NAME=$(basename "$0")
ROOT=$(cd "$(dirname "$0")/.." && pwd)
INSTALLER="$ROOT/install.sh"
PASSED=0
FAILED=0

function usage() {
    cat <<EOM

Tests install.sh's settings step. Exits non-zero on any failure.

usage: ${SCRIPT_NAME} [install.sh]

EOM
    exit 1
}

function main() {
    case "$1" in
    -h | --help) usage ;;
    ?*) INSTALLER="$1" ;;
    esac
    TMP=$(mktemp -d) || exit 1
    trap 'rm -rf "$TMP"' EXIT
    bash -n "$INSTALLER"
    check "install.sh parses" "$?" 0

    run_hooks "$TMP/new"
    check "new Mac: succeeds" "$?" 0
    check "new Mac: every event hooked" "$(query new '[.hooks[][] | select(any(.hooks[]; .command | endswith("ghostty-dock-hook")))] | length')" 8
    check "new Mac: screen gate" "$(query new '[.hooks.PreToolUse[] | select(any(.hooks[]; .command | endswith("ghostty-dock-screen-gate")))] | length')" 2
    check "new Mac: repo guard" "$(query new '[.hooks.PreToolUse[] | select(any(.hooks[]; .command | endswith("ghostty-dock-repo-guard")))] | length')" 1
    check "new Mac: tui" "$(query new .tui)" default

    mkdir -p "$TMP/used/.claude"
    echo '{"model":"opus","tui":"fullscreen","hooks":{"Stop":[{"matcher":"","hooks":[{"type":"command","command":"mine"}]}]}}' >"$TMP/used/.claude/settings.json"
    run_hooks "$TMP/used"
    check "own settings: succeeds" "$?" 0
    check "own settings: kept" "$(query used '[.model, .tui, .hooks.Stop[0].hooks[0].command, (.hooks.Stop | length)] | join(" ")')" "opus fullscreen mine 2"
    cp "$TMP/used/.claude/settings.json" "$TMP/first.json"
    run_hooks "$TMP/used"
    cmp -s "$TMP/first.json" "$TMP/used/.claude/settings.json"
    check "second run changes nothing" "$?" 0

    mkdir -p "$TMP/cx/.codex"
    echo '{"hooks":{"Stop":[{"matcher":"","hooks":[{"type":"command","command":"mine"}]}]}}' >"$TMP/cx/.codex/hooks.json"
    run_codex "$TMP/cx"
    check "codex: succeeds" "$?" 0
    check "codex: every event hooked" "$(jq -r '[.hooks[][] | select(any(.hooks[]; .command | endswith("ghostty-dock-hook --codex")))] | length' "$TMP/cx/.codex/hooks.json")" 7
    check "codex: own hook kept" "$(jq -r '.hooks.Stop[0].hooks[0].command' "$TMP/cx/.codex/hooks.json")" mine
    check "codex: wrong-tab check on edits" "$(jq -r '[.hooks.PreToolUse[] | select(.hooks[0].command | endswith("ghostty-dock-repo-guard")) | .matcher] | join(",")' "$TMP/cx/.codex/hooks.json")" "Bash|apply_patch"
    check "codex: screen gate and context" "$(jq -r '[.hooks[][].hooks[].command | select(test("ghostty-dock-(screen-gate|context)$"))] | length' "$TMP/cx/.codex/hooks.json")" 2
    check "codex: browser knows its tab" "$(grep -A3 '^\[mcp_servers.dock-browser\]' "$TMP/cx/.codex/config.toml" | grep -c 'GHOSTTY_DOCK_SURFACE')" 1
    cp "$TMP/cx/.codex/config.toml" "$TMP/cx-config.toml"
    cp "$TMP/cx/.codex/hooks.json" "$TMP/cx-first.json"
    run_codex "$TMP/cx"
    cmp -s "$TMP/cx-first.json" "$TMP/cx/.codex/hooks.json"
    check "codex: second run changes nothing" "$?" 0
    cmp -s "$TMP/cx-config.toml" "$TMP/cx/.codex/config.toml"
    check "codex: config.toml untouched second time" "$?" 0
    printf '[mcp_servers.dock-browser]\ncommand = "x"\n\n[other]\nk = 1\n' >"$TMP/cx/.codex/config.toml"
    run_codex "$TMP/cx"
    check "codex: own browser entry gets env_vars" "$(sed -n 2p "$TMP/cx/.codex/config.toml" | cut -c1-8)" env_vars
    echo 'not json' >"$TMP/cx/.codex/hooks.json"
    run_codex "$TMP/cx"
    check "codex: bad JSON left alone" "$(cat "$TMP/cx/.codex/hooks.json")" "not json"
    mkdir -p "$TMP/nocx"
    PATH=/usr/bin:/bin run_codex "$TMP/nocx"
    [ ! -e "$TMP/nocx/.codex" ]
    check "codex: no Codex, no folder" "$?" 0

    echo "$PASSED passed, $FAILED failed"
    [ "$FAILED" -eq 0 ]
}

function run_hooks() {
    mkdir -p "$1" && HOME="$1" bash -c 'source "$1" && install_hooks' _ "$INSTALLER" >"$TMP/log" 2>&1 ||
        { cat "$TMP/log" >&2; return 1; }
}

function run_codex() {
    mkdir -p "$1" && HOME="$1" CODEX_HOME= bash -c 'source "$1" && install_codex_hooks' _ "$INSTALLER" >"$TMP/log" 2>&1 ||
        { cat "$TMP/log" >&2; return 1; }
}

function query() {
    jq -r "$2" "$TMP/$1/.claude/settings.json" 2>&1
}

function check() {
    local name=$1 got=$2 want=$3
    if [ "$got" = "$want" ]; then
        echo "PASS $name"
        PASSED=$((PASSED + 1))
    else
        echo "FAIL $name: got '$got', want '$want'"
        FAILED=$((FAILED + 1))
    fi
}

main "$@"
