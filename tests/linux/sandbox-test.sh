#!/usr/bin/env bash
# The viewer and browser when WebKit's sandbox can't start (class/dock_webkit.zig
# sandboxUsable), headless:
#
#   DOCK_BIN=<tree>/zig-out/bin/ghostty bash tests/linux/sandbox-test.sh
#
# On Ubuntu 23.10 and later AppArmor stops bubblewrap from setting up a user
# namespace for apps without a profile, and WebKit then calls g_error: the
# first web view took the whole app (and its windows) down. A bwrap that
# fails the same way comes first on PATH here, so the test holds on any
# machine; WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS is unset (viewer-test.sh
# sets it). It checks that:
#   - app.dock-view shows the notice in the viewer, opens no page, and the
#     app keeps running;
#   - app.dock-browse does the same in the browser;
#   - the app logs why.
# Needs only jq and gdbus (no xdotool): it waits for the app on the bus.

source "$(dirname "$0")/lib.sh"
dock_headless bash "$0" "$@"

for cmd in jq gdbus; do
    command -v "$cmd" >/dev/null || { echo "$cmd is required" >&2; exit 1; }
done
[ -x "$DOCK_BIN" ] || { echo "no app at $DOCK_BIN: run scripts/linux/dock-build.sh <tree>" >&2; exit 1; }

dock_sandbox
export WORK="$DOCK_TMP/work"
mkdir -p "$WORK" "$DOCK_TMP/bin"
export GHOSTTY_DOCK_DEBUG_SURFACES="$DOCK_TMP/surfaces.tsv"
export GHOSTTY_DOCK_DEBUG_VIEWER="$DOCK_TMP/viewer.json"
VIEW="$GHOSTTY_DOCK_DEBUG_VIEWER"
unset WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS
export WEBKIT_DISABLE_DMABUF_RENDERER=1

# bwrap as AppArmor leaves it for an app without a profile.
cat >"$DOCK_TMP/bin/bwrap" <<'EOF'
#!/bin/sh
echo "bwrap: setting up uid map: Permission denied" >&2
exit 1
EOF
chmod +x "$DOCK_TMP/bin/bwrap"
export PATH="$DOCK_TMP/bin:$PATH"
echo "# Plan" >"$WORK/plan.md"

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
        jq -c '.sides[0] | {viewer: (.viewer | {open, shown, notice, files: [.files[] | .path]}), browser: (.browser | {open, shown, notice, tabs: [.tabs[] | .url]})}' \
            "$VIEW" 2>/dev/null | sed 's/^/      got: /'
    fi
}

function alive() {
    kill -0 "$DOCK_PID" 2>/dev/null
}

function app_action() {
    gdbus call --session --timeout 5 --dest "$APP_ID" --object-path "$APP_PATH" \
        --method org.freedesktop.Application.ActivateAction "$1" "[<\"$2\">]" '{}' >/dev/null
}

cd "$WORK" || exit 1
dock_launch "$DOCK_BIN" --gtk-single-instance=true 8>&-

APP_ID=""
for _ in $(seq 150); do
    for id in consulting.cloudscale.ghosttydock-debug consulting.cloudscale.ghosttydock; do
        gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus \
            --method org.freedesktop.DBus.NameHasOwner "$id" 2>/dev/null | grep -q true && APP_ID=$id
    done
    [ -n "$APP_ID" ] && break
    sleep 0.2
done
APP_PATH="/${APP_ID//./\/}"
APP_PATH=${APP_PATH//-/_}
[ -n "$APP_ID" ] && ok "the app is on the bus as $APP_ID" || { fail "the app is on the bus"; cat "$DOCK_TMP/app.log"; finish; exit 1; }
for _ in $(seq 100); do [ -s "$GHOSTTY_DOCK_DEBUG_SURFACES" ] && break; sleep 0.2; done
S0=$(awk -F'\t' '$1 == 0 && $2 == 0 { print $3; exit }' "$GHOSTTY_DOCK_DEBUG_SURFACES")
[ -n "$S0" ] && ok "the first terminal's id is $S0" || fail "the first terminal's id"

app_action dock-view "$S0\\t$WORK/plan.md"
check_view "app.dock-view shows the notice in the viewer" 20 \
    '.sides[0].viewer | .shown and .notice and (.files | length) == 0'
sleep 2
alive && ok "the app is still running after the viewer" || fail "the app is still running after the viewer"

app_action dock-browse "$S0\\thttp://127.0.0.1:9/"
check_view "app.dock-browse shows the notice in the browser" 20 \
    '.sides[0].browser | .shown and .notice and (.tabs | length) == 0'
sleep 2
alive && ok "the app is still running after the browser" || fail "the app is still running after the browser"

grep -q "WebKit's sandbox can't start" "$DOCK_TMP/app.log" &&
    ok "the app logs why" || fail "the app logs why"

finish
