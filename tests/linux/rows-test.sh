#!/usr/bin/env bash
# The rows package of Ghostty Dock on Linux, headless (class/dock_rows.zig):
#
#   - Allow / Deny and a question's choices under a waiting row type the
#     keys Claude Code's prompt takes (Return, Escape, down arrows + Return)
#     into that terminal: a tab runs a small script that writes its raw
#     stdin to a file, and the test clicks the real buttons;
#   - an answer only goes to the wait it was drawn for (app.dock-answer
#     with an old `since` types nothing);
#   - rings and stepping in: the classes and x offsets of the rows;
#   - Restart stops claude and resumes it in a fresh tab with its flags;
#     the old tab closes;
#   - Undock opens it in a stock `ghostty` (a fake one on PATH records its
#     arguments), else in a new Ghostty Dock window;
#   - Undocked: a claude session of another terminal is listed at the foot
#     of the sidebar; Dock resumes it in a tab here;
#   - double-click on the sidebar's edge resets its width to 320.
#
#   DOCK_BIN=<tree>/zig-out/bin/ghostty bash tests/linux/rows-test.sh
#
# Debug files read (docs/linux-architecture.md): GHOSTTY_DOCK_DEBUG_SURFACES,
# GHOSTTY_DOCK_DEBUG_DUMP and the package's own GHOSTTY_DOCK_DEBUG_ROWS
# (rows, their CSS classes and the package's buttons with X coordinates).
# Screenshots: build/screenshots/rows-*.png. "claude" here is a fake that
# records its arguments and waits.

source "$(dirname "$0")/lib.sh"
dock_headless bash "$0" "$@"

for cmd in jq xdotool import gapplication; do
    command -v "$cmd" >/dev/null || { echo "$cmd is required" >&2; exit 1; }
done
[ -x "$DOCK_BIN" ] || { echo "no app at $DOCK_BIN: run scripts/linux/dock-build.sh <tree>" >&2; exit 1; }

DOCK_BYPASS=1 # the resumes below keep --dangerously-skip-permissions
dock_sandbox
# move-to-dock.sh knows the app by its path (…/ghostty-dock/…, as
# installed); a checkout elsewhere (CI's is …/ghossty-dock/…) runs a copy.
if [[ "$(readlink -f "$DOCK_BIN")" != */ghostty-dock/* ]]; then
    mkdir -p "$DOCK_TMP/ghostty-dock" &&
        cp -a "$(dirname "$(dirname "$(readlink -f "$DOCK_BIN")")")/." "$DOCK_TMP/ghostty-dock/" &&
        DOCK_BIN="$DOCK_TMP/ghostty-dock/bin/ghostty" || { echo "could not copy the app" >&2; exit 1; }
fi
export GHOSTTY_DOCK_DEBUG_SURFACES="$DOCK_TMP/surfaces.tsv"
export GHOSTTY_DOCK_DEBUG_DUMP="$DOCK_TMP/dump.json"
export GHOSTTY_DOCK_DEBUG_ROWS="$DOCK_TMP/rows.tsv"
SURF="$GHOSTTY_DOCK_DEBUG_SURFACES"
DUMP="$GHOSTTY_DOCK_DEBUG_DUMP"
ROWS="$GHOSTTY_DOCK_DEBUG_ROWS"
SESS="$GHOSTTY_DOCK_STATE/sessions"
export FAKE_DIR="$DOCK_TMP/fake"
mkdir -p "$FAKE_DIR" "$DOCK_TMP/bin" "$DOCK_TMP/proj"

# A fake claude: records its arguments (one per line) and waits for TERM.
cat >"$DOCK_TMP/bin/claude" <<'EOF'
#!/bin/bash
printf '%s\n' "$@" >"$FAKE_DIR/claude-args.$$"
trap 'kill $! 2>/dev/null; exit 0' TERM
sleep 600 &
wait $!
EOF
# The answer sink: the terminal's raw input, byte for byte, into a file.
cat >"$DOCK_TMP/bin/answer-sink" <<'EOF'
#!/bin/bash
stty raw -echo
exec cat >"$1"
EOF
# A fake stock Ghostty: records its arguments.
cat >"$DOCK_TMP/bin/ghostty.fake" <<'EOF'
#!/bin/bash
printf '%s\n' "$@" >"$FAKE_DIR/stock-args"
EOF
chmod +x "$DOCK_TMP/bin/"*
export PATH="$DOCK_TMP/bin:$PATH"
APP_ID=consulting.cloudscale.ghosttydock
case "$("$DOCK_BIN" --version 2>/dev/null)" in *Debug*|*debug*) APP_ID=$APP_ID-debug ;; esac

function wait_for() {
    local secs=$1 i
    shift
    for ((i = 0; i < secs * 5; i++)); do "$@" && return 0; sleep 0.2; done
    return 1
}

function check() {
    local name=$1
    shift
    if wait_for "$@"; then ok "$name"; else fail "$name"; return 1; fi
}

function dump_has() { [ -s "$DUMP" ] && jq -e "$1" "$DUMP" >/dev/null 2>&1; }
function surface_of() { awk -F'\t' -v w="${2:-0}" -v t="$1" '$1 == w && $2 == t { print $3; exit }' "$SURF"; }
function surface_count() { awk 'END { print NR }' "$SURF" 2>/dev/null; }
function surfaces_are() { [ "$(surface_count)" = "$1" ]; }

# The centre of a button: kind, label ("" for any), row name ("" for any).
# Buttons are listed after their row in rows.tsv.
function button_xy() {
    awk -F'\t' -v k="$1" -v l="$2" -v r="$3" '
        $1 == "row" { row = $3 }
        $1 == "button" && $3 == k && (l == "" || $4 == l) && (r == "" || row == r) && $9 == 1 {
            printf "%d %d\n", $5 + $7 / 2, $6 + $8 / 2; exit
        }' "$ROWS" 2>/dev/null
}
function has_button() { [ -n "$(button_xy "$@")" ]; }
function row_classes() { awk -F'\t' -v r="$1" '$1 == "row" && $3 == r { print $8; exit }' "$ROWS" 2>/dev/null; }
function row_x() { awk -F'\t' -v r="$1" '$1 == "row" && $3 == r { print $4; exit }' "$ROWS" 2>/dev/null; }
function row_has_class() { [[ " $(row_classes "$1") " == *" $2 "* ]]; }

function click() {
    # The debug file is a second behind: a row that just came or moved (the
    # list re-sorts, rows step in) has stale coordinates until they hold
    # still for a tick.
    local xy prev="" i
    for ((i = 0; i < 6; i++)); do
        xy=$(button_xy "$@")
        [ -n "$xy" ] && [ "$xy" = "$prev" ] && break
        prev=$xy
        sleep 1.1
    done
    [ -n "$xy" ] || return 1
    # shellcheck disable=SC2086
    xdotool mousemove --window "$WID" $xy click 1
}

function session_file() {
    # surface status name since ask-json [claude_pid] [session_id] [cwd]
    local surface=$1 status=$2 name=$3 since=$4 ask=${5:-null} pid=${6:-null} sid=${7:-sid-$3} cwd=${8:-$DOCK_TMP/proj}
    jq -nc --arg k "srf-$surface" --arg st "$status" --arg n "$name" --argjson since "$since" \
        --argjson ask "$ask" --argjson pid "$pid" --arg sid "$sid" --arg cwd "$cwd" --argjson gpid "${DOCK_PID:-null}" \
        '{key:$k,status:$st,since:$since,updated:$since,created:$since,session_id:$sid,project:$cwd,cwd:$cwd,
          name:$n,claude_pid:$pid,ghostty_pid:$gpid,tty:null,event:"Notification",tool:null,
          prompt:(if $st=="waiting" then "Allow Bash: npm test" else null end),ask:$ask}' >"$SESS/.tmp" &&
        mv "$SESS/.tmp" "$SESS/srf-$surface.json"
}

# Types a command into the focused terminal.
function type_cmd() {
    xdotool type --delay 15 "$1"
    xdotool key Return
}

dock_launch "$DOCK_BIN" --gtk-single-instance=true
WID=$(dock_wait_window 30) || { fail "the window opens"; cat "$DOCK_TMP/app.log"; finish; exit 1; }
ok "the window opens"
xdotool windowactivate --sync "$WID" 2>/dev/null || xdotool windowfocus "$WID"
check "the rows debug file is written" 15 test -s "$ROWS"
wait_for 10 surfaces_are 1
S0=$(surface_of 0)

# ROWS_ONLY=edge skips to the sidebar's edge (for working on it).
if [ "${ROWS_ONLY:-}" != edge ]; then
# --- Answers -------------------------------------------------------------
KEYS="$DOCK_TMP/keys"
sleep 1
type_cmd "answer-sink $KEYS"
wait_for 10 test -e "$KEYS"
sleep 0.5
T1=$(date +%s)
session_file "$S0" waiting asker "$T1" '{"kind":"permission"}'
check "a permission shows Allow and Deny under the row" 10 has_button rows-answer-button Allow asker
has_button rows-answer-button Deny asker && ok "and Deny" || fail "and Deny"
check "the waiting row shows what it waits on" 5 dump_has '.windows[0].rows[0].prompt == "Allow Bash: npm test"'
dock_shot rows-answer-permission
click rows-answer-button Allow asker
check "Allow types Return" 5 bash -c "[ \"\$(od -An -c '$KEYS' | tr -s ' ')\" = ' \\r' ]"

T2=$((T1 + 1))
session_file "$S0" waiting asker "$T2" '{"kind":"question","options":["Red","Green","Blue","Cyan","Magenta"]}'
check "a question shows a button per choice" 10 has_button rows-answer-button Cyan asker
has_button rows-answer-button Magenta asker && fail "at most four choices" || ok "at most four choices"
has_button rows-answer-button Allow asker && fail "no Allow for a question" || ok "no Allow for a question"
dock_shot rows-answer-question
click rows-answer-button Blue asker
check "the third choice types down, down, Return" 5 \
    bash -c "[ \"\$(od -An -tx1 '$KEYS' | tr -d ' \n')\" = 0d1b5b421b5b420d ]"

# An answer drawn for an old wait is refused: nothing typed.
gapplication action "$APP_ID" dock-answer "'$S0\\t1\\t$T1'" 2>"$DOCK_TMP/gapp.err" ||
    echo "      (gapplication: $(cat "$DOCK_TMP/gapp.err"))"
sleep 1
[ "$(od -An -tx1 "$KEYS" | tr -d ' \n')" = 0d1b5b421b5b420d ] &&
    ok "app.dock-answer for an older wait types nothing" || fail "app.dock-answer for an older wait types nothing"
# The same through the action, for the current wait: the first choice.
gapplication action "$APP_ID" dock-answer "'$S0\\t1\\t$T2'"
check "app.dock-answer for the current wait answers it (Return)" 5 \
    bash -c "[ \"\$(od -An -tx1 '$KEYS' | tr -d ' \n')\" = 0d1b5b421b5b420d0d ]"

T3=$((T2 + 1))
session_file "$S0" waiting asker "$T3" '{"kind":"permission"}'
wait_for 10 has_button rows-answer-button Deny asker
click rows-answer-button Deny asker
check "Deny types Escape" 5 bash -c "[ \"\$(od -An -tx1 '$KEYS' | tr -d ' \n')\" = 0d1b5b421b5b420d0d1b ]"
session_file "$S0" running asker "$T3"
check "no answer buttons once it runs" 10 bash -c "! grep -q rows-answer-button '$ROWS'"

# --- Rings and stepping in ---------------------------------------------------
xdotool key ctrl+shift+t
wait_for 10 surfaces_are 2
xdotool key ctrl+shift+t
wait_for 10 surfaces_are 3
S1=$(surface_of 1)
S2=$(surface_of 2)
NOW=$(date +%s)
session_file "$S1" running runner "$NOW"
session_file "$S2" idle idler "$NOW"
check "rows for the new sessions" 10 dump_has '[.windows[0].rows[].name] | index("idler") != null and index("runner") != null'
check "a running row (not the tab you are in) wears a moving chrome ring" 10 row_has_class runner rows-ring-chrome
row_has_class runner rows-moving && ok "with its glint" || fail "with its glint ($(row_classes runner))"
check "the tab you are in, idle, wears the selected ring (blue), still" 5 row_has_class idler rows-ring-blue
row_has_class idler rows-strong && ! row_has_class idler rows-moving && ok "thick and still" || fail "thick and still ($(row_classes idler))"
function dx_is() { [ $(($(row_x "$1") - $(row_x "$2"))) = "$3" ]; }
wait_for 3 dx_is runner idler 6 # the step-in transition
DX=$(($(row_x runner) - $(row_x idler)))
[ "$DX" = 6 ] && ok "running steps in 20, the selected row 14 (dx $DX)" || fail "running steps in 20, the selected row 14 (dx $DX)"
dock_shot rows-rings
# The glint runs: the running row's ring differs between two moments.
# The row's x, y, width and height are columns 4 to 7 (column 6, the
# width, was read as y: the crop missed the row).
read -r RX RY RW RH < <(awk -F'\t' '$1 == "row" && $3 == "runner" { print $4, $5, $6, $7; exit }' "$ROWS")
import -window root -crop "${RW}x${RH}+$RX+$RY" "$DOCK_TMP/glint1.png"
sleep 0.7
import -window root -crop "${RW}x${RH}+$RX+$RY" "$DOCK_TMP/glint2.png"
AE=$(compare -metric AE "$DOCK_TMP/glint1.png" "$DOCK_TMP/glint2.png" null: 2>&1 | cut -d' ' -f1)
[ "${AE%.*}" -gt 0 ] 2>/dev/null && ok "the glint moves round the ring ($AE pixels changed)" || fail "the glint moves round the ring ($AE)"

xdotool key ctrl+Page_Up
check "the selected running row wears gold, moving" 10 row_has_class runner rows-ring-gold
row_has_class runner rows-strong && ok "thick, as the selected ring" || fail "thick, as the selected ring"
wait_for 3 dx_is runner asker 8
DX=$(($(row_x runner) - $(row_x asker)))
[ "$DX" = 8 ] && ok "the selected running row steps in 28 (dx $DX to an unselected running row)" ||
    fail "the selected running row steps in 28 (dx $DX)"
DX=$(($(row_x idler) - $(row_x asker)))
[ "$DX" = -20 ] && ok "an idle row does not step in (dx $DX)" || fail "an idle row does not step in (dx $DX)"
session_file "$S0" waiting asker "$NOW" '{"kind":"permission"}'
check "a row that needs you glows" 10 row_has_class asker rows-attention
dock_shot rows-rings-selected

# --- Restart --------------------------------------------------------------------
xdotool key ctrl+shift+t
wait_for 10 surfaces_are 4
S3=$(surface_of 3)
sleep 1
type_cmd "cd $DOCK_TMP/proj && claude --session-id old-one --model opus"
wait_for 10 bash -c "ls '$FAKE_DIR'/claude-args.* >/dev/null 2>&1"
P3=$(basename "$(ls "$FAKE_DIR"/claude-args.* | head -1)" | cut -d. -f2)
mv "$FAKE_DIR/claude-args.$P3" "$FAKE_DIR/old-args.$P3"
session_file "$S3" idle restarter "$(date +%s)" null "$P3" sid-restart
check "a session row has a Restart button" 10 has_button rows-restart "" restarter
click rows-restart "" restarter
check "Restart stops claude" 15 bash -c "! kill -0 $P3 2>/dev/null"
check "and resumes the session in a fresh tab with its flags" 15 \
    bash -c "cat '$FAKE_DIR'/claude-args.* 2>/dev/null | tr '\n' ' ' | grep -qx -- '--resume sid-restart --model opus '"
check "the old tab closes once claude has left it" 15 bash -c "! grep -q '$S3' '$SURF'"
[ "$(surface_count)" = 4 ] && ok "one tab out, one in" || fail "one tab out, one in ($(surface_count) terminals)"
NEWP=$(basename "$(ls "$FAKE_DIR"/claude-args.* | head -1)" | cut -d. -f2)
kill "$NEWP" 2>/dev/null
rm -f "$FAKE_DIR"/claude-args.*

# --- Undock ---------------------------------------------------------------------
function start_claude_tab() {
    # name sid: a new tab running the fake claude; prints "surface pid"
    local before
    before=$(surface_count)
    xdotool key ctrl+shift+t
    wait_for 10 surfaces_are $((before + 1))
    sleep 1
    local s
    s=$(awk -F'\t' '{ print $3 }' "$SURF" | grep -vxF -f "$DOCK_TMP/known" | head -1)
    type_cmd "cd $DOCK_TMP/proj && claude --session-id $2 --verbose"
    wait_for 10 bash -c "ls '$FAKE_DIR'/claude-args.* >/dev/null 2>&1"
    local p
    p=$(basename "$(ls "$FAKE_DIR"/claude-args.* | head -1)" | cut -d. -f2)
    rm -f "$FAKE_DIR"/claude-args.*
    session_file "$s" idle "$1" "$(date +%s)" null "$p" "$2"
    echo "$s $p"
}
awk -F'\t' '{ print $3 }' "$SURF" >"$DOCK_TMP/known"
# Restart from the keyboard (⌘⇧R on the Mac): the selected session.
read -r SK PK < <(start_claude_tab keyed sid-keyed)
check "the new session's tab is selected" 15 dump_has '[.windows[0].rows[] | select(.selected) | .name] == ["keyed"]'
xdotool key ctrl+shift+r
check "Ctrl+Shift+R restarts the selected session" 15 bash -c "! kill -0 $PK 2>/dev/null"
check "and resumes it with its flags" 15 \
    bash -c "cat '$FAKE_DIR'/claude-args.* 2>/dev/null | tr '\n' ' ' | grep -qx -- '--resume sid-keyed --verbose '"
check "its old tab closes" 15 bash -c "! grep -q '$SK' '$SURF'"
NEWP=$(basename "$(ls "$FAKE_DIR"/claude-args.* | head -1)" | cut -d. -f2)
kill "$NEWP" 2>/dev/null
rm -f "$FAKE_DIR"/claude-args.*
wait_for 10 bash -c "[ \"\$(awk 'END { print NR }' '$SURF')\" = $(wc -l <"$DOCK_TMP/known") ]"
awk -F'\t' '{ print $3 }' "$SURF" >"$DOCK_TMP/known"
read -r SU PU < <(start_claude_tab undocker sid-undock)
echo "$SU" >>"$DOCK_TMP/known"
mv "$DOCK_TMP/bin/ghostty.fake" "$DOCK_TMP/bin/ghostty"
check "a session row has an Undock button" 10 has_button rows-undock "" undocker
click rows-undock "" undocker
check "Undock stops claude" 15 bash -c "! kill -0 $PU 2>/dev/null"
check "and opens it in a stock ghostty of its own" 15 test -s "$FAKE_DIR/stock-args"
tr '\n' ' ' <"$FAKE_DIR/stock-args" | grep -q -- "--gtk-single-instance=false .*--working-directory=$DOCK_TMP/proj -e /usr/bin/env .* --resume sid-undock --verbose" &&
    ok "running claude --resume with its flags" || { fail "running claude --resume with its flags"; cat "$FAKE_DIR/stock-args"; }
check "the undocked tab closes" 15 bash -c "! grep -q '$SU' '$SURF'"

# No stock ghostty: a separate Ghostty Dock window.
rm -f "$DOCK_TMP/bin/ghostty"
read -r SU2 PU2 < <(start_claude_tab undocker2 sid-undock2)
echo "$SU2" >>"$DOCK_TMP/known"
wait_for 10 has_button rows-undock "" undocker2
gapplication action "$APP_ID" dock-undock-session "'$SU2'"
check "app.dock-undock-session without a stock ghostty: a new Ghostty Dock window" 20 dump_has '.windows | length == 2'
check "running claude --resume with its flags" 15 \
    bash -c "cat '$FAKE_DIR'/claude-args.* 2>/dev/null | tr '\n' ' ' | grep -qx -- '--resume sid-undock2 --verbose '"
check "and its old tab closes" 15 bash -c "! grep -q '$SU2' '$SURF'"
dock_shot rows-undocked-window
NEWP=$(basename "$(ls "$FAKE_DIR"/claude-args.* | head -1)" | cut -d. -f2)
kill "$NEWP" 2>/dev/null
rm -f "$FAKE_DIR"/claude-args.*
check "its window closes when claude ends" 15 dump_has '.windows | length == 1'
xdotool windowactivate --sync "$WID" 2>/dev/null

# --- Dock back ----------------------------------------------------------------------
(cd "$DOCK_TMP/proj" && setsid claude --session-id elsewhere --dangerously-skip-permissions </dev/null >/dev/null 2>&1 &)
wait_for 10 bash -c "ls '$FAKE_DIR'/claude-args.* >/dev/null 2>&1"
PO=$(basename "$(ls "$FAKE_DIR"/claude-args.* | head -1)" | cut -d. -f2)
rm -f "$FAKE_DIR"/claude-args.*
jq -nc --argjson pid "$PO" --arg cwd "$DOCK_TMP/proj" --argjson now "$(date +%s)" \
    '{key:"tty-pts99",status:"idle",since:$now,updated:$now,session_id:"sid-dock",cwd:$cwd,project:$cwd,
      name:"outsider",claude_pid:$pid,ghostty_pid:1,tty:"pts/99"}' >"$SESS/tty-pts99.json"
check "a claude session of another terminal is listed under Undocked" 10 \
    bash -c "grep -qP '^undocked\t0\toutsider\tUndocked$' '$ROWS'"
check "the header counts it (a counter for undocked sessions)" 10 \
    bash -c "grep -qP '^counter\t0\tundocked\t1$' '$ROWS'"
dock_shot rows-undocked
click rows-dock "" ""
check "Dock stops it there" 15 bash -c "! kill -0 $PO 2>/dev/null"
check "and resumes it in a tab here with its flags" 15 \
    bash -c "cat '$FAKE_DIR'/claude-args.* 2>/dev/null | tr '\n' ' ' | grep -qx -- '--resume sid-dock --dangerously-skip-permissions '"
check "and the Undocked list empties" 10 bash -c "! grep -q '^undocked' '$ROWS'"
check "and its counter goes" 10 bash -c "! grep -q '^counter' '$ROWS'"
NEWP=$(basename "$(ls "$FAKE_DIR"/claude-args.* | head -1)" | cut -d. -f2)
kill "$NEWP" 2>/dev/null
rm -f "$FAKE_DIR"/claude-args.*

# --- scripts/move-to-dock.sh (Linux): the same moves from a shell --------------
MOVER="$DOCK_ROOT/scripts/move-to-dock.sh"
(cd "$DOCK_TMP/proj" && setsid claude --session-id elsewhere2 </dev/null >/dev/null 2>&1 &)
wait_for 10 bash -c "ls '$FAKE_DIR'/claude-args.* >/dev/null 2>&1"
PO2=$(basename "$(ls "$FAKE_DIR"/claude-args.* | head -1)" | cut -d. -f2)
rm -f "$FAKE_DIR"/claude-args.*
jq -nc --argjson pid "$PO2" --arg cwd "$DOCK_TMP/proj" --argjson now "$(date +%s)" \
    '{key:"tty-pts98",status:"idle",since:$now,updated:$now,session_id:"sid-mover",cwd:$cwd,project:$cwd,
      name:"moved",claude_pid:$pid,ghostty_pid:null,tty:"pts/98"}' >"$SESS/tty-pts98.json"
bash "$MOVER" --list | grep -qP "^window\t$PO2\t0\t0\tmoved\t$DOCK_TMP/proj$" &&
    ok "move-to-dock.sh --list lists the session outside the dock" || { fail "move-to-dock.sh --list"; bash "$MOVER" --list; }
bash "$MOVER" --now --pid "$PO2" >/dev/null
check "move-to-dock.sh --pid docks it: claude stopped there" 15 bash -c "! kill -0 $PO2 2>/dev/null"
check "and resumed in a tab here" 15 \
    bash -c "cat '$FAKE_DIR'/claude-args.* 2>/dev/null | tr '\n' ' ' | grep -qx -- '--resume sid-mover '"
NEWP=$(basename "$(ls "$FAKE_DIR"/claude-args.* | head -1)" | cut -d. -f2)
kill "$NEWP" 2>/dev/null
rm -f "$FAKE_DIR"/claude-args.*
awk -F'\t' '{ print $3 }' "$SURF" >"$DOCK_TMP/known"
read -r SR PR < <(start_claude_tab scripted sid-scripted)
wait_for 10 has_button rows-restart "" scripted
bash "$MOVER" --now --restart sid-scripted >/dev/null
check "move-to-dock.sh --restart: claude stopped" 15 bash -c "! kill -0 $PR 2>/dev/null"
check "and resumed in a fresh tab with its flags" 15 \
    bash -c "cat '$FAKE_DIR'/claude-args.* 2>/dev/null | tr '\n' ' ' | grep -qx -- '--resume sid-scripted --verbose '"
check "and its old tab closes" 15 bash -c "! grep -q '$SR' '$SURF'"
NEWP=$(basename "$(ls "$FAKE_DIR"/claude-args.* | head -1)" | cut -d. -f2)
kill "$NEWP" 2>/dev/null
rm -f "$FAKE_DIR"/claude-args.*
[ "$(stat -c %a "$GHOSTTY_DOCK_STATE/move-to-dock.log")" = 600 ] && ok "its log is 0600" ||
    fail "its log is 0600 ($(stat -c %a "$GHOSTTY_DOCK_STATE/move-to-dock.log"))"

fi # ROWS_ONLY

# --- The sidebar's edge ----------------------------------------------------------------
function edge() { awk -F'\t' -v f="$1" '$1 == "edge" && $2 == 0 { print $f; exit }' "$ROWS"; }
# The debug file is written every second: after a move, wait for the width,
# then a full tick so the edge's X is the new one too.
function settled() { wait_for 5 "$@" && sleep 1.2; }
function width_is() { local w; w=$(edge 5); [ -n "$w" ] && [ "$w" "$1" "$2" ]; }
# 320, unless the header's buttons (they never squash) need more: with
# every package merged they take about 365.
wait_for 5 width_is -ge 320
W0=$(edge 5)
[ -n "$W0" ] && [ "$W0" -ge 320 ] && [ "$W0" -le 400 ] &&
    ok "the sidebar starts 320 wide, or as narrow as its header allows ($W0)" ||
    fail "the sidebar starts 320 wide, or as narrow as its header allows (${W0:-none})"
W0=${W0:-320}
EX=$(edge 3)
EY=$(edge 4)
xdotool mousemove --window "$WID" "$EX" "$EY" mousedown 1 mousemove --window "$WID" $((EX + 40)) "$EY" \
    mousemove --window "$WID" $((EX + 80)) "$EY" mouseup 1
settled width_is -gt $((W0 + 60))
check "dragging the edge widens it" 1 width_is -gt $((W0 + 60))
EX=$(edge 3)
xdotool mousemove --window "$WID" "$EX" "$EY" mousedown 1 mousemove --window "$WID" $((EX + 200)) "$EY" \
    mousemove --window "$WID" $((EX + 400)) "$EY" mouseup 1
# Dragged 400 px further: it stops at 520.
check "no wider than 520" 5 width_is = 520
sleep 1.2
# 520 leaves room beside the buttons for "N Sessions".
grep -P '^title\t0\t' "$ROWS" | grep -qP '\t[0-9]+ Sessions?$' && ok "the header says N Sessions when it fits" ||
    fail "the header says N Sessions when it fits ($(grep -P '^title' "$ROWS"))"
EX=$(edge 3)
xdotool mousemove --window "$WID" "$EX" "$EY" click --repeat 2 --delay 60 1
check "double-clicking the edge resets it to 320 (or the header's minimum, $W0)" 5 width_is = "$W0" ||
    echo "      (edge: $(grep -P '^edge' "$ROWS"); log: $(grep -c 'dock edge' "$DOCK_TMP/app.log") resets)"
# Reset drops the key: the default, 320. When the header needs more, the
# sidebar saves the width it really has ($W0).
check "and saves 320 (or $W0)" 5 bash -c "jq -e '(.\"dock.sidebarWidth\" // 320) as \$w | \$w == 320 or \$w == $W0' '$XDG_CONFIG_HOME/ghostty-dock/settings.json' >/dev/null"
sleep 1.2
grep -P '^title\t0\t' "$ROWS" | grep -qP '\t[0-9]+( Sessions?)?$' && ok "the header says N Sessions, or N when narrow" ||
    fail "the header says N Sessions, or N when narrow ($(grep -P '^title' "$ROWS"))"

kill "$DOCK_PID" 2>/dev/null
wait "$DOCK_PID" 2>/dev/null
pkill -f "$DOCK_TMP/bin/claude" 2>/dev/null
grep -E "panic|Segmentation|CRITICAL" "$DOCK_TMP/app.log" >/dev/null &&
    { fail "no crash or critical warning in the log"; grep -E "panic|Segmentation|CRITICAL" "$DOCK_TMP/app.log" | head -5; } ||
    ok "no crash or critical warning in the log"

finish
