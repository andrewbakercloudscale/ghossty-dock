#!/usr/bin/env bash
# The Usage pane (Ctrl+Shift+I), headless: This Session, Long Term and
# Scripts for a fake Claude session.
#
#   DOCK_BIN=vendor/wt/usage/zig-out/bin/ghostty bash tests/linux/usage-test.sh
#
# A fake HOME holds a transcript (~/.claude/projects/-tmp-alpha/sid-alpha.jsonl,
# 25 replies growing to 100k tokens of a 200k window) and a fake "claude"
# process running a Claude-style shell (`source ~/.claude/shell-snapshots/...
# && eval 'sleep 300'`). The session file of the first tab names both.
# The app writes the pane as JSON to GHOSTTY_DOCK_DEBUG_USAGE and reads
# commands (tab, more, stop, fold, close, look) from GHOSTTY_DOCK_DEBUG_USAGE_CMD.
# The look follows the app's theme, as on the Mac: the header button makes
# everything light, then dark (Settings → Theme → Appearance, saved), and a
# light theme picked in Settings (Catppuccin Latte) colours the pane too,
# kept over a relaunch. Screenshots: build/screenshots/usage-*.png
# (usage-dark, usage-light, usage-match-latte for the looks).

source "$(dirname "$0")/lib.sh"
dock_headless bash "$0" "$@"

for cmd in jq xdotool import; do
    command -v "$cmd" >/dev/null || { echo "$cmd is required" >&2; exit 1; }
done
[ -x "$DOCK_BIN" ] || { echo "no app at $DOCK_BIN: run scripts/linux/dock-build.sh <vendor tree>" >&2; exit 1; }

dock_sandbox
export GHOSTTY_DOCK_DEBUG_SURFACES="$DOCK_TMP/surfaces.tsv"
export GHOSTTY_DOCK_DEBUG_USAGE="$DOCK_TMP/usage.json"
export GHOSTTY_DOCK_DEBUG_USAGE_CMD="$DOCK_TMP/usage.cmd"
SURF="$GHOSTTY_DOCK_DEBUG_SURFACES"
DUMP="$GHOSTTY_DOCK_DEBUG_USAGE"
FAKE_PID=

function cleanup_fake() {
    [ -n "$FAKE_PID" ] && pkill -P "$FAKE_PID" 2>/dev/null
    [ -n "$FAKE_PID" ] && kill "$FAKE_PID" 2>/dev/null
    pkill -f "$DOCK_TMP/fake-claude" 2>/dev/null
    dock_cleanup
}
trap cleanup_fake EXIT

# The transcript: 25 replies, a minute apart, ending a minute ago.
PROJ="$HOME/.claude/projects/-tmp-alpha"
mkdir -p "$PROJ" "$HOME/.claude/shell-snapshots"
: >"$HOME/.claude/shell-snapshots/snapshot-bash-1.sh"
now=$(date +%s)
for i in $(seq 1 25); do
    at=$(date -u -d "@$((now - (26 - i) * 60))" +%Y-%m-%dT%H:%M:%S.000Z)
    ctx=$((20000 + i * 3200))
    read=$((ctx - 2000))
    printf '{"type":"user","sessionId":"sid-alpha","cwd":"/tmp/alpha","timestamp":"%s","message":{"role":"user","content":"step %d"}}\n' "$at" "$i"
    printf '{"type":"assistant","isSidechain":false,"sessionId":"sid-alpha","cwd":"/tmp/alpha","timestamp":"%s","requestId":"r%d","message":{"id":"m%d","model":"claude-haiku-4-5","role":"assistant","content":[{"type":"text","text":"done %d"}],"usage":{"input_tokens":2000,"cache_read_input_tokens":%d,"cache_creation_input_tokens":0,"output_tokens":300}}}\n' "$at" "$i" "$i" "$i" "$read"
done >"$PROJ/sid-alpha.jsonl"

# A fake Claude running a command the way Claude Code does.
cat >"$DOCK_TMP/fake-claude" <<EOF
#!/usr/bin/env bash
bash -c "source $HOME/.claude/shell-snapshots/snapshot-bash-1.sh 2>/dev/null || true && eval 'sleep 300' < /dev/null && pwd -P >| /tmp/claude-usage-test-cwd"
sleep 300
EOF
chmod +x "$DOCK_TMP/fake-claude"
# 8>&-: it must not keep the GUI lock (vendor/.gui.lock) past the test.
"$DOCK_TMP/fake-claude" 8>&- &
FAKE_PID=$!

function wait_dump() {
    local secs=$1 expr=$2 i
    for ((i = 0; i < secs * 5; i++)); do
        [ -s "$DUMP" ] && jq -e "$expr" "$DUMP" >/dev/null 2>&1 && return 0
        sleep 0.2
    done
    return 1
}

function check() {
    local name=$1 secs=$2 expr=$3
    if wait_dump "$secs" "$expr"; then
        ok "$name"
    else
        fail "$name"
        echo "      wanted: $expr"
        jq -c '{open, collapsed, tab, scripts, panes: [.panes[] | {shown, visible, rail, sid, procs, texts: (.texts | join(" | "))}]}' "$DUMP" 2>/dev/null | cut -c1-3000 | sed 's/^/      got: /'
    fi
}

# A text of the first pane containing $1.
function has_text() { printf '(.panes[0].texts | any(contains("%s")))' "$1"; }

SETTINGS="$XDG_CONFIG_HOME/ghostty-dock/settings.json"
# saved <key> <value>: settings.json has it within 5 s.
function saved() {
    local i
    for ((i = 0; i < 25; i++)); do
        [ "$(jq -r --arg k "$1" '.[$k] // empty' "$SETTINGS" 2>/dev/null)" = "$2" ] && return 0
        sleep 0.2
    done
    return 1
}

function cmd() { printf '%s\n' "$*" >"$GHOSTTY_DOCK_DEBUG_USAGE_CMD.tmp" && mv "$GHOSTTY_DOCK_DEBUG_USAGE_CMD.tmp" "$GHOSTTY_DOCK_DEBUG_USAGE_CMD"; }

# Every icon the pane's look uses is one Adwaita has.
LOOK_SRC="$(dirname "$DOCK_BIN")/../../src/apprt/gtk/dock/usage_look.zig"
if [ -f "$LOOK_SRC" ]; then
    missing=""
    for icon in $(sed -n '/^pub const icons/,/^};/p' "$LOOK_SRC" | grep -o '"[a-z0-9-]*-symbolic"' | tr -d '"'); do
        compgen -G "/usr/share/icons/Adwaita/symbolic/*/$icon.svg" >/dev/null || missing="$missing $icon"
    done
    [ -z "$missing" ] && ok "the pane's icons are all in Adwaita" || fail "the pane's icons are all in Adwaita (missing:$missing)"
fi

dock_launch "$DOCK_BIN"
WID=$(dock_wait_window 30) || { fail "the window opens"; cat "$DOCK_TMP/app.log"; finish; exit 1; }
ok "the window opens"
for _ in $(seq 50); do [ -s "$SURF" ] && break; sleep 0.2; done
S0=$(awk -F'\t' '$1 == 0 && $2 == 0 { print $3; exit }' "$SURF")
[ -n "$S0" ] && ok "the first tab's surface is $S0" || fail "the first tab's surface is known"

# A shell tab: the pane waits for a session.
check "no pane beside a shell" 10 '.open == true and (.panes[0].shown == false)'

t=$(date +%s)
jq -nc --arg k "srf-$S0" --argjson now "$t" --argjson pid "$FAKE_PID" \
    '{key:$k,status:"running",since:$now,updated:$now,created:$now,session_id:"sid-alpha",project:"/tmp/alpha",cwd:"/tmp/alpha",
      name:"alpha",claude_pid:$pid,ghostty_pid:null,tty:null,event:"UserPromptSubmit",tool:null,prompt:null,ask:null}' \
    >"$GHOSTTY_DOCK_STATE/sessions/srf-$S0.json.tmp" && mv "$GHOSTTY_DOCK_STATE/sessions/srf-$S0.json.tmp" "$GHOSTTY_DOCK_STATE/sessions/srf-$S0.json"

# This Session.
check "the pane opens beside the session" 15 '.panes[0].shown and .panes[0].visible and .panes[0].sid == "sid-alpha" and .tab == "session"'
check "its transcript is read: 25 turns" 15 '.panes[0].texts | index("turns") as $i | $i != null and .[$i - 1] == "25"'
check "context 100k of 200k is amber: Expensive" 10 "$(has_text "100k (50%)") and $(has_text Expensive)"
check "the way to auto compaction" 10 "$(has_text "% of the way to auto compaction")"
check "the window and the thresholds" 5 "$(has_text "expensive from 80k") and $(has_text "wasteful from 140k")"
check "20 turns, then More" 5 "$(has_text "More: 5 of 5 left") and $(has_text "All 25")"
check "the charts' cards" 5 "$(has_text "Context over turns") and $(has_text "Cost per turn")"
check "what stands out" 5 "$(has_text "What stands out")"
check "today across sessions and the 5-hour block" 30 "$(has_text "Sessions today") and $(has_text "5h block")"
check "Claude Burst is absent, with the Linux warning" 5 "$(has_text "Claude Burst is not running here (it may not support Linux yet)")"
sleep 1
dock_shot usage-session

cmd more
check "More shows all 25 and Fewer" 5 "$(has_text "Fewer") and ($(has_text "More:") | not)"

# Long Term.
cmd tab history
check "Long Term: days, peak, models, projects, memory" 15 \
    '.tab == "history" and '"$(has_text "Last 30 days") and $(has_text "this week") and $(has_text "By model") and $(has_text "Projects") and $(has_text "Memory") and $(has_text " in use")"
check "the 30 days count today's spend" 5 "$(has_text "Haiku 4.5") and ($(has_text "Nothing spent") | not)"
sleep 1
dock_shot usage-history

# Scripts.
cmd tab scripts
check "Scripts: the fake Claude's command" 15 \
    '.tab == "scripts" and .scripts == 1 and '"$(has_text "sleep 300") and $(has_text "THIS SESSION")"
check "the count on the tab" 5 '.panes[0].badge == "1"'
sleep 1
dock_shot usage-scripts
SLEEP_PID=$(pgrep -f "^sleep 300" -P "$(pgrep -f "eval 'sleep 300'" | head -1)" | head -1)
xdotool windowactivate --sync "$WID" 2>/dev/null || xdotool windowfocus "$WID"
cmd stop 0
sleep 1.5
dock_shot usage-stop-dialog
xdotool key Return
check "Stop ends the command" 10 '.scripts == 0'
if [ -n "$SLEEP_PID" ] && ! kill -0 "$SLEEP_PID" 2>/dev/null; then ok "its process is gone"; else fail "its process is gone ($SLEEP_PID)"; fi

# Fold, unfold.
cmd tab session
cmd fold
check "» folds it to the strip" 10 '.collapsed and .panes[0].rail and (.panes[0].visible | not) and (.panes[0].texts | any(. == "spent"))'
sleep 1
dock_shot usage-folded
cmd unfold
check "unfolds" 10 '(.collapsed | not) and .panes[0].visible'

# The look: the app's theme, whatever it is; the header button switches
# the whole app light or dark.
cmd tab session
check "back on This Session" 5 '.tab == "session"'
check "the pane keeps its width (420)" 5 '.panes[0].pane_width >= 400 and .panes[0].pane_width <= 460'
check "the pane follows the app's theme" 5 '.look == "theme"'
check "the resize grip shows" 5 '.panes[0].handle_visible'
check "the app is dark: the header button offers light (the sun)" 5 '.palette.dark and .panes[0].look_icon == "weather-clear-symbolic"'
sleep 1
dock_shot usage-dark
cmd look next
check "the header button makes everything light, the pane too" 15 '(.palette.dark | not) and .panes[0].look_icon == "weather-clear-night-symbolic"'
saved dock.appearance light && ok "Appearance: Light is saved" || fail "Appearance: Light is saved ($(jq -c . "$SETTINGS" 2>/dev/null | cut -c1-300))"
sleep 1
dock_shot usage-light
perm=$(stat -c %a "$SETTINGS" 2>/dev/null)
[ "$perm" = 600 ] && ok "settings.json is 0600" || fail "settings.json is 0600 ($perm)"
cmd look next
check "...and dark again (no Dazzle)" 15 '.palette.dark and .panes[0].look_icon == "weather-clear-symbolic"'
saved dock.appearance dark && ok "Appearance: Dark is saved" || fail "Appearance: Dark is saved"
# Settings → Usage has no look of its own any more.
cmd $'setting dock.usage.look\tlight'
sleep 1.2
check "Settings → Usage has no pane look (the pane stays with the app)" 5 '.look == "theme" and .palette.dark'
# A light theme picked in Settings: the pane takes its colours.
cmd $'setting dock.theme\tCatppuccin Latte'
check "the pane takes Catppuccin Latte's colours" 15 '.look == "theme" and .palette.base == "#eff1f5" and .palette.text == "#4c4f69" and (.palette.dark | not)'
sleep 1.5
dock_shot usage-match-latte
# The By model card on Long Term, at the narrowest pane: whole names.
cmd width 380
sleep 1.2
cmd tab history
check "Long Term at 380 px: By model with whole names" 15 "$(has_text "By model") and $(has_text "Haiku 4.5") and $(has_text "Memory each one is using")"
sleep 1
dock_shot usage-match-latte-history
check "the grip still shows at 380 px, the pane held to it" 5 '.panes[0].handle_visible and .panes[0].pane_width <= 400'
cmd width 420
sleep 1.2
cmd tab session

# × asks, Return hides; Ctrl+Shift+I brings it back.
xdotool windowactivate --sync "$WID" 2>/dev/null || xdotool windowfocus "$WID"
cmd close
sleep 1.5
dock_shot usage-hide-dialog
xdotool key Return
check "× then Hide hides it" 10 '(.open | not) and (.panes[0].visible | not)'
xdotool windowactivate --sync "$WID" 2>/dev/null || xdotool windowfocus "$WID"
sleep 0.5
xdotool key ctrl+shift+i
check "Ctrl+Shift+I shows it" 10 '.open and .panes[0].visible'
sleep 0.5
xdotool key ctrl+shift+i
check "Ctrl+Shift+I hides it" 10 '(.open | not) and (.panes[0].visible | not)'
perm=$(stat -c %a "$GHOSTTY_DOCK_STATE/spend-index-linux.json" 2>/dev/null)
[ "$perm" = 600 ] && ok "the spend index is 0600" || fail "the spend index is 0600 ($perm)"

# The look is kept over a relaunch.
kill "$DOCK_PID" 2>/dev/null
for _ in $(seq 50); do kill -0 "$DOCK_PID" 2>/dev/null || break; sleep 0.2; done
kill -0 "$DOCK_PID" 2>/dev/null && kill -KILL "$DOCK_PID"
rm -f "$DUMP" "$SURF"
dock_launch "$DOCK_BIN"
dock_wait_window 30 >/dev/null || fail "the window opens again"
check "Latte's colours after a relaunch" 20 '.look == "theme" and .palette.base == "#eff1f5"'
grep -E "panic|Segmentation|CRITICAL|Theme parser" "$DOCK_TMP/app.log" | head -5 | sed 's/^/      log: /'

finish
