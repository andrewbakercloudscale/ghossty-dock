#!/usr/bin/env bash
# The Overview (Ctrl+Shift+O) and the Daily Recap (Ctrl+Shift+Y), headless.
#
#   DOCK_BIN=vendor/wt/overview/zig-out/bin/ghostty bash tests/linux/overview-test.sh
#
# Three tabs get fake sessions (needs you, running, idle); a git repo with a
# Claude Code worktree and two fake transcripts gives the Recap a day. The
# app writes what the windows show to GHOSTTY_DOCK_DEBUG_OVERVIEW (with the
# window coordinates of their buttons) and the app.dock-* actions they
# activated; xdotool clicks the buttons for real. The Recap's PDF goes to
# GHOSTTY_DOCK_DEBUG_RECAP_PDF instead of a save dialog.
# Screenshots: build/screenshots/overview-*.png.

source "$(dirname "$0")/lib.sh"
dock_headless bash "$0" "$@"

for cmd in jq xdotool import git; do
    command -v "$cmd" >/dev/null || { echo "$cmd is required" >&2; exit 1; }
done
[ -x "$DOCK_BIN" ] || { echo "no app at $DOCK_BIN: run scripts/linux/dock-build.sh <tree>" >&2; exit 1; }

dock_sandbox
export GHOSTTY_DOCK_DEBUG_SURFACES="$DOCK_TMP/surfaces.tsv"
export GHOSTTY_DOCK_DEBUG_DUMP="$DOCK_TMP/dump.json"
export GHOSTTY_DOCK_DEBUG_OVERVIEW="$DOCK_TMP/overview.json"
export GHOSTTY_DOCK_DEBUG_RECAP_PDF="$DOCK_TMP/recap.pdf"
SURF="$GHOSTTY_DOCK_DEBUG_SURFACES"
DUMP="$GHOSTTY_DOCK_DEBUG_DUMP"
OV="$GHOSTTY_DOCK_DEBUG_OVERVIEW"

# Waits up to $1 seconds for the jq expression $3 on file $2.
function wait_json() {
    local secs=$1 file=$2 expr=$3 i
    for ((i = 0; i < secs * 5; i++)); do
        [ -s "$file" ] && jq -e "$expr" "$file" >/dev/null 2>&1 && return 0
        sleep 0.2
    done
    return 1
}

function check_ov() {
    local name=$1 secs=$2 expr=$3
    if wait_json "$secs" "$OV" "$expr"; then
        ok "$name"
    else
        fail "$name"
        echo "      wanted: $expr"
        jq -c '{overview: (.overview | if . then {open, needs_you, empty, summary, tiles: [.tiles[]? | {name, status, subtitle, reply, placeholder, answers: [.answers[].label], screen: (.screen | .[-60:])}]} else null end), recap: (.recap | if . then del(.projects) else null end), actions}' "$OV" 2>/dev/null | sed 's/^/      got: /'
    fi
}

function check_dump() {
    local name=$1 secs=$2 expr=$3
    if wait_json "$secs" "$DUMP" "$expr"; then ok "$name"; else
        fail "$name"
        jq -c '.windows[0] | {rows: [.rows[] | {name, status, selected, tab}]}' "$DUMP" 2>/dev/null | sed 's/^/      got: /'
    fi
}

function surface_of() {
    awk -F'\t' -v t="$1" '$1 == 0 && $2 == t { print $3; exit }' "$SURF"
}

# Clicks the point the jq expression $2 gives (an [x, y] in window $1).
function click_at() {
    local wid=$1 expr=$2 xy
    xy=$(jq -r "$expr | select(. != null) | \"\(.[0]) \(.[1])\"" "$OV" 2>/dev/null)
    [ -n "$xy" ] || { echo "      no point for $expr" >&2; return 1; }
    # shellcheck disable=SC2086
    xdotool mousemove --window "$wid" $xy click 1
}

# A repo with a Claude Code worktree and today's commits, and two transcripts.
git config --global user.email dock@example.com
git config --global user.name "Dock Test"
git config --global init.defaultBranch main
REPO="$DOCK_TMP/work/app"
mkdir -p "$REPO/src" "$REPO/sub"
git -C "$REPO" init -q
echo 'int main(void) { return 0; }' >"$REPO/src/main.c"
git -C "$REPO" add -A && git -C "$REPO" commit -qm "Start the app"
git -C "$REPO" worktree add -q -b fix-pdf "$REPO/.claude/worktrees/w1"
echo doc >"$REPO/.claude/worktrees/w1/doc.md"
git -C "$REPO/.claude/worktrees/w1" add -A && git -C "$REPO/.claude/worktrees/w1" commit -qm "Fix the PDF export"
NOW=$(date -u +%Y-%m-%dT%H:%M:%S.000Z)
P="$HOME/.claude/projects"
mkdir -p "$P/-app-sub" "$P/-app-w1"
jq -nc --arg cwd "$REPO/sub" --arg t "$NOW" --arg f "$REPO/src/main.c" '
  {type:"user",cwd:$cwd,promptId:"p1",timestamp:$t,message:{content:"Add the overview feature"}},
  {type:"assistant",cwd:$cwd,requestId:"r1",timestamp:$t,message:{id:"m1",model:"claude-opus-5-5",usage:{output_tokens:100000},
    content:[{type:"tool_use",name:"Edit",input:{file_path:$f}}]}},
  {type:"system",subtype:"turn_duration",durationMs:180000,timestamp:$t}' >"$P/-app-sub/sid-alpha.jsonl"
jq -nc --arg cwd "$REPO/.claude/worktrees/w1" --arg t "$NOW" --arg f "$REPO/.claude/worktrees/w1/doc.md" '
  {type:"user",cwd:$cwd,promptId:"q1",timestamp:$t,message:{content:"Fix the PDF export"}},
  {type:"assistant",cwd:$cwd,requestId:"r2",timestamp:$t,message:{id:"m2",model:"claude-haiku-4-5",usage:{output_tokens:200000},
    content:[{type:"tool_use",name:"Write",input:{file_path:$f}}]}}' >"$P/-app-w1/sid-gone.jsonl"

dock_launch "$DOCK_BIN"
WID=$(dock_wait_window 30) || { fail "the window opens"; cat "$DOCK_TMP/app.log"; finish; exit 1; }
ok "the window opens"
check_dump "the sidebar is up" 20 '.windows[0].rows | length == 1'
xdotool windowactivate --sync "$WID" 2>/dev/null || xdotool windowfocus "$WID"
sleep 1
xdotool key ctrl+shift+t
check_dump "a second tab" 15 '.windows[0].rows | length == 2'
xdotool key ctrl+shift+t
check_dump "a third tab" 15 '.windows[0].rows | length == 3'
for _ in $(seq 25); do [ "$(awk 'END { print NR }' "$SURF")" = 3 ] && break; sleep 0.2; done
S0=$(surface_of 0)
S1=$(surface_of 1)
S2=$(surface_of 2)
[ -n "$S0" ] && [ -n "$S1" ] && [ -n "$S2" ] && ok "three surfaces" || fail "three surfaces ($S0 $S1 $S2)"

# Something on the third tab's screen.
sleep 1
xdotool type --delay 20 'echo OVERVIEW-MARK-$((40+2))'
xdotool key Return
sleep 0.5

dock_fake_session "$S0" waiting zeta
dock_fake_session "$S1" running alpha "$REPO/sub"
dock_fake_session "$S2" idle mid
check_dump "the sessions show" 10 '[.windows[0].rows[].status] | sort == ["idle", "running", "waiting"]'

# Overview ---------------------------------------------------------------------
xdotool key ctrl+shift+o
check_ov "Ctrl+Shift+O opens the Overview" 15 '.overview.open == true and (.overview.tiles | length == 3)'
[ "$(awk 'END { print NR }' "$SURF")" = 3 ] && ok "Ctrl+Shift+O does not split the terminal" ||
    fail "Ctrl+Shift+O does not split the terminal ($(awk 'END { print NR }' "$SURF") surfaces)"
check_ov "needs you first, then running, then idle" 5 '[.overview.tiles[].name] == ["zeta", "alpha", "mid"]'
check_ov "the summary counts" 5 '.overview.summary == ["1 needs you", "1 running"]'
check_ov "a waiting tile asks Allow / Deny and shows the question" 5 \
    '.overview.tiles[0] | ([.answers[].label] == ["Allow", "Deny"]) and .reply == false and .prompt == "Allow Bash: npm test"'
check_ov "a running tile queues a message; its cost is read from the transcript" 10 \
    '.overview.tiles[1] | .reply == true and .placeholder == "Queue a message…" and (.subtitle | test("^Running · now · \\$2\\.00$"))'
check_ov "an idle tile has a Reply box" 5 '.overview.tiles[2] | .reply == true and .placeholder == "Reply…" and (.subtitle | startswith("Idle"))'
check_ov "a tile shows the last lines of its screen" 10 '.overview.tiles[2].screen | contains("OVERVIEW-MARK-42")'
sleep 0.5
dock_shot overview-tiles

OWID=$(xdotool search --name '^Overview$' 2>/dev/null | head -1)
[ -n "$OWID" ] && ok "the Overview is a window of its own" || fail "the Overview is a window of its own"

# Allow on the waiting tile: app.dock-answer "<surface>\tallow\t<since>".
SINCE0=$(jq -r .since "$GHOSTTY_DOCK_STATE/sessions/srf-$S0.json")
click_at "$OWID" '.overview.tiles[0].answers[0].at'
export WANT="dock-answer	$S0	allow	$SINCE0"
check_ov "Allow answers through app.dock-answer with its since" 5 '.actions | index($ENV.WANT) != null'

# A question: its choices, numbered.
jq '.ask = {kind: "question", options: ["Red", "Green", "Blue"]} | .prompt = "Which colour?"' \
    "$GHOSTTY_DOCK_STATE/sessions/srf-$S0.json" >"$DOCK_TMP/q.json" && mv "$DOCK_TMP/q.json" "$GHOSTTY_DOCK_STATE/sessions/srf-$S0.json"
check_ov "a question offers its choices" 6 '.overview.tiles[0] | [.answers[] | .label + "=" + .choice] == ["Red=1", "Green=2", "Blue=3"] and .prompt == "Which colour?"'
sleep 0.3
click_at "$OWID" '.overview.tiles[0].answers[1].at'
export WANT="dock-answer	$S0	2	$SINCE0"
check_ov "a choice answers with its number" 5 '.actions | index($ENV.WANT) != null'

# Reply: types into the idle tab's terminal and presses Return.
click_at "$OWID" '.overview.tiles[2].entry_at'
sleep 0.3
xdotool type --delay 15 "echo replied > $DOCK_TMP/replied"
xdotool key Return
for _ in $(seq 30); do [ -s "$DOCK_TMP/replied" ] && break; sleep 0.2; done
[ "$(cat "$DOCK_TMP/replied" 2>/dev/null)" = replied ] && ok "Reply types into its terminal and presses Return" ||
    fail "Reply types into its terminal and presses Return"
check_ov "the Reply box is emptied" 5 '.actions | map(startswith("reply\t")) | any'

# The filter.
click_at "$OWID" '.overview.needs_at'
check_ov "Needs you or finished hides the rest" 5 '.overview.needs_you == true and [.overview.tiles[].name] == ["zeta"]'
wait_json 5 "$XDG_CONFIG_HOME/ghostty-dock/settings.json" '.["dock.overview.needsYou"] == true' &&
    ok "the filter is saved in settings.json" || fail "the filter is saved in settings.json"
dock_fake_session "$S2" done mid
check_ov "a finished one shows with it" 6 '[.overview.tiles[].name] == ["zeta", "mid"]'
click_at "$OWID" '.overview.all_at'
check_ov "All sessions shows them all again" 5 '.overview.needs_you == false and (.overview.tiles | length == 3)'

# Click a name: goes to its tab (app.dock-focus, or directly without its owner).
click_at "$OWID" '.overview.tiles[] | select(.name == "alpha") | .go_at'
export WANT="dock-focus	$S1"
check_ov "clicking a name asks app.dock-focus" 5 '.actions | index($ENV.WANT) != null'
check_dump "and its tab is selected" 5 '[.windows[0].rows[] | select(.selected) | .tab] == [1]'

# Escape closes it. Going to the tab raised the main window; with no window
# manager under Xvfb the Overview has to be raised by hand.
xdotool windowraise "$OWID" 2>/dev/null
xdotool windowactivate --sync "$OWID" 2>/dev/null || xdotool windowfocus "$OWID"
xdotool mousemove --window "$OWID" 5 5 click 1
sleep 0.3
xdotool key Escape
check_ov "Escape closes the Overview" 5 '.overview.open == false'

# Daily Recap ----------------------------------------------------------------------
xdotool windowactivate --sync "$WID" 2>/dev/null || xdotool windowfocus "$WID"
sleep 0.5
xdotool key ctrl+shift+y
check_ov "Ctrl+Shift+Y opens today's Recap" 20 '.recap.open == true and .recap.loading == false and .recap.shown == "day" and (.recap.title | startswith("Today, "))'
check_ov "totals: spend, worked, prompts, sessions, files, commits" 5 \
    '.recap.totals | (.spend * 100 | round) == 300 and .worked_ms == 180000 and .prompts == 2 and .sessions == 2 and .files == 2 and .commits == 2'
check_ov "one card for the repo, its subfolder and its worktree" 5 \
    '.recap.projects | length == 1 and .[0].name == "app" and (.[0].files == [".claude/worktrees/w1/doc.md", "src/main.c"])'
check_ov "sessions by first prompt, most spent first" 5 \
    '[.recap.projects[0].sessions[].prompt] == ["Add the overview feature", "Fix the PDF export"]'
check_ov "commits that day on any branch" 5 '.recap.projects[0].commits | sort == ["Fix the PDF export", "Start the app"]'
sleep 0.5
dock_shot overview-recap

RWID=$(xdotool search --name '^Daily Recap$' 2>/dev/null | head -1)
[ -n "$RWID" ] && ok "the Recap is a window of its own" || fail "the Recap is a window of its own"
# Going to a tab raises the main window; with no window manager under Xvfb the
# Recap has to be raised again before clicking it.
function click_recap() { xdotool windowraise "$RWID" 2>/dev/null; sleep 0.2; click_at "$RWID" "$1"; }
click_recap '.recap.projects[0].sessions[] | select(.id == "sid-gone") | .at'
check_ov "a closed session reopens through app.dock-resume" 5 '.actions | index("dock-resume\tsid-gone") != null'
click_recap '.recap.projects[0].sessions[] | select(.id == "sid-alpha") | .at'
export WANT="dock-focus	$S1"
check_ov "an open session goes to its tab" 5 '[.actions[] | select(. == $ENV.WANT)] | length >= 2'

click_recap '.recap.pdf_at'
for _ in $(seq 25); do [ -s "$DOCK_TMP/recap.pdf" ] && break; sleep 0.2; done
[ "$(head -c 4 "$DOCK_TMP/recap.pdf" 2>/dev/null)" = "%PDF" ] && ok "PDF saves the day" || fail "PDF saves the day"
check_ov "on A4 pages" 5 '.recap.pdf_pages >= 1'
if command -v pdfinfo >/dev/null; then
    pdfinfo "$DOCK_TMP/recap.pdf" 2>/dev/null | grep -q 'Page size: *595.* x 842' && ok "the PDF is A4" || fail "the PDF is A4"
fi
mkdir -p "$DOCK_SHOTS" && cp "$DOCK_TMP/recap.pdf" "$DOCK_SHOTS/overview-recap.pdf" 2>/dev/null
command -v pdftoppm >/dev/null && pdftoppm -png -r 60 -f 1 -l 1 "$DOCK_TMP/recap.pdf" "$DOCK_SHOTS/overview-recap-pdf" 2>/dev/null

click_recap '.recap.prev_at'
check_ov "‹ goes to the day before" 10 '.recap.today == false and (.recap.title | startswith("Yesterday, ")) and .recap.loading == false and .recap.shown == "empty"'
sleep 0.3
dock_shot overview-recap-yesterday
click_recap '.recap.next_at'
check_ov "› comes back to today" 10 '.recap.today == true and .recap.shown == "day"'

xdotool windowraise "$RWID" 2>/dev/null
xdotool windowactivate --sync "$RWID" 2>/dev/null || xdotool windowfocus "$RWID"
xdotool mousemove --window "$RWID" 5 5 click 1
sleep 0.3
xdotool key Escape
check_ov "Escape closes the Recap" 5 '.recap.open == false'

# The header buttons are there. (app.dock-resume sid-gone above opened a
# tab of its own once restore is merged: the three sessions are still there.)
check_dump "the sidebar still works" 5 '[.windows[0].rows[].name] | (index("alpha") != null and index("mid") != null and index("zeta") != null)'

kill "$DOCK_PID" 2>/dev/null
wait "$DOCK_PID" 2>/dev/null
grep -E "panic|Segmentation|CRITICAL" "$DOCK_TMP/app.log" >/dev/null &&
    { fail "no crash or critical warning in the log"; grep -E "panic|Segmentation|CRITICAL" "$DOCK_TMP/app.log" | head -5; } ||
    ok "no crash or critical warning in the log"
finish
