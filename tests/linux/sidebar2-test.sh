#!/usr/bin/env bash
# The December sidebar changes (the Mac's DockSessions / DockOrdering /
# DockSidebarView), headless:
#   1. rows never move by themselves: in the order you drag, a new row is
#      fixed where it appears and a tab keeps its place when its key
#      changes (shell -> claude session, a session restarted); its colour
#      goes with it only within one folder;
#   2. dragging a row does not send a new on-top session to the bottom;
#   3. the list keeps its scroll position when you click another row;
#   4. a tab showing Claude's "Do you trust this folder?" is a session
#      waiting on you, named for its folder;
#   5. the Find field is taller with a bigger font;
#   6. restore neither reopens nor lists as missing a session you closed.
#
#   DOCK_BIN=<tree>/zig-out/bin/ghostty bash tests/linux/sidebar2-test.sh
#
# Reads GHOSTTY_DOCK_DEBUG_SURFACES / _DUMP (rows, "scroll"), _PERSONAL
# (colours), _HISTORY (the Find dialog) and <dump>.restore.
# Screenshots: build/screenshots/sidebar2-*.png.

source "$(dirname "$0")/lib.sh"
dock_headless bash "$0" "$@"

for cmd in jq xdotool import gdbus; do
    command -v "$cmd" >/dev/null || { echo "$cmd is required" >&2; exit 1; }
done
[ -x "$DOCK_BIN" ] || { echo "no app at $DOCK_BIN" >&2; exit 1; }

dock_sandbox
unset GHOSTTY_DOCK_SURFACE CLAUDECODE
export GHOSTTY_DOCK_DEBUG_SURFACES="$DOCK_TMP/surfaces.tsv"
export GHOSTTY_DOCK_DEBUG_DUMP="$DOCK_TMP/dump.json"
export GHOSTTY_DOCK_DEBUG_PERSONAL="$DOCK_TMP/personal.json"
export GHOSTTY_DOCK_DEBUG_HISTORY="$DOCK_TMP/history.json"
SURF="$GHOSTTY_DOCK_DEBUG_SURFACES"
DUMP="$GHOSTTY_DOCK_DEBUG_DUMP"
PERS="$GHOSTTY_DOCK_DEBUG_PERSONAL"
SETTINGS="$XDG_CONFIG_HOME/ghostty-dock/settings.json"
ST="$GHOSTTY_DOCK_STATE"
W="$DOCK_TMP/work"
mkdir -p "$W/newproj" "$W/otherproj" "$W/trustme" "$W/alpha" "$W/beta"

# Waits up to $1 s for jq expression $2 on file $3.
function wait_json() {
    local secs=$1 expr=$2 file=$3 i
    for ((i = 0; i < secs * 5; i++)); do
        [ -s "$file" ] && jq -e "$expr" "$file" >/dev/null 2>&1 && return 0
        sleep 0.2
    done
    return 1
}

# check <name> <secs> <file> <jq expr>
function check() {
    local name=$1 secs=$2 file=$3 expr=$4
    if wait_json "$secs" "$expr" "$file"; then ok "$name"; else
        fail "$name"
        echo "      wanted: $expr"
        case "$file" in
        "$DUMP") jq -c '.windows[0] | {selected_position, scroll, scroll_max, rows: [.rows[] | {key, name, status, selected}]}' "$file" 2>/dev/null | sed 's/^/      got: /' ;;
        "$PERS") jq -c '[.windows[0].rows[] | {key, tag}]' "$file" 2>/dev/null | sed 's/^/      got: /' ;;
        *) head -c 800 "$file" 2>/dev/null | sed 's/^/      got: /'; echo ;;
        esac
    fi
}

function app_bus() {
    local n pid
    for n in $(gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus \
        --method org.freedesktop.DBus.ListNames | grep -o "':1\.[0-9]*'" | tr -d "'"); do
        pid=$(gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus \
            --method org.freedesktop.DBus.GetConnectionUnixProcessID "$n" 2>/dev/null | grep -o '[0-9]\+' | tail -1)
        [ "$pid" = "$DOCK_PID" ] && { echo "$n"; return 0; }
    done
    return 1
}

# app.<name> with a string; \t in it is a tab.
function act() {
    gdbus call --session --dest "$BUS" --object-path "$APP_PATH" \
        --method org.gtk.Actions.Activate "$1" "[<'$2'>]" "{}" >/dev/null
}

function surface_of() {
    awk -F'\t' -v t="$1" '$1 == 0 && $2 == t { print $3; exit }' "$SURF"
}

function ntabs() {
    awk -F'\t' '$1 == 0 { t[$2] = 1 } END { print length(t) }' "$SURF" 2>/dev/null
}

# Opens a tab and waits for it.
function new_tab() {
    local want
    want=$(($(ntabs) + 1))
    xdotool key ctrl+shift+t
    for _ in $(seq 50); do [ "$(ntabs)" -ge "$want" ] && return 0; sleep 0.2; done
    return 1
}

# Starts the app and waits for $1 tabs.
function start_app() {
    local tabs=$1 i
    rm -f "$SURF" "$DUMP" "$PERS"
    dock_launch "$DOCK_BIN"
    WID=$(dock_wait_window 30) || { fail "the window opens"; cat "$DOCK_TMP/app.log"; finish; exit 1; }
    xdotool windowactivate --sync "$WID" 2>/dev/null || xdotool windowfocus "$WID"
    sleep 1
    for _ in $(seq 50); do [ "$(ntabs)" -ge 1 ] && break; sleep 0.2; done
    for ((i = 1; i < tabs; i++)); do new_tab; done
    APP_PATH=/consulting/cloudscale/ghosttydock_debug
    BUS=""
    for _ in $(seq 25); do BUS=$(app_bus) && break; sleep 0.2; done
    if [ -n "$BUS" ] && gdbus introspect --session --dest "$BUS" --object-path "$APP_PATH" 2>/dev/null | grep -q 'org\.gtk\.Actions'; then :; else
        APP_PATH=/consulting/cloudscale/ghosttydock
    fi
}

function stop_app() {
    kill "$DOCK_PID" 2>/dev/null
    wait "$DOCK_PID" 2>/dev/null
    DOCK_PID=""
    if grep -E "panic|Segmentation|CRITICAL" "$DOCK_TMP/app.log" >/dev/null; then
        fail "no crash or critical warning in the log ($1)"
        grep -E "panic|Segmentation|CRITICAL" "$DOCK_TMP/app.log" | head -5
    else
        ok "no crash or critical warning in the log ($1)"
    fi
}

# The rows' keys as shown, comma-separated.
function shown_keys() {
    jq -r '[.windows[0].rows[].key] | join(",")' "$DUMP" 2>/dev/null
}

# The row index of key $1.
function index_of() {
    jq -r --arg k "$1" '[.windows[0].rows[].key] | index($k)' "$DUMP" 2>/dev/null
}

# ---------------------------------------------------------------------------
# 1 and 2. Rows never move by themselves (the order you drag).
start_app 3
S0=$(surface_of 0)
S1=$(surface_of 1)
S2=$(surface_of 2)
[ -n "$S0" ] && [ -n "$S1" ] && [ -n "$S2" ] && ok "three tabs" || fail "three tabs ($S0 $S1 $S2)"
check "three shell rows" 10 "$DUMP" '(.windows[0].rows | length) == 3'

act dock-move "$S2\tup"
check "Move Up: the sort becomes the order you drag" 5 "$SETTINGS" \
    '.["dock.order"] == "manual" and (.["dock.manualOrder"] | length) == 3'
wait_json 5 '(.windows[0].rows | length) == 3' "$DUMP"
BEFORE=$(shown_keys)

# A new tab, shown on top (New sessions go: at the top, the default), is
# written into the dragged order there.
new_tab
S3=$(surface_of 3)
check "a new tab's row is on top" 10 "$DUMP" ".windows[0].rows[0].key == \"srf:$S3\""
check "...and fixed there in dock.manualOrder" 5 "$SETTINGS" ".[\"dock.manualOrder\"][0] == \"srf:$S3\""
check "the other rows kept their order" 5 "$DUMP" "[.windows[0].rows[1:][].key] | join(\",\") == \"$BEFORE\""

# Its key changes (claude starts in it): it keeps its place.
dock_fake_session "$S3" idle newproj "$W/newproj"
check "claude started in the new tab: still on top, now its session" 10 "$DUMP" '.windows[0].rows[0].key == "sid-newproj"'
check "the dragged order has the session in the shell's place" 5 "$SETTINGS" \
    '.["dock.manualOrder"][0] == "sid-newproj" and ([.["dock.manualOrder"][] | select(startswith("srf:'"$S3"'"))] | length) == 0'
# A row in the middle too.
MID=$(jq -r '.windows[0].rows[2].key' "$DUMP")
MIDS=${MID#srf:}
dock_fake_session "$MIDS" idle midproj "$W/alpha"
check "a row in the middle whose key changes stays in the middle" 10 "$DUMP" '.windows[0].rows[2].key == "sid-midproj"'
ORDER1=$(shown_keys)

# Its colour goes with it only within one folder; its place always.
act dock-colour "$S3\tred"
check "the session is red" 5 "$PERS" '.windows[0].rows[] | select(.key == "sid-newproj") | .tag == "red"'
dock_fake_session "$S3" idle other "$W/otherproj"
check "the tab's session changed to one in another folder: same place" 10 "$DUMP" '.windows[0].rows[0].key == "sid-other"'
check "...without the other folder's colour" 5 "$PERS" '.windows[0].rows[] | select(.key == "sid-other") | .tag == null'
check "...which the old session keeps" 5 "$SETTINGS" '.["dock.rowMeta"]["sid-newproj"].tag == "red"'
act dock-colour "$S3\tblue"
check "the new session is blue" 5 "$PERS" '.windows[0].rows[] | select(.key == "sid-other") | .tag == "blue"'
dock_fake_session "$S3" idle again "$W/otherproj"
check "a session restarted in the same folder: same place" 10 "$DUMP" '.windows[0].rows[0].key == "sid-again"'
check "...and its colour goes with it" 5 "$PERS" '.windows[0].rows[] | select(.key == "sid-again") | .tag == "blue"'
[ "$(jq -r '[.windows[0].rows[1:][].key] | join(",")' "$DUMP")" = "${ORDER1#*,}" ] &&
    ok "no other row moved" || fail "no other row moved (was $ORDER1, now $(shown_keys))"

# 2. Dragging a row leaves a new on-top session on top.
new_tab
S4=$(surface_of 4)
check "another new tab on top" 10 "$DUMP" ".windows[0].rows[0].key == \"srf:$S4\""
LAST=$(jq -r '.windows[0].rows[-1].key' "$DUMP")
act dock-move "${LAST#srf:}\tup"
check "Move Up of the last row: the new row is still on top" 5 "$DUMP" \
    ".windows[0].rows[0].key == \"srf:$S4\" and .windows[0].rows[-2].key == \"$LAST\""
sleep 0.5
dock_shot sidebar2-order
stop_app "the dragged order"

# ---------------------------------------------------------------------------
# 3-5. A short window with many tabs: the list scrolls.
printf 'confirm-close-surface = false\nwindow-width = 160\nwindow-height = 22\n' >"$XDG_CONFIG_HOME/ghostty/config"
jq '.["dock.order"] = "alphabetical"' "$SETTINGS" >"$SETTINGS.tmp" && mv "$SETTINGS.tmp" "$SETTINGS"
start_app 16
[ "$(ntabs)" -ge 16 ] && ok "sixteen tabs" || fail "sixteen tabs ($(ntabs))"
check "the list is longer than the sidebar" 10 "$DUMP" '.windows[0].scroll_max > 100'
eval "$(xdotool getwindowgeometry --shell "$WID")"
LIST_Y=$((HEIGHT / 2))
xdotool mousemove --window "$WID" 100 "$LIST_Y"
for _ in $(seq 15); do xdotool click 5; sleep 0.05; done
check "the wheel scrolls the list" 10 "$DUMP" '.windows[0].scroll > 50'
sleep 1
SCROLL=$(jq '.windows[0].scroll' "$DUMP")
SEL=$(jq '.windows[0].selected_position' "$DUMP")
# Click a row lower down (not the selected one).
xdotool mousemove --window "$WID" 100 $((HEIGHT - 120)) click 1
check "the click selects another row" 10 "$DUMP" ".windows[0].selected_position != $SEL"
sleep 1.5
check "the list keeps its scroll position ($SCROLL)" 5 "$DUMP" "(.windows[0].scroll - $SCROLL | fabs) < 2"
SEL=$(jq '.windows[0].selected_position' "$DUMP")
xdotool mousemove --window "$WID" 100 $((LIST_Y + 10)) click 1
check "another click, another row" 10 "$DUMP" ".windows[0].selected_position != $SEL"
sleep 1.5
check "the list still has not moved" 5 "$DUMP" "(.windows[0].scroll - $SCROLL | fabs) < 2"
dock_shot sidebar2-scroll

# 4. Claude's trust question in a plain tab: waiting, named for its folder.
xdotool mousemove --window "$WID" 800 200 click 1
sleep 0.3
xdotool type --delay 20 "cd '$W/trustme' && clear && printf 'Quick safety check: Is this a project you created or one you %s?\\n > 1. Yes, I %s this folder\\n' trust trust"
xdotool key Return
check "a tab asking Do you trust this folder? needs you, named for its folder" 15 "$DUMP" \
    '[.windows[0].rows[] | select(.status == "waiting" and .name == "trustme")] | length == 1'
dock_shot sidebar2-trust
xdotool type --delay 20 "clear"
xdotool key Return
check "once answered (the screen moved on) it is a shell again" 15 "$DUMP" \
    '[.windows[0].rows[] | select(.status == "waiting")] | length == 0'

# 5. Find (Ctrl+Shift+P): a taller field with a bigger font.
xdotool key ctrl+shift+p
sleep 0.8
xdotool type --delay 30 "a"
check "Find opens" 10 "$GHOSTTY_DOCK_DEBUG_HISTORY" '.find.open'
check "its field is at least 40 px tall" 5 "$GHOSTTY_DOCK_DEBUG_HISTORY" '.find.entry_height >= 40'
dock_shot sidebar2-find
xdotool key Escape
sleep 0.3
stop_app "scroll, trust and Find"

# ---------------------------------------------------------------------------
# 6. Restore: a session you close after it started is neither opened again
# nor listed as missing.
unset GHOSTTY_DOCK_NO_RESTORE
export GHOSTTY_DOCK_RESTORE_CHECK_SECS=10
FAKE="$DOCK_TMP/bin"
mkdir -p "$FAKE"
export FAKE_CLAUDE_LOG="$DOCK_TMP/claude.log"
cat >"$FAKE/claude" <<'EOF'
#!/usr/bin/env bash
# Records "<folder>\t<args>" and writes the hook's file, then stays.
sid="" prev=""
for a in "$@"; do
    case "$prev" in --resume | --session-id) sid="$a" ;; esac
    prev="$a"
done
{ printf '%s' "$PWD"; for a in "$@"; do printf '\t%s' "$a"; done; printf '\n'; } >>"$FAKE_CLAUDE_LOG"
f="$GHOSTTY_DOCK_STATE/sessions/srf-$GHOSTTY_DOCK_SURFACE.json"
now=$(date +%s)
jq -nc --arg k "srf-$GHOSTTY_DOCK_SURFACE" --arg sid "$sid" --arg cwd "$PWD" --arg n "${PWD##*/}" \
    --argjson now "$now" --argjson pid "$$" \
    '{key:$k,status:"idle",since:$now,updated:$now,created:$now,session_id:$sid,project:$cwd,cwd:$cwd,
      name:$n,claude_pid:$pid,ghostty_pid:null,tty:null,event:"Stop"}' >"$f.tmp" && mv "$f.tmp" "$f"
trap 'rm -f "$f"; exit 0' TERM HUP INT
while :; do sleep 1; done
EOF
chmod +x "$FAKE/claude"
export PATH="$FAKE:$PATH"
SA=aaaaaaaa-1111-4111-8111-111111111111
SB=bbbbbbbb-2222-4222-8222-222222222222
jq -n --arg w "$W" --arg sa "$SA" --arg sb "$SB" '
  {version: 1, saved: 0, windows: [
    {width: 1400, height: 900, selected: 1, tabs: [
      {s: "OLD-A", cwd: "\($w)/alpha"},
      {s: "OLD-B", cwd: "\($w)/beta", sid: $sb, argv: [], name: "beta"},
      {s: "OLD-C", cwd: "\($w)/alpha", sid: $sa, argv: [], name: "alpha"}]}]}' >"$ST/layout.json"
rm -f "$ST/missing-sessions.tsv"
start_app 1
check "the two sessions come back" 30 "$DUMP" \
    "[.windows[0].rows[].key] | (index(\"$SA\") != null and index(\"$SB\") != null)"
# Close beta's tab by hand once it has started.
check "beta's tab is selected" 10 "$DUMP" ".windows[0].rows[] | select(.key == \"$SB\") | .selected"
xdotool key ctrl+shift+w
check "its tab is gone" 10 "$DUMP" "[.windows[0].rows[].key] | index(\"$SB\") == null"
check "History has it as closed" 10 "$ST/history.json" "[.[] | select(.sessionId == \"$SB\")] | length == 1"
# Past the restore's check (10 s) and its second try (10 s more).
sleep 22
n=$(grep -c -- "--resume	$SB" "$FAKE_CLAUDE_LOG" 2>/dev/null)
[ "${n:-0}" = 1 ] && ok "the closed session is not opened again" || fail "the closed session is not opened again (ran ${n:-0} times)"
grep -q -- "$SB" "$ST/missing-sessions.tsv" 2>/dev/null &&
    fail "the closed session is not listed as missing" || ok "the closed session is not listed as missing"
check "the restore banner lists nothing missing" 5 "$DUMP.restore" '.missing == 0'
grep -q "was closed by hand" "$ST/restart-dock.log" 2>/dev/null &&
    ok "restart-dock.log says it was closed by hand" || fail "restart-dock.log says it was closed by hand"
check "the other session is still there" 5 "$DUMP" "[.windows[0].rows[].key] | index(\"$SA\") != null"
stop_app "restore"
pkill -f "$FAKE/claude" 2>/dev/null
finish
