#!/usr/bin/env bash
# The Agents window, headless (class/dock_agents*.zig, README "Agents").
#
#   DOCK_BIN=<tree>/zig-out/bin/ghostty bash tests/linux/agents-test.sh
#
# Fakes a Claude Code home in the sandbox: a session transcript with two
# subagents (one at work, one finished), a background `claude -p` run, an
# agent of yours in ~/.claude/agents and a project with .git. Then it ties
# the first terminal to that session, opens the window with Ctrl+Shift+A and
# checks what it shows through GHOSTTY_DOCK_DEBUG_AGENTS (JSON):
#   Activity: tiles, Agents used today, Background runs, the session's agents
#   Set Up:   your agent, the built-ins, run counts
#   Find:     the shipped catalogue, search, tick (Space), Install (Return)
#             into the project's .claude/agents, the ledger 0600
# Screenshots: build/screenshots/agents-*.png.

source "$(dirname "$0")/lib.sh"
dock_headless bash "$0" "$@"

for cmd in jq xdotool import; do
    command -v "$cmd" >/dev/null || { echo "$cmd is required" >&2; exit 1; }
done
[ -x "$DOCK_BIN" ] || { echo "no app at $DOCK_BIN: run scripts/linux/dock-build.sh <tree>" >&2; exit 1; }

dock_sandbox
export GHOSTTY_DOCK_DEBUG_SURFACES="$DOCK_TMP/surfaces.tsv"
export GHOSTTY_DOCK_DEBUG_DUMP="$DOCK_TMP/dump.json"
export GHOSTTY_DOCK_DEBUG_AGENTS="$DOCK_TMP/agents.json"
SURF="$GHOSTTY_DOCK_DEBUG_SURFACES"
AG="$GHOSTTY_DOCK_DEBUG_AGENTS"

# Waits up to $1 seconds for the jq expression $2 on the agents dump.
function wait_agents() {
    local secs=$1 expr=$2 i
    for ((i = 0; i < secs * 5; i++)); do
        [ -s "$AG" ] && jq -e "$expr" "$AG" >/dev/null 2>&1 && return 0
        sleep 0.2
    done
    return 1
}

function check() {
    local name=$1 secs=$2 expr=$3
    if wait_agents "$secs" "$expr"; then
        ok "$name"
    else
        fail "$name"
        echo "      wanted: $expr"
        jq -c "${4:-.}" "$AG" 2>/dev/null | cut -c1-1500 | sed 's/^/      got: /'
    fi
}

# --- A fake Claude Code home --------------------------------------------------
NOW=$(date -u +%Y-%m-%dT%H:%M:%S.000Z)
AGO=$(date -u -d '-3 minutes' +%Y-%m-%dT%H:%M:%S.000Z)
PROJ="$DOCK_TMP/proj"
mkdir -p "$PROJ/.git" "$PROJ/src"
CP="$HOME/.claude/projects/-proj"
mkdir -p "$CP/sid-proj/subagents" "$HOME/.claude/agents"
cat >"$HOME/.claude/agents/mine.md" <<'EOF'
---
name: mine
description: My own reviewer
model: sonnet
color: green
---
You review.
EOF
# The session: one reply (haiku 4.5, $1 of output).
printf '%s\n' "{\"type\":\"assistant\",\"requestId\":\"r0\",\"timestamp\":\"$NOW\",\"message\":{\"id\":\"m0\",\"model\":\"claude-haiku-4-5\",\"usage\":{\"output_tokens\":200000,\"input_tokens\":1000}}}" >"$CP/sid-proj.jsonl"
# A subagent at work.
printf '%s\n' '{"agentType":"Explore","description":"Find the payments API","requestShape":"background"}' >"$CP/sid-proj/subagents/agent-a1.meta.json"
{
    printf '%s\n' "{\"type\":\"assistant\",\"requestId\":\"r1\",\"timestamp\":\"$AGO\",\"message\":{\"id\":\"m1\",\"model\":\"claude-haiku-4-5\",\"usage\":{\"input_tokens\":5000,\"output_tokens\":400000},\"content\":[{\"type\":\"tool_use\",\"name\":\"Grep\",\"input\":{\"pattern\":\"payments\"}}]}}"
    printf '%s\n' "{\"type\":\"assistant\",\"requestId\":\"r2\",\"timestamp\":\"$NOW\",\"message\":{\"id\":\"m2\",\"model\":\"claude-haiku-4-5\",\"usage\":{\"input_tokens\":100,\"output_tokens\":100},\"content\":[{\"type\":\"tool_use\",\"name\":\"Bash\",\"input\":{\"command\":\"npm test\"}}]}}"
} >"$CP/sid-proj/subagents/agent-a1.jsonl"
# A finished one (yours).
printf '%s\n' '{"agentType":"mine","description":"Review the diff","finished":true}' >"$CP/sid-proj/subagents/agent-a2.meta.json"
printf '%s\n' "{\"type\":\"assistant\",\"requestId\":\"r3\",\"timestamp\":\"$AGO\",\"message\":{\"id\":\"m3\",\"model\":\"claude-sonnet-4-6\",\"usage\":{\"input_tokens\":1000,\"output_tokens\":1000},\"content\":[{\"type\":\"text\",\"text\":\"Looks good.\\nMore.\"}]}}" >"$CP/sid-proj/subagents/agent-a2.jsonl"
# A background run (claude -p from a git hook) in another project.
mkdir -p "$HOME/.claude/projects/-webapp"
{
    printf '%s\n' '{"type":"user","entrypoint":"sdk-cli","cwd":"/home/x/webapp","message":{"content":"<command-name>/lint-staged</command-name>"}}'
    printf '%s\n' "{\"type\":\"assistant\",\"requestId\":\"q\",\"timestamp\":\"$NOW\",\"message\":{\"id\":\"n\",\"model\":\"claude-haiku-4-5\",\"usage\":{\"output_tokens\":100000}}}"
} >"$HOME/.claude/projects/-webapp/bg-1.jsonl"

# --- The app ----------------------------------------------------------------------
dock_launch "$DOCK_BIN" --working-directory="$PROJ/src"
WID=$(dock_wait_window 30) || { fail "the window opens"; cat "$DOCK_TMP/app.log"; finish; exit 1; }
ok "the window opens"
for _ in $(seq 50); do [ -s "$SURF" ] && break; sleep 0.2; done
S0=$(awk -F'\t' '$1 == 0 && $2 == 0 { print $3; exit }' "$SURF")
[ -n "$S0" ] && ok "the first terminal's surface id ($S0)" || fail "the first terminal's surface id"
dock_fake_session "$S0" running proj "$PROJ/src"
sleep 1.5

xdotool windowactivate --sync "$WID" 2>/dev/null || xdotool windowfocus "$WID"
sleep 0.5
xdotool key ctrl+shift+a
if ! wait_agents 10 '.open == true'; then
    fail "Ctrl+Shift+A opens the Agents window"
    # The shortcut lost to the terminal: open it the app's way instead.
    gdbus call --session --dest consulting.cloudscale.ghosttydock-debug --object-path /consulting/cloudscale/ghosttydock_debug \
        --method org.gtk.Actions.Activate dock-agents "[<'activity'>]" '{}' >/dev/null 2>&1 ||
        gdbus call --session --dest consulting.cloudscale.ghosttydock --object-path /consulting/cloudscale/ghosttydock \
            --method org.gtk.Actions.Activate dock-agents "[<'activity'>]" '{}' >/dev/null 2>&1
else
    ok "Ctrl+Shift+A opens the Agents window"
fi
AWID=$(for _ in $(seq 40); do w=$(xdotool search --onlyvisible --name '^Agents$' 2>/dev/null | head -1); [ -n "$w" ] && { echo "$w"; break; }; sleep 0.25; done)
[ -n "$AWID" ] && ok "the Agents window is on screen" || fail "the Agents window is on screen"

# --- Activity ----------------------------------------------------------------------
check "the header counts 1 agent at work" 10 '.running == 1' '{running}'
check "Activity: the session and both its agents (Today)" 15 \
    '.activity.sections | length == 1 and .[0].name == "proj" and (.[0].agents | length == 2)' '.activity.sections'
check "Activity: the live one first, with its latest tool call" 5 \
    '.activity.sections[0].agents[0] | .live and .type == "Explore" and .title == "Find the payments API" and .line == "Bash: npm test"' '.activity.sections[0].agents'
check "Activity: the finished one says what it last said" 5 \
    '.activity.sections[0].agents[1] | (.live | not) and .finished and .line == "Looks good."' '.activity.sections[0].agents'
check "Activity: tiles (1 running, needs you 0)" 5 \
    '.activity.tiles | .agents == "1" and .needs == "0" and .needs_detail == "Nothing waiting"' '.activity.tiles'
check "Activity: Agents used today" 5 '.activity.today == [{"name":"proj","count":2,"dollars":"$2.02"}]' '.activity.today'
check "Activity: background run by project" 5 \
    '.activity.background | length == 1 and .[0].project == "webapp" and .[0].runs[0].what == "/lint-staged" and .[0].runs[0].dollars == "$0.50"' '.activity.background'
check "Activity: the Spend line" 5 '.activity.spend | startswith("Spend: ") and contains("today")' '.activity.spend'
sleep 0.5
dock_shot agents-activity

xdotool windowactivate --sync "$AWID" 2>/dev/null || xdotool windowfocus "$AWID"

# --- Set Up ------------------------------------------------------------------------
xdotool key ctrl+2
check "Set Up: the page shows" 10 '.page == "setup" and .setup.loaded' '{page, setup}'
check "Set Up: yours, then the built-ins" 5 \
    '[.setup.defs[] | {name, source}] == [{"name":"mine","source":"user"},{"name":"general-purpose","source":"builtin"},{"name":"Explore","source":"builtin"},{"name":"Plan","source":"builtin"}]' '.setup.defs'
check "Set Up: run counts from the Activity page" 5 \
    '(.setup.defs[] | select(.name == "Explore") | .runs) == 1 and (.setup.defs[] | select(.name == "mine") | .runs) == 1' '.setup.defs'
check "Set Up: yours is chosen and editable" 5 '.setup.selected == "mine" and .setup.dirty == false and (.setup.defs[0].editable)' '.setup'
sleep 0.5
dock_shot agents-setup

# --- Find Agents --------------------------------------------------------------------
xdotool key ctrl+3
check "Find: the shipped catalogue loads" 20 '.page == "find" and .find.loaded and .find.count > 500' '{page, find: (.find | del(.first))}'
check "Find: installs go to the selected session's project" 5 ".find.target == \"$PROJ\"" '.find.target'
xdotool type --delay 30 "code reviewer"
check "Find: search puts a reviewer first" 10 \
    '.find.query == "code reviewer" and .find.results > 0 and (.find.first[0] | contains("reviewer"))' '.find'
SLUG=$(jq -r '.find.first[0]' "$AG")
xdotool key Down
sleep 0.3
xdotool key space
check "Find: Space ticks it" 5 ".find.picked == [\"$SLUG\"]" '.find.picked'
xdotool key Return
check "Find: Return installs it" 10 ".find.installed == [\"$SLUG\"] and .find.picked == [] and (.find.note | startswith(\"Installed $SLUG for proj.\"))" '{installed: .find.installed, note: .find.note, err: .find.message_error}'
F="$PROJ/.claude/agents/$SLUG.md"
if [ -f "$F" ] && head -2 "$F" | grep -qx "name: $SLUG"; then ok "the file is in the project, named by its slug"; else fail "the file is in the project, named by its slug ($F)"; fi
if grep -q '^model: claude-' "$F" 2>/dev/null; then fail "a dated model id is swapped for its family"; else ok "a dated model id is swapped for its family"; fi
L="$GHOSTTY_DOCK_STATE/added-agents.json"
if [ "$(stat -c %a "$L" 2>/dev/null)" = 600 ] && jq -e --arg f "$F" '.[$f] | type == "string"' "$L" >/dev/null; then
    ok "the ledger records it, 0600"
else
    fail "the ledger records it, 0600 ($(stat -c %a "$L" 2>/dev/null))"
fi
check "Find: the focused one now says Installed" 5 '.find.focused_state == "added"' '.find.focused_state'
sleep 0.5
dock_shot agents-find

# Set Up lists the project's agent now.
xdotool key ctrl+2
check "Set Up: the project's new agent is listed" 10 \
    "[.setup.defs[] | select(.source == \"project:proj\") | .name] == [\"$SLUG\"]" '.setup.defs'

# --- Closing ------------------------------------------------------------------------
xdotool key Escape
check "Escape closes (hides) the window" 10 '.open == false' '{open}'

# The header's count, green, in the main window.
sleep 1
dock_shot agents-header

kill "$DOCK_PID" 2>/dev/null
wait "$DOCK_PID" 2>/dev/null
if grep -E 'panic|Segmentation|CRITICAL' "$DOCK_TMP/app.log" | grep -v 'Gtk-CRITICAL.*gtk_widget_get_scale_factor' | head -5 | grep -q .; then
    fail "no panics or GTK criticals in the log"
    grep -E 'panic|Segmentation|CRITICAL' "$DOCK_TMP/app.log" | head -10 | sed 's/^/      /'
else
    ok "no panics or GTK criticals in the log"
fi
finish
