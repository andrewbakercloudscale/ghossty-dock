#!/usr/bin/env bash

# Restarts Ghostty Dock without losing its Claude Code sessions, so a new
# build takes effect: waits until every session's transcript has been quiet
# for a while, quits the app, starts it again and reopens each session as a
# tab with `claude --resume <id>` and its original flags.
#
# Tabs run under ghostty-dock-hold (Settings: Keep tabs running) are not
# stopped at all: the app goes, their holders keep them running, and the new
# app reattaches a tab to each, shells and dev servers included. Only the
# others are waited for and resumed. Runs detached, because the session that
# starts it is one of those restarted.
#
# The app also calls it (installed as ghostty-dock-restart): --save every few
# seconds records the open sessions, and --restore reopens them when the app
# starts after a quit or crash.

# Without basename and dirname: the app runs this every few seconds.
SCRIPT_NAME=${0##*/}
SCRIPT_DIR=$(cd "$([[ "$0" == */* ]] && echo "${0%/*}" || echo .)" && pwd)
STATE_DIR="$HOME/.local/state/ghostty-dock"
LOG="$STATE_DIR/restart-dock.log"
SAVED="$STATE_DIR/open-sessions.tsv"
# claude processes that are not a tab's session: a headless claude -p (a git
# hook, a build script, Claude Burst's handover writer), and the helpers a
# session starts, such as `claude daemon run --origin transient --spawned-by
# {...}` (Claude Code 2.x, one per session). Taken for sessions, a restart
# reopened each helper in a window of its own, where it failed.
NOT_A_SESSION=' (-p|--print)( |$)| daemon (run|start|stop)( |$)| --spawned-by | mcp serve( |$)'

# Which app instance wrote $SAVED ("<pid> <start time>"). A list some other
# instance wrote - copied over from another Mac, or left by an app that ran
# before it arrived - is restored, never written over by --save.
SAVED_BY="$STATE_DIR/open-sessions.owner"
DESCRIBED="$STATE_DIR/described"
# Sessions a restart or restore could not bring back: the app offers to
# reopen them (--reopen-missing) until they run again.
MISSING="$STATE_DIR/missing-sessions.tsv"
# Sessions that dropped out of $SAVED, with when: "<folder>\t<id>\t<epoch>\t<flags>"
# (flags last: read collapses an empty field between tabs).
# A shutdown can end some claudes before the app's last save, which then
# left them out; restore counts those as not come back.
ENDED="$STATE_DIR/ended-sessions.tsv"
# What a restart is waiting for, for the app to show: "<what>\t<deadline>\t<names>".
STATUS="$STATE_DIR/restart-status"
# The sessions a restart is bringing back, while it runs: --save and
# --restore leave them alone, and the app's Loading screen counts them.
RESTARTING="$STATE_DIR/restarting.tsv"
# The splits of each tab, which the app records (DockLayout.swift), and the
# copy a restart takes before the app quits.
LAYOUT="$STATE_DIR/layout.json"
LAYOUT_KEPT="$STATE_DIR/layout-restart.json"
# A clean restart's handovers, written by the app: "<session id>\t<file>".
# Each session was asked to write its handover there; it comes back as a new
# conversation reading it, and one that wrote none is resumed as usual.
HANDOVERS="$STATE_DIR/clean-restart.tsv"
HANDOVER_SECS=$((15 * 60))
CLEAN=false
OPENER="$HOME/.local/bin/ghostty-dock-open"
# The app in ~/Applications, or in /Applications when dragged there from the disk image.
DOCK_APP="$HOME/Applications/Ghostty Dock.app"
[ -d "$DOCK_APP" ] || [ ! -d "/Applications/Ghostty Dock.app" ] || DOCK_APP="/Applications/Ghostty Dock.app"
APP_BIN="$DOCK_APP/Contents/MacOS/Ghostty Dock"
# What the program was called before 1.0.321: a restart into the renamed
# build finds the app still running under the old name.
APP_BIN_OLD="$DOCK_APP/Contents/MacOS/ghostty"
DOCK_ID="consulting.cloudscale.ghosttydock"
HOLD="${GHOSTTY_DOCK_HOLD_BIN:-$DOCK_APP/Contents/MacOS/ghostty-dock-hold}"
QUIET_SECS=10
GIVE_UP_SECS=$((4 * 3600))
# No restart until the keyboard and mouse have been still this long, so it
# never lands while you are typing; a key press starts the count again.
INPUT_IDLE_SECS=10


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

Restarts Ghostty Dock and resumes every Claude Code session in it as a tab.

usage: ${SCRIPT_NAME} [options]

options:
    --now          Do not wait for busy sessions (interrupts them)
    --clean        A fresh restart in which each Claude session that wrote
                   the handover the app asked for (clean-restart.tsv)
                   starts as a new conversation reading it. Waits up to
                   15 minutes for the handovers
    --fresh        Start every tab again rather than reattach it: Claude
                   sessions resume in new tabs and shells open in their
                   folders. For after the app's signature changed: tabs
                   kept from the old app are not the new app to macOS,
                   which then asks for each folder on every access.
    --dry-run      Only list the sessions that would be resumed
    --foreground   Run here instead of detached
    --save         Record the open sessions (for --restore) and stop
    --restore      Reopen the sessions recorded by --save that are not
                   running anywhere, then stop
    --reattach     Open a tab for each terminal left running without
                   one (a window closed with its sessions kept), then stop
    --reopen-missing
                   Reopen the sessions a restart or restore could not
                   bring back (listed in missing-sessions.tsv), then stop
    -h|--help      Show this help message

EOM
    exit 1
}

# Records what the restart waits for; the deadline is epoch seconds or 0.
function status() {
    printf '%s\t%s\t%s\n' "$1" "${2:-0}" "${3:-}" >"$STATUS.tmp" && mv "$STATUS.tmp" "$STATUS"
}

function log() {
    echo "$(date '+%H:%M:%S') $*" | tee -a "$LOG"
}

# Every process as "<pid> <ppid> <tty> <etime> <command>". save takes one
# look and each step reads it (PROCS): it was four ps of the whole Mac every
# 10 s, each a tenth of a second or more of system time with 900 running.
function procs() {
    if [ -n "${PROCS:-}" ]; then
        printf '%s\n' "$PROCS"
    else
        ps -axo pid=,ppid=,tty=,etime=,command=
    fi
}

function app_pid() {
    procs | awk -v bin="$APP_BIN" -v old="$APP_BIN_OLD" '
        function is(b) { return index($0, b) == 1 && (length($0) == length(b) || substr($0, length(b) + 1, 1) == " ") }
        { pid = $1; $1 = $2 = $3 = $4 = ""; sub(/^ +/, "") } is(bin) || is(old) { print pid; exit }'
}

# Prints the pid of every claude under any of the given pids, however it was
# started (`claude`, `claude --continue`, a full path, ...).
function claudes_under() {
    local roots="$*"
    [ -z "$roots" ] && return 0
    procs | awk -v roots="$roots" -v skip="$NOT_A_SESSION" '
        BEGIN { n = split(roots, r, " "); for (i = 1; i <= n; i++) root[r[i]] = 1 }
        { parent[$1] = $2; cmd[$1] = $0 }
        END {
            for (p in cmd) {
                if (cmd[p] !~ /^ *[0-9]+ +[0-9]+ +[^ ]+ +[^ ]+ +([^ ]*\/)?claude( |$)/) continue
                if (cmd[p] ~ skip) continue
                q = p
                while (q > 1) { q = parent[q]; if (q in root) { print p; break } }
            }
        }'
}

# Prints "<name>\t<holder pid>\t<attached 1/0>\t<folder>\t<started>\t..." for
# every running holder, oldest first.
function holders() {
    [ -x "$HOLD" ] || return 0
    "$HOLD" list "$@" 2>/dev/null | sort -t$'\t' -k5n
}

# Without sort, cut and tr: save asks every time.
function holder_pids() {
    [ -x "$HOLD" ] || return 0
    local name pid rest
    while IFS=$'\t' read -r name pid rest; do
        [ -n "$pid" ] && printf '%s ' "$pid"
    done < <("$HOLD" list 2>/dev/null)
}

# The session a claude pid is on, from the hook's state: for claudes started
# without an id (`claude`, `claude --continue`), or whose id has changed.
function hook_session() {
    local cpid="$1"
    local file
    file=$(grep -l "\"claude_pid\":${cpid}[,}]" "$STATE_DIR"/sessions/*.json 2>/dev/null | xargs ls -t 2>/dev/null | head -1)
    [ -n "$file" ] && sed -nE 's/.*"session_id":"([^"]+)".*/\1/p' "$file"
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
# The option with_bypass goes by, read once: it was five processes per
# session per save. Called before a loop, as with_bypass runs in $(...).
function load_bypass_opt() {
    local opt="" rc=""
    [ -f "$HOME/.config/claude-panel/options" ] &&
        while IFS= read -r line || [ -n "$line" ]; do
            [[ "$line" == CLAUDE_PANEL_BYPASS_PERMISSIONS=* ]] && opt="${line#*=}"
            [[ "$line" == CLAUDE_PANEL_REMOTE_CONTROL=* ]] && rc="${line#*=}"
        done <"$HOME/.config/claude-panel/options"
    opt="${opt//[\"\' ]/}"
    rc="${rc//[\"\' ]/}"
    # Lowercase without tr: bash 3.2 has no ${opt,,}.
    # Off unless turned on (2026-12-22): no line is off.
    case "$opt" in [Tt][Rr][Uu][Ee] | 1 | [Yy][Ee][Ss] | [Oo][Nn]) BYPASS_OPT=on ;; *) BYPASS_OPT=off ;; esac
    case "$rc" in
        [Ff][Aa][Ll][Ss][Ee] | 0 | [Nn][Oo] | [Oo][Ff][Ff]) REMOTE_OPT=off ;;
        [Rr][Ee][Pp][Oo]) REMOTE_OPT=repo ;;
        *) REMOTE_OPT=on ;;
    esac
}

# Flags with --remote-control <folder name> added when the folder wants it:
# CLAUDE_PANEL_REMOTE_CONTROL true (always), or repo and the folder is "on"
# in remote-repos.tsv (Ghostty Dock's DockRemote keeps it). A session started
# without it otherwise never got it back.
function with_remote() {
    local cwd="$1" flags="$2"
    [ -n "${REMOTE_OPT+x}" ] || load_bypass_opt
    case "$REMOTE_OPT" in
        off) echo "$flags"; return ;;
        repo) awk -F'\t' -v d="$cwd" '$1 == "on" && $2 == d { f = 1 } END { exit !f }' \
                "$STATE_DIR/remote-repos.tsv" 2>/dev/null || { echo "$flags"; return; } ;;
    esac
    local name="${cwd##*/}"
    if [ -z "$name" ] || [[ " $flags" =~ \ --(remote-control|rc)(\ |=|$) ]]; then
        echo "$flags"
    else
        echo "$flags${flags:+ }--remote-control $(printf '%q' "$name")"
    fi
}

function with_bypass() {
    local flags="$1"
    [ -n "${BYPASS_OPT+x}" ] || load_bypass_opt
    case "$BYPASS_OPT" in false|0|no|off) echo "$flags"; return ;; esac
    if [[ " $flags" =~ \ (--dangerously-skip-permissions|--permission-mode)(\ |=|$) ]]; then
        echo "$flags"
    else
        echo "--dangerously-skip-permissions${flags:+ $flags}"
    fi
}

# Prints "<cwd>\t<session id>\t<flags>" for a claude pid; the session id is
# empty when it cannot be told, and that claude is not resumed. Prints
# nothing without a folder (a claude that is exiting): read splits on tabs
# and runs empty fields together, so the id would be taken for the folder.
function describe() {
    local cpid="$1"
    local args sid flags cwd
    # open_sessions passes what the hook recorded ("-" for nothing) and the
    # command line, from one look at all of them.
    if [ $# -ge 3 ]; then
        sid="${2#-}"
        args="$3"
    else
        args=$(ps -o command= -p "$cpid")
        sid=$(hook_session "$cpid")
    fi
    [ -z "$sid" ] && [[ "$args" =~ --(session-id|resume)\ ([^ ]+) ]] && sid="${BASH_REMATCH[2]}"
    # A session's folder and flags never change, and finding them takes
    # lsof and python, so each is worked out once per process. The command
    # line is kept with them in case the pid is reused.
    local cache="$DESCRIBED/$cpid" cached=""
    [ -f "$cache" ] && cached=$(<"$cache")
    if [ -n "$cached" ] && [ "${cached%%$'\n'*}" = "$args" ]; then
        cached="${cached#*$'\n'}"
        cwd="${cached%%$'\t'*}"
        flags="${cached#*$'\t'}"
    else
        flags=$(sed -E 's/^([^ ]*\/)?claude ?//; s/--(session-id|resume) [^ ]+ ?//; s/(^| )(--continue|-c)( |$)/\1/; s/ ?--debug=bridge[^ ]*//g; s/ ?--debug-file [^ ]*\/ghostty-dock\/rc-debug\/[^ ]*//g; s/ +$//; s/^ +//' <<<"$args")
        local quoted
        quoted=$(claude_flags "$cpid") && flags="$quoted"
        cwd=$(lsof -a -p "$cpid" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p')
        [ -d "$cwd" ] && mkdir -p "$DESCRIBED" && printf '%s\n%s\t%s' "$args" "$cwd" "$flags" >"$cache"
    fi
    [ -d "$cwd" ] || return 0
    printf '%s\t%s\t%s\n' "$cwd" "$sid" "$(with_remote "$cwd" "$(with_bypass "$flags")")"
}

# True when the transcript's last turn is over: its last entry is the
# turn's end marker or "[Request interrupted by user…]".
function turn_ended() {
    [ -f "$1" ] || return 1
    tail -c 65536 "$1" | tail -n +2 | jq -rR '
        fromjson? | select(.isSidechain != true)
        | if .type == "system" and .subtype == "turn_duration" then "ended"
          elif .type == "user" then
            ([.message.content | if type == "string" then . else (.[]? | .text // (.content | strings) // empty) end]
             | map(startswith("[Request interrupted by user")) | any | if . then "ended" else "busy" end)
          elif .type == "assistant" then "busy"
          else empty end' 2>/dev/null | tail -1 | grep -qx ended
}

# Waits until no session has been busy for QUIET_SECS and you have not
# typed for INPUT_IDLE_SECS, both at once; checks every second, so a key
# press or a session waking puts the countdown back.
#
# Each second costs a few processes however many sessions there are (one
# grep, one stat, one ioreg, the sleep): a process per session per second
# was 60 new processes a second with a dozen tabs open. A session counts
# as busy while its transcript changed in the last QUIET_SECS, or while
# the hook says it is running, unless the transcript shows the turn is
# over (an API error or Esc ends it without the hook hearing; transcript
# saving off looks quiet forever, so the hook's word counts too).
function wait_until_quiet() {
    local sessions="$1"
    local base=$(date +%s) last=""
    local -a cwds=() sids=() files=() ended_at=() ended=()
    local cwd sid flags n=0 i
    while IFS=$'\t' read -r cwd sid flags; do
        [ -z "$sid" ] && continue
        cwds[n]="$cwd"; sids[n]="$sid"
        files[n]="$HOME/.claude/projects/$(sed 's/[^A-Za-z0-9]/-/g' <<<"$cwd")/$sid.jsonl"
        ended_at[n]=""; ended[n]=1
        n=$((n + 1))
    done <<<"$sessions"
    while true; do
        local now=$((base + SECONDS)) busy="" active="" left=0 idle=0 typing running mtimes
        running=$(grep -h '"status":"running"' "$STATE_DIR"/sessions/*.json 2>/dev/null)
        mtimes=$'\n'$(stat -f '%m %N' "${files[@]}" 2>/dev/null)$'\n'
        for ((i = 0; i < n; i++)); do
            local m q
            m="${mtimes%%" ${files[i]}"$'\n'*}"
            if [ "$m" = "$mtimes" ]; then m=""; else m="${m##*$'\n'}"; fi
            q=$([ -n "$m" ] && echo $((now - m)) || echo 999999)
            if [[ "${sids[i]}" == codex:* ]]; then
                # No transcript to read: the hook's word alone.
                q=999999
                [[ "$running" == *"\"session_id\":\"${sids[i]#codex:}\""* ]] && q=0
            elif [[ "$running" == *"\"session_id\":\"${sids[i]}\""* ]]; then
                # Only read again when the transcript has changed.
                if [ "${ended_at[i]}" != "$m" ]; then
                    ended_at[i]="$m"
                    turn_ended "${files[i]}" && ended[i]=1 || ended[i]=0
                fi
                [ "${ended[i]}" = 0 ] && q=0
            fi
            [ "$q" -lt "$QUIET_SECS" ] || continue
            busy="$busy ${cwds[i]##*/}"
            [ "$q" -lt 5 ] && active="${active:+$active, }${cwds[i]##*/}"
            [ $((QUIET_SECS - q)) -gt "$left" ] && left=$((QUIET_SECS - q))
        done
        # Typing only matters once no session is active.
        if [ -z "$active" ]; then
            idle=$(input_idle_secs)
            idle=${idle:-$INPUT_IDLE_SECS}
        fi
        typing=$((INPUT_IDLE_SECS - idle))
        [ -n "$active" ] && typing=0
        [ -z "$busy" ] && [ "$typing" -le 0 ] && return 0
        if [ $((now - base)) -gt "$GIVE_UP_SECS" ]; then
            log "gave up: still busy:$busy"
            return 1
        fi
        if [ -n "$active" ]; then
            status busy 0 "$active"
        elif [ "$typing" -gt "$left" ]; then
            status typing $((now + typing))
        else
            status quiet $((now + left))
        fi
        [ "$busy" != "$last" ] && [ -n "$busy" ] && log "waiting for:$busy"
        last="$busy"
        sleep 1
    done
}

# Seconds since the last key press, click or mouse move (one ioreg, no awk).
function input_idle_secs() {
    local out
    out=$(ioreg -c IOHIDSystem 2>/dev/null)
    [[ "$out" =~ \"HIDIdleTime\"\ =\ ([0-9]+) ]] && echo $((BASH_REMATCH[1] / 1000000000))
}

function wait_for_input_idle() {
    local idle logged=false
    while true; do
        idle=$(input_idle_secs)
        [ "${idle:-$INPUT_IDLE_SECS}" -ge "$INPUT_IDLE_SECS" ] && return 0
        status typing $(($(date +%s) + INPUT_IDLE_SECS - ${idle:-0}))
        $logged || { log "waiting for $INPUT_IDLE_SECS s without typing"; logged=true; }
        sleep 1
    done
}

# Prints "<cwd>\t<session id>\t<flags>" for every claude under the given
# pids: the app's for the sessions it runs itself, the holders' for the rest.
function open_sessions() {
    local cpid hsid args
    load_bypass_opt
    while IFS=$'\t' read -r cpid hsid args; do
        describe "$cpid" "$hsid" "$args"
    done < <(claude_table "$@"; codex_sessions "$@") | awk -F'\t' '$2 == "" || !seen[$2]++'
}

# "<cwd>\tcodex:<session id>\t" for every Codex under the given pids, from
# its hook record (docs/codex.md): `codex resume <id>` brings it back. No
# flags: Codex's may hold the first prompt, which would be sent again.
function codex_sessions() {
    local roots="$*" files
    [ -z "$roots" ] && return 0
    files=$(grep -l '"agent":"codex"' "$STATE_DIR"/sessions/*.json 2>/dev/null)
    [ -n "$files" ] || return 0
    local IFS=$'\n'
    # shellcheck disable=SC2086
    procs | awk -v roots="$roots" -v skip="$NOT_A_SESSION" '
        BEGIN { n = split(roots, r, " "); for (i = 1; i <= n; i++) root[r[i]] = 1 }
        FILENAME != "-" {
            split($0, f, "\t")
            if (f[2] ~ /^[0-9a-fA-F-]+$/ && f[3] ~ /^\// && !(f[1] in sid)) { sid[f[1]] = f[2]; cwd[f[1]] = f[3] }
            next
        }
        { parent[$1] = $2; line = $0; sub(/^ *[0-9]+ +[0-9]+ +[^ ]+ +[^ ]+ +/, "", line); cmd[$1] = line }
        END {
            for (p in sid) {
                if (!(p in cmd) || cmd[p] !~ /^([^ ]*\/)?codex( |$)/) continue
                q = p
                while (q > 1) { q = parent[q]; if (q in root) { print cwd[p] "\tcodex:" sid[p] "\t"; break } }
            }
        }' <(jq -r 'select(.agent == "codex" and (.claude_pid | type) == "number") | [.claude_pid, .session_id, .cwd] | @tsv' \
            $(ls -t $files) 2>/dev/null) - | while IFS=$'\t' read -r cwd sid rest; do
        [ -d "$cwd" ] && printf '%s\t%s\t\n' "$cwd" "$sid"
    done
}

# "<pid>\t<hook session id or ->\t<command>" for every claude under the
# given pids, from one ps and one grep: the app saves every 10 s, and a ps,
# grep, xargs, ls, head and sed for each session was over 10 new processes
# a second with 15 open. The hook's newest file for a pid wins, as in
# hook_session.
function claude_table() {
    local roots="$*" files hooks=""
    [ -z "$roots" ] && return 0
    files=$(ls -t "$STATE_DIR"/sessions/*.json 2>/dev/null)
    if [ -n "$files" ]; then
        local IFS=$'\n'
        # shellcheck disable=SC2086
        hooks=$(grep -Ho '"session_id":"[^"]*"\|"claude_pid":[0-9]*' $files 2>/dev/null)
    fi
    # macOS awk takes no newlines in -v, so the hook lines come as a file.
    procs | awk -v roots="$roots" -v skip="$NOT_A_SESSION" '
        BEGIN { n = split(roots, r, " "); for (i = 1; i <= n; i++) root[r[i]] = 1 }
        FILENAME != "-" {
            if ($0 == "") next
            f = $0; sub(/:.*/, "", f); v = substr($0, length(f) + 2)
            if (f != cur) { cur = f; pid = ""; sid = "" }
            if (v ~ /^"claude_pid":/) { pid = v; sub(/.*:/, "", pid) }
            else { sid = v; sub(/^"session_id":"/, "", sid); sub(/"$/, "", sid) }
            if (pid != "" && sid != "" && !(pid in hook)) { hook[pid] = sid; pid = "x" }
            next
        }
        { parent[$1] = $2; line = $0; sub(/^ *[0-9]+ +[0-9]+ +[^ ]+ +[^ ]+ +/, "", line); cmd[$1] = line }
        END {
            for (p in cmd) {
                if (cmd[p] !~ /^([^ ]*\/)?claude( |$)/) continue
                if (cmd[p] ~ skip) continue
                q = p
                while (q > 1) {
                    q = parent[q]
                    if (q in root) { print p "\t" ((p in hook) ? hook[p] : "-") "\t" cmd[p]; break }
                }
            }
        }' <(printf '%s\n' "$hooks") -
}

# True while a restart is quitting the app and reopening its sessions; a
# marker left by one that died is ignored after 10 minutes.
function restarting() {
    [ -e "$RESTARTING" ] && [ -n "$(find "$RESTARTING" -mmin -10 2>/dev/null)" ]
}

# A claude in a terminal whose SessionStart hook never recorded it (it timed
# out: after a power cut every session starts at once and the Mac is busy)
# shows as a plain shell until its next prompt. This records it as that hook
# would have, from the claude's own environment, once it has run for 30 s.
function backfill_status() {
    local hook="$HOME/.local/bin/ghostty-dock-hook" sessions="$STATE_DIR/sessions"
    [ -x "$hook" ] || return 0
    local recorded="" read_recorded=false line cpid _ppid tty etime sid env cwd var
    while read -r cpid _ppid tty etime line; do
        [ -n "$cpid" ] && [ "$tty" != "??" ] || continue
        [[ "$line" =~ ^claude\ .*--(session-id|resume)\ ([0-9a-f-]{36})(\ |$) ]] || continue
        sid="${BASH_REMATCH[2]}"
        # Read only once there is a claude to check it for.
        $read_recorded || { recorded=$(cat "$sessions"/*.json 2>/dev/null | grep -o '"session_id":"[^"]*"'); read_recorded=true; }
        [[ "$recorded" == *"\"session_id\":\"$sid\""* ]] && continue
        # etime is [[dd-]hh:]mm:ss: under 30 s, its own hook may still come.
        [[ "$etime" =~ ^00:([0-2][0-9])$ ]] && continue
        env=$(ps -E -ww -o command= -p "$cpid" 2>/dev/null | tr ' ' '\n')
        cwd=$(lsof -a -p "$cpid" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p')
        [ -d "$cwd" ] || continue
        local vars=()
        for var in GHOSTTY_DOCK_HOLD GHOSTTY_DOCK_SURFACE DOCK_TAB_ID; do
            vars+=("$(grep -m1 "^$var=" <<<"$env" || echo "$var=")")
        done
        jq -nc --arg sid "$sid" --arg cwd "$cwd" \
            '{hook_event_name: "SessionStart", source: "resume", session_id: $sid, cwd: $cwd}' |
            env "${vars[@]}" GHOSTTY_DOCK_TEST_LINEAGE="$cpid - $tty" "$hook" >/dev/null 2>&1
        log "recorded $(basename "$cwd"): its SessionStart hook did not ($sid)"
    done < <(procs | awk '$5 == "claude"')
    return 0
}

function save() {
    restarting && return 0
    # One look at every process for the whole save (see procs).
    local PROCS
    PROCS=$(ps -axo pid=,ppid=,tty=,etime=,command=)
    local pid
    pid=$(app_pid)
    [ -z "$pid" ] && return 0
    local me owner
    # In C: the app and a script run from a terminal can have different
    # locales, and each took the other's list for another Mac's, restored
    # it and wrote its own (2026-11-26).
    me="$pid $(LC_ALL=C ps -o lstart= -p "$pid" 2>/dev/null)"
    # IFS=: ps pads lstart with spaces, which read would trim.
    [ -f "$SAVED_BY" ] && IFS= read -r owner <"$SAVED_BY"
    # Written in the locale's format before that: still this app's.
    [ -n "$owner" ] && [ "$owner" != "$me" ] && [ "${owner%% *}" = "$pid" ] &&
        [ "$owner" = "$pid $(ps -o lstart= -p "$pid" 2>/dev/null)" ] && owner="$me"
    # Moving to a new Mac: the app there ran before the old one's state was
    # copied in, so its first --save wrote over the copied list and the
    # sessions were never reopened. A list this app did not write is
    # restored first.
    if [ -s "$SAVED" ] && [ "$owner" != "$me" ]; then
        if restore_enabled; then
            restore_foreign
        else
            rm -f "$SAVED"
        fi
    fi
    # Held sessions too: a reboot ends their holders, and then they are
    # resumed like the rest.
    open_sessions "$pid" $(holder_pids) >"$SAVED.tmp" || return 0
    note_ended "$SAVED" "$SAVED.tmp"
    mv "$SAVED.tmp" "$SAVED" && echo "$me" >"$SAVED_BY"
    backfill_status
    # Forgets processes that have ended.
    local f
    for f in "$DESCRIBED"/*; do
        [ -f "$f" ] && ! kill -0 "${f##*/}" 2>/dev/null && rm -f "$f"
    done
    return 0
}

# Records the sessions in the old list (first argument) and not the new one
# (second), and forgets those back in it and any over a day old.
function note_ended() {
    local old="$1"
    local new="$2"
    local now cwd sid flags at newtext ended=""
    now=$(date +%s)
    newtext=$(<"$new")
    [ -s "$ENDED" ] && ended=$(<"$ENDED")
    {
        [ -s "$ENDED" ] && while IFS=$'\t' read -r cwd sid at flags; do
            [ -n "$sid" ] && [ $((now - ${at:-0})) -lt 86400 ] || continue
            [[ "$newtext" == *$'\t'"$sid"$'\t'* ]] && continue
            printf '%s\t%s\t%s\t%s\n' "$cwd" "$sid" "$at" "$flags"
        done <"$ENDED"
        [ -s "$old" ] && while IFS=$'\t' read -r cwd sid flags; do
            [ -n "$sid" ] || continue
            [[ "$newtext" == *$'\t'"$sid"$'\t'* ]] && continue
            [[ "$ended" == *$'\t'"$sid"$'\t'* ]] && continue
            printf '%s\t%s\t%s\t%s\n' "$cwd" "$sid" "$now" "$flags"
        done <"$old"
    } >"$ENDED.tmp"
    if [ -s "$ENDED.tmp" ]; then mv "$ENDED.tmp" "$ENDED"; else rm -f "$ENDED.tmp" "$ENDED"; fi
}

# After a quit or shutdown: sessions that ended in the 5 minutes before the
# last save (the first argument, epoch) and whose tab was not closed by hand
# are listed as not come back, so the sidebar shows them.
function recover_ended() {
    local last="$1"
    [ -s "$ENDED" ] || return 0
    local history="$STATE_DIR/history.json" cwd sid flags at closed together
    local times
    times=$(cut -f3 "$ENDED")
    while IFS=$'\t' read -r cwd sid at flags; do
        [ -n "$sid" ] && [ -d "$cwd" ] || continue
        [ "${at:-0}" -ge $((last - 300)) ] || continue
        # Several sessions ending within seconds of each other is not tabs
        # closed by hand: the app notes each in its history as it goes, which
        # would otherwise read as closed. (2026-11-22: a force-quit of Chrome
        # ended 14 at once and none were offered back.)
        together=$(awk -v t="${at:-0}" '$1 >= t - 10 && $1 <= t + 10' <<<"$times" | grep -c .)
        if [ "$together" -lt 3 ]; then
            # History's closedAt counts from 2001 (Apple's reference date).
            closed=$(jq -r --arg sid "$sid" '[.[]? | select(.sessionId == $sid) | .closedAt + 978307200 | floor] | max // 0' \
                "$history" 2>/dev/null)
            [ "${closed:-0}" -ge $((at - 120)) ] && continue
        else
            log "$(basename "$cwd") ended with $((together - 1)) other session(s) at once (mass exit), so not counted as closed by hand"
        fi
        running_anywhere "$sid" && continue
        log "$(basename "$cwd") ended before the last save (shutdown?); recorded in $(basename "$MISSING")"
        record_missing "$cwd" "$sid" "$flags"
    done <"$ENDED"
    rm -f "$ENDED"
}

# The app's "Reopen sessions after a quit" setting (on unless turned off).
function restore_enabled() {
    [ "$(defaults read consulting.cloudscale.ghosttydock dock.restoreSessions 2>/dev/null)" != 0 ]
}

# Reopens a saved list some other app instance wrote, as --restore would,
# but without reattaching held tabs: this app is already running them.
function restore_foreign() {
    local sessions
    sessions=$(cat "$SAVED")
    rm -f "$SAVED"
    log "restore: sessions saved by another app instance (copied from another Mac?): $(conditions)"
    reopen_all "$sessions" "$(open_sessions $(holder_pids) | cut -f2)"
}

# Only a session in a terminal counts: Claude Burst's handover writer runs
# `claude -p --resume <sid> --fork-session` with no terminal as a session
# exits, and taking that for the session being back left its tab unopened.
function running_anywhere() {
    local sid="$1"
    if [[ "$sid" == codex:* ]]; then
        codex_running "${sid#codex:}"
        return
    fi
    ps -axo tty=,command= | grep -vE "^ *\?\? " | grep -vE -- "$NOT_A_SESSION" \
        | grep -qE "^ *[^ ]+ +(caffeinate -d?i )?claude .*--(session-id|resume) $sid( |$)"
}

# True while Codex session $1 is open in a terminal: `codex resume <id>`,
# or a codex whose hook record has that id.
function codex_running() {
    local id="$1" pid
    ps -axo tty=,command= | grep -vE "^ *\?\? " | grep -qE "^ *[^ ]+ +(caffeinate -d?i )?([^ ]*/)?codex resume $id( |$)" && return 0
    for pid in $(grep -l "\"session_id\":\"$id\"" "$STATE_DIR"/sessions/*.json 2>/dev/null | xargs jq -r 'select(.agent == "codex") | .claude_pid // empty' 2>/dev/null); do
        ps -o command= -p "$pid" 2>/dev/null | grep -qE '^([^ ]*/)?codex( |$)' && return 0
    done
    return 1
}

function restore() {
    restarting && { log "restore: skipped, a restart is reopening the sessions"; return 0; }
    local held
    held=$(held_items)
    [ -n "$held" ] && log "reattaching $(grep -c . <<<"$held") terminal(s)"
    local last
    last=$(stat -f %m "$SAVED" 2>/dev/null || date +%s)
    if [ ! -s "$SAVED" ]; then
        open_items "$LAYOUT" <<<"$held"
        recover_ended "$last"
        return 0
    fi
    local sessions
    sessions=$(cat "$SAVED")
    rm -f "$SAVED"
    log "restore: $(conditions)"
    reopen_all "$sessions" "$(open_sessions $(holder_pids) | cut -f2)" "$held"
    recover_ended "$last"
}

# Opens a tab for each terminal left running without one, as when a window
# is closed with its sessions kept; nothing else is reopened.
function reattach() {
    restarting && { log "reattach: skipped, a restart is reopening the sessions"; return 0; }
    local held
    held=$(held_items)
    [ -z "$held" ] && return 0
    log "reattaching $(grep -c . <<<"$held") terminal(s) from a closed window"
    open_items "$LAYOUT" <<<"$held"
}

# Prints "<surface>\t<folder>\t<command>" reattaching every holder left
# without a tab, so what ran in the tabs before a quit, crash or restart
# is back with its output. <surface> is the terminal it was in, or "-".
function held_items() {
    local name hpid attached cwd rest surface
    while IFS=$'\t' read -r name hpid attached cwd rest; do
        [ -n "$name" ] && [ "$attached" = 0 ] || continue
        [ -d "$cwd" ] || cwd="$HOME"
        surface=$(cat "$STATE_DIR/hold/$name.surface" 2>/dev/null)
        printf '%s\t%s\t%s\n' "${surface:--}" "$cwd" "'$HOLD' attach $name"
    done < <(holders --detached)
}

# The terminal a session was last in, from the hook's state.
function session_surface() {
    local files file
    files=$(grep -l "\"session_id\":\"${1#codex:}\"" "$STATE_DIR"/sessions/srf-*.json 2>/dev/null)
    # Not through xargs: GNU xargs runs ls with no files, listing the folder.
    [ -n "$files" ] || return 0
    file=$(ls -t $files | head -1)
    file="${file##*/srf-}"
    echo "${file%.json}"
}

# The handover a clean restart asked session $1 to write, if it has.
function handover() {
    $CLEAN && [ -s "$HANDOVERS" ] || return 1
    local file
    file=$(awk -F'\t' -v sid="$1" '$1 == sid { print $2; exit }' "$HANDOVERS")
    [ -n "$file" ] && [ -s "$file" ] && echo "$file"
}

# The command bringing session $1 back with flags $2: resumed, or after a
# clean restart a new conversation reading its handover.
function claude_cmd() {
    local sid="$1"
    local flags="$2"
    local file prompt
    if [[ "$sid" == codex:* ]]; then
        printf '%scodex resume %s' "$(awake)" "${sid#codex:}"
    elif file=$(handover "$sid"); then
        prompt="Ghostty Dock restarted cleanly. Read your handover at $file and carry on from it. The conversation before it was $sid (claude --resume $sid brings it back)."
        # The prompt before the flags: a flag whose value is optional
        # (--remote-control) would otherwise take it for its value.
        printf "%sclaude%s '%s' %s" "$(awake)" "$(rcdebug "handover-$sid")" "${prompt//\'/\'\\\'\'}" "$flags"
    else
        printf '%sclaude%s --resume %s %s' "$(awake)" "$(rcdebug "$sid")" "$sid" "$flags"
    fi
}

# Waits until every session a clean restart asked has written its handover,
# for up to HANDOVER_SECS; those that have not are resumed as usual.
function wait_for_handovers() {
    [ -s "$HANDOVERS" ] || return 0
    local deadline=$(($(date +%s) + HANDOVER_SECS))
    local sid file pending names
    while true; do
        pending=0 names=""
        while IFS=$'\t' read -r sid file; do
            [ -n "$sid" ] && [ ! -s "$file" ] || continue
            pending=$((pending + 1))
            names+="${names:+, }$(basename "$file" .md | sed -E 's/^[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{4}-//; s/-[^-]+$//')"
        done <"$HANDOVERS"
        [ "$pending" = 0 ] && { log "clean: every handover is written"; return 0; }
        if [ "$(date +%s)" -ge "$deadline" ]; then
            log "clean: no handover from $names after $((HANDOVER_SECS / 60)) minutes; resuming those as usual"
            return 0
        fi
        status handover "$deadline" "$names"
        sleep 2
    done
}

# Prints "<surface>\t<folder>\t<command>" resuming each session not
# already running.
function session_items() {
    local cwd sid flags surface
    while IFS=$'\t' read -r cwd sid flags; do
        [ -z "$sid" ] && continue
        # Once only: never a second tab on a session already back.
        running_anywhere "$sid" && continue
        surface=$(session_surface "$sid")
        printf '%s\t%s\t%s\n' "${surface:--}" "$cwd" "$(claude_cmd "$sid" "$flags")"
    done <<<"$1"
}

# What to open, in order, to put the given terminals back as they were
# split: "tab <surface>" for each tab's first terminal, then "split
# <surface> <beside> <right|down>" for the others. Terminals gone are left
# out of their tab's tree; those in no tab are not listed.
function layout_plan() {
    local layout="$1"
    shift
    [ -s "$layout" ] && command -v jq >/dev/null || return 0
    jq -r '
        def keep: if .s then (if (.s | IN($ARGS.positional[])) then . else null end)
            else (.l | keep) as $l | (.r | keep) as $r
                | if $l and $r then {d, l: $l, r: $r} else ($l // $r) end end;
        def lead: if .s then .s else .l | lead end;
        def steps: if .s then empty
            else "split \(.r | lead) \(.l | lead) \(.d)", (.l | steps), (.r | steps) end;
        .tabs[]? | keep | select(. != null) | "tab \(lead)", steps' "$layout" --args "$@" 2>/dev/null
}

# Opens the "<surface>\t<folder>\t<command>" lines on stdin, each in a
# tab of its own, but the terminals that shared a tab before (the layout
# file says which) as splits of one tab again.
function open_items() {
    local layout="$1"
    local items surfaces opened="" n=0
    items=$(grep .)
    [ -z "$items" ] && return 0
    surfaces=$(cut -f1 <<<"$items" | grep -vx -- -)
    local step surface beside direction line cwd cmd new to
    while read -r step surface beside direction; do
        line=$(awk -F'\t' -v s="$surface" '$1 == s { print; exit }' <<<"$items")
        [ -z "$line" ] && continue
        IFS=$'\t' read -r _ cwd cmd <<<"$line"
        new=""
        if [ "$step" = split ]; then
            to=$(awk -v s="$beside" '$1 == s { print $2; exit }' <<<"$opened")
            [ -n "$to" ] && new=$("$OPENER" --print-terminal --split "$to" --direction "$direction" --command "$cmd" "$cwd" 2>>"$LOG")
            [ -z "$new" ] && log "$(basename "$cwd"): could not split it beside the terminal it was beside; opening a tab"
        fi
        [ -z "$new" ] && new=$("$OPENER" --print-terminal --command "$cmd" "$cwd" 2>>"$LOG")
        [ -z "$new" ] && log "$(basename "$cwd"): opening the tab failed"
        opened+="$surface ${new:--}"$'\n'
        n=$((n + 1))
    done < <(layout_plan "$layout" $surfaces)
    [ "$n" -gt 0 ] && log "put back $n terminal(s) of split tabs"
    # The rest, a tab each, all in one go: a tab at a time took seconds each.
    local tabs=""
    while IFS=$'\t' read -r surface cwd cmd; do
        [ "$surface" != - ] && grep -q "^$surface " <<<"$opened" && continue
        tabs+="$cmd"$'\t'"$cwd"$'\n'
    done <<<"$items"
    [ -n "$tabs" ] || return 0
    printf '%s' "$tabs" | "$OPENER" --batch >>"$LOG" 2>&1 || log "opening some tabs failed"
    return 0
}

# Reopens what missing-sessions.tsv lists.
function reopen_missing() {
    [ -s "$MISSING" ] || { log "nothing missing"; return 0; }
    local sessions
    sessions=$(cat "$MISSING")
    rm -f "$MISSING"
    log "reopen missing: $(conditions)"
    reopen_all "$sessions"
}

# Opens the sessions not already running, then checks they started. The
# second argument lists ids already back in a holder; the third, holders
# to reattach with them (held_items), so a tab split between the two kinds
# comes back as one.
function reopen_all() {
    local sessions="$1"
    local held="${2:-}"
    local reattach="${3:-}"
    local cwd sid flags todo=""
    while IFS=$'\t' read -r cwd sid flags; do
        [ -z "$sid" ] || [ ! -d "$cwd" ] && continue
        running_anywhere "$sid" && continue
        grep -qxF "$sid" <<<"$held" && continue
        todo+="$cwd"$'\t'"$sid"$'\t'"$flags"$'\n'
    done <<<"$sessions"
    if [ -n "$todo" ]; then
        resume_all "$todo" "$reattach" "$LAYOUT"
    else
        open_items "$LAYOUT" <<<"$reattach"
    fi
}

# What a failed reopen usually comes down to, for the log.
function conditions() {
    local screen=on
    display_on || screen=off
    echo "screen $screen, app pid ${1:-$(app_pid)}, PATH=$PATH"
}

# Terminals opened while the screen is off fail to start (Metal cannot make
# their surfaces: "error initializing surface err=error.OutOfMemory"), so a
# restart while you are away waits for the screen to come back on.
function display_on() {
    [ "$(pmset -g log 2>/dev/null | grep -E "Display is turned (on|off)" | tail -1 | grep -oE "(on|off) *$" | tr -d ' ')" != "off" ]
}

function wait_for_display() {
    display_on && return 0
    log "waiting for the screen to come on"
    status screen
    until display_on; do sleep 15; done
    log "screen is on"
    sleep 5
}

# Opens a tab resuming each session, with the holders to reattach (the
# second argument, held_items) and in the splits the layout file (the
# third) records, then checks they started, tries the missing ones once
# more and records any still missing in $MISSING.
function resume_all() {
    local sessions="$1"
    local reattach="${2:-}"
    local layout="${3:-$LAYOUT}"
    local cwd sid flags began
    began=$(date +%s)
    while IFS=$'\t' read -r cwd sid flags; do
        [ -z "$sid" ] && continue
        if handover "$sid" >/dev/null; then
            log "starting $(basename "$cwd") from its handover"
        else
            log "resuming $(basename "$cwd")"
        fi
    done <<<"$sessions"
    printf '%s\n%s\n' "$reattach" "$(session_items "$sessions")" | open_items "$layout"
    sleep 20
    while IFS=$'\t' read -r cwd sid flags; do
        [ -z "$sid" ] && continue
        # A new conversation has a new id, so its old one never shows.
        handover "$sid" >/dev/null && continue
        running_anywhere "$sid" && continue
        closed_by_hand "$sid" "$began" && { log "$(basename "$cwd") was closed by hand; not reopened"; continue; }
        log "$(basename "$cwd") did not start; trying again ($(conditions))"
        wait_for_display
        "$OPENER" --command "$(claude_cmd "$sid" "$flags")" "$cwd" >>"$LOG" 2>&1 \
            || log "$(basename "$cwd"): opening the tab failed"
    done <<<"$sessions"
    sleep 20
    while IFS=$'\t' read -r cwd sid flags; do
        [ -z "$sid" ] && continue
        handover "$sid" >/dev/null && continue
        running_anywhere "$sid" && continue
        closed_by_hand "$sid" "$began" && continue
        log "$(basename "$cwd") still not running; recorded in $(basename "$MISSING")"
        record_missing "$cwd" "$sid" "$flags"
    done <<<"$sessions"
}

# True when the app noted session $1's tab closed at or after epoch $2: it
# started, and you closed it, so it is neither retried nor listed missing.
# (2026-12-08: whatsapp-JML, closed a minute after a restore, was opened
# again by the retry, then listed as "Didn't reopen" when closed again.)
function closed_by_hand() {
    local sid="$1"
    local since="$2"
    local closed
    # History's closedAt counts from 2001 (Apple's reference date).
    closed=$(jq -r --arg sid "$sid" '[.[]? | select(.sessionId == $sid) | .closedAt + 978307200 | floor] | max // 0' \
        "$STATE_DIR/history.json" 2>/dev/null)
    [ "${closed:-0}" -gt 0 ] && [ "${closed:-0}" -ge "$since" ]
}

function record_missing() {
    local cwd="$1"
    local sid="$2"
    local flags="$3"
    # The sidebar would offer it back as `claude --resume`.
    if [[ "$sid" == codex:* ]]; then
        log "$(basename "$cwd"): Codex session ${sid#codex:} is not back; codex resume ${sid#codex:} reopens it"
        return 0
    fi
    touch "$MISSING"
    grep -v $'\t'"$sid"$'\t' "$MISSING" >"$MISSING.tmp"
    printf '%s\t%s\t%s\n' "$cwd" "$sid" "$flags" >>"$MISSING.tmp"
    mv "$MISSING.tmp" "$MISSING"
}

# The bundle id of the app in front (lsappinfo needs no permission).
# The main window's frame as the app keeps it (x y w h, from the bottom left
# of the main screen): the largest window, full screen counting as filling it.
function window_frame() {
    osascript -l JavaScript -e '
        ObjC.import("AppKit");
        const ps = Application("System Events").processes.whose({name: "Ghostty Dock"});
        let best = null;
        if (ps.length) ps[0].windows().forEach(w => {
            try {
                const s = w.size(), o = w.position();
                if (!best || s[0] * s[1] > best.s[0] * best.s[1]) best = {s: s, o: o};
            } catch (e) {}
        });
        const h = $.NSScreen.screens.objectAtIndex(0).frame.size.height;
        best ? [best.o[0], h - best.o[1] - best.s[1], best.s[0], best.s[1]].join(" ") : "";
    ' 2>/dev/null
}

# Reopens the window at the frame it had. Held tabs redraw what they had
# printed at the width they come back at, so a narrower window (the app can
# keep a smaller frame than the one on screen, full screen say) breaks every
# table and long line drawn before the restart, for good.
function keep_window_frame() {
    local f="$1" v args=()
    [ -n "$f" ] || return 0
    for v in $f; do args+=(-float "$v"); done
    defaults write "$DOCK_ID" NSWindowLastPosition -array "${args[@]}" 2>/dev/null &&
        log "window frame kept: $f (was $(defaults read "$DOCK_ID" NSWindowLastPosition 2>/dev/null | tr -d ' \n()'))"
}

function front_app() {
    lsappinfo info -only bundleid "$(lsappinfo front)" 2>/dev/null | sed -n 's/.*="\(.*\)"/\1/p'
}

function restart() {
    local now="$1"
    local dry="$2"
    local fresh="${3:-false}"
    # A fresh restart still to do stays asked for: a later restart (the
    # app's Restart button replaces one waiting) does it fresh too.
    local fresh_mark="$STATE_DIR/restart-fresh"
    if $fresh; then touch "$fresh_mark"; elif [ -f "$fresh_mark" ]; then fresh=true; fi
    local pid
    pid=$(app_pid)
    [ -z "$pid" ] && { log "Ghostty Dock is not running"; return 1; }

    local sessions held cpid
    sessions=$(open_sessions "$pid")
    held=$(open_sessions $(holder_pids))
    # Fresh: the held sessions resume too, in new holders of this app.
    local shells=""
    if $fresh; then
        sessions=$(printf '%s\n%s\n' "$sessions" "$held" | grep . | awk -F'\t' '$2 == "" || !seen[$2]++')
        local name hpid attached hcwd rest
        while IFS=$'\t' read -r name hpid attached hcwd rest; do
            [ -n "$hpid" ] && [ -z "$(claudes_under "$hpid")" ] && [ -z "$(codex_sessions "$hpid")" ] &&
                shells+="$hcwd"$'\n'
        done < <(holders)
        held=""
    fi
    # Restart Now was just clicked, so the screen is on, and asking pmset
    # takes 5 seconds each time: twice was 10 seconds of nothing happening.
    local seen="screen on (clicked), app pid $pid"
    $now || seen=$(conditions "$pid")
    log "$(grep -c . <<<"$sessions") session(s) to resume, $(holders | grep -c .) held tab(s) to reattach ($seen)"
    $dry && { printf '%s' "$sessions"; return 0; }
    $now && status quitting
    trap 'rm -f "$STATUS" "$RESTARTING"' EXIT
    # One restart at a time: a newer one replaces any still waiting.
    local other
    for other in $(pgrep -f "$SCRIPT_NAME --foreground"); do
        [ "$other" != "$$" ] && kill -TERM "$other" 2>/dev/null && log "replaced the restart already waiting ($other)"
    done
    $CLEAN && ! $now && wait_for_handovers
    $now || wait_until_quiet "$sessions" || return 1
    $now || wait_for_display
    # Restart Now was just clicked, so the mouse is moving: waiting for
    # the input to go idle would look like nothing happened.
    $now || wait_for_input_idle

    # What scripts/undo.sh reopens if this goes wrong.
    local c s f
    while IFS=$'\t' read -r c s f; do
        # undo.sh reopens with claude --resume.
        [ -n "$s" ] && [[ "$s" != codex:* ]] && printf '%s\t%s\t%s\n' "$s" "$c" "$f" >>"$STATE_DIR/sessions-snapshot.tsv"
    done <<<"$sessions"$'\n'"$held"
    printf '%s\n' "$sessions" "$held" | grep . >"$RESTARTING"
    # A --save the app started just before it quit would otherwise write
    # back the sessions as they exit, for the new app to reopen twice.
    pkill -f "$SCRIPT_NAME --save" 2>/dev/null
    local frame
    frame=$(window_frame)
    log "quitting Ghostty Dock ($pid)"
    local front_before front_after_quit
    front_before=$(front_app)
    status quitting
    # The holders keep their tabs' programs running rather than hang them up.
    mkdir -p "$STATE_DIR/hold" && echo "$pid" >"$STATE_DIR/hold/quitting"
    # Before any of its terminals close: the app may record the splits again
    # as the sessions end.
    cp -f "$LAYOUT" "$LAYOUT_KEPT" 2>/dev/null || rm -f "$LAYOUT_KEPT"
    # Claude saves its session as it ends; held ones are not ended, so
    # with none to end there is nothing to wait for.
    local ended=0
    for cpid in $(claudes_under "$pid"); do kill -TERM "$cpid" 2>/dev/null && ended=1; done
    [ "$ended" = 1 ] && sleep 3
    kill -TERM "$pid" 2>/dev/null
    local i
    for ((i = 0; i < 40; i++)); do kill -0 "$pid" 2>/dev/null || break; sleep 0.25; done
    kill -KILL "$pid" 2>/dev/null
    keep_window_frame "$frame"
    # These are resumed below; the new app must not reopen them too.
    rm -f "$SAVED"
    sleep 1
    front_after_quit=$(front_app)
    if $fresh; then
        local hp
        for hp in $(holder_pids); do
            for cpid in $(claudes_under "$hp"); do kill -TERM "$cpid" 2>/dev/null; done
        done
        sleep 3
        "$HOLD" kill-detached 2>/dev/null
        for ((i = 0; i < 20; i++)); do [ -z "$(holders)" ] && break; sleep 0.5; done
        log "fresh: ended $(grep -c . <<<"$shells") shell(s) and the held sessions, to start again"
    fi

    # The opener starts the app with window-save-state=never, so it comes up
    # with only these tabs.
    local reattach
    reattach=$(held_items)
    [ -n "$reattach" ] && log "reattaching $(grep -c . <<<"$reattach") terminal(s)"
    if [ -n "$sessions" ]; then
        resume_all "$sessions" "$reattach" "$LAYOUT_KEPT"
    else
        open_items "$LAYOUT_KEPT" <<<"$reattach"
    fi
    local dir
    while IFS= read -r dir; do
        [ -n "$dir" ] || continue
        [ -d "$dir" ] || dir="$HOME"
        "$OPENER" --shell "$dir" >>"$LOG" 2>&1 || log "$(basename "$dir"): opening the shell failed"
    done <<<"$shells"
    rm -f "$RESTARTING" "$LAYOUT_KEPT"
    # Forward once, now every tab is back, and only if the user was in the
    # Dock and hasn't moved to another app while it reloaded.
    if [ "$front_before" = "$DOCK_ID" ] && [ "$(front_app)" = "$front_after_quit" ]; then
        open -a "$DOCK_APP" 2>/dev/null
    fi
    $fresh && rm -f "$fresh_mark"
    $CLEAN && rm -f "$HANDOVERS"
    log "done"
}

function main() {
    # Sessions we start must not inherit a Claude Code parent marker
    # (CLAUDE_CODE_CHILD_SESSION turns off their transcript saving), nor the
    # Ghostty Dock ids of the tab this runs in (its row would be overwritten).
    unset CLAUDECODE CLAUDE_PID GHOSTTY_DOCK_SURFACE DOCK_TAB_ID
    # Without a grep: the app runs this every few seconds.
    local var
    for var in $(compgen -e); do [[ "$var" == CLAUDE_CODE_* ]] && unset "$var"; done
    local now=false
    local fresh=false
    local dry=false
    local foreground=false
    local args=("$@")
    while [ "$1" != "" ]; do
        case $1 in
        --now) now=true ;;
        --fresh) fresh=true ;;
        --clean) CLEAN=true; fresh=true ;;
        --dry-run) dry=true; foreground=true ;;
        --foreground) foreground=true ;;
        --save)
            [ -d "$STATE_DIR" ] || mkdir -p "$STATE_DIR" || exit 1
            save
            exit 0
            ;;
        --reopen-missing)
            mkdir -p "$STATE_DIR" || exit 1
            [ -x "$OPENER" ] || { echo "Error: $OPENER missing, run install.sh" >&2; exit 1; }
            reopen_missing
            exit 0
            ;;
        --reattach)
            mkdir -p "$STATE_DIR" || exit 1
            [ -x "$OPENER" ] || { echo "Error: $OPENER missing, run install.sh" >&2; exit 1; }
            reattach
            exit 0
            ;;
        --restore)
            mkdir -p "$STATE_DIR" || exit 1
            [ -x "$OPENER" ] || { echo "Error: $OPENER missing, run install.sh" >&2; exit 1; }
            restore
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
    mkdir -p "$STATE_DIR" || exit 1
    [ -x "$OPENER" ] || { echo "Error: $OPENER missing, run install.sh" >&2; exit 1; }

    if ! $foreground; then
        # Its own session, immune to the hangup when its tab closes.
        nohup perl -MPOSIX=setsid -e 'setsid; exec @ARGV' \
            /bin/bash "$SCRIPT_DIR/$SCRIPT_NAME" --foreground "${args[@]}" >/dev/null 2>&1 </dev/null &
        if $now; then
            echo "restarting in the background now; log: $LOG"
        else
            echo "restarting in the background once sessions are quiet; log: $LOG"
        fi
        exit 0
    fi
    restart "$now" "$dry" "$fresh"
}

# ---------------------------------------------------------------------------
# Linux (the GTK app). The app itself records what is open (layout.json,
# every 10 s) and reopens it at launch, so here a restart only has to wait
# for quiet, keep the layout, end the app and its claudes, and start the app
# again with the arguments and environment it had: it puts every window,
# tab, split, session and shell back from layout-restart.json. Processes are
# found through /proc (no ps, lsof or sysctl). The branch is taken on
# $OSTYPE (bash's own uname, no process: the Mac app runs this every few
# seconds), so the macOS path above is unchanged.

LX_STATE="${GHOSTTY_DOCK_STATE:-$HOME/.local/state/ghostty-dock}"

function lx_log() {
    mkdir -p "$LX_STATE" && chmod 700 "$LX_STATE" 2>/dev/null
    (umask 077 && echo "$(date '+%H:%M:%S') $*" | tee -a "$LX_STATE/restart-dock.log")
}

# The Ghostty Dock app's pid: a `ghostty` whose binary lies under a
# ghostty-dock folder (or is $GHOSTTY_DOCK_APP_BIN), the oldest first.
function lx_app_pid() {
    local p exe best="" best_start=""
    for p in /proc/[0-9]*; do
        exe=$(readlink "$p/exe" 2>/dev/null) || continue
        exe=${exe% (deleted)}
        if [ -n "${GHOSTTY_DOCK_APP_BIN:-}" ]; then
            [ "$exe" = "$GHOSTTY_DOCK_APP_BIN" ] || continue
        else
            [[ "${exe##*/}" == ghostty && "$exe" == */ghostty-dock* ]] || continue
        fi
        # With GHOSTTY_DOCK_STATE set, only the app using that state.
        if [ -n "${GHOSTTY_DOCK_STATE:-}" ]; then
            tr '\0' '\n' <"$p/environ" 2>/dev/null | grep -qxF "GHOSTTY_DOCK_STATE=$GHOSTTY_DOCK_STATE" || continue
        fi
        local stat start
        { read -r stat <"$p/stat"; } 2>/dev/null || continue
        stat=${stat##*) }
        # The state is the first field after the name: skip zombies.
        [[ "$stat" == Z* || "$stat" == X* ]] && continue
        read -r -a f <<<"$stat"
        start=${f[19]}
        if [ -z "$best" ] || [ "$start" -lt "$best_start" ]; then
            best=${p#/proc/}
            best_start=$start
        fi
    done
    [ -n "$best" ] && echo "$best"
}

# "<pid> <ppid> <tty> <argv joined by spaces>" for every process.
function lx_procs() {
    local p stat args
    for p in /proc/[0-9]*; do
        { read -r stat <"$p/stat"; } 2>/dev/null || continue
        stat=${stat##*) }
        read -r -a f <<<"$stat"
        args=$({ tr '\0' ' ' <"$p/cmdline"; } 2>/dev/null)
        [ -n "$args" ] || continue
        printf '%s %s %s %s\n' "${p#/proc/}" "${f[1]}" "${f[4]}" "$args"
    done
}

# Every claude session (not claude -p, a daemon, an MCP server) under the
# given pids: claude itself, or a claude script run by node or a shell.
function lx_claudes_under() {
    local roots="$*"
    [ -z "$roots" ] && return 0
    lx_procs | awk -v roots="$roots" -v skip="$NOT_A_SESSION" '
        BEGIN { n = split(roots, r, " "); for (i = 1; i <= n; i++) root[r[i]] = 1 }
        { parent[$1] = $2; line = $0; sub(/^[0-9]+ [0-9-]+ [0-9-]+ /, "", line); cmd[$1] = line }
        END {
            for (p in cmd) {
                c = cmd[p]
                if (c !~ /^([^ ]*\/)?claude( |$)/ && c !~ /^([^ ]*\/)?(node|nodejs|bun|sh|bash|dash|zsh) ([^ ]*\/)?claude( |$)/) continue
                if (c ~ skip) continue
                q = p
                while (q > 1 && (q in parent)) { q = parent[q]; if (q in root) { print p; break } }
            }
        }'
}

# The session id a claude pid is on: the hook's file for it, else its
# command line's --resume / --session-id.
function lx_session_of() {
    local cpid="$1" file args
    file=$(grep -l "\"claude_pid\":${cpid}[,}]" "$LX_STATE"/sessions/*.json 2>/dev/null | head -1)
    if [ -n "$file" ]; then
        sed -nE 's/.*"session_id":"([^"]+)".*/\1/p' "$file"
        return
    fi
    args=$(tr '\0' ' ' <"/proc/$cpid/cmdline" 2>/dev/null)
    [[ "$args" =~ --(session-id|resume)[\ =]([^ ]+) ]] && echo "${BASH_REMATCH[2]}"
}

# "<folder>\t<session id>\t<flags>" for each claude under the app.
function lx_sessions() {
    local cpid sid cwd args
    for cpid in $(lx_claudes_under "$@"); do
        sid=$(lx_session_of "$cpid")
        cwd=$(readlink "/proc/$cpid/cwd" 2>/dev/null)
        args=$(tr '\0' '\n' <"/proc/$cpid/cmdline" 2>/dev/null | awk '
            f { print; next } /(^|\/)claude$/ { f = 1 }' | grep -vxE -- '--continue|-c' | paste -sd' ')
        printf '%s\t%s\t%s\n' "$cwd" "$sid" "$args"
    done
}

# Seconds since the keyboard or mouse was last used, from GNOME's Mutter
# (org.gnome.Mutter.IdleMonitor); nothing when there is none.
function lx_input_idle_secs() {
    local out
    out=$(timeout 2 gdbus call --session --dest org.gnome.Mutter.IdleMonitor \
        --object-path /org/gnome/Mutter/IdleMonitor/Core \
        --method org.gnome.Mutter.IdleMonitor.GetIdletime 2>/dev/null) || return 0
    [[ "$out" =~ ([0-9]+) ]] && echo $((BASH_REMATCH[1] / 1000))
}

# wait_until_quiet on Linux: no session busy for QUIET_SECS (its
# transcript changed, or the hook says running and the turn has not ended)
# and no typing for INPUT_IDLE_SECS.
function lx_wait_until_quiet() {
    local sessions="$1" base
    base=$(date +%s)
    while true; do
        local now busy="" left=0 idle typing cwd sid flags file m q
        now=$(date +%s)
        while IFS=$'\t' read -r cwd sid flags; do
            [ -n "$sid" ] || continue
            file="$HOME/.claude/projects/$(sed 's/[^A-Za-z0-9]/-/g' <<<"$cwd")/$sid.jsonl"
            m=$(stat -c %Y "$file" 2>/dev/null)
            q=$([ -n "$m" ] && echo $((now - m)) || echo 999999)
            if grep -qs "\"session_id\":\"$sid\"" "$LX_STATE"/sessions/*.json &&
                grep -ls "\"session_id\":\"$sid\"" "$LX_STATE"/sessions/*.json | xargs -r grep -qs '"status":"running"'; then
                turn_ended "$file" || q=0
            fi
            [ "$q" -lt "$QUIET_SECS" ] || continue
            busy="$busy ${cwd##*/}"
            [ $((QUIET_SECS - q)) -gt "$left" ] && left=$((QUIET_SECS - q))
        done <<<"$sessions"
        idle=$(lx_input_idle_secs)
        typing=$((INPUT_IDLE_SECS - ${idle:-$INPUT_IDLE_SECS}))
        [ -z "$busy" ] && [ "$typing" -le 0 ] && return 0
        if [ $((now - base)) -gt "$GIVE_UP_SECS" ]; then
            lx_log "gave up: still busy:$busy"
            return 1
        fi
        printf '%s\t%s\t%s\n' "${busy:+busy}${busy:-typing}" "$((now + (left > typing ? left : typing)))" "$busy" \
            >"$LX_STATE/restart-status.tmp" && mv "$LX_STATE/restart-status.tmp" "$LX_STATE/restart-status"
        sleep 1
    done
}

# Asks the app to write layout.json now (best effort: a non-unique app has
# no bus name), then keeps it for the next app as layout-restart.json,
# marked as a restart (a clean one with each written handover).
function lx_keep_layout() {
    local id
    for id in consulting.cloudscale.ghosttydock consulting.cloudscale.ghosttydock-debug; do
        timeout 3 gdbus call --session --dest "$id" --object-path "/${id//./\/}" \
            --method org.gtk.Actions.Activate dock-save-layout '[]' '{}' >/dev/null 2>&1 && sleep 0.5 && break
    done
    local layout="$LX_STATE/layout.json" kept="$LX_STATE/layout-restart.json"
    [ -s "$layout" ] || { lx_log "no layout.json to restore from"; return 0; }
    local reason=restart handovers='{}'
    if $CLEAN && [ -s "$HANDOVERS_LX" ]; then
        reason=clean
        local sid file
        while IFS=$'\t' read -r sid file; do
            [ -n "$sid" ] && [ -s "$file" ] || continue
            handovers=$(jq -c --arg s "$sid" --arg f "$file" '. + {($s): $f}' <<<"$handovers")
        done <"$HANDOVERS_LX"
    fi
    (umask 077 && jq -c --arg r "$reason" --argjson h "$handovers" '
        .reason = $r | .saved = now
        | walk(if type == "object" and has("sid") and ($h[.sid] // null) != null then .handover = $h[.sid] else . end)' \
        "$layout" >"$kept.tmp") && mv "$kept.tmp" "$kept" || cp -f "$layout" "$kept"
}

function lx_wait_for_handovers() {
    [ -s "$HANDOVERS_LX" ] || return 0
    local deadline=$(($(date +%s) + HANDOVER_SECS)) sid file pending
    while true; do
        pending=0
        while IFS=$'\t' read -r sid file; do
            [ -n "$sid" ] && [ ! -s "$file" ] && pending=$((pending + 1))
        done <"$HANDOVERS_LX"
        [ "$pending" = 0 ] && { lx_log "clean: every handover is written"; return 0; }
        [ "$(date +%s)" -ge "$deadline" ] && { lx_log "clean: $pending handover(s) missing after 15 minutes; resuming those as usual"; return 0; }
        sleep 2
    done
}

function lx_restart() {
    local now="$1" dry="$2"
    local pid
    pid=$(lx_app_pid)
    [ -z "$pid" ] && { lx_log "Ghostty Dock is not running"; return 1; }
    local sessions
    sessions=$(lx_sessions "$pid")
    lx_log "$(grep -c . <<<"$sessions") session(s) to resume (app pid $pid)"
    $dry && { printf '%s\n' "$sessions"; return 0; }
    # The app's binary (a rebuild replaces it: "(deleted)"), arguments and
    # environment, to start it again as it was.
    local exe
    exe=$(readlink "/proc/$pid/exe") && exe=${exe% (deleted)}
    local -a args envs
    mapfile -d '' args <"/proc/$pid/cmdline"
    mapfile -d '' envs <"/proc/$pid/environ"
    args=("${args[@]:1}")
    $CLEAN && ! $now && lx_wait_for_handovers
    $now || lx_wait_until_quiet "$sessions" || return 1
    lx_keep_layout
    # What scripts/undo.sh reopens if this goes wrong.
    local c s f
    while IFS=$'\t' read -r c s f; do
        [ -n "$s" ] && (umask 077 && printf '%s\t%s\t%s\n' "$s" "$c" "$f" >>"$LX_STATE/sessions-snapshot.tsv")
    done <<<"$sessions"
    lx_log "quitting Ghostty Dock ($pid)"
    local cpid ended=0 i
    for cpid in $(lx_claudes_under "$pid"); do kill -TERM "$cpid" 2>/dev/null && ended=1; done
    [ "$ended" = 1 ] && sleep 3
    kill -TERM "$pid" 2>/dev/null
    for ((i = 0; i < 40; i++)); do kill -0 "$pid" 2>/dev/null || break; sleep 0.25; done
    kill -KILL "$pid" 2>/dev/null
    sleep 0.5
    lx_log "starting $exe again"
    setsid env -i "${envs[@]}" "$exe" "${args[@]}" >/dev/null 2>&1 </dev/null &
    rm -f "$LX_STATE/restart-status"
    $CLEAN && rm -f "$HANDOVERS_LX"
    lx_log "done"
}

function lx_main() {
    unset CLAUDECODE CLAUDE_PID GHOSTTY_DOCK_SURFACE DOCK_TAB_ID
    HANDOVERS_LX="$LX_STATE/clean-restart.tsv"
    local now=false dry=false foreground=false args=("$@")
    while [ "${1:-}" != "" ]; do
        case $1 in
        --now) now=true ;;
        --clean) CLEAN=true ;;
        --fresh) ;; # every tab starts again on Linux anyway
        --dry-run) dry=true; foreground=true ;;
        --foreground) foreground=true ;;
        --save | --restore | --reattach)
            # The app records and reopens its tabs itself on Linux.
            exit 0
            ;;
        --reopen-missing)
            local id
            for id in consulting.cloudscale.ghosttydock consulting.cloudscale.ghosttydock-debug; do
                timeout 3 gdbus call --session --dest "$id" --object-path "/${id//./\/}" \
                    --method org.gtk.Actions.Activate dock-reopen-missing '[]' '{}' >/dev/null 2>&1 && exit 0
            done
            echo "Ghostty Dock is not reachable: use Reopen in its sidebar" >&2
            exit 1
            ;;
        -h | --help) usage ;;
        *)
            echo "Error: Unknown option '$1'" >&2
            usage
            ;;
        esac
        shift
    done
    mkdir -p "$LX_STATE" && chmod 700 "$LX_STATE" 2>/dev/null
    if ! $foreground; then
        # Its own session: the tab that starts it is one of those restarted.
        setsid nohup bash "$SCRIPT_DIR/$SCRIPT_NAME" --foreground "${args[@]}" >/dev/null 2>&1 </dev/null &
        if $now; then
            echo "restarting in the background now; log: $LX_STATE/restart-dock.log"
        else
            echo "restarting in the background once sessions are quiet; log: $LX_STATE/restart-dock.log"
        fi
        exit 0
    fi
    lx_restart "$now" "$dry"
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    [[ "${OSTYPE:-}" == linux* ]] && { lx_main "$@"; exit $?; }
    main "$@"
    exit 0
fi
