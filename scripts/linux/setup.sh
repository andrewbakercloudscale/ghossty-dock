#!/usr/bin/env bash

# Prepares vendor/ for the Linux (GTK) build of Ghostty Dock:
#   vendor/zig                 Zig (ZIG_VERSION in scripts/build-terminal.sh)
#   vendor/blueprint           blueprint-compiler 0.20 in a venv (Ghostty 1.4 needs it)
#   vendor/bin                 blueprint-compiler on PATH for the build
#   vendor/ghostty             Ghostty (GHOSTTY_TAG) with patches/ghostty-dock.patch,
#                              committed as "base" (branch dock-base; a tag on
#                              HEAD would make Ghostty's build call it a release), then
#                              patches/ghostty-dock-gtk.patch on top (branch main)
#
# Safe to run again: each step is skipped when already done.

set -u
SCRIPT_NAME=$(basename "$0")
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
VENDOR="$ROOT/vendor"
SRC="$VENDOR/ghostty"
GHOSTTY_TAG=$(sed -nE 's/^GHOSTTY_TAG="(.*)"/\1/p' "$ROOT/scripts/build-terminal.sh")
ZIG_VERSION=$(sed -nE 's/^ZIG_VERSION="(.*)"/\1/p' "$ROOT/scripts/build-terminal.sh")
BLUEPRINT_VERSION="v0.20.0"
PATCH="$ROOT/patches/ghostty-dock.patch"
GTK_PATCH="$ROOT/patches/ghostty-dock-gtk.patch"
NEED_GB=6

function usage() {
    cat <<EOM

Fetches Zig, blueprint-compiler and Ghostty ${GHOSTTY_TAG} into vendor/ and
applies both Ghostty Dock patches (Linux only).

usage: ${SCRIPT_NAME} [options]

options:
    --reset        Throw vendor/ghostty away and start it again from ${GHOSTTY_TAG}
    --no-gtk       Stop at the base commit (the Mac patch only)
    -h|--help      Show this help message

EOM
    exit 1
}

function die() { echo "$SCRIPT_NAME: $*" >&2; exit 1; }

function check_host() {
    [ "$(uname -s)" = Linux ] || die "this is the Linux build; on a Mac use scripts/build-terminal.sh"
    case "$(uname -m)" in
    x86_64 | amd64) ZIG_ARCH=x86_64 ;;
    aarch64 | arm64) ZIG_ARCH=aarch64 ;;
    *) die "unsupported machine $(uname -m)" ;;
    esac
    local cmd
    for cmd in git curl tar xz python3 pkg-config msgfmt xmllint; do
        command -v "$cmd" >/dev/null 2>&1 || die "$cmd is missing: run the apt line in README (Linux section)"
    done
    pkg-config --atleast-version=4.14 gtk4 || die "GTK 4.14 or newer is needed (libgtk-4-dev)"
    # Ghostty 1.4 compiles its UI files against libadwaita 1.7: Ubuntu 25.04
    # or newer (24.04 has 1.5).
    pkg-config --atleast-version=1.7 libadwaita-1 || die "libadwaita 1.7 or newer is needed (Ubuntu 25.04+, libadwaita-1-dev)"
    mkdir -p "$VENDOR" || exit 1
    local free_kb
    free_kb=$(df -Pk "$VENDOR" | awk 'NR==2 {print $4}')
    if [ "${free_kb:-0}" -lt $((NEED_GB * 1024 * 1024)) ]; then
        die "only $((free_kb / 1024 / 1024)) GB free under vendor/; a build needs about $NEED_GB GB"
    fi
}

function fetch_zig() {
    if [ -x "$VENDOR/zig/zig" ] && [ "$("$VENDOR/zig/zig" version)" = "$ZIG_VERSION" ]; then
        return
    fi
    echo "== fetch zig $ZIG_VERSION ($ZIG_ARCH)"
    source "$ROOT/scripts/update-config.sh" && dock_update_config
    local tarball="zig-$ZIG_ARCH-linux-$ZIG_VERSION"
    local base="${DOCK_ZIG_URL:-https://ziglang.org/download/$ZIG_VERSION}"
    rm -rf "$VENDOR/zig" "$VENDOR/$tarball"
    curl -fsSL --proto '=https' "${base%/}/$tarball.tar.xz" | tar -xJ -C "$VENDOR" || die "could not fetch $tarball"
    mv "$VENDOR/$tarball" "$VENDOR/zig" || exit 1
}

# Ghostty 1.4's GTK UI is Blueprint and, built from git, wants
# blueprint-compiler 0.20 or newer, which most distributions do not have
# yet. It is pure Python on PyGObject (python3-gi), so a venv that sees the
# system's gi is enough.
function fetch_blueprint() {
    local bin="$VENDOR/bin/blueprint-compiler"
    if [ -x "$bin" ] && [ "$("$bin" --version 2>/dev/null)" = "${BLUEPRINT_VERSION#v}" ]; then
        return
    fi
    echo "== blueprint-compiler $BLUEPRINT_VERSION (venv)"
    python3 -c 'import gi' 2>/dev/null || die "python3-gi is missing (apt install python3-gi)"
    rm -rf "$VENDOR/blueprint"
    python3 -m venv --system-site-packages "$VENDOR/blueprint" || die "python3 -m venv failed (apt install python3-venv)"
    # Its tags are no pip project (no pyproject.toml): it runs from its source.
    git clone -q --depth 1 --branch "$BLUEPRINT_VERSION" \
        https://gitlab.gnome.org/GNOME/blueprint-compiler.git "$VENDOR/blueprint/src" ||
        die "could not fetch blueprint-compiler $BLUEPRINT_VERSION"
    # Meson stamps the version when it installs; run from source it says
    # "uninstalled", which Ghostty's version check refuses.
    sed -i "s/^    version = \"uninstalled\"/    version = \"${BLUEPRINT_VERSION#v}\"/" \
        "$VENDOR/blueprint/src/blueprint-compiler.py" || exit 1
    mkdir -p "$VENDOR/bin" || exit 1
    rm -f "$bin"
    printf '#!/bin/sh\nexec "%s" "%s" "$@"\n' "$VENDOR/blueprint/bin/python3" \
        "$VENDOR/blueprint/src/blueprint-compiler.py" >"$bin" && chmod +x "$bin" || exit 1
    "$bin" --version >/dev/null || die "blueprint-compiler does not run"
}

function fetch_ghostty() {
    local reset=$1
    if $reset; then
        rm -rf "$SRC"
    fi
    if [ -d "$SRC/.git" ]; then
        git -C "$SRC" rev-parse -q --verify refs/heads/dock-base >/dev/null ||
            die "vendor/ghostty has no dock-base branch: run with --reset"
        return
    fi
    source "$ROOT/scripts/update-config.sh" && dock_update_config
    echo "== fetch ghostty $GHOSTTY_TAG"
    git clone -q --depth 1 --branch "$GHOSTTY_TAG" "${DOCK_GHOSTTY_GIT:-https://github.com/ghostty-org/ghostty}" "$SRC" ||
        die "could not clone Ghostty $GHOSTTY_TAG"
    git -C "$SRC" checkout -q -b main || exit 1
    git -C "$SRC" apply "$PATCH" || die "patches/ghostty-dock.patch does not apply to $GHOSTTY_TAG"
    # The vendor tree's own commits are its history; who made them does not matter.
    git -C "$SRC" add -A &&
        git -C "$SRC" -c user.name="Ghostty Dock" -c user.email=dock@localhost \
            commit -q -m "base: Ghostty $GHOSTTY_TAG + patches/ghostty-dock.patch" &&
        git -C "$SRC" branch dock-base || exit 1
    echo "== vendor/ghostty: base committed (branch dock-base)"
}

function apply_gtk() {
    [ -f "$GTK_PATCH" ] || { echo "== no patches/ghostty-dock-gtk.patch yet: vendor/ghostty is the base"; return; }
    if git -C "$SRC" rev-parse -q --verify refs/heads/dock-gtk-applied >/dev/null; then
        return
    fi
    if [ "$(git -C "$SRC" rev-parse HEAD)" != "$(git -C "$SRC" rev-parse dock-base)" ]; then
        echo "== vendor/ghostty has commits past base: leaving them (the GTK patch is not re-applied)"
        return
    fi
    git -C "$SRC" apply "$GTK_PATCH" || die "patches/ghostty-dock-gtk.patch does not apply on the base"
    git -C "$SRC" add -A &&
        git -C "$SRC" -c user.name="Ghostty Dock" -c user.email=dock@localhost \
            commit -q -m "gtk: patches/ghostty-dock-gtk.patch" &&
        git -C "$SRC" branch dock-gtk-applied || exit 1
    echo "== vendor/ghostty: GTK patch applied"
}

function main() {
    local reset=false gtk=true
    while [ $# -gt 0 ]; do
        case "$1" in
        --reset) reset=true ;;
        --no-gtk) gtk=false ;;
        -h | --help) usage ;;
        *) echo "Unknown option: $1" >&2; usage ;;
        esac
        shift
    done
    check_host
    fetch_zig
    fetch_blueprint
    fetch_ghostty $reset
    $gtk && apply_gtk
    echo "== ready: scripts/linux/dock-build.sh vendor/ghostty"
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
