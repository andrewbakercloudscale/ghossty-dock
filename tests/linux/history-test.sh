#!/usr/bin/env bash
# History and Find, headless (class/dock_history.zig, dock_history_find.zig).
#
#   DOCK_BIN=<tree>/zig-out/bin/ghostty bash tests/linux/history-test.sh
#
# Starts the app under Xvfb with Claude Code transcripts in the temp HOME
# (the first run fills History from them), closes a tab with a fake
# session in it, opens the History bar, searches names and what was said,
# folds it with a click elsewhere, reopens from it, and drives Find
# (Ctrl+Shift+P, ↑↓, Return, Esc). It reads GHOSTTY_DOCK_DEBUG_HISTORY (the
# entries, the bar's rows, Find's hits and what was asked of other
# packages, such as "resume <sid>" for app.dock-resume).
# Screenshots: build/screenshots/history-*.png.

source "$(dirname "$0")/lib.sh"
dock_headless bash "$0" "$@"

for cmd in jq xdotool import; do
    command -v "$cmd" >/dev/null || { echo "$cmd is required" >&2; exit 1; }
done
[ -x "$DOCK_BIN" ] || { echo "no app at $DOCK_BIN" >&2; exit 1; }

dock_sandbox
export GHOSTTY_DOCK_DEBUG_SURFACES="$DOCK_TMP/surfaces.tsv"
export GHOSTTY_DOCK_DEBUG_DUMP="$DOCK_TMP/dump.json"
export GHOSTTY_DOCK_DEBUG_HISTORY="$DOCK_TMP/history.json"
SURF="$GHOSTTY_DOCK_DEBUG_SURFACES"
DUMP="$GHOSTTY_DOCK_DEBUG_DUMP"
HIST="$GHOSTTY_DOCK_DEBUG_HISTORY"

# Waits up to $1 s for the jq expression $3 on file $2.
function wait_json() {
    local secs=$1 file=$2 expr=$3 i
    for ((i = 0; i < secs * 5; i++)); do
        [ -s "$file" ] && jq -e "$expr" "$file" >/dev/null 2>&1 && return 0
        sleep 0.2
    done
    return 1
}

function check_hist() {
    local name=$1 secs=$2 expr=$3
    if wait_json "$secs" "$HIST" "$expr"; then
        ok "$name"
    else
        fail "$name"
        echo "      wanted: $expr"
        jq -c '{open, entries: [.entries[] | {sessionId, name}], panels: [.panels[] | {query, count, openNow, rows}], find, actions}' "$HIST" 2>/dev/null | cut -c1-1500 | sed 's/^/      got: /'
    fi
}

function surface_of() {
    awk -F'\t' -v t="$1" '$1 == 0 && $2 == t { print $3; exit }' "$SURF"
}

# Transcripts: two interactive sessions and a `claude -p` run.
PROJ="$HOME/.claude/projects"
mkdir -p "$PROJ/-srv-api" "$PROJ/-srv-site" "$PROJ/-tmp-alpha"
cat >"$PROJ/-srv-api/sid-oldapi.jsonl" <<'EOF'
{"cwd":"/srv/api","sessionId":"sid-oldapi","entrypoint":"cli","type":"user","message":{"role":"user","content":"Now the Stripe webhook handler returns 500 when the signature header is missing; make it 400."},"uuid":"u1"}
{"cwd":"/srv/api","sessionId":"sid-oldapi","entrypoint":"cli","type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Done: it returns 400 now."}]},"uuid":"a1"}
EOF
cat >"$PROJ/-srv-site/sid-site.jsonl" <<'EOF'
{"cwd":"/srv/site","sessionId":"sid-site","entrypoint":"cli","type":"user","message":{"role":"user","content":"Deploy the site to staging."},"uuid":"u1"}
{"type":"custom-title","customTitle":"Site header","sessionId":"sid-site"}
EOF
cat >"$PROJ/-srv-site/sid-print.jsonl" <<'EOF'
{"cwd":"/srv/site","sessionId":"sid-print","entrypoint":"sdk-cli","type":"user","message":{"role":"user","content":"Summarise the webhook log."},"uuid":"u1"}
EOF
# alpha stays open: what was said in it shows under "Open now".
cat >"$PROJ/-tmp-alpha/sid-alpha.jsonl" <<'EOF'
{"cwd":"/tmp/alpha","sessionId":"sid-alpha","entrypoint":"cli","type":"user","message":{"role":"user","content":"Add a webhook retry to the alpha worker."},"uuid":"u1"}
EOF
touch -d '10 days ago' "$PROJ/-srv-api/sid-oldapi.jsonl"
touch -d '2 days ago' "$PROJ/-srv-site/sid-site.jsonl"
touch -d '200 days ago' "$PROJ/-tmp-alpha/sid-alpha.jsonl"

dock_launch "$DOCK_BIN"
WID=$(dock_wait_window 30) || { fail "the window opens"; cat "$DOCK_TMP/app.log"; finish; exit 1; }
ok "the window opens"

check_hist "the first run fills History from the transcripts (cli sessions, 3 months)" 15 \
    '[.entries[].sessionId] == ["sid-site", "sid-oldapi"]'
check_hist "a renamed session has its /rename name, else its folder's" 2 \
    '[.entries[].name] == ["Site header", "api"] and .entries[1].folder == "/srv/api"'
wait_json 5 "$XDG_CONFIG_HOME/ghostty-dock/settings.json" '."dock.history.backfilled" == true' &&
    ok "the backfill runs once (dock.history.backfilled)" || fail "the backfill runs once (dock.history.backfilled)"

# Two more tabs, with sessions.
xdotool windowactivate --sync "$WID" 2>/dev/null || xdotool windowfocus "$WID"
xdotool key ctrl+shift+t
wait_json 15 "$DUMP" '.windows[0].rows | length == 2' || fail "a second tab opens"
xdotool key ctrl+shift+t
wait_json 15 "$DUMP" '.windows[0].rows | length == 3' || fail "a third tab opens"
for _ in $(seq 50); do [ "$(awk 'END { print NR }' "$SURF" 2>/dev/null)" = 3 ] && break; sleep 0.2; done
S1=$(surface_of 1)
S2=$(surface_of 2)
[ -n "$S1" ] && [ -n "$S2" ] && ok "three tabs" || fail "three tabs ($S1 $S2)"
dock_fake_session "$S1" running alpha /tmp/alpha
dock_fake_session "$S2" done beta /tmp/beta
wait_json 10 "$DUMP" '[.windows[0].rows[].name] | index("beta") != null' || fail "beta's row shows"

# Close beta's tab (the selected one): it goes into History 3 s later.
xdotool key ctrl+shift+w
check_hist "a closed tab's session goes into History, newest first" 10 \
    '.entries[0].sessionId == "sid-beta" and .entries[0].name == "beta" and .entries[0].folder == "/tmp/beta"'
STATE_FILE="$GHOSTTY_DOCK_STATE/history.json"
[ "$(stat -c %a "$STATE_FILE" 2>/dev/null)" = 600 ] && jq -e '.[0].sessionId == "sid-beta"' "$STATE_FILE" >/dev/null &&
    ok "history.json is saved, 0600" || fail "history.json is saved, 0600 ($(stat -c %a "$STATE_FILE" 2>/dev/null))"

# The bar at the foot of the sidebar: click it open.
eval "$(xdotool getwindowgeometry --shell "$WID")"
WX=$X WY=$Y WW=$WIDTH WH=$HEIGHT
check_hist "the bar counts the closed sessions" 5 '.panels[0].count == 3 and .open == false'
xdotool mousemove $((WX + 60)) $((WY + WH - 14)) click 1
check_hist "clicking the bar opens it" 5 '.open == true'
check_hist "the list is by day, newest first" 5 \
    '[.panels[0].rows[] | .heading // .sessionId] | .[0] == "Today" and .[1] == "sid-beta" and index("Last 7 days") != null and index("sid-oldapi") > index("sid-site")'
sleep 0.5
dock_shot history-open

# Search by name or folder.
xdotool type --delay 30 "site"
check_hist "a search matches names and folders" 5 \
    '.panels[0].query == "site" and ([.panels[0].rows[] | select(.sessionId) | .sessionId] == ["sid-site"])'
xdotool key Escape
check_hist "Esc clears the search" 5 '.panels[0].query == "" and .panels[0].count == 3 and .open == true'

# What was said: three letters on, with the line; open sessions under "Open now".
xdotool type --delay 30 "webhook"
check_hist "what was said is searched (with the line it was said in)" 10 \
    '.panels[0].searching == false and ([.panels[0].rows[] | select(.sessionId == "sid-oldapi") | .snippet] | .[0] | test("Stripe webhook handler"))'
check_hist "open sessions it was said in show under Open now" 5 \
    '.panels[0].openNow == 1 and .panels[0].rows[0].heading == "Open now" and .panels[0].rows[1].sessionId == "sid-alpha" and .panels[0].rows[1].isOpen'
check_hist "a claude -p run is not listed" 2 '[.panels[0].rows[] | select(.sessionId == "sid-print")] | length == 0'
sleep 0.3
dock_shot history-said
# Open now's alpha is the list's first row (the list, 280 px, ends at the
# window's foot): a click goes to its tab.
xdotool key ctrl+Page_Up
wait_json 5 "$DUMP" '[.windows[0].rows[] | select(.selected) | .name] != ["alpha"]'
xdotool mousemove $((WX + 80)) $((WY + WH - 280 + 50)) click 1
check_hist "clicking an Open now session goes to its tab" 5 '.actions | index("focus sid-alpha") != null'
wait_json 5 "$DUMP" '[.windows[0].rows[] | select(.selected) | .name] == ["alpha"]' &&
    ok "alpha's tab is selected" || fail "alpha's tab is selected"
# Back into the search field (above the list).
xdotool mousemove $((WX + 120)) $((WY + WH - 305)) click 1
sleep 0.3
xdotool key ctrl+a BackSpace

# Fewer than three letters: names and folders only. (No Esc here: on an
# empty search it folds the list.)
check_hist "the search is empty, the list still open" 5 '.panels[0].query == "" and .open == true'
xdotool type --delay 30 "wh"

check_hist "two letters do not search what was said" 5 '.panels[0].query == "wh" and .panels[0].openNow == 0'
xdotool key Escape
check_hist "Esc clears it" 5 '.panels[0].query == "" and .open == true'
xdotool key Escape
check_hist "Esc on an empty search folds it" 5 '.open == false'
sleep 0.6 # the fold's animation

# A click anywhere else folds it away.
xdotool mousemove $((WX + 60)) $((WY + WH - 14)) click 1
check_hist "it opens again" 5 '.open == true'
sleep 0.6
xdotool mousemove $((WX + WW - 200)) $((WY + 300)) click 1
check_hist "a click elsewhere folds it" 5 '.open == false'
sleep 0.6

# Reopen from the list: beta, the first row under Today.
xdotool mousemove $((WX + 60)) $((WY + WH - 14)) click 1
check_hist "and opens again" 5 '.open == true'
sleep 0.6
xdotool type --delay 30 "beta"
check_hist "only beta is listed" 5 '[.panels[0].rows[] | .heading // .sessionId] == ["Today", "sid-beta"]'
sleep 0.4
# The list (280 px) ends at the window's foot: Today's heading, then beta.
xdotool mousemove $((WX + 80)) $((WY + WH - 280 + 40)) click 1
check_hist "clicking a closed session asks app.dock-resume to reopen it" 5 \
    '.actions | index("resume sid-beta") != null'
# The bar is above the list now.
xdotool mousemove $((WX + 60)) $((WY + WH - 280 - 34 - 14)) click 1
check_hist "clicking the bar again folds it" 5 '.open == false'
sleep 0.6

# Find: the magnifier in the header (left of the ⚙ and the +), then Ctrl+Shift+P.
# Ghostty's tab bar is hidden while the sidebar shows (Settings), so the
# header sits under the title bar, 74 px down; a Debug build's banner
# (blue, across the top) pushes it 42 px further (as in cost-test.sh).
dock_shot history-header
FY=$((WY + 74))
PIX=$(convert "$DOCK_SHOTS/history-header.png" -format '%[pixel:p{800,112}]' info: 2>/dev/null)
B=$(echo "$PIX" | sed -n 's/^srgb(\([0-9]*\),\([0-9]*\),\([0-9]*\))$/\3 \1/p')
[ -n "$B" ] && [ "${B% *}" -gt $((${B#* } + 30)) ] && FY=$((FY + 42))
xdotool mousemove $((WX + 232)) "$FY" click 1
check_hist "the magnifier opens Find" 5 '.find.open == true'
xdotool key Escape
check_hist "Esc closes it" 5 '.find.open == false'
sleep 0.5
xdotool mousemove $((WX + WW - 200)) $((WY + 300)) click 1
xdotool key ctrl+Page_Up
wait_json 5 "$DUMP" '[.windows[0].rows[] | select(.selected) | .name] != ["alpha"]' || fail "another tab is selected"
xdotool key ctrl+shift+p
check_hist "Ctrl+Shift+P opens Find with every tab, then the closed sessions" 5 \
    '.find.open == true and ([.find.hits[].kind] | index("closed") != null) and .find.hits[0].kind == "row"'
xdotool type --delay 40 "alp"
check_hist "Find matches what was typed, best first" 5 '.find.query == "alp" and .find.hits[0].name == "alpha" and .find.index == 0'
sleep 0.3
dock_shot history-find
xdotool key ctrl+a BackSpace
check_hist "an empty query lists all" 5 '.find.query == "" and (.find.hits | length) >= 5'
xdotool key Down Down
check_hist "↓ moves the choice" 3 '.find.index == 2'
xdotool key Up
check_hist "↑ moves it back" 3 '.find.index == 1'
xdotool type --delay 40 "alpha"
xdotool key Return
check_hist "Return goes to the tab and closes Find" 5 '.find.open == false and ([.actions[] | select(. == "focus sid-alpha")] | length == 2)'
wait_json 5 "$DUMP" '[.windows[0].rows[] | select(.selected) | .name] == ["alpha"]' &&
    ok "alpha's tab is selected" || fail "alpha's tab is selected ($(jq -c '[.windows[0].rows[] | select(.selected) | .name]' "$DUMP"))"
xdotool key ctrl+shift+p
xdotool type --delay 40 "Site head"
check_hist "closed sessions are in Find" 5 '.find.hits[0] == {"kind": "closed", "name": "Site header"}'
xdotool key Return
check_hist "Return on a closed one reopens it (app.dock-resume)" 5 '.find.open == false and (.actions | index("resume sid-site") != null)'
# With restore merged, app.dock-resume opens a tab: let its terminal take
# the focus before Find opens again (else Esc goes to that terminal).
sleep 2
xdotool key ctrl+shift+p
check_hist "Find opens again" 5 '.find.open == true'
xdotool key Escape
check_hist "Esc closes Find" 5 '.find.open == false'
# Ctrl+P is the terminal's (previous-history in the shell, up in vim and
# Claude Code): it must not open Find.
sleep 0.5
xdotool key ctrl+p
sleep 1
check_hist "Ctrl+P is left to the terminal" 2 '.find.open == false'

kill "$DOCK_PID" 2>/dev/null
wait "$DOCK_PID" 2>/dev/null
grep -E "panic|Segmentation|CRITICAL" "$DOCK_TMP/app.log" >/dev/null &&
    { fail "no crash or critical warning in the log"; grep -E "panic|Segmentation|CRITICAL" "$DOCK_TMP/app.log" | head -5; } ||
    ok "no crash or critical warning in the log"
grep -E "Gtk-WARNING|GLib-.*WARNING|gtk_dock_history" "$DOCK_TMP/app.log" | head -60 | sed 's/^/      log: /'
finish
