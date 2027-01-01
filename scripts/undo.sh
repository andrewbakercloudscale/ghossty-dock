#!/usr/bin/env bash

# Undo: puts every Claude Code session back the way it was before Ghostty
# Dock, one stock Ghostty app per session, each with its own Dock icon.
#
# Sessions come from the snapshot that move-to-dock.sh and restart-dock.sh
# write before they stop anything (sessions-snapshot.tsv), plus the session
# ids in their logs. Each one not already running is reopened with
# `claude --resume <id>` and its original flags, in the folder its
# transcript records. Nothing running is stopped.
#
# Then: Ghostty shows in the Dock and Cmd-Tab again (macos-hidden removed),
# the Finder Quick Actions are restored from their backups, and
# ghostty-dock-open goes back to opening stock Ghostty.
#
# On Linux each session reopens in stock Ghostty (a ghostty on PATH that is
# not Ghostty Dock's), else gnome-terminal, else x-terminal-emulator, under
# systemd-inhibit rather than caffeinate. There is no Dock icon or Quick
# Action to restore there.

DEPENDENCIES=(jq perl open)
SCRIPT_NAME=$(basename "$0")
STATE_DIR="$HOME/.local/state/ghostty-dock"
SNAPSHOT="$STATE_DIR/sessions-snapshot.tsv"
BACKUP_DIR="$STATE_DIR/backup"
GHOSTTY_APP="/Applications/Ghostty.app"
GHOSTTY_CONFIG="$HOME/.config/ghostty/config"
SERVICES="$HOME/Library/Services"
DISABLED_MARK="$STATE_DIR/disabled"
LINUX=false
[ "$(uname -s)" = Linux ] && LINUX=true && DEPENDENCIES=(jq)


# "caffeinate -i " to keep the Mac awake while a session runs, as the
# launcher does, unless CLAUDE_PANEL_CAFFEINATE is off in
# ~/.config/claude-panel/options (Settings → App in Ghostty Dock);
# "caffeinate -di " when CLAUDE_PANEL_KEEP_SCREEN_ON is on, so the screen
# stays on too.
function awake() {
    local opt="" screen="" line
    [ -f "$HOME/.config/claude-panel/options" ] &&
        while IFS= read -r line || [ -n "$line" ]; do
            [[ "$line" == CLAUDE_PANEL_CAFFEINATE=* ]] && opt="${line#*=}"
            [[ "$line" == CLAUDE_PANEL_KEEP_SCREEN_ON=* ]] && screen="${line#*=}"
        done <"$HOME/.config/claude-panel/options"
    opt="${opt//[\"\' ]/}"
    screen="${screen//[\"\' ]/}"
    case "$opt" in [Ff][Aa][Ll][Ss][Ee]|0|[Nn][Oo]|[Oo][Ff][Ff]) return ;; esac
    if $LINUX; then
        # systemd-inhibit holds idle and sleep off while claude runs, where
        # this session may take the lock (else nothing).
        command -v systemd-inhibit >/dev/null 2>&1 &&
            timeout 5 systemd-inhibit --what=idle:sleep --who=ghostty-dock --why=check true >/dev/null 2>&1 &&
            printf "systemd-inhibit --what=idle:sleep --who='Ghostty Dock' --why='A Claude Code session is running' "
        return
    fi
    case "$screen" in [Tt][Rr][Uu][Ee]|1|[Yy][Ee][Ss]|[Oo][Nn]) printf 'caffeinate -di ' ;; *) printf 'caffeinate -i ' ;; esac
}

# " --debug=<bridge> --debug-file <log>" so a resumed session records why
# Remote Control fails to connect (the reason only reaches the debug log).
# Bridge lines only; GHOSTTY_DOCK_RC_DEBUG=0 turns it off.
function rcdebug() {
    [ "${GHOSTTY_DOCK_RC_DEBUG:-1}" = 0 ] && return 0
    printf ' --debug=bridge,bridge:init,bridge:api,bridge:session,bridge:repl,bridge:shutdown,remote-bridge --debug-file %s' \
        "$HOME/.local/state/ghostty-dock/rc-debug/$1.log"
}

function usage() {
    cat <<EOM

Puts Claude Code sessions back into separate stock Ghostty apps and undoes
Ghostty Dock's changes to Ghostty, Finder and the opener.

usage: ${SCRIPT_NAME} [options] [session-id ...]

options:
    --list           Only list the sessions it would reopen
    --sessions-only  Reopen sessions; leave settings and Quick Actions alone
    -h|--help        Show this help message

With session ids, reopens just those.

dependencies: ${DEPENDENCIES[@]}

EOM
    exit 1
}

# Prints "<session id>\t<flags>" for every session Ghostty Dock has moved,
# newest entry per id last.
function known_sessions() {
    {
        [ -f "$SNAPSHOT" ] && cut -f1,3 "$SNAPSHOT"
        cat "$STATE_DIR"/*.log 2>/dev/null |
            sed -nE 's/.*claude --resume ([0-9a-f-]{36}) ?([^)]*)\).*/\1\t\2/p'
    } | awk -F'\t' '{ flags[$1] = $2; if (!($1 in seen)) { seen[$1] = 1; order[++n] = $1 } }
        END { for (i = 1; i <= n; i++) print order[i] "\t" flags[order[i]] }'
}

function transcript_of() {
    find "$HOME/.claude/projects" -maxdepth 2 -name "$1.jsonl" 2>/dev/null | head -1
}

function cwd_of() {
    local file
    file=$(transcript_of "$1")
    [ -n "$file" ] && jq -r 'select(.cwd != null) | .cwd' "$file" 2>/dev/null | tail -1
}

# Running under its id, or as `claude --continue` in its folder.
function running() {
    local sid="$1"
    local cwd="$2"
    pgrep -f -- "claude .*$sid" >/dev/null && return 0
    local pid
    for pid in $(pgrep -f -- 'claude .*--continue'); do
        if $LINUX; then
            [ "$(readlink "/proc/$pid/cwd" 2>/dev/null)" = "$cwd" ] && return 0
            continue
        fi
        [ "$(lsof -a -p "$pid" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p')" = "$cwd" ] && return 0
    done
    return 1
}

function reopen() {
    local sid="$1"
    local flags="$2"
    local list="$3"
    local cwd
    cwd=$(cwd_of "$sid")
    if [ -z "$cwd" ] || [ ! -d "$cwd" ]; then
        print_warning "$sid: no transcript or folder found, skipped"
        return
    fi
    local name
    name=$(basename "$cwd")
    if running "$sid" "$cwd"; then
        print_success "$name: already running"
        return
    fi
    local cmd="$(awake)claude$(rcdebug "$sid") --resume $sid $flags"
    if $list; then
        echo "  $name: $cmd"
        return
    fi
    if $LINUX; then
        local how
        how=$(linux_reopen "$cwd" "/usr/bin/env $(shell_quote "PATH=$(command_path)") $cmd") || {
            print_error "$name: no terminal started (install Ghostty or gnome-terminal)"
            return
        }
        print_success "$name: reopened in $how"
        sleep 1
        return
    fi
    # One --command argument: with -e, Ghostty also opened "/bin/zsh" as a tab.
    open -na "$GHOSTTY_APP" --args --window-save-state=never --quit-after-last-window-closed=true \
        --working-directory="$cwd" --command="/usr/bin/env $(shell_quote "PATH=$(command_path)") $cmd" || {
        print_error "$name: Ghostty did not start"
        return
    }
    print_success "$name: reopened in its own Ghostty"
    sleep 1
}

# Linux: runs command $2 in folder $1 in a terminal of its own; prints which.
function linux_reopen() {
    local cwd="$1" cmd="$2" g argv=()
    g=$(command -v ghostty 2>/dev/null)
    case "$(readlink -f "$g" 2>/dev/null)" in */ghostty-dock/*) g="" ;; esac
    if [ -n "$g" ]; then
        argv=("$g" --gtk-single-instance=false --window-save-state=never --quit-after-last-window-closed=true
            --working-directory="$cwd" --command="$cmd")
        echo "its own Ghostty"
    elif command -v gnome-terminal >/dev/null 2>&1; then
        argv=(gnome-terminal --working-directory="$cwd" -- /bin/sh -c "$cmd")
        echo "gnome-terminal"
    elif command -v x-terminal-emulator >/dev/null 2>&1; then
        argv=(x-terminal-emulator -e /bin/sh -c "$cmd")
        echo "x-terminal-emulator"
    else
        return 1
    fi
    (cd "$cwd" && setsid -f "${argv[@]}" </dev/null >/dev/null 2>&1)
}

function unhide_ghostty() {
    [ -f "$GHOSTTY_CONFIG" ] || return
    if grep -q '^macos-hidden = always' "$GHOSTTY_CONFIG"; then
        perl -0pi -e 's/\n?# ghostty-dock: one Dock icon[^\n]*\nmacos-hidden = always\n//' "$GHOSTTY_CONFIG"
        pkill -USR2 -f "^$GHOSTTY_APP/Contents/MacOS/ghostty" 2>/dev/null
        print_success "Ghostty is back in the Dock and Cmd-Tab"
    fi
}

function restore_quick_actions() {
    local backup name
    for backup in "$BACKUP_DIR"/*.workflow.document.wflow; do
        [ -f "$backup" ] || continue
        name=$(basename "$backup" .document.wflow)
        [ -d "$SERVICES/$name/Contents" ] || continue
        cp "$backup" "$SERVICES/$name/Contents/document.wflow" && print_success "Quick Action restored: ${name%.workflow}"
    done
}

# Ghostty runs --command under a bare login shell (--noprofile --norc), and
# the app may have been started from Finder with PATH=/usr/bin:/bin, so the
# command carries a PATH that finds claude.
function command_path() {
    local dir out=""
    local IFS=:
    for dir in "$HOME/.local/bin" /opt/homebrew/bin /usr/local/bin $PATH; do
        case ":$out:" in *":$dir:"*) ;; *) out="${out:+$out:}$dir" ;; esac
    done
    echo "$out"
}

function shell_quote() {
    printf "'%s'" "${1//\'/\'\\\'\'}"
}

function main() {
    # Sessions we start must not inherit a Claude Code parent marker
    # (CLAUDE_CODE_CHILD_SESSION turns off their transcript saving), nor the
    # Ghostty Dock ids of the tab this runs in (its row would be overwritten).
    unset CLAUDECODE CLAUDE_PID GHOSTTY_DOCK_SURFACE DOCK_TAB_ID $(compgen -e | grep "^CLAUDE_CODE_")
    local list=false
    local sessions_only=false
    local only=()
    while [ "$1" != "" ]; do
        case $1 in
        --list) list=true ;;
        --sessions-only) sessions_only=true ;;
        -h | --help) usage ;;
        -*)
            echo "Error: Unknown option '$1'" >&2
            usage
            ;;
        *) only+=("$1") ;;
        esac
        shift
    done
    exit_on_missing_tools "${DEPENDENCIES[@]}"

    local sessions
    sessions=$(known_sessions)
    if [ "${#only[@]}" -gt 0 ]; then
        sessions=$(grep -F -f <(printf '%s\n' "${only[@]}") <<<"$sessions")
        local sid
        for sid in "${only[@]}"; do
            grep -q "^$sid" <<<"$sessions" || sessions+=$'\n'"$sid"$'\t'"--dangerously-skip-permissions"
        done
    fi
    [ -z "$sessions" ] && print_warning "no sessions recorded"

    echo "Sessions:"
    local sid flags
    while IFS=$'\t' read -r sid flags; do
        [ -n "$sid" ] && reopen "$sid" "$flags" "$list"
    done <<<"$sessions"
    if $list || $sessions_only; then
        return
    fi

    echo "Settings:"
    if $LINUX; then
        print_success "nothing to unhide on Linux (no Dock icon setting or Quick Actions)"
        mkdir -p "$STATE_DIR" && touch "$DISABLED_MARK"
        print_success "ghostty-dock-open opens stock Ghostty or gnome-terminal again (delete $DISABLED_MARK to undo)"
        return
    fi
    unhide_ghostty
    restore_quick_actions
    mkdir -p "$STATE_DIR" && touch "$DISABLED_MARK"
    print_success "ghostty-dock-open opens stock Ghostty again (delete $DISABLED_MARK to undo)"
}

function print_success() {
    echo -e "  \033[0;32m✓\033[0m $1"
}

function print_warning() {
    echo -e "  \033[1;33m!\033[0m $1"
}

function print_error() {
    echo -e "  \033[0;31m✗\033[0m $1" >&2
}

function exit_on_missing_tools() {
    local tool
    for tool in "$@"; do
        command -v "$tool" >/dev/null 2>&1 || { echo "Error: '$tool' is required" >&2; exit 1; }
    done
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
    exit 0
fi
