#!/usr/bin/env bash
# Keep tabs running when Ghostty Dock quits, headless (README, Settings;
# DockHold.swift): every tab runs inside ghostty-dock-hold, the app going
# away (killed, or quit) leaves the program running, and the next app
# reattaches a tab to each holder with its output replayed. Closing a tab
# ends what runs in it.
#
#   bash tests/linux/hold-test.sh      # after scripts/linux/dock-build.sh <tree>
#
# DOCK_BIN=<tree>/zig-out/bin/ghostty; the holder is beside it (dock-build.sh
# puts it there). The terminal's text is read back through Ghostty's own
# write_screen_file / write_scrollback_file actions (bound to keys in the
# test's config; the files land in $TMPDIR). Screenshots:
# build/screenshots/hold-*.png.

source "$(dirname "$0")/lib.sh"
dock_headless bash "$0" "$@"

for cmd in jq xdotool import; do
    command -v "$cmd" >/dev/null || { echo "$cmd is required" >&2; exit 1; }
done
[ -x "$DOCK_BIN" ] || { echo "no app at $DOCK_BIN: run scripts/linux/dock-build.sh <tree>" >&2; exit 1; }
HOLD="$(dirname "$DOCK_BIN")/ghostty-dock-hold"
[ -x "$HOLD" ] || { echo "no holder at $HOLD: run scripts/linux/dock-build.sh <tree>" >&2; exit 1; }

DOCK_HOLD=1 # this test is the one that runs tabs in holders (lib.sh)
DOCK_RESTORE=1 # relaunches with layout.json on, as for real: held tabs must not come back twice
dock_sandbox
export GHOSTTY_DOCK_DEBUG_SURFACES="$DOCK_TMP/surfaces.tsv"
export GHOSTTY_DOCK_DEBUG_DUMP="$DOCK_TMP/dump.json"
SURF="$GHOSTTY_DOCK_DEBUG_SURFACES"
DUMP="$GHOSTTY_DOCK_DEBUG_DUMP"
export TMPDIR="$DOCK_TMP/tmp"
mkdir -p "$TMPDIR"
COUNT="$DOCK_TMP/count"
cat >>"$XDG_CONFIG_HOME/ghostty/config" <<'EOF'
keybind = ctrl+alt+shift+h=write_scrollback_file:copy
keybind = ctrl+alt+shift+j=write_screen_file:copy
EOF

# Holders outlive the app by design: end every one this test started.
function hold_cleanup() {
    local name pid rest
    if [ -x "$HOLD" ]; then
        while IFS=$'\t' read -r name pid rest; do
            [ -n "$name" ] && "$HOLD" kill "$name" 2>/dev/null
            [ -n "$pid" ] && (sleep 2; kill -KILL "$pid" 2>/dev/null) &
        done < <("$HOLD" list 2>/dev/null)
        wait
    fi
    dock_cleanup
}
trap 'hold_cleanup' EXIT

function holders() { "$HOLD" list "$@" 2>/dev/null; }
function count() { cat "$COUNT" 2>/dev/null || echo 0; }

# Waits up to $1 seconds for the command $2... to succeed.
function wait_for() {
    local secs=$1 i
    shift
    for ((i = 0; i < secs * 5; i++)); do "$@" && return 0; sleep 0.2; done
    return 1
}
function dump_is() { [ -s "$DUMP" ] && jq -e "$1" "$DUMP" >/dev/null 2>&1; }
function n_surfaces() { [ -s "$SURF" ] && [ "$(awk 'END { print NR }' "$SURF")" = "$1" ]; }
function n_holders() { [ "$(holders "${@:2}" | grep -c .)" = "$1" ]; }
function surface_of() { awk -F'\t' -v t="$1" '$1 == 0 && $2 == t { print $3; exit }' "$SURF"; }
function counting() {
    local a b
    a=$(count)
    sleep 1.5
    b=$(count)
    [ "$b" -gt "$a" ] 2>/dev/null
}

function launch() {
    : >"$SURF"
    rm -f "$DUMP"
    dock_launch "$DOCK_BIN"
    WID=$(dock_wait_window 30) || { fail "the window opens"; cat "$DOCK_TMP/app.log"; finish; exit 1; }
    xdotool windowactivate --sync "$WID" 2>/dev/null || xdotool windowfocus "$WID"
}

# The terminal's text as Ghostty has it (scrollback and screen).
function terminal_text() {
    rm -rf "${TMPDIR:?}"/*
    xdotool key ctrl+alt+shift+h
    sleep 0.5
    xdotool key ctrl+alt+shift+j
    for _ in $(seq 25); do
        [ -n "$(find "$TMPDIR" -name 'screen.txt' 2>/dev/null)" ] && break
        sleep 0.2
    done
    find "$TMPDIR" -name '*.txt' -exec cat {} + 2>/dev/null
}

# ---- 1. A new tab runs in a holder -------------------------------------------
launch
ok "the window opens"
wait_for 20 n_surfaces 1 && S0=$(surface_of 0)
wait_for 10 n_holders 1 && ok "the first tab runs in a holder" || fail "the first tab runs in a holder ($(holders))"
NAME=$(holders | cut -f1)
[ "$(holders | cut -f3)" = 1 ] && ok "attached" || fail "attached ($(holders))"
[ -n "$S0" ] && [ "$(cat "$GHOSTTY_DOCK_STATE/hold/$NAME.surface" 2>/dev/null)" = "$S0" ] &&
    ok "the holder records its tab's surface (hold/<name>.surface)" ||
    fail "the holder records its tab's surface ('$(cat "$GHOSTTY_DOCK_STATE/hold/$NAME.surface" 2>/dev/null)' vs '$S0')"
[ "$(stat -c %a "$GHOSTTY_DOCK_STATE/hold")" = 700 ] && ok "hold/ is 0700" || fail "hold/ is 0700"
[ "$(stat -c %a "$GHOSTTY_DOCK_STATE/hold/$NAME.sock")" = 600 ] && ok "its socket is 0600" || fail "its socket is 0600"

sleep 1
xdotool type --delay 15 "echo \"\$GHOSTTY_DOCK_HOLD\" > $DOCK_TMP/holdenv; echo before-the-crash-marker"
xdotool key Return
xdotool type --delay 15 "i=0; while :; do i=\$((i+1)); echo \$i > $COUNT; echo tick-\$i; sleep 0.3; done"
xdotool key Return
wait_for 10 test -s "$DOCK_TMP/holdenv"
[ "$(cat "$DOCK_TMP/holdenv" 2>/dev/null)" = "$NAME" ] && ok "the shell has GHOSTTY_DOCK_HOLD=<holder>" ||
    fail "the shell has GHOSTTY_DOCK_HOLD ('$(cat "$DOCK_TMP/holdenv" 2>/dev/null)' vs '$NAME')"
wait_for 10 counting && ok "the counter runs" || fail "the counter runs"
# The shell's prompt is a fact for the hook as well: Ghostty's shell
# integration still reaches the shell inside the holder.
PENV=$(tr '\0' '\n' <"/proc/$(holders | cut -f6)/environ" 2>/dev/null)
grep -q '^GHOSTTY_BASH_INJECT=\|^ZDOTDIR=.*shell-integration\|^XDG_DATA_DIRS=.*shell-integration' <<<"$PENV" &&
    ok "the shell gets Ghostty's shell integration" || fail "the shell gets Ghostty's shell integration"
grep -q '^GHOSTTY_DOCK_HOLD_WRAP=' <<<"$PENV" && fail "the app's variables stay out of the shell" ||
    ok "the app's variables stay out of the shell"
dock_shot hold-1-running

# ---- 2. The app is killed: the counter carries on ----------------------------
kill -KILL "$DOCK_PID"
wait "$DOCK_PID" 2>/dev/null
DOCK_PID=
wait_for 10 n_holders 1 --detached && ok "killing the app leaves the holder running, detached" ||
    fail "killing the app leaves the holder running, detached ($(holders))"
wait_for 5 counting && ok "the counter keeps running with no app" || fail "the counter keeps running with no app"
AT_KILL=$(count)
sleep 1

# ---- 3. The next app reattaches it -------------------------------------------
launch
wait_for 20 n_surfaces 1 && S1=$(surface_of 0)
wait_for 10 n_holders 1 && ok "the relaunched app starts no new holder" || fail "the relaunched app starts no new holder ($(holders))"
wait_for 10 n_holders 0 --detached && ok "its first tab reattaches the holder" || fail "its first tab reattaches the holder ($(holders))"
[ "$(holders | cut -f1)" = "$NAME" ] && ok "the same holder" || fail "the same holder ($(holders))"
[ -n "$S1" ] && [ "$S1" != "$S0" ] && [ "$(cat "$GHOSTTY_DOCK_STATE/hold/$NAME.surface" 2>/dev/null)" = "$S1" ] &&
    ok "hold/<name>.surface follows it to the new tab" || fail "hold/<name>.surface follows it to the new tab"
wait_for 10 dump_is '.windows[0].rows | length == 1' && ok "one row in the sidebar" || fail "one row in the sidebar"
wait_for 5 counting && ok "the counter is still running" || fail "the counter is still running"
sleep 1
TEXT=$(terminal_text)
grep -q before-the-crash-marker <<<"$TEXT" && ok "the scrollback from before the crash is back" ||
    fail "the scrollback from before the crash is back"
grep -q "tick-$((AT_KILL + 1))\$" <<<"$TEXT" && ok "with the output written while no app was there (tick-$((AT_KILL + 1)))" ||
    fail "with the output written while no app was there (tick-$((AT_KILL + 1)))"
dock_shot hold-2-reattached

# ---- 4. Quit (Ctrl+Shift+Q) with two tabs; both come back ---------------------
xdotool key ctrl+shift+t
wait_for 10 n_holders 2 && ok "a second tab gets its own holder" || fail "a second tab gets its own holder ($(holders))"
sleep 1
xdotool type --delay 15 "echo second-tab-marker"
xdotool key Return
sleep 0.5
OLD_PID=$DOCK_PID
xdotool key ctrl+shift+q
for _ in $(seq 50); do kill -0 "$OLD_PID" 2>/dev/null || break; sleep 0.2; done
kill -0 "$OLD_PID" 2>/dev/null && { fail "the app quits"; kill -KILL "$OLD_PID"; } || ok "the app quits"
wait "$OLD_PID" 2>/dev/null
DOCK_PID=
[ "$(cat "$GHOSTTY_DOCK_STATE/hold/quitting" 2>/dev/null)" = "$OLD_PID" ] &&
    ok "quitting writes hold/quitting with the app's pid" || fail "quitting writes hold/quitting ('$(cat "$GHOSTTY_DOCK_STATE/hold/quitting" 2>/dev/null)' vs $OLD_PID)"
[ "$(stat -c %a "$GHOSTTY_DOCK_STATE/hold/quitting" 2>/dev/null)" = 600 ] && ok "hold/quitting is 0600" || fail "hold/quitting is 0600"
wait_for 10 n_holders 2 --detached && ok "both holders keep running after a quit" || fail "both holders keep running after a quit ($(holders))"
wait_for 5 counting && ok "the counter keeps running after a quit" || fail "the counter keeps running after a quit"

launch
wait_for 20 n_surfaces 2 && ok "the relaunched app opens a tab for each holder" || fail "the relaunched app opens a tab for each holder ($(cat "$SURF"))"
wait_for 10 n_holders 0 --detached && ok "both are reattached" || fail "both are reattached ($(holders))"
wait_for 5 n_holders 2 && ok "and nothing else was started" || fail "and nothing else was started ($(holders))"
wait_for 10 dump_is '.windows[0].rows | length == 2' && ok "two rows in the sidebar" || fail "two rows in the sidebar"
# The oldest holder (the counter) is the first tab; the second tab is
# selected last. Show the counter's tab for the screenshot.
xdotool key ctrl+Page_Up
sleep 1
dock_shot hold-3-after-quit
wait_for 5 counting && ok "the counter is still running" || fail "the counter is still running"
xdotool key ctrl+Page_Down
sleep 0.5
grep -q second-tab-marker <<<"$(terminal_text)" && ok "the second tab has its scrollback" || fail "the second tab has its scrollback"

# ---- 5. Closing a tab ends what runs in it ------------------------------------
xdotool key ctrl+shift+w
wait_for 10 n_holders 1 && ok "closing a tab ends its holder" || fail "closing a tab ends its holder ($(holders))"
[ "$(holders | cut -f1)" = "$NAME" ] && ok "and only its own" || fail "and only its own ($(holders))"
wait_for 5 counting && ok "the other tab's counter runs on" || fail "the other tab's counter runs on"
CHILD=$(holders | cut -f6)
CSID=$(ps -o sid= -p "$CHILD" 2>/dev/null | tr -d ' ')
[ "$CSID" = "$CHILD" ] || CSID="" # only the session the holder's program leads
xdotool key ctrl+shift+w
wait_for 10 n_holders 0 && ok "closing the counter's tab ends it" || fail "closing the counter's tab ends it ($(holders))"
sleep 1
# The program the holder started is hung up. The loop itself runs in a job
# bash forked (Ghostty starts "/bin/sh -c /bin/bash --posix"), which outlives
# the hangup with plain Ghostty and no holder too, so it is not checked here;
# the test ends that session so nothing is left running.
[ -n "$CHILD" ] && ! kill -0 "$CHILD" 2>/dev/null && ok "the program in the tab ended" ||
    fail "the program in the tab ended ($CHILD)"
[ -n "$CSID" ] && [ "$CSID" -gt 1 ] && pkill -KILL -s "$CSID" 2>/dev/null
for _ in $(seq 50); do kill -0 "$DOCK_PID" 2>/dev/null || break; sleep 0.2; done
kill "$DOCK_PID" 2>/dev/null
wait "$DOCK_PID" 2>/dev/null
grep -E "panic|Segmentation|CRITICAL" "$DOCK_TMP/app.log" >/dev/null &&
    { fail "no crash or critical warning in the log"; grep -E "panic|Segmentation|CRITICAL" "$DOCK_TMP/app.log" | head -5; } ||
    ok "no crash or critical warning in the log"
finish
