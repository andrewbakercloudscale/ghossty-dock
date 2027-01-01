#!/usr/bin/env bash
# The cost package, headless: each row's "168k ctx · $3.02" from its
# transcript (subagents included), the git / pull request / ports line under
# it, spend alerts and the cap (Escape into the running session).
#
#   bash tests/linux/cost-test.sh      # after scripts/linux/dock-build.sh <tree>
#   DOCK_BIN=<tree>/zig-out/bin/ghostty bash tests/linux/cost-test.sh
#
# Fixtures: tests/linux/fixtures/cost (see its README for the expected sums).
# A fake `gh` answers PR #42 and counts its calls; a fake claude (a bash
# with a python http.server under it) listens on a port. Debug files:
#   GHOSTTY_DOCK_DEBUG_SURFACES  real surface ids, to write session files for
#   GHOSTTY_DOCK_DEBUG_COST      the figures, lines and alerts (class/dock_cost.zig)
# Screenshots: build/screenshots/cost-*.png.

source "$(dirname "$0")/lib.sh"
dock_headless bash "$0" "$@"

for cmd in jq xdotool import git python3; do
    command -v "$cmd" >/dev/null || { echo "$cmd is required" >&2; exit 1; }
done
[ -x "$DOCK_BIN" ] || { echo "no app at $DOCK_BIN: run scripts/linux/dock-build.sh <tree>" >&2; exit 1; }

FIX="$(cd "$DOCK_ROOT/tests/linux/fixtures/cost" && pwd)"
dock_sandbox
export GHOSTTY_DOCK_DEBUG_SURFACES="$DOCK_TMP/surfaces.tsv"
export GHOSTTY_DOCK_DEBUG_DUMP="$DOCK_TMP/dump.json"
export GHOSTTY_DOCK_DEBUG_COST="$DOCK_TMP/cost.json"
export GHOSTTY_DOCK_COST_EVERY=2
SURF="$GHOSTTY_DOCK_DEBUG_SURFACES"
COST="$GHOSTTY_DOCK_DEBUG_COST"
SESS="$GHOSTTY_DOCK_STATE/sessions"
FAKE=""
SERVER=""
PORT=38123

function cleanup() {
    [ -n "${DOCK_PID:-}" ] && kill "$DOCK_PID" 2>/dev/null
    [ -n "$SERVER" ] && kill "$SERVER" 2>/dev/null
    [ -n "$FAKE" ] && kill "$FAKE" 2>/dev/null
    dock_cleanup
}
trap cleanup EXIT

function wait_cost() {
    local secs=$1 expr=$2 i
    for ((i = 0; i < secs * 5; i++)); do
        [ -s "$COST" ] && jq -e "$expr" "$COST" >/dev/null 2>&1 && return 0
        sleep 0.2
    done
    return 1
}

function check_cost() {
    local name=$1 secs=$2 expr=$3
    if wait_cost "$secs" "$expr"; then
        ok "$name"
    else
        fail "$name"
        echo "      wanted: $expr"
        jq -c '{today, rows, alerts}' "$COST" 2>/dev/null | sed 's/^/      got: /'
    fi
}

function surface_of() {
    awk -F'\t' -v t="$1" '$1 == 0 && $2 == t { print $3; exit }' "$SURF"
}

# A session file like the hook's, with a claude pid and folder of our own.
function session() {
    local surface=$1 status=$2 name=$3 cwd=$4 pid=${5:-null} now
    now=$(date +%s)
    jq -nc --arg k "srf-$surface" --arg st "$status" --arg n "$name" --arg cwd "$cwd" \
        --argjson now "$now" --argjson pid "$pid" \
        '{key:$k,status:$st,since:$now,updated:$now,created:$now,session_id:("sid-"+$n),project:$cwd,cwd:$cwd,
          name:$n,claude_pid:$pid,ghostty_pid:null,tty:null,event:"UserPromptSubmit",tool:null,prompt:null,ask:null}' \
        >"$SESS/srf-$surface.json.tmp" && mv "$SESS/srf-$surface.json.tmp" "$SESS/srf-$surface.json"
}

# Transcripts where Claude Code keeps them.
PROJ="$HOME/.claude/projects"
mkdir -p "$PROJ/-repo/sid-alpha/subagents" "$PROJ/-tmp"
cp "$FIX/alpha.jsonl" "$PROJ/-repo/sid-alpha.jsonl"
cp "$FIX/alpha-agent.jsonl" "$PROJ/-repo/sid-alpha/subagents/agent-1.jsonl"
cp "$FIX/beta.jsonl" "$PROJ/-tmp/sid-beta.jsonl"

# A repo on branch feat: one commit not pushed, one new file.
REPO="$DOCK_TMP/repo"
G=(git -c user.name=t -c user.email=t@example.invalid -c init.defaultBranch=feat)
"${G[@]}" init -q "$REPO" && "${G[@]}" -C "$REPO" commit -q --allow-empty -m one &&
    git clone -q --bare "$REPO" "$DOCK_TMP/remote.git" &&
    git -C "$REPO" remote add origin "$DOCK_TMP/remote.git" && git -C "$REPO" fetch -q origin &&
    git -C "$REPO" branch -q -u origin/feat && "${G[@]}" -C "$REPO" commit -q --allow-empty -m two &&
    echo x >"$REPO/new.txt" || { fail "make the test repo"; finish; exit 1; }

# A fake gh: PR #42 for any branch, and a count of its calls.
mkdir -p "$DOCK_TMP/bin"
cat >"$DOCK_TMP/bin/gh" <<EOF
#!/bin/sh
echo "\$(date +%T) \$PWD \$*" >>"$DOCK_TMP/gh-calls"
[ "\$1 \$2" = "pr view" ] || exit 1
echo '{"number":42,"state":"OPEN","isDraft":false,"url":"https://example.invalid/pr/42"}'
EOF
chmod +x "$DOCK_TMP/bin/gh"
export PATH="$DOCK_TMP/bin:$PATH"

# A fake claude with a dev server under it.
bash -c "python3 -m http.server $PORT --bind 127.0.0.1 >/dev/null 2>&1 & wait" &
FAKE=$!
for _ in $(seq 50); do (exec 3<>/dev/tcp/127.0.0.1/$PORT) 2>/dev/null && break; sleep 0.1; done
SERVER=$(pgrep -P "$FAKE" | head -1)

mkdir -p "$XDG_CONFIG_HOME/ghostty-dock"
printf '{"dock.budget.sessionWarn":25,"dock.budget.dayWarn":20,"dock.budget.sessionStop":40}\n' \
    >"$XDG_CONFIG_HOME/ghostty-dock/settings.json"

# Terminals start in the sandbox, not in this checkout (a git repo).
cd "$HOME" || exit 1
dock_launch "$DOCK_BIN"
WID=$(dock_wait_window 30) || { fail "the window opens"; cat "$DOCK_TMP/app.log"; finish; exit 1; }
ok "the window opens"
xdotool windowactivate --sync "$WID" 2>/dev/null || xdotool windowfocus "$WID"
for _ in $(seq 50); do [ -s "$SURF" ] && break; sleep 0.2; done
sleep 1
xdotool key ctrl+shift+t
for _ in $(seq 75); do [ "$(awk 'END { print NR }' "$SURF" 2>/dev/null)" = 2 ] && break; sleep 0.2; done
S0=$(surface_of 0)
S1=$(surface_of 1)
export S1
[ -n "$S0" ] && [ -n "$S1" ] && ok "two tabs" || { fail "two tabs ($S0 $S1)"; finish; exit 1; }

# Tab 1's shell waits for one raw byte: the Escape the cap will press.
sleep 1.5
xdotool type --delay 15 "stty raw -echo; head -c1 > $DOCK_TMP/esc; stty sane"
xdotool key Return
sleep 0.5

session "$S0" idle alpha "$REPO" "$FAKE"
session "$S1" running beta "$DOCK_TMP"

check_cost "the row shows context and cost, subagents included" 20 \
    '.rows[] | select(.name == "alpha") | .figures == "168k ctx · $3.02"'
check_cost "the meter's figures are exact (a message written twice counts once)" 5 \
    '(.sessions["sid-alpha"].dollars - 3.022266 | fabs) < 1e-9 and .sessions["sid-alpha"].context == 168466'
check_cost "a session over the warning at launch shows its cost" 5 \
    '.rows[] | select(.name == "beta") | .figures == "2.0M ctx · $30.00"'
check_cost "the line under the row: branch, ahead, dirty, PR, port" 20 \
    ".rows[] | select(.name == \"alpha\") | .line == \"feat ↑1 ●1 · #42 · :$PORT\""
check_cost "right-click knows the PR and the port" 5 \
    ".rows[] | select(.name == \"alpha\") | .pr == \"https://example.invalid/pr/42\" and .ports == [$PORT]"
check_cost "a folder that is not a repo has no line" 5 '.rows[] | select(.name == "beta") | .line == null'
# `ghostty-dock list` shows the PR too (DockAPI.describe's "pr").
LIST=$(timeout 20 "$DOCK_ROOT/bin/ghostty-dock" list --json 2>&1)
jq -e '.[] | select(.name == "alpha") | .pr == 42' <<<"$LIST" >/dev/null 2>&1 &&
    ok "list --json has the PR number" || fail "list --json has the PR number: $LIST"
check_cost "spend already over at launch is not told" 5 '.alerts == []'
sleep 1
dock_shot cost-rows

# The row menu: Open Pull Request #42, Open localhost:PORT.
# The first row (alpha) sits under the header; a Debug build's banner
# (blue, across the top) pushes it down.
eval "$(xdotool getwindowgeometry --shell "$WID")"
ROWY=$((Y + 185))
PIX=$(convert "$DOCK_SHOTS/cost-rows.png" -format '%[pixel:p{800,112}]' info: 2>/dev/null)
B=$(echo "$PIX" | sed -n 's/^srgb(\([0-9]*\),\([0-9]*\),\([0-9]*\))$/\3 \1/p')
[ -n "$B" ] && [ "${B% *}" -gt $((${B#* } + 30)) ] && ROWY=$((ROWY + 40))
xdotool mousemove $((X + 120)) "$ROWY" click 3
sleep 0.8
dock_shot cost-menu
xdotool key Escape
sleep 0.3

# Beta spends $21 more (now, so it counts today): past $50 (warn), past
# the $40 cap while running (stop: Escape), today past $20.
NOW=$(date -u +%Y-%m-%dT%H:%M:%S.000Z)
printf '{"type":"assistant","sessionId":"sid-beta","requestId":"req_b2","timestamp":"%s","message":{"id":"msg_b2","model":"claude-opus-4-7","usage":{"input_tokens":1000000,"output_tokens":640000,"speed":"standard"}}}\n' \
    "$NOW" >>"$PROJ/-tmp/sid-beta.jsonl"
check_cost "the new spend shows" 10 '.rows[] | select(.name == "beta") | .figures == "1.0M ctx · $51.00"'
check_cost "a session passing a multiple of the warning is told" 5 \
    '[.alerts[] | select(.kind == "warn")] == [{"kind":"warn","title":"beta","body":"Has cost $51.00, past your $50.00 mark.","surface":$ENV.S1}]'
check_cost "a running session past the cap is stopped, and told the next stop" 5 \
    '[.alerts[] | select(.kind == "stop") | .body] == ["Stopped at $51.00 (cap $40.00). Type to carry on; it stops again at $80.00."]'
check_cost "today passing its mark is told" 5 \
    '[.alerts[] | select(.kind == "day") | .body] == ["Today has cost $21.00, past your $20.00 mark."]'
for _ in $(seq 25); do [ -s "$DOCK_TMP/esc" ] && break; sleep 0.2; done
[ "$(od -An -tx1 "$DOCK_TMP/esc" 2>/dev/null | tr -d ' \n')" = 1b ] &&
    ok "the cap pressed Escape in the session's terminal" ||
    fail "the cap pressed Escape in the session's terminal (got '$(od -An -tx1 "$DOCK_TMP/esc" 2>/dev/null)')"
sleep 3
check_cost "each mark is told once" 1 '.alerts | length == 3'
N=$(grep -c " $REPO pr view" "$DOCK_TMP/gh-calls" 2>/dev/null)
[ "${N:-0}" = 1 ] && ok "gh is asked once per branch (cached), not every pass" || { fail "gh calls: ${N:-0}"; sed "s/^/      /" "$DOCK_TMP/gh-calls"; }
dock_shot cost-alerts

# Quit; the meter's cache is kept, private.
kill "$DOCK_PID" 2>/dev/null
wait "$DOCK_PID" 2>/dev/null
DOCK_PID=""
CACHE="$GHOSTTY_DOCK_STATE/cost-cache.json"
[ -s "$CACHE" ] && [ "$(stat -c %a "$CACHE")" = 600 ] && ok "the meter's cache is saved 0600" ||
    fail "the meter's cache is saved 0600 ($(stat -c %a "$CACHE" 2>/dev/null))"
grep -E "panic|Segmentation|CRITICAL" "$DOCK_TMP/app.log" >/dev/null &&
    { fail "no crash or critical warning in the log"; grep -E "panic|Segmentation|CRITICAL" "$DOCK_TMP/app.log" | head -5; } ||
    ok "no crash or critical warning in the log"

# Again with cost and the line turned off: context only; beta's $51 is
# over its marks at launch, so nothing is told.
rm -f "$SESS"/srf-*.json "$COST" "$SURF"
printf '{"dock.showCost":false,"dock.showWorkspace":false,"dock.budget.sessionWarn":25,"dock.budget.dayWarn":20,"dock.budget.sessionStop":40}\n' \
    >"$XDG_CONFIG_HOME/ghostty-dock/settings.json"
dock_launch "$DOCK_BIN"
WID=$(dock_wait_window 30) || { fail "the window opens again"; finish; exit 1; }
xdotool windowactivate --sync "$WID" 2>/dev/null || xdotool windowfocus "$WID"
for _ in $(seq 50); do [ -s "$SURF" ] && break; sleep 0.2; done
sleep 1
xdotool key ctrl+shift+t
for _ in $(seq 75); do [ "$(awk 'END { print NR }' "$SURF" 2>/dev/null)" = 2 ] && break; sleep 0.2; done
session "$(surface_of 0)" idle alpha "$REPO" "$FAKE"
session "$(surface_of 1)" running beta "$DOCK_TMP"
check_cost "with cost off, the row shows the context only" 20 \
    '.rows[] | select(.name == "alpha") | .figures == "168k ctx"'
check_cost "with the line off, there is none" 5 '[.rows[] | .line] == [null, null]'
check_cost "the figures carry on from the cache" 5 '(.sessions["sid-beta"].dollars - 51 | fabs) < 1e-9'
sleep 3
check_cost "over the marks at launch: nothing told" 1 '.alerts == []'
dock_shot cost-off

kill "$DOCK_PID" 2>/dev/null
wait "$DOCK_PID" 2>/dev/null
DOCK_PID=""
grep -E "panic|Segmentation|CRITICAL" "$DOCK_TMP/app.log" >/dev/null &&
    { fail "no crash or critical warning in the second log"; grep -E "panic|Segmentation|CRITICAL" "$DOCK_TMP/app.log" | head -5; } ||
    ok "no crash or critical warning in the second log"
finish
