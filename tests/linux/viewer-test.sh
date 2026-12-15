#!/usr/bin/env bash
# The file viewer and browser beside the terminal (class/dock_viewer.zig,
# class/dock_browser.zig), headless:
#
#   DOCK_BIN=<tree>/zig-out/bin/ghostty bash tests/linux/viewer-test.sh
#
# It starts the built app under Xvfb owning its D-Bus name, then:
#   - app.dock-view "<surface>\t<file>" shows a Markdown file rendered
#     (heading, table, task list, highlighted code);
#   - a relative "main.rs:20" opens as a second tab, with line numbers,
#     highlighting, scrolled to line 20;
#   - the file changing (written elsewhere and renamed over) reloads it;
#   - a folder is listed;
#   - Ctrl+Shift+E hides and shows it (and splits nothing);
#   - right-click → View (win.dock-viewer-view) on a selected path;
#   - Ctrl-click on a file name in the terminal opens it;
#   - app.dock-browse and bin/ghostty-dock-browse ($BROWSER) open a page
#     from a local server in the browser beside the tab.
# The app writes its panes' state to GHOSTTY_DOCK_DEBUG_VIEWER (what each
# page drew, from inside the page). Screenshots: build/screenshots/viewer-*.png.

source "$(dirname "$0")/lib.sh"
dock_headless bash "$0" "$@"

for cmd in jq xdotool import gdbus python3; do
    command -v "$cmd" >/dev/null || { echo "$cmd is required" >&2; exit 1; }
done
[ -x "$DOCK_BIN" ] || { echo "no app at $DOCK_BIN: run scripts/linux/dock-build.sh <tree>" >&2; exit 1; }

dock_sandbox
export WORK="$DOCK_TMP/work"
mkdir -p "$WORK/docs/sub"
export GHOSTTY_DOCK_DEBUG_SURFACES="$DOCK_TMP/surfaces.tsv"
export GHOSTTY_DOCK_DEBUG_VIEWER="$DOCK_TMP/viewer.json"
VIEW="$GHOSTTY_DOCK_DEBUG_VIEWER"
# The page: installed beside the binary by dock-build.sh, else the repo's.
BIN_DIR=$(cd "$(dirname "$DOCK_BIN")" && pwd)
[ -f "$BIN_DIR/../share/ghostty-dock/viewer/viewer.html" ] || export GHOSTTY_DOCK_VIEWER_DIR="$DOCK_ROOT/Resources/viewer"
# WebKit under Xvfb: no GPU. And Ubuntu 23.10+ AppArmor forbids its
# sandbox's user namespaces; that is about real users too (the app shows a
# notice instead of pages, tests/linux/sandbox-test.sh), but this test is
# about the pages, so it turns the sandbox off where it is blocked.
export WEBKIT_DISABLE_DMABUF_RENDERER=1
[ "$(cat /proc/sys/kernel/apparmor_restrict_unprivileged_userns 2>/dev/null)" = 1 ] &&
    export WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS=1

cat >"$WORK/plan.md" <<'EOF'
# Plan

| Step | Owner |
| ---- | ----- |
| Port the viewer | dock |
| Test it | dock |

- [x] render Markdown
- [ ] ship it

```rust
use std::io;
fn main() { println!("plan"); }
```
EOF
# Rust, not Zig: the page's highlight.js (Resources/viewer, shared with the
# Mac) has no Zig grammar, so a .zig file is shown as plain numbered text.
{
    echo 'use std::io;'
    for i in $(seq 2 80); do echo "pub fn f$i() -> u32 { $i } // line $i"; done
} >"$WORK/main.rs"
echo "# Notes" >"$WORK/docs/notes.md"
echo "inner" >"$WORK/docs/sub/inner.txt"
printf '<!doctype html><title>Dock Test Page</title><h1>served</h1>' >"$WORK/index.html"
printf '<!doctype html><title>Second Page</title><h1>two</h1>' >"$WORK/two.html"

# Waits up to $1 seconds for the jq expression $2 on the viewer dump.
function wait_view() {
    local secs=$1 expr=$2 i
    for ((i = 0; i < secs * 5; i++)); do
        [ -s "$VIEW" ] && jq -e "$expr" "$VIEW" >/dev/null 2>&1 && return 0
        sleep 0.2
    done
    return 1
}

function check_view() {
    local name=$1 secs=$2 expr=$3
    if wait_view "$secs" "$expr"; then
        ok "$name"
    else
        fail "$name"
        echo "      wanted: $expr"
        jq -c '.sides[0] | {viewer: (.viewer | {open, shown, selected, files: [.files[] | {path, line, page}]}), browser}' \
            "$VIEW" 2>/dev/null | sed 's/^/      got: /'
    fi
}

# Activates app.<action> "<param>" over D-Bus, as other packages and the scripts do.
function app_action() {
    gdbus call --session --timeout 5 --dest "$APP_ID" --object-path "$APP_PATH" \
        --method org.freedesktop.Application.ActivateAction "$1" "[<\"$2\">]" '{}' >/dev/null
}

# A window action (win.<name>) of the first window, over D-Bus.
function win_action() {
    gdbus call --session --timeout 5 --dest "$APP_ID" --object-path "$APP_PATH/window/1" \
        --method org.gtk.Actions.Activate "$1" '[]' '{}' >/dev/null
}

cd "$WORK" || exit 1
# 8>&-: the app and its terminals must not inherit lib.sh's GUI-lock fd (a
# shell outliving the test would hold the lock for every agent).
# Select All on a key of its own: Ghostty's Ctrl+Shift+A opens the Agents
# window in Ghostty Dock (class/dock_agents.zig).
dock_launch "$DOCK_BIN" --gtk-single-instance=true --keybind=ctrl+alt+shift+l=select_all 8>&-
WID=$(dock_wait_window 30) || { fail "the window opens"; cat "$DOCK_TMP/app.log"; finish; exit 1; }
ok "the window opens"

APP_ID=""
for _ in $(seq 50); do
    for id in consulting.cloudscale.ghosttydock-debug consulting.cloudscale.ghosttydock; do
        gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus \
            --method org.freedesktop.DBus.NameHasOwner "$id" 2>/dev/null | grep -q true && APP_ID=$id
    done
    [ -n "$APP_ID" ] && break
    sleep 0.2
done
APP_PATH="/${APP_ID//./\/}"
APP_PATH=${APP_PATH//-/_}
[ -n "$APP_ID" ] && ok "the app is on the bus as $APP_ID" || { fail "the app is on the bus"; finish; exit 1; }
for _ in $(seq 50); do [ -s "$GHOSTTY_DOCK_DEBUG_SURFACES" ] && break; sleep 0.2; done
S0=$(awk -F'\t' '$1 == 0 && $2 == 0 { print $3; exit }' "$GHOSTTY_DOCK_DEBUG_SURFACES")
[ -n "$S0" ] && ok "the first terminal's id is $S0" || fail "the first terminal's id"
xdotool windowactivate --sync "$WID" 2>/dev/null || xdotool windowfocus "$WID"
sleep 1

# Markdown, through app.dock-view.
app_action dock-view "$S0\\t$WORK/plan.md"
check_view "app.dock-view shows the file beside the terminal" 20 \
    '.sides[0].viewer | .shown and .selected == $ENV.WORK + "/plan.md"'
check_view "Markdown is rendered: heading, table, task list" 30 \
    '.sides[0].viewer.files[0].page | .rendered and .kind == "md" and .heading == "Plan" and .tables == 1 and .tasks == 2'
check_view "its code block is highlighted" 5 '.sides[0].viewer.files[0].page.highlighted > 0'
check_view "the pane has its width (520 by default)" 5 '.sides[0].viewer.width >= 500'
sleep 0.5
dock_shot viewer-markdown

# Source: a relative name with a line, as a second tab.
app_action dock-view "$S0\\tmain.rs:20"
check_view "a relative path:line opens in a tab of its own" 20 \
    '.sides[0].viewer | (.files | length) == 2 and .selected == $ENV.WORK + "/main.rs" and .files[1].line == 20'
check_view "source has line numbers and highlighting" 30 \
    '.sides[0].viewer.files[1].page | .rendered and .kind == "code" and .lines == 80 and .highlighted > 0'
check_view "it is scrolled to line 20" 10 '.sides[0].viewer.files[1].page.scrollY > 100'
dock_shot viewer-code

# Opening it again brings its tab to the front, no new tab.
app_action dock-view "$S0\\t$WORK/plan.md"
check_view "an open file comes to the front, no new tab" 10 \
    '.sides[0].viewer | (.files | length) == 2 and .selected == $ENV.WORK + "/plan.md"'

# It reloads as the file changes (written elsewhere, renamed over it).
sed 's/^# Plan$/# Plan v2/' "$WORK/plan.md" >"$WORK/.plan.tmp" && mv "$WORK/.plan.tmp" "$WORK/plan.md"
check_view "it reloads when the file is replaced" 10 '.sides[0].viewer.files[0].page.heading == "Plan v2"'
echo "- one more" >>"$WORK/plan.md"
sleep 1
check_view "and when it is written in place" 10 '.sides[0].viewer.files[0].page.rendered'

# A folder is listed.
app_action dock-view "$S0\\t$WORK/docs"
check_view "a folder is listed" 20 \
    '.sides[0].viewer | .selected == $ENV.WORK + "/docs" and (.files[] | select(.folder) | .page.kind == "folder")'
dock_shot viewer-folder

# A file it does not show (HTML) is not taken.
app_action dock-view "$S0\\t$WORK/index.html"
sleep 1
check_view "HTML is left to its usual app" 2 '[.sides[0].viewer.files[].path | endswith(".html")] | any | not'

# Ctrl+Shift+E hides it, and again shows it; no split.
xdotool key --window "$WID" ctrl+shift+e
check_view "Ctrl+Shift+E hides the viewer" 5 '.sides[0].viewer.shown == false'
xdotool key --window "$WID" ctrl+shift+e
check_view "Ctrl+Shift+E shows it again" 5 '.sides[0].viewer.shown'
sleep 0.5
[ "$(awk 'END { print NR }' "$GHOSTTY_DOCK_DEBUG_SURFACES")" = 1 ] &&
    ok "Ctrl+Shift+E split nothing" || fail "Ctrl+Shift+E split nothing"

# Right-click → View on a selected path: the screen shows only the path,
# select it all (select_all, bound above), run the menu's action.
xdotool type --delay 15 "clear; printf %s $WORK/docs/notes.md; sleep 30"
xdotool key Return
sleep 1.5
xdotool key --window "$WID" ctrl+alt+shift+l
sleep 0.3
win_action dock-viewer-view
check_view "View on a selected file name opens it" 10 \
    '[.sides[0].viewer.files[].path] | index($ENV.WORK + "/docs/notes.md") != null'
xdotool key ctrl+c
sleep 0.5

# Ctrl-click on a file name in the terminal (Ghostty's link detection).
xdotool type --delay 15 "clear; printf %s $WORK/docs/sub/inner.txt; sleep 30"
xdotool key Return
sleep 1.5
eval "$(xdotool getwindowgeometry --shell "$WID")"
# The first terminal row, in from the sidebar (~365 px with every header
# button merged); a Debug build's "debug build" banner (~40 px) pushes it
# down to ~105.
for dy in 60 70 80 50 90 105 115 125; do
    xdotool mousemove --window "$WID" 480 "$dy"
    sleep 0.2
    xdotool keydown ctrl
    sleep 0.2
    xdotool click 1
    xdotool keyup ctrl
    wait_view 2 '[.sides[0].viewer.files[].path] | index($ENV.WORK + "/docs/sub/inner.txt") != null' && break
done
check_view "Ctrl-click on a file name opens it" 1 \
    '[.sides[0].viewer.files[].path] | index($ENV.WORK + "/docs/sub/inner.txt") != null'
xdotool key ctrl+c
dock_shot viewer-files

# The browser, from a local server.
PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$WORK" >"$DOCK_TMP/http.log" 2>&1 8>&- &
HTTP_PID=$!
trap 'kill $HTTP_PID 2>/dev/null; dock_cleanup' EXIT
for _ in $(seq 25); do curl -fs "http://127.0.0.1:$PORT/" >/dev/null 2>&1 && break; sleep 0.2; done
app_action dock-browse "$S0\\thttp://127.0.0.1:$PORT/index.html"
check_view "app.dock-browse opens the page in the browser beside the tab" 30 \
    '.sides[0].browser | .shown and (.tabs | length) == 1 and .tabs[0].title == "Dock Test Page"'
check_view "the address bar shows where it is" 5 '.sides[0].browser.address | endswith("/index.html")'
GHOSTTY_DOCK_SURFACE="$S0" BROWSER=false bash "$DOCK_ROOT/bin/ghostty-dock-browse" "http://127.0.0.1:$PORT/two.html" &&
    ok "ghostty-dock-browse hands the page to the app" || fail "ghostty-dock-browse hands the page to the app"
check_view "\$BROWSER's page opens as a second tab" 30 \
    '.sides[0].browser | (.tabs | length) == 2 and ([.tabs[] | select(.selected) | .title] == ["Second Page"])'
sleep 0.5
dock_shot viewer-browser

xdotool key --window "$WID" ctrl+shift+b
check_view "Ctrl+Shift+B hides the browser, keeping its tabs" 5 \
    '.sides[0].browser | .shown == false and (.tabs | length) == 2'

# The page's files only go to the viewer's own pages (a web page cannot read files).
check_view "nothing crashed" 1 '.sides | length == 1'
grep -E 'panic|Segmentation|error\(gtk_dock_viewer\)' "$DOCK_TMP/app.log" >/dev/null &&
    { fail "the app log is clean"; grep -E 'panic|Segmentation|error\(gtk_dock' "$DOCK_TMP/app.log" | head; } ||
    ok "the app log is clean"

kill "$HTTP_PID" 2>/dev/null
kill "$DOCK_PID" 2>/dev/null
for _ in $(seq 25); do kill -0 "$DOCK_PID" 2>/dev/null || break; sleep 0.2; done
kill -9 "$DOCK_PID" 2>/dev/null
finish
