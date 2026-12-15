#!/usr/bin/env bash
# The Linux core of Ghostty Dock, headless: the sidebar follows the tabs and
# the hook's session files.
#
#   bash tests/linux/core-test.sh            # after scripts/linux/dock-build.sh vendor/ghostty
#
# It starts the built app under Xvfb with two debug files
# (docs/linux-architecture.md, "Debug hooks"):
#   GHOSTTY_DOCK_DEBUG_SURFACES  window, tab, surface id, selected: one line per terminal
#   GHOSTTY_DOCK_DEBUG_DUMP      the sidebar as shown, as JSON (title, counts, rows)
# then writes fake srf-<surface>.json files for the real surface ids, opens
# and closes tabs with xdotool, and checks the dump after each step.
# Screenshots: build/screenshots/core-*.png.

source "$(dirname "$0")/lib.sh"
dock_headless bash "$0" "$@"

for cmd in jq xdotool import; do
    command -v "$cmd" >/dev/null || { echo "$cmd is required" >&2; exit 1; }
done
[ -x "$DOCK_BIN" ] || { echo "no app at $DOCK_BIN: run scripts/linux/dock-build.sh vendor/ghostty" >&2; exit 1; }

dock_sandbox
export GHOSTTY_DOCK_DEBUG_SURFACES="$DOCK_TMP/surfaces.tsv"
export GHOSTTY_DOCK_DEBUG_DUMP="$DOCK_TMP/dump.json"
SURF="$GHOSTTY_DOCK_DEBUG_SURFACES"
DUMP="$GHOSTTY_DOCK_DEBUG_DUMP"

# Waits up to $1 seconds for the jq expression $2 on the dump to be true.
function wait_dump() {
    local secs=$1 expr=$2 i
    for ((i = 0; i < secs * 5; i++)); do
        [ -s "$DUMP" ] && jq -e "$expr" "$DUMP" >/dev/null 2>&1 && return 0
        sleep 0.2
    done
    return 1
}

# The surface id of tab $1 (0-based) of the first window.
function surface_of() {
    awk -F'\t' -v t="$1" '$1 == 0 && $2 == t { print $3; exit }' "$SURF"
}

function check_dump() {
    local name=$1 secs=$2 expr=$3
    if wait_dump "$secs" "$expr"; then
        ok "$name"
    else
        fail "$name"
        echo "      wanted: $expr"
        jq -c '.windows[0] | {title, counts, filter, rows: [.rows[] | {name, status, text, prompt, tab}]}' "$DUMP" 2>/dev/null | sed 's/^/      got: /'
    fi
}

dock_launch "$DOCK_BIN"
WID=$(dock_wait_window 30) || { fail "the window opens"; cat "$DOCK_TMP/app.log"; finish; exit 1; }
ok "the window opens"

check_dump "the sidebar lists the first tab as a shell" 20 \
    '.windows[0].rows | length == 1 and .[0].status == "shell"'
# "1 Session", or "1" when the header's buttons leave no room (rows package).
check_dump "the header says 1 Session" 5 '.windows[0].title == "1 Session" or .windows[0].title == "1"'
[ "$(awk 'END { print NR }' "$SURF")" = 1 ] && ok "one surface is listed" || fail "one surface is listed"

# The terminal really has GHOSTTY_DOCK_SURFACE: ask the shell.
xdotool windowactivate --sync "$WID" 2>/dev/null || xdotool windowfocus "$WID"
sleep 1
xdotool type --delay 20 "echo \"\$GHOSTTY_DOCK_SURFACE\" > $DOCK_TMP/env0; echo \"\${BROWSER-unset}\" > $DOCK_TMP/browser0"
xdotool key Return
for _ in $(seq 50); do [ -s "$DOCK_TMP/env0" ] && break; sleep 0.2; done
S0=$(surface_of 0)
if [ -n "$S0" ] && [ "$(cat "$DOCK_TMP/env0" 2>/dev/null)" = "$S0" ]; then
    ok "the shell's GHOSTTY_DOCK_SURFACE is the surface's id ($S0)"
else
    fail "the shell's GHOSTTY_DOCK_SURFACE is the surface's id (env '$(cat "$DOCK_TMP/env0" 2>/dev/null)', app '$S0')"
fi

# Two more tabs.
xdotool key ctrl+shift+t
check_dump "a new tab adds a row" 15 '.windows[0].rows | length == 2'
xdotool key ctrl+shift+t
check_dump "and another" 15 '.windows[0].rows | length == 3'
check_dump "the newest tab is selected" 5 '[.windows[0].rows[] | select(.selected)] | length == 1 and .[0].tab == 2'
for _ in $(seq 25); do [ "$(awk 'END { print NR }' "$SURF")" = 3 ] && break; sleep 0.2; done
S1=$(surface_of 1)
S2=$(surface_of 2)
[ -n "$S1" ] && [ -n "$S2" ] && [ "$S0" != "$S1" ] && [ "$S1" != "$S2" ] &&
    ok "each tab has its own surface id" || fail "each tab has its own surface id ($S0 $S1 $S2)"
# The shells set their tabs' titles once they start; the rows follow at
# once (notify::title), not at the next 1 s tick. The window's title is the
# selected tab's.
for _ in $(seq 50); do
    WNAME=$(xdotool getwindowname "$WID" 2>/dev/null)
    [ -n "$WNAME" ] && [ "$WNAME" != Ghostty ] && break
    sleep 0.2
done
export WNAME
check_dump "the selected row's name follows its tab's title ($WNAME)" 1 \
    '$ENV.WNAME != "Ghostty" and ([.windows[0].rows[] | select(.selected) | .name] == [$ENV.WNAME])'
check_dump "every row is named after its folder, not the default title" 10 \
    '[.windows[0].rows[] | .name != "Ghostty"] | all'
dock_shot core-shells

# Sessions for the three tabs, in names that sort differently from the tabs.
dock_fake_session "$S0" waiting zeta
dock_fake_session "$S1" running alpha
dock_fake_session "$S2" done mid
check_dump "each tab shows its session's status" 10 \
    '[.windows[0].rows[] | {(.name): .status}] | add == {"zeta": "waiting", "alpha": "running", "mid": "finished"}'
check_dump "rows are alphabetical (the default sort)" 5 '[.windows[0].rows[].name] == ["alpha", "mid", "zeta"]'
check_dump "counters count each state" 5 \
    '.windows[0].counts | .waiting == 1 and .running == 1 and .finished == 1 and .idle == 0 and .shell == 0'
check_dump "the waiting row shows what it waits on" 5 \
    '.windows[0].rows[] | select(.name == "zeta") | .prompt == "Allow Bash: npm test" and (.text | startswith("needs you"))'
check_dump "status text says how long" 5 '.windows[0].rows[] | select(.name == "alpha") | .text | test("^running [0-9]+s$")'
dock_shot core-statuses

# A status changes.
dock_fake_session "$S1" waiting alpha
check_dump "a status change shows within a moment" 5 \
    '(.windows[0].rows[] | select(.name == "alpha") | .status == "waiting") and .windows[0].counts.waiting == 2'

# The session file goes: a shell again.
rm -f "$GHOSTTY_DOCK_STATE/sessions/srf-$S0.json"
check_dump "a tab whose session ended is a shell" 5 '.windows[0].counts.shell == 1 and .windows[0].counts.waiting == 1'

# A file whose claude is gone is removed (as on the Mac).
jq -nc --arg k "srf-$S0" '{key:$k,status:"running",since:1,name:"ghost",claude_pid:4999999}' \
    >"$GHOSTTY_DOCK_STATE/sessions/srf-$S0.json"
for _ in $(seq 30); do [ -e "$GHOSTTY_DOCK_STATE/sessions/srf-$S0.json" ] || break; sleep 0.2; done
[ ! -e "$GHOSTTY_DOCK_STATE/sessions/srf-$S0.json" ] && ok "a dead claude's file is pruned" || fail "a dead claude's file is pruned"

# Junk and half-written files are skipped, not fatal.
printf '{"status":"runn' >"$GHOSTTY_DOCK_STATE/sessions/srf-$S0.json"
sleep 1
check_dump "a half-written file is skipped" 5 '.windows[0].rows | length == 3'
rm -f "$GHOSTTY_DOCK_STATE/sessions/srf-$S0.json"

# Selecting a tab with the keyboard moves the sidebar's selection.
xdotool key ctrl+Page_Up
check_dump "the sidebar follows the selected tab" 5 '[.windows[0].rows[] | select(.selected) | .tab] == [1]'

# Closing a tab removes its row.
xdotool key ctrl+shift+w
check_dump "closing a tab removes its row" 10 '(.windows[0].rows | length == 2) and (.windows[0].title == "2 Sessions" or .windows[0].title == "2")'
# The tab bar animates the closed tab away (about 0.2 s); shoot after it.
sleep 1
dock_shot core-closed

kill "$DOCK_PID" 2>/dev/null
wait "$DOCK_PID" 2>/dev/null
grep -E "panic|Segmentation|CRITICAL" "$DOCK_TMP/app.log" >/dev/null &&
    { fail "no crash or critical warning in the log"; grep -E "panic|Segmentation|CRITICAL" "$DOCK_TMP/app.log" | head -5; } ||
    ok "no crash or critical warning in the log"
finish
