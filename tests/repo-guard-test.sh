#!/usr/bin/env bash

# Tests bin/ghostty-dock-repo-guard: work in the session's own repo, a repo
# inside it, or no repo goes through; a different repo is stopped once per
# session; a session started outside a repo, the off switch and a terminal
# not in Ghostty Dock are never checked. Uses repos made in a temp folder.

SCRIPT_NAME=$(basename "$0")
ROOT=$(cd "$(dirname "$0")/.." && pwd)
GUARD="$ROOT/bin/ghostty-dock-repo-guard"
PASSED=0
FAILED=0

function usage() {
    cat <<EOM

Tests the wrong-tab repo guard hook. Exits non-zero on any failure.

usage: ${SCRIPT_NAME}

EOM
    exit 1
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

# Runs the guard for session $1 started in $2, tool $3 with input $4.
# Prints "deny" or "allow".
function run() {
    local out
    out=$(jq -cn --arg sid "$1" --arg cwd "$2" --arg tool "$3" --argjson input "$4" \
        '{session_id: $sid, cwd: $cwd, tool_name: $tool, tool_input: $input}' |
        GHOSTTY_DOCK_STATE="$TMP/state" GHOSTTY_DOCK_SURFACE=${SURFACE-1} GHOSTTY_DOCK_HOLD= CLAUDE_PROJECT_DIR="$2" HOME="$TMP/home" "$GUARD")
    if [ "$(jq -r '.hookSpecificOutput.permissionDecision // empty' <<<"$out" 2>/dev/null)" = deny ]; then
        echo deny
    else
        echo allow
    fi
}

function main() {
    [ $# -eq 0 ] || usage
    TMP=$(mktemp -d)
    trap 'rm -rf "$TMP"' EXIT
    local code="$TMP/home/code"
    mkdir -p "$code/app/.git" "$code/app/src" "$code/app/vendor/lib/.git" "$code/other/.git" "$code/other/src" "$TMP/state" "$TMP/scratch" "$TMP/opt/brew/.git" "$TMP/home/.oh-my-zsh/.git" "$TMP/home/Library/Thing/.git"
    echo "gitdir: /x" >"$code/worktree-file"; mkdir -p "$code/wt" && mv "$code/worktree-file" "$code/wt/.git"

    check "own repo file" "$(run s1 "$code/app" Edit "{\"file_path\":\"$code/app/src/a.swift\"}")" allow
    check "relative path" "$(run s1 "$code/app" Read '{"file_path":"src/a.swift"}')" allow
    check "nested repo inside" "$(run s1 "$code/app" Edit "{\"file_path\":\"$code/app/vendor/lib/x.c\"}")" allow
    check "no repo (/tmp-like)" "$(run s1 "$code/app" Write "{\"file_path\":\"$TMP/scratch/n.txt\"}")" allow
    check "grep without path" "$(run s1 "$code/app" Grep '{"pattern":"x"}')" allow
    check "other repo stopped" "$(run s1 "$code/app" Edit "{\"file_path\":\"$code/other/src/b.js\"}")" deny
    check "other repo then goes" "$(run s1 "$code/app" Edit "{\"file_path\":\"$code/other/src/b.js\"}")" allow
    check "new file in other repo" "$(run s2 "$code/app" Write "{\"file_path\":\"$code/other/new/c.js\"}")" deny
    check "bash cd other repo" "$(run s3 "$code/app" Bash "{\"command\":\"cd $code/other && git status\"}")" deny
    check "bash relative ../other" "$(run s4 "$code/app" Bash '{"command":"ls ../other/src"}')" deny
    check "bash ~ path" "$(run s5 "$code/app" Bash '{"command":"cat ~/code/other/src/b.js"}')" deny
    check "bash quoted path" "$(run s6 "$code/app" Bash "{\"command\":\"sed -n 1p \\\"$code/other/src/b.js\\\"\"}")" deny
    check "bash own and system paths" "$(run s7 "$code/app" Bash "{\"command\":\"/usr/bin/grep -r x $code/app/src > /tmp/o.txt\"}")" allow
    check "bash url is not a path" "$(run s7 "$code/app" Bash '{"command":"curl -s https://example.com/other/x"}')" allow
    check "tool repo outside home" "$(run s14 "$code/app" Bash "{\"command\":\"$TMP/opt/brew/bin/x && ls $TMP/opt/brew\"}")" allow
    check "hidden folder repo" "$(run s15 "$code/app" Bash '{"command":"cat ~/.oh-my-zsh/x.zsh"}')" allow
    check "Library repo" "$(run s16 "$code/app" Read '{"file_path":"~/Library/Thing/a"}')" allow
    check "codex patch own repo" "$(run s17 "$code/app" apply_patch '{"command":"*** Begin Patch\n*** Add File: src/n.swift\n+x\n*** End Patch"}')" allow
    check "codex patch other repo" "$(run s18 "$code/app" apply_patch "{\"command\":\"*** Begin Patch\\n*** Update File: $code/other/src/b.js\\n+x\\n*** End Patch\"}")" deny
    check "worktree .git file" "$(run s8 "$code/app" Read "{\"file_path\":\"$code/wt/f\"}")" deny
    check "nested session, outer repo" "$(run s9 "$code/app/vendor/lib" Read "{\"file_path\":\"$code/app/src/a.swift\"}")" deny
    check "root session never checked" "$(run s10 "$code" Edit "{\"file_path\":\"$code/other/src/b.js\"}")" allow
    touch "$TMP/state/repo-guard-off"
    check "off switch" "$(run s11 "$code/app" Edit "{\"file_path\":\"$code/other/src/b.js\"}")" allow
    rm "$TMP/state/repo-guard-off"
    check "outside Ghostty Dock" "$(SURFACE= run s12 "$code/app" Edit "{\"file_path\":\"$code/other/src/b.js\"}")" allow
    check "bad json lets it run" "$(echo nope | GHOSTTY_DOCK_STATE="$TMP/state" GHOSTTY_DOCK_SURFACE=1 "$GUARD"; echo "rc=$?")" "rc=0"
    local why
    why=$(jq -cn --arg c "$code/app" --arg f "$code/other/x" '{session_id:"s13",cwd:$c,tool_name:"Read",tool_input:{file_path:$f}}' |
        GHOSTTY_DOCK_STATE="$TMP/state" GHOSTTY_DOCK_SURFACE=1 CLAUDE_PROJECT_DIR="$code/app" HOME="$TMP/home" "$GUARD" |
        jq -r .hookSpecificOutput.permissionDecisionReason)
    check "reason names both repos" "$([[ "$why" == *"in the app repo"*"different repo, other"* ]] && echo yes)" yes

    echo "$PASSED passed, $FAILED failed"
    [ "$FAILED" -eq 0 ]
}

main "$@"
