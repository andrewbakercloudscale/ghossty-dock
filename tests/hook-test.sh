#!/usr/bin/env bash

# Drives bin/ghostty-dock-hook through a session's life with fake hook JSON
# and checks the state file after each step. No Claude, no Ghostty.

SCRIPT_NAME=$(basename "$0")
ROOT=$(cd "$(dirname "$0")/.." && pwd)
HOOK="$ROOT/bin/ghostty-dock-hook"
PASSED=0
FAILED=0
HOOK_ARGS=()

function usage() {
    cat <<EOM

Tests the Ghostty Dock Claude Code hook. Exits non-zero on any failure.

usage: ${SCRIPT_NAME}

EOM
    exit 1
}

function main() {
    case "${1:-}" in
    -h | --help) usage ;;
    esac
    command -v jq >/dev/null || { echo "jq is required" >&2; exit 1; }

    local state
    state=$(mktemp -d)
    trap 'rm -rf "$state"' EXIT
    export GHOSTTY_DOCK_STATE="$state"
    # A ghostty pid above any pid_max, so no real process (one that is not
    # Ghostty Dock would make the hook drop the Dock ids).
    export GHOSTTY_DOCK_TEST_LINEAGE="111 4999999 ttys009"
    unset DOCK_TAB_ID GHOSTTY_DOCK_SURFACE

    local f="$state/sessions/tty-ttys009.json"

    fire '{"hook_event_name":"SessionStart","session_id":"s1","cwd":"/x/my-proj","source":"startup"}'
    check "start is idle" "$f" '.status' "idle"
    check "name from folder" "$f" '.name' "my-proj"
    HOME=/x/my-proj/ fire '{"hook_event_name":"SessionStart","session_id":"s1","cwd":"/x/my-proj","source":"startup"}'
    check "the home folder is called Home" "$f" '.name' "Home"
    fire '{"hook_event_name":"SessionStart","session_id":"s1","cwd":"/x/my-proj","source":"startup"}'
    check "pids recorded" "$f" '"\(.claude_pid) \(.ghostty_pid) \(.tty)"' "111 4999999 ttys009"
    if [[ $OSTYPE == linux* ]]; then
        # Yours alone even before the app first runs (umask 077 in the hook).
        local modes
        modes="$(stat -c %a "$state/sessions") $(stat -c %a "$f")"
        if [ "$modes" = "700 600" ]; then pass "sessions folder 0700, files 0600"; else fail "sessions folder 0700, files 0600 (got '$modes')"; fi
    fi

    fire '{"hook_event_name":"UserPromptSubmit","session_id":"s1","cwd":"/x/my-proj"}'
    check "prompt is running" "$f" '.status' "running"
    local since
    since=$(jq -r .since "$f")

    fire '{"hook_event_name":"PreToolUse","session_id":"s1","cwd":"/x/my-proj/sub","tool_name":"Bash"}'
    check "tool keeps running" "$f" '.status' "running"
    check "since kept while status unchanged" "$f" '.since|tostring' "$since"
    check "project sticks when Claude cds" "$f" '.name' "my-proj"

    fire '{"hook_event_name":"PreToolUse","session_id":"s1","cwd":"/x/my-proj","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which database?"}]}}'
    check "question is waiting" "$f" '.status' "waiting"
    check "question text is the prompt" "$f" '.prompt' "Which database?"
    check "a question with no options cannot be answered from the sidebar" "$f" '.ask' "null"

    fire '{"hook_event_name":"PreToolUse","session_id":"s1","cwd":"/x/my-proj","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which database?","options":[{"label":"Postgres"},{"label":"SQLite"}]}]}}'
    check "one single-choice question offers its options" "$f" '.ask|"\(.kind) \(.options|join(","))"' "question Postgres,SQLite"
    fire '{"hook_event_name":"Notification","session_id":"s1","cwd":"/x/my-proj","notification_type":"permission_prompt","message":"Claude needs your permission to use AskUserQuestion"}'
    check "its permission notification keeps the question" "$f" '.ask.kind' "question"
    check "and the question text" "$f" '.prompt' "Which database?"
    fire '{"hook_event_name":"PreToolUse","session_id":"s1","cwd":"/x/my-proj","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which?","multiSelect":true,"options":[{"label":"A"}]}]}}'
    check "a multi-select question is left to the tab" "$f" '.ask' "null"

    fire '{"hook_event_name":"PostToolUse","session_id":"s1","cwd":"/x/my-proj","tool_name":"AskUserQuestion"}'
    check "answer resumes running" "$f" '.status' "running"
    check "running has no prompt" "$f" '.prompt' "null"

    local transcript="$state/t.jsonl"
    printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"text","text":"hi"},{"type":"tool_use","name":"Bash","input":{"command":"npm test\necho done"}}]}}' >"$transcript"
    fire '{"hook_event_name":"Notification","session_id":"s1","cwd":"/x/my-proj","notification_type":"permission_prompt","message":"Claude needs your permission to use Bash","transcript_path":"'"$transcript"'"}'
    check "permission prompt is waiting" "$f" '.status' "waiting"
    check "permission prompt names the tool call" "$f" '.prompt' "Allow Bash: npm test"
    check "permission prompt can be answered" "$f" '.ask.kind' "permission"
    fire '{"hook_event_name":"Notification","session_id":"s1","cwd":"/x/my-proj","notification_type":"permission_prompt","message":"Claude needs your permission to use Bash"}'
    check "permission prompt without a transcript says what Claude said" "$f" '.prompt' "Claude needs your permission to use Bash"

    fire '{"hook_event_name":"Stop","session_id":"s1","cwd":"/x/my-proj"}'
    check "stop is done" "$f" '.status' "done"

    fire '{"hook_event_name":"UserPromptSubmit","session_id":"s1","cwd":"/x/my-proj","prompt":"again"}'
    fire '{"hook_event_name":"StopFailure","session_id":"s1","cwd":"/x/my-proj","error":"server_error"}'
    check "a turn ended by an API error is done" "$f" '.status' "done"

    fire '{"hook_event_name":"Notification","session_id":"s1","cwd":"/x/my-proj","notification_type":"idle_prompt","message":"Claude is waiting for your input"}'
    check "idle reminder changes nothing" "$f" '.status' "done"

    local created
    created=$(jq -r .created "$f")
    fire '{"hook_event_name":"SessionEnd","session_id":"s1","cwd":"/x/my-proj","reason":"clear"}'
    check "clear keeps the row" "$f" '.status' "done"
    fire '{"hook_event_name":"SessionStart","session_id":"s2","cwd":"/x/my-proj","source":"clear"}'
    check "new session after clear is idle" "$f" '.status' "idle"
    check "row keeps its place after clear" "$f" '.created|tostring' "$created"

    fire '{"hook_event_name":"SessionEnd","session_id":"s2","cwd":"/x/my-proj","reason":"prompt_input_exit"}'
    if [ -e "$f" ]; then fail "exit removes the row"; else pass "exit removes the row"; fi

    DOCK_TAB_ID="abc-123" fire '{"hook_event_name":"UserPromptSubmit","session_id":"s3","cwd":"/y/other"}'
    check "dock tab id is the key" "$state/sessions/tab-abc-123.json" '.dock_tab_id' "abc-123"

    GHOSTTY_DOCK_SURFACE="0A1B-2C3D" DOCK_TAB_ID="abc-123" fire '{"hook_event_name":"UserPromptSubmit","session_id":"s5","cwd":"/y/other"}'
    check "surface id beats dock tab id" "$state/sessions/srf-0A1B-2C3D.json" '.status' "running"

    # A stock Ghostty (here: this shell) started from a Dock tab inherits its ids.
    GHOSTTY_DOCK_TEST_LINEAGE="333 $$ ttys008" GHOSTTY_DOCK_SURFACE="0A1B-2C3D" DOCK_TAB_ID="abc-123" \
        fire '{"hook_event_name":"Stop","session_id":"s6","cwd":"/w/undocked"}'
    check "ids inherited outside Ghostty Dock are ignored" "$state/sessions/tty-ttys008.json" '.name' "undocked"
    check "inherited ids leave the Dock row alone" "$state/sessions/srf-0A1B-2C3D.json" '.status' "running"

    # Reattached by a restart: the holder names the tab it is in now.
    mkdir -p "$state/hold" && echo "NEW-SURF" >"$state/hold/abc123.surface"
    GHOSTTY_DOCK_TEST_LINEAGE="444 - ttys007" GHOSTTY_DOCK_HOLD="abc123" GHOSTTY_DOCK_SURFACE="OLD-SURF" \
        fire '{"hook_event_name":"UserPromptSubmit","session_id":"s7","cwd":"/h/held"}'
    check "a held session writes to the tab it is reattached to" "$state/sessions/srf-NEW-SURF.json" '.name' "held"

    GHOSTTY_DOCK_TEST_LINEAGE="- - -" fire '{"hook_event_name":"Stop","session_id":"s4","cwd":"/z"}'
    check "no terminal falls back to session id" "$state/sessions/sid-s4.json" '.status' "done"

    GHOSTTY_DOCK_TEST_LINEAGE="headless - -" GHOSTTY_DOCK_SURFACE="0A1B-2C3D" \
        fire '{"hook_event_name":"SessionStart","session_id":"headless-1","cwd":"/elsewhere"}'
    if grep -q 'headless-1' "$state"/sessions/*.json 2>/dev/null; then
        fail "a headless claude -p leaves the tab's row alone"
    else
        pass "a headless claude -p leaves the tab's row alone"
    fi

    # A claude with no terminal: macOS ps says "??", Linux ps "?". A fake ps
    # (first on PATH) answers for the real process walk.
    local fakebin="$state/fakebin"
    mkdir -p "$fakebin"
    cat >"$fakebin/ps" <<'PS'
#!/usr/bin/env bash
case "$*" in
*"ppid=,tty=,etime=,comm="*) echo "1 ? 00:05 claude" ;;
*"args="*) echo "claude" ;;
esac
PS
    chmod +x "$fakebin/ps"
    (
        unset GHOSTTY_DOCK_TEST_LINEAGE
        PATH="$fakebin:$PATH" fire '{"hook_event_name":"Stop","session_id":"s8","cwd":"/n/notty"}'
    )
    check "no tty (ps says ?) falls back to session id" "$state/sessions/sid-s8.json" '.tty' "null"

    if [ "$(uname -s)" != Darwin ]; then
        # Linux: the app is still called ghostty; Ghostty Dock's binary lies
        # under a ghostty-dock folder, which /proc/<pid>/exe shows.
        mkdir -p "$state/ghostty-dock/bin"
        cp "$(command -v sleep)" "$state/ghostty-dock/bin/ghostty"
        "$state/ghostty-dock/bin/ghostty" 30 >/dev/null 2>&1 &
        local dock_pid=$!
        GHOSTTY_DOCK_TEST_LINEAGE="555 $dock_pid pts/9" GHOSTTY_DOCK_SURFACE="LNX-SURF" \
            fire '{"hook_event_name":"UserPromptSubmit","session_id":"s9","cwd":"/l/linux"}'
        check "Linux: a ghostty under a ghostty-dock folder keeps the ids" "$state/sessions/srf-LNX-SURF.json" '.name' "linux"
        kill "$dock_pid" 2>/dev/null
        wait "$dock_pid" 2>/dev/null
    fi

    nested_cases

    local out
    out=$(echo 'not json' | "$HOOK"; echo "rc=$?")
    if [ "$out" = "rc=0" ]; then pass "bad input is silent and exits 0"; else fail "bad input is silent and exits 0 (got: $out)"; fi

    codex_cases "$state"

    echo "${PASSED} passed, ${FAILED} failed"
    [ "$FAILED" -eq 0 ] || exit 1
}

# Codex CLI's hook JSON (~/.codex/hooks.json), through --codex.
function codex_cases() {
    local state="$1"
    local f="$state/sessions/tty-ttys010.json"
    local GHOSTTY_DOCK_TEST_LINEAGE="222 4999999 ttys010"
    HOOK_ARGS=(--codex)
    fire '{"hook_event_name":"SessionStart","session_id":"c1","cwd":"/x/cx","source":"startup","model":"gpt-5"}'
    check "codex: start is idle" "$f" '.status' "idle"
    check "codex: row says codex" "$f" '.agent' "codex"
    check "codex: codex pid recorded" "$f" '.claude_pid' "222"
    fire '{"hook_event_name":"UserPromptSubmit","session_id":"c1","cwd":"/x/cx","prompt":"hi","turn_id":"t1"}'
    check "codex: prompt is running" "$f" '.status' "running"
    fire '{"hook_event_name":"PermissionRequest","session_id":"c1","cwd":"/x/cx","turn_id":"t1","tool_name":"Bash","tool_input":{"command":"rm -rf build\nls"}}'
    check "codex: approval is waiting" "$f" '.status' "waiting"
    check "codex: approval names the command" "$f" '.prompt' "Allow Bash: rm -rf build"
    check "codex: approval gets Allow and Deny" "$f" '.ask.kind' "permission"
    fire '{"hook_event_name":"PostToolUse","session_id":"c1","cwd":"/x/cx","turn_id":"t1","tool_name":"Bash"}'
    check "codex: after the tool, running" "$f" '.status' "running"
    fire '{"hook_event_name":"Stop","session_id":"c1","cwd":"/x/cx","turn_id":"t1","stop_hook_active":false}'
    check "codex: stop is done" "$f" '.status' "done"
    fire '{"hook_event_name":"UserPromptSubmit","session_id":"c1","cwd":"/x/cx","prompt":"more"}'
    fire '{"hook_event_name":"Interrupt","session_id":"c1","cwd":"/x/cx","turn_id":"t2"}'
    check "codex: Esc mid-turn is idle" "$f" '.status' "idle"
    fire '{"hook_event_name":"SessionStart","session_id":"c1","cwd":"/x/cx","source":"compact"}'
    check "codex: compaction keeps the status" "$f" '.status' "idle"
    fire '{"hook_event_name":"SessionEnd","session_id":"c1","cwd":"/x/cx","reason":"other"}'
    if [ ! -e "$f" ]; then pass "codex: end removes the row's file"; else fail "codex: end removes the row's file"; fi
    HOOK_ARGS=()
}

# A claude a tab's claude runs (a Bash tool's `claude plugin install`) is
# not the tab's session. A fake ps gives the process tree:
# 30 bash -> 20 claude -> 10 Ghostty Dock, and 31 bash -> 21 zsh -> 10.
function nested_cases() {
    local bin
    bin=$(mktemp -d)
    cat >"$bin/ps" <<'EOF'
#!/bin/bash
for a in "$@"; do p="$a"; done
case "$p" in
30) echo "20 bash" ;; 20) echo "10 /Users/x/.local/bin/claude" ;;
31) echo "21 bash" ;; 21) echo "10 -zsh" ;;
10) echo "1 /Applications/Ghostty Dock.app/Contents/MacOS/Ghostty Dock" ;;
*) exit 1 ;;
esac
EOF
    chmod +x "$bin/ps"
    local got
    got=$(PATH="$bin:$PATH" bash -c 'source "$1"; AGENT=claude; nested_agent 30 && echo nested || echo top; nested_agent 31 && echo nested || echo top' _ "$HOOK")
    if [ "$got" = $'nested\ntop' ]; then
        pass "a claude run by the tab's claude is not the tab's session"
    else
        fail "a claude run by the tab's claude is not the tab's session (got: $got)"
    fi
    rm -rf "$bin"
}

function fire() {
    local out
    out=$(printf '%s' "$1" | GHOSTTY_DOCK_TEST_LINEAGE="$GHOSTTY_DOCK_TEST_LINEAGE" "$HOOK" "${HOOK_ARGS[@]}")
    [ -z "$out" ] || fail "hook printed output: $out"
}

function check() {
    local name="$1"
    local file="$2"
    local filter="$3"
    local want="$4"
    local got
    got=$(jq -r "$filter" "$file" 2>/dev/null)
    if [ "$got" = "$want" ]; then pass "$name"; else fail "$name (want '$want', got '$got')"; fi
}

function pass() {
    PASSED=$((PASSED + 1))
    echo "  ok   $1"
}

function fail() {
    FAILED=$((FAILED + 1))
    echo "  FAIL $1" >&2
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
    exit 0
fi
