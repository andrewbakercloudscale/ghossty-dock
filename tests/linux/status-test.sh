#!/usr/bin/env bash
# What the hook's files miss, headless (class/dock_status.zig; DockSessions'
# checkStatus, checkSpinners, refreshAgentsRunning, adopt and parkIdle),
# and the session keys (DockShortcuts):
#
#   - Esc: a running session whose transcript ends "[Request interrupted
#     by user]" is idle; a waiting one whose conversation went on (its hook
#     was cancelled) is running; one with subagents at work is running; a
#     running one whose screen shows no sign of work goes idle; a done one
#     whose screen shows Claude working again is running;
#   - Alt+1–8 / Alt+9, Ctrl+Tab / Ctrl+Shift+Tab go by the sidebar's order
#     (the tab order with it hidden), Ctrl+Shift+S shows and hides it;
#   - a tab opened with `claude --resume <id>` is that session's row before
#     its hook says anything, and 20 s on, with no hook file, the app writes
#     one itself (the start hook cut off);
#   - Optimise for Memory Use: an idle session not selected is parked
#     (its claude ends, the tab stays that session's row) and the first key
#     in the tab resumes it.
#
#   bash tests/linux/status-test.sh      # after scripts/linux/dock-build.sh <tree>
#
# The parking runs in ghostty-dock-hold (DOCK_HOLD=1) with
# GHOSTTY_DOCK_PARK_SECS=4. Screenshots: build/screenshots/status-*.png.

source "$(dirname "$0")/lib.sh"
dock_headless bash "$0" "$@"

for cmd in jq xdotool import; do
    command -v "$cmd" >/dev/null || { echo "$cmd is required" >&2; exit 1; }
done
[ -x "$DOCK_BIN" ] || { echo "no app at $DOCK_BIN: run scripts/linux/dock-build.sh <tree>" >&2; exit 1; }
HOLD="$(dirname "$DOCK_BIN")/ghostty-dock-hold"

[ -x "$HOLD" ] && DOCK_HOLD=1
dock_sandbox
export GHOSTTY_DOCK_DEBUG_SURFACES="$DOCK_TMP/surfaces.tsv"
export GHOSTTY_DOCK_DEBUG_DUMP="$DOCK_TMP/dump.json"
export GHOSTTY_DOCK_PARK_SECS=4
SURF="$GHOSTTY_DOCK_DEBUG_SURFACES"
DUMP="$GHOSTTY_DOCK_DEBUG_DUMP"
SESS="$GHOSTTY_DOCK_STATE/sessions"
CLI="$DOCK_ROOT/bin/ghostty-dock"
PROJ="$HOME/.claude/projects/-proj"
mkdir -p "$PROJ" "$DOCK_TMP/proj" "$DOCK_TMP/bin"

# A fake claude: records its arguments, then waits (a bash script named
# claude is a claude to /proc readers).
cat >"$DOCK_TMP/bin/claude" <<EOF
#!/bin/bash
echo "\$*" >"$DOCK_TMP/claude-args.\$\$"
while :; do sleep 1; done
EOF
chmod +x "$DOCK_TMP/bin/claude"
export PATH="$DOCK_TMP/bin:$PATH"

mkdir -p "$XDG_CONFIG_HOME/ghostty-dock"
printf '{"dock.optimiseMemory":true,"dock.holdSessions":true,"dock.order":"runningFirst"}\n' \
    >"$XDG_CONFIG_HOME/ghostty-dock/settings.json"

function wait_dump() {
    local secs=$1 expr=$2 i
    for ((i = 0; i < secs * 5; i++)); do
        [ -s "$DUMP" ] && jq -e "$expr" "$DUMP" >/dev/null 2>&1 && return 0
        sleep 0.2
    done
    return 1
}

function check_dump() {
    local name=$1 secs=$2 expr=$3
    if wait_dump "$secs" "$expr"; then
        ok "$name"
    else
        fail "$name"
        echo "      wanted: $expr"
        jq -c '.windows[0] | {visible, rows: [.rows[] | {name, key, status, selected, tab, parked, starting}]}' "$DUMP" 2>/dev/null | sed 's/^/      got: /'
    fi
}

function surface_of() { awk -F'\t' -v t="$1" '$1 == 0 && $2 == t { print $3; exit }' "$SURF"; }

# surface status sid since [pid]
function session() {
    jq -nc --arg k "srf-$1" --arg st "$2" --arg sid "$3" --argjson since "$4" --argjson pid "${5:-null}" --arg cwd "$DOCK_TMP/proj" \
        '{key:$k,status:$st,since:$since,updated:$since,created:$since,session_id:$sid,project:$cwd,cwd:$cwd,
          name:$sid,claude_pid:$pid,event:"Stop",prompt:(if $st=="waiting" then "Allow Bash: npm test" else null end)}' \
        >"$SESS/.tmp" && mv "$SESS/.tmp" "$SESS/srf-$1.json"
}

function iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%S.000Z; }
function status_of() { jq -r --arg n "$1" '.windows[0].rows[] | select(.name == $n) | .status' "$DUMP" 2>/dev/null; }

dock_launch "$DOCK_BIN"
WID=$(dock_wait_window 30) || { fail "the window opens"; cat "$DOCK_TMP/app.log"; finish; exit 1; }
ok "the window opens"
check_dump "one row" 20 '.windows[0].rows | length == 1'
S0=$(surface_of 0)
xdotool windowactivate --sync "$WID" 2>/dev/null || xdotool windowfocus "$WID"

# --- Corrections ----------------------------------------------------------------
NOW=$(date +%s)
printf '%s\n' "{\"type\":\"user\",\"timestamp\":\"$(iso "$NOW")\",\"message\":{\"content\":\"go\"}}" \
    "{\"type\":\"user\",\"timestamp\":\"$(iso $((NOW + 1)))\",\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"[Request interrupted by user]\"}]}}" \
    >"$PROJ/sid-esc.jsonl"
session "$S0" running sid-esc "$NOW"
check_dump "Esc: a running session whose turn was interrupted shows idle" 6 '.windows[0].rows[0] | .name == "sid-esc" and .status == "idle"'

NOW=$(date +%s)
printf '%s\n' "{\"type\":\"assistant\",\"timestamp\":\"$(iso "$NOW")\",\"message\":{}}" \
    "{\"type\":\"user\",\"timestamp\":\"$(iso $((NOW + 5)))\",\"message\":{\"content\":[{\"type\":\"tool_result\"}]}}" \
    >"$PROJ/sid-ans.jsonl"
session "$S0" waiting sid-ans "$NOW"
check_dump "a question answered without its hook shows running" 6 '.windows[0].rows[0] | .name == "sid-ans" and .status == "running"'

NOW=$(date +%s)
echo "{\"type\":\"assistant\",\"timestamp\":\"$(iso "$NOW")\",\"message\":{}}" >"$PROJ/sid-ag.jsonl"
mkdir -p "$PROJ/sid-ag/subagents"
echo '{}' >"$PROJ/sid-ag/subagents/agent-1.jsonl"
session "$S0" done sid-ag "$NOW"
check_dump "a session with subagents at work shows running" 8 '.windows[0].rows[0] | .name == "sid-ag" and .status == "running"'

session "$S0" done sid-back "$(date +%s)"
check_dump "a finished session" 6 '.windows[0].rows[0] | .name == "sid-back" and (.status == "finished" or .status == "idle")'
xdotool type --delay 20 "clear; printf '\\n  esc to interrupt\\n'"
xdotool key Return
check_dump "done, but its screen shows Claude working again: running" 8 '.windows[0].rows[0] | .name == "sid-back" and .status == "running"'
xdotool type --delay 20 "clear"
xdotool key Return

session "$S0" running sid-quiet $(($(date +%s) - 60))
check_dump "running, and its screen shows no sign of work for three checks: idle" 20 \
    '.windows[0].rows[0] | .name == "sid-quiet" and .status == "idle"'
dock_shot status-corrections
rm -f "$SESS/srf-$S0.json"
check_dump "the tab is a shell again" 6 '.windows[0].rows[0].status == "shell"'

# --- Session keys ---------------------------------------------------------------
xdotool key ctrl+shift+t
check_dump "a second tab" 10 '.windows[0].rows | length == 2'
xdotool key ctrl+shift+t
check_dump "a third tab" 10 '.windows[0].rows | length == 3'
S1=$(surface_of 1)
S2=$(surface_of 2)
NOW=$(date +%s)
session "$S2" waiting sid-two "$NOW"
session "$S1" running sid-one "$NOW"
# Running first: one (tab 1), two (tab 2, needs you), then the shell (tab 0).
check_dump "sorted, running first" 10 '[.windows[0].rows[] | .tab] == [1, 2, 0]'
function selected_tab_is() { check_dump "$1" 5 "[.windows[0].rows[] | select(.selected) | .tab] == [$2]"; }
xdotool key alt+1
selected_tab_is "Alt+1: the sidebar's first row (tab 1)" 1
xdotool key alt+3
selected_tab_is "Alt+3: its third row (tab 0)" 0
xdotool key ctrl+Tab
selected_tab_is "Ctrl+Tab: the next row, wrapping to the first" 1
xdotool key ctrl+Tab
selected_tab_is "Ctrl+Tab again: the second row" 2
xdotool key ctrl+shift+Tab
selected_tab_is "Ctrl+Shift+Tab: back to the first row" 1
xdotool key alt+9
selected_tab_is "Alt+9: the last row" 0
xdotool key ctrl+shift+s
check_dump "Ctrl+Shift+S hides the sidebar" 5 '.windows[0].visible == false'
xdotool key alt+2
selected_tab_is "with it hidden, Alt+2 is the second tab" 1
xdotool key ctrl+Tab
selected_tab_is "and Ctrl+Tab the next tab" 2
xdotool key ctrl+shift+s
check_dump "Ctrl+Shift+S shows it again" 5 '.windows[0].visible == true'
rm -f "$SESS/srf-$S1.json" "$SESS/srf-$S2.json"
xdotool key alt+1

# --- A tab resuming a session -------------------------------------------------------
UUID=0f1e2d3c-4b5a-4978-8695-a4b3c2d1e0f9
timeout 20 "$CLI" open "$DOCK_TMP/proj" --command "claude --resume $UUID" >/dev/null 2>&1
check_dump "a tab resuming a session is keyed by it before its hook says anything" 10 \
    ".windows[0].rows[] | select(.key == \"$UUID\") | .starting == true and .status == \"shell\""
for _ in $(seq 50); do ls "$DOCK_TMP"/claude-args.* >/dev/null 2>&1 && break; sleep 0.2; done
PR=$(basename "$(ls "$DOCK_TMP"/claude-args.* 2>/dev/null | head -1)" | cut -d. -f2)
rm -f "$DOCK_TMP"/claude-args.*
SR=$(jq -r --arg k "$UUID" '.windows[0].rows[] | select(.key == $k) | .surfaces[0]' "$DUMP")
for _ in $(seq 150); do [ -s "$SESS/srf-$SR.json" ] && break; sleep 0.2; done
if jq -e --arg u "$UUID" --argjson p "${PR:-0}" '.session_id == $u and .claude_pid == $p and .status == "idle"' "$SESS/srf-$SR.json" >/dev/null 2>&1; then
    ok "20 s on with no hook file, the app writes it (idle, the claude resuming it)"
else
    fail "20 s on with no hook file, the app writes it ($(cat "$SESS/srf-$SR.json" 2>/dev/null))"
fi
check_dump "the row is that session, idle" 6 ".windows[0].rows[] | select(.key == \"$UUID\") | .status == \"idle\" and .starting == false"

# --- Optimise for Memory Use -----------------------------------------------------------
if [ -n "${DOCK_HOLD:-}" ]; then
    # Another row selected: a selected session is never parked.
    xdotool key alt+1
    wait_dump 5 "[.windows[0].rows[] | select(.selected) | .key] != [\"$UUID\"]" || xdotool key ctrl+Tab
    check_dump "idle and not selected, the session is parked: still its row" 30 \
        ".windows[0].rows[] | select(.key == \"$UUID\") | .parked == true and .status == \"idle\""
    kill -0 "$PR" 2>/dev/null && fail "its claude ended" || ok "its claude ended"
    dock_shot status-parked
    # The first key in the tab resumes it.
    i=0
    while [ "$(jq -r '[.windows[0].rows[] | select(.selected) | .key][0]' "$DUMP")" != "$UUID" ]; do
        xdotool key ctrl+Tab
        sleep 0.5
        i=$((i + 1))
        [ "$i" -lt 6 ] || break
    done
    sleep 1
    xdotool key Return
    for _ in $(seq 50); do ls "$DOCK_TMP"/claude-args.* >/dev/null 2>&1 && break; sleep 0.2; done
    grep -q -- "--resume $UUID" "$DOCK_TMP"/claude-args.* 2>/dev/null &&
        ok "a key in the parked tab resumes the session" ||
        fail "a key in the parked tab resumes the session ($(cat "$DOCK_TMP"/claude-args.* 2>/dev/null))"
else
    echo "skip  parking: no holder at $HOLD"
fi

kill "$DOCK_PID" 2>/dev/null
wait "$DOCK_PID" 2>/dev/null
grep -E "panic|Segmentation|CRITICAL" "$DOCK_TMP/app.log" >/dev/null &&
    { fail "no crash or critical warning in the log"; grep -E "panic|Segmentation|CRITICAL" "$DOCK_TMP/app.log" | head -5; } ||
    ok "no crash or critical warning in the log"
grep -E "dock status" "$DOCK_TMP/app.log" | head -20 | sed 's/^/      log: /'
finish
