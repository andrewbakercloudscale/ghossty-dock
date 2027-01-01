#!/usr/bin/env bash

# Updates Ghostty Dock from GitHub: pulls this clone, brings vendor/ghostty
# up to the new patch, rebuilds and installs the app and its scripts, then
# restarts it once its sessions are quiet (they are resumed as tabs).
#
# The app's Update button runs it: --check to see what is new, --install
# --detach to install.
#
# Installed from a release (get.sh) there is no clone: it checks the latest
# release instead, and installs it with get.sh. That is GitHub's, or the
# mirror update.conf names (scripts/update-config.sh), downloaded or built
# there as its mode says.
#
# On Linux the app is ~/.local/share/ghostty-dock (its version.env stands
# in for the Info.plist), a clone tracks its own branch (linux-gtk), builds
# with scripts/linux/build.sh and installs with install.sh, and a release
# install is ~/.local/share/ghostty-dock-src, updated by its get.sh.

SCRIPT_NAME=$(basename "$0")
ROOT=$(cd "$(dirname "$0")/.." && pwd)
STATE_DIR="$HOME/.local/state/ghostty-dock"
LOG="$STATE_DIR/update.log"
LOCK="$STATE_DIR/update.pid"
SRC="$ROOT/vendor/ghostty"
PATCH="patches/ghostty-dock.patch"
# The app in ~/Applications, or in /Applications when dragged there from the disk image.
APP="$HOME/Applications/Ghostty Dock.app"
[ -d "$APP" ] || [ ! -d "/Applications/Ghostty Dock.app" ] || APP="/Applications/Ghostty Dock.app"
BRANCH="main"
REPO="andrewbakercloudscale/ghossty-dock"
RELEASE=false
[ -d "$ROOT/.git" ] || RELEASE=true
LINUX=false
if [ "$(uname -s)" = Linux ]; then
    LINUX=true
    APP="${XDG_DATA_HOME:-$HOME/.local/share}/ghostty-dock"
    GTK_PATCH="patches/ghostty-dock-gtk.patch"
    # The branch this clone follows (linux-gtk), not the Mac's main.
    BRANCH="${GHOSTTY_DOCK_BRANCH:-$(git -C "$ROOT" rev-parse --abbrev-ref HEAD 2>/dev/null)}"
    case "$BRANCH" in "" | HEAD) BRANCH=linux-gtk ;; esac
    # A git worktree's .git is a file.
    [ -e "$ROOT/.git" ] && RELEASE=false
fi
$LINUX && : "${DOCK_MANAGED_CONF:=/etc/ghostty-dock/update.conf}"
# shellcheck source=update-config.sh
source "$ROOT/scripts/update-config.sh" && dock_update_config

function usage() {
    cat <<EOM

Updates Ghostty Dock to the latest version on GitHub.

usage: ${SCRIPT_NAME} [options]

options:
    --check        Fetch and print what is new, as "key<TAB>value" lines:
                   installed, latest, behind, ahead, then a "commit" line
                   (sha, date, subject) per change not installed yet
    --install      Pull, rebuild, install, then restart once sessions are quiet
    --now          With --install: restart at once (interrupts busy sessions)
    --detach       Run in the background and return at once
    -h|--help      Show this help message

EOM
    exit 1
}

function log() {
    echo "$(date '+%H:%M:%S') $*" | tee -a "$LOG"
}

function fail() {
    log "failed: $*"
    rm -f "$LOCK"
    exit 1
}

function check_dependencies() {
    local dep deps=(git xcodebuild /usr/libexec/PlistBuddy)
    $RELEASE && deps=(curl jq /usr/libexec/PlistBuddy)
    if $LINUX; then
        deps=(git)
        $RELEASE && deps=(curl jq)
    fi
    $RELEASE && [[ "$DOCK_UPDATE_URL" == s3://* ]] && deps+=(aws)
    for dep in "${deps[@]}"; do
        command -v "$dep" >/dev/null 2>&1 || { echo "Error: $dep is required" >&2; exit 1; }
    done
}

# Linux: a key of the installed app's version.env.
function linux_installed() {
    [ -f "$APP/version.env" ] && sed -n "s/^$1=//p" "$APP/version.env" | head -1
}

function installed_commit() {
    if $LINUX; then linux_installed commit; return; fi
    # PlistBuddy prints "File Doesn't Exist" to stdout.
    [ -f "$APP/Contents/Info.plist" ] && /usr/libexec/PlistBuddy -c "Print :GhosttyDockCommit" "$APP/Contents/Info.plist" 2>/dev/null
}

function fetch() {
    git -C "$ROOT" fetch -q origin "$BRANCH" 2>&1
}

function check() {
    local err
    err=$(fetch) || { printf 'error\t%s\n' "${err:-git fetch failed}"; exit 1; }
    local behind ahead installed
    behind=$(git -C "$ROOT" rev-list --count "HEAD..origin/$BRANCH")
    ahead=$(git -C "$ROOT" rev-list --count "origin/$BRANCH..HEAD")
    installed=$(installed_commit)
    printf 'installed\t%s\n' "${installed:-unknown}"
    printf 'latest\t1.0.%s\t%s\n' "$(git -C "$ROOT" rev-list --count "origin/$BRANCH")" \
        "$(git -C "$ROOT" rev-parse --short "origin/$BRANCH")"
    printf 'behind\t%s\n' "$behind"
    printf 'ahead\t%s\n' "$ahead"
    # Pulled but not built yet counts as new too.
    local since="${installed%+}"
    git -C "$ROOT" cat-file -e "$since^{commit}" 2>/dev/null || since=HEAD
    git -C "$ROOT" log -20 --format='commit%x09%h%x09%cI%x09%s' "$since..origin/$BRANCH"
}

function installed_version() {
    if $LINUX; then linux_installed version; return; fi
    # PlistBuddy prints "File Doesn't Exist" to stdout.
    [ -f "$APP/Contents/Info.plist" ] && /usr/libexec/PlistBuddy -c "Print :GhosttyDockVersion" "$APP/Contents/Info.plist" 2>/dev/null
}

# True when version $1 (1.0.97) is newer than $2.
function newer() {
    local a b i
    IFS=. read -ra a <<<"$1"
    IFS=. read -ra b <<<"$2"
    for i in 0 1 2; do
        [ "${a[i]:-0}" -gt "${b[i]:-0}" ] 2>/dev/null && return 0
        [ "${a[i]:-0}" -lt "${b[i]:-0}" ] 2>/dev/null && return 1
    done
    return 1
}

# A "commit" line per change in each release newer than version $1, newest
# first, from the "## What's new" list release.sh writes into its notes.
# False when there are none (older releases have no list).
function release_changes() {
    local installed="$1" json tag date body line n=0 inside
    json=$(curl -sSL --proto '=https' --max-time 30 "https://api.github.com/repos/$REPO/releases?per_page=30" 2>/dev/null) ||
        return 1
    while IFS=$'\t' read -r tag date; do
        newer "${tag#v}" "$installed" || continue
        body=$(jq -r --arg t "$tag" '.[] | select(.tag_name == $t) | .body // ""' <<<"$json" 2>/dev/null)
        inside=false
        while IFS= read -r line; do
            line=${line%$'\r'}
            case "$line" in
            "## What's new"*) inside=true ;;
            "") ;;
            "- "*) $inside || continue
                n=$((n + 1))
                [ "$n" -le 40 ] && printf 'commit\t%s\t%s\t%s\n' "$tag" "$date" "${line#- }" ;;
            *) inside=false ;;
            esac
        done <<<"$body"
    done < <(jq -r '.[] | select(.draft | not) | [.tag_name, .published_at] | @tsv' <<<"$json" 2>/dev/null)
    [ "$n" -gt 0 ]
}

# The same lines as check(), from the mirror's latest.json.
function check_mirror() {
    local tmp json version
    tmp=$(mktemp "${TMPDIR:-/tmp}/ghostty-dock-latest.XXXXXX") || exit 1
    if ! dock_fetch latest.json "$tmp" 2>/dev/null; then
        rm -f "$tmp"
        printf 'error\tcould not read latest.json from %s\n' "$(dock_update_source_name)"
        exit 1
    fi
    json=$(cat "$tmp"); rm -f "$tmp"
    version=$(jq -r '.version // empty' <<<"$json" 2>/dev/null)
    [[ "$version" =~ ^[0-9]+(\.[0-9]+)*$ ]] || { printf 'error\t%s has no valid latest.json\n' "$(dock_update_source_name)"; exit 1; }
    local installed date
    installed=$(installed_version)
    date=$(jq -r '.published // empty' <<<"$json")
    printf 'source\t%s\n' "$(dock_update_source_name)"
    printf 'installed\t%s\n' "$(installed_commit)"
    printf 'latest\t%s\t%s\n' "$version" "$(jq -r '.commit // empty' <<<"$json" | cut -c1-7)"
    printf 'ahead\t0\n'
    if newer "$version" "${installed:-0}"; then
        printf 'behind\t1\n'
        local lines
        lines=$(jq -r --arg t "v$version" --arg d "$date" '(.changes // [])[:40][] | "commit\t\($t)\t\($d)\t\(.)"' <<<"$json" 2>/dev/null)
        if [ -n "$lines" ]; then echo "$lines"; else printf 'commit\tv%s\t%s\tGhostty Dock %s\n' "$version" "$date" "$version"; fi
    else
        printf 'behind\t0\n'
    fi
}

# The same lines as check(), from GitHub's latest release.
function check_release() {
    [ -n "$DOCK_UPDATE_URL" ] && { check_mirror; return; }
    local json code
    json=$(curl -sSL --proto '=https' --max-time 30 -w '\n%{http_code}' "https://api.github.com/repos/$REPO/releases/latest" 2>/dev/null)
    code=${json##*$'\n'}
    json=${json%$'\n'*}
    case "$code" in
    200) ;;
    404) printf 'error\tGitHub has no release yet\n'; exit 1 ;;
    *) printf 'error\tcould not reach GitHub\n'; exit 1 ;;
    esac
    local tag date sha installed
    tag=$(jq -r '.tag_name // empty' <<<"$json")
    date=$(jq -r '.published_at // empty' <<<"$json")
    sha=$(jq -r '.target_commitish // empty' <<<"$json")
    [ -n "$tag" ] || { printf 'error\tGitHub has no release yet\n'; exit 1; }
    installed=$(installed_version)
    printf 'source\tGitHub\n'
    printf 'installed\t%s\n' "$(installed_commit)"
    printf 'latest\t%s\t%s\n' "${tag#v}" "${sha:0:7}"
    printf 'ahead\t0\n'
    if newer "${tag#v}" "${installed:-0}"; then
        printf 'behind\t1\n'
        release_changes "${installed:-0}" ||
            printf 'commit\t%s\t%s\tGhostty Dock %s\n' "$tag" "$date" "${tag#v}"
    else
        printf 'behind\t0\n'
    fi
}

# vendor/ghostty is Ghostty plus the old patch's commits. When the pull
# brought a new patch, start it again from the release tag with the new one,
# but only if it holds nothing the old patch did not (unsaved fork work).
function sync_vendor() {
    local old="$1"
    $LINUX && { linux_sync_vendor "$old"; return; }
    [ -d "$SRC" ] || return 0
    git -C "$ROOT" diff --quiet "$old" HEAD -- "$PATCH" scripts/build-terminal.sh && return 0
    local tag old_tag
    tag=$(sed -n 's/^GHOSTTY_TAG="\(.*\)"$/\1/p' "$ROOT/scripts/build-terminal.sh")
    old_tag=$(git -C "$ROOT" show "$old:scripts/build-terminal.sh" | sed -n 's/^GHOSTTY_TAG="\(.*\)"$/\1/p')
    [ -n "$tag" ] && [ -n "$old_tag" ] || fail "no GHOSTTY_TAG in scripts/build-terminal.sh"
    [ -z "$(git -C "$SRC" status --porcelain -- macos/Sources)" ] ||
        fail "vendor/ghostty has unsaved changes; run scripts/build-terminal.sh --save-patch first"
    git -C "$SRC" add -N macos/Sources
    git -C "$SRC" diff "$old_tag" -- macos/Sources |
        cmp -s - <(git -C "$ROOT" show "$old:$PATCH") ||
        fail "vendor/ghostty differs from the patch it was built from; run scripts/build-terminal.sh --save-patch first"
    if ! git -C "$SRC" rev-parse -q --verify "refs/tags/$tag" >/dev/null; then
        # A new Ghostty release: fetch it from scratch on the next build.
        log "Ghostty $tag is new; vendor/ghostty is refetched"
        mv "$SRC" "$SRC.old-$(date +%s)" || fail "could not move vendor/ghostty aside"
        return 0
    fi
    git -C "$SRC" checkout -q -B ghostty-dock "$tag" || fail "could not reset vendor/ghostty to $tag"
    git -C "$SRC" apply "$ROOT/$PATCH" || fail "the new patch does not apply to $tag"
    git -C "$SRC" add macos/Sources && git -C "$SRC" commit -qm "ghostty-dock $(git -C "$ROOT" rev-parse --short HEAD)" ||
        fail "could not commit the new patch in vendor/ghostty"
    log "vendor/ghostty now has the new patch"
}

# Linux: vendor/ghostty is Ghostty, the Mac patch (branch dock-base) and the
# GTK patch (branch main). When the pull brought new patches, start it again
# from them (scripts/linux/build.sh --reset), but only if it holds nothing
# the old patches did not.
function linux_sync_vendor() {
    local old="$1"
    [ -d "$SRC" ] || return 0
    git -C "$ROOT" diff --quiet "$old" HEAD -- "$PATCH" "$GTK_PATCH" scripts/build-terminal.sh scripts/linux && return 0
    [ -z "$(git -C "$SRC" status --porcelain --untracked-files=no 2>/dev/null)" ] ||
        fail "vendor/ghostty has uncommitted changes; run scripts/linux/build.sh --save-patch first"
    local only=(. ':(exclude)macos' ':(exclude)zig-out' ':(exclude).zig-cache' ':(exclude,glob)**/.omc/**')
    if git -C "$SRC" rev-parse -q --verify refs/heads/dock-base >/dev/null; then
        git -C "$SRC" diff --binary dock-base HEAD -- "${only[@]}" |
            cmp -s - <(git -C "$ROOT" show "$old:$GTK_PATCH" 2>/dev/null) ||
            fail "vendor/ghostty differs from the GTK patch it was built from; run scripts/linux/build.sh --save-patch first"
    fi
    log "the patches changed; vendor/ghostty starts again from them"
    "$ROOT/scripts/linux/build.sh" --reset >>"$LOG" 2>&1 || fail "the new patches do not apply; see $LOG"
}

function install() {
    local now="$1"
    if [ -f "$LOCK" ] && kill -0 "$(cat "$LOCK")" 2>/dev/null; then
        log "an update is already running"
        exit 0
    fi
    echo $$ >"$LOCK"
    # Killed or interrupted: say so, so the app's Update button does not wait forever.
    trap 'fail "interrupted"' INT TERM HUP
    log "updating"
    if $RELEASE; then
        log "downloading the latest release"
        # This install's own get.sh: inside the app it is covered by the app's
        # signature, and it pins the certificates a release must be signed
        # with. main's newest was fetched and run before (2026-12-22 review):
        # one bad push to main would have reached every install's next update.
        bash "$ROOT/get.sh" --no-open >>"$LOG" 2>&1 || fail "the download or install failed; see $LOG"
        restart "$now"
        return
    fi
    [ -z "$(git -C "$ROOT" status --porcelain --untracked-files=no -- . ':!vendor')" ] ||
        fail "this clone has uncommitted changes ($ROOT)"
    fetch >/dev/null || fail "could not reach GitHub"
    local old
    old=$(git -C "$ROOT" rev-parse HEAD)
    git -C "$ROOT" merge -q --ff-only "origin/$BRANCH" 2>>"$LOG" ||
        fail "this clone has commits GitHub does not; push them first"
    log "at $(git -C "$ROOT" rev-parse --short HEAD) (was ${old:0:7})"
    sync_vendor "$old"
    log "building (a minute or two)"
    if $LINUX; then
        # install.sh builds (scripts/linux/build.sh) and installs the app tree.
        "$ROOT/install.sh" >>"$LOG" 2>&1 || fail "the build or install failed; see $LOG"
        restart "$now"
        return
    fi
    "$ROOT/scripts/build-terminal.sh" --no-open >>"$LOG" 2>&1 || fail "the build failed; see $LOG"
    "$ROOT/install.sh" --skip-app >>"$LOG" 2>&1 || fail "installing the scripts failed; see $LOG"
    restart "$now"
}

function restart() {
    local now="$1"
    log "installed; restarting Ghostty Dock$($now || echo ' once sessions are quiet')"
    local args=()
    $now && args+=(--now)
    # The app's own updater (Contents/Resources/updater) has no restart
    # script; the release get.sh just installed does.
    local restart_script="$ROOT/scripts/restart-dock.sh"
    [ -x "$restart_script" ] || restart_script="$HOME/.local/share/ghostty-dock/scripts/restart-dock.sh"
    # Linux: only a restart script that knows Linux; else the new app
    # starts the next time Ghostty Dock is opened.
    if $LINUX && ! grep -q 'uname -s.*Linux\|Linux.*uname -s\|OSTYPE.*linux' "$restart_script" 2>/dev/null; then
        log "installed; quit and reopen Ghostty Dock to use the new version"
        trap - INT TERM HUP
        rm -f "$LOCK"
        return
    fi
    "$restart_script" "${args[@]}" >>"$LOG" 2>&1 || fail "could not restart; see $LOG"
    trap - INT TERM HUP
    rm -f "$LOCK"
}

function main() {
    # Not the ids of the tab or session this runs in (see restart-dock.sh).
    unset CLAUDECODE CLAUDE_PID GHOSTTY_DOCK_SURFACE DOCK_TAB_ID $(compgen -e | grep "^CLAUDE_CODE_")
    # The app starts this with launchd's bare PATH.
    export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    $LINUX && export PATH="$PATH:/snap/bin"
    local mode=""
    local now=false
    local detach=false
    local args=("$@")
    while [ "$1" != "" ]; do
        case $1 in
        --check) mode=check ;;
        --install) mode=install ;;
        --now) now=true ;;
        --detach) detach=true ;;
        -h | --help) usage ;;
        *)
            echo "Error: Unknown option '$1'" >&2
            usage
            ;;
        esac
        shift
    done
    [ -n "$mode" ] || usage
    check_dependencies
    mkdir -p "$STATE_DIR" || exit 1

    if $detach; then
        local rest=()
        local a
        for a in "${args[@]}"; do [ "$a" != --detach ] && rest+=("$a"); done
        if $LINUX; then
            setsid -f /bin/bash "$ROOT/scripts/$SCRIPT_NAME" "${rest[@]}" >/dev/null 2>&1 </dev/null
        else
            nohup perl -MPOSIX=setsid -e 'setsid; exec @ARGV' \
                /bin/bash "$ROOT/scripts/$SCRIPT_NAME" "${rest[@]}" >/dev/null 2>&1 </dev/null &
        fi
        echo "updating in the background; log: $LOG"
        exit 0
    fi
    local err
    err=$(dock_update_config_error)
    if [ -n "$err" ]; then
        [ "$mode" = check ] && { printf 'error\tupdate.conf: %s\n' "$err"; exit 1; }
        fail "update.conf: $err"
    fi
    case $mode in
    check) if $RELEASE; then check_release; else check; fi ;;
    install) install "$now" ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
    exit 0
fi
