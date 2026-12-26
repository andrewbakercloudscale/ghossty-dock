#!/usr/bin/env bash

# Builds Ghostty Dock as a terminal: Ghostty's own macOS app with the session
# sidebar inside its windows (patches/ghostty-dock.patch), installed to
# ~/Applications as "Ghostty Dock.app".
#
# vendor/ is not committed. On a fresh clone this fetches Ghostty and the Zig
# it needs, then applies the patch. To change the fork, edit vendor/ghostty
# and run with --save-patch.

SCRIPT_NAME=$(basename "$0")
ROOT=$(cd "$(dirname "$0")/.." && pwd)
GHOSTTY_TAG="v1.4.0"
ZIG_VERSION="0.17.0"
APP_NAME="Ghostty Dock"
BUNDLE_ID="consulting.cloudscale.ghosttydock"
DEST="$HOME/Applications/$APP_NAME.app"
[ -d "$DEST" ] || [ ! -d "/Applications/Ghostty Dock.app" ] || DEST="/Applications/Ghostty Dock.app"
VENDOR="$ROOT/vendor"
SRC="$VENDOR/ghostty"
PATCH="$ROOT/patches/ghostty-dock.patch"
OLD_AGENT="consulting.cloudscale.ghosttydock"

function usage() {
    cat <<EOM

Builds, signs and installs ${APP_NAME}.app (patched Ghostty ${GHOSTTY_TAG}).

usage: ${SCRIPT_NAME} [options]

options:
    --save-patch   Write vendor/ghostty's changes to patches/ and stop
    --lib          Rebuild libghostty too (needed after changing Zig code)
    --no-open      Do not launch it afterwards
    -h|--help      Show this help message

EOM
    exit 1
}

# Zig and Ghostty from their own servers, or from the mirrors update.conf
# names (zig_url: a folder holding zig-aarch64-macos-<version>.tar.xz;
# ghostty_git: a git URL with Ghostty's tags).
function fetch_sources() {
    mkdir -p "$VENDOR" || exit 1
    source "$ROOT/scripts/update-config.sh" && dock_update_config
    # A Ghostty that needs another Zig: the old one goes, the right one comes.
    if [ -x "$VENDOR/zig/zig" ] && [ "$("$VENDOR/zig/zig" version 2>/dev/null)" != "$ZIG_VERSION" ]; then
        echo "== zig $("$VENDOR/zig/zig" version 2>/dev/null) is not $ZIG_VERSION: replacing it"
        rm -rf "$VENDOR/zig" || exit 1
    fi
    if [ ! -x "$VENDOR/zig/zig" ]; then
        echo "== fetch zig $ZIG_VERSION"
        local tarball="zig-aarch64-macos-$ZIG_VERSION"
        local base="${DOCK_ZIG_URL:-https://ziglang.org/download/$ZIG_VERSION}"
        curl -fsSL --proto '=https' "${base%/}/$tarball.tar.xz" | tar -xJ -C "$VENDOR" || exit 1
        mv "$VENDOR/$tarball" "$VENDOR/zig" || exit 1
    fi
    # Built from a release's source (get.sh --build), not a clone: vendor/
    # holds no work of anyone's, so a new release's patch replaces the old.
    if [ -d "$SRC" ] && [ ! -e "$ROOT/.git" ] && [ -f "$ROOT/source.env" ] &&
        ! cmp -s "$PATCH" "$VENDOR/.applied.patch"; then
        if git -C "$SRC" rev-parse -q --verify "refs/tags/$GHOSTTY_TAG" >/dev/null; then
            echo "== new patch: resetting vendor/ghostty to $GHOSTTY_TAG"
            git -C "$SRC" checkout -q -f -B ghostty-dock "$GHOSTTY_TAG" &&
                git -C "$SRC" clean -fdq -- macos/Sources src || exit 1
            git -C "$SRC" apply "$PATCH" || { echo "patch does not apply to $GHOSTTY_TAG" >&2; exit 1; }
            cp "$PATCH" "$VENDOR/.applied.patch" || exit 1
        else
            echo "== Ghostty $GHOSTTY_TAG is new: fetching it again"
            rm -rf "$SRC"
        fi
    fi
    if [ ! -d "$SRC" ]; then
        echo "== fetch ghostty $GHOSTTY_TAG"
        git clone -q --depth 1 --branch "$GHOSTTY_TAG" "${DOCK_GHOSTTY_GIT:-https://github.com/ghostty-org/ghostty}" "$SRC" || exit 1
        git -C "$SRC" checkout -q -b ghostty-dock || exit 1
        git -C "$SRC" apply "$PATCH" || { echo "patch does not apply to $GHOSTTY_TAG" >&2; exit 1; }
        [ -e "$ROOT/.git" ] || cp "$PATCH" "$VENDOR/.applied.patch" || exit 1
    fi
}

function save_patch() {
    mkdir -p "$(dirname "$PATCH")" || exit 1
    # Tool state (.omc) and coverage output (*.profraw) that other tools leave
    # in the tree are not part of the fork.
    # src/Surface.zig: ⌘-click opens links while a program has the mouse.
    # src/config/Config.zig: no progress bar by default (Claude Code's distracted).
    # src/App.zig, src/termio/mailbox.zig, src/renderer/generic.zig: the app
    # thread never waits forever on a full queue (the restore deadlock).
    local only=(macos/Sources src/App.zig src/Surface.zig src/config/Config.zig src/renderer/generic.zig src/termio/mailbox.zig ':(exclude,glob)**/.omc/**' ':(exclude,glob)**/*.profraw')
    git -C "$SRC" add -N -- "${only[@]}" || exit 1
    # Against the release tag, not HEAD: the fork's own commits are part of the patch.
    git -C "$SRC" diff "$GHOSTTY_TAG" -- "${only[@]}" >"$PATCH" || exit 1
    echo "== saved $(grep -c '^diff --git' "$PATCH") file(s) to ${PATCH#"$ROOT"/}"
}

# The newest macOS SDK older than the one xcrun picks, or nothing. Zig
# 0.15.2 couldn't link against some newer SDKs (every libSystem symbol came
# back undefined); kept as a fallback for Zig $ZIG_VERSION.
function older_sdk() {
    local current major path
    current=$(xcrun --sdk macosx --show-sdk-version 2>/dev/null) || return
    major=${current%%.*}
    for path in /Library/Developer/CommandLineTools/SDKs/MacOSX*.*.sdk \
        "$(xcode-select -p 2>/dev/null)"/Platforms/MacOSX.platform/Developer/SDKs/MacOSX*.*.sdk; do
        [ -d "$path" ] || continue
        local version=${path##*/MacOSX}
        version=${version%.sdk}
        [ "${version%%.*}" -lt "$major" ] && echo "$version $path"
    done | sort -t. -k1,1n -k2,2n | tail -1 | cut -d' ' -f2-
}

# Zig asks `xcrun --sdk macosx --show-sdk-path`, which ignores SDKROOT, so a
# shim earlier on PATH answers that one question with the given SDK.
function zig_build_with_sdk() {
    local sdk=$1 shim
    shift
    shim=$(mktemp -d) || return 1
    cat >"$shim/xcrun" <<EOS
#!/bin/bash
if [ "\$*" = "--sdk macosx --show-sdk-path" ]; then echo "$sdk"; exit 0; fi
exec /usr/bin/xcrun "\$@"
EOS
    chmod +x "$shim/xcrun"
    (cd "$SRC" && PATH="$shim:$PATH" "$VENDOR/zig/zig" build "$@")
    local rc=$?
    rm -rf "$shim"
    return $rc
}

function build_lib() {
    echo "== build libghostty"
    # Xcode 26's libtool (cctools_ld) drops Zig's objects from the fat
    # archive ("not 8-byte aligned"), and the app then fails to link. The
    # Command Line Tools libtool keeps them: put it first on PATH.
    local clt=/Library/Developer/CommandLineTools/usr/bin/libtool
    if [ -x "$clt" ]; then
        local ltdir
        ltdir=$(mktemp -d) && ln -s "$clt" "$ltdir/libtool" && PATH="$ltdir:$PATH"
    fi
    local args=(-Doptimize=ReleaseFast -Demit-xcframework=true
        -Demit-macos-app=false -Dxcframework-target=native)
    if [ -n "${GHOSTTY_DOCK_SDK:-}" ]; then
        zig_build_with_sdk "$GHOSTTY_DOCK_SDK" "${args[@]}" && return
    else
        (cd "$SRC" && "$VENDOR/zig/zig" build "${args[@]}") && return
        local sdk
        sdk=$(older_sdk)
        if [ -n "$sdk" ]; then
            echo "== retry libghostty against ${sdk##*/}"
            zig_build_with_sdk "$sdk" "${args[@]}" && return
        fi
    fi
    cat >&2 <<'EOM'
libghostty failed.
  Metal errors: xcodebuild -downloadComponent MetalToolchain
  Undefined libSystem symbols: this Zig can't link this macOS SDK. Install
  an older one (Command Line Tools for Xcode 26 from developer.apple.com) and
  rerun, or point at one: GHOSTTY_DOCK_SDK=/path/to/MacOSX26.sdk ./install.sh
EOM
    exit 1
}

function build_app() {
    echo "== build app"
    # Xcode bundles every file under Sources, so tool state (.omc) that a
    # hook left there fails the build: "Multiple commands produce ...json".
    find "$SRC/macos/Sources" -name .omc -type d -prune -exec rm -rf {} + || exit 1
    # A clean environment, as Ghostty's own build.nu does. arm64 only: the
    # native libghostty has no x86_64 slice.
    env -i HOME="$HOME" PATH=/usr/bin:/bin:/usr/sbin:/sbin \
        xcodebuild -project "$SRC/macos/Ghostty.xcodeproj" -scheme Ghostty -configuration ReleaseLocal \
        ARCHS=arm64 ONLY_ACTIVE_ARCH=YES SYMROOT="$SRC/macos/build" build >"$VENDOR/xcodebuild.log" 2>&1 || {
        grep -E ' error:' "$VENDOR/xcodebuild.log" | head -20 >&2
        echo "build failed, full log: vendor/xcodebuild.log" >&2
        exit 1
    }
}

# Ghostty Dock's own version, beside Ghostty's: 1.0.<commits>, the commit it
# was built from ("+" when the working tree had changes) and the clone it
# came from, which the app's Update button pulls and rebuilds.
function stamp_version() {
    local plist="$1"
    local count sha
    if [ ! -e "$ROOT/.git" ] && [ -f "$ROOT/source.env" ]; then
        # A release's source (scripts/release.sh writes source.env): no history.
        count=$(sed -n 's/^count=\([0-9]*\)$/\1/p' "$ROOT/source.env")
        sha=$(sed -n 's/^commit=\([0-9a-f]*\)$/\1/p' "$ROOT/source.env")
        [ -n "$count" ] && [ -n "$sha" ] || { echo "source.env has no count or commit" >&2; exit 1; }
    else
        count=$(git -C "$ROOT" rev-list --count HEAD) || exit 1
        sha=$(git -C "$ROOT" rev-parse --short HEAD) || exit 1
        [ -n "$(git -C "$ROOT" status --porcelain -- . ':!vendor')" ] && sha="$sha+"
    fi
    local key value
    for key in GhosttyDockVersion GhosttyDockCommit GhosttyDockSource GhosttyDockBuilt; do
        case $key in
        GhosttyDockVersion) value="1.0.$count" ;;
        GhosttyDockCommit) value="$sha" ;;
        GhosttyDockSource) value="$ROOT" ;;
        GhosttyDockBuilt) value=$(date -u '+%Y-%m-%dT%H:%M:%SZ') ;;
        esac
        /usr/libexec/PlistBuddy -c "Delete :$key" "$plist" 2>/dev/null
        /usr/libexec/PlistBuddy -c "Add :$key string $value" "$plist" || exit 1
    done
    # A local Xcode build leaves Ghostty's placeholder 0.1 (1); its release
    # script is what normally sets these.
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${GHOSTTY_TAG#v}" \
        -c "Set :CFBundleVersion 1.0.$count" "$plist" || exit 1
    echo "== version 1.0.$count ($sha)"
}

function package_app() {
    local app="$ROOT/build/$APP_NAME.app"
    rm -rf "$app"
    mkdir -p "$ROOT/build" || exit 1
    cp -R "$SRC/macos/build/ReleaseLocal/Ghostty.app" "$app" || exit 1
    # The program is "Ghostty Dock", so ps, Activity Monitor and process
    # monitors name it that rather than "ghostty". "ghostty" stays as a link
    # to it, for Ghostty's own CLI and shell integration ($GHOSTTY_BIN_DIR/ghostty).
    mv "$app/Contents/MacOS/ghostty" "$app/Contents/MacOS/$APP_NAME" &&
        ln -s "$APP_NAME" "$app/Contents/MacOS/ghostty" || exit 1

    local plist="$app/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" \
        -c "Set :CFBundleName $APP_NAME" \
        -c "Set :CFBundleDisplayName $APP_NAME" \
        -c "Set :CFBundleIconFile AppIcon" \
        -c "Set :CFBundleExecutable $APP_NAME" \
        -c "Delete :CFBundleIconName" "$plist" || exit 1
    cp "$ROOT/Resources/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns" || exit 1
    # Find Agents' catalogue, from Plexiform (scripts/import-agent-catalog.py).
    cp -R "$ROOT/Resources/agent-catalog" "$app/Contents/Resources/agent-catalog" || exit 1
    # Goals (⌘⇧G): what each goal adds, and its skills, pinned
    # (scripts/import-goal-skills.sh).
    cp -R "$ROOT/Resources/goals" "$app/Contents/Resources/goals" || exit 1
    # The file viewer's page (⌘⇧E, DockViewer.swift).
    cp -R "$ROOT/Resources/viewer" "$app/Contents/Resources/viewer" || exit 1
    # Its own updater, so it can always check for and install a release, even
    # with neither the clone it was built from nor a release install on this
    # Mac (the app was copied, or the clone moved). Update installs the
    # release with get.sh, which leaves a release install for next time.
    local updater="$app/Contents/Resources/updater"
    mkdir -p "$updater/scripts" &&
        cp "$ROOT/get.sh" "$updater/" &&
        cp "$ROOT/scripts/update.sh" "$ROOT/scripts/update-config.sh" "$updater/scripts/" || exit 1
    stamp_version "$plist"
    # The holder every tab runs in, so tabs outlive the app (hold/).
    clang -O2 -Wall -arch arm64 -arch x86_64 -mmacosx-version-min=13.0 \
        -o "$app/Contents/MacOS/ghostty-dock-hold" "$ROOT/hold/ghostty-dock-hold.c" || exit 1

    # The browser beside the terminal (⌘⇧B): Chromium and its helpers (browser/).
    "$ROOT/browser/build.sh" || exit 1
    cp -R "$ROOT/vendor/cef/Release/Chromium Embedded Framework.framework" "$ROOT/build/browser/"*.framework \
        "$ROOT/build/browser/"*.app "$app/Contents/Frameworks/" || exit 1

    source "$ROOT/scripts/sign-id.sh"
    echo "== sign: $DOCK_SIGN_ID"
    codesign --force --deep --options runtime --sign "$DOCK_SIGN_ID" \
        --entitlements "$SRC/macos/GhosttyReleaseLocal.entitlements" "$app" || exit 1
    # Chromium's helpers compile JavaScript, which needs entitlements of their
    # own; the app is sealed again around them.
    local helper
    for helper in "$app/Contents/Frameworks/"*Helper*.app; do
        codesign --force --options runtime --sign "$DOCK_SIGN_ID" \
            --entitlements "$ROOT/browser/helper.entitlements" "$helper" || exit 1
    done
    # The holder answers to macOS for its tab's shell once the app that
    # started it is gone (hold/), so it is signed as the app: the shell gets
    # the app's permissions (Desktop, Documents, Full Disk Access).
    codesign --force --options runtime --sign "$DOCK_SIGN_ID" \
        --identifier "$(defaults read "$app/Contents/Info" CFBundleIdentifier)" \
        "$app/Contents/MacOS/ghostty-dock-hold" || exit 1
    codesign --force --options runtime --sign "$DOCK_SIGN_ID" \
        --entitlements "$SRC/macos/GhosttyReleaseLocal.entitlements" "$app" || exit 1
    codesign --verify --deep "$app" || exit 1
}

# The overlay sidebar app had this path, bundle id and a LaunchAgent; the
# terminal replaces all three.
function retire_overlay() {
    local agent="gui/$(id -u)/$OLD_AGENT"
    if launchctl print "$agent" >/dev/null 2>&1; then
        launchctl bootout "$agent" 2>/dev/null
        echo "== stopped the overlay sidebar's LaunchAgent"
    fi
    rm -f "$HOME/Library/LaunchAgents/$OLD_AGENT.plist"
    pkill -TERM -x GhosttyDock 2>/dev/null
}

# Moves a replaced build aside while anything still runs from it, and
# deletes the builds nothing runs from any more. macOS checks a program's
# own bundle before letting what it started into the Desktop or Documents:
# a running app or holder whose bundle was deleted leaves its tabs' shells
# with "Operation not permitted".
function retire() {
    local old=$1 in_use=$2 dir="$HOME/.local/state/ghostty-dock/retired"
    if [ -e "$old" ] && $in_use; then
        mkdir -p "$dir" && mv "$old" "$dir/$(date +%Y%m%d-%H%M%S).app" || rm -rf "$old"
    else
        rm -rf "$old"
    fi
    # A moved program keeps its arguments but not its path: what each one
    # runs is asked of lsof.
    local b txt
    txt=$(lsof -nP -d txt 2>/dev/null)
    for b in "$dir"/*.app; do
        [ -e "$b" ] && ! grep -qF "$b/" <<<"$txt" && rm -rf "$b"
    done
}

function install_app() {
    # A running copy keeps running the old build until restarted, but still
    # reads files from the bundle (a new tab's nibs, shell integration). An
    # rm -rf then a copy left it without them for the length of the copy, and
    # a tab opened then killed the app (and the tabs' programs with it), so the
    # new bundle is copied beside it and swapped in with renames.
    local running=false in_use=false
    # Its program was "ghostty" before 1.0.321.
    ps -axo command= | grep -qxF -e "$DEST/Contents/MacOS/$APP_NAME" -e "$DEST/Contents/MacOS/ghostty" && running=true
    # The app, or a holder keeping a tab running (hold/).
    ps -axo command= | grep -qF "$DEST/Contents/" && in_use=true
    retire_overlay
    mkdir -p "$HOME/Applications" || exit 1
    rm -rf "$DEST.new" "$DEST.old"
    cp -R "$ROOT/build/$APP_NAME.app" "$DEST.new" || exit 1
    if [ -e "$DEST" ]; then
        mv "$DEST" "$DEST.old" || exit 1
    fi
    if ! mv "$DEST.new" "$DEST"; then
        [ -e "$DEST.old" ] && mv "$DEST.old" "$DEST"
        exit 1
    fi
    retire "$DEST.old" $in_use
    echo "== installed: $DEST"
    # The helper scripts go with the app: a build that left them behind
    # kept a restart script looking for the app's old program name, so
    # Restart found "Ghostty Dock is not running" and did nothing.
    local bin="$HOME/.local/bin" f
    if [ -d "$bin" ]; then
        for f in ghostty-dock ghostty-dock-open ghostty-dock-hook ghostty-dock-context ghostty-dock-browser-mcp \
            ghostty-dock-browse ghostty-dock-rc-titles ghostty-dock-screen-gate; do
            install -m 0755 "$ROOT/bin/$f" "$bin/$f" || echo "== warning: could not install $f"
        done
        install -m 0755 "$ROOT/scripts/move-to-dock.sh" "$bin/ghostty-dock-move" || echo "== warning: could not install ghostty-dock-move"
        install -m 0755 "$ROOT/scripts/restart-dock.sh" "$bin/ghostty-dock-restart" || echo "== warning: could not install ghostty-dock-restart"
        echo "== scripts: $bin/ghostty-dock*"
    fi
    if $running; then
        echo "== it is running the old build: scripts/restart-dock.sh restarts it and resumes its sessions"
    fi
}

function main() {
    local open_after=true
    local lib=false
    while [ "$1" != "" ]; do
        case $1 in
        --save-patch)
            save_patch
            exit 0
            ;;
        --lib) lib=true ;;
        --no-open) open_after=false ;;
        -h | --help) usage ;;
        *)
            echo "Error: Unknown option '$1'" >&2
            usage
            ;;
        esac
        shift
    done

    fetch_sources
    # Zig sources changed since the last library build: rebuild it, or the
    # app ships the old core without anyone noticing.
    if ! $lib && [ -d "$SRC/macos/GhosttyKit.xcframework" ] &&
        [ -n "$(find "$SRC/src" -name '*.zig' -newer "$SRC/macos/GhosttyKit.xcframework" -print -quit)" ]; then
        echo "== Zig sources changed: rebuilding libghostty"
        lib=true
    fi
    if $lib || [ ! -d "$SRC/macos/GhosttyKit.xcframework" ]; then
        build_lib
        touch "$SRC/macos/GhosttyKit.xcframework"
    fi
    build_app
    package_app
    install_app
    if $open_after; then
        open "$DEST"
        echo "== launched"
    fi
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
    exit 0
fi
