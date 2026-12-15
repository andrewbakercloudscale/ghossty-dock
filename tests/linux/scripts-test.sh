#!/usr/bin/env bash
# The scripts against the real app, headless: install.sh puts the built app
# into a temp HOME, then ghostty-dock-open starts it (it is not running) and
# opens folders in it over D-Bus (app.dock-open when the app has it, else
# Ghostty's app.new-window-command), a "caffeinate -i" command runs without
# caffeinate, and ghostty-dock-browse sends a page to the system browser
# without looping back through $BROWSER.
#
#   DOCK_BIN=<tree>/zig-out/bin/ghostty bash tests/linux/scripts-test.sh
#
# Screenshot: build/screenshots/scripts-open.png.

source "$(dirname "$0")/lib.sh"
dock_headless bash "$0" "$@"

for cmd in jq xdotool import gdbus; do
    command -v "$cmd" >/dev/null || { echo "$cmd is required" >&2; exit 1; }
done
[ -x "$DOCK_BIN" ] || { echo "no app at $DOCK_BIN: run scripts/linux/dock-build.sh first" >&2; exit 1; }
TREE=$(cd "$(dirname "$DOCK_BIN")/.." && pwd)

dock_sandbox
export PATH="$DOCK_TMP/fakebin:$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin" NO_COLOR=1
export GDK_BACKEND=x11 LIBGL_ALWAYS_SOFTWARE=1
export GHOSTTY_DOCK_DEBUG_SURFACES="$DOCK_TMP/surfaces.tsv"
unset BROWSER XDG_CURRENT_DESKTOP
mkdir -p "$DOCK_TMP/fakebin" "$HOME/.claude" "$HOME/alpha" "$HOME/beta"
APP_BIN="$HOME/.local/share/ghostty-dock/bin/ghostty"

# Kills the app ghostty-dock-open started (it is not our child).
function stop_app() {
    pkill -f "^$APP_BIN" 2>/dev/null
    sleep 0.5
    pkill -9 -f "^$APP_BIN" 2>/dev/null
}
trap 'stop_app; dock_cleanup' EXIT

# Terminals the app has, from its debug surfaces file.
function terminals() { [ -s "$GHOSTTY_DOCK_DEBUG_SURFACES" ] && wc -l <"$GHOSTTY_DOCK_DEBUG_SURFACES" || echo 0; }
function wait_terminals() {
    local want=$1 i
    for ((i = 0; i < 100; i++)); do
        [ "$(terminals)" -ge "$want" ] && return 0
        sleep 0.2
    done
    return 1
}

out=$(timeout 120 bash "$DOCK_ROOT/install.sh" --app-tree "$TREE" 2>&1)
if [ $? -eq 0 ] && [ -x "$APP_BIN" ]; then ok "install.sh installs the app into the temp HOME"; else
    fail "install.sh installs the app"; echo "$out" | tail -20; finish; exit 1
fi

# Not running: ghostty-dock-open starts it, then opens the folder.
timeout 60 "$HOME/.local/bin/ghostty-dock-open" --shell "$HOME/alpha" 8>&-
check_rc=$?
DOCK_PID=$(pgrep -f "^$APP_BIN" | head -1)
if [ $check_rc -eq 0 ] && [ -n "$DOCK_PID" ]; then ok "ghostty-dock-open starts the installed app"; else
    fail "ghostty-dock-open starts the installed app (rc $check_rc)"
fi
if wait_terminals 1; then ok "the folder opens in it"; else fail "the folder opens in it"; fi
WID=$(dock_wait_window 30) && ok "its window shows" || fail "its window shows"

# Running: a second folder, with a command, opens in the same app.
timeout 60 "$HOME/.local/bin/ghostty-dock-open" --command "caffeinate -i sleep 321" "$HOME/beta" 8>&-
if wait_terminals 2; then ok "a second folder opens in the running app"; else fail "a second folder opens in the running app"; fi
# Apps, not their children (a terminal's process starts as a fork of the app).
check_pids=0
for p in $(pgrep -f "^$APP_BIN"); do
    pp=$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')
    pgrep -f "^$APP_BIN" | grep -qx "$pp" || check_pids=$((check_pids + 1))
done
[ "$check_pids" -eq 1 ] && ok "still one app" || { fail "still one app ($check_pids)"; pgrep -af "^$APP_BIN" | sed 's/^/      /'; }
for ((i = 0; i < 50; i++)); do pgrep -f 'sleep 321' >/dev/null && break; sleep 0.2; done
if pgrep -f 'sleep 321' >/dev/null; then ok "the command runs"; else fail "the command runs"; fi
if pgrep -f 'caffeinate' >/dev/null; then fail "no caffeinate on Linux"; else ok "no caffeinate on Linux"; fi
inhibit=$(pgrep -af 'systemd-inhibit' | grep -c 'sleep 321')
echo "      (systemd-inhibit holding sleep: $inhibit; 0 where this session may not take the lock)"
sleep 1
dock_shot scripts-open && ok "screenshot scripts-open.png"

# ghostty-dock-browse, links set to the system browser: xdg-open gets the
# page, without $BROWSER (which would be ghostty-dock-browse again).
cat >"$DOCK_TMP/fakebin/xdg-open" <<EOF
#!/bin/bash
printf '%s|%s\n' "\$1" "\${BROWSER-unset}" >>"$DOCK_TMP/opened"
EOF
chmod +x "$DOCK_TMP/fakebin/xdg-open"
mkdir -p "$HOME/.config/ghostty-dock"
echo '{"openLinksBeside": false}' >"$HOME/.config/ghostty-dock/settings.json"
BROWSER="$HOME/.local/bin/ghostty-dock-browse" timeout 20 "$HOME/.local/bin/ghostty-dock-browse" https://example.org/x
if [ "$(cat "$DOCK_TMP/opened" 2>/dev/null)" = "https://example.org/x|unset" ]; then
    ok "browse: openLinksBeside off sends pages to the system browser"
else
    fail "browse: openLinksBeside off sends pages to the system browser ($(cat "$DOCK_TMP/opened" 2>/dev/null))"
fi
rm -f "$DOCK_TMP/opened"
BROWSER=x timeout 20 "$HOME/.local/bin/ghostty-dock-browse" https://accounts.example.org/oauth/authorize
check_opened=$(cat "$DOCK_TMP/opened" 2>/dev/null)
[ "$check_opened" = "https://accounts.example.org/oauth/authorize|unset" ] &&
    ok "browse: sign-in pages go to the system browser" || fail "browse: sign-in pages go to the system browser ($check_opened)"

# Uninstalled while running: the app keeps going; ghostty-dock-open is gone.
timeout 60 bash "$DOCK_ROOT/install.sh" --uninstall >/dev/null 2>&1
[ ! -e "$HOME/.local/bin/ghostty-dock-open" ] && ok "uninstall removes the opener" || fail "uninstall removes the opener"
kill -0 "$DOCK_PID" 2>/dev/null && ok "the running app is left to quit on its own" || fail "the running app is left running"

stop_app
finish
