#!/usr/bin/env bash
# The `ghostty-dock` command against the headless app (DockAPI on Linux):
# every op goes through bin/ghostty-dock, which drops request files in
# <state>/api and reads the app's answers.
#
#   bash tests/linux/api-test.sh      # after scripts/linux/dock-build.sh <tree>
#
# list (status, name, branch, ports, cost, id), focus (session id, name,
# folder, prefix, --next), send, keys, read, wait, notify, view, url,
# browser, open; plus the file protocol itself (0700 folder, 0600 answers,
# unreadable requests answered). Screenshots: build/screenshots/api-*.png.

source "$(dirname "$0")/lib.sh"
dock_headless bash "$0" "$@"

for cmd in jq xdotool import python3; do
    command -v "$cmd" >/dev/null || { echo "$cmd is required" >&2; exit 1; }
done
[ -x "$DOCK_BIN" ] || { echo "no app at $DOCK_BIN: run scripts/linux/dock-build.sh <tree>" >&2; exit 1; }

CLI="$DOCK_ROOT/bin/ghostty-dock"
dock_sandbox
export GHOSTTY_DOCK_DEBUG_SURFACES="$DOCK_TMP/surfaces.tsv"
export GHOSTTY_DOCK_DEBUG_DUMP="$DOCK_TMP/dump.json"
export GHOSTTY_DOCK_DEBUG_API="$DOCK_TMP/actions.log"
SURF="$GHOSTTY_DOCK_DEBUG_SURFACES"
DUMP="$GHOSTTY_DOCK_DEBUG_DUMP"
API_DIR="$GHOSTTY_DOCK_STATE/api"
HELPERS=()
trap 'for p in "${HELPERS[@]}"; do kill "$p" 2>/dev/null; done; dock_cleanup' EXIT

function wait_dump() {
    local secs=$1 expr=$2 i
    for ((i = 0; i < secs * 5; i++)); do
        [ -s "$DUMP" ] && jq -e "$expr" "$DUMP" >/dev/null 2>&1 && return 0
        sleep 0.2
    done
    return 1
}

function check_dump() {
    local name=$1 secs=$2 expr=$3
    if wait_dump "$secs" "$expr"; then
        ok "$name"
    else
        fail "$name"
        echo "      wanted: $expr"
        jq -c '[.windows[] | .rows[] | {name, status, selected, tab}]' "$DUMP" 2>/dev/null | sed 's/^/      got: /'
    fi
}

function surface_of() {
    awk -F'\t' -v t="$1" '$1 == 0 && $2 == t { print $3; exit }' "$SURF"
}

# Runs the CLI with a time limit; output in $OUT, status in $RC.
function cli() {
    OUT=$(timeout 20 "$CLI" "$@" 2>&1)
    RC=$?
}

# expect <name> <rc> <pattern>: the last cli call's status and output.
function expect() {
    local name=$1 want_rc=$2 pattern=$3
    if [ "$RC" = "$want_rc" ] && grep -Eq -- "$pattern" <<<"$OUT"; then
        ok "$name"
    else
        fail "$name (status $RC)"
        sed 's/^/      out: /' <<<"$OUT" | head -15
    fi
}

# A hook file whose claude is a live process of ours (ports, pruning).
function fake_session() {
    local surface=$1 status=$2 name=$3 cwd=$4 pid=$5 now
    now=$(date +%s)
    jq -nc --arg k "srf-$surface" --arg st "$status" --arg n "$name" --arg cwd "$cwd" --argjson now "$now" --argjson pid "$pid" \
        '{key:$k,status:$st,since:$now,updated:$now,created:$now,session_id:("sid-"+$n),project:$cwd,cwd:$cwd,
          name:$n,claude_pid:$pid,ghostty_pid:null,tty:null,event:"Stop",tool:null,
          prompt:(if $st=="waiting" then "Allow Bash: npm test" else null end),
          ask:(if $st=="waiting" then {kind:"permission"} else null end)}' \
        >"$GHOSTTY_DOCK_STATE/sessions/.srf-$surface.tmp" &&
        mv "$GHOSTTY_DOCK_STATE/sessions/.srf-$surface.tmp" "$GHOSTTY_DOCK_STATE/sessions/srf-$surface.json"
}

# A folder on branch feat-x, a "claude" listening on a port, a transcript
# worth $1 (1M Haiku 4.5 input tokens).
ALPHA="$DOCK_TMP/alpha"
BETA="$DOCK_TMP/beta"
mkdir -p "$ALPHA/.git" "$BETA" "$DOCK_TMP/gamma" "$DOCK_TMP/delta"
echo "ref: refs/heads/feat-x" >"$ALPHA/.git/HEAD"
python3 -c '
import socket, sys, time
s = socket.socket(); s.bind(("127.0.0.1", 0)); s.listen()
open(sys.argv[1], "w").write(str(s.getsockname()[1])); time.sleep(600)' "$DOCK_TMP/port" &
CLAUDE_PID=$!
HELPERS+=("$CLAUDE_PID")
for _ in $(seq 50); do [ -s "$DOCK_TMP/port" ] && break; sleep 0.1; done
PORT=$(cat "$DOCK_TMP/port" 2>/dev/null)
mkdir -p "$HOME/.claude/projects/-alpha"
printf '%s\n' '{"type":"assistant","requestId":"r1","message":{"id":"m1","model":"claude-haiku-4-5","usage":{"input_tokens":1000000}}}' \
    >"$HOME/.claude/projects/-alpha/sid-alpha.jsonl"

dock_launch "$DOCK_BIN"
WID=$(dock_wait_window 30) || { fail "the window opens"; cat "$DOCK_TMP/app.log"; finish; exit 1; }
ok "the window opens"
check_dump "one row" 20 '.windows[0].rows | length == 1'
kill -0 "$DOCK_PID" 2>/dev/null || { fail "the app keeps running"; tail -40 "$DOCK_TMP/app.log"; finish; exit 1; }

# The app answers once its API is up (its first second).
for _ in $(seq 50); do
    timeout 10 "$CLI" list >/dev/null 2>&1 && break
    sleep 0.2
done
cli list --json
expect "list answers" 0 '"status": "shell"'
[ "$(stat -c %a "$API_DIR")" = 700 ] && ok "the api folder is 0700" || fail "the api folder is 0700 ($(stat -c %a "$API_DIR"))"

S0=$(surface_of 0)
fake_session "$S0" running alpha "$ALPHA" "$CLAUDE_PID"
check_dump "the session shows" 10 '.windows[0].rows[0].name == "alpha"'

cli list --json
expect "list --json: name, status, id" 0 '"session_id": "sid-alpha"'
if jq -e --arg d "$ALPHA" --argjson p "${PORT:-0}" \
    '.[0] | .name == "alpha" and .status == "running" and .branch == "feat-x" and .cost == 1
        and (.ports | index($p)) != null and .selected == true and (.folder | length) > 0' <<<"$OUT" >/dev/null; then
    ok "list --json: branch feat-x, port :$PORT, cost 1"
else
    fail "list --json: branch feat-x, port :$PORT, cost 1"
    sed 's/^/      out: /' <<<"$OUT"
fi
cli list
expect "list: the table" 0 "^running +alpha +feat-x +:$PORT +\\\$1 +sid-alpha"

# Typing, keys and reading the screen.
cli send alpha "cd '$ALPHA' && echo API-MARK-\$((6*7))" --enter
expect "send" 0 '^$'
cli wait alpha '^API-MARK-42' --timeout 10
expect "wait sees what send ran" 0 '^API-MARK-42'
cli read alpha --lines 3
expect "read --lines" 0 'API-MARK-42'
[ "$(wc -l <<<"$OUT")" -le 3 ] && ok "read --lines 3 gives at most 3 lines" || fail "read --lines 3 gives at most 3 lines ($(wc -l <<<"$OUT"))"
cli read alpha --scrollback
expect "read --scrollback" 0 'API-MARK-42'
cli send alpha "echo KEYS-OK"
cli keys alpha enter
cli wait alpha '^KEYS-OK' --timeout 10
expect "keys enter" 0 '^KEYS-OK'
cli send alpha "sleep 30" --enter
sleep 0.5
cli keys alpha ctrl-c
expect "keys ctrl-c" 0 '^$'
cli send alpha "echo AFTER-\$((1+1))" --enter
cli wait alpha '^AFTER-2' --timeout 10
expect "ctrl-c stopped the sleep" 0 '^AFTER-2'
cli keys alpha up esc tab bogus
expect "an unknown key is refused" 1 'unknown key bogus'
dock_shot api-typed

# Open: a shell in a folder, a command with a name (raw request), focus.
cli open "$BETA"
expect "open a folder" 0 '^$'
check_dump "open adds a tab in that folder" 15 '.windows[0].rows | length == 2 and any(.[]; (.name | endswith("beta")) and .selected)'
cli open "$DOCK_TMP/nope"
expect "open: no such folder" 1 'no such folder'
id=raw-open-1
jq -nc --arg c "$DOCK_TMP/gamma" '{op:"open", cwd:$c, command:"sleep 600", name:"opened-by-api"}' >"$API_DIR/.req-$id.json"
mv "$API_DIR/.req-$id.json" "$API_DIR/req-$id.json"
for _ in $(seq 50); do [ -f "$API_DIR/res-$id.json" ] && break; sleep 0.1; done
[ "$(stat -c %a "$API_DIR/res-$id.json" 2>/dev/null)" = 600 ] && ok "answers are 0600" || fail "answers are 0600"
jq -e '.ok and (.surface | length) == 36' "$API_DIR/res-$id.json" >/dev/null 2>&1 &&
    ok "open answers with the new terminal's id" || fail "open answers with the new terminal's id: $(cat "$API_DIR/res-$id.json" 2>/dev/null)"
rm -f "$API_DIR/res-$id.json"
check_dump "open runs a command under a name" 15 '.windows[0].rows | length == 3 and any(.[]; .name == "opened-by-api")'
dock_shot api-opened
id=raw-open-2
jq -nc --arg c "$DOCK_TMP/delta" '{op:"open", cwd:$c, window:"new", name:"new-window"}' >"$API_DIR/.req-$id.json"
mv "$API_DIR/.req-$id.json" "$API_DIR/req-$id.json"
for _ in $(seq 50); do [ -f "$API_DIR/res-$id.json" ] && break; sleep 0.1; done
jq -e '.ok' "$API_DIR/res-$id.json" >/dev/null 2>&1 && ok "open window:new answers" || fail "open window:new answers: $(cat "$API_DIR/res-$id.json" 2>/dev/null)"
rm -f "$API_DIR/res-$id.json"
check_dump "open window:new opens a window" 15 '(.windows | length) == 2 and any(.windows[1].rows[]; .name == "new-window")'
cli list --json
expect "list covers every window" 0 '"name": "new-window"'

cli focus alpha
expect "focus by name" 0 '^$'
check_dump "focus selects the tab" 10 '.windows[0].rows[] | select(.selected) | .name == "alpha"'
cli focus "$BETA/"
check_dump "focus by folder" 10 '.windows[0].rows[] | select(.selected) | .name | endswith("beta")'
cli focus SID-ALPHA
check_dump "focus by session id" 10 '.windows[0].rows[] | select(.selected) | .name == "alpha"'
cli focus nope
expect "focus: no match" 1 'no session matches nope'

# --next: next waiting, else next finished.
for _ in $(seq 25); do [ "$(awk 'END { print NR }' "$SURF")" = 3 ] && break; sleep 0.2; done
S1=$(surface_of 1)
fake_session "$S1" waiting beta "$BETA" "$CLAUDE_PID"
check_dump "beta waits" 10 'any(.windows[0].rows[]; .name == "beta" and .status == "waiting")'
cli focus --next
expect "focus --next" 0 '^$'
check_dump "--next goes to the waiting one" 10 '.windows[0].rows[] | select(.selected) | .name == "beta"'
fake_session "$S1" running beta "$BETA" "$CLAUDE_PID"
fake_session "$S0" done alpha "$ALPHA" "$CLAUDE_PID"
check_dump "alpha finished" 10 'any(.windows[0].rows[]; .name == "alpha" and .status == "finished")'
cli focus --next
check_dump "--next goes to the finished one when nothing waits" 10 '.windows[0].rows[] | select(.selected) | .name == "alpha"'
cli focus "$BETA"
check_dump "back on beta" 10 '.windows[0].rows[] | select(.selected) | .name | endswith("beta")'
cli focus op
expect "a prefix naming one row focuses it" 0 '^$'
check_dump "the prefix's row is selected" 10 '.windows[0].rows[] | select(.selected) | .name == "opened-by-api"'

# Notifications, viewer, browser.
cli notify "Deploy done" "prod is on 1.4.2" --urgent
expect "notify" 0 '^$'
grep -q '^dock-notify	{"title":"Deploy done","body":"prod is on 1.4.2","urgent":true}$' "$GHOSTTY_DOCK_DEBUG_API" &&
    ok "notify activates app.dock-notify" || fail "notify activates app.dock-notify: $(cat "$GHOSTTY_DOCK_DEBUG_API" 2>/dev/null)"
echo "# hello" >"$DOCK_TMP/readme.md"
# view and url print the answer's field through jq, so the CLI exits 0
# even on an error (as on the Mac): the output tells.
cli view "$DOCK_TMP/readme.md"
if grep -q 'viewer is not in this build' <<<"$OUT"; then
    ok "view: the viewer is not in this build (app.dock-view has no owner yet)"
else
    expect "view" 0 "^$DOCK_TMP/readme.md\$"
    grep -q "^dock-view	$DOCK_TMP/readme.md\$" "$GHOSTTY_DOCK_DEBUG_API" && ok "view activates app.dock-view" || fail "view activates app.dock-view"
fi
cli url "https://example.com/x"
if grep -q 'browser is not in this build' <<<"$OUT"; then
    ok "url: the browser is not in this build (app.dock-browse has no owner yet)"
else
    expect "url" 0 '^https://example.com/x$'
fi
grep -q '^dock-browse	https://example.com/x$' "$GHOSTTY_DOCK_DEBUG_API" && ok "url asks for app.dock-browse" || fail "url asks for app.dock-browse"
cli url "file:///etc/passwd"
expect "url: web links only" 1 'not a web link'
# Beside the caller's own terminal (the CLI sends its GHOSTTY_DOCK_SURFACE),
# not the tab in front; view --hidden loads without showing.
S0=$(surface_of 0)
GHOSTTY_DOCK_SURFACE="$S0" cli view "$DOCK_TMP/readme.md" --hidden
grep -q "^dock-view	$S0	$DOCK_TMP/readme.md	hidden\$" "$GHOSTTY_DOCK_DEBUG_API" &&
    ok "view --hidden goes beside the caller's terminal" || fail "view --hidden goes beside the caller's terminal: $(tail -3 "$GHOSTTY_DOCK_DEBUG_API")"
GHOSTTY_DOCK_SURFACE="$S0" cli url "https://example.com/y"
grep -q "^dock-browse	$S0	https://example.com/y\$" "$GHOSTTY_DOCK_DEBUG_API" &&
    ok "url goes beside the caller's terminal" || fail "url goes beside the caller's terminal: $(tail -3 "$GHOSTTY_DOCK_DEBUG_API")"
# No debugging port (Linux: the tools start their own Chromium): browser
# readies this tab's pane and does not wait for one.
if ! curl -fs --max-time 1 http://127.0.0.1:9223/json/version >/dev/null 2>&1; then
    GHOSTTY_DOCK_SURFACE="$S0" cli browser
    expect "browser with no debugging port succeeds at once" 0 'browser tools start their own Chromium'
    grep -q "^dock-browse	$S0		hidden\$" "$GHOSTTY_DOCK_DEBUG_API" &&
        ok "browser readies the pane beside the caller's terminal" || fail "browser readies the pane beside the caller's terminal: $(tail -3 "$GHOSTTY_DOCK_DEBUG_API")"
fi
# Chromium's debugging port, faked: what the browser op waits for.
python3 -c '
import http.server
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200); self.end_headers(); self.wfile.write(b"[{\"type\":\"page\"}]")
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", 9223), H).serve_forever()' 2>/dev/null &
HELPERS+=("$!")
sleep 0.5
cli browser
if [ "$RC" = 0 ]; then
    expect "browser" 0 '^http://127.0.0.1:9223$'
else
    expect "browser: not in this build" 1 'browser is not in this build'
fi

# The protocol: junk and unknown ops get answers, not silence.
printf 'not json' >"$API_DIR/.req-junk.json" && mv "$API_DIR/.req-junk.json" "$API_DIR/req-junk.json"
for _ in $(seq 50); do [ -f "$API_DIR/res-junk.json" ] && break; sleep 0.1; done
jq -e '.ok == false and .error == "unreadable request"' "$API_DIR/res-junk.json" >/dev/null 2>&1 &&
    ok "an unreadable request is answered" || fail "an unreadable request is answered"
rm -f "$API_DIR/res-junk.json"
[ -z "$(find "$API_DIR" -name 'req-*')" ] && ok "requests are taken away" || fail "requests are taken away"
dock_shot api-final

kill "$DOCK_PID" 2>/dev/null
wait "$DOCK_PID" 2>/dev/null
finish
