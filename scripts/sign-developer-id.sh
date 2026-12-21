#!/bin/bash
# Signs a copy of Ghostty Dock.app with a Developer ID, ready for Apple's
# notary service: each nested part on its own, innermost first, with the
# hardened runtime and a secure timestamp, keeping the entitlements it has.
# codesign --deep would drop them: Chromium's helpers then can't run
# JavaScript, and the shells can't ask for the camera or microphone.
#
# Never the installed app: its permissions are tied to its signature.
set -uo pipefail

function usage() {
    echo "usage: $(basename "$0") [-h] <path/to/Ghostty Dock.app> <\"Developer ID Application: Name (TEAMID)\">"
    exit "${1:-0}"
}

function main() {
    case "${1:-}" in -h | --help) usage ;; esac
    [ $# -eq 2 ] || usage 1
    local app="${1%/}" id="$2" item kind before after
    [ -d "$app/Contents" ] || { echo "Error: no app at $app" >&2; exit 1; }
    { [ "$app" = "$HOME/Applications/Ghostty Dock.app" ] || [ "$app" = "/Applications/Ghostty Dock.app" ]; } && { echo "Error: sign a copy, not the installed app" >&2; exit 1; }
    security find-identity -v -p codesigning | grep -qF "$id" || { echo "Error: '$id' is not in the keychain" >&2; exit 1; }

    before=$(entitled "$app")
    # Loose programs and libraries, then bundles, deepest path first. A
    # bundle's main program is signed again with its bundle: harmless.
    while IFS= read -r item; do
        sign "$item" "$id"
    done < <(find "$app/Contents" -type f -print0 | xargs -0 file --separator '|' 2>/dev/null |
        awk -F'|' '/Mach-O/ && !/for architecture/ {print length($1) "\t" $1}' | sort -rn | cut -f2-)
    while IFS= read -r item; do
        sign "$item" "$id"
    done < <(find "$app/Contents" -type d \( -name '*.app' -o -name '*.xpc' -o -name '*.framework' -o -name '*.plugin' -o -name '*.appex' \) |
        awk '{n = gsub("/", "/"); print n "\t" $0}' | sort -rn | cut -f2-)
    sign "$app" "$id"

    codesign --verify --deep --strict "$app" || exit 1
    after=$(entitled "$app")
    [ "$before" = "$after" ] || { echo "Error: signing changed the entitlements" >&2; diff <(echo "$before") <(echo "$after") >&2; exit 1; }
    echo "== signed with '$id'"
}

function sign() {
    codesign --force --options runtime --timestamp --preserve-metadata=identifier,entitlements \
        --sign "$2" "$1" 2>/tmp/ghostty-dock-sign.$$ || { cat /tmp/ghostty-dock-sign.$$ >&2; rm -f /tmp/ghostty-dock-sign.$$; exit 1; }
    rm -f /tmp/ghostty-dock-sign.$$
}

# Each program's entitlements, to compare before and after.
function entitled() {
    local item
    for item in "$1" "$1/Contents/MacOS/ghostty-dock-hold" "$1/Contents/Frameworks/"*.app; do
        echo "$(basename "$item"): $(codesign -d --entitlements - --xml "$item" 2>/dev/null | shasum | cut -c1-12)"
    done
}

main "$@"
