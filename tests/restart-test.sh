#!/usr/bin/env bash

# Tests how scripts/restart-dock.sh puts tabs back after a restart: that the
# terminals of a split tab come back as splits of one tab, from the app's
# layout.json, and the rest a tab each. Stand-ins for the opener and the
# holder; no Ghostty, no Claude.

SCRIPT_NAME=$(basename "$0")
ROOT=$(cd "$(dirname "$0")/.." && pwd)
PASSED=0
FAILED=0

function usage() {
    cat <<EOM

Tests the split layout a restart puts back. Exits non-zero on any failure.

usage: ${SCRIPT_NAME}

EOM
    exit 1
}

function main() {
    case "${1:-}" in
    -h | --help) usage ;;
    esac
    command -v jq >/dev/null || { echo "jq is required" >&2; exit 1; }

    local tmp
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    setup "$tmp"
    # shellcheck source=../scripts/restart-dock.sh
    source "$ROOT/scripts/restart-dock.sh"
    LOG="$tmp/log"

    test_plan "$tmp"
    test_open "$tmp"
    test_split_fails "$tmp"
    test_items "$tmp"
    test_foreign_saved "$tmp"
    test_ended "$tmp"
    test_helpers
    test_codex "$tmp"

    echo "$PASSED passed, $FAILED failed"
    [ "$FAILED" -eq 0 ]
}

# A home with a stand-in opener, which logs each call to $CALLS and prints
# a new terminal id ("new-<n>").
function setup() {
    export HOME="$1/home"
    export CALLS="$1/calls"
    export GHOSTTY_DOCK_HOLD_BIN="$1/hold"
    mkdir -p "$HOME/.local/bin" "$HOME/.local/state/ghostty-dock/hold" "$HOME/.local/state/ghostty-dock/sessions"
    cat >"$HOME/.local/bin/ghostty-dock-open" <<'SH'
#!/usr/bin/env bash
if [ "$1" = --batch ]; then
    while IFS=$'\t' read -r cmd folder; do echo "tab $cmd" >>"$CALLS"; done
    exit 0
fi
split="" dir="" cmd=""
while [ $# -gt 1 ]; do
    case $1 in
    --split) split=$2; shift ;;
    --direction) dir=$2; shift ;;
    --command) cmd=$2; shift ;;
    esac
    shift
done
n=$(($(wc -l <"$CALLS" 2>/dev/null || echo 0) + 1))
if [ -n "$split" ]; then echo "split $split $dir $cmd" >>"$CALLS"; else echo "tab $cmd" >>"$CALLS"; fi
echo "new-$n"
SH
    chmod +x "$HOME/.local/bin/ghostty-dock-open"
    printf '#!/bin/sh\nprintf "h1\\t11\\t0\\t%%s\\t5\\nh2\\t12\\t1\\t%%s\\t6\\n" "$HOME" "$HOME"\n' >"$GHOSTTY_DOCK_HOLD_BIN"
    chmod +x "$GHOSTTY_DOCK_HOLD_BIN"
}

# A | (B / C), and D alone in a tab (not recorded: no splits).
function layout() {
    echo '{"tabs":[{"d":"right","l":{"s":"A"},"r":{"d":"down","l":{"s":"B"},"r":{"s":"C"}}}]}' >"$1"
}

function test_plan() {
    local file="$1/layout.json"
    layout "$file"
    expect "a split tab is its first terminal, then each split beside the one it was split from" \
        "$(layout_plan "$file" A B C)" $'tab A\nsplit B A right\nsplit C B down'
    expect "a terminal gone is left out of its tab" \
        "$(layout_plan "$file" A C)" $'tab A\nsplit C A right'
    expect "a tab with one terminal left is a plain tab" "$(layout_plan "$file" C)" "tab C"
    expect "terminals in no split tab are not listed" "$(layout_plan "$file" D)" ""
    expect "no layout file, no plan" "$(layout_plan "$1/none.json" A B)" ""
}

function test_open() {
    local file="$1/layout.json"
    layout "$file"
    rm -f "$CALLS"
    open_items "$file" <<<$'A\t'"$HOME"$'\tcmd-a\nB\t'"$HOME"$'\tcmd-b\nC\t'"$HOME"$'\tcmd-c\nD\t'"$HOME"$'\tcmd-d\n-\t'"$HOME"$'\tcmd-x' >/dev/null
    expect "the split tab comes back as one tab, split as before, and the rest a tab each" \
        "$(cat "$CALLS")" $'tab cmd-a\nsplit new-1 right cmd-b\nsplit new-2 down cmd-c\ntab cmd-d\ntab cmd-x'
}

function test_split_fails() {
    local file="$1/bad.json"
    echo '{"tabs":[{"d":"right","l":{"s":"A"},"r":{"s":"B"}}]}' >"$file"
    # A stand-in in front of the stand-in, failing every split.
    local opener="$HOME/.local/bin/ghostty-dock-open"
    mv "$opener" "$opener.real"
    printf '#!/usr/bin/env bash\ncase "$*" in *--split*) exit 1 ;; esac\nexec "%s" "$@"\n' "$opener.real" >"$opener"
    chmod +x "$opener"
    rm -f "$CALLS"
    open_items "$file" <<<$'A\t'"$HOME"$'\tcmd-a\nB\t'"$HOME"$'\tcmd-b' >/dev/null
    mv "$opener.real" "$opener"
    expect "a split that fails opens a tab instead" "$(cat "$CALLS")" $'tab cmd-a\ntab cmd-b'
}

function test_items() {
    local state="$HOME/.local/state/ghostty-dock"
    echo "SURF-1" >"$state/hold/h1.surface"
    expect "a detached holder is reattached in the terminal it was in" \
        "$(held_items)" "SURF-1"$'\t'"$HOME"$'\t'"'$GHOSTTY_DOCK_HOLD_BIN' attach h1"
    echo '{"session_id":"sid-1"}' >"$state/sessions/srf-OLD.json"
    touch -t 202001010000 "$state/sessions/srf-OLD.json"
    echo '{"session_id":"sid-1"}' >"$state/sessions/srf-NEW.json"
    expect "a session's terminal is the last it was in" "$(session_surface sid-1)" "NEW"
    expect "a session never seen has no terminal" "$(session_surface sid-2)" ""
}

# A saved list another app instance wrote (copied from another Mac) is
# reopened by --save, not written over; one this instance wrote is not.
function test_foreign_saved() {
    local reopened="$1/reopened"
    rm -f "$reopened"
    # Stand-ins: an app that is running with nothing open, a restore setting.
    app_pid() { echo $$; }
    open_sessions() { :; }
    backfill_status() { :; }
    conditions() { echo test; }
    reopen_all() { echo "$1" >>"$reopened"; }
    restore_enabled() { true; }
    printf '%s\tsid-old\t--flag\n' "$HOME" >"$SAVED"
    echo "999 elsewhere" >"$SAVED_BY"
    save
    expect "a list another app wrote is reopened" "$(cat "$reopened" 2>/dev/null)" "$HOME"$'\t'"sid-old"$'\t'"--flag"
    expect "then this app's own list replaces it" "$(cat "$SAVED")" ""
    expect "and is marked as this app's" "$(cat "$SAVED_BY")" "$$ $(LC_ALL=C ps -o lstart= -p $$)"
    rm -f "$reopened"
    printf '%s\tsid-mine\t\n' "$HOME" >"$SAVED"
    save
    expect "this app's own list is not reopened" "$(cat "$reopened" 2>/dev/null)" ""
    printf '%s\tsid-old\t\n' "$HOME" >"$SAVED"
    echo "999 elsewhere" >"$SAVED_BY"
    restore_enabled() { false; }
    save
    expect "with restore off, a foreign list is dropped, not reopened" "$(cat "$reopened" 2>/dev/null)" ""
}

# A shutdown that ended a claude before the app's last save: that save left
# it out, and restore still lists it as not come back.
function test_ended() {
    rm -f "$ENDED" "$MISSING" "$STATE_DIR/history.json"
    running_anywhere() { false; }
    mkdir -p "$HOME/cyber" "$HOME/closed"
    printf '%s\tsid-a\t--f\n%s\tsid-cyber\t--g\n%s\tsid-closed\t\n' "$HOME" "$HOME/cyber" "$HOME/closed" >"$1/old"
    printf '%s\tsid-a\t--f\n' "$HOME" >"$1/new"
    note_ended "$1/old" "$1/new"
    expect "sessions dropped from the list are noted" "$(cut -f2 "$ENDED" | tr '\n' ' ')" "sid-cyber sid-closed "
    note_ended "$1/new" "$1/new"
    expect "and kept across later saves" "$(cut -f2 "$ENDED" | tr '\n' ' ')" "sid-cyber sid-closed "
    printf '%s\tsid-a\t--f\n%s\tsid-cyber\t--g\n' "$HOME" "$HOME/cyber" >"$1/back"
    note_ended "$1/new" "$1/back"
    expect "one back in the list is forgotten" "$(cut -f2 "$ENDED" | tr '\n' ' ')" "sid-closed "
    note_ended "$1/old" "$1/new"
    # sid-closed's tab was closed by hand: History has it.
    jq -n --argjson t "$(($(date +%s) - 978307200))" '[{sessionId: "sid-closed", closedAt: $t}]' >"$STATE_DIR/history.json"
    recover_ended "$(date +%s)"
    expect "restore lists the one that ended, not the one closed by hand" "$(cat "$MISSING")" "$HOME/cyber"$'\t'"sid-cyber"$'\t'"--g"
    expect "and forgets the rest" "$(cat "$ENDED" 2>/dev/null)" ""
    rm -f "$MISSING"
    printf '%s\tsid-cyber\t%s\t--g\n' "$HOME/cyber" "$(($(date +%s) - 3600))" >"$ENDED"
    recover_ended "$(date +%s)"
    expect "one that ended long before the quit is not listed" "$(cat "$MISSING" 2>/dev/null)" ""
}

# Claude Code starts helpers under each session (claude daemon run --origin
# transient --spawned-by {...}). They are not sessions: a restart that took
# them for some opened an extra window per session, each failing.
function test_helpers() {
    PROCS='  100     1 ttys001  1:00 /bin/zsh
  200   100 ttys001  1:00 claude --dangerously-skip-permissions --resume sid-a
  201   200 ttys001  0:50 /Users/x/.local/bin/claude --dangerously-skip-permissions daemon run --origin transient --spawned-by {"label":"claude","cwd":"/Users/x/code","pid":200}
  202   200 ttys001  0:40 claude -p --resume sid-a --fork-session
  203   200 ttys001  0:30 claude mcp serve
  300   100 ttys002  1:00 /opt/homebrew/bin/claude --continue'
    expect "only sessions are found under a tab" "$(claudes_under 100 | sort | tr '\n' ' ')" "200 300 "
    expect "nor listed as open" "$(claude_table 100 | cut -f1 | sort | tr '\n' ' ')" "200 300 "
    PROCS=""
}

# Codex sessions are found from their hook records and come back with
# codex resume, never claude --resume.
function test_codex() {
    local dir="$STATE_DIR/sessions" id=0199aaaa-bbbb-4ccc-8ddd-eeeeffff0000
    mkdir -p "$1/proj"
    printf '{"agent":"codex","claude_pid":400,"session_id":"%s","cwd":"%s","status":"done"}\n' "$id" "$1/proj" >"$dir/srf-cx1.json"
    printf '{"agent":"codex","claude_pid":401,"session_id":"gone","cwd":"%s"}\n' "$1/proj" >"$dir/srf-cx2.json"
    PROCS='  100     1 ttys001  1:00 /bin/zsh
  399   100 ttys001  1:00 node /opt/homebrew/bin/codex
  400   399 ttys001  1:00 /opt/homebrew/lib/node_modules/@openai/codex/vendor/codex/codex
  500     1 ttys003  1:00 /bin/zsh
  401   500 ttys003  1:00 codex'
    expect "codex found under its tab" "$(codex_sessions 100)" "$1/proj"$'\t'"codex:$id"$'\t'
    expect "codex elsewhere not found" "$(codex_sessions 999)" ""
    expect "codex resumes with codex" "$(claude_cmd "codex:$id" "--x" | sed -E "s/^caffeinate -d?i //")" "codex resume $id"
    expect "codex surface" "$(session_surface "codex:$id")" cx1
    record_missing "$1/proj" "codex:$id" ""
    expect "codex never listed missing" "$(grep -c codex "$MISSING" 2>/dev/null || true)" ""
    PROCS=""
    rm -f "$dir/srf-cx1.json" "$dir/srf-cx2.json"
}

function expect() {
    if [ "$2" = "$3" ]; then
        PASSED=$((PASSED + 1))
    else
        FAILED=$((FAILED + 1))
        printf 'FAIL: %s\n  got:      %s\n  expected: %s\n' "$1" "$2" "$3"
    fi
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
