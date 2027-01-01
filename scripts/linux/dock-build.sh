#!/usr/bin/env bash

# Builds one Ghostty tree (vendor/ghostty, or a worktree of it) for Linux.
# Builds run one at a time: they take vendor/.build.lock, share one Zig cache
# (vendor/.zig-cache, vendor/.zig-global-cache) and install into the tree's
# own zig-out, so parallel worktrees never fight over RAM, disk or outputs.
#
#   scripts/linux/dock-build.sh <tree> [zig build args...]
#   scripts/linux/dock-build.sh vendor/ghostty
#   scripts/linux/dock-build.sh ../wt/api test -Dtest-filter=dock
#
# DOCK_OPTIMIZE=Debug builds faster for a quick check (default ReleaseFast).

set -u
SCRIPT_NAME=$(basename "$0")
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
VENDOR="$ROOT/vendor"

function usage() {
    cat <<EOM

Builds a Ghostty Dock tree with the shared build lock and Zig cache.

usage: ${SCRIPT_NAME} <tree> [zig build step and args...]

environment:
    DOCK_OPTIMIZE    Debug, ReleaseSafe or ReleaseFast (default)
    DOCK_LOCK_WAIT   seconds to wait for the lock (default 3600)

EOM
    exit 1
}

function main() {
    [ $# -ge 1 ] || usage
    case "$1" in -h | --help) usage ;; esac
    local tree
    tree=$(cd "$1" 2>/dev/null && pwd) || { echo "$SCRIPT_NAME: no tree at $1" >&2; exit 1; }
    shift
    [ -f "$tree/build.zig" ] || { echo "$SCRIPT_NAME: $tree is not a Ghostty tree" >&2; exit 1; }
    [ -x "$VENDOR/zig/zig" ] || { echo "$SCRIPT_NAME: run scripts/linux/setup.sh first" >&2; exit 1; }
    command -v flock >/dev/null || { echo "$SCRIPT_NAME: flock is missing (util-linux)" >&2; exit 1; }

    local args=("$@") optimize="${DOCK_OPTIMIZE:-ReleaseFast}"
    local step_given=false a
    for a in "${args[@]}"; do
        case "$a" in -*) ;; *) step_given=true ;; esac
    done
    # Tests build in Debug unless asked otherwise; the app in ReleaseFast.
    if ! $step_given; then
        args=(install "${args[@]}")
    fi

    exec 9>"$VENDOR/.build.lock" || exit 1
    if ! flock -n 9; then
        echo "== waiting for another build (vendor/.build.lock)"
        flock -w "${DOCK_LOCK_WAIT:-3600}" 9 || { echo "$SCRIPT_NAME: gave up waiting for the build lock" >&2; exit 1; }
    fi
    # Ubuntu 24.04 has no gtk4-layer-shell (only GTK 3's): build Ghostty's own.
    local sys_args=()
    pkg-config --exists gtk4-layer-shell-0 2>/dev/null || sys_args+=(-fno-sys=gtk4-layer-shell)
    # The system's fontconfig, not Ghostty's static copy: that one brings its
    # own libxml2, whose symbols librsvg (GTK's SVG icons) then calls into
    # and crashes on ("free(): invalid pointer" at the first window).
    pkg-config --exists fontconfig 2>/dev/null && sys_args+=(-fsys=fontconfig)
    # Ghostty reads its version from git, which a worktree's branch confuses.
    local version
    version="$(sed -nE 's/^GHOSTTY_TAG="v(.*)"/\1/p' "$ROOT/scripts/build-terminal.sh")-dock+$(git -C "$tree" rev-parse --short HEAD 2>/dev/null || echo 0)"
    echo "== build $tree ${args[*]} ($optimize)"
    local start=$SECONDS rc
    (
        cd "$tree" &&
            # Zig 0.17's "zig build" takes the caches from the environment.
            PATH="$VENDOR/bin:$VENDOR/zig:$PATH" \
                ZIG_LOCAL_CACHE_DIR="$VENDOR/.zig-cache" \
                ZIG_GLOBAL_CACHE_DIR="$VENDOR/.zig-global-cache" \
                "$VENDOR/zig/zig" build "${args[@]}" \
                -Doptimize="$optimize" \
                -Dversion-string="$version" \
                "${sys_args[@]}" \
                -p "$tree/zig-out"
    )
    rc=$?
    # The agent catalogue (Find Agents) goes with the app:
    # <prefix>/share/ghostty-dock/agent-catalog, found next to bin/ghostty.
    if [ $rc -eq 0 ] && [ -d "$ROOT/Resources/agent-catalog" ]; then
        mkdir -p "$tree/zig-out/share/ghostty-dock" &&
            rm -rf "$tree/zig-out/share/ghostty-dock/agent-catalog" &&
            cp -R "$ROOT/Resources/agent-catalog" "$tree/zig-out/share/ghostty-dock/agent-catalog" || rc=1
    fi
    # The holder every tab runs in (hold/, Keep tabs running), beside the app.
    if [ $rc -eq 0 ] && ! $step_given; then
        cc -O2 -Wall -Werror -Wno-format-truncation -Wno-unused-result \
            -o "$tree/zig-out/bin/ghostty-dock-hold" "$ROOT/hold/ghostty-dock-hold.c" || rc=$?
    fi
    # The file viewer's page (Resources/viewer), where the app looks for it:
    # share/ghostty-dock/viewer beside bin/ (class/dock_viewer.zig).
    if [ $rc -eq 0 ] && [ -d "$ROOT/Resources/viewer" ] && [ -d "$tree/zig-out/bin" ]; then
        mkdir -p "$tree/zig-out/share/ghostty-dock" &&
            rm -rf "$tree/zig-out/share/ghostty-dock/viewer" &&
            cp -R "$ROOT/Resources/viewer" "$tree/zig-out/share/ghostty-dock/viewer" || rc=$?
    fi
    # Ghostty Dock's own version (1.0.<commits>) beside an installed build.
    if [ $rc -eq 0 ] && ! $step_given; then "$ROOT/scripts/linux/stamp-version.sh" "$tree" || true; fi
    if [ $rc -eq 0 ]; then echo "== build ok in $((SECONDS - start))s"; else echo "== build FAILED ($rc) after $((SECONDS - start))s" >&2; fi
    exit $rc
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
