#!/usr/bin/env bash

# Moves Claude Code sessions between their own stock Ghostty apps and tabs of
# Ghostty Dock. Docking stops claude once its transcript has been quiet for a
# while, closes that Ghostty, and reopens `claude --resume <id>` with the same
# flags (so --remote-control keeps its name) as a Ghostty Dock tab. Undocking
# does the same the other way, into a Ghostty of its own. Restarting resumes
# a docked session in a fresh Ghostty Dock tab.
#
# A session that is busy is waited for, never interrupted. Run it detached
# (--detach) when the calling session is one of those being moved.

# Without basename and dirname: the app runs this every few seconds.
SCRIPT_NAME=${0##*/}
SELF="$(cd "$([[ "$0" == */* ]] && echo "${0%/*}" || echo .)" && pwd)/$SCRIPT_NAME"
STATE_DIR="$HOME/.local/state/ghostty-dock"
LOG="$STATE_DIR/move-to-dock.log"
# One "<job>.pid" per move running: all, g<ghostty pid>, u<session id> or
# r<session id>.
LOCK_DIR="$STATE_DIR/moving"
OPENER="$HOME/.local/bin/ghostty-dock-open"
GHOSTTY_APP="/Applications/Ghostty.app"
GHOSTTY_BIN="$GHOSTTY_APP/Contents/MacOS/ghostty"
DOCK_APP="$HOME/Applications/Ghostty Dock.app"
[ -d "$DOCK_APP" ] || [ ! -d "/Applications/Ghostty Dock.app" ] || DOCK_APP="/Applications/Ghostty Dock.app"
DOCK_DIR="$DOCK_APP/Contents/MacOS"
DOCK_BIN="$DOCK_DIR/Ghostty Dock"
QUIET_SECS=60
# --now: move at once, interrupting a busy session.
NOW=false
REMOTE_NAME=""
GIVE_UP_SECS=$((12 * 3600))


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

Moves Claude Code sessions between separate Ghostty apps and Ghostty Dock tabs.

usage: ${SCRIPT_NAME} [options]

options:
    --pid <pid>        Dock only the session in this Ghostty app (default: all)
    --undock <id>      Move this session out of Ghostty Dock into its own Ghostty
    --shells <pid>     Dock this stock Ghostty with only shells in it: once
                       what its tabs run has finished, open a shell tab here
                       in each tab's folder and quit it
    --restart <id>     Stop this Ghostty Dock session and resume it in a new tab
    --remote-name <n>  With --restart: resume with --remote-control <n>
    --now              Do not wait for a busy session to go quiet (interrupts it)
    --detach           Run in the background and return at once
    --dry-run          Only list what would move
    --status           Print "<sessions left to dock> <1 if docking all, else 0>"
    --list             Print a line per session outside Ghostty Dock:
                       "window<TAB>pid<TAB>busy<TAB>moving<TAB>name<TAB>cwd",
                       "undocking<TAB>id" per session being undocked and
                       "restarting<TAB>id" per session being restarted and
                       "shell<TAB>pid<TAB>tabs<TAB>programs<TAB>moving" per
                       stock Ghostty with no Claude Code session (programs:
                       what its tabs run, comma separated, empty when idle)
    -h|--help          Show this help message

EOM
    exit 1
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

function log() {
    echo "$(date '+%H:%M:%S') $*" | tee -a "$LOG"
}

# Prints "<claude pid>" for the claude running under a Ghostty pid; with
# "all", every one (Ghostty Dock has many).
function claude_under() {
    local root="$1"
    local all=0
    [ "$2" = "all" ] && all=1
    ps -axo pid=,ppid=,command= | awk -v root="$root" -v all="$all" '
        { parent[$1] = $2; cmd[$1] = $0 }
        END {
            for (p in cmd) {
                if (cmd[p] !~ /^ *[0-9]+ +[0-9]+ +[^ ]*claude .*--(session-id|resume|continue)( |$)/) continue
                q = p
                while (q > 1) { q = parent[q]; if (q == root) { print p; if (!all) exit; break } }
            }
        }'
}

function transcript_for() {
    local cwd="$1"
    local sid="$2"
    echo "$HOME/.claude/projects/$(sed 's/[^A-Za-z0-9]/-/g' <<<"$cwd")/$sid.jsonl"
}

function quiet_for() {
    local file="$1"
    [ -f "$file" ] || { echo 999999; return; }
    echo $(($(date +%s) - $(stat -f %m "$file")))
}

# Prints a claude pid's flags, shell-quoted from its real arguments, without
# --resume/--session-id <id> or --continue: ps joins them with spaces, so a
# quoted `--remote-control "aws lambda to eks"` came back as the name "aws"
# and a first prompt of "lambda to eks". Prints nothing if it cannot tell.
function claude_flags() {
    /usr/bin/python3 - "$1" 2>/dev/null <<'PY'
import ctypes, shlex, struct, sys
libc = ctypes.CDLL(None)
mib = (ctypes.c_int * 3)(1, 49, int(sys.argv[1]))  # CTL_KERN, KERN_PROCARGS2
size = ctypes.c_size_t(0)
libc.sysctl(mib, 3, None, ctypes.byref(size), None, 0)
buf = ctypes.create_string_buffer(size.value)
if libc.sysctl(mib, 3, buf, ctypes.byref(size), None, 0) != 0:
    sys.exit(1)
raw = buf.raw[:size.value]
argc = struct.unpack("i", raw[:4])[0]
rest = raw[4:]
i = rest.index(b"\0")
while rest[i] == 0:
    i += 1
args = [a.decode("utf-8", "replace") for a in rest[i:].split(b"\0")[:argc]][1:]
# Also without the Remote Control debug flags rcdebug adds: they are added
# afresh at each resume, so carried over they piled up, four deep.
out, n = [], 0
while n < len(args):
    a = args[n]
    if a in ("--resume", "--session-id", "-r"):
        n += 2
    elif a == "--debug-file" and n + 1 < len(args) and "/ghostty-dock/rc-debug/" in args[n + 1]:
        n += 2
    elif a in ("--continue", "-c") or a.startswith("--debug=bridge"):
        n += 1
    else:
        out.append(a)
        n += 1
print(shlex.join(out))
PY
}

# Flags with --dangerously-skip-permissions added when
# CLAUDE_PANEL_BYPASS_PERMISSIONS is on in ~/.config/claude-panel/options (off
# without a line) and the flags pick no mode of their own. A
# session started some other way otherwise came back asking, or in auto mode.
function with_bypass() {
    local flags="$1" opt
    opt=$(grep -E '^CLAUDE_PANEL_BYPASS_PERMISSIONS=' "$HOME/.config/claude-panel/options" 2>/dev/null | tail -1)
    opt=$(printf '%s' "${opt#*=}" | tr -d "\"' " | tr '[:upper:]' '[:lower:]')
    # Off unless turned on (2026-12-22): no line is off.
    case "$opt" in true|1|yes|on) ;; *) echo "$flags"; return ;; esac
    if grep -qE -- '(^| )(--dangerously-skip-permissions|--permission-mode)( |=|$)' <<<"$flags"; then
        echo "$flags"
    else
        echo "--dangerously-skip-permissions${flags:+ $flags}"
    fi
}

# Flags with --remote-control <folder name> added when the folder wants it:
# CLAUDE_PANEL_REMOTE_CONTROL true (always), or repo and the folder is "on" in
# remote-repos.tsv.
function with_remote() {
    local cwd="$1" flags="$2" opt
    opt=$(grep -E '^CLAUDE_PANEL_REMOTE_CONTROL=' "$HOME/.config/claude-panel/options" 2>/dev/null | tail -1)
    opt=$(printf '%s' "${opt#*=}" | tr -d "\"' " | tr '[:upper:]' '[:lower:]')
    case "$opt" in
        false|0|no|off) echo "$flags"; return ;;
        repo) awk -F'\t' -v d="$cwd" '$1 == "on" && $2 == d { f = 1 } END { exit !f }' \
                "$HOME/.local/state/ghostty-dock/remote-repos.tsv" 2>/dev/null || { echo "$flags"; return; } ;;
    esac
    local name="${cwd##*/}"
    if [ -z "$name" ] || grep -qE -- '(^| )--(remote-control|rc)( |=|$)' <<<"$flags"; then
        echo "$flags"
    else
        echo "$flags${flags:+ }--remote-control $(printf '%q' "$name")"
    fi
}

# Prints "<session id>\t<cwd>\t<flags>" for a claude pid.
function session_of() {
    local cpid="$1"
    local args sid flags cwd
    args=$(ps -o command= -p "$cpid")
    cwd=$(lsof -a -p "$cpid" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p')
    if [[ "$args" =~ --continue ]]; then
        # The session --continue picked: the newest transcript for the folder.
        sid=$(basename "$(ls -t "$(dirname "$(transcript_for "$cwd" x)")"/*.jsonl 2>/dev/null | head -1)" .jsonl)
        flags=$(sed -E 's/^[^ ]*claude ?//; s/--continue ?//' <<<"$args")
    else
        sid=$(sed -E 's/.*--(session-id|resume) ([^ ]+).*/\2/' <<<"$args")
        flags=$(sed -E 's/^[^ ]*claude ?//; s/--(session-id|resume) [^ ]+ ?//; s/ ?--debug=bridge[^ ]*//g; s/ ?--debug-file [^ ]*\/ghostty-dock\/rc-debug\/[^ ]*//g' <<<"$args")
    fi
    local quoted
    quoted=$(claude_flags "$cpid") && flags="$quoted"
    printf '%s\t%s\t%s\n' "$sid" "$cwd" "$(with_remote "$cwd" "$(with_bypass "$flags")")"
}

# Moves one session; returns 1 while it is still busy.
function move_one() {
    local gpid="$1"
    local dry="$2"
    local cpid
    cpid=$(claude_under "$gpid")
    if [ -z "$cpid" ]; then
        # A shell, a --continue session (no id to resume) or anything else:
        # never closed, as there is no way to bring it back.
        log "$gpid: no Claude Code session with an id in it, left alone"
        return 0
    fi
    local sid cwd flags
    IFS=$'\t' read -r sid cwd flags <<<"$(session_of "$cpid")"
    if [ -z "$sid" ]; then
        log "$(basename "$cwd"): no session id found, left alone"
        return 0
    fi
    local quiet
    quiet=$(quiet_for "$(transcript_for "$cwd" "$sid")")
    if ! $NOW && [ "$quiet" -lt "$QUIET_SECS" ]; then
        log "$(basename "$cwd"): busy (active ${quiet}s ago), waiting"
        return 1
    fi
    local cmd="$(awake)claude$(rcdebug "$sid") --resume $sid $flags"
    log "$(basename "$cwd"): moving ($cmd)"
    $dry && return 0

    # What scripts/undo.sh reopens if this goes wrong.
    printf '%s\t%s\t%s\n' "$sid" "$cwd" "$flags" >>"$STATE_DIR/sessions-snapshot.tsv"
    kill -TERM "$cpid" 2>/dev/null
    local i
    for ((i = 0; i < 40; i++)); do kill -0 "$cpid" 2>/dev/null || break; sleep 0.25; done
    kill -KILL "$cpid" 2>/dev/null
    kill -TERM "$gpid" 2>/dev/null
    sleep 1
    kill -KILL "$gpid" 2>/dev/null
    "$OPENER" --command "$cmd" "$cwd" >>"$LOG" 2>&1 || log "$(basename "$cwd"): opening the tab failed"
    return 0
}

# Ghostty pids, with the one hosting this script's own session last.
function legacy_pids() {
    local self=""
    local p=$$
    while [ "$p" -gt 1 ]; do
        [ "$(ps -o comm= -p "$p")" = "$GHOSTTY_BIN" ] && self="$p"
        p=$(ps -o ppid= -p "$p" | tr -d ' ')
    done
    [ -n "${MOVE_SELF_PID:-}" ] && self="$MOVE_SELF_PID"
    pgrep -f "^$GHOSTTY_BIN" | grep -vx "${self:-x}"
    [ -n "$self" ] && echo "$self"
}

# Stock Ghostty apps with a Claude Code session in them.
function movable_pids() {
    local gpid
    for gpid in $(pgrep -f "^$GHOSTTY_BIN"); do
        [ -n "$(claude_under "$gpid")" ] && echo "$gpid"
    done
}

# A stock Ghostty's tab count, then what its tabs run in the foreground
# besides their shells, comma separated ("bash x.sh" counts as x.sh).
function shell_info() {
    ps -axo pid=,ppid=,stat=,command= | awk -v root="$1" '
        { pid = $1; parent[pid] = $2; stat[pid] = $3; $1 = $2 = $3 = ""; sub(/^ +/, ""); cmd[pid] = $0 }
        END {
            tabs = 0; progs = ""
            for (p in cmd) if (parent[p] == root) tabs++
            for (p in cmd) {
                if (stat[p] !~ /\+/) continue
                q = p; under = 0
                while (q > 1) { q = parent[q]; if (q == root) { under = 1; break } }
                if (!under) continue
                n = split(cmd[p], w, " ")
                prog = w[1]; sub(/^-/, "", prog); sub(/.*\//, "", prog)
                if (prog ~ /^(login|zsh|bash|sh|fish|tcsh|ksh)$/) {
                    if (n < 2 || w[2] ~ /^-/) continue
                    prog = w[2]; sub(/.*\//, "", prog)
                }
                if (index("," progs ",", "," prog ",")) continue
                progs = progs (progs == "" ? "" : ",") prog
            }
            printf "%d\t%s\n", tabs, progs
        }'
}

# Stock Ghostty apps without a Claude Code session, as --list prints them.
function shell_apps() {
    local gpid moving
    for gpid in $(pgrep -f "^$GHOSTTY_BIN"); do
        [ -n "$(claude_under "$gpid")" ] && continue
        moving=0
        job_running "s$gpid" && moving=1
        printf 'shell\t%s\t%s\t%s\n' "$gpid" "$(shell_info "$gpid")" "$moving"
    done
}

# The folder each tab of a stock Ghostty is in, oldest tab first: its
# shell's current directory, else home.
function shell_folders() {
    local login sh dir
    for login in $(ps -axo pid=,ppid= | awk -v root="$1" '$2 == root { print $1 }' | sort -n); do
        sh=$(ps -axo pid=,ppid= | awk -v p="$login" '$2 == p { print $1; exit }')
        dir=""
        [ -n "$sh" ] && dir=$(lsof -a -d cwd -p "$sh" -Fn 2>/dev/null | sed -n 's/^n//p' | head -1)
        [ -d "$dir" ] || dir="$HOME"
        echo "$dir"
    done
}

# Docks a stock Ghostty with only shells in it: waits for what its tabs run
# to finish (a shell's job can't move without stopping), then opens a shell
# tab here in each tab's folder and quits it.
function dock_shells() {
    local gpid="$1" dry="$2" info progs waited=false
    while :; do
        kill -0 "$gpid" 2>/dev/null || { log "Ghostty $gpid: closed before it docked"; return; }
        [ -n "$(claude_under "$gpid")" ] && { log "Ghostty $gpid: has a Claude Code session now, left it"; return; }
        info=$(shell_info "$gpid")
        progs=$(cut -f2 <<<"$info")
        [ -z "$progs" ] && break
        $dry && { log "Ghostty $gpid: would wait for $progs to finish"; return; }
        $waited || log "Ghostty $gpid: docks when $progs finishes"
        waited=true
        sleep 10
    done
    local folders folder
    folders=$(shell_folders "$gpid")
    if $dry; then
        log "Ghostty $gpid: would open shell tabs in: $(xargs <<<"$folders")"
        return
    fi
    while IFS= read -r folder; do
        "$OPENER" --shell "$folder" >>"$LOG" 2>&1 || { log "Ghostty $gpid: opening a tab in $folder failed, left it open"; return; }
    done <<<"$folders"
    log "Ghostty $gpid: docked $(grep -c . <<<"$folders") shell tab(s)"
    kill -TERM "$gpid" 2>/dev/null
}

function job_running() {
    local f="$LOCK_DIR/$1.pid"
    [ -f "$f" ] && kill -0 "$(cat "$f")" 2>/dev/null
}

function list_sessions() {
    local gpid
    for gpid in $(movable_pids); do
        local sid cwd flags busy=0 moving=0
        IFS=$'\t' read -r sid cwd flags <<<"$(session_of "$(claude_under "$gpid")")"
        [ "$(quiet_for "$(transcript_for "$cwd" "$sid")")" -lt "$QUIET_SECS" ] && busy=1
        { job_running all || job_running "g$gpid"; } && moving=1
        printf 'window\t%s\t%s\t%s\t%s\t%s\n' "$gpid" "$busy" "$moving" "$(basename "$cwd")" "$cwd"
    done
    local f
    for f in "$LOCK_DIR"/u*.pid; do
        [ -f "$f" ] || continue
        local job
        job=$(basename "$f" .pid)
        job_running "$job" && printf 'undocking\t%s\n' "${job#u}"
    done
    for f in "$LOCK_DIR"/r*.pid; do
        [ -f "$f" ] || continue
        local job
        job=$(basename "$f" .pid)
        job_running "$job" && printf 'restarting\t%s\n' "${job#r}"
    done
    shell_apps
}

# The claude in a Ghostty Dock tab running session <id>.
function docked_claude() {
    local sid="$1"
    local roots root cpid
    # The app, and each ghostty-dock-hold: a held tab's claude outlives an
    # app restart under its holder, which is then no longer the app's child.
    # Not pgrep -f: it does not match these paths, which have a space in them.
    # The app's program was "ghostty" before 1.0.321.
    roots=$(ps -axo pid=,command= | awk -v bin="$DOCK_BIN" -v old="$DOCK_DIR/ghostty" -v hold="$DOCK_DIR/ghostty-dock-hold " '
        { pid = $1; $1 = ""; sub(/^ /, ""); sub(/^-/, "") }
        index($0, bin " ") == 1 || $0 == bin || index($0, old " ") == 1 || $0 == old || index($0, hold) == 1 { print pid }')
    for root in $roots; do
        for cpid in $(claude_under "$root" all); do
            [ "$(cut -f1 <<<"$(session_of "$cpid")")" = "$sid" ] && { echo "$cpid"; return; }
        done
    done
}

# Flags with --remote-control <name> in place of any Remote Control flag they
# have: only a launch names a session on the phone.
function with_remote_name() {
    local flags="$1" name="$2"
    [ -z "$name" ] && { echo "$flags"; return; }
    python3 -c '
import shlex, sys
words, out, i = shlex.split(sys.argv[1]), [], 0
while i < len(words):
    w = words[i]
    i += 1
    if w in ("--remote-control", "--rc"):
        if i < len(words) and not words[i].startswith("-"):
            i += 1
    elif not w.startswith(("--remote-control=", "--rc=")):
        out.append(w)
print(" ".join([shlex.quote(w) for w in out] + ["--remote-control", shlex.quote(sys.argv[2])]))
' "$flags" "$name"
}

# Moves session <id> out of Ghostty Dock into a stock Ghostty of its own, or
# with "restart" resumes it in a new Ghostty Dock tab.
function undock() {
    local sid="$1"
    local dry="$2"
    local mode="${3:-undock}"
    local cpid
    cpid=$(docked_claude "$sid")
    [ -n "$cpid" ] || { log "$sid: not running in Ghostty Dock"; return 1; }
    local cwd flags started
    IFS=$'\t' read -r _ cwd flags <<<"$(session_of "$cpid")"
    flags=$(with_remote_name "$flags" "$REMOTE_NAME")
    if [ -n "$REMOTE_NAME" ] && [ ! -f "$(transcript_for "$cwd" "$sid")" ]; then
        # Nothing said yet, so --resume would find nothing to come back to.
        log "$(basename "$cwd"): no transcript yet, left alone"
        return 0
    fi
    started=$(date +%s)
    while ! $NOW && [ "$(quiet_for "$(transcript_for "$cwd" "$sid")")" -lt "$QUIET_SECS" ]; do
        log "$(basename "$cwd"): busy, ${mode}ing once quiet"
        $dry && return 0
        [ $(($(date +%s) - started)) -gt "$GIVE_UP_SECS" ] && { log "$(basename "$cwd"): gave up"; return 1; }
        sleep 20
    done
    local cmd="$(awake)claude$(rcdebug "$sid") --resume $sid $flags"
    log "$(basename "$cwd"): ${mode}ing ($cmd)"
    $dry && return 0
    printf '%s\t%s\t%s\n' "$sid" "$cwd" "$flags" >>"$STATE_DIR/sessions-snapshot.tsv"
    # Its tab closes when claude exits.
    kill -TERM "$cpid" 2>/dev/null
    local i
    for ((i = 0; i < 40; i++)); do kill -0 "$cpid" 2>/dev/null || break; sleep 0.25; done
    kill -KILL "$cpid" 2>/dev/null
    if [ "$mode" = restart ]; then
        "$OPENER" --command "$cmd" "$cwd" >>"$LOG" 2>&1 || log "$(basename "$cwd"): opening the tab failed"
        return
    fi
    # One --command argument: with -e, Ghostty also opens "/bin/zsh" as a tab.
    open -na "$GHOSTTY_APP" --args --window-save-state=never --quit-after-last-window-closed=true \
        --working-directory="$cwd" --command="/usr/bin/env $(shell_quote "PATH=$(command_path)") $cmd" || log "$(basename "$cwd"): Ghostty did not start"
}

function remove_hidden_setting() {
    local cfg="$HOME/.config/ghostty/config"
    [ -f "$cfg" ] || return
    perl -0pi -e 's/\n?# ghostty-dock: one Dock icon[^\n]*\nmacos-hidden = always\n//' "$cfg"
}

# Whether Ghostty Dock would take a new tab, asked before claude is stopped.
# macOS refuses Apple events to a running copy of the app whose files have
# been deleted (-1743), and the opener would then fall back to a separate
# Ghostty: the session leaves the dock. Not running is fine, the opener starts it.
function dock_answers() {
    [ -e "$STATE_DIR/disabled" ] && return 0
    local app='application id "consulting.cloudscale.ghosttydock"'
    [ "$(osascript -e "$app is running" 2>/dev/null)" = "true" ] || return 0
    osascript -e "tell $app to count windows" >/dev/null 2>&1
}

function main() {
    # Sessions we start must not inherit a Claude Code parent marker
    # (CLAUDE_CODE_CHILD_SESSION turns off their transcript saving), nor the
    # Ghostty Dock ids of the tab this runs in (its row would be overwritten).
    unset CLAUDECODE CLAUDE_PID GHOSTTY_DOCK_SURFACE DOCK_TAB_ID
    # Without a grep: the app runs this every few seconds.
    local var
    for var in $(compgen -e); do [[ "$var" == CLAUDE_CODE_* ]] && unset "$var"; done
    local dry=false
    local detach=false
    local only=""
    local undock_id=""
    local restart_id=""
    local shells_pid=""
    local args=()
    while [ "$1" != "" ]; do
        case $1 in
        --detach) detach=true ;;
        --pid)
            shift
            only="$1"
            args+=(--pid "$1")
            ;;
        --undock)
            shift
            undock_id="$1"
            args+=(--undock "$1")
            ;;
        --shells)
            shift
            shells_pid="$1"
            args+=(--shells "$1")
            ;;
        --restart)
            shift
            restart_id="$1"
            args+=(--restart "$1")
            ;;
        --remote-name)
            shift
            REMOTE_NAME="$1"
            args+=(--remote-name "$1")
            ;;
        --now)
            NOW=true
            args+=(--now)
            ;;
        --dry-run)
            dry=true
            args+=(--dry-run)
            ;;
        --status)
            if job_running all; then echo "$(movable_pids | grep -c .) 1"; else echo "$(movable_pids | grep -c .) 0"; fi
            exit 0
            ;;
        --list)
            list_sessions
            exit 0
            ;;
        -h | --help) usage ;;
        *)
            echo "Error: Unknown option '$1'" >&2
            usage
            ;;
        esac
        shift
    done
    mkdir -p "$STATE_DIR" "$LOCK_DIR" || exit 1
    [ -x "$OPENER" ] || { echo "Error: $OPENER missing, run install.sh" >&2; exit 1; }

    if $detach; then
        # Its own session, immune to the hangup when the Ghostty this runs
        # in closes. Not launchd: a launchd job may not read ~/Desktop.
        local self_pid
        self_pid=$(legacy_pids | tail -1)
        MOVE_SELF_PID="$self_pid" nohup perl -MPOSIX=setsid -e 'setsid; exec @ARGV' \
            /bin/bash "$SELF" "${args[@]}" >/dev/null 2>&1 </dev/null &
        echo "moving in the background; log: $LOG"
        exit 0
    fi

    if ! $dry && [ -z "$undock_id" ] && ! dock_answers; then
        log "Ghostty Dock is refusing new tabs: left every session where it is. Restart Ghostty Dock, then try again."
        exit 3
    fi

    local job=all
    [ -n "$only" ] && job="g$only"
    [ -n "$undock_id" ] && job="u$undock_id"
    [ -n "$restart_id" ] && job="r$restart_id"
    [ -n "$shells_pid" ] && job="s$shells_pid"
    if ! $dry; then
        { job_running "$job" || { [ "$job" != "${job#g}" ] && job_running all; }; } &&
            { echo "already moving; log: $LOG"; exit 0; }
        echo $$ >"$LOCK_DIR/$job.pid"
    fi

    if [ -n "$undock_id" ]; then
        undock "$undock_id" "$dry"
    elif [ -n "$restart_id" ]; then
        undock "$restart_id" "$dry" restart
    elif [ -n "$shells_pid" ]; then
        dock_shells "$shells_pid" "$dry"
    else
        dock_all "$dry" "$only"
    fi
    $dry || rm -f "$LOCK_DIR/$job.pid"
}

function dock_all() {
    local dry="$1"
    local only="$2"
    local pending
    if [ -n "$only" ]; then
        pending=$(movable_pids | grep -x "$only")
        [ -n "$pending" ] || { log "$only: no Claude Code session to dock"; return; }
    else
        pending=$(legacy_pids)
    fi
    local started
    started=$(date +%s)
    while [ -n "$pending" ]; do
        local left=""
        local gpid
        for gpid in $pending; do
            move_one "$gpid" "$dry" || left="$left $gpid"
        done
        pending=$(xargs <<<"$left")
        $dry && break
        if [ -n "$pending" ]; then
            if [ $(($(date +%s) - started)) -gt "$GIVE_UP_SECS" ]; then
                log "gave up waiting on: $pending"
                break
            fi
            sleep 20
        fi
    done
    if ! $dry && [ -z "$only" ] && [ -z "$pending" ]; then
        remove_hidden_setting
        log "done: every session is in Ghostty Dock"
    fi
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
    exit 0
fi
