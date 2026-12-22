#!/bin/bash
# Signs a copy of Ghostty Dock.app with a Developer ID, ready for Apple's
# notary service: each nested part on its own, innermost first, with the
# hardened runtime and a secure timestamp, keeping the entitlements it has.
# codesign --deep would drop them: Chromium's helpers then can't run
# JavaScript, and the shells can't ask for the camera or microphone.
#
# All but one: disable-library-validation, which a build signed with this
# Mac's own certificate needs (it has no team) and a Developer ID build does
# not (every library in it is signed by the same team). Without it, macOS
# loads no library into the app or its helpers that this team did not sign.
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
    grep -qF "$id" <<<"$(security find-identity -v -p codesigning)" || { echo "Error: '$id' is not in the keychain" >&2; exit 1; }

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
    lv_check "$app" "$id" || exit 1
    after=$(entitled "$app")
    [ "$before" = "$after" ] || { echo "Error: signing changed the entitlements" >&2; diff <(echo "$before") <(echo "$after") >&2; exit 1; }
    echo "== signed with '$id'"
}

LV_KEY="com.apple.security.cs.disable-library-validation"

function sign() {
    local keep=(--preserve-metadata=identifier,entitlements) plist
    plist=$(mktemp "${TMPDIR:-/tmp}/ghostty-dock-ent.XXXXXX")
    if codesign -d --entitlements - --xml "$1" 2>/dev/null >"$plist" && [ -s "$plist" ] &&
        /usr/libexec/PlistBuddy -c "Print :$LV_KEY" "$plist" >/dev/null 2>&1; then
        /usr/libexec/PlistBuddy -c "Delete :$LV_KEY" "$plist" >/dev/null || exit 1
        keep=(--preserve-metadata=identifier --entitlements "$plist")
    fi
    codesign --force --options runtime --timestamp "${keep[@]}" \
        --sign "$2" "$1" 2>/tmp/ghostty-dock-sign.$$ || { cat /tmp/ghostty-dock-sign.$$ >&2; rm -f /tmp/ghostty-dock-sign.$$ "$plist"; exit 1; }
    rm -f /tmp/ghostty-dock-sign.$$ "$plist"
}

# Proof the app runs without disable-library-validation: no program in it
# keeps it, every program is this team's, and a program signed like the app
# (hardened runtime, no exceptions) can load its Chromium libraries.
function lv_check() {
    local app="$1" id="$2" item team teams probe
    for item in "$app" "$app/Contents/Frameworks/"*.app; do
        if grep -q "$LV_KEY" <<<"$(codesign -d --entitlements - --xml "$item" 2>/dev/null)"; then
            echo "Error: $(basename "$item") still has $LV_KEY" >&2
            return 1
        fi
    done
    teams=$(find "$app/Contents" -type f -print0 | xargs -0 file --separator '|' 2>/dev/null |
        awk -F'|' '/Mach-O/ && !/for architecture/ {print $1}' | while IFS= read -r item; do
            codesign -dv "$item" 2>&1 | sed -n 's/^TeamIdentifier=//p'
        done | sort -u)
    [ "$(wc -l <<<"$teams" | tr -d ' ')" = 1 ] && [ "$teams" != "not set" ] ||
        { echo "Error: the app's programs are not all one team's: $teams" >&2; return 1; }
    probe=$(mktemp -d "${TMPDIR:-/tmp}/ghostty-dock-lv.XXXXXX")
    printf '%s\n' '#include <dlfcn.h>' '#include <stdio.h>' \
        'int main(int c, char **v) { for (int i = 1; i < c; i++) if (!dlopen(v[i], RTLD_NOW)) { fprintf(stderr, "%s\n", dlerror()); return 1; } return 0; }' \
        >"$probe/lv.c"
    clang -o "$probe/lv" "$probe/lv.c" &&
        codesign --force --options runtime --sign "$id" "$probe/lv" 2>/dev/null &&
        "$probe/lv" "$app/Contents/Frameworks/Chromium Embedded Framework.framework/Chromium Embedded Framework" \
            "$app/Contents/Frameworks/DockBrowser.framework/DockBrowser" ||
        { echo "Error: a library in the app does not load without $LV_KEY" >&2; rm -rf "$probe"; return 1; }
    rm -rf "$probe"
    echo "== library validation: on, and the app's libraries load under it"
}

# Each program's entitlements, to compare before and after.
function entitled() {
    local item
    for item in "$1" "$1/Contents/MacOS/ghostty-dock-hold" "$1/Contents/Frameworks/"*.app; do
        echo "$(basename "$item"): $(codesign -d --entitlements - --xml "$item" 2>/dev/null |
            plutil -convert json -o - - 2>/dev/null | jq -cS "del(.[\"$LV_KEY\"])" | shasum | cut -c1-12)"
    done
}

main "$@"
