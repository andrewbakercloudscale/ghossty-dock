#!/usr/bin/env bash
#
# A new tab opens in the folder of the tab it came from (Ctrl+Shift+T):
# after a `cd` in a shell (its OSC 7), and from a tab that runs a command
# with no shell to say where it is (as restore opens claude), which used
# to open in the home folder.
#
# usage: tests/linux/newtab-test.sh   (DOCK_BIN: the app, default vendor's)
source "$(dirname "$0")/lib.sh"
dock_headless bash "$0" "$@"
dock_sandbox
SURF="$DOCK_TMP/surfaces.tsv"
export GHOSTTY_DOCK_DEBUG_SURFACES="$SURF"
BIN=${DOCK_BIN:-$DOCK_ROOT/vendor/ghostty/zig-out/bin/ghostty}
mkdir -p "$DOCK_TMP/shell/folder" "$DOCK_TMP/command/folder"

# Types $1 into the selected tab and waits for the file it writes.
function pwd_of_new_tab() {
    local out="$DOCK_TMP/pwd-$1"
    xdotool key ctrl+shift+t
    sleep 3
    xdotool type --delay 20 "pwd > $out"
    xdotool key Return
    for _ in $(seq 25); do [ -s "$out" ] && break; sleep 0.2; done
    cat "$out" 2>/dev/null
}

dock_launch "$BIN"
WID=$(dock_wait_window 30) || { fail "the window opens"; cat "$DOCK_TMP/app.log"; finish; exit 1; }
xdotool windowactivate --sync "$WID" 2>/dev/null || xdotool windowfocus "$WID"
sleep 2

# 1. A shell that went somewhere.
xdotool type --delay 20 "cd $DOCK_TMP/shell/folder"
xdotool key Return
sleep 1.5
got=$(pwd_of_new_tab shell)
[ "$got" = "$DOCK_TMP/shell/folder" ] && ok "after a cd, a new tab opens in that folder" ||
    fail "after a cd, a new tab opens in that folder: got '$got'"

# 2. A tab running a command, no shell (ghostty-dock open --command, as
# restore opens a session).
"$DOCK_ROOT/bin/ghostty-dock" open "$DOCK_TMP/command/folder" --command "sleep 600" >/dev/null 2>&1 ||
    fail "ghostty-dock open"
sleep 3
xdotool windowactivate --sync "$WID" 2>/dev/null
got=$(pwd_of_new_tab command)
[ "$got" = "$DOCK_TMP/command/folder" ] && ok "from a tab running a command, a new tab opens in its folder" ||
    fail "from a tab running a command, a new tab opens in its folder: got '$got'"

grep -E "panic|Segmentation|CRITICAL" "$DOCK_TMP/app.log" >/dev/null &&
    fail "no crash or critical warning in the log" || ok "no crash or critical warning in the log"
finish
