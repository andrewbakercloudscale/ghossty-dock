#!/usr/bin/env bash
# Quick tab open/close under churn, headless. The crash it guards against:
# the window closed while AdwTabView was still detaching its last page, so
# that page's Tab and Surface leaked and App.deinit freed the font grid
# under a live surface (segfault, malloc_consolidate, or a Debug assert).
#
#   bash tests/linux/stress-test.sh      # after scripts/linux/dock-build.sh vendor/ghostty
#
# Rounds (STRESS_ROUNDS, default 5), each with a background loop writing,
# rewriting and deleting srf-*.json files (fake ids and the real tabs'):
#   - open 5 tabs (ctrl+shift+t 0.15 s apart)
#   - open a tab and close it straight away, 5 times
#   - close the 5 with ctrl+shift+w 0.15 s apart
# Tabs are counted only once the app has handled every key sent (barrier),
# so dropped keys are made up without ever closing the last tab.
# The app must be alive after each round with one row in the sidebar. Then
# the last tab closes: the app must quit by itself, exit 0, and log no
# crash, assertion or critical warning.

source "$(dirname "$0")/lib.sh"
dock_headless bash "$0" "$@"

for cmd in jq xdotool; do
    command -v "$cmd" >/dev/null || { echo "$cmd is required" >&2; exit 1; }
done
[ -x "$DOCK_BIN" ] || { echo "no app at $DOCK_BIN: run scripts/linux/dock-build.sh vendor/ghostty" >&2; exit 1; }

ROUNDS=${STRESS_ROUNDS:-5}
GAP=0.15
CRASH_RE='panic|Segmentation|segfault|SIGSEGV|SIGABRT|[Aa]ssert|reached unreachable|malloc|double free|corrupted|CRITICAL|core dumped'

dock_sandbox
export GHOSTTY_DOCK_DEBUG_SURFACES="$DOCK_TMP/surfaces.tsv"
export GHOSTTY_DOCK_DEBUG_DUMP="$DOCK_TMP/dump.json"
DUMP="$GHOSTTY_DOCK_DEBUG_DUMP"
CHURN_PID=

function stop_churn() {
    [ -n "$CHURN_PID" ] && kill "$CHURN_PID" 2>/dev/null && wait "$CHURN_PID" 2>/dev/null
    CHURN_PID=
}
trap 'stop_churn; dock_cleanup' EXIT

function wait_dump() {
    local secs=$1 expr=$2 i
    for ((i = 0; i < secs * 5; i++)); do
        [ -s "$DUMP" ] && jq -e "$expr" "$DUMP" >/dev/null 2>&1 && return 0
        sleep 0.2
    done
    return 1
}

# Returns once the app has handled every key sent so far. "Settled for a
# second" is not enough: under load the app can sit on queued keys for
# longer than that, and closing "rows - 1" tabs on top of a queued
# ctrl+shift+w closes the last tab mid-round. Keys are handled in
# order, so once a command typed into a terminal has run, every key before
# it has too. A dropped key (no terminal focused) is typed again.
function barrier() {
    local f="$DOCK_TMP/mark.$1" i
    for _ in 1 2 3; do
        xdotool type --delay 10 " touch $f"
        xdotool key Return
        for ((i = 0; i < 50; i++)); do
            [ -e "$f" ] && return 0
            sleep 0.2
        done
    done
    return 1
}

# The number of rows once every key sent has been handled and the dump has
# not changed for a second.
function settled_rows() {
    barrier "$1" || {
        echo "      (no terminal ran the barrier command $1: build/screenshots/stress-barrier-$1.png)" >&2
        dock_shot "stress-barrier-$1"
    }
    local prev="" cur i
    for ((i = 0; i < 20; i++)); do
        sleep 0.5
        cur=$(jq -c '[.windows[0].rows | length, ([.windows[0].rows[].tab] | sort)]' "$DUMP" 2>/dev/null)
        [ -n "$cur" ] && [ "$cur" = "$prev" ] && break
        prev=$cur
        sleep 0.5
    done
    jq '.windows[0].rows | length' "$DUMP" 2>/dev/null
}

function alive() { kill -0 "$DOCK_PID" 2>/dev/null; }

# Writes, rewrites and deletes session files until killed: fake surfaces and
# the real ones listed in the debug surfaces file.
function churn() {
    local i=0 s st
    local statuses=(running waiting done idle)
    while :; do
        i=$((i + 1))
        s="fake$((i % 7))"
        if [ $((RANDOM % 2)) = 0 ] && [ -s "$GHOSTTY_DOCK_DEBUG_SURFACES" ]; then
            s=$(awk -F'\t' '{ print $3 }' "$GHOSTTY_DOCK_DEBUG_SURFACES" 2>/dev/null | shuf -n 1)
            [ -n "$s" ] || s="fake0"
        fi
        st=${statuses[$((RANDOM % 4))]}
        case $((RANDOM % 4)) in
        0) rm -f "$GHOSTTY_DOCK_STATE/sessions/srf-$s.json" ;;
        1) printf '{"status":"runn' >"$GHOSTTY_DOCK_STATE/sessions/srf-$s.json" ;;
        *) dock_fake_session "$s" "$st" "p$((i % 5))" 2>/dev/null ;;
        esac
        sleep 0.05
    done
}

function show_log() {
    grep -E "$CRASH_RE" "$DOCK_TMP/app.log" | head -10 | sed 's/^/      /'
}

# The app's log is kept: build/stress-app.log.
function keep_log() {
    mkdir -p "$DOCK_ROOT/build" && cp "$DOCK_TMP/app.log" "$DOCK_ROOT/build/stress-app.log" 2>/dev/null
}

dock_launch "$DOCK_BIN"
WID=$(dock_wait_window 30) || { fail "the window opens"; cat "$DOCK_TMP/app.log"; finish; exit 1; }
ok "the window opens"
wait_dump 20 '.windows[0].rows | length == 1' && ok "one row at the start" || fail "one row at the start"
xdotool windowactivate --sync "$WID" 2>/dev/null || xdotool windowfocus "$WID"
sleep 1

churn &
CHURN_PID=$!

for ((r = 1; r <= ROUNDS; r++)); do
    alive || break
    # Five new tabs, 0.15 s apart. A key that lands while no terminal has
    # the focus is dropped (Ghostty's keybinds live on the surface), so top
    # up until there are six, counting only once every key has landed.
    for _ in 1 2 3 4 5; do xdotool key ctrl+shift+t; sleep "$GAP"; done
    for ((a = 1; a <= 5; a++)); do
        n=$(settled_rows "$r.open.$a")
        [ -n "$n" ] && [ "$n" -lt 6 ] || break
        for ((k = n; k < 6; k++)); do xdotool key ctrl+shift+t; sleep "$GAP"; done
    done
    wait_dump 10 '.windows[0].rows | length == 6' || fail "round $r: six rows after opening five tabs"
    # Open and close straight away, five times: net zero, and with five
    # spare tabs a dropped key never closes the last one.
    for _ in 1 2 3 4 5; do xdotool key ctrl+shift+t ctrl+shift+w; sleep "$GAP"; done
    # Close down to one tab, 0.15 s apart (again, dropped keys are retried).
    for ((a = 1; a <= 5; a++)); do
        n=$(settled_rows "$r.close.$a")
        [ -n "$n" ] && [ "$n" -gt 1 ] || break
        for ((k = 1; k < n; k++)); do xdotool key ctrl+shift+w; sleep "$GAP"; done
    done
    if alive && wait_dump 15 '.windows[0].rows | length == 1'; then
        ok "round $r: the app survives, one row left"
    else
        if alive; then
            fail "round $r: one row left (app alive)"
        else
            wait "$DOCK_PID"
            code=$?
            DOCK_PID=
            fail "round $r: the app survives (it exited with $code)"
            show_log
            tail -5 "$DOCK_TMP/app.log" | sed 's/^/      log: /'
            break
        fi
    fi
done

stop_churn

# The last tab: the window closes and the app quits on its own.
if [ -n "$DOCK_PID" ] && alive; then
    xdotool key ctrl+shift+w
    for _ in $(seq 75); do alive || break; sleep 0.2; done
    if alive; then
        fail "closing the last tab quits the app"
    else
        wait "$DOCK_PID"
        code=$?
        DOCK_PID=
        [ "$code" = 0 ] && ok "closing the last tab quits the app cleanly (exit 0)" ||
            fail "closing the last tab quits the app cleanly (exit $code)"
    fi
fi

keep_log
if grep -E "$CRASH_RE" "$DOCK_TMP/app.log" >/dev/null; then
    fail "no crash, assertion or critical warning in the log"
    show_log
else
    ok "no crash, assertion or critical warning in the log"
fi
finish
