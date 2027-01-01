#!/usr/bin/env bash
# Tabs, splits and Claude sessions come back: at launch from layout.json,
# after a quit or crash, after the in-app Restart (waiting for quiet) and
# after scripts/restart-dock.sh --now. Also: sessions already running
# elsewhere are skipped, a session that does not come back is retried once
# and listed in missing-sessions.tsv, Reopen Closed (Ctrl+Shift+Alt+T),
# app.dock-resume, the "couldn't start" page, the old-login count and
# Clean Restart (handovers, then new conversations reading them).
#
#   bash tests/linux/restore-test.sh      # after scripts/linux/dock-build.sh <tree>
#
# A fake `claude` first on PATH records its folder and arguments (one line
# each, tab-separated) and writes the hook's srf-<surface>.json, so the
# resume command lines are checked exactly. Debug hooks:
# GHOSTTY_DOCK_DEBUG_SURFACES / _DUMP (docs/linux-architecture.md),
# GHOSTTY_DOCK_DEBUG_ACTIONS (app actions run from a file) and
# <dump>.restore (what the restore banner shows).
# Screenshots: build/screenshots/restore-*.png.

export DOCK_RESTORE=1
source "$(dirname "$0")/lib.sh"
dock_headless bash "$0" "$@"

for cmd in jq xdotool import script setsid; do
    command -v "$cmd" >/dev/null || { echo "$cmd is required" >&2; exit 1; }
done
[ -x "$DOCK_BIN" ] || { echo "no app at $DOCK_BIN: run scripts/linux/dock-build.sh <tree>" >&2; exit 1; }

DOCK_BYPASS=1 # the resumes below keep --dangerously-skip-permissions
dock_sandbox
unset GHOSTTY_DOCK_SURFACE CLAUDECODE
export GHOSTTY_DOCK_DEBUG_SURFACES="$DOCK_TMP/surfaces.tsv"
export GHOSTTY_DOCK_DEBUG_DUMP="$DOCK_TMP/dump.json"
export GHOSTTY_DOCK_DEBUG_ACTIONS="$DOCK_TMP/actions"
export GHOSTTY_DOCK_RESTORE_CHECK_SECS=3
export GHOSTTY_DOCK_APP_BIN="$DOCK_BIN"
SURF="$GHOSTTY_DOCK_DEBUG_SURFACES"
DUMP="$GHOSTTY_DOCK_DEBUG_DUMP"
RST="$DUMP.restore"
ST="$GHOSTTY_DOCK_STATE"
W="$DOCK_TMP/work"
mkdir -p "$W"/alpha "$W"/beta "$W"/gamma "$W"/delta "$W"/epsilon

S1=11111111-1111-4111-8111-111111111111
S2=22222222-2222-4222-8222-222222222222
S3=33333333-3333-4333-8333-333333333333
S5=55555555-5555-4555-8555-555555555555

# The fake claude --------------------------------------------------------------
FAKE="$DOCK_TMP/bin"
mkdir -p "$FAKE"
export FAKE_CLAUDE_LOG="$DOCK_TMP/claude.log"
cat >"$FAKE/claude" <<'EOF'
#!/usr/bin/env bash
# Records "<folder>\t<arg>\t<arg>..." and writes the hook's file, then
# stays (its command line is what /proc shows).
sid="" prev=""
for a in "$@"; do
    case "$prev" in --resume | --session-id) sid="$a" ;; esac
    case "$a" in --resume=* | --session-id=*) sid="${a#*=}" ;; esac
    prev="$a"
done
{ printf '%s' "$PWD"; for a in "$@"; do printf '\t%s' "$a"; done; printf '\n'; } >>"$FAKE_CLAUDE_LOG"
# Past Ghostty's abnormal-exit window (250 ms), so its tab closes as a real failed claude's does.
case "$sid" in gone-*) sleep 0.6; exit 3 ;; esac
# FAKE_SID: the session a plain `claude` (no --resume) is on, as a
# held tab's claude typed by hand.
[ -n "$sid" ] || sid="${FAKE_SID:-new-$$}"
f=""
if [ -n "${GHOSTTY_DOCK_SURFACE:-}" ]; then
    f="$GHOSTTY_DOCK_STATE/sessions/srf-$GHOSTTY_DOCK_SURFACE.json"
    now=$(date +%s)
    jq -nc --arg k "srf-$GHOSTTY_DOCK_SURFACE" --arg sid "$sid" --arg cwd "$PWD" --arg n "${PWD##*/}" \
        --argjson now "$now" --argjson pid "$$" \
        '{key:$k,status:"idle",since:$now,updated:$now,created:$now,session_id:$sid,project:$cwd,cwd:$cwd,
          name:$n,claude_pid:$pid,ghostty_pid:null,tty:null,event:"Stop"}' >"$f.tmp" && mv "$f.tmp" "$f"
fi
trap '[ -n "$f" ] && rm -f "$f"; exit 0' TERM HUP INT
# A Clean Restart types its handover prompt: write the handover it names.
while :; do
    line=""
    read -r -t 1 line || { [ -n "$line" ] || { [ -t 0 ] || sleep 1; continue; }; }
    case "$line" in
    *"Write it in Markdown to "*)
        h=${line#*Write it in Markdown to }
        h=${h%%.md:*}.md
        printf '# Handover\n\nfrom %s\n' "$sid" >"$h"
        ;;
    esac
done
EOF
chmod +x "$FAKE/claude"
export PATH="$FAKE:$PATH"

# Helpers -------------------------------------------------------------------------

# The newest app process of this test (our binary, our state).
function app_pid() {
    local p
    for p in $(pgrep -f "^$DOCK_BIN" | sort -rn); do
        tr '\0' '\n' <"/proc/$p/environ" 2>/dev/null | grep -qxF "GHOSTTY_DOCK_STATE=$ST" && { echo "$p"; return 0; }
    done
    return 1
}

# Each app's own log, kept in build/restore-logs/ (an app that died says why).
LOGS="$DOCK_ROOT/build/restore-logs"
rm -rf "$LOGS" && mkdir -p "$LOGS"
LAUNCHES=0
function launch() {
    LAUNCHES=$((LAUNCHES + 1))
    [ -f "$DOCK_TMP/app.log" ] && mv "$DOCK_TMP/app.log" "$LOGS/app-$((LAUNCHES - 1)).log"
    dock_launch "$DOCK_BIN"
}

function alive_check() {
    if app_pid >/dev/null; then ok "the app is still running ($1)"; else
        fail "the app is still running ($1)"
        tail -40 "$DOCK_TMP/app.log" 2>/dev/null | sed 's/^/      app: /'
    fi
}

function cleanup() {
    cp "$DOCK_TMP/app.log" "$LOGS/app-$LAUNCHES.log" 2>/dev/null
    cp "$ST/restart-dock.log" "$ST/stalls.log" "$FAKE_CLAUDE_LOG" "$LOGS/" 2>/dev/null
    pkill -f "$FAKE/claude" 2>/dev/null
    local p
    for p in $(pgrep -f "^$DOCK_BIN"); do
        tr '\0' '\n' <"/proc/$p/environ" 2>/dev/null | grep -qxF "GHOSTTY_DOCK_STATE=$ST" && kill -9 "$p" 2>/dev/null
    done
    DOCK_PID=""
    dock_cleanup
}
trap cleanup EXIT
trap 'exit 1' TERM INT HUP

# "w0=1,3;w1=1": the surfaces of each tab, window by window.
function shape() {
    [ -s "$SURF" ] || return
    awk -F'\t' '{ n[$1, $2]++; if ($2 + 1 > t[$1]) t[$1] = $2 + 1; if ($1 + 1 > w) w = $1 + 1 }
        END { for (i = 0; i < w; i++) { s = ""; for (j = 0; j < t[i]; j++) s = s (j ? "," : "") n[i, j] + 0;
              printf "%sw%d=%s", (i ? ";" : ""), i, s } }' "$SURF"
}

function wait_shape() {
    local secs=$1 want=$2 i
    for ((i = 0; i < secs * 4; i++)); do
        [ "$(shape)" = "$want" ] && return 0
        sleep 0.25
    done
    return 1
}

function check_shape() {
    local name=$1 secs=$2 want=$3
    if wait_shape "$secs" "$want"; then ok "$name ($want)"; else fail "$name: wanted $want, got $(shape)"; fi
}

# Waits up to $1 s for jq expression $3 on file $2.
function wait_jq() {
    local secs=$1 file=$2 expr=$3 i
    for ((i = 0; i < secs * 4; i++)); do
        [ -s "$file" ] && jq -e "$expr" "$file" >/dev/null 2>&1 && return 0
        sleep 0.25
    done
    return 1
}

function check_jq() {
    local name=$1 secs=$2 file=$3 expr=$4
    if wait_jq "$secs" "$file" "$expr"; then ok "$name"; else
        fail "$name"
        echo "      wanted: $expr"
        head -c 600 "$file" 2>/dev/null | sed 's/^/      got: /'
        echo
    fi
}

# Lines of the fake claude's log equal to $1 (a tab-separated line).
function runs() {
    local n
    n=$(grep -cxF -- "$1" "$FAKE_CLAUDE_LOG" 2>/dev/null)
    echo "${n:-0}"
}

function wait_runs() {
    local secs=$1 line=$2 want=$3 i
    for ((i = 0; i < secs * 4; i++)); do
        [ "$(runs "$line")" -ge "$want" ] && return 0
        sleep 0.25
    done
    return 1
}

function check_runs() {
    local name=$1 secs=$2 line=$3 want=$4
    if wait_runs "$secs" "$line" "$want"; then ok "$name"; else
        fail "$name: '$line' ran $(runs "$line") time(s), wanted $want"
        sed 's/^/      log: /' "$FAKE_CLAUDE_LOG"
    fi
}

function action() {
    printf '%s\n' "$*" >>"$GHOSTTY_DOCK_DEBUG_ACTIONS"
}

# The folder of the process each terminal runs, for the surfaces of window
# $1 (sorted, space-separated basenames).
function folders_of_window() {
    local win=$1 id p pid folders=""
    local app
    app=$(app_pid) || return
    for id in $(awk -F'\t' -v w="$win" '$1 == w { print $3 }' "$SURF"); do
        pid=""
        for p in /proc/[0-9]*; do
            { tr '\0' '\n' <"$p/environ"; } 2>/dev/null | grep -qxF "GHOSTTY_DOCK_SURFACE=$id" || continue
            awk '{ print $4 }' "$p/stat" 2>/dev/null | grep -qx "$app" || continue
            pid=${p#/proc/}
            break
        done
        [ -n "$pid" ] && folders="$folders $(basename "$(readlink "/proc/$pid/cwd")")"
    done
    tr ' ' '\n' <<<"$folders" | grep . | sort | paste -sd' '
}

function claude_pid_of() {
    local p
    for p in /proc/[0-9]*; do
        { tr '\0' ' ' <"$p/cmdline"; } 2>/dev/null | grep -q -- "$FAKE/claude --resume $1" || continue
        { tr '\0' ' ' <"$p/cmdline"; } 2>/dev/null | grep -q '^script' && continue
        echo "${p#/proc/}"
        return 0
    done
    return 1
}

function wait_new_app() {
    local old=$1 secs=$2 i p
    for ((i = 0; i < secs * 4; i++)); do
        p=$(app_pid) && [ "$p" != "$old" ] && { echo "$p"; return 0; }
        sleep 0.25
    done
    return 1
}

T=$'\t'
L1="$W/alpha${T}--resume${T}$S1${T}--dangerously-skip-permissions${T}--remote-control${T}my proj"
L2B="$W/gamma${T}--resume${T}$S2${T}--permission-mode${T}plan"
LGONE="$W/alpha${T}--resume${T}gone-1${T}--dangerously-skip-permissions"

# What was open: two windows; a split tab (0.3 | 0.6 down); a session that
# will not start; one already running elsewhere ------------------------------------
jq -n --arg w "$W" --arg s1 "$S1" --arg s2 "$S2" --arg s3 "$S3" --arg s5 "$S5" '
  {version: 1, saved: 0, windows: [
    {width: 1400, height: 900, selected: 1, tabs: [
      {s: "OLD-A", cwd: "\($w)/alpha", sid: $s1, argv: ["--session-id", $s1, "--remote-control", "my proj"], name: "alpha"},
      {d: "right", ratio: 0.3, l: {s: "OLD-B", cwd: "\($w)/beta"},
       r: {d: "down", ratio: 0.6, l: {s: "OLD-C", cwd: "\($w)/gamma", sid: $s2, argv: ["--permission-mode", "plan"]},
           r: {s: "OLD-D", cwd: "\($w)/delta"}}},
      {s: "OLD-E", cwd: "\($w)/alpha", sid: "gone-1", name: "gone"},
      {s: "OLD-F", cwd: "\($w)/alpha", sid: $s3, name: "elsewhere"},
      {s: "OLD-H", cwd: "\($w)/alpha", sid: $s5, name: "held"},
      {s: "OLD-I", cwd: "\($w)/alpha", sid: $s1, name: "alpha again"}]},
    {width: 900, height: 600, selected: 0, tabs: [{s: "OLD-G", cwd: "\($w)/epsilon"}]}]}' >"$ST/layout.json"
printf '{"oauthAccount":{"accountUuid":"acct-A","emailAddress":"a@example.com"}}\n' >"$HOME/.claude.json"
mkdir -p "$HOME/.claude" && printf '{}' >"$HOME/.claude/.credentials.json"

# S3 runs in a terminal of its own, outside the app.
(cd "$W/alpha" && script -qfc "$FAKE/claude --resume $S3" /dev/null >/dev/null 2>&1 8>&- &)
wait_runs 10 "$W/alpha${T}--resume${T}$S3" 1 || fail "the session running elsewhere started"
# S5 is a held tab's claude from before the restart: typed as plain
# `claude` (its session only in its hook file, under a terminal id this
# launch does not have). It was resumed a second time beside it.
(cd "$W/alpha" && GHOSTTY_DOCK_SURFACE=HELD-OLD FAKE_SID="$S5" script -qfc "$FAKE/claude" /dev/null >/dev/null 2>&1 8>&- &)
for _ in $(seq 50); do [ -f "$GHOSTTY_DOCK_STATE/sessions/srf-HELD-OLD.json" ] && break; sleep 0.2; done
[ -f "$GHOSTTY_DOCK_STATE/sessions/srf-HELD-OLD.json" ] || fail "the held session's hook file is written"

# 1. Launch: everything comes back --------------------------------------------------
launch
dock_wait_window 30 >/dev/null || { fail "the window opens"; cat "$DOCK_TMP/app.log"; finish; exit 1; }
ok "the window opens"

check_shape "two windows come back, the split tab with its three terminals" 30 "w0=1,3;w1=1"
check_runs "S1 resumed with its flags and --remote-control's name kept" 10 "$L1" 1
check_runs "S2 resumed: its permission mode kept, no bypass added" 10 "$L2B" 1
[ "$(grep -c -- "$S3" "$FAKE_CLAUDE_LOG")" = 1 ] && ok "a session already running elsewhere is skipped" ||
    fail "a session already running elsewhere is skipped ($(grep -c -- "$S3" "$FAKE_CLAUDE_LOG") runs)"
[ "$(grep -c -- "$S1" "$FAKE_CLAUDE_LOG")" = 1 ] && ok "a session saved in two tabs is resumed once" ||
    fail "a session saved in two tabs is resumed once ($(grep -c -- "$S1" "$FAKE_CLAUDE_LOG") runs)"
[ "$(grep -c -- "$S5" "$FAKE_CLAUDE_LOG")" = 0 ] && ok "a held tab's plain claude is not resumed again" ||
    fail "a held tab's plain claude is not resumed again ($(grep -c -- "$S5" "$FAKE_CLAUDE_LOG") runs)"
check_runs "a session that did not start is tried once more" 20 "$LGONE" 2
check_jq "...then listed as missing" 20 "$RST" '.missing == 1'
grep -q "gone-1" "$ST/missing-sessions.tsv" 2>/dev/null && ok "missing-sessions.tsv lists it" || fail "missing-sessions.tsv lists it"
[ "$(stat -c %a "$ST/missing-sessions.tsv" 2>/dev/null)" = 600 ] && ok "missing-sessions.tsv is 0600" || fail "missing-sessions.tsv is 0600"
f0=$(folders_of_window 0)
[ "$f0" = "alpha beta delta gamma" ] && ok "each terminal runs in its folder ($f0)" || fail "each terminal runs in its folder: got '$f0'"
f1=$(folders_of_window 1)
[ "$f1" = "epsilon" ] && ok "the second window's shell is in its folder" || fail "the second window's shell is in its folder: got '$f1'"
awk -F'\t' '$1 == 0 && $4 == 1 { print $2 }' "$SURF" | sort -u | grep -qx 1 &&
    ok "the tab that was selected is selected" || fail "the tab that was selected is selected"
sleep 1
dock_shot restore-launch

# The app's own save: splits with ratios, sessions with their flags.
check_jq "layout.json: windows, splits with ratios, sessions and flags" 15 "$ST/layout.json" "
  (.windows | length) == 2
  and (.windows[0].tabs | length) == 2
  and .windows[0].tabs[1].d == \"right\" and (.windows[0].tabs[1].ratio - 0.3 | fabs) < 0.01
  and .windows[0].tabs[1].r.d == \"down\" and (.windows[0].tabs[1].r.ratio - 0.6 | fabs) < 0.01
  and .windows[0].tabs[1].l.cwd == \"$W/beta\"
  and .windows[0].tabs[0].sid == \"$S1\"
  and .windows[0].tabs[0].argv == [\"--resume\", \"$S1\", \"--dangerously-skip-permissions\", \"--remote-control\", \"my proj\"]
  and .windows[0].selected == 1"
[ "$(stat -c %a "$ST/layout.json")" = 600 ] && ok "layout.json is 0600" || fail "layout.json is 0600"

# 2. A crash or quit, then launch again ---------------------------------------------
alive_check "after the launch's restore"
OLD=$(app_pid)
kill -TERM "$OLD"
for _ in $(seq 40); do kill -0 "$OLD" 2>/dev/null || break; sleep 0.25; done
jq -e '(.windows | length) == 2' "$ST/layout.json" >/dev/null && ok "quitting keeps the last layout" || fail "quitting keeps the last layout"
: >"$SURF"
launch
dock_wait_window 30 >/dev/null || fail "the window opens again"
check_shape "after a quit the tabs and splits come back" 30 "w0=1,3;w1=1"
check_runs "S1 resumed again with the same flags" 10 "$L1" 2
check_runs "S2 resumed again with the same flags" 10 "$L2B" 2
check_jq "the missing session is still offered" 10 "$RST" '.missing == 1 and .restored'

alive_check "after the second launch"

# 3. Reopen Closed (Ctrl+Shift+Alt+T) and app.dock-resume ----------------------------
P1=$(claude_pid_of "$S1") && kill -TERM "$P1"
check_shape "S1's tab closes with its claude" 15 "w0=3;w1=1"
WID=$(xdotool search --pid "$(app_pid)" --onlyvisible 2>/dev/null | head -1)
xdotool windowactivate --sync "$WID" 2>/dev/null || xdotool windowfocus "$WID" 2>/dev/null
sleep 0.5
xdotool key ctrl+shift+alt+t
check_runs "Ctrl+Shift+Alt+T reopens the closed tab: S1 resumed" 10 "$L1" 3
P2=$(claude_pid_of "$S2") && kill -TERM "$P2"
sleep 2
action "dock-resume $S2"
check_runs "app.dock-resume brings S2 back with its old flags" 10 "$L2B" 3
sleep 1

# 4. A terminal that could not start ---------------------------------------------------
LAST=$(awk -F'\t' '$1 == 1 { print $3; exit }' "$SURF")
action "dock-debug-fail $LAST"
check_jq "a terminal that failed to start is noticed" 10 "$RST" '.failed == 1'
grep -q "a terminal could not start" "$ST/restart-dock.log" && ok "...and logged" || fail "...and logged"
sleep 1
dock_shot restore-failed

# 5. The old login: sessions started before it changed ------------------------------------
sleep 7 # S2 resumed just now: past the 5 s slack
printf '{"oauthAccount":{"accountUuid":"acct-B","emailAddress":"b@example.com"}}\n' >"$HOME/.claude.json"
printf '{"new":true}' >"$HOME/.claude/.credentials.json"
check_jq "sessions on the old Claude login are counted" 25 "$RST" '.stale >= 2'
grep -q "Claude login changed" "$ST/restart-dock.log" && ok "the login change is logged" || fail "the login change is logged"
dock_shot restore-stale

# 6. Restart from the app: waits for quiet, then everything comes back ---------------------
SF=$(grep -l "\"session_id\":\"$S1\"" "$ST"/sessions/srf-*.json | head -1)
jq -c '.status = "running"' "$SF" >"$SF.tmp" && mv "$SF.tmp" "$SF"
sleep 3 # the app reads it
SHAPE_BEFORE=$(shape)
OLD=$(app_pid)
action "dock-restart quiet"
check_jq "Restart waits while a session is busy" 10 "$RST" '.waiting and (.wait_text | test("waits for"))'
sleep 1.5
dock_shot restore-waiting
jq -c '.status = "idle"' "$SF" >"$SF.tmp" && mv "$SF.tmp" "$SF"
NEW=$(wait_new_app "$OLD" 40) && ok "the app restarts once quiet ($OLD -> $NEW)" || fail "the app restarts once quiet"
: >"$SURF"
check_shape "after the restart every tab and split is back" 40 "$SHAPE_BEFORE"
check_runs "S1 resumed by the restart" 15 "$L1" 4
[ ! -e "$ST/layout-restart.json" ] && ok "the restart's layout is used once" || fail "the restart's layout is used once"

# 7. scripts/restart-dock.sh --now (the Linux branch) --------------------------------------
OLD=$(app_pid)
sleep 11 # one save of the new app's layout
DOCK_ROOT_SCRIPTS="$DOCK_ROOT/scripts/restart-dock.sh"
bash "$DOCK_ROOT_SCRIPTS" --dry-run 2>/dev/null 8>&- | grep -q "$S1" && ok "restart-dock.sh --dry-run lists the sessions (from /proc)" ||
    fail "restart-dock.sh --dry-run lists the sessions"
timeout 60 bash "$DOCK_ROOT_SCRIPTS" --now --foreground >/dev/null 2>&1 8>&-
NEW=$(wait_new_app "$OLD" 30) && ok "restart-dock.sh --now restarts the app ($OLD -> $NEW)" || fail "restart-dock.sh --now restarts the app"
: >"$SURF"
check_shape "after restart-dock.sh the tabs and splits are back" 40 "$SHAPE_BEFORE"
check_runs "S1 resumed by restart-dock.sh" 15 "$L1" 5
sleep 1
dock_shot restore-after-restart

# 8. Clean Restart: handovers, then new conversations reading them --------------------
OLD=$(app_pid)
HO="$ST/handovers"
action "dock-restart clean"
check_jq "Clean Restart waits for the handovers or for quiet" 10 "$RST" '.waiting'
for _ in $(seq 60); do
    [ "$(find "$HO" -name '*.md' -size +0 2>/dev/null | wc -l)" -ge 2 ] && break
    sleep 0.5
done
[ "$(find "$HO" -name '*.md' -size +0 2>/dev/null | wc -l)" -ge 2 ] && ok "each Claude session wrote its handover (typed prompt)" ||
    fail "each Claude session wrote its handover"
[ "$(stat -c %a "$HO")" = 700 ] && ok "the handovers folder is 0700" || fail "the handovers folder is 0700"
NEW=$(wait_new_app "$OLD" 60) && ok "the app restarts after the handovers ($OLD -> $NEW)" || fail "the app restarts after the handovers"
: >"$SURF"
check_shape "after the clean restart the tabs and splits are back" 40 "$SHAPE_BEFORE"
H1="$W/alpha${T}Ghostty Dock restarted cleanly. Read your handover at $HO/"
for _ in $(seq 60); do grep -qF -- "$H1" "$FAKE_CLAUDE_LOG" && break; sleep 0.25; done
if grep -F -- "$H1" "$FAKE_CLAUDE_LOG" | grep -qF -- "${T}--dangerously-skip-permissions${T}--remote-control${T}my proj"; then
    ok "S1 comes back as a new conversation reading its handover, same flags"
else
    fail "S1 comes back as a new conversation reading its handover"
    sed 's/^/      log: /' "$FAKE_CLAUDE_LOG"
fi
grep -F -- "$W/gamma${T}Ghostty Dock restarted cleanly." "$FAKE_CLAUDE_LOG" | grep -qF -- "${T}--permission-mode${T}plan" &&
    ok "S2 comes back reading its handover, its permission mode kept" || fail "S2 comes back reading its handover"
[ "$(runs "$L1")" -eq 5 ] && ok "...and is not resumed as well" || fail "S1 is not resumed as well ($(runs "$L1"))"
sleep 1
dock_shot restore-after-clean

finish
