#!/usr/bin/env bash
# Ghostty Dock notifications on Linux, headless (the notify package):
#
#   DOCK_BIN=<tree>/zig-out/bin/ghostty bash tests/linux/notify-test.sh
#
# A stand-in desktop (tests/linux/fake-notifyd.py) owns
# org.freedesktop.Notifications and org.gnome.Mutter.IdleMonitor on the
# test's private bus; dbus-monitor watches the Unity LauncherEntry badge.
# Fake session files drive the rows; the app's own debug lines
# (GHOSTTY_DOCK_DEBUG_NOTIFY) and the dump say what it did.
# Screenshots: build/screenshots/notify-*.png.

source "$(dirname "$0")/lib.sh"
dock_headless bash "$0" "$@"

for cmd in jq xdotool import python3 gdbus dbus-monitor; do
    command -v "$cmd" >/dev/null || { echo "$cmd is required" >&2; exit 1; }
done
[ -x "$DOCK_BIN" ] || { echo "no app at $DOCK_BIN" >&2; exit 1; }

dock_sandbox
export GHOSTTY_DOCK_DEBUG_SURFACES="$DOCK_TMP/surfaces.tsv"
export GHOSTTY_DOCK_DEBUG_DUMP="$DOCK_TMP/dump.json"
export GHOSTTY_DOCK_DEBUG_NOTIFY="$DOCK_TMP/notify.jsonl"
SURF="$GHOSTTY_DOCK_DEBUG_SURFACES"
DUMP="$GHOSTTY_DOCK_DEBUG_DUMP"
EVENTS="$GHOSTTY_DOCK_DEBUG_NOTIFY"
DAEMON_LOG="$DOCK_TMP/notifyd.jsonl"
IDLE_FILE="$DOCK_TMP/idle-ms"
BADGE_LOG="$DOCK_TMP/badge.log"
NOTICES="$GHOSTTY_DOCK_STATE/notices.json"
: >"$EVENTS"
: >"$DAEMON_LOG"
echo 60000 >"$IDLE_FILE"

# One row muted before launch (Mute Notifications writes the same key).
mkdir -p "$XDG_CONFIG_HOME/ghostty-dock"
echo '{"dock.rowMeta":{"sid-quiet":{"muted":true}}}' >"$XDG_CONFIG_HOME/ghostty-dock/settings.json"

python3 "$(dirname "$0")/fake-notifyd.py" "$DAEMON_LOG" "$IDLE_FILE" &
DAEMON_PID=$!
dbus-monitor --session "type='signal',interface='com.canonical.Unity.LauncherEntry'" >"$BADGE_LOG" 2>&1 &
MONITOR_PID=$!
trap 'kill $DAEMON_PID $MONITOR_PID 2>/dev/null; dock_cleanup' EXIT
for _ in $(seq 50); do grep -q '"org.freedesktop.Notifications"' "$DAEMON_LOG" && break; sleep 0.1; done

function wait_for() { # secs, command...
    local secs=$1 i
    shift
    for ((i = 0; i < secs * 5; i++)); do
        "$@" >/dev/null 2>&1 && return 0
        sleep 0.2
    done
    return 1
}
function check() { # name, secs, command...
    local name=$1 secs=$2
    shift 2
    if wait_for "$secs" "$@"; then ok "$name"; else fail "$name"; fi
}
function dump_has() { [ -s "$DUMP" ] && jq -e "$1" "$DUMP"; }
function notified() { jq -se "[.[] | select(.ev == \"Notify\")] | $1" "$DAEMON_LOG"; }
function event() { jq -se "[.[]] | $1" "$EVENTS"; }
function notices_has() { [ -s "$NOTICES" ] && jq -e "$1" "$NOTICES"; }
function badge_is() { # count: the last Update signal says it
    awk '/member=Update/ { c = "" } /int64/ { c = $NF } /count-visible/ { v = 1 } END { print c }' "$BADGE_LOG" | grep -qx "$1"
}
function surface_of() { awk -F'\t' -v t="$1" '$1 == 0 && $2 == t { print $3; exit }' "$SURF"; }

# The app's own connection on the bus (it runs without a well-known name),
# to activate its actions as `gapplication action` would.
function app_bus_name() {
    local n
    for n in $(gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus \
        --method org.freedesktop.DBus.ListNames | grep -o "':[0-9.]*'" | tr -d "'"); do
        if gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus \
            --method org.freedesktop.DBus.GetConnectionUnixProcessID "$n" 2>/dev/null | grep -q "uint32 $DOCK_PID,"; then
            echo "$n"
            return 0
        fi
    done
    return 1
}
function app_action() { # name, [string parameter as GVariant text]
    local params="[]"
    [ $# -ge 2 ] && params="[<$2>]"
    gdbus call --session --dest "$APP_NAME" --object-path "$APP_PATH" \
        --method org.freedesktop.Application.ActivateAction "$1" "$params" '{}' >/dev/null
}

dock_launch "$DOCK_BIN"
WID=$(dock_wait_window 30) || { fail "the window opens"; cat "$DOCK_TMP/app.log"; finish; exit 1; }
ok "the window opens"
wait_for 20 dump_has '.windows[0].rows | length == 1'
xdotool key ctrl+shift+t
wait_for 15 dump_has '.windows[0].rows | length == 2'
xdotool key ctrl+shift+t
wait_for 15 dump_has '.windows[0].rows | length == 3'
for _ in $(seq 25); do [ "$(awk 'END { print NR }' "$SURF")" = 3 ] && break; sleep 0.2; done
S0=$(surface_of 0)
S1=$(surface_of 1)
S2=$(surface_of 2)
[ -n "$S0" ] && [ -n "$S1" ] && [ -n "$S2" ] && ok "three tabs" || { fail "three tabs"; finish; exit 1; }

APP_NAME=$(app_bus_name) && ok "the app is on the bus ($APP_NAME)" || fail "the app is on the bus"
APP_PATH=$(gdbus introspect --session --dest "$APP_NAME" --object-path / --recurse 2>/dev/null |
    grep -o 'node /consulting/cloudscale/[a-z_]*' | head -1 | cut -d' ' -f2)
[ -n "$APP_PATH" ] || APP_PATH=/consulting/cloudscale/ghosttydock_debug

# Everyone running; the third tab is selected.
dock_fake_session "$S0" running alpha
dock_fake_session "$S1" running quiet
dock_fake_session "$S2" running gamma
check "the rows run" 10 dump_has '[.windows[0].rows[].status] == ["running","running","running"]'
check "nothing is said at launch or for running" 2 notified 'length == 0'

# alpha (not the tab on screen) needs you: a notification with Allow / Deny.
dock_fake_session "$S0" waiting alpha
check "a session that needs you is notified, titled with its name" 10 \
    notified 'map(select(.summary == "alpha")) | length == 1 and .[0].body == "Allow Bash: npm test"'
check "the notification has Allow and Deny, and a click goes to the tab" 2 \
    notified 'map(select(.summary == "alpha"))[0].actions as $a |
              ($a | index("default")) != null and ($a | index("Allow")) != null and ($a | index("Deny")) != null'
check "Allow answers through app.dock-answer with the surface and the wait" 2 \
    notified "map(select(.summary == \"alpha\"))[0].actions | map(select(startswith(\"app.dock-answer\"))) | .[0] | test(\"$S0.*allow\")"
check "the 🔔 keeps it" 5 notices_has 'map(select(.title == "alpha" and .waiting and (.read | not))) | length == 1'
check "the Ubuntu Dock badge says 1" 5 badge_is 1
check "the badge is for the app's desktop file" 2 grep -q 'application://consulting.cloudscale.ghosttydock' "$BADGE_LOG"

# quiet is muted: no notification, but the 🔔 still gets its line.
dock_fake_session "$S1" waiting quiet
check "the 🔔 logs a muted session" 10 notices_has 'map(select(.title == "quiet")) | length == 1'
check "the badge counts both" 5 badge_is 2
sleep 0.5
check "a muted session is not notified" 1 notified 'map(select(.summary == "quiet")) | length == 0'
dock_shot notify-muted

# alpha finishes: "Finished".
dock_fake_session "$S0" done alpha
check "a finished session is notified" 10 notified 'map(select(.summary == "alpha" and .body == "Finished")) | length == 1'
check "the badge drops to 1" 5 badge_is 1
check "the 🔔 has the finished line" 5 notices_has 'map(select(.title == "alpha" and .body == "Finished")) | length == 1'

# Clicking the notification (its default action) goes to alpha's tab.
NID=$(jq -s 'map(select(.ev == "Notify" and .summary == "alpha")) | last | .id' "$DAEMON_LOG")
gdbus call --session --dest org.freedesktop.Notifications --object-path /org/freedesktop/Notifications \
    --method test.Control.Invoke "$NID" default >/dev/null
check "a click on the notification calls app.dock-focus with alpha's surface" 5 event "any(.ev == \"focus\" and .surface == \"$S0\")"
check "and selects alpha's tab" 5 dump_has '[.windows[0].rows[] | select(.selected) | .name] == ["alpha"]'
check "going to alpha marks its 🔔 lines read" 5 notices_has 'map(select(.title == "alpha" and (.read | not))) | length == 0'

# ghostty-dock notify: app.dock-notify.
app_action dock-notify "'{\"title\":\"Deploy done\",\"body\":\"prod is on 1.4.2\"}'"
check "app.dock-notify posts a notification" 5 notified 'map(select(.summary == "Deploy done" and .body == "prod is on 1.4.2")) | length == 1'
check "and a 🔔 line" 5 notices_has 'map(select(.title == "Deploy done")) | length == 1'

# Ctrl+Alt+J's app action: the next session that needs you (quiet).
app_action dock-next-waiting
check "app.dock-next-waiting goes to the session that needs you" 5 \
    dump_has '[.windows[0].rows[] | select(.selected) | .name] == ["quiet"]'

# The row menu has Mute / Unmute Notifications (a picture: the menu's
# place depends on the theme). quiet is muted: Unmute.
# quiet is the third row; a Debug build's banner (blue, across the top)
# pushes the rows down (as in cost-test.sh).
eval "$(xdotool getwindowgeometry --shell "$WID")"
ROWY=$((Y + 288))
PIX=$(convert "$DOCK_SHOTS/notify-muted.png" -format '%[pixel:p{800,112}]' info: 2>/dev/null)
B=$(echo "$PIX" | sed -n 's/^srgb(\([0-9]*\),\([0-9]*\),\([0-9]*\))$/\3 \1/p')
[ -n "$B" ] && [ "${B% *}" -gt $((${B#* } + 30)) ] && ROWY=$((ROWY + 42))
xdotool mousemove $((X + 120)) "$ROWY" click 3
sleep 0.8
dock_shot notify-row-menu
# Unmute is the row section's third item (32 px each), after the personal
# package's Rename… (order 10) and Pin to the Top (20); above that section
# sits the session section: the assorted package's Compact (Pauseless) and
# a separator (45 px), with the rows package's View Prompts, the changes
# package's View Changes, Restart Session and Undock to Its Own Window
# (4 x 32) between them.
xdotool mousemove $((X + 120)) $((ROWY + 23 + 45 + 4 * 32 + 2 * 32)) click 1
check "Unmute Notifications clears the row's muted flag" 5 event 'any(.ev == "mute" and .key == "sid-quiet" and (.muted | not))'
check "and saves it" 5 jq -e '(.["dock.rowMeta"]["sid-quiet"].muted // false) == false' "$XDG_CONFIG_HOME/ghostty-dock/settings.json"
xdotool key Escape
sleep 0.3

# The 🔔 list.
app_action dock-bell
check "the 🔔 list opens" 5 event 'any(.ev == "bell-open" and .count >= 4)'
sleep 0.5
dock_shot notify-bell
xdotool key Escape

# Bringing the window up: only from another app. Another app takes the keyboard (no window manager here: a small GTK
# window presents itself), as switching away does.
GDK_BACKEND=x11 python3 "$(dirname "$0")/focus-thief.py" >/dev/null 2>&1 &
THIEF_PID=$!
trap 'kill $DAEMON_PID $MONITOR_PID $THIEF_PID 2>/dev/null; dock_cleanup' EXIT
THIEF=$(for _ in $(seq 40); do xdotool search --name "^another app$" 2>/dev/null | head -1 && break; sleep 0.25; done)
[ -n "$THIEF" ] && xdotool windowfocus "$THIEF" 2>/dev/null
# Nothing typed for a minute (the stand-in idle monitor), so it need not wait.
echo 60000 >"$IDLE_FILE"
sleep 4  # past "just left" (3 s), which only chimes
dock_fake_session "$S1" running quiet
sleep 1
ACTIVE=$(jq -s 'map(select(.ev == "active")) | last | .active' "$EVENTS")
echo "      (window active: $ACTIVE)"
dock_fake_session "$S2" waiting gamma
if [ "$ACTIVE" = false ]; then
    check "raise: held back while a session is still running" 10 event 'any(.ev == "raise" and .step == "wait" and .ms == 2000)'
    dock_fake_session "$S1" idle quiet
    check "raise: the heads-up comes once none is running, with Show now and Not now" 10 \
        notified 'map(select(.summary == "gamma needs an answer")) | length == 1 and (.[0].actions | index("Show now")) != null and (.[0].actions | index("Not now")) != null'
    check "raise: 3 s later the window comes up" 10 event 'any(.ev == "raise" and .step == "front")'
    check "raise: on gamma's tab" 5 dump_has '[.windows[0].rows[] | select(.selected) | .name] == ["gamma"]'
    # (Whether it then has the keyboard is the window manager's call; there
    # is none here.)
    sleep 2
    dock_shot notify-raised
    kill $THIEF_PID 2>/dev/null
else
    check "raise: never while you are in the window" 10 event 'any(.ev == "event" and .key == "sid-gamma")'
    sleep 1
    check "raise: nothing is raised" 1 event 'all(.ev != "raise" or .step == "drop")'
fi

kill "$DOCK_PID" 2>/dev/null
wait "$DOCK_PID" 2>/dev/null
grep -E "panic|Segmentation|CRITICAL" "$DOCK_TMP/app.log" >/dev/null &&
    { fail "no crash or critical warning in the log"; grep -E "panic|Segmentation|CRITICAL" "$DOCK_TMP/app.log" | head -5; } ||
    ok "no crash or critical warning in the log"
if [ "$DOCK_FAILS" -gt 0 ]; then
    echo "--- events"; cat "$EVENTS"; echo "--- daemon"; cat "$DAEMON_LOG"
    echo "--- badge"; grep -E "Update|int64|boolean" "$BADGE_LOG" | tail -12
fi
finish
