#!/usr/bin/env bash

# Installs Ghostty Dock on Linux (install.sh runs this on Linux):
#
#   ~/.local/share/ghostty-dock      the app tree: bin/ghostty (Ghostty with the
#                                    session sidebar), bin/ghostty-dock-hold,
#                                    share/, version.env
#   ~/.local/bin                     ghostty-dock, ghostty-dock-open, the hook and
#                                    the other scripts (bin/)
#   ~/.claude/settings.json          the Claude Code hooks, exactly as on the Mac
#   ~/.local/share/applications/consulting.cloudscale.ghosttydock.desktop
#   ~/.local/share/icons/hicolor/*/apps/consulting.cloudscale.ghosttydock.png
#   ~/.local/share/dbus-1/services, ~/.local/share/systemd/user
#                                    so the launcher and notifications can start it
#   GNOME custom keybinding          Ctrl+Alt+J: ghostty-dock focus --next
#                                    (skipped quietly off GNOME)
#
# The app is built from this clone (scripts/linux/build.sh), or copied from a
# ready-built tree: --app-tree DIR, or app/ beside install.sh in a release.
# --uninstall removes all of it, the login item and the Chromium profile of
# the browser tools too, and stops detached tabs; it asks (or --purge says
# yes) before removing the pasted-image cache and get.sh's source tree. The
# Mac's LaunchAgent, Finder Quick Actions
# and "One Dock icon" (macos-hidden) have no Linux counterpart and are skipped.

LINUX_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
# The Mac installer's shared parts: hooks, browser tools, the prompt theme,
# the Claude login check and the messages. Sourcing runs nothing.
# shellcheck source=../../install.sh
source "$LINUX_ROOT/install.sh"
ROOT="$LINUX_ROOT"
SCRIPT_NAME="install.sh"

DATA_DIR="${XDG_DATA_HOME:-$HOME/.local/share}"
APP_DIR="$DATA_DIR/ghostty-dock"
APP_ID="consulting.cloudscale.ghosttydock"
DESKTOP_DIR="$DATA_DIR/applications"
ICON_SIZES=(64 128 256 512)
DBUS_DIR="$DATA_DIR/dbus-1/services"
UNIT_DIR="$DATA_DIR/systemd/user"
KB_SCHEMA="org.gnome.settings-daemon.plugins.media-keys"
# The same entry the app keeps in step with Settings > "Ctrl+Alt+J jumps to the
# next session" (dock_settings.zig syncJumpHotkey), so there is only ever one.
KB_PATH="/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/ghostty-dock-jump/"
KB_BINDING="<Control><Alt>j"
SCRIPTS=(ghostty-dock ghostty-dock-open ghostty-dock-hook ghostty-dock-context ghostty-dock-browser-mcp
    ghostty-dock-browse ghostty-dock-rc-titles ghostty-dock-screen-gate)
NEEDS=(jq python3)
BUILD_NEEDS=(git curl tar xz python3 pkg-config msgfmt xmllint cc)
APT_LINE="sudo apt install jq python3 git curl tar xz-utils pkg-config gettext libxml2-utils build-essential \
python3-gi python3-venv gir1.2-gtk-4.0 gir1.2-adw-1 libgtk-4-dev libadwaita-1-dev libwebkitgtk-6.0-dev \
libgtk4-layer-shell-dev libfontconfig-dev libglib2.0-bin xdg-utils"

function linux_usage() {
    cat <<EOM

Installs (or removes) Ghostty Dock on Linux.

usage: ${SCRIPT_NAME} [options]

options:
    --skip-app        Install scripts, hooks and the launcher only; do not build the app
    --app-tree DIR    Install this ready-built tree (with bin/ghostty) instead of building
    --no-build        Install vendor/ghostty/zig-out as it is, without building again
    --uninstall       Remove the app, scripts, hooks, launcher, keybinding, login item and
                      browser profile, and stop detached tabs
    --purge           With --uninstall: also remove the image cache and get.sh's source tree
                      without asking
    -h|--help         Show this help message

Installs into $APP_DIR (the app), $BIN_DIR (scripts) and
$DATA_DIR/applications (the launcher).

dependencies: ${NEEDS[*]} (and to build: ${BUILD_NEEDS[*]}, GTK 4.14, libadwaita 1.5)
    $APT_LINE

EOM
    exit 1
}

function linux_main() {
    local skip_app=false uninstall=false purge=false no_build=false tree="${GHOSTTY_DOCK_APP_TREE:-}"
    while [ $# -gt 0 ]; do
        case "$1" in
        --skip-app) skip_app=true ;;
        --uninstall) uninstall=true ;;
        --purge) purge=true ;;
        --no-build) no_build=true ;;
        --app-tree)
            [ -n "${2:-}" ] || linux_usage
            tree="$2"
            shift
            ;;
        -h | --help) linux_usage ;;
        *)
            echo "Error: Unknown option '$1'" >&2
            linux_usage
            ;;
        esac
        shift
    done

    if $uninstall; then
        linux_uninstall "$purge"
        return
    fi
    check_needs "${NEEDS[@]}" || exit 1

    print_step 1 4 "Scripts into $BIN_DIR"
    linux_install_scripts || exit 1
    print_step 2 4 "Claude Code hooks in $SETTINGS, browser tools"
    install_hooks || exit 1
    install_browser_tools
    install_prompt_theme
    if $skip_app; then
        print_warning "skipped the app (--skip-app)"
    else
        if [ -z "$tree" ] && [ -x "$ROOT/app/bin/ghostty" ]; then
            tree="$ROOT/app" # a release carries it ready-built
        fi
        if [ -n "$tree" ]; then
            print_step 3 4 "Install the app from $tree"
        else
            print_step 3 4 "Build and install the app"
            tree="$ROOT/vendor/ghostty/zig-out"
            if ! $no_build; then
                check_build_needs || exit 1
                bash "$ROOT/scripts/linux/build.sh" || { print_error "the build failed (see above)"; exit 1; }
            fi
        fi
        install_app_tree "$tree" || exit 1
    fi
    print_step 4 4 "Launcher, icon and keybinding"
    install_launcher || exit 1
    install_keybinding
    echo "  - Skipped on Linux: the LaunchAgent, Finder Quick Actions and the one-Dock-icon setting (macOS only)."
    if ! $skip_app; then
        print_success "Ghostty Dock is installed: open it from your apps (Ghostty Dock) or run $APP_DIR/bin/ghostty"
    fi
    check_claude_login
}

# Missing tools: names them and prints the apt line.
function check_needs() {
    local cmd missing=()
    for cmd in "$@"; do
        command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
    done
    [ ${#missing[@]} -eq 0 ] && return 0
    print_error "missing: ${missing[*]}. On Ubuntu or Debian:"
    echo "    $APT_LINE" >&2
    return 1
}

function check_build_needs() {
    check_needs "${BUILD_NEEDS[@]}" || return 1
    if ! pkg-config --atleast-version=4.14 gtk4 2>/dev/null || ! pkg-config --atleast-version=1.5 libadwaita-1 2>/dev/null; then
        print_error "building needs GTK 4.14 and libadwaita 1.5 or newer (Ubuntu 24.04 has them):"
        echo "    $APT_LINE" >&2
        return 1
    fi
}

function linux_install_scripts() {
    mkdir -p "$BIN_DIR" || return 1
    local f
    for f in "${SCRIPTS[@]}"; do
        install -m 0755 "$ROOT/bin/$f" "$BIN_DIR/$f" || { print_error "could not install $f"; return 1; }
    done
    install -m 0755 "$ROOT/scripts/move-to-dock.sh" "$BIN_DIR/ghostty-dock-move" ||
        { print_error "could not install ghostty-dock-move"; return 1; }
    install -m 0755 "$ROOT/scripts/restart-dock.sh" "$BIN_DIR/ghostty-dock-restart" ||
        { print_error "could not install ghostty-dock-restart"; return 1; }
    print_success "${SCRIPTS[*]}, ghostty-dock-move, ghostty-dock-restart"
    case ":$PATH:" in
    *":$BIN_DIR:"*) ;;
    *) print_warning "$BIN_DIR is not on your PATH: add it in ~/.profile" ;;
    esac
}

# version.env for update.sh and release.sh: the Mac's Info.plist keys.
function version_env() {
    local count sha
    if [ ! -e "$ROOT/.git" ] && [ -f "$ROOT/source.env" ]; then
        count=$(sed -n 's/^count=\([0-9]*\)$/\1/p' "$ROOT/source.env")
        sha=$(sed -n 's/^commit=\([0-9a-f]*\)$/\1/p' "$ROOT/source.env")
    elif [ -e "$ROOT/.git" ]; then
        count=$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null)
        sha=$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null)
        [ -n "$sha" ] && [ -n "$(git -C "$ROOT" status --porcelain -- . ':!vendor' 2>/dev/null)" ] && sha="$sha+"
    fi
    printf 'version=1.0.%s\ncommit=%s\nsource=%s\nbuilt=%s\n' "${count:-0}" "${sha:-unknown}" "$ROOT" \
        "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
}

# Copies the tree into $APP_DIR (staged, then swapped in), points its
# D-Bus and systemd files at the new place, and adds the holder.
function install_app_tree() {
    local tree
    tree=$(cd "$1" 2>/dev/null && pwd) || { print_error "no app tree at $1"; return 1; }
    [ -x "$tree/bin/ghostty" ] || { print_error "$tree has no bin/ghostty"; return 1; }
    local stage="$APP_DIR.new.$$"
    rm -rf "$stage" && mkdir -p "$stage" || return 1
    cp -a "$tree/bin" "$stage/" && { [ ! -d "$tree/share" ] || cp -a "$tree/share" "$stage/"; } &&
        { [ ! -d "$tree/lib" ] || cp -a "$tree/lib" "$stage/"; } ||
        { rm -rf "$stage"; print_error "could not copy $tree"; return 1; }
    # Build output names the build folder in its launch files (a release's,
    # @APP@: scripts/release.sh).
    local f
    while IFS= read -r f; do
        # Ghostty 1.4 writes a bare "ghostty" (found on PATH: maybe a stock
        # Ghostty, maybe none): this install's, by its full path.
        sed -i -E -e "s|$(sed_escape "$tree/")|$(sed_escape "$APP_DIR/")|g" -e "s|@APP@/|$(sed_escape "$APP_DIR/")|g" \
            -e "s#^(Exec|ExecStart)=ghostty( |\$)#\\1=$(sed_escape "$APP_DIR")/bin/ghostty\\2#" "$f"
    done < <(find "$stage/share/applications" "$stage/share/dbus-1" "$stage/share/systemd" -type f 2>/dev/null)
    if [ -f "$tree/version.env" ]; then
        cp "$tree/version.env" "$stage/version.env"
    else
        version_env >"$stage/version.env"
    fi
    install_hold "$tree" "$stage" || true
    chmod 0755 "$stage"
    if [ -d "$APP_DIR" ]; then
        rm -rf "$APP_DIR.old" && mv "$APP_DIR" "$APP_DIR.old" || { rm -rf "$stage"; return 1; }
    fi
    mkdir -p "$(dirname "$APP_DIR")" && mv "$stage" "$APP_DIR" || {
        [ -d "$APP_DIR.old" ] && mv "$APP_DIR.old" "$APP_DIR"
        print_error "could not install into $APP_DIR"
        return 1
    }
    # A running app keeps its (deleted) files open; nothing else needs them.
    rm -rf "$APP_DIR.old"
    print_success "app: $APP_DIR/bin/ghostty ($(sed -n 's/^version=//p' "$APP_DIR/version.env"))"
}

# The holder every tab can run in (hold/): ready-built in the tree, or
# compiled here when the source builds on Linux.
function install_hold() {
    local tree="$1" stage="$2"
    [ -x "$stage/bin/ghostty-dock-hold" ] && return 0
    [ -f "$ROOT/hold/ghostty-dock-hold.c" ] && command -v cc >/dev/null 2>&1 || return 1
    if cc -O2 -o "$stage/bin/ghostty-dock-hold" "$ROOT/hold/ghostty-dock-hold.c" 2>/dev/null; then
        print_success "ghostty-dock-hold (tabs outlive the app)"
        return 0
    fi
    rm -f "$stage/bin/ghostty-dock-hold"
    print_warning "ghostty-dock-hold does not build on Linux yet: tabs end when the app quits"
    return 1
}

# The PNG icon at each size: from Resources/AppIcon.icns (its PNG chunks),
# else docs/icon.png.
function write_icon() {
    local size="$1" out="$2"
    python3 - "$ROOT/Resources/AppIcon.icns" "$size" "$out" <<'PY' 2>/dev/null && return 0
import struct, sys
src, size, out = sys.argv[1], int(sys.argv[2]), sys.argv[3]
# ICNS chunk types holding PNGs, by pixel size.
types = {16: [b"icp4"], 32: [b"icp5", b"ic11"], 64: [b"icp6", b"ic12"], 128: [b"ic07"],
         256: [b"ic08", b"ic13"], 512: [b"ic09", b"ic14"], 1024: [b"ic10"]}
d = open(src, "rb").read()
if d[:4] != b"icns":
    sys.exit(1)
i, found = 8, {}
while i + 8 <= len(d):
    t, n = struct.unpack(">4sI", d[i:i + 8])
    if n < 8:
        break
    if d[i + 8:i + 16] == b"\x89PNG\r\n\x1a\n":
        found[t] = d[i + 8:i + n]
    i += n
for t in types.get(size, []):
    if t in found:
        open(out, "wb").write(found[t])
        sys.exit(0)
sys.exit(1)
PY
    [ "$size" = 256 ] && [ -f "$ROOT/docs/icon.png" ] && cp "$ROOT/docs/icon.png" "$out"
}

# The launcher, its icon, and the D-Bus / systemd files that let the
# launcher, a notification's buttons and ghostty-dock-open start the app.
function install_launcher() {
    # A Debug build's app id ends in -debug: the launcher is named after
    # the id the installed app has, so GNOME ties its window to it.
    local id="$APP_ID"
    if [ ! -f "$APP_DIR/share/dbus-1/services/$APP_ID.service" ] &&
        [ -f "$APP_DIR/share/dbus-1/services/$APP_ID-debug.service" ]; then
        id="$APP_ID-debug"
    fi
    local desktop="$DESKTOP_DIR/$id.desktop"
    mkdir -p "$DESKTOP_DIR" || return 1
    rm -f "$DESKTOP_DIR/$APP_ID.desktop" "$DESKTOP_DIR/$APP_ID-debug.desktop"
    sed -e '/^# /d' -e "s|@APP@|$(sed_escape "$APP_DIR")|g" -e "s|@BIN@|$(sed_escape "$BIN_DIR")|g" \
        -e "s|^StartupWMClass=.*|StartupWMClass=$id|" \
        "$ROOT/linux/ghostty-dock.desktop" >"$desktop.tmp" && mv -f "$desktop.tmp" "$desktop" ||
        { print_error "could not write $desktop"; return 1; }
    local size dir icons=0
    for size in "${ICON_SIZES[@]}"; do
        dir="$DATA_DIR/icons/hicolor/${size}x${size}/apps"
        mkdir -p "$dir" && write_icon "$size" "$dir/$APP_ID.png" && icons=$((icons + 1))
    done
    [ "$icons" -gt 0 ] || print_warning "no icon written"
    # The launcher names the icon by its file too: an icon-theme.cache left
    # in ~/.local/share/icons/hicolor by another app hides new icons from
    # GNOME (a gear in the app grid) until the cache is rebuilt.
    local own_icon="$APP_DIR/share/icons/$APP_ID.png"
    if mkdir -p "$(dirname "$own_icon")" && write_icon 512 "$own_icon"; then
        sed -i "s|^Icon=.*|Icon=$(sed_escape "$own_icon")|" "$desktop"
    fi
    local f
    if [ -d "$APP_DIR/share/dbus-1/services" ]; then
        mkdir -p "$DBUS_DIR" || return 1
        for f in "$APP_DIR"/share/dbus-1/services/consulting.cloudscale.ghosttydock*.service; do
            [ -f "$f" ] && cp "$f" "$DBUS_DIR/"
        done
    fi
    if [ -d "$APP_DIR/share/systemd/user" ]; then
        mkdir -p "$UNIT_DIR" || return 1
        for f in "$APP_DIR"/share/systemd/user/app-consulting.cloudscale.ghosttydock*.service; do
            [ -f "$f" ] && cp "$f" "$UNIT_DIR/"
        done
        command -v systemctl >/dev/null 2>&1 && timeout 10 systemctl --user daemon-reload >/dev/null 2>&1
    fi
    command -v update-desktop-database >/dev/null 2>&1 &&
        update-desktop-database -q "$DESKTOP_DIR" >/dev/null 2>&1
    # A cache that is there is rebuilt (with the new icons in it); none is
    # made where there was none.
    if command -v gtk-update-icon-cache >/dev/null 2>&1 && { [ -f "$DATA_DIR/icons/hicolor/index.theme" ] ||
        [ -f "$DATA_DIR/icons/hicolor/icon-theme.cache" ]; }; then
        gtk-update-icon-cache -q -f -t "$DATA_DIR/icons/hicolor" >/dev/null 2>&1
    fi
    print_success "launcher: $desktop"
}

# GNOME only: gsettings with the media-keys schema, and a GNOME desktop (or
# none named, as over ssh).
function gnome_keys_available() {
    command -v gsettings >/dev/null 2>&1 || return 1
    case "${XDG_CURRENT_DESKTOP:-GNOME}" in *GNOME* | *Unity* | *ubuntu*) ;; *) return 1 ;; esac
    gsettings list-schemas 2>/dev/null | grep -qx "$KB_SCHEMA"
}

# Prints the custom-keybindings list $1 with path $3 added (add) or taken out (remove).
function keybinding_list() {
    python3 - "$1" "$2" "$3" <<'PY'
import ast, sys
text, op, path = sys.argv[1].strip(), sys.argv[2], sys.argv[3]
if text.startswith("@as"):
    text = text[3:].strip()
try:
    items = [str(x) for x in ast.literal_eval(text)]
except (ValueError, SyntaxError):
    items = []
items = [x for x in items if x != path]
if op == "add":
    items.append(path)
print("[" + ", ".join("'" + x.replace("\\", "\\\\").replace("'", "\\'") + "'" for x in items) + "]")
PY
}

# $1 made safe for either side of a sed s|...|...| command.
function sed_escape() {
    printf '%s' "$1" | sed -e 's/[][\\|&.*^$/]/\\&/g'
}

# A GVariant string literal.
function gv_string() {
    local s="${1//\\/\\\\}"
    s=${s//\'/\\\'}
    printf "'%s'" "$s"
}

function install_keybinding() {
    gnome_keys_available || return 0
    local list new cmd settings
    # Turned off in Settings: leave it off.
    settings="${XDG_CONFIG_HOME:-$HOME/.config}/ghostty-dock/settings.json"
    [ -r "$settings" ] && [ "$(jq -r '.jumpHotKey == false' "$settings" 2>/dev/null)" = true ] && return 0
    list=$(gsettings get "$KB_SCHEMA" custom-keybindings 2>/dev/null) || return 0
    new=$(keybinding_list "$list" add "$KB_PATH") || return 0
    cmd="$(printf '%q' "$BIN_DIR/ghostty-dock") focus --next"
    if gsettings set "$KB_SCHEMA" custom-keybindings "$new" 2>/dev/null &&
        gsettings set "$KB_SCHEMA.custom-keybinding:$KB_PATH" name "$(gv_string "Ghostty Dock: next session that needs you")" 2>/dev/null &&
        gsettings set "$KB_SCHEMA.custom-keybinding:$KB_PATH" command "$(gv_string "$cmd")" 2>/dev/null &&
        gsettings set "$KB_SCHEMA.custom-keybinding:$KB_PATH" binding "$(gv_string "$KB_BINDING")" 2>/dev/null; then
        print_success "keybinding: Ctrl+Alt+J goes to the next waiting session (GNOME Settings > Keyboard > Custom Shortcuts)"
    else
        print_warning "could not add the Ctrl+Alt+J keybinding (gsettings refused)"
    fi
}

function remove_keybinding() {
    gnome_keys_available || return 0
    local list new k
    list=$(gsettings get "$KB_SCHEMA" custom-keybindings 2>/dev/null) || return 0
    case "$list" in *"$KB_PATH"*) ;; *) return 0 ;; esac
    new=$(keybinding_list "$list" remove "$KB_PATH") || return 0
    gsettings set "$KB_SCHEMA" custom-keybindings "$new" 2>/dev/null
    for k in name command binding; do
        gsettings reset "$KB_SCHEMA.custom-keybinding:$KB_PATH" "$k" 2>/dev/null
    done
    return 0
}

# Yes when $1 (--purge) is true; else asks on a terminal; else no.
function ask_remove() {
    local purge="$1" what="$2" reply
    $purge && return 0
    [ -t 0 ] || return 1
    read -r -p "  Remove $what? [y/N] " reply || return 1
    [[ $reply =~ ^[Yy] ]]
}

function linux_uninstall() {
    local purge="${1:-false}" f kept=()
    local state="${GHOSTTY_DOCK_STATE:-$HOME/.local/state/ghostty-dock}"
    local cache="${XDG_CACHE_HOME:-$HOME/.cache}/ghostty-dock"
    local src="$DATA_DIR/ghostty-dock-src"
    # Tabs no window shows any more (their holders and scopes) end now, while
    # the holder is still installed; a running app's own tabs end when you
    # quit it.
    [ -x "$APP_DIR/bin/ghostty-dock-hold" ] &&
        timeout 20 "$APP_DIR/bin/ghostty-dock-hold" kill-detached >/dev/null 2>&1
    rm -rf "$APP_DIR" "$APP_DIR.old" "$APP_DIR".new.*
    for f in "${SCRIPTS[@]}" ghostty-dock-move ghostty-dock-restart; do
        rm -f "$BIN_DIR/$f"
    done
    rm -f "$DESKTOP_DIR/$APP_ID.desktop" "$DESKTOP_DIR/$APP_ID-debug.desktop" "$DBUS_DIR/$APP_ID.service" "$DBUS_DIR/$APP_ID-debug.service" \
        "$UNIT_DIR/app-$APP_ID.service" "$UNIT_DIR/app-$APP_ID-debug.service"
    # Settings > Open at login (dock/autostart.zig): it would start a
    # deleted app at every login.
    rm -f "${XDG_CONFIG_HOME:-$HOME/.config}/autostart/$APP_ID.desktop"
    for f in "$DATA_DIR"/icons/hicolor/*/apps/"$APP_ID".png; do
        [ -f "$f" ] && rm -f "$f"
    done
    command -v update-desktop-database >/dev/null 2>&1 &&
        update-desktop-database -q "$DESKTOP_DIR" >/dev/null 2>&1
    command -v systemctl >/dev/null 2>&1 && timeout 10 systemctl --user daemon-reload >/dev/null 2>&1
    remove_keybinding
    command -v claude >/dev/null 2>&1 && claude mcp remove --scope user "$MCP_NAME" >/dev/null 2>&1
    remove_hooks
    # Events left with no hooks at all go too, so a settings.json that had
    # none is as it was.
    if [ -f "$SETTINGS" ] && jq -e . "$SETTINGS" >/dev/null 2>&1; then
        jq 'if .hooks then .hooks |= with_entries(select(.value != [])) else . end
            | if .hooks == {} then del(.hooks) else . end
            | if .env == {} then del(.env) else . end' "$SETTINGS" >"$SETTINGS.ghostty-dock.tmp" &&
            mv -f "$SETTINGS.ghostty-dock.tmp" "$SETTINGS"
    fi
    rm -f "$HOME/.claude/themes/ghostty-dock-light.json" "$HOME/.claude/themes/ghostty-dock-dark.json"
    # The browser tools' Chromium profile (bin/ghostty-dock-browser-mcp):
    # its cookies and signed-in sessions.
    rm -rf "${XDG_STATE_HOME:-$HOME/.local/state}/ghostty-dock/chromium" "$HOME/snap/chromium/common/ghostty-dock-browser"
    print_success "removed the app, scripts, hooks, launcher, keybinding, login item and browser profile (a running Ghostty Dock keeps going until you quit it)"
    if [ -d "$cache" ]; then
        if ask_remove "$purge" "the pasted-image cache ($cache)"; then
            rm -rf "$cache" && print_success "removed $cache"
        else
            kept+=("$cache (pasted images)")
        fi
    fi
    if [ -d "$src" ]; then
        if ask_remove "$purge" "get.sh's source tree and build cache ($src)"; then
            rm -rf "$src" "$src.new" && print_success "removed $src"
        else
            kept+=("$src (get.sh's source tree and build cache)")
        fi
    fi
    kept+=("$state (session history and logs)" "${XDG_CONFIG_HOME:-$HOME/.config}/ghostty-dock (settings)")
    echo "  - Kept (remove by hand; --uninstall --purge also removes the image cache and source tree):"
    for f in "${kept[@]}"; do echo "      $f"; done
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    linux_main "$@"
    exit 0
fi
