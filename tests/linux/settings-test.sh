#!/usr/bin/env bash
# Ghostty Dock's Settings window, themes, About and the update banner,
# headless.
#
#   bash tests/linux/settings-test.sh      # after scripts/linux/dock-build.sh <tree>
#   DOCK_BIN=<tree>/zig-out/bin/ghostty bash tests/linux/settings-test.sh
#
# The app runs as a unique instance on the test's private D-Bus, so the test
# drives it through its actions (org.gtk.Actions.Activate):
#   app.dock-settings "<page>"           opens Settings on a page
#   app.dock-setting  "<name>\t<value>"  sets a setting through its widget
# and reads GHOSTTY_DOCK_DEBUG_SETTINGS (the window, theme and update state
# as JSON). Ctrl+, is pressed for real. A fake update.sh
# (GHOSTTY_DOCK_UPDATE_SCRIPT) says 1.0.999 is out. Checks: settings land in
# settings.json, the options file and the autostart entry; a theme is
# written to theme.conf, colours the sidebar and the terminal, and survives
# a restart; the banner and About show; Appearance picks the side's theme;
# a shortcut is given new keys and they work (a key another had moves, a
# terminal key is refused); Save Logs writes a zip with names taken out;
# a mirror is saved to update.conf, and a managed one wins. Screenshots:
# build/screenshots/settings-*.png.

source "$(dirname "$0")/lib.sh"
dock_headless bash "$0" "$@"

for cmd in jq xdotool import gdbus convert; do
    command -v "$cmd" >/dev/null || { echo "$cmd is required" >&2; exit 1; }
done
[ -x "$DOCK_BIN" ] || { echo "no app at $DOCK_BIN: run scripts/linux/dock-build.sh <tree>" >&2; exit 1; }

dock_sandbox
export GHOSTTY_DOCK_DEBUG_SETTINGS="$DOCK_TMP/settings-debug.json"
export GHOSTTY_DOCK_DEBUG_DUMP="$DOCK_TMP/dump.json"
export GHOSTTY_DOCK_UPDATE_SCRIPT="$DOCK_TMP/update.sh"
export GHOSTTY_DOCK_UPDATE_DELAY=2
# Save Logs reads the app's journal through this (the test's journal is not ours).
export GHOSTTY_DOCK_JOURNALCTL="$DOCK_TMP/journalctl"
# No organisation's update.conf unless the test makes one.
export DOCK_MANAGED_CONF="$DOCK_TMP/no-managed.conf"
DBG="$GHOSTTY_DOCK_DEBUG_SETTINGS"
SETTINGS="$XDG_CONFIG_HOME/ghostty-dock/settings.json"
THEME_CONF="$GHOSTTY_DOCK_STATE/theme.conf"
OPTIONS="$HOME/.config/claude-panel/options"

# The Ghostty config names a theme: the default follows it.
echo 'theme = Dracula' >>"$XDG_CONFIG_HOME/ghostty/config"

cat >"$GHOSTTY_DOCK_UPDATE_SCRIPT" <<'EOF'
#!/usr/bin/env bash
[ "$1" = --check ] || exit 1
printf 'installed\tabc1234\n'
printf 'latest\t1.0.999\tfff9999\n'
printf 'behind\t2\nahead\t0\n'
printf 'commit\tfff9999\t2026-12-08T09:00:00Z\tSettings: themes and About\n'
printf 'commit\teee8888\t2026-12-07T09:00:00Z\tThe update banner\n'
EOF
chmod +x "$GHOSTTY_DOCK_UPDATE_SCRIPT"
cat >"$GHOSTTY_DOCK_JOURNALCTL" <<JEOF
#!/usr/bin/env bash
echo "2026-12-10T10:00:00+0000 thehost-pc ghostty-dock[1]: opened $HOME/proj for $(id -un) on $(id -un)-laptop"
JEOF
chmod +x "$GHOSTTY_DOCK_JOURNALCTL"

# A unique instance (lib.sh's dock_launch is not one), so its actions are
# on the bus.
function launch() {
    export GDK_BACKEND=x11 LIBGL_ALWAYS_SOFTWARE=1
    # 8>&-: the app and its terminals must not inherit the GUI lock (vendor/.gui.lock).
    "$DOCK_BIN" --gtk-single-instance=true >>"$DOCK_TMP/app.log" 2>&1 8>&- &
    DOCK_PID=$!
}

function app_id() {
    gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus \
        --method org.freedesktop.DBus.ListNames 2>/dev/null |
        grep -o "consulting\.cloudscale\.ghosttydock[a-z-]*" | head -1
}

# act <action> <string>: activates app.<action> with a string parameter.
function act() {
    local id obj arg
    id=$(app_id)
    [ -n "$id" ] || { echo "      (the app is not on the bus)"; return 1; }
    obj="/$(echo "$id" | tr '.-' '/_')"
    arg=$(printf '%s' "$2" | sed "s/'/\\\\'/g; s/\t/\\\\t/g")
    gdbus call --session --dest "$id" --object-path "$obj" --method org.gtk.Actions.Activate \
        "$1" "[<'$arg'>]" "{}" >/dev/null
}

# wait_json <file> <secs> <jq expr>
function wait_json() {
    local file=$1 secs=$2 expr=$3 i
    for ((i = 0; i < secs * 5; i++)); do
        [ -s "$file" ] && jq -e "$expr" "$file" >/dev/null 2>&1 && return 0
        sleep 0.2
    done
    return 1
}

function check_json() {
    local name=$1 file=$2 secs=$3 expr=$4
    if wait_json "$file" "$secs" "$expr"; then
        ok "$name"
    else
        fail "$name"
        echo "      wanted: $expr"
        jq -c . "$file" 2>/dev/null | cut -c1-600 | sed 's/^/      got: /'
    fi
}

function check_file() {
    local name=$1 file=$2 secs=$3 pattern=$4 i
    for ((i = 0; i < secs * 5; i++)); do
        grep -qE -- "$pattern" "$file" 2>/dev/null && { ok "$name"; return; }
        sleep 0.2
    done
    fail "$name"
    echo "      wanted /$pattern/ in $file:"
    sed 's/^/      | /' "$file" 2>/dev/null | head -8
}

function mode_of() { stat -c %a "$1" 2>/dev/null; }

# The colour of one pixel of the screen, as rrggbb.
function pixel() {
    import -window root "$DOCK_TMP/px.png" &&
        convert "$DOCK_TMP/px.png" -crop "1x1+$1+$2" -depth 8 txt:- | grep -o '#[0-9A-Fa-f]\{6\}' | head -1 | tr -d '#' | tr 'A-F' 'a-f'
}

# A point well inside the terminal: the window's lower right, clear of the sidebar.
function terminal_point() {
    local geo x y w h
    geo=$(xdotool getwindowgeometry --shell "$WID" 2>/dev/null) || return 1
    eval "$geo"
    x=$((X + WIDTH - 40))
    y=$((Y + HEIGHT - 40))
    echo "$x $y"
}

function close_settings() {
    local sw
    sw=$(xdotool search --name "^Ghostty Dock Settings$" 2>/dev/null | head -1)
    [ -n "$sw" ] || return 0
    xdotool windowactivate --sync "$sw" 2>/dev/null || xdotool windowfocus "$sw"
    sleep 0.3
    xdotool key Escape
    wait_json "$DBG" 5 '.window.open == false'
}

# 1. Launch: the sidebar follows the config's theme; Ghostty's tab bar hides.
launch
WID=$(dock_wait_window 30) || { fail "the window opens"; cat "$DOCK_TMP/app.log"; finish; exit 1; }
ok "the window opens"
check_json "the debug file is written" "$DBG" 15 '.window != null'
check_json "with no theme picked, the sidebar follows the Ghostty config's (Dracula)" "$DBG" 10 \
    '.theme.selected == "" and .theme.config == "Dracula" and .theme.sidebar == "Dracula"'
check_json "Ghostty's tab bar is hidden while the sidebar shows" "$DBG" 5 '.tab_bar_hidden == true'
check_json "the version is stamped (1.0.<commits>)" "$DBG" 5 '.about.version | test("^1\\.0\\.[0-9]+$")'

# 2. Ctrl+, opens Settings (Ghostty's open_config, sent to Settings).
xdotool windowactivate --sync "$WID" 2>/dev/null || xdotool windowfocus "$WID"
sleep 1
xdotool key ctrl+comma
check_json "Ctrl+, opens Settings" "$DBG" 10 '.window.open == true'
if xdotool search --name "^Ghostty Dock Settings$" >/dev/null 2>&1; then ok "its window is called Ghostty Dock Settings"; else fail "its window is called Ghostty Dock Settings"; fi
check_json "Settings has the six tabs and About, in the Mac's order (Logs before About)" "$DBG" 5 \
    '[.window.pages[] | select(. == "settings.sidebar" or . == "settings.theme" or . == "settings.notifications" or . == "settings.shortcuts" or . == "settings.app" or . == "settings.logs" or . == "about.page")] == ["settings.sidebar","settings.theme","settings.notifications","settings.shortcuts","settings.app","settings.logs","about.page"]'
act dock-settings sidebar
check_json "app.dock-settings sidebar shows the Sidebar page" "$DBG" 5 '.window.page == "settings.sidebar"'
sleep 1
dock_shot settings-sidebar

# 3. Settings persist to settings.json.
act dock-setting $'dock.showCost\tfalse'
check_json "Show what each session has cost: off is saved" "$SETTINGS" 5 '.["dock.showCost"] == false'
act dock-setting $'dock.order\turgency'
check_json "Sort: Needs you first is saved" "$SETTINGS" 5 '.["dock.order"] == "urgency"'
act dock-setting $'dock.budget.sessionWarn\t50'
check_json "a spend alert amount is saved" "$SETTINGS" 5 '.["dock.budget.sessionWarn"] == 50'
act dock-setting $'dock.notifyFinished\tfalse'
check_json "Notify me when a session finishes: off is saved" "$SETTINGS" 5 '.["dock.notifyFinished"] == false'
[ "$(mode_of "$SETTINGS")" = 600 ] && ok "settings.json is 0600" || fail "settings.json is 0600 ($(mode_of "$SETTINGS"))"

# 4. Also show Ghostty's tab bar.
act dock-setting $'dock.showTabBar\ttrue'
check_json "Also show Ghostty's tab bar: the tab bar is back" "$DBG" 5 '.tab_bar_hidden == false'
check_json "...and saved" "$SETTINGS" 5 '.["dock.showTabBar"] == true'
act dock-setting $'dock.showTabBar\tfalse'
check_json "...and off again" "$DBG" 5 '.tab_bar_hidden == true'

# 5. The options file (permissions skipped, keep awake, Remote Control) and open at login.
act dock-setting $'CLAUDE_PANEL_CAFFEINATE\tfalse'
check_file "keep awake: off is CLAUDE_PANEL_CAFFEINATE=false in claude-panel/options" "$OPTIONS" 5 '^CLAUDE_PANEL_CAFFEINATE=false$'
act dock-setting $'CLAUDE_PANEL_BYPASS_PERMISSIONS\ttrue'
check_file "permissions skipped (off by default): on is saved there too" "$OPTIONS" 5 '^CLAUDE_PANEL_BYPASS_PERMISSIONS=true$'
act dock-setting $'CLAUDE_PANEL_BYPASS_PERMISSIONS\tfalse'
check_file "...and off again" "$OPTIONS" 5 '^CLAUDE_PANEL_BYPASS_PERMISSIONS=false$'
act dock-setting $'CLAUDE_PANEL_REMOTE_CONTROL\trepo'
check_file "Remote Control per repo is saved there" "$OPTIONS" 5 '^CLAUDE_PANEL_REMOTE_CONTROL=repo$'
act dock-setting $'CLAUDE_PANEL_CAFFEINATE\ttrue'
check_file "keep awake back on replaces its line" "$OPTIONS" 5 '^CLAUDE_PANEL_CAFFEINATE=true$'
[ "$(grep -c '^CLAUDE_PANEL_CAFFEINATE=' "$OPTIONS")" = 1 ] && ok "...with one line for it" || fail "...with one line for it"
AUTOSTART="$XDG_CONFIG_HOME/autostart/consulting.cloudscale.ghosttydock.desktop"
act dock-setting $'autostart\ttrue'
check_file "Open at login writes an XDG autostart entry for this app" "$AUTOSTART" 5 "^Exec=\"$(readlink -f "$DOCK_BIN")\""
act dock-setting $'autostart\tfalse'
sleep 1
[ ! -e "$AUTOSTART" ] && ok "...and turning it off removes it" || fail "...and turning it off removes it"

# 6. A theme: theme.conf, the sidebar, the terminal.
act dock-settings theme
check_json "app.dock-settings theme shows the Theme page" "$DBG" 5 '.window.page == "settings.theme"'
check_json "the tab Settings was on is remembered" "$SETTINGS" 5 '.["dock.settingsTab"] == "theme"'
act dock-setting $'dock.theme\tNord'
check_file "picking Nord writes theme.conf" "$THEME_CONF" 5 '^theme = Nord$'
check_json "...saves dock.theme" "$SETTINGS" 5 '.["dock.theme"] == "Nord"'
check_json "...and the sidebar takes its colours" "$DBG" 5 '.theme.sidebar == "Nord" and .theme.base == "#2e3440"'
[ "$(mode_of "$THEME_CONF")" = 600 ] && ok "theme.conf is 0600" || fail "theme.conf is 0600 ($(mode_of "$THEME_CONF"))"
grep -q Nord "$XDG_CONFIG_HOME/ghostty/config" && fail "the Ghostty config is left alone" || ok "the Ghostty config is left alone"
sleep 1
dock_shot settings-theme
close_settings
sleep 1.5
read -r PX PY < <(terminal_point)
BG=$(pixel "$PX" "$PY")
[ "$BG" = 2e3440 ] && ok "the terminal turns Nord (#$BG)" || fail "the terminal turns Nord (got #$BG at $PX,$PY)"

# 7. The update banner and About.
check_json "the update check finds 1.0.999" "$DBG" 15 '.about.available == true and .about.latest == "1.0.999" and .about.changes == 2'
check_json "the banner shows at the top of the sidebar" "$DBG" 5 '.about.banner == true'
sleep 1
dock_shot settings-banner
act dock-settings about
check_json "app.dock-settings about shows About" "$DBG" 5 '.window.page == "about.page" and .window.open == true'
sleep 1
dock_shot settings-about
act dock-settings shortcuts
check_json "the Shortcuts page" "$DBG" 5 '.window.page == "settings.shortcuts"'
sleep 0.5
dock_shot settings-shortcuts
act dock-settings app
check_json "the App page" "$DBG" 5 '.window.page == "settings.app"'
sleep 0.5
dock_shot settings-app

# 8. A restart keeps it all: the theme is loaded with the config.
kill "$DOCK_PID" 2>/dev/null
for _ in $(seq 50); do kill -0 "$DOCK_PID" 2>/dev/null || break; sleep 0.2; done
kill -9 "$DOCK_PID" 2>/dev/null
rm -f "$DBG"
launch
WID=$(dock_wait_window 30) || { fail "the window opens again"; tail -20 "$DOCK_TMP/app.log"; finish; exit 1; }
ok "the window opens again"
check_json "after a restart the settings are still there" "$SETTINGS" 5 \
    '.["dock.showCost"] == false and .["dock.order"] == "urgency" and .["dock.theme"] == "Nord"'
check_json "...and the sidebar is still Nord" "$DBG" 15 '.theme.sidebar == "Nord"'
sleep 2
read -r PX PY < <(terminal_point)
BG=$(pixel "$PX" "$PY")
[ "$BG" = 2e3440 ] && ok "...and so is the terminal: theme.conf is loaded with the config (#$BG)" || fail "the terminal is Nord after a restart (got #$BG)"
dock_shot settings-restarted

# 9. Back to the config's theme.
act dock-setting $'dock.theme\t'
check_json "following the config again empties dock.theme" "$SETTINGS" 5 '.["dock.theme"] == ""'
[ ! -s "$THEME_CONF" ] && ok "...and theme.conf" || fail "...and theme.conf ($(cat "$THEME_CONF"))"
check_json "...and the sidebar is Dracula again" "$DBG" 5 '.theme.sidebar == "Dracula"'

# 10. Appearance: Light and Dark pick the side's theme; a pick by hand moves it.
act dock-setting $'dock.appearance\tlight'
check_json "Appearance Light is saved" "$SETTINGS" 5 '.["dock.appearance"] == "light"'
check_json "...and goes to a light theme (Dracula has no light partner: Catppuccin Latte)" "$DBG" 10 \
    '.theme.appearance == "light" and .theme.selected == "Catppuccin Latte" and .theme.sidebar == "Catppuccin Latte"'
check_file "...written to theme.conf" "$THEME_CONF" 5 '^theme = Catppuccin Latte$'
check_json "...and the app's own windows are light" "$DBG" 5 '.theme.app_dark == false'
act dock-setting $'dock.appearance\tdark'
check_json "Dark goes to the light theme's partner (Catppuccin Mocha)" "$DBG" 10 \
    '.theme.selected == "Catppuccin Mocha" and .theme.app_dark == true'
act dock-setting $'dock.theme.dark\tNord'
check_json "a Dark theme picked for the dark side is used and remembered" "$DBG" 10 \
    '.theme.selected == "Nord" and .theme.dark == "Nord"'
act dock-setting $'dock.theme\tGruvbox Light'
check_json "picking a light theme by hand sets Appearance to Light and remembers it" "$DBG" 10 \
    '.theme.appearance == "light" and .theme.light == "Gruvbox Light" and .theme.selected == "Gruvbox Light"'
act dock-setting $'dock.appearance\tdark'
check_json "...and Dark again brings Nord back" "$DBG" 10 '.theme.selected == "Nord"'
act dock-settings theme
sleep 1
dock_shot settings-appearance
act dock-setting $'dock.appearance\ttheme'
act dock-setting $'dock.theme\t'
check_json "As the theme is, following the config again" "$DBG" 10 \
    '.theme.appearance == "theme" and .theme.selected == "" and .theme.sidebar == "Dracula"'

# 11. Shortcuts: new keys, saved and in effect at once.
function sidebar_visible() { jq -r '.windows[0].visible' "$GHOSTTY_DOCK_DEBUG_DUMP" 2>/dev/null; }
function press_in_window() {
    xdotool windowactivate --sync "$WID" 2>/dev/null || xdotool windowfocus "$WID"
    sleep 0.5
    xdotool key "$1"
}
act dock-settings shortcuts
check_json "the Shortcuts page lists the sidebar's keys" "$DBG" 5 '.shortcuts["toggle-sidebar"] == ["<Ctrl><Shift>s"]'
act dock-setting $'shortcut.toggle-sidebar\t<Ctrl><Alt>b'
check_json "new keys for Show or hide the sidebar are saved in settings.json" "$SETTINGS" 5 \
    '.["dock.shortcuts"]["toggle-sidebar"] == "<Ctrl><Alt>b"'
check_json "...and are in effect" "$DBG" 5 '.shortcuts["toggle-sidebar"] == ["<Ctrl><Alt>b"]'
sleep 0.5
dock_shot settings-shortcuts-changed
close_settings
check_json "the sidebar shows" "$GHOSTTY_DOCK_DEBUG_DUMP" 5 '.windows[0].visible == true'
press_in_window ctrl+alt+b
check_json "Ctrl+Alt+B now hides the sidebar" "$GHOSTTY_DOCK_DEBUG_DUMP" 5 '.windows[0].visible == false'
press_in_window ctrl+alt+b
check_json "...and shows it again" "$GHOSTTY_DOCK_DEBUG_DUMP" 5 '.windows[0].visible == true'
press_in_window ctrl+shift+s
sleep 1.5
[ "$(sidebar_visible)" = true ] && ok "its old keys (Ctrl+Shift+S) no longer do" || fail "its old keys (Ctrl+Shift+S) no longer do"
act dock-setting $'shortcut.restart-session\t<Ctrl><Alt>b'
check_json "keys another shortcut had move to the new one" "$SETTINGS" 5 \
    '.["dock.shortcuts"]["restart-session"] == "<Ctrl><Alt>b" and .["dock.shortcuts"]["toggle-sidebar"] == ""'
check_json "...and the page says which lost them" "$DBG" 5 \
    '(.shortcut_note | test("Show or hide the sidebar.*no keys now")) and .shortcuts["toggle-sidebar"] == []'
act dock-setting $'shortcut.toggle-sidebar\t<Ctrl>p'
check_json "a terminal key (Ctrl+P) is refused, and says why" "$DBG" 5 \
    '(.shortcut_note | test("terminal.s own key")) and .shortcuts["toggle-sidebar"] == []'
act dock-setting $'shortcut.toggle-sidebar\t<Ctrl><Shift>v'
check_json "so is Ghostty's paste" "$DBG" 5 '(.shortcut_note | test("paste")) and .shortcuts["toggle-sidebar"] == []'
act dock-setting $'shortcut.goto-last-session\t<Ctrl><Alt>9'
check_json "Go to the last session (Alt+9) has a recorder and takes new keys, as ⌘9 can on the Mac" "$SETTINGS" 5 \
    '.["dock.shortcuts"]["goto-last-session"] == "<Ctrl><Alt>9"'
act dock-setting $'shortcut.goto-session-3\t<Ctrl><Alt>3'
sleep 0.5
check_json "...while Alt+1–8 stay fixed (no recorder)" "$SETTINGS" 5 '.["dock.shortcuts"] | has("goto-session-3") | not'
act dock-setting $'shortcut.previous-session\t<Ctrl><Alt>p'
check_json "Previous session takes new keys" "$SETTINGS" 5 '.["dock.shortcuts"]["previous-session"] == "<Ctrl><Alt>p"'
act dock-setting $'shortcut.previous-session\t<Ctrl><Shift>Tab'
check_json "...and back on Ctrl+Shift+Tab it is unchanged again (both its accels, no override)" "$DBG" 5 \
    '(.shortcuts["previous-session"] | length) == 2'
check_json "...nothing kept for it in settings.json" "$SETTINGS" 5 '.["dock.shortcuts"] | has("previous-session") | not'
act dock-setting $'shortcuts.resetAll\t1'
check_json "Reset All puts every key back" "$DBG" 5 \
    '.shortcuts["toggle-sidebar"] == ["<Ctrl><Shift>s"] and .shortcuts["restart-session"] == ["<Ctrl><Shift>r"]'
check_json "...and leaves nothing in settings.json" "$SETTINGS" 5 'has("dock.shortcuts") | not'
close_settings
press_in_window ctrl+shift+s
check_json "Ctrl+Shift+S hides the sidebar again" "$GHOSTTY_DOCK_DEBUG_DUMP" 5 '.windows[0].visible == false'
press_in_window ctrl+shift+s
check_json "...and shows it" "$GHOSTTY_DOCK_DEBUG_DUMP" 5 '.windows[0].visible == true'

# 12. Logs: Save Logs makes a zip, names and paths taken out unless asked.
ME=$(id -un)
printf 'update from %s/proj by %s\n' "$HOME" "$ME" >"$GHOSTTY_DOCK_STATE/update.log"
printf 'a crash in %s/.local\n' "$HOME" >"$GHOSTTY_DOCK_STATE/crashes.log"
echo '{}' >"$GHOSTTY_DOCK_STATE/not-a-log.json"
act dock-settings logs
check_json "app.dock-settings logs shows Logs" "$DBG" 5 '.window.page == "settings.logs"'
check_json "Report on GitHub… is hidden with no issue page set" "$DBG" 5 '.logs.report == false'
sleep 1
dock_shot settings-logs
ZIP="$DOCK_TMP/out/logs.zip"
mkdir -p "$DOCK_TMP/out"
act dock-save-logs "$ZIP"
check_json "Save Logs writes the zip" "$DBG" 15 ".logs.saved == \"$ZIP\""
[ "$(mode_of "$ZIP")" = 600 ] && ok "...0600" || fail "...0600 ($(mode_of "$ZIP"))"
function zip_names() { python3 -I -c 'import sys,zipfile; print("\n".join(sorted(zipfile.ZipFile(sys.argv[1]).namelist())))' "$1"; }
function zip_cat() { python3 -I -c 'import sys,zipfile; sys.stdout.write(zipfile.ZipFile(sys.argv[1]).read(sys.argv[2]).decode())' "$1" "$2"; }
NAMES=$(zip_names "$ZIP" | tr '\n' ' ')
# (stalls.log may be there too: the stall watch writes it under load.)
[[ "$NAMES" == *"ghostty-dock-logs/app.log ghostty-dock-logs/crashes.log "*"ghostty-dock-logs/update.log ghostty-dock-logs/version.txt "* &&
    "$NAMES" != *not-a-log* ]] &&
    ok "...with the logs, the app's journal and the version (not other files)" || fail "...with the logs, the journal and the version (got: $NAMES)"
UPD=$(zip_cat "$ZIP" ghostty-dock-logs/update.log)
[ "$UPD" = "update from ~/proj by user" ] && ok "the home folder and user name are taken out" || fail "names taken out (got: $UPD)"
APPLOG=$(zip_cat "$ZIP" ghostty-dock-logs/app.log)
[[ "$APPLOG" == *"opened ~/proj for user on user-laptop"* ]] && ok "...from the journal too, inside words as well" || fail "...from the journal too (got: $APPLOG)"
[[ "$APPLOG" == "2026-12-10T10:00:00+0000 ghostty-dock[1]: "* && "$APPLOG" != *thehost-pc* ]] &&
    ok "...and the journal's host name is left out" || fail "...and the journal's host name is left out (got: $APPLOG)"
python3 -I -c 'import sys,zipfile; z=zipfile.ZipFile(sys.argv[1]); sys.exit(any(sys.argv[2].encode() in z.read(n) for n in z.namelist()))' "$ZIP" "$HOME" &&
    ok "no entry names the home folder" || fail "no entry names the home folder"
[[ "$(zip_cat "$ZIP" ghostty-dock-logs/version.txt)" == "Ghostty Dock "* ]] && ok "version.txt says which build" || fail "version.txt says which build"
act dock-setting $'logs.includePrivate\ttrue'
act dock-save-logs "$DOCK_TMP/out/logs-private.zip"
check_json "with Include names and paths on, it saves again" "$DBG" 15 ".logs.saved == \"$DOCK_TMP/out/logs-private.zip\" and .logs.include_private == true"
[ "$(zip_cat "$DOCK_TMP/out/logs-private.zip" ghostty-dock-logs/update.log)" = "update from $HOME/proj by $ME" ] &&
    ok "...and keeps the names" || fail "...and keeps the names"
[[ "$(zip_cat "$DOCK_TMP/out/logs-private.zip" ghostty-dock-logs/app.log)" != *thehost-pc* ]] &&
    ok "...but never the host name" || fail "...but never the host name"

# 13. Updates: a mirror saved to update.conf, checked at once.
UPDATE_CONF="$HOME/.config/ghostty-dock/update.conf"
printf 'mode = download\n' >"$UPDATE_CONF"
act dock-setting $'updates.url\thttps://mirror.example.com/dock'
check_file "a mirror is saved to ~/.config/ghostty-dock/update.conf" "$UPDATE_CONF" 5 '^url = https://mirror.example.com/dock$'
grep -q '^mode = download$' "$UPDATE_CONF" && ok "...keeping its other lines" || fail "...keeping its other lines"
[ "$(mode_of "$UPDATE_CONF")" = 600 ] && ok "...0600" || fail "...0600 ($(mode_of "$UPDATE_CONF"))"
check_json "...and says so" "$DBG" 5 '.logs.update_note == "Updates come from https://mirror.example.com/dock." and .logs.mirror == true'
act dock-setting $'updates.url\thttp://insecure.example.com'
check_json "an http:// address is refused" "$DBG" 5 '.logs.update_note | test("^Use s3://")'
grep -q '^url = https://mirror.example.com/dock$' "$UPDATE_CONF" && ok "...and the file is left as it was" || fail "...and the file is left as it was"
act dock-setting $'updates.url\tgithub'
check_json "GitHub again" "$DBG" 5 '.logs.update_note == "Updates come from GitHub." and .logs.mirror == false'
grep -q '^url' "$UPDATE_CONF" && fail "...takes the url line out" || ok "...takes the url line out"
act dock-setting $'updates.url\ts3://acme-tools/dock'
check_file "an s3:// mirror is saved" "$UPDATE_CONF" 5 '^url = s3://acme-tools/dock$'
UPDATE_SOURCE=$(source "$DOCK_ROOT/scripts/update-config.sh" && dock_update_config && dock_update_source_name)
[ "$UPDATE_SOURCE" = s3://acme-tools/dock ] && ok "scripts/update-config.sh reads it" || fail "scripts/update-config.sh reads it (got $UPDATE_SOURCE)"

if grep -qiE "panic|segmentation|critical" "$DOCK_TMP/app.log"; then
    fail "no panics or criticals in the log"
    grep -iE "panic|segmentation|critical" "$DOCK_TMP/app.log" | head -5 | sed 's/^/      /'
else
    ok "no panics or criticals in the log"
fi

kill "$DOCK_PID" 2>/dev/null
for _ in $(seq 50); do kill -0 "$DOCK_PID" 2>/dev/null || break; sleep 0.2; done
kill -9 "$DOCK_PID" 2>/dev/null

# 14. An organisation's update.conf (/etc/ghostty-dock/update.conf) wins and is shown read-only.
export DOCK_MANAGED_CONF="$DOCK_TMP/managed.conf"
printf 'url = https://dock.acme.example/mirror\n' >"$DOCK_MANAGED_CONF"
rm -f "$DBG"
launch
WID=$(dock_wait_window 30) || { fail "the window opens with a managed update.conf"; finish; exit 1; }
act dock-settings logs
check_json "the managed update source is shown, read-only" "$DBG" 15 \
    '.window.page == "settings.logs" and .logs.managed == "https://dock.acme.example/mirror" and .logs.mirror == false'
UPDATE_SOURCE=$(source "$DOCK_ROOT/scripts/update-config.sh" && dock_update_config && echo "$(dock_update_source_name) $DOCK_UPDATE_MANAGED")
[ "$UPDATE_SOURCE" = "https://dock.acme.example/mirror true" ] && ok "...and wins in scripts/update-config.sh" || fail "...and wins in update-config.sh (got $UPDATE_SOURCE)"
sleep 1
dock_shot settings-logs-managed
kill "$DOCK_PID" 2>/dev/null
for _ in $(seq 50); do kill -0 "$DOCK_PID" 2>/dev/null || break; sleep 0.2; done
kill -9 "$DOCK_PID" 2>/dev/null
finish
