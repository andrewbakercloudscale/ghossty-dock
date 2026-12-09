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
# a restart; the banner and About show. Screenshots:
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
check_json "Settings has the five tabs and About, in order" "$DBG" 5 \
    '[.window.pages[] | select(. == "settings.sidebar" or . == "settings.theme" or . == "settings.notifications" or . == "settings.shortcuts" or . == "settings.app" or . == "about.page")] == ["settings.sidebar","settings.theme","settings.notifications","settings.shortcuts","settings.app","about.page"]'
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
act dock-setting $'CLAUDE_PANEL_BYPASS_PERMISSIONS\tfalse'
check_file "permissions skipped: off is saved there too" "$OPTIONS" 5 '^CLAUDE_PANEL_BYPASS_PERMISSIONS=false$'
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

if grep -qiE "panic|segmentation|critical" "$DOCK_TMP/app.log"; then
    fail "no panics or criticals in the log"
    grep -iE "panic|segmentation|critical" "$DOCK_TMP/app.log" | head -5 | sed 's/^/      /'
else
    ok "no panics or criticals in the log"
fi

kill "$DOCK_PID" 2>/dev/null
for _ in $(seq 50); do kill -0 "$DOCK_PID" 2>/dev/null || break; sleep 0.2; done
kill -9 "$DOCK_PID" 2>/dev/null
finish
