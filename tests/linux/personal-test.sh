#!/usr/bin/env bash
# The "personal" package, headless: rename, pin, colour and the terminal
# tint, Move Up/Down and the dragged order, groups (fold, rename, the
# needs-you count), child terminals, worktrees and the "Same folder as …"
# clash, and that what you set survives a restart.
#
#   DOCK_BIN=<tree>/zig-out/bin/ghostty bash tests/linux/personal-test.sh
#
# It drives the package's app actions over D-Bus (app.dock-colour,
# app.dock-rename, ...; see class/dock_personal.zig) and reads three debug
# files: GHOSTTY_DOCK_DEBUG_SURFACES and _DUMP (the core's) and
# GHOSTTY_DOCK_DEBUG_PERSONAL (groups, rows, terminal tints).
# Screenshots: build/screenshots/personal-*.png.

source "$(dirname "$0")/lib.sh"
dock_headless bash "$0" "$@"

for cmd in jq xdotool import gdbus git; do
    command -v "$cmd" >/dev/null || { echo "$cmd is required" >&2; exit 1; }
done
[ -x "$DOCK_BIN" ] || { echo "no app at $DOCK_BIN" >&2; exit 1; }

dock_sandbox
export GHOSTTY_DOCK_DEBUG_SURFACES="$DOCK_TMP/surfaces.tsv"
export GHOSTTY_DOCK_DEBUG_DUMP="$DOCK_TMP/dump.json"
export GHOSTTY_DOCK_DEBUG_PERSONAL="$DOCK_TMP/personal.json"
SURF="$GHOSTTY_DOCK_DEBUG_SURFACES"
PERS="$GHOSTTY_DOCK_DEBUG_PERSONAL"
SETTINGS="$XDG_CONFIG_HOME/ghostty-dock/settings.json"

# A repo two sessions share, each having edited a.txt (not committed), and
# a fake claude that says where and how it was started.
REPO="$DOCK_TMP/work/acme/api"
mkdir -p "$REPO" "$DOCK_TMP/work/zeta/web" "$HOME/bin"
git -C "$REPO" init -q && echo hi >"$REPO/a.txt"
mkdir -p "$HOME/.claude/projects/p"
for sid in sid-zeta sid-alpha; do
    printf '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Edit","input":{"file_path":"%s/a.txt"}}]}}\n' "$REPO" \
        >"$HOME/.claude/projects/p/$sid.jsonl"
done
printf '#!/bin/sh\necho "$PWD $*" >>%q\n' "$DOCK_TMP/claude.log" >"$HOME/bin/claude"
chmod +x "$HOME/bin/claude"
printf 'PATH="%s:$PATH"\n' "$HOME/bin" >"$HOME/.profile"
cp "$HOME/.profile" "$HOME/.bash_profile"

# Waits up to $1 seconds for the jq expression $2 on file $3 to be true.
function wait_json() {
    local secs=$1 expr=$2 file=$3 i
    for ((i = 0; i < secs * 5; i++)); do
        [ -s "$file" ] && jq -e "$expr" "$file" >/dev/null 2>&1 && return 0
        sleep 0.2
    done
    return 1
}

function check() {
    local name=$1 secs=$2 expr=$3
    if wait_json "$secs" "$expr" "$PERS"; then
        ok "$name"
    else
        fail "$name"
        echo "      wanted: $expr"
        jq -c '.windows[0] | {groups, rows: [.rows[] | {name, key, group, stub, shown, parent, pinned, tag, clash}]}' "$PERS" 2>/dev/null | sed 's/^/      got: /'
    fi
}

function check_settings() {
    local name=$1 secs=$2 expr=$3
    if wait_json "$secs" "$expr" "$SETTINGS"; then ok "$name"; else
        fail "$name"
        echo "      wanted: $expr"
        sed 's/^/      got: /' "$SETTINGS" 2>/dev/null | head -30
    fi
}

# The app's own D-Bus name (it runs with --gtk-single-instance=false, so
# it has only its unique name): the one whose process is ours.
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

# Starts the app and waits for $1 tabs (opening the rest).
function start_app() {
    local tabs=$1 i
    rm -f "$SURF" "$GHOSTTY_DOCK_DEBUG_DUMP" "$PERS"
    dock_launch "$DOCK_BIN"
    WID=$(dock_wait_window 30) || { fail "the window opens"; cat "$DOCK_TMP/app.log"; finish; exit 1; }
    xdotool windowactivate --sync "$WID" 2>/dev/null || xdotool windowfocus "$WID"
    sleep 1
    for ((i = 1; i < tabs; i++)); do
        xdotool key ctrl+shift+t
        for _ in $(seq 50); do [ "$(awk 'END { print NR }' "$SURF" 2>/dev/null)" -ge $((i + 1)) ] && break; sleep 0.2; done
    done
    APP_PATH=/consulting/cloudscale/ghosttydock_debug
    BUS=""
    for _ in $(seq 25); do BUS=$(app_bus) && break; sleep 0.2; done
    # introspect succeeds on a path nobody exports (an empty node): the
    # path is the app's only if its actions are there (a Debug build's is
    # .._debug, a release build's is not).
    if [ -n "$BUS" ] && gdbus introspect --session --dest "$BUS" --object-path "$APP_PATH" 2>/dev/null | grep -q 'org\.gtk\.Actions'; then :; else
        APP_PATH=/consulting/cloudscale/ghosttydock
    fi
    S0=$(surface_of 0)
    S1=$(surface_of 1)
    S2=$(surface_of 2)
}

function stop_app() {
    kill "$DOCK_PID" 2>/dev/null
    wait "$DOCK_PID" 2>/dev/null
    DOCK_PID=""
    grep -E "panic|Segmentation|CRITICAL" "$DOCK_TMP/app.log" >/dev/null &&
        { fail "no crash or critical warning in the log ($1)"; grep -E "panic|Segmentation|CRITICAL" "$DOCK_TMP/app.log" | head -5; } ||
        ok "no crash or critical warning in the log ($1)"
    # PERSONAL_KEEP_LOG=<prefix> keeps each run's log (the sandbox goes).
    [ -n "${PERSONAL_KEEP_LOG:-}" ] && cp "$DOCK_TMP/app.log" "$PERSONAL_KEEP_LOG-${1// /-}.log"
}

# ---------------------------------------------------------------------------
# 1. Three sessions; two share the repo.
start_app 3
[ -n "$BUS" ] && ok "the app is on D-Bus ($BUS)" || fail "the app is on D-Bus"
[ -n "$S0" ] && [ -n "$S1" ] && [ -n "$S2" ] && ok "three tabs" || fail "three tabs ($S0 $S1 $S2)"
dock_fake_session "$S0" waiting zeta "$REPO"
dock_fake_session "$S1" running alpha "$REPO"
dock_fake_session "$S2" done mid "$DOCK_TMP/work/zeta/web"
check "the rows are the sessions, alphabetical" 10 '[.windows[0].rows[].key] == ["sid-alpha", "sid-mid", "sid-zeta"]'
check "no groups by default: no headings" 5 '.windows[0].headings == false and (.windows[0].groups | length) == 1'

# Colour and the terminal tint (Subtle: 16% of red over Ghostty's #282c34).
act dock-colour "$S0\tred"
check "Colourise: the row is red" 5 '.windows[0].rows[] | select(.key == "sid-zeta") | .tag == "red"'
check "its terminal's background is tinted (#482f36)" 5 ".tints[\"$S0\"] == \"#482f36\""
check "the other terminals keep the app's background" 5 ".tints[\"$S1\"] == null"
check_settings "the colour is saved in dock.rowMeta" 5 '.["dock.rowMeta"]["sid-zeta"].tag == "red"'
[ "$(cat "$GHOSTTY_DOCK_STATE/backgrounds/sid-zeta" 2>/dev/null)" = "#482f36" ] &&
    ok "backgrounds/sid-zeta says the tint" || fail "backgrounds/sid-zeta says the tint ($(cat "$GHOSTTY_DOCK_STATE/backgrounds/sid-zeta" 2>/dev/null))"
act dock-colour "$S2\tviolet"
act dock-colour "$S1\tblue"
check "three colours" 5 '[.windows[0].rows[].tag] == ["blue", "violet", "red"]'

# Rename and pin.
act dock-rename "$S1\tBilling"
check "Rename…: the row takes the name" 5 '.windows[0].rows[] | select(.key == "sid-alpha") | .name == "Billing" and .renamed'
act dock-pin "$S2\ton"
check "Pin to the Top: first" 5 '.windows[0].rows[0].key == "sid-mid" and .windows[0].rows[0].pinned'

# The clash: both sessions in the repo edited a.txt, not committed.
check "Same folder as …: both rows in the repo clash on a.txt" 15 \
    '[.windows[0].rows[] | select(.clash != null) | {key, clash}] == [{"key": "sid-alpha", "clash": ["a.txt"]}, {"key": "sid-zeta", "clash": ["a.txt"]}]'
check "the other row does not" 2 '.windows[0].rows[] | select(.key == "sid-mid") | .clash == null'
sleep 0.5
dock_shot personal-colours

# The right-click menu (on the second row).
eval "$(xdotool getwindowgeometry --shell "$WID")"
xdotool mousemove --window "$WID" 120 150 click 3
sleep 1
dock_shot personal-menu
xdotool key Escape
sleep 0.5

# Move Up / Move Down: the sort becomes "As you drag them".
act dock-move "$S0\tup"
check "Move Up: zeta above Billing" 5 '[.windows[0].rows[].key] == ["sid-mid", "sid-zeta", "sid-alpha"]'
check_settings "the sort is now manual, with the dragged order" 5 \
    '.["dock.order"] == "manual" and .["dock.manualOrder"] == ["sid-mid", "sid-zeta", "sid-alpha"]'
act dock-move "$S0\tdown"
check "Move Down: back below Billing" 5 '[.windows[0].rows[].key] == ["sid-mid", "sid-alpha", "sid-zeta"]'

# A child terminal: listed just under its session, whatever the sort.
xdotool key ctrl+Page_Up ctrl+Page_Up
act dock-child-terminal "$S0"
check "Child Terminal Here…: a fourth row, under zeta" 10 \
    '(.windows[0].rows | length) == 4 and .windows[0].rows[3].parent == "sid-zeta" and .windows[0].rows[2].key == "sid-zeta"'
check "the child is selected" 5 '.windows[0].rows[3].selected'
sleep 0.5
dock_shot personal-child
# exit in the child: back on its session.
xdotool type --delay 30 "exit"
xdotool key Return
check "exit in the child lands back on its session" 10 \
    '(.windows[0].rows | length) == 3 and ([.windows[0].rows[] | select(.selected) | .key] == ["sid-zeta"])'
act dock-child-terminal "$S0"
check "another child" 10 '(.windows[0].rows | length) == 4 and .windows[0].rows[3].parent == "sid-zeta"'
CHILD=$(jq -r '.windows[0].rows[3].surfaces[0]' "$PERS")
act dock-stand-alone "$CHILD"
check "Stand on Its Own: no longer a child" 5 '[.windows[0].rows[] | select(.parent != null)] | length == 0'

# A worktree session: claude --worktree <name> in the repo's top.
act dock-worktree "$S0\tfix login"
for _ in $(seq 50); do [ -s "$DOCK_TMP/claude.log" ] && break; sleep 0.2; done
grep -qx "$REPO --worktree fix-login" "$DOCK_TMP/claude.log" 2>/dev/null &&
    ok "New Session in a Worktree…: claude --worktree fix-login in the repo" ||
    fail "New Session in a Worktree… ($(cat "$DOCK_TMP/claude.log" 2>/dev/null))"
check "it opened a tab" 5 '(.windows[0].rows | length) == 5'
act dock-worktree "$S0"
sleep 1
dock_shot personal-worktree-dialog
xdotool key Escape
sleep 0.5
stop_app "first run"

# ---------------------------------------------------------------------------
# 2. Again, grouped by colour and Electric: what you set survived the quit.
jq '.["dock.grouping"] = "colour" | .["dock.colourStrength"] = "electric" | .["dock.order"] = "alphabetical"' \
    "$SETTINGS" >"$SETTINGS.tmp" && mv "$SETTINGS.tmp" "$SETTINGS"
start_app 3
dock_fake_session "$S0" waiting zeta "$REPO"
dock_fake_session "$S1" waiting alpha "$REPO"
dock_fake_session "$S2" done mid "$DOCK_TMP/work/zeta/web"
check "after a restart the names, pin and colours are back" 10 \
    '[.windows[0].rows[] | {key, name, tag, pinned}] | map(select(.key | startswith("sid-"))) | sort_by(.key) ==
     [{"key": "sid-alpha", "name": "Billing", "tag": "blue", "pinned": false},
      {"key": "sid-mid", "name": "mid", "tag": "violet", "pinned": true},
      {"key": "sid-zeta", "name": "zeta", "tag": "red", "pinned": false}]'
check "grouped by colour: Pinned, Red, Blue" 5 \
    '[.windows[0].groups[].title] == ["Pinned", "Red", "Blue"] and .windows[0].headings'
check "Electric: the terminal tint is stronger (36%: #703238)" 5 ".tints[\"$S0\"] == \"#703238\""
act dock-colour "$S1\tred"
check "two in the red group, both needing you" 5 '.windows[0].groups[] | select(.id == "tag:red") | .count == 2 and .waiting == 2'
act dock-group-name "tag:red\tAcme"
check "Rename Group…: the heading is Acme" 5 '[.windows[0].groups[].title] == ["Pinned", "Acme"]'
check_settings "the group's name is saved" 5 '.["dock.groupNames"]["tag:red"] == "Acme"'
sleep 0.5
dock_shot personal-groups
act dock-fold "tag:red"
check "a folded group keeps one hidden stub, its heading and its needs-you count" 5 \
    '(.windows[0].groups[] | select(.id == "tag:red") | .folded and .waiting == 2) and
     ([.windows[0].rows[] | select(.group == 1)] | map(.stub) == [true, false]) and
     ([.windows[0].rows[] | select(.group == 1) | .shown] == [true, false])'
check_settings "the fold is saved" 5 '.["dock.collapsed"] == ["tag:red"]'
sleep 0.5
dock_shot personal-folded
act dock-fold "tag:red"
check "unfolded" 5 '[.windows[0].rows[] | select(.group == 1) | .shown] == [true, true]'
act dock-group-name "tag:red\t"
check "Use the Default Name" 5 '[.windows[0].groups[].title] == ["Pinned", "Red"]'
act dock-colour-picker "$S0"
sleep 1
dock_shot personal-picker
xdotool key Escape
sleep 0.3
stop_app "after the restart"

# ---------------------------------------------------------------------------
# Two plain shells in one folder are two rows of their own: renaming or
# colouring one leaves the other (they shared the folder's key, "dir:").
start_app 2
check "two shells, each keyed by its own terminal" 10 \
    "[.windows[0].rows[].key] | sort == ([\"srf:$S0\", \"srf:$S1\"] | sort)"
act dock-rename "$S0\tLeft"
act dock-colour "$S0\tred"
check "only the renamed shell takes the name and colour" 5 \
    "[.windows[0].rows[] | {key, name, tag}] | map(select(.key == \"srf:$S1\")) | .[0] | .name != \"Left\" and .tag != \"red\""
check "the renamed shell has them" 5 \
    ".windows[0].rows[] | select(.key == \"srf:$S0\") | .name == \"Left\" and .tag == \"red\""
stop_app "two shells"
start_app 1
check_settings "a shell's own changes go with its tab at the next launch" 5 \
    '[.["dock.rowMeta"] // {} | keys[] | select(startswith("srf:"))] == []'
stop_app "shells pruned"
finish
