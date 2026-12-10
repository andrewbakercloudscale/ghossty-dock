#!/usr/bin/env bash
# End to end, headless: the app as a user meets it, one phase at a time.
#
#   bash tests/linux/e2e-test.sh                 # every phase, one after another
#   bash tests/linux/e2e-test.sh flow hold       # only these
#
# Phases (each its own app, temp HOME and Xvfb; tests/linux/lib.sh):
#   flow      three tabs each run a fake `claude` (bash; first on PATH) that
#             records its argv and its raw stdin, and runs bin/ghostty-dock-hook
#             with the tab's own GHOSTTY_DOCK_SURFACE for each hook JSON the
#             test hands it: SessionStart -> UserPromptSubmit -> Notification
#             permission_prompt (the transcript's last tool_use makes it
#             "Allow Bash: ...") -> Stop -> the tab is looked at. The rows go
#             idle -> running -> needs you -> finished -> idle. Allow on a row
#             types Return into its terminal. Notifications reach a stand-in
#             notification daemon and the Unity LauncherEntry count is sent.
#             The jump (ghostty-dock focus --next, Ctrl+Alt+J) goes to the one
#             waiting. ghostty-dock list/focus/send/read/wait. Cost and Usage
#             against the transcripts' figures, computed here from the token
#             counts and the published per-million prices. Quit, relaunch:
#             each session is resumed with its flags.
#   hold      Keep tabs running: a counter in a held tab keeps counting
#             across a quit, and its scrollback is replayed.
#   features  screenshots of each window and pane with a short check each:
#             Settings (every page), themes, Agents (3 pages), Overview,
#             Daily Recap, viewer, browser, History, Find, colours and
#             groups, View Changes.
#   loading   Loading… at startup and the "Ghostty Dock crashed" window.
#
# Screenshots: build/screenshots/e2e-*.png.

PHASES=(flow hold features loading)
if [ -z "${E2E_PHASE:-}" ]; then
    want=("$@")
    [ ${#want[@]} -gt 0 ] || want=("${PHASES[@]}")
    rc=0
    for p in "${want[@]}"; do
        echo "##### e2e: $p"
        E2E_PHASE=$p bash "$0" || rc=1
    done
    exit $rc
fi

case "$E2E_PHASE" in
flow) export DOCK_RESTORE=1 ;;
hold) export DOCK_RESTORE=1 DOCK_HOLD=1 ;;
loading) export DOCK_LOADING=1 ;;
esac
source "$(dirname "$0")/lib.sh"
dock_headless bash "$0" "$@"

for cmd in jq xdotool import convert gdbus dbus-monitor python3 git; do
    command -v "$cmd" >/dev/null || { echo "$cmd is required" >&2; exit 1; }
done
[ -x "$DOCK_BIN" ] || { echo "no app at $DOCK_BIN: run scripts/linux/dock-build.sh vendor/ghostty" >&2; exit 1; }

dock_sandbox
unset GHOSTTY_DOCK_SURFACE CLAUDECODE GHOSTTY_DOCK_HOLD
export GHOSTTY_DOCK_DEBUG_SURFACES="$DOCK_TMP/surfaces.tsv"
export GHOSTTY_DOCK_DEBUG_DUMP="$DOCK_TMP/dump.json"
export GHOSTTY_DOCK_DEBUG_ROWS="$DOCK_TMP/rows.tsv"
export GHOSTTY_DOCK_DEBUG_NOTIFY="$DOCK_TMP/notify.jsonl"
export GHOSTTY_DOCK_DEBUG_COST="$DOCK_TMP/cost.json"
export GHOSTTY_DOCK_COST_EVERY=2
export GHOSTTY_DOCK_DEBUG_USAGE="$DOCK_TMP/usage.json"
export GHOSTTY_DOCK_DEBUG_USAGE_CMD="$DOCK_TMP/usage.cmd"
export GHOSTTY_DOCK_DEBUG_SETTINGS="$DOCK_TMP/settings.json"
export GHOSTTY_DOCK_DEBUG_AGENTS="$DOCK_TMP/agents.json"
export GHOSTTY_DOCK_DEBUG_OVERVIEW="$DOCK_TMP/overview.json"
export GHOSTTY_DOCK_DEBUG_RECAP_PDF="$DOCK_TMP/recap.pdf"
export GHOSTTY_DOCK_DEBUG_HISTORY="$DOCK_TMP/history.json"
export GHOSTTY_DOCK_DEBUG_VIEWER="$DOCK_TMP/viewer.json"
export GHOSTTY_DOCK_DEBUG_PERSONAL="$DOCK_TMP/personal.json"
export GHOSTTY_DOCK_DEBUG_CHANGES="$DOCK_TMP/changes.json"
export GHOSTTY_DOCK_DEBUG_CHANGES_CMD="$DOCK_TMP/changes.cmd"
export GHOSTTY_DOCK_DEBUG_ASSORTED="$DOCK_TMP/assorted.json"
export GHOSTTY_DOCK_RESTORE_CHECK_SECS=3
export GHOSTTY_DOCK_APP_BIN="$DOCK_BIN"
export GHOSTTY_DOCK_UPDATE_DELAY=600
export WEBKIT_DISABLE_DMABUF_RENDERER=1
[ "$(cat /proc/sys/kernel/apparmor_restrict_unprivileged_userns 2>/dev/null)" = 1 ] &&
    export WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS=1
BIN_DIR=$(cd "$(dirname "$DOCK_BIN")" && pwd)
[ -f "$BIN_DIR/../share/ghostty-dock/viewer/viewer.html" ] || export GHOSTTY_DOCK_VIEWER_DIR="$DOCK_ROOT/Resources/viewer"

SURF="$GHOSTTY_DOCK_DEBUG_SURFACES"
DUMP="$GHOSTTY_DOCK_DEBUG_DUMP"
ROWS="$GHOSTTY_DOCK_DEBUG_ROWS"
ST="$GHOSTTY_DOCK_STATE"
CLI="$DOCK_ROOT/bin/ghostty-dock"
export E2E="$DOCK_TMP/e2e"
export E2E_HOOK="$DOCK_ROOT/bin/ghostty-dock-hook"
W="$DOCK_TMP/work"
mkdir -p "$E2E" "$W" "$DOCK_TMP/bin" "$XDG_CONFIG_HOME/ghostty-dock" "$XDG_CONFIG_HOME/claude-panel"
HELPERS=()

function shot() { sleep "${2:-0.7}"; dock_shot "e2e-$1"; }

function e2e_cleanup() {
    local p
    mkdir -p "$DOCK_ROOT/build/e2e-logs" && cp "$DOCK_TMP/app.log" "$DOCK_ROOT/build/e2e-logs/app-$E2E_PHASE.log" 2>/dev/null
    for p in "${HELPERS[@]}"; do kill "$p" 2>/dev/null; done
    pkill -f "$DOCK_TMP/bin/" 2>/dev/null
    for p in $(pgrep -f "^$DOCK_BIN"); do
        tr '\0' '\n' <"/proc/$p/environ" 2>/dev/null | grep -qxF "GHOSTTY_DOCK_STATE=$ST" && kill -9 "$p" 2>/dev/null
    done
    dock_cleanup
}
trap e2e_cleanup EXIT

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
    if wait_for "$secs" "$@"; then ok "$name"; else fail "$name"; return 1; fi
}
function json_has() { [ -s "$1" ] && jq -e "$2" "$1"; } # file, expr
function check_json() { # name, secs, file, expr
    local name=$1 secs=$2 file=$3 expr=$4
    if wait_for "$secs" json_has "$file" "$expr"; then ok "$name"; else
        fail "$name"
        echo "      wanted: $expr"
        jq -c "${5:-.}" "$file" 2>/dev/null | cut -c1-900 | sed 's/^/      got: /'
        return 1
    fi
}
function check_dump() {
    check_json "$1" "$2" "$DUMP" "$3" '[.windows[] | .filter, (.rows[] | {name, status, text, prompt, selected})]'
}
function surface_of() { awk -F'\t' -v w="${2:-0}" -v t="$1" '$1 == w && $2 == t { print $3; exit }' "$SURF"; }
function n_surfaces() { [ "$(awk 'END { print NR }' "$SURF" 2>/dev/null)" = "$1" ]; }
function selected_is() { json_has "$DUMP" "[.windows[0].rows[] | select(.selected) | .name] == [\"$1\"]"; }
function status_of() { jq -r --arg n "$1" '.windows[0].rows[] | select(.name == $n) | .status' "$DUMP" 2>/dev/null; }

function launch() {
    export GDK_BACKEND=x11 LIBGL_ALWAYS_SOFTWARE=1
    "$DOCK_BIN" --gtk-single-instance=true "$@" >>"$DOCK_TMP/app.log" 2>&1 8>&- &
    DOCK_PID=$!
    WID=$(dock_wait_window 30) || { fail "the window opens"; tail -30 "$DOCK_TMP/app.log"; finish; exit 1; }
    focus_main
}
function focus_main() {
    xdotool windowactivate --sync "$WID" 2>/dev/null || xdotool windowfocus "$WID" 2>/dev/null
    sleep 0.4
}
function quit_app() {
    local pid=$DOCK_PID
    if ! kill -0 "$pid" 2>/dev/null; then
        wait "$pid" 2>/dev/null
        fail "the app was still running before the quit (it exited with status $?)"
        DOCK_PID=""
        return
    fi
    kill -TERM "$pid" 2>/dev/null
    for _ in $(seq 50); do kill -0 "$pid" 2>/dev/null || break; sleep 0.2; done
    kill -0 "$pid" 2>/dev/null && { kill -KILL "$pid"; fail "the app quits on TERM"; }
    wait "$pid" 2>/dev/null
    DOCK_PID=""
}
function log_clean() {
    if grep -E "panic|Segmentation|CRITICAL" "$DOCK_TMP/app.log" >/dev/null; then
        fail "no crash or critical warning in the log ($1)"
        grep -E "panic|Segmentation|CRITICAL" "$DOCK_TMP/app.log" | head -5 | sed 's/^/      /'
    else ok "no crash or critical warning in the log ($1)"; fi
}

function app_id() {
    gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus \
        --method org.freedesktop.DBus.ListNames 2>/dev/null |
        grep -o "consulting\.cloudscale\.ghosttydock[a-z-]*" | head -1
}
# act <action> [string]: app.<action> over D-Bus.
function act() {
    local id obj arg params="[]"
    id=$(app_id)
    [ -n "$id" ] || { echo "      (the app is not on the bus)"; return 1; }
    obj="/$(echo "$id" | tr '.-' '/_')"
    if [ $# -ge 2 ]; then
        arg=$(printf '%s' "$2" | sed "s/'/\\\\'/g; s/\t/\\\\t/g")
        params="[<'$arg'>]"
    fi
    gdbus call --session --timeout 5 --dest "$id" --object-path "$obj" --method org.gtk.Actions.Activate \
        "$1" "$params" "{}" >/dev/null
}

# Types a command into the focused terminal.
function type_cmd() {
    xdotool type --delay 12 "$1"
    xdotool key Return
}

# Opens tabs until there are $1.
function tabs_to() {
    local n=$1
    wait_for 20 test -s "$SURF"
    while ! n_surfaces "$n"; do
        local have
        have=$(awk 'END { print NR }' "$SURF" 2>/dev/null)
        [ "${have:-0}" -lt "$n" ] || break
        xdotool key ctrl+shift+t
        wait_for 15 n_surfaces $((have + 1)) || { fail "a tab opens ($have -> $((have + 1)))"; return 1; }
    done
    sleep 1
}

# The fake claude --------------------------------------------------------------
# Records "<folder>\t<arg>..." in claude.log, its pid and session per surface,
# hands hook JSON written to ctl-<surface> to the real hook (its own
# GHOSTTY_DOCK_SURFACE, the tab's), fires SessionStart itself when resumed
# (as Claude Code does), and records its raw stdin in keys-<surface>,
# echoing it to the screen.
cat >"$DOCK_TMP/bin/claude" <<'EOF'
#!/usr/bin/env bash
sid="" prev=""
for a in "$@"; do
    case "$prev" in --resume | --session-id) sid="$a" ;; esac
    prev="$a"
done
{ printf '%s' "$PWD"; for a in "$@"; do printf '\t%s' "$a"; done; printf '\n'; } >>"$E2E/claude.log"
surf=${GHOSTTY_DOCK_SURFACE:-none}
echo $$ >"$E2E/pid-$surf"
ctl="$E2E/ctl-$surf"
rm -f "$ctl" && mkfifo "$ctl"
bash "$(dirname "$0")/hook-listener" "$ctl" $$ "$E2E/hooked-$surf" &
lpid=$!
trap 'kill $lpid 2>/dev/null' EXIT
case " $* " in *" --resume "*)
    pdir="$HOME/.claude/projects/$(printf '%s' "$PWD" | sed 's/[^A-Za-z0-9]/-/g')"
    jq -nc --arg s "$sid" --arg c "$PWD" --arg t "$pdir/$sid.jsonl" \
        '{hook_event_name:"SessionStart",session_id:$s,cwd:$c,transcript_path:$t,source:"resume"}' |
        GHOSTTY_DOCK_TEST_LINEAGE="$$ - -" "$E2E_HOOK"
    ;;
esac
python3 "$(dirname "$0")/stdin-recorder" "$E2E/keys-$surf"
EOF
cat >"$DOCK_TMP/bin/hook-listener" <<'EOF'
#!/usr/bin/env bash
ctl=$1 cpid=$2 log=$3
while kill -0 "$cpid" 2>/dev/null; do
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        printf '%s' "$line" | GHOSTTY_DOCK_TEST_LINEAGE="$cpid - -" "$E2E_HOOK"
        printf '%s\n' "$line" >>"$log"
    done <"$ctl"
done
EOF
cat >"$DOCK_TMP/bin/stdin-recorder" <<'EOF'
import os, sys, tty
out = open(sys.argv[1], "ab", buffering=0)
try:
    tty.setraw(0)
except Exception:
    pass
os.write(1, b"fake claude: ready\r\n")
while True:
    try:
        b = os.read(0, 4096)
    except OSError:
        break
    if not b:
        break
    out.write(b)
    os.write(1, b.replace(b"\r", b"\r\n"))
EOF
chmod +x "$DOCK_TMP/bin/claude" "$DOCK_TMP/bin/hook-listener"
export PATH="$DOCK_TMP/bin:$PATH"

# Hands hook JSON to the fake claude in the tab with surface $1.
function hook() {
    local surf=$1 json=$2 before
    before=$(cat "$E2E/hooked-$surf" 2>/dev/null | wc -l)
    timeout 10 bash -c 'printf "%s\n" "$1" >"$2"' _ "$json" "$E2E/ctl-$surf" || { fail "hook JSON reached the tab ($surf)"; return 1; }
    for _ in $(seq 50); do
        [ "$(cat "$E2E/hooked-$surf" 2>/dev/null | wc -l)" -gt "$before" ] && return 0
        sleep 0.1
    done
    fail "the hook ran in the tab ($surf)"
    return 1
}

# Transcripts: Sonnet 4.5, two prompts and two replies; the second reply
# calls a tool. Session k: context 30k, 40k, 50k.
MODEL=claude-sonnet-4-6
function transcript() { # file sid cwd k command
    local f=$1 sid=$2 cwd=$3 k=$4 cmd=$5 t1 t2
    t1=$(date -u -d '-4 minutes' +%Y-%m-%dT%H:%M:%S.000Z)
    t2=$(date -u -d '-2 minutes' +%Y-%m-%dT%H:%M:%S.000Z)
    mkdir -p "$(dirname "$f")"
    {
        jq -nc --arg s "$sid" --arg c "$cwd" --arg t "$t1" \
            '{type:"user",sessionId:$s,cwd:$c,timestamp:$t,entrypoint:"cli",uuid:"u1",message:{role:"user",content:"Run the tests for \($c | split("/") | last)"}}'
        jq -nc --arg s "$sid" --arg c "$cwd" --arg t "$t1" --arg m "$MODEL" --argjson k "$k" \
            '{type:"assistant",sessionId:$s,cwd:$c,timestamp:$t,requestId:"req_\($s)_1",uuid:"a1",
              message:{id:"msg_\($s)_1",model:$m,role:"assistant",content:[{type:"text",text:"Looking."}],
                usage:{input_tokens:(1000*$k),cache_creation_input_tokens:20000,cache_read_input_tokens:0,output_tokens:(2000*$k)}}}'
        jq -nc --arg s "$sid" --arg c "$cwd" --arg t "$t2" \
            '{type:"user",sessionId:$s,cwd:$c,timestamp:$t,entrypoint:"cli",uuid:"u2",message:{role:"user",content:"Go on"}}'
        jq -nc --arg s "$sid" --arg c "$cwd" --arg t "$t2" --arg m "$MODEL" --argjson k "$k" --arg cmd "$cmd" \
            '{type:"assistant",sessionId:$s,cwd:$c,timestamp:$t,requestId:"req_\($s)_2",uuid:"a2",
              message:{id:"msg_\($s)_2",model:$m,role:"assistant",
                content:[{type:"tool_use",id:"toolu_\($s)",name:"Bash",input:{command:$cmd,description:"Run it"}}],
                usage:{input_tokens:500,cache_creation_input_tokens:(9500 + 10000*($k-1)),cache_read_input_tokens:20000,output_tokens:1500}}}'
    } >"$f"
}
# The expected figures, from the token counts above and Anthropic's
# published Sonnet 4.6 prices per million tokens: input $3, output $15,
# cache writes (5 min) $3.75, cache reads $0.30.
function expected_cost() { # k
    python3 -c '
import sys
k = int(sys.argv[1])
inp = 1000 * k + 500
out = 2000 * k + 1500
cw = 20000 + 9500 + 10000 * (k - 1)
cr = 20000
print("%.6f" % ((inp * 3 + out * 15 + cw * 3.75 + cr * 0.30) / 1e6))' "$1"
}
function expected_context() { echo $((500 + 20000 + 9500 + 10000 * ($1 - 1))); }

# ======================================================================================
function phase_flow() {
    local names=(alpha beta gamma) cmds=("npm test" "make build" "cargo test --all")
    local sids=(aaaaaaaa-1111-4111-8111-000000000001 bbbbbbbb-2222-4222-8222-000000000002 cccccccc-3333-4333-8333-000000000003)
    local flags=("--permission-mode plan" "--model opus" "--dangerously-skip-permissions --add-dir /tmp")
    local i n
    for i in 0 1 2; do
        n=${names[$i]}
        mkdir -p "$W/$n"
        transcript "$HOME/.claude/projects/$(printf '%s' "$W/$n" | sed 's/[^A-Za-z0-9]/-/g')/${sids[$i]}.jsonl" \
            "${sids[$i]}" "$W/$n" $((i + 1)) "${cmds[$i]}"
    done
    # New and resumed sessions: no --remote-control added (the default
    # follows a setting); permissions bypassed unless a mode is given.
    printf 'CLAUDE_PANEL_REMOTE_CONTROL=off\nCLAUDE_PANEL_BYPASS_PERMISSIONS=true\n' >"$XDG_CONFIG_HOME/claude-panel/options"

    # A stand-in notification daemon and a watch on the launcher badge.
    local DAEMON_LOG="$DOCK_TMP/notifyd.jsonl" BADGE_LOG="$DOCK_TMP/badge.log"
    : >"$DAEMON_LOG"
    echo 60000 >"$DOCK_TMP/idle-ms"
    python3 "$(dirname "$0")/fake-notifyd.py" "$DAEMON_LOG" "$DOCK_TMP/idle-ms" &
    HELPERS+=($!)
    dbus-monitor --session "type='signal',interface='com.canonical.Unity.LauncherEntry'" >"$BADGE_LOG" 2>&1 &
    HELPERS+=($!)
    wait_for 5 grep -q '"org.freedesktop.Notifications"' "$DAEMON_LOG"
    function notified() { jq -se "[.[] | select(.ev == \"Notify\")] | $1" "$DAEMON_LOG"; }
    function badge_is() {
        awk '/member=Update/ { c = "" } /int64/ { c = $NF } END { print c }' "$BADGE_LOG" | grep -qx "$1"
    }

    cd "$W" || exit 1
    launch
    ok "the window opens"
    check_dump "one shell row" 20 '.windows[0].rows | length == 1'

    # Each tab: check its GHOSTTY_DOCK_SURFACE against the app's id, then
    # start claude in its folder with its flags.
    local S=()
    for i in 0 1 2; do
        [ "$i" -gt 0 ] && tabs_to $((i + 1))
        wait_for 10 n_surfaces $((i + 1))
        S[$i]=$(surface_of "$i")
        sleep 0.8
        type_cmd "echo \"\$GHOSTTY_DOCK_SURFACE\" > $E2E/env-$i; cd $W/${names[$i]} && claude --session-id ${sids[$i]} ${flags[$i]}"
        wait_for 10 test -s "$E2E/pid-${S[$i]}"
        if [ -n "${S[$i]}" ] && [ "$(cat "$E2E/env-$i" 2>/dev/null)" = "${S[$i]}" ] && [ -s "$E2E/pid-${S[$i]}" ]; then
            ok "tab $i: GHOSTTY_DOCK_SURFACE is its surface id and claude runs in it"
        else
            fail "tab $i: GHOSTTY_DOCK_SURFACE is its surface id ('$(cat "$E2E/env-$i" 2>/dev/null)' vs '${S[$i]}') and claude runs"
        fi
    done
    S0=${S[0]} S1=${S[1]} S2=${S[2]}
    export S0 S1 S2

    function ev() { # surface index, event JSON (without session fields)
        local i=$1 extra=$2 n=${names[$1]} t
        t="$HOME/.claude/projects/$(printf '%s' "$W/$n" | sed 's/[^A-Za-z0-9]/-/g')/${sids[$i]}.jsonl"
        hook "${S[$i]}" "$(jq -nc --arg s "${sids[$i]}" --arg c "$W/$n" --arg t "$t" --argjson x "$extra" \
            '{session_id:$s,cwd:$c,transcript_path:$t,permission_mode:"default"} + $x')"
    }

    # 1. SessionStart: idle.
    for i in 0 1 2; do ev $i '{"hook_event_name":"SessionStart","source":"startup"}'; done
    check_dump "SessionStart: three idle rows named after their folders" 10 \
        '[.windows[0].rows[] | {(.name): .status}] | add == {"alpha":"idle","beta":"idle","gamma":"idle"}'
    check_dump "rows are alphabetical" 3 '[.windows[0].rows[].name] == ["alpha","beta","gamma"]'
    for i in 0 1 2; do
        jq -e --arg s "${sids[$i]}" '.session_id == $s and (.claude_pid | type) == "number"' \
            "$ST/sessions/srf-${S[$i]}.json" >/dev/null 2>&1 &&
            ok "the hook wrote srf-<surface>.json for ${names[$i]} (with claude's pid)" ||
            fail "the hook wrote srf-<surface>.json for ${names[$i]}"
    done

    # 2. UserPromptSubmit: running.
    for i in 0 1 2; do ev $i '{"hook_event_name":"UserPromptSubmit","prompt":"Run the tests"}'; done
    check_dump "UserPromptSubmit: running" 10 '[.windows[0].rows[].status] == ["running","running","running"]'
    check_dump "the running text says how long" 3 '[.windows[0].rows[].text | test("^running")] | all'
    check "nothing is notified for running" 1 notified 'length == 0'

    # 3. Notification permission_prompt: needs you, "Allow Bash: <command>".
    for i in 0 1 2; do
        ev $i '{"hook_event_name":"Notification","notification_type":"permission_prompt","message":"Claude needs your permission to use Bash"}'
    done
    check_dump "permission_prompt: needs you" 10 '[.windows[0].rows[].status] == ["waiting","waiting","waiting"]'
    check_dump "the prompt names the call from the transcript" 3 \
        '[.windows[0].rows[].prompt] == ["Allow Bash: npm test","Allow Bash: make build","Allow Bash: cargo test --all"]'
    check_dump "the text says needs you" 3 '[.windows[0].rows[].text | startswith("needs you")] | all'
    check_dump "counters: 3 needing you" 3 '.windows[0].counts.waiting == 3'
    check "Allow and Deny under each waiting row" 10 \
        bash -c "[ \$(awk -F'\t' '\$1 == \"button\" && \$3 == \"rows-answer-button\" && (\$4 == \"Allow\" || \$4 == \"Deny\")' '$ROWS' | wc -l) -ge 6 ]"
    shot answer-buttons 1
    check "alpha is notified (not on screen): title its name, body the prompt" 10 \
        notified 'map(select(.summary == "alpha" and .body == "Allow Bash: npm test")) | length == 1'
    check "beta is notified" 5 notified 'map(select(.summary == "beta" and .body == "Allow Bash: make build")) | length == 1'
    check "a notification has Allow and Deny" 2 \
        notified 'map(select(.summary == "alpha"))[0].actions as $a | ($a | index("Allow")) != null and ($a | index("Deny")) != null'
    check "the launcher badge (Unity LauncherEntry) says 3" 10 badge_is 3
    grep -q 'application://consulting.cloudscale.ghosttydock' "$BADGE_LOG" &&
        ok "the badge is for the app's desktop file" || fail "the badge is for the app's desktop file"

    # 4. The jump: focus --next from gamma (selected) goes to alpha; Ctrl+Alt+J on to beta.
    check_dump "gamma (the newest tab) is selected" 3 '[.windows[0].rows[] | select(.selected) | .name] == ["gamma"]'
    OUT=$(timeout 20 "$CLI" focus --next 2>&1)
    check "ghostty-dock focus --next goes to the next one waiting (alpha)" 5 selected_is alpha || echo "      out: $OUT"
    focus_main
    xdotool key ctrl+alt+j
    check "Ctrl+Alt+J goes to the next one waiting (beta)" 5 selected_is beta

    # 5. Allow on alpha's row types Return into alpha's terminal.
    : >"$E2E/keys-$S0"
    local xy prev="" k
    for k in 1 2 3 4 5 6; do
        xy=$(awk -F'\t' '$1 == "row" { row = $3 } $1 == "button" && $3 == "rows-answer-button" && $4 == "Allow" && row == "alpha" && $9 == 1 {
            printf "%d %d\n", $5 + $7 / 2, $6 + $8 / 2; exit }' "$ROWS" 2>/dev/null)
        [ -n "$xy" ] && [ "$xy" = "$prev" ] && break
        prev=$xy
        sleep 1.1
    done
    if [ -n "$xy" ]; then
        # shellcheck disable=SC2086
        xdotool mousemove --window "$WID" $xy click 1
        check "Allow on alpha's row types Return into alpha's terminal" 5 \
            bash -c "[ \"\$(od -An -tx1 '$E2E/keys-$S0' | tr -d ' \n')\" = 0d ]"
        [ ! -s "$E2E/keys-$S1" ] && [ ! -s "$E2E/keys-$S2" ] && ok "and nothing into the others" || fail "and nothing into the others"
    else
        fail "Allow button for alpha found in the rows debug file"
    fi
    ev 0 '{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"npm test"}}'
    ev 2 '{"hook_event_name":"Stop"}'
    check_dump "after Allow alpha runs; gamma finished; beta still needs you" 10 \
        '[.windows[0].rows[] | {(.name): .status}] | add == {"alpha":"running","beta":"waiting","gamma":"finished"}'
    local gfin
    gfin="Finished · \$$(printf '%.2f' "$(expected_cost 3)") so far"
    check "a finished session is notified ($gfin)" 10 notified "map(select(.summary == \"gamma\" and .body == \"$gfin\")) | length == 1" ||
        jq -c 'select(.ev == "Notify") | {summary, body}' "$DAEMON_LOG" | sed 's/^/      daemon: /'
    check "the badge drops to 1" 10 badge_is 1
    shot sidebar-statuses 1

    # 6. The counters filter the rows.
    local ry rx c hit=false
    ry=$(awk -F'\t' '$1 == "row" { print $5; exit }' "$ROWS")
    rx=$(awk -F'\t' '$1 == "row" { print $4; exit }' "$ROWS")
    if [ -n "$ry" ]; then
        for c in 22 26 30 18 34; do
            xdotool mousemove --window "$WID" $((rx + 14)) $((ry - c)) click 1
            if wait_for 2 json_has "$DUMP" '.windows[0].filter != null and (.windows[0].rows | map(select(.shown != false)) | length) < 3'; then
                hit=true
                break
            fi
        done
    fi
    if $hit; then
        local fw
        fw=$(jq -r '.windows[0].filter' "$DUMP")
        ok "a counter click filters the rows ($fw)"
        check_dump "the $fw filter shows only the $fw row" 3 \
            "[.windows[0].rows[] | select(.shown) | .status] == [\"$fw\"] and .windows[0].shown == 1"
        shot counters-filter 0.5
        xdotool mousemove --window "$WID" $((rx + 14)) $((ry - c)) click 1
        check_dump "a second click shows them all" 5 '.windows[0].filter == null and ([.windows[0].rows[] | select(.shown != false)] | length) == 3'
    else
        fail "a counter click filters the rows (no counter found above the first row at x=$((rx + 14)))"
        shot counters-filter 0.2
    fi

    # 7. The bell's list.
    act dock-bell
    check "the bell list opens" 5 jq -se 'any(.[]; .ev == "bell-open")' "$GHOSTTY_DOCK_DEBUG_NOTIFY"
    shot notifications 0.8
    xdotool key Escape
    sleep 0.3

    # 8. Stop: finished; looked at: idle.
    ev 0 '{"hook_event_name":"Stop"}'
    ev 1 '{"hook_event_name":"PostToolUse","tool_name":"Bash"}'
    ev 1 '{"hook_event_name":"Stop"}'
    check_dump "Stop: alpha and gamma (not on screen) are finished" 10 \
        '[.windows[0].rows[] | select(.name != "beta") | .status] == ["finished","finished"]'
    OUT=$(timeout 20 "$CLI" focus alpha 2>&1)
    check "ghostty-dock focus alpha selects it" 5 selected_is alpha || echo "      out: $OUT"
    check_dump "alpha, looked at, is idle" 20 '.windows[0].rows[] | select(.name == "alpha") | .status == "idle"'
    timeout 20 "$CLI" focus gamma >/dev/null 2>&1
    check_dump "gamma, looked at, is idle" 10 '.windows[0].rows[] | select(.name == "gamma") | .status == "idle"'
    timeout 20 "$CLI" focus beta >/dev/null 2>&1
    check_dump "beta, looked at, is idle: all three idle" 10 '[.windows[0].rows[].status] == ["idle","idle","idle"]'
    check "the badge is 0" 10 badge_is 0

    # 9. ghostty-dock list / send / read / wait.
    local LIST
    LIST=$(timeout 20 "$CLI" list --json 2>&1)
    for i in 0 1 2; do
        local want_cost want_ctx
        want_cost=$(expected_cost $((i + 1)))
        want_ctx=$(expected_context $((i + 1)))
        if jq -e --arg n "${names[$i]}" --arg s "${sids[$i]}" --argjson c "$want_cost" --argjson x "$want_ctx" --arg surf "${S[$i]}" \
            '.[] | select(.name == $n) | .status == "idle" and .session_id == $s and .surface == $surf
                and ((.cost - $c) | fabs) < 1e-6 and .context == $x' <<<"$LIST" >/dev/null 2>&1; then
            ok "list --json: ${names[$i]} idle, its session, cost \$$want_cost, context $want_ctx"
        else
            fail "list --json: ${names[$i]} idle, its session, cost \$$want_cost, context $want_ctx"
            jq -c --arg n "${names[$i]}" '.[] | select(.name == $n) | {status, session_id, surface, cost, context}' <<<"$LIST" 2>/dev/null | sed 's/^/      got: /' ||
                sed 's/^/      out: /' <<<"$LIST" | head -5
        fi
    done
    OUT=$(timeout 20 "$CLI" list 2>&1)
    grep -Eq '^idle +alpha' <<<"$OUT" && ok "list: the table" || { fail "list: the table"; sed 's/^/      out: /' <<<"$OUT" | head -5; }
    : >"$E2E/keys-$S0"
    OUT=$(timeout 20 "$CLI" send alpha "hello-e2e-42" --enter 2>&1)
    check "send types into alpha's terminal (+ Enter)" 5 bash -c "grep -q 'hello-e2e-42' '$E2E/keys-$S0' && od -An -c '$E2E/keys-$S0' | grep -q '\\\\r'" || echo "      out: $OUT"
    OUT=$(timeout 20 "$CLI" wait alpha 'hello-e2e-42' --timeout 10 2>&1)
    [ $? = 0 ] && grep -q hello-e2e-42 <<<"$OUT" && ok "wait sees it on alpha's screen" || { fail "wait sees it on alpha's screen"; echo "      out: $OUT"; }
    OUT=$(timeout 20 "$CLI" read alpha 2>&1)
    grep -q "fake claude: ready" <<<"$OUT" && grep -q hello-e2e-42 <<<"$OUT" && ok "read returns alpha's screen" ||
        { fail "read returns alpha's screen"; sed 's/^/      out: /' <<<"$OUT" | head -8; }

    # 10. Cost on the rows and in Usage.
    for i in 0 1 2; do
        local fig
        fig="$(($(expected_context $((i + 1))) / 1000))k ctx · \$$(printf '%.2f' "$(expected_cost $((i + 1)))")"
        check_json "the ${names[$i]} row shows \"$fig\"" 20 "$GHOSTTY_DOCK_DEBUG_COST" \
            ".rows[] | select(.name == \"${names[$i]}\") | .figures == \"$fig\"" '[.rows[] | {name, figures}]'
        check_json "the meter's figures for ${names[$i]} are exact" 5 "$GHOSTTY_DOCK_DEBUG_COST" \
            "((.sessions[\"${sids[$i]}\"].dollars - $(expected_cost $((i + 1)))) | fabs) < 1e-9 and .sessions[\"${sids[$i]}\"].context == $(expected_context $((i + 1)))" \
            ".sessions[\"${sids[$i]}\"]"
    done
    timeout 20 "$CLI" focus alpha >/dev/null 2>&1
    function ucmd() { printf '%s\n' "$*" >"$GHOSTTY_DOCK_DEBUG_USAGE_CMD.tmp" && mv "$GHOSTTY_DOCK_DEBUG_USAGE_CMD.tmp" "$GHOSTTY_DOCK_DEBUG_USAGE_CMD"; }
    function utext() { printf '(.panes[0].texts | any(contains("%s")))' "$1"; }
    local acost
    acost="\$$(printf '%.2f' "$(expected_cost 1)")"
    json_has "$GHOSTTY_DOCK_DEBUG_USAGE" '.open' || { focus_main; xdotool key ctrl+shift+i; }
    check_json "Usage shows alpha's session" 15 "$GHOSTTY_DOCK_DEBUG_USAGE" \
        ".panes[0].shown and .panes[0].sid == \"${sids[0]}\" and .tab == \"session\"" '{open, tab, panes: [.panes[] | {shown, sid}]}'
    check_json "Usage: alpha spent $acost over 2 turns" 15 "$GHOSTTY_DOCK_DEBUG_USAGE" \
        "$(utext "$acost") and (.panes[0].texts | index(\"turns\") as \$i | \$i != null and .[\$i - 1] == \"2\")" '.panes[0].texts'
    check_json "Usage: context 30k of the 200k window (15%)" 5 "$GHOSTTY_DOCK_DEBUG_USAGE" \
        "$(utext "30k (15%)") and $(utext "200k window")" '.panes[0].texts'
    shot usage-session 1.5
    ucmd tab history
    local total
    total="\$$(python3 -c "print('%.2f' % sum(float(x) for x in '$(expected_cost 1) $(expected_cost 2) $(expected_cost 3)'.split()))")"
    check_json "Usage Long Term: today's spend includes Sonnet 4.6" 15 "$GHOSTTY_DOCK_DEBUG_USAGE" \
        ".tab == \"history\" and $(utext "Sonnet 4.6")" '.panes[0].texts'
    check_json "Usage Long Term: the three sessions' $total" 5 "$GHOSTTY_DOCK_DEBUG_USAGE" "$(utext "$total")" '.panes[0].texts'
    shot usage-history 1.5
    ucmd tab scripts
    check_json "Usage Scripts: the page shows" 10 "$GHOSTTY_DOCK_DEBUG_USAGE" '.tab == "scripts"' '{tab, scripts}'
    shot usage-scripts 1.5
    ucmd tab session

    # 11. Quit and relaunch: each session is resumed with its flags.
    check_json "layout.json has the three sessions with their argv" 15 "$ST/layout.json" \
        "[.windows[0].tabs[].sid] == [\"${sids[0]}\",\"${sids[1]}\",\"${sids[2]}\"]" '.windows[0].tabs'
    quit_app
    log_clean "first run"
    # Claude Code ends with its terminal (SIGHUP); make sure no fake is left.
    for i in 0 1 2; do kill "$(cat "$E2E/pid-${S[$i]}" 2>/dev/null)" 2>/dev/null; done
    sleep 1
    : >"$E2E/claude.log"
    : >"$SURF"
    rm -f "$DUMP"
    cd "$HOME" || exit 1
    launch
    ok "the app relaunches"
    local T=$'\t' line want
    local expect=(
        "$W/alpha${T}--resume${T}${sids[0]}${T}--permission-mode${T}plan"
        "$W/beta${T}--resume${T}${sids[1]}${T}--dangerously-skip-permissions${T}--model${T}opus"
        "$W/gamma${T}--resume${T}${sids[2]}${T}--dangerously-skip-permissions${T}--add-dir${T}/tmp"
    )
    for i in 0 1 2; do
        want=${expect[$i]}
        if wait_for 20 grep -qxF -- "$want" "$E2E/claude.log"; then
            ok "${names[$i]} is resumed: claude ${want#*"$T"}"
        else
            fail "${names[$i]} is resumed: claude $(tr '\t' ' ' <<<"${want#*"$T"}")"
            sed 's/^/      claude.log: /' "$E2E/claude.log"
        fi
    done
    [ "$(grep -c . "$E2E/claude.log")" = 3 ] && ok "each once" || { fail "each once ($(grep -c . "$E2E/claude.log") runs)"; }
    check_dump "the three sessions are back in the sidebar" 20 \
        '[.windows[0].rows[] | {(.name): .status}] | add == {"alpha":"idle","beta":"idle","gamma":"idle"}'
    check_json "the restore says they came back" 20 "$DUMP.restore" '.restored == true or .restored == 3 or (.restored | type) == "number"'
    shot restore-banner 1.5
    quit_app
    log_clean "relaunch"
}

# ======================================================================================
function phase_hold() {
    local HOLD COUNT
    HOLD="$(dirname "$DOCK_BIN")/ghostty-dock-hold"
    [ -x "$HOLD" ] || { fail "the holder is built ($HOLD)"; return; }
    COUNT="$DOCK_TMP/count"
    export TMPDIR="$DOCK_TMP/tmp"
    mkdir -p "$TMPDIR"
    cat >>"$XDG_CONFIG_HOME/ghostty/config" <<'EOF'
keybind = ctrl+alt+shift+h=write_scrollback_file:copy
keybind = ctrl+alt+shift+j=write_screen_file:copy
EOF
    function count() { cat "$COUNT" 2>/dev/null || echo 0; }
    function counting() { local a b; a=$(count); sleep 1.5; b=$(count); [ "$b" -gt "$a" ] 2>/dev/null; }
    function terminal_text() {
        rm -rf "${TMPDIR:?}"/*
        xdotool key ctrl+alt+shift+h
        sleep 0.5
        xdotool key ctrl+alt+shift+j
        for _ in $(seq 25); do [ -n "$(find "$TMPDIR" -name 'screen.txt' 2>/dev/null)" ] && break; sleep 0.2; done
        find "$TMPDIR" -name '*.txt' -exec cat {} + 2>/dev/null
    }
    cd "$W" || exit 1
    launch
    ok "the window opens"
    wait_for 20 n_surfaces 1
    check "the tab runs in a holder" 10 bash -c "[ \"\$('$HOLD' list | grep -c .)\" = 1 ]"
    sleep 1
    type_cmd "echo e2e-held-marker; i=0; while :; do i=\$((i+1)); echo \$i > $COUNT; echo tick-\$i; sleep 0.3; done"
    check "the counter runs" 10 counting
    shot hold-before 0.5
    local old=$DOCK_PID at
    xdotool key ctrl+shift+q
    for _ in $(seq 50); do kill -0 "$old" 2>/dev/null || break; sleep 0.2; done
    kill -0 "$old" 2>/dev/null && { fail "Ctrl+Shift+Q quits"; kill -KILL "$old"; } || ok "Ctrl+Shift+Q quits"
    wait "$old" 2>/dev/null
    DOCK_PID=""
    check "the counter keeps counting with no app" 5 counting
    at=$(count)
    sleep 1
    : >"$SURF"
    rm -f "$DUMP"
    launch
    check "the relaunched app has one tab" 20 n_surfaces 1
    check "the holder is reattached" 10 bash -c "[ \"\$('$HOLD' list --detached | grep -c .)\" = 0 ] && [ \"\$('$HOLD' list | grep -c .)\" = 1 ]"
    check "the counter is still counting" 5 counting
    sleep 1
    local text
    text=$(terminal_text)
    grep -q e2e-held-marker <<<"$text" && ok "the scrollback from before the quit is replayed" || fail "the scrollback from before the quit is replayed"
    grep -q "tick-$((at + 1))\$" <<<"$text" && ok "with what was written while no app was there (tick-$((at + 1)))" ||
        fail "with what was written while no app was there (tick-$((at + 1)))"
    shot hold-after 0.5
    quit_app
    log_clean "hold"
}

# ======================================================================================
function phase_features() {
    # A repo with changes, transcripts for History, Agents and the Recap.
    local REPO="$W/shop" G=(git -c user.name=t -c user.email=t@example.invalid -c init.defaultBranch=main)
    mkdir -p "$REPO" "$W/docs"
    "${G[@]}" init -q "$REPO" && printf 'one\n' >"$REPO/a.txt" && "${G[@]}" -C "$REPO" add a.txt &&
        "${G[@]}" -C "$REPO" commit -q -m "Start the shop" && printf 'one\ntwo\n' >"$REPO/a.txt" && printf 'new\n' >"$REPO/b.txt"
    transcript "$HOME/.claude/projects/$(printf '%s' "$REPO" | sed 's/[^A-Za-z0-9]/-/g')/sid-shop.jsonl" sid-shop "$REPO" 1 "npm test"
    transcript "$HOME/.claude/projects/-srv-api/sid-oldapi.jsonl" sid-oldapi /srv/api 2 "make"
    touch -d '3 days ago' "$HOME/.claude/projects/-srv-api/sid-oldapi.jsonl"
    local CP
    CP="$HOME/.claude/projects/$(printf '%s' "$REPO" | sed 's/[^A-Za-z0-9]/-/g')"
    mkdir -p "$CP/sid-shop/subagents" "$HOME/.claude/agents"
    printf -- '---\nname: reviewer\ndescription: Reviews diffs\nmodel: sonnet\ncolor: green\n---\nYou review.\n' >"$HOME/.claude/agents/reviewer.md"
    printf '%s\n' '{"agentType":"Explore","description":"Find the cart code","requestShape":"background"}' >"$CP/sid-shop/subagents/agent-a1.meta.json"
    printf '%s\n' "{\"type\":\"assistant\",\"requestId\":\"r9\",\"timestamp\":\"$(date -u +%Y-%m-%dT%H:%M:%S.000Z)\",\"message\":{\"id\":\"m9\",\"model\":\"claude-haiku-4-5\",\"usage\":{\"input_tokens\":100,\"output_tokens\":100},\"content\":[{\"type\":\"tool_use\",\"name\":\"Grep\",\"input\":{\"pattern\":\"cart\"}}]}}" >"$CP/sid-shop/subagents/agent-a1.jsonl"
    printf '# Plan\n\n| Step | Owner |\n| --- | --- |\n| Port | dock |\n\n- [x] render\n- [ ] ship\n\n```rust\nfn main() {}\n```\n' >"$W/docs/plan.md"
    printf '<html><head><title>E2E Page</title></head><body><h1>Hello from e2e</h1></body></html>\n' >"$W/docs/index.html"

    cd "$REPO" || exit 1
    launch
    ok "the window opens"
    tabs_to 3
    local S0 S1 S2
    S0=$(surface_of 0) S1=$(surface_of 1) S2=$(surface_of 2)
    jq -nc --arg k "srf-$S0" --arg c "$REPO" --argjson now "$(date +%s)" \
        '{key:$k,status:"waiting",since:$now,updated:$now,created:($now-600),session_id:"sid-shop",project:$c,cwd:$c,name:"shop",
          claude_pid:null,event:"Notification",prompt:"Allow Bash: npm test",ask:{kind:"permission"}}' >"$ST/sessions/srf-$S0.json"
    dock_fake_session "$S1" running api /srv/api
    dock_fake_session "$S2" idle web "$W/docs"
    check_dump "three sessions show" 10 '[.windows[0].rows[].status] | sort == ["idle","running","waiting"]'

    # Settings: every page.
    act dock-settings sidebar
    check_json "Settings opens" 10 "$GHOSTTY_DOCK_DEBUG_SETTINGS" '.window.open == true' '.window'
    local p pages
    pages=$(jq -r '.window.pages[]' "$GHOSTTY_DOCK_DEBUG_SETTINGS" 2>/dev/null)
    [ "$(wc -w <<<"$pages")" -ge 6 ] && ok "Settings has its pages ($(tr '\n' ' ' <<<"$pages"))" || fail "Settings has its pages ($pages)"
    for p in $pages; do
        act dock-settings "$p"
        check_json "Settings page $p shows" 5 "$GHOSTTY_DOCK_DEBUG_SETTINGS" ".window.page == \"$p\"" '.window'
        shot "settings-${p//./-}" 1
    done
    # Themes.
    act dock-settings theme
    act dock-setting $'dock.theme\tNord'
    check_json "a dark theme (Nord) colours the sidebar" 10 "$GHOSTTY_DOCK_DEBUG_SETTINGS" '.theme.sidebar == "Nord"' '.theme'
    shot themes-nord-settings 1
    act dock-setting $'dock.theme\tCatppuccin Latte'
    check_json "a light theme (Catppuccin Latte) colours the sidebar" 10 "$GHOSTTY_DOCK_DEBUG_SETTINGS" '.theme.sidebar == "Catppuccin Latte"' '.theme'
    local swin
    swin=$(xdotool search --name "^Ghostty Dock Settings$" 2>/dev/null | head -1)
    [ -n "$swin" ] && { xdotool windowfocus "$swin" 2>/dev/null; sleep 0.3; xdotool key Escape; }
    check_json "Settings closes" 5 "$GHOSTTY_DOCK_DEBUG_SETTINGS" '.window.open == false' '.window'
    focus_main
    shot themes-latte 1.5
    act dock-setting $'dock.theme\t'
    sleep 1

    # Agents: three pages.
    act dock-agents activity
    check_json "Agents: Activity" 10 "$GHOSTTY_DOCK_DEBUG_AGENTS" '.open and .page == "activity"' '{open, page}'
    shot agents-activity 1.5
    act dock-agents setup
    check_json "Agents: Set Up" 10 "$GHOSTTY_DOCK_DEBUG_AGENTS" '.page == "setup"' '{open, page}'
    shot agents-setup 1.5
    act dock-agents find
    check_json "Agents: Find" 10 "$GHOSTTY_DOCK_DEBUG_AGENTS" '.page == "find"' '{open, page}'
    shot agents-find 1.5
    local aw
    aw=$(xdotool search --onlyvisible --name '^Agents$' 2>/dev/null | head -1)
    if [ -n "$aw" ]; then
        # Escape goes to Find's search entry: click the window's ✕ (top right).
        eval "$(xdotool getwindowgeometry --shell "$aw")"
        xdotool mousemove $((X + WIDTH - 28)) $((Y + 23)) click 1
    fi
    check "the Agents window closes" 5 bash -c "! xdotool search --onlyvisible --name '^Agents\$' | grep -q ."
    focus_main

    # Overview and the Daily Recap.
    xdotool key ctrl+shift+o
    check_json "Overview: three tiles" 15 "$GHOSTTY_DOCK_DEBUG_OVERVIEW" '.overview.open and (.overview.tiles | length) == 3' '.overview | {open, tiles: [.tiles[]?.name]}'
    shot overview 1
    xdotool key Escape
    sleep 0.5
    focus_main
    xdotool key ctrl+shift+y
    check_json "Daily Recap opens with today" 20 "$GHOSTTY_DOCK_DEBUG_OVERVIEW" '.recap.open and (.recap.loading | not)' '.recap | {open, loading, title, totals}'
    shot recap 1
    local rw
    rw=$(xdotool search --name '^Daily Recap$' 2>/dev/null | head -1)
    [ -n "$rw" ] && { xdotool windowfocus "$rw" 2>/dev/null; sleep 0.3; xdotool key Escape; }
    focus_main

    # Viewer and browser beside the first tab.
    xdotool key ctrl+Page_Up ctrl+Page_Up
    sleep 0.5
    act dock-view "$S0"$'\t'"$W/docs/plan.md"
    check_json "the viewer renders Markdown beside the tab" 30 "$GHOSTTY_DOCK_DEBUG_VIEWER" \
        '.sides[0].viewer.shown and .sides[0].viewer.files[0].page.rendered and .sides[0].viewer.files[0].page.heading == "Plan"' '.sides[0].viewer'
    shot viewer 1
    local PORT
    PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
    python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$W/docs" >/dev/null 2>&1 8>&- &
    HELPERS+=($!)
    for _ in $(seq 25); do (exec 3<>/dev/tcp/127.0.0.1/"$PORT") 2>/dev/null && break; sleep 0.2; done
    act dock-browse "$S0"$'\t'"http://127.0.0.1:$PORT/index.html"
    check_json "the browser shows the page beside the tab" 30 "$GHOSTTY_DOCK_DEBUG_VIEWER" \
        '.sides[0].browser.shown and .sides[0].browser.tabs[0].title == "E2E Page"' '.sides[0].browser'
    shot browser 1.5
    focus_main
    xdotool key ctrl+shift+b
    sleep 0.5
    xdotool key ctrl+shift+e
    sleep 0.5

    # History and Find.
    focus_main
    eval "$(xdotool getwindowgeometry --shell "$WID")"
    xdotool mousemove $((X + 60)) $((Y + HEIGHT - 14)) click 1
    check_json "the History bar opens" 5 "$GHOSTTY_DOCK_DEBUG_HISTORY" '.open == true' '{open, panels: [.panels[] | {count}]}'
    shot history 1
    xdotool key Escape
    sleep 0.3
    xdotool mousemove $((X + 60)) $((Y + HEIGHT - 14)) click 1
    sleep 0.5
    focus_main
    xdotool key ctrl+shift+p
    check_json "Find opens" 5 "$GHOSTTY_DOCK_DEBUG_HISTORY" '.find.open == true' '.find'
    xdotool type --delay 40 "api"
    sleep 1
    shot find 0.5
    xdotool key Escape
    sleep 0.5

    # Colours and groups.
    act dock-colour "$S0"$'\tred'
    act dock-colour "$S1"$'\tred'
    act dock-colour "$S2"$'\tviolet'
    act dock-setting $'dock.grouping\tcolour'
    act dock-group-name $'tag:red\tAcme'
    check_json "each row takes its colour" 10 "$GHOSTTY_DOCK_DEBUG_PERSONAL" '[.windows[0].rows[].tag] | sort == ["red","red","violet"]' '.windows[0].rows'
    check_json "colours and a named group" 10 "$GHOSTTY_DOCK_DEBUG_PERSONAL" '.windows[0].groups[] | select(.id == "tag:red") | .title == "Acme" and .count == 2' '.windows[0]'
    shot colours-groups 1

    # View Changes on the repo.
    printf '%s\n' "view $S0" >"$GHOSTTY_DOCK_DEBUG_CHANGES_CMD.tmp" && mv "$GHOSTTY_DOCK_DEBUG_CHANGES_CMD.tmp" "$GHOSTTY_DOCK_DEBUG_CHANGES_CMD"
    check_json "View Changes lists the repo's changes" 15 "$GHOSTTY_DOCK_DEBUG_CHANGES" \
        '.diff.open and (.diff.loading | not) and ([.diff.files[].path] | index("a.txt") != null and index("b.txt") != null)' '.diff | {open, loading, folder, files}'
    shot view-changes 1.5
    printf 'close\n' >"$GHOSTTY_DOCK_DEBUG_CHANGES_CMD.tmp" && mv "$GHOSTTY_DOCK_DEBUG_CHANGES_CMD.tmp" "$GHOSTTY_DOCK_DEBUG_CHANGES_CMD"
    sleep 1
    quit_app
    log_clean "features"
}

# ======================================================================================
function phase_loading() {
    export GHOSTTY_DOCK_COREDUMPCTL="$DOCK_ROOT/tests/crash-report/linux/coredumpctl"
    export FAKE_COREDUMPCTL_LOG="$DOCK_TMP/coredumpctl.log"
    jq -n '{"dock.crash.reportURL": "https://example.invalid/issues/new"}' >"$XDG_CONFIG_HOME/ghostty-dock/settings.json"
    printf '/tmp/one\tsid-one\t\n/tmp/two\tsid-two\t\n' >"$ST/open-sessions.tsv"
    cd "$W" || exit 1
    launch
    ok "the window opens"
    check_json "Loading… covers the window, waiting for 2 sessions" 10 "$GHOSTTY_DOCK_DEBUG_ASSORTED" \
        '.loading.active and .loading.expected == 2' '.loading'
    shot loading 0.7
    check "the Ghostty Dock crashed window opens" 15 bash -c 'xdotool search --name "^Ghostty Dock crashed$"'
    check_json "it offers Report" 5 "$GHOSTTY_DOCK_DEBUG_ASSORTED" '.crash.window and .crash.report_button' '.crash'
    shot crash-window 1
    quit_app
    log_clean "loading"
}

"phase_$E2E_PHASE"
finish
