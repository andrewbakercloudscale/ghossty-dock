#!/usr/bin/env bash

# Packages the installed Ghostty Dock.app for people who will not build it:
# a zip with the app, the hook and scripts, and install.sh. Signs with a
# Developer ID and notarizes when those are set up, so it opens without a
# Gatekeeper warning; otherwise it is signed only for this Mac and says so.
# Publishing to GitHub Releases is a separate, explicit step (--publish).
#
# Beside the zip: Ghostty-Dock-src.tar.gz, the same commit's source for Macs
# that build rather than download (get.sh --build), and latest.json, which
# names the newest release for a mirror's readers (scripts/mirror.sh).
#
# On Linux it packages the installed GTK app tree (~/.local/share/ghostty-dock,
# from install.sh) with the scripts into
# Ghostty-Dock-linux-<arch>-<version>.tar.gz, beside the same source bundle.
# No codesigning or notarizing there. --publish refuses on Linux unless
# GHOSTTY_DOCK_ALLOW_PUBLISH=1 is set: Linux builds are not published without
# the maintainer's say, and then only added to the Mac release of the same
# version (a release of their own would become GitHub's "latest", which
# get.sh on Macs downloads from).

DEPENDENCIES=(ditto codesign git shasum jq tar hdiutil)
SCRIPT_NAME=$(basename "$0")
ROOT=$(cd "$(dirname "$0")/.." && pwd)
APP="$HOME/Applications/Ghostty Dock.app"
OUT="$ROOT/build/release"

function usage() {
    cat <<EOM

Packages Ghostty Dock into build/release/Ghostty-Dock-<version>.zip.

usage: ${SCRIPT_NAME} [options]

options:
    --publish      Also create a GitHub release with the zip (needs gh)
    -h|--help      Show this help message

environment:
    DEVELOPER_ID       "Developer ID Application: Name (TEAMID)" to sign with
    NOTARY_PROFILE     a notarytool keychain profile (xcrun notarytool store-credentials)

dependencies: ${DEPENDENCIES[@]}

EOM
    exit 1
}

function main() {
    if [ "$(uname -s)" = Linux ]; then
        linux_release "$@"
        return
    fi
    local publish=false
    while [ $# -gt 0 ]; do
        case "$1" in
        --publish) publish=true ;;
        -h | --help) usage ;;
        *) echo "Unknown option: $1" >&2; usage ;;
        esac
        shift
    done
    for cmd in "${DEPENDENCIES[@]}"; do
        command -v "$cmd" >/dev/null 2>&1 || { echo "Error: $cmd is required" >&2; exit 1; }
    done
    [ -d "$APP" ] || { echo "Error: $APP missing; run scripts/build-terminal.sh first" >&2; exit 1; }

    local version commit
    version=$(/usr/libexec/PlistBuddy -c "Print :GhosttyDockVersion" "$APP/Contents/Info.plist" 2>/dev/null)
    commit=$(/usr/libexec/PlistBuddy -c "Print :GhosttyDockCommit" "$APP/Contents/Info.plist" 2>/dev/null)
    [ -n "$version" ] || { echo "Error: the app has no version; rebuild it" >&2; exit 1; }
    if [[ "$commit" == *+ ]]; then
        echo "Error: the app was built from uncommitted changes ($commit); commit and rebuild" >&2
        exit 1
    fi
    # v1.0.409 went out though the push before it had been refused: the
    # release then names a commit main does not have.
    if $publish; then
        git -C "$ROOT" fetch -q origin main && git -C "$ROOT" merge-base --is-ancestor HEAD origin/main || {
            echo "Error: this commit is not on GitHub's main; push it first" >&2
            exit 1
        }
    fi
    # A leak once grew the app to 14.5 GB; never ship one the static checks catch.
    bash "$ROOT/tests/leak-test.sh" || { echo "Error: leak-test failed; fix it before releasing" >&2; exit 1; }
    # v1.0.422 to v1.0.436 went out with a typo that stopped every install.
    bash "$ROOT/tests/install-test.sh" || { echo "Error: install-test failed; fix it before releasing" >&2; exit 1; }

    local stage="$OUT/stage"
    rm -rf "$stage" && mkdir -p "$stage/Ghostty Dock" || exit 1
    local dir="$stage/Ghostty Dock"
    ditto "$APP" "$dir/Ghostty Dock.app" || exit 1
    cp -R "$ROOT/bin" "$ROOT/scripts" "$dir/" && mkdir -p "$dir/Resources" && cp -R "$ROOT/Resources/quick-actions" "$dir/Resources/" && cp "$ROOT/install.sh" "$ROOT/get.sh" "$ROOT/README.md" "$dir/" || exit 1
    # The installer inside the app too, before signing: an app dragged out of
    # the disk image into Applications sets itself up on first launch
    # (DockSelfInstall.swift runs Contents/Resources/setup/install.sh).
    local setup="$dir/Ghostty Dock.app/Contents/Resources/setup"
    mkdir -p "$setup/Resources" && cp -R "$ROOT/bin" "$ROOT/scripts" "$setup/" &&
        cp -R "$ROOT/Resources/quick-actions" "$setup/Resources/" && cp "$ROOT/install.sh" "$setup/" || exit 1

    local signed="this Mac only"
    if [ -n "${DEVELOPER_ID:-}" ]; then
        echo "== sign: $DEVELOPER_ID"
        bash "$ROOT/scripts/sign-developer-id.sh" "$dir/Ghostty Dock.app" "$DEVELOPER_ID" || exit 1
        signed="Developer ID"
    fi
    # get.sh installs only apps signed by a certificate in its SIGNERS list.
    local certs leaf
    certs=$(mktemp -d) && (cd "$certs" && codesign -d --extract-certificates=cert "$dir/Ghostty Dock.app" 2>/dev/null) &&
        leaf=$(shasum -a 1 "$certs/cert0" | awk '{print $1}')
    rm -rf "$certs"
    if [ -z "$leaf" ] || ! grep -q "^ *$leaf" "$ROOT/get.sh"; then
        echo "Error: the app is signed by a certificate get.sh does not trust (${leaf:-none})." >&2
        echo "       Add its SHA-1 to SIGNERS in get.sh, commit, push and release once before switching to it." >&2
        exit 1
    fi
    # As a Mac installs it: the app's own setup re-signs it or not, then it
    # must still start (1.0.470 was re-signed and could not load Sparkle).
    local trial
    trial=$(mktemp -d) && mkdir -p "$trial/home" && ditto "$dir/Ghostty Dock.app" "$trial/Ghostty Dock.app" || exit 1
    if [ -n "${DEVELOPER_ID:-}" ]; then
        HOME="$trial/home" bash "$setup/scripts/sign-local.sh" "$trial/Ghostty Dock.app" >/dev/null 2>&1
        "$trial/Ghostty Dock.app/Contents/MacOS/Ghostty Dock" +version >/dev/null 2>&1 ||
            { rm -rf "$trial"; echo "Error: the app does not start once installed" >&2; exit 1; }
        echo "== installed as a Mac installs it, it starts"
    fi
    rm -rf "$trial"

    local zip="$OUT/Ghostty-Dock-$version.zip"
    rm -f "$zip"
    (cd "$stage" && ditto -c -k --keepParent "Ghostty Dock" "$zip") || exit 1

    if [ -n "${DEVELOPER_ID:-}" ] && [ -n "${NOTARY_PROFILE:-}" ]; then
        echo "== notarize"
        xcrun notarytool submit "$zip" --keychain-profile "$NOTARY_PROFILE" --wait || exit 1
        xcrun stapler staple "$dir/Ghostty Dock.app" || exit 1
        rm -f "$zip" && (cd "$stage" && ditto -c -k --keepParent "Ghostty Dock" "$zip") || exit 1
        signed="Developer ID, notarized"
    fi
    # The disk image: the app and an Applications shortcut, to drag one onto
    # the other. The app sets itself up on first launch.
    local dmg="$OUT/Ghostty-Dock-$version.dmg"
    rm -f "$dmg"
    bash "$ROOT/scripts/make-dmg.sh" "$dir/Ghostty Dock.app" "Ghostty Dock" "$dmg" || exit 1
    if [ -n "${DEVELOPER_ID:-}" ]; then
        codesign --force --timestamp --sign "$DEVELOPER_ID" "$dmg" || exit 1
        if [ -n "${NOTARY_PROFILE:-}" ]; then
            echo "== notarize dmg"
            xcrun notarytool submit "$dmg" --keychain-profile "$NOTARY_PROFILE" --wait || exit 1
            xcrun stapler staple "$dmg" || exit 1
        fi
    fi
    rm -rf "$stage"
    echo "== $zip ($signed)"
    echo "== $dmg"
    [ "$signed" = "this Mac only" ] &&
        echo "   Not Developer ID signed: macOS will refuse to open it on other Macs until they allow it in Privacy & Security." &&
        echo "   install.sh re-signs it with each Mac's own trusted certificate (scripts/sign-local.sh), so Full Disk Access sticks."

    local src
    src=$(source_bundle "$version" "$commit") || exit 1
    echo "== $src (source, for get.sh --build)"

    if $publish; then
        command -v gh >/dev/null || { echo "Error: gh is required to publish" >&2; exit 1; }
        # Under fixed names too, for get.sh's releases/latest/download link.
        cp "$zip" "$OUT/Ghostty-Dock.zip" || exit 1
        cp "$dmg" "$OUT/Ghostty-Dock.dmg" || exit 1
        cp "$src" "$OUT/Ghostty-Dock-src.tar.gz" || exit 1
        # get.sh refuses a download that does not match these.
        (cd "$OUT" && shasum -a 256 "$(basename "$zip")" >"$zip.sha256" &&
            shasum -a 256 Ghostty-Dock.zip >Ghostty-Dock.zip.sha256 &&
            shasum -a 256 Ghostty-Dock.dmg >Ghostty-Dock.dmg.sha256 &&
            shasum -a 256 Ghostty-Dock-src.tar.gz >Ghostty-Dock-src.tar.gz.sha256) || exit 1
        # What changed since the last release, for the notes and the app's
        # update banner (update.sh reads the "## What's new" list).
        local prev changes=""
        prev=$(gh release view --json targetCommitish -q .targetCommitish 2>/dev/null)
        [ -n "$prev" ] && git -C "$ROOT" cat-file -e "$prev^{commit}" 2>/dev/null &&
            changes=$(git -C "$ROOT" log --no-merges --format='- %s' "$prev..HEAD" | head -40)
        latest_json "$version" "$commit" "$changes" >"$OUT/latest.json" || exit 1
        gh release create "v$version" "$zip" "$zip.sha256" "$OUT/Ghostty-Dock.zip" "$OUT/Ghostty-Dock.zip.sha256" \
            "$OUT/Ghostty-Dock.dmg" "$OUT/Ghostty-Dock.dmg.sha256" \
            "$OUT/Ghostty-Dock-src.tar.gz" "$OUT/Ghostty-Dock-src.tar.gz.sha256" "$OUT/latest.json" \
            --target "$(git -C "$ROOT" rev-parse HEAD)" \
            --title "Ghostty Dock $version" --notes "$(release_notes "$commit" "$signed" "$changes")" || exit 1
        # brew install --cask andrewbakercloudscale/tap/ghostty-dock. The
        # release is out either way, so a tap failure only warns.
        "$ROOT/scripts/update-tap.sh" "$version" ||
            echo "Warning: Homebrew tap not updated; run scripts/update-tap.sh $version" >&2
    fi
}

function linux_usage() {
    cat <<EOM

Packages Ghostty Dock for Linux into build/release/Ghostty-Dock-linux-<arch>-<version>.tar.gz.

usage: ${SCRIPT_NAME} [options]

options:
    --publish      Add it to the GitHub release of the same version (needs gh,
                   and GHOSTTY_DOCK_ALLOW_PUBLISH=1: never without the maintainer's say)
    -h|--help      Show this help message

EOM
    exit 1
}

function linux_release() {
    local publish=false cmd
    while [ $# -gt 0 ]; do
        case "$1" in
        --publish) publish=true ;;
        -h | --help) linux_usage ;;
        *) echo "Unknown option: $1" >&2; linux_usage ;;
        esac
        shift
    done
    if $publish && [ "${GHOSTTY_DOCK_ALLOW_PUBLISH:-}" != 1 ]; then
        echo "Error: --publish is off on Linux: Linux builds are published only with the maintainer's say." >&2
        echo "       With it, run again with GHOSTTY_DOCK_ALLOW_PUBLISH=1." >&2
        exit 1
    fi
    for cmd in git tar jq sha256sum; do
        command -v "$cmd" >/dev/null 2>&1 || { echo "Error: $cmd is required" >&2; exit 1; }
    done
    local app="${XDG_DATA_HOME:-$HOME/.local/share}/ghostty-dock"
    [ -x "$app/bin/ghostty" ] && [ -f "$app/version.env" ] ||
        { echo "Error: $app missing; run ./install.sh first" >&2; exit 1; }
    local version commit arch
    version=$(sed -n 's/^version=//p' "$app/version.env")
    commit=$(sed -n 's/^commit=//p' "$app/version.env")
    arch=$(uname -m)
    [ -n "$version" ] && [ "$version" != 1.0.0 ] || { echo "Error: the app has no version; reinstall it" >&2; exit 1; }
    if [[ "$commit" == *+ ]] || [ "$commit" = unknown ]; then
        echo "Error: the app was built from uncommitted changes ($commit); commit and reinstall" >&2
        exit 1
    fi
    echo "== tests/leak-test.sh is macOS only; skipped"

    local stage="$OUT/stage-linux"
    rm -rf "$stage" && mkdir -p "$stage/Ghostty Dock/app" || exit 1
    local dir="$stage/Ghostty Dock" part
    for part in bin share lib version.env; do
        [ -e "$app/$part" ] && { cp -a "$app/$part" "$dir/app/" || exit 1; }
    done
    # Its launch files name this machine's install; install.sh puts each
    # machine's own back in place of @APP@.
    local f
    while IFS= read -r f; do
        # Ghostty 1.4 writes a bare "ghostty" (found on PATH, so maybe a
        # stock Ghostty): this app's own, by its full path.
        sed -i -E -e "s|$app/|@APP@/|g" -e 's#^(Exec|ExecStart)=ghostty( |$)#\1=@APP@/bin/ghostty\2#' "$f" || exit 1
    done < <(grep -rlF "$app/" "$dir/app/share" 2>/dev/null)
    cp -R "$ROOT/bin" "$ROOT/scripts" "$ROOT/linux" "$ROOT/hold" "$dir/" &&
        mkdir -p "$dir/Resources" "$dir/docs" && cp "$ROOT/Resources/AppIcon.icns" "$dir/Resources/" &&
        cp "$ROOT/docs/icon.png" "$dir/docs/" && cp "$ROOT/install.sh" "$ROOT/get.sh" "$ROOT/README.md" "$dir/" || exit 1
    local tgz="$OUT/Ghostty-Dock-linux-$arch-$version.tar.gz"
    rm -f "$tgz"
    tar -czf "$tgz" -C "$stage" "Ghostty Dock" || exit 1
    rm -rf "$stage"
    (cd "$OUT" && sha256sum "$(basename "$tgz")" >"$tgz.sha256") || exit 1
    echo "== $tgz (not codesigned: Linux)"
    local src
    src=$(source_bundle "$version" "${commit%+}") || exit 1
    (cd "$OUT" && sha256sum "$(basename "$src")" >"$src.sha256") || exit 1
    echo "== $src (source, for get.sh on Linux and Macs that build)"
    $publish || return 0

    command -v gh >/dev/null || { echo "Error: gh is required to publish" >&2; exit 1; }
    gh release view "v$version" >/dev/null 2>&1 || {
        echo "Error: GitHub has no release v$version; publish the Mac release first (a Linux-only one would become \"latest\")" >&2
        exit 1
    }
    gh release upload "v$version" "$tgz" "$tgz.sha256" || exit 1
    echo "== added to release v$version"
}

# Commit $2's tracked files as "Ghostty Dock/", plus source.env with its
# version (a build without git history cannot count commits). Prints its path.
function source_bundle() {
    local version="$1" commit="$2" stage="$OUT/src-stage" out="$OUT/Ghostty-Dock-src-$1.tar.gz"
    rm -rf "$stage" && mkdir -p "$stage/Ghostty Dock" || return 1
    git -C "$ROOT" archive "$commit" | tar -x -C "$stage/Ghostty Dock" || return 1
    printf 'version=%s\ncount=%s\ncommit=%s\n' "$version" "${version##*.}" "$commit" >"$stage/Ghostty Dock/source.env" || return 1
    rm -f "$out"
    COPYFILE_DISABLE=1 tar -czf "$out" -C "$stage" "Ghostty Dock" || return 1
    rm -rf "$stage"
    echo "$out"
}

# latest.json, which a mirror serves so the app can see what is newest:
# version, commit, when, and the changes ($3, one "- " line each).
function latest_json() {
    jq -n --arg v "$1" --arg c "$2" --arg d "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" --arg ch "$3" \
        '{version: $v, commit: $c, published: $d,
          changes: ($ch | split("\n") | map(select(length > 0) | ltrimstr("- ")))}'
}

function release_notes() {
    [ -n "${3:-}" ] && printf "## What's new\n\n%s\n\n" "$3"
    cat <<EOM
Built from $1. Signed: $2. Needs a Mac with Apple silicon.

**Install:** open Terminal and paste

\`\`\`
curl -fsSL https://raw.githubusercontent.com/andrewbakercloudscale/ghossty-dock/main/get.sh | bash
\`\`\`

Or download **Ghostty-Dock.zip** below, unzip it, and run \`bash "Ghostty Dock/install.sh"\`; or download **Ghostty-Dock.dmg**, open it, drag Ghostty Dock onto Applications and open it. $(notarized_note "$2")
EOM
}

# What a downloaded zip needs before macOS opens it, by how it was signed.
function notarized_note() {
    if [[ "$1" == *notarized* ]]; then
        echo "It is signed with Developer ID and notarized by Apple, so macOS opens it without asking."
    else
        echo "This one is not notarized: allow it in System Settings → Privacy & Security first (the curl line above needs no such step)."
    fi
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
