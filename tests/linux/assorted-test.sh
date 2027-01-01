#!/usr/bin/env bash
# The "assorted" package of Ghostty Dock on Linux, headless:
#
#   Loading…        covers the window at startup, ends once the sessions are back
#   crash reports   coredumpctl (a fake, tests/crash-report/linux) is read, crashes.log
#                   written, the "Ghostty Dock crashed" window shown
#   Compact         app.dock-compact types /compact-async into an idle session
#   Remote Control  a drop in the transcript gets /remote-control typed in, logged
#                   to rc-reconnect.log; Remote Control names runs ghostty-dock-rc-titles
#   screen gate     a wait file shows the panel; Go Now answers the hook
#   housekeeping    *.log cut to 2000 lines, week-old notes removed
#   the journal     lines with SYSLOG_IDENTIFIER=ghostty-dock
#   window close    a window of Claude sessions asks first; Escape cancels
#
#   DOCK_BIN=<tree>/zig-out/bin/ghostty bash tests/linux/assorted-test.sh
#
# It drives the app through GHOSTTY_DOCK_DEBUG_ACTIONS (a folder whose
# *.act files name app actions) and reads GHOSTTY_DOCK_DEBUG_ASSORTED (this
# package's state as JSON) and GHOSTTY_DOCK_DEBUG_SURFACES. Screenshots:
# build/screenshots/assorted-*.png.

source "$(dirname "$0")/lib.sh"
dock_headless bash "$0" "$@"

for cmd in jq xdotool import journalctl; do
    command -v "$cmd" >/dev/null || { echo "$cmd is required" >&2; exit 1; }
done
[ -x "$DOCK_BIN" ] || { echo "no app at $DOCK_BIN: run scripts/linux/dock-build.sh <tree>" >&2; exit 1; }

DOCK_LOADING=1 dock_sandbox
START=$(date +%s)
export GHOSTTY_DOCK_DEBUG_SURFACES="$DOCK_TMP/surfaces.tsv"
export GHOSTTY_DOCK_DEBUG_DUMP="$DOCK_TMP/dump.json"
export GHOSTTY_DOCK_DEBUG_ASSORTED="$DOCK_TMP/assorted.json"
export GHOSTTY_DOCK_DEBUG_ACTIONS="$DOCK_TMP/actions"
export GHOSTTY_DOCK_COREDUMPCTL="$DOCK_ROOT/tests/crash-report/linux/coredumpctl"
export FAKE_COREDUMPCTL_LOG="$DOCK_TMP/coredumpctl.log"
export GHOSTTY_DOCK_HOUSEKEEPING_DELAY=6
export GHOSTTY_DOCK_TEST_IDLE="$DOCK_TMP/idle"
STATE="$GHOSTTY_DOCK_STATE"
SURF="$GHOSTTY_DOCK_DEBUG_SURFACES"
DBG="$GHOSTTY_DOCK_DEBUG_ASSORTED"
mkdir -p "$GHOSTTY_DOCK_DEBUG_ACTIONS" "$HOME/.claude/commands" "$HOME/.local/bin" "$STATE/lineage"
echo 999 >"$GHOSTTY_DOCK_TEST_IDLE"

# Settings: Remote Control names on, an issue page for crash reports.
mkdir -p "$XDG_CONFIG_HOME/ghostty-dock"
jq -n '{"dock.remoteEverySession": true, "dock.crash.reportURL": "https://example.invalid/issues/new"}' \
    >"$XDG_CONFIG_HOME/ghostty-dock/settings.json"
# The last quit had two sessions open: Loading… waits for two.
printf '/tmp/compactme\tsid-compactme\t\n/tmp/rcproj\tsid-rcproj\t--remote-control\n' >"$STATE/open-sessions.tsv"
# Claude Burst is set up.
echo "compact-async" >"$HOME/.claude/commands/compact-async.md"
# A fake ghostty-dock-rc-titles.
cat >"$HOME/.local/bin/ghostty-dock-rc-titles" <<EOF
#!/usr/bin/env python3
open("$DOCK_TMP/titles-ran", "w").write("ran\n")
print("renamed 0 sessions")
EOF
chmod +x "$HOME/.local/bin/ghostty-dock-rc-titles"
# A long log and a week-old note for housekeeping.
seq 1 3000 | sed 's/^/line /' >"$STATE/restart-dock.log"
touch -d '1 hour ago' "$STATE/restart-dock.log"
echo old >"$STATE/lineage/old-note"
touch -d '8 days ago' "$STATE/lineage/old-note"
echo new >"$STATE/lineage/new-note"
# Remote Control dropped two minutes ago in rcproj's transcript.
mkdir -p "$HOME/.claude/projects/-tmp-rcproj"
jq -nc --arg t "$(date -u -d '2 minutes ago' +%Y-%m-%dT%H:%M:%S.000Z)" \
    '{type: "system", subtype: "informational", content: "Remote Control disconnected — the server was unreachable", timestamp: $t}' \
    >"$HOME/.claude/projects/-tmp-rcproj/sid-rcproj.jsonl"

# Waits up to $1 seconds for the jq expression $2 on the debug file.
function wait_dbg() {
    local secs=$1 expr=$2 i
    for ((i = 0; i < secs * 5; i++)); do
        [ -s "$DBG" ] && jq -e "$expr" "$DBG" >/dev/null 2>&1 && return 0
        sleep 0.2
    done
    return 1
}

function check_dbg() {
    local name=$1 secs=$2 expr=$3
    if wait_dbg "$secs" "$expr"; then
        ok "$name"
    else
        fail "$name"
        echo "      wanted: $expr"
        jq -c . "$DBG" 2>/dev/null | sed 's/^/      got: /'
    fi
}

# Waits up to $1 seconds for a command to succeed.
function wait_for() {
    local secs=$1 i
    shift
    for ((i = 0; i < secs * 5; i++)); do
        "$@" && return 0
        sleep 0.2
    done
    return 1
}

function check() {
    local name=$1 secs=$2
    shift 2
    if wait_for "$secs" "$@"; then ok "$name"; else fail "$name"; fi
}

function act() {
    printf '%s\t%s\n' "$1" "$2" >"$GHOSTTY_DOCK_DEBUG_ACTIONS/$(date +%s%N).act"
}

function surface_of() {
    awk -F'\t' -v t="$1" '$1 == 0 && $2 == t { print $3; exit }' "$SURF"
}

function focus_main() {
    xdotool windowactivate --sync "$WID" 2>/dev/null || xdotool windowfocus "$WID"
    sleep 0.5
}

dock_launch "$DOCK_BIN"
WID=$(dock_wait_window 30) || { fail "the window opens"; cat "$DOCK_TMP/app.log"; finish; exit 1; }
ok "the window opens"

# Loading… ---------------------------------------------------------------------
check_dbg "Loading… covers the window, waiting for 2 sessions" 10 \
    '.loading.active and .loading.expected == 2 and .loading.views == 1'
sleep 0.7
dock_shot assorted-loading

# Crash reports (3 s after launch) -----------------------------------------------
function crash_window() { xdotool search --name "^Ghostty Dock crashed$" >/dev/null 2>&1; }
check "the Ghostty Dock crashed window opens" 15 crash_window
check_dbg "it has Report on GitHub… (an issue page is set)" 5 '.crash.window and .crash.report_button'
LOG="$STATE/crashes.log"
if [ -f "$LOG" ] && grep -q "^Ghostty Dock crashed: " "$LOG" && grep -q "^A tab's holder (ghostty-dock-hold) crashed: " "$LOG" &&
    grep -q "Crashed thread 4242:" "$LOG" && grep -q "DockSidebar.refresh" "$LOG" && ! grep -q "__futex" "$LOG" &&
    ! grep -q "/usr/bin/vim\|Process: 6161" "$LOG"; then
    ok "crashes.log has our two crashes, readable, and not stock Ghostty's or vim's"
else
    fail "crashes.log has our two crashes, readable, and not stock Ghostty's or vim's"
    sed 's/^/      /' "$LOG" 2>/dev/null | head -40
fi
[ "$(stat -c %a "$LOG" 2>/dev/null)" = 600 ] && ok "crashes.log is 0600" || fail "crashes.log is 0600 ($(stat -c %a "$LOG" 2>/dev/null))"
grep -q -- "--since=@" "$FAKE_COREDUMPCTL_LOG" && grep -q "^info --no-pager -1 --until=@[0-9]* 4242$" "$FAKE_COREDUMPCTL_LOG" &&
    ok "coredumpctl is asked since the last day, then for each crash" ||
    { fail "coredumpctl is asked since the last day, then for each crash"; sed 's/^/      /' "$FAKE_COREDUMPCTL_LOG"; }
grep -q -- " _UID=$(id -u)$" "$FAKE_COREDUMPCTL_LOG" && ! grep -q " 8181$" "$FAKE_COREDUMPCTL_LOG" &&
    ok "only this user's crashes (another user's is never asked about)" ||
    { fail "only this user's crashes (another user's is never asked about)"; sed 's/^/      /' "$FAKE_COREDUMPCTL_LOG"; }
check "the last crash shown is remembered (dock.crash.lastSeen)" 5 \
    jq -e '."dock.crash.lastSeen" > 0' "$XDG_CONFIG_HOME/ghostty-dock/settings.json"
dock_shot assorted-crash
CW=$(xdotool search --name "^Ghostty Dock crashed$" | head -1)
xdotool windowfocus "$CW" 2>/dev/null
sleep 0.3
# Not --window: a key sent to a window (XSendEvent) that closes on the press
# leaves its release undelivered, and GTK then drops the next Escape press.
xdotool key Escape
check_dbg "Escape closes it" 5 '.crash.window == false'
focus_main

# Two tabs: a cat in each to catch what is typed --------------------------------
xdotool type --delay 15 "cat > $DOCK_TMP/typed"
xdotool key Return
xdotool key ctrl+shift+t
for _ in $(seq 50); do [ "$(awk 'END { print NR }' "$SURF" 2>/dev/null)" = 2 ] && break; sleep 0.2; done
sleep 1
xdotool type --delay 15 "clear; printf '\\n\\342\\235\\257 \\n'; cat > $DOCK_TMP/rc-typed"
xdotool key Return
S0=$(surface_of 0)
S1=$(surface_of 1)
[ -n "$S0" ] && [ -n "$S1" ] && ok "two tabs ($S0, $S1)" || fail "two tabs"
# Loading… also ends once nothing has changed for 6 s (age > 5), as on the
# Mac (assorted.zig's loading.done, unit-tested): the crash window above
# takes ~4 s, so on a slow machine that has happened by now.
if wait_dbg 1 '.loading.active'; then
    ok "Loading… is still up with no session back"
    LOADING_UP=1
else
    check_dbg "Loading… ended by itself: nothing back for 6 s" 1 '.loading.active == false and .loading.ready == 0'
    LOADING_UP=
fi

# The sessions come back: Loading… ends.
dock_fake_session "$S0" idle compactme
dock_fake_session "$S1" idle rcproj
[ -z "$LOADING_UP" ] ||
    check_dbg "Loading… ends once both sessions are back" 10 '.loading.active == false and .loading.ready == 2'
sleep 1
dock_shot assorted-rows

# Compact ------------------------------------------------------------------------
act dock-compact "$S0"
check "Compact types /compact-async into the idle session" 10 grep -qx "/compact-async" "$DOCK_TMP/typed"
check_dbg "the row shows Compacting…" 3 '.compacting == ["sid-compactme"] and .burst'
check_dbg "and stops after a few seconds" 15 '.compacting == []'
# Not while it runs.
dock_fake_session "$S0" running compactme
sleep 1.5
act dock-compact "$S0"
sleep 2
[ "$(grep -c "/compact-async" "$DOCK_TMP/typed")" = 1 ] && ok "a running session is not compacted" || fail "a running session is not compacted"

# Remote Control reconnects (checked every 20 s) ------------------------------------
check "/remote-control is typed into the session whose Remote Control dropped" 30 \
    grep -qx "/remote-control" "$DOCK_TMP/rc-typed"
check "and rc-reconnect.log says so" 5 \
    grep -q "rcproj (sid-rcpr): ran /remote-control (try 1) after: the server was unreachable" "$STATE/rc-reconnect.log"
check "Remote Control names runs ghostty-dock-rc-titles" 40 test -s "$DOCK_TMP/titles-ran"

# The screen gate ------------------------------------------------------------------
sleep 600 &
HOOK=$!
mkdir -p "$STATE/screen-wait"
jq -nc --argjson pid "$HOOK" --argjson now "$(date +%s)" \
    '{session_id: "sid-gate", name: "gateproj", what: "Chrome: navigate https://example.org", quiet: 10, started: $now, pid: $pid}' \
    >"$STATE/screen-wait/sid-gate.json"
check_dbg "a waiting agent shows in the panel" 5 '.screen_gate.waits == ["sid-gate"] and .screen_gate.panels == 1'
sleep 0.5
dock_shot assorted-screen-gate
act dock-screen-gate-go sid-gate
check "Go Now answers the hook (sid-gate.go)" 5 test -e "$STATE/screen-wait/sid-gate.go"
kill "$HOOK" 2>/dev/null
wait "$HOOK" 2>/dev/null
check_dbg "a wait whose hook is gone leaves the panel" 5 '.screen_gate.waits == [] and .screen_gate.panels == 0'

# Housekeeping ------------------------------------------------------------------------
check "restart-dock.log is cut to its last 2000 lines" 15 \
    bash -c "[ \"\$(wc -l <'$STATE/restart-dock.log')\" = 2000 ] && [ \"\$(tail -1 '$STATE/restart-dock.log')\" = 'line 3000' ]"
[ ! -e "$STATE/lineage/old-note" ] && [ -e "$STATE/lineage/new-note" ] &&
    ok "notes older than a week are removed, newer kept" || fail "notes older than a week are removed, newer kept"

# The journal ---------------------------------------------------------------------------
function journal_has() {
    { journalctl --user -t ghostty-dock --since "@$START" --no-pager -o cat 2>/dev/null
      journalctl -t ghostty-dock --since "@$START" --no-pager -o cat 2>/dev/null; } | grep -q "$1"
}
if [ -S /run/systemd/journal/socket ]; then
    check "the journal has the crash (SYSLOG_IDENTIFIER=ghostty-dock)" 5 journal_has "crash found: /home/ross/.local/share/ghostty-dock/bin/ghostty pid 4242"
    check "and the reconnect" 2 journal_has "rc-reconnect rcproj: ran /remote-control"
else
    echo "skip  the journal: no journald here (a container)"
fi

# Closing a window of sessions asks first ---------------------------------------------------
focus_main
xdotool key alt+F4
check_dbg "closing the window asks first (two Claude sessions run in it)" 5 '.close_dialog'
sleep 0.7
dock_shot assorted-close
xdotool key Escape
check_dbg "Escape cancels" 5 '.close_dialog == false'
sleep 0.5
xdotool search --pid "$DOCK_PID" --onlyvisible >/dev/null 2>&1 && kill -0 "$DOCK_PID" 2>/dev/null &&
    ok "the window stays open" || fail "the window stays open"

kill "$DOCK_PID" 2>/dev/null
wait "$DOCK_PID" 2>/dev/null
grep -E "panic|Segmentation|CRITICAL" "$DOCK_TMP/app.log" >/dev/null &&
    { fail "no crash or critical warning in the log"; grep -E "panic|Segmentation|CRITICAL" "$DOCK_TMP/app.log" | head -5; } ||
    ok "no crash or critical warning in the log"
finish
