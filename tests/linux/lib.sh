#!/usr/bin/env bash
# Shared helpers for tests/linux/*.sh. Source it:  source "$(dirname "$0")/lib.sh"
#
#   dock_headless <cmd...>   run cmd under Xvfb + a private D-Bus session, with
#                            HOME, XDG dirs and GHOSTTY_DOCK_STATE in a temp dir
#   dock_launch <ghostty>    start the app (inside dock_headless); sets DOCK_PID
#   dock_wait_window [secs]  wait for its X window; prints the window id
#   dock_shot <name>         screenshot to $DOCK_SHOTS/<name>.png
#   dock_fake_session <surface> <status> [name] [cwd]  write a srf-*.json
#   ok / fail / finish       TAP-ish reporting; finish exits non-zero on failure

DOCK_ROOT=${DOCK_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}
DOCK_BIN=${DOCK_BIN:-$DOCK_ROOT/vendor/ghostty/zig-out/bin/ghostty}
DOCK_SHOTS=${DOCK_SHOTS:-$DOCK_ROOT/build/screenshots}
DOCK_FAILS=0
DOCK_PASSES=0

function ok() { DOCK_PASSES=$((DOCK_PASSES + 1)); echo "ok    $*"; }
function fail() { DOCK_FAILS=$((DOCK_FAILS + 1)); echo "FAIL  $*"; }
function finish() {
    echo "== $DOCK_PASSES passed, $DOCK_FAILS failed"
    [ "$DOCK_FAILS" -eq 0 ]
}

# A private world: nothing touches the real ~/.local/state or ~/.config.
function dock_sandbox() {
    DOCK_TMP=$(mktemp -d)
    export DOCK_REAL_HOME="$HOME"
    export HOME="$DOCK_TMP/home"
    export XDG_CONFIG_HOME="$HOME/.config" XDG_STATE_HOME="$HOME/.local/state"
    export XDG_DATA_HOME="$HOME/.local/share" XDG_CACHE_HOME="$HOME/.cache"
    export GHOSTTY_DOCK_STATE="$HOME/.local/state/ghostty-dock"
    mkdir -p "$GHOSTTY_DOCK_STATE/sessions" "$XDG_CONFIG_HOME/ghostty"
    # Quiet, fast, deterministic terminals.
    printf 'confirm-close-surface = false\nwindow-width = 160\nwindow-height = 45\n' >"$XDG_CONFIG_HOME/ghostty/config"
    # Tabs run in ghostty-dock-hold (Keep tabs running) and outlive the app:
    # a test that kills and relaunches the app would get its old tabs back.
    # Only a test of that sets DOCK_HOLD=1; the others run without a holder.
    [ -n "${DOCK_HOLD:-}" ] || export GHOSTTY_DOCK_HOLD_BIN="$DOCK_TMP/no-holder"
    # Loading… covers each window at startup until the sessions settle (up to
    # 40 s) and takes the clicks meant for it; only assorted-test.sh, which
    # tests it, sets DOCK_LOADING=1.
    [ -n "${DOCK_LOADING:-}" ] || export GHOSTTY_DOCK_NO_LOADING=1
    # A relaunch reopens the last run's tabs from layout.json (restore);
    # only the tests of that set DOCK_RESTORE=1.
    [ -n "${DOCK_RESTORE:-}" ] || export GHOSTTY_DOCK_NO_RESTORE=1
    # Permissions skipped is off by default; a test of the flags it adds
    # sets DOCK_BYPASS=1 to turn it on, as a user would in Settings.
    if [ -n "${DOCK_BYPASS:-}" ]; then
        mkdir -p "$XDG_CONFIG_HOME/claude-panel" &&
            printf 'CLAUDE_PANEL_BYPASS_PERMISSIONS=true\n' >"$XDG_CONFIG_HOME/claude-panel/options"
    fi
    trap 'dock_cleanup' EXIT
}

# Ends every holder this test's app left (they are listed per state dir).
function dock_end_holders() {
    local hold name pid attached cwd started child rest
    hold="$(dirname "$DOCK_BIN")/ghostty-dock-hold"
    [ -x "$hold" ] && [ -d "${GHOSTTY_DOCK_STATE:-/nonexistent}/hold" ] || return 0
    while IFS=$'\t' read -r name pid attached cwd started child rest; do
        [ -n "$name" ] || continue
        # Its program leads a session of its own (forkpty): what is left in
        # that session goes too. Only when it really is the session leader.
        local sid=""
        [ "$(ps -o sid= -p "$child" 2>/dev/null | tr -d ' ')" = "$child" ] && sid=$child
        "$hold" kill "$name" 2>/dev/null
        sleep 0.5
        kill -KILL "$pid" 2>/dev/null
        [ -n "$sid" ] && [ "$sid" -gt 1 ] && pkill -KILL -s "$sid" 2>/dev/null
    done < <("$hold" list 2>/dev/null)
    return 0
}

function dock_cleanup() {
    # Background helpers a test started inherit the GUI lock: end them with it.
    local j; for j in $(jobs -p); do kill "$j" 2>/dev/null; done
    [ -n "${DOCK_PID:-}" ] && kill "$DOCK_PID" 2>/dev/null
    dock_end_holders
    [ -n "${DOCK_TMP:-}" ] && rm -rf "$DOCK_TMP"
}

# Re-runs the calling script under Xvfb and a D-Bus session unless already there.
function dock_headless() {
    if [ -z "${DOCK_IN_XVFB:-}" ]; then
        export DOCK_IN_XVFB=1
        # At most DOCK_GUI_SLOTS (default 3) headless apps at once across
        # every agent and worktree: more llvmpipe apps at once starved the VM
        # until it stopped answering. Each slot has its own X display, so
        # parallel starts never race for one.
        local dir slot n=${DOCK_GUI_SLOTS:-3} waited=0
        dir="$(cd "$DOCK_ROOT/vendor" 2>/dev/null && pwd -P)"
        while :; do
            for ((slot = 0; slot < n; slot++)); do
                exec 8>"$dir/.gui.lock.$slot" || exit 1
                flock -n 8 && break 2
                exec 8>&-
            done
            sleep 1
            waited=$((waited + 1))
            [ "$waited" -lt "${DOCK_LOCK_WAIT:-1800}" ] ||
                { echo "gave up waiting for a GUI slot in $dir" >&2; exit 1; }
        done
        export DOCK_GUI_SLOT=$slot
        # This slot's display is ours now: an X server left on it by a killed
        # run is stale.
        local xlock=/tmp/.X$((90 + slot))-lock xpid
        if [ -e "$xlock" ]; then
            xpid=$(tr -dc 0-9 <"$xlock")
            [ -n "$xpid" ] && kill "$xpid" 2>/dev/null && sleep 0.5
            rm -f "$xlock" "/tmp/.X11-unix/X$((90 + slot))"
        fi
        exec xvfb-run -n $((90 + slot)) -s "-screen 0 1600x1000x24" dbus-run-session -- "$@"
    fi
}

function dock_launch() {
    local bin=${1:-$DOCK_BIN}
    shift
    export GDK_BACKEND=x11 LIBGL_ALWAYS_SOFTWARE=1
    # 8>&-: the app and its terminals must not inherit the GUI lock (vendor/.gui.lock).
    "$bin" --gtk-single-instance=false "$@" >"$DOCK_TMP/app.log" 2>&1 8>&- &
    DOCK_PID=$!
}

function dock_wait_window() {
    local secs=${1:-20} i wid
    for ((i = 0; i < secs * 4; i++)); do
        wid=$(xdotool search --pid "$DOCK_PID" --onlyvisible 2>/dev/null | head -1)
        [ -n "$wid" ] && { echo "$wid"; return 0; }
        sleep 0.25
    done
    return 1
}

function dock_shot() {
    mkdir -p "$DOCK_SHOTS" && import -window root "$DOCK_SHOTS/$1.png"
}

# The hook's file format (bin/ghostty-dock-hook record_state).
function dock_fake_session() {
    local surface=$1 status=$2 name=${3:-proj} cwd=${4:-/tmp/$3} now
    now=$(date +%s)
    jq -nc --arg k "srf-$surface" --arg st "$status" --arg n "$name" --arg cwd "$cwd" --argjson now "$now" \
        '{key:$k,status:$st,since:$now,updated:$now,created:$now,session_id:("sid-"+$n),project:$cwd,cwd:$cwd,
          name:$n,claude_pid:null,ghostty_pid:null,tty:null,event:"Stop",tool:null,
          prompt:(if $st=="waiting" then "Allow Bash: npm test" else null end),
          ask:(if $st=="waiting" then {kind:"permission"} else null end)}' \
        >"$GHOSTTY_DOCK_STATE/sessions/srf-$surface.json.tmp" &&
        mv "$GHOSTTY_DOCK_STATE/sessions/srf-$surface.json.tmp" "$GHOSTTY_DOCK_STATE/sessions/srf-$surface.json"
}
