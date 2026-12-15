#!/usr/bin/env bash

# Builds Ghostty Dock for Linux (GTK) from a clean clone: fetches Zig,
# blueprint-compiler and Ghostty v1.3.1 (scripts/linux/setup.sh), applies
# patches/ghostty-dock.patch then patches/ghostty-dock-gtk.patch, and builds
# vendor/ghostty into vendor/ghostty/zig-out (scripts/linux/dock-build.sh).
# install.sh installs that build into ~/.local/share/ghostty-dock.
#
# To change the GTK port, edit vendor/ghostty (commit there) and run
# with --save-patch.

set -u
SCRIPT_NAME=$(basename "$0")
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SRC="$ROOT/vendor/ghostty"
GTK_PATCH="$ROOT/patches/ghostty-dock-gtk.patch"

function usage() {
    cat <<EOM

Builds Ghostty Dock for Linux into vendor/ghostty/zig-out.

usage: ${SCRIPT_NAME} [options]

options:
    --save-patch   Write vendor/ghostty's changes since the base (Mac patch)
                   to patches/ghostty-dock-gtk.patch and stop
    --reset        Start vendor/ghostty again from the patches
    -h|--help      Show this help message

EOM
    exit 1
}

# Everything past dock-base except macos/ (the Mac patch's own) and build
# output. Uncommitted work counts: the diff is against the working tree.
function save_patch() {
    git -C "$SRC" rev-parse -q --verify refs/heads/dock-base >/dev/null ||
        { echo "$SCRIPT_NAME: vendor/ghostty has no dock-base branch" >&2; exit 1; }
    local only=(. ':(exclude)macos' ':(exclude)zig-out' ':(exclude).zig-cache' ':(exclude,glob)**/.omc/**')
    # Intent-to-add puts new files in the diff. git add refuses a pathspec
    # that names an ignored path (zig-out, .zig-cache), so it gets only the
    # excludes that are not ignored; ignored files are never added anyway.
    git -C "$SRC" add -N -- . ':(exclude)macos' ':(exclude,glob)**/.omc/**' || exit 1
    git -C "$SRC" diff --binary dock-base -- "${only[@]}" >"$GTK_PATCH.tmp" || exit 1
    mv "$GTK_PATCH.tmp" "$GTK_PATCH" || exit 1
    echo "== saved $(grep -c '^diff --git' "$GTK_PATCH") file(s) to ${GTK_PATCH#"$ROOT"/}"
}

function main() {
    local setup_args=()
    while [ $# -gt 0 ]; do
        case "$1" in
        --save-patch) save_patch; exit 0 ;;
        --reset) setup_args+=(--reset) ;;
        -h | --help) usage ;;
        *) echo "Unknown option: $1" >&2; usage ;;
        esac
        shift
    done
    "$ROOT/scripts/linux/setup.sh" "${setup_args[@]}" || exit 1
    "$ROOT/scripts/linux/dock-build.sh" "$SRC" || exit 1
    echo "== built: ${SRC#"$ROOT"/}/zig-out/bin/ghostty (install with ./install.sh)"
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
