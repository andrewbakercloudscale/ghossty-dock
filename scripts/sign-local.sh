#!/bin/bash
# Re-signs an installed Ghostty Dock with this Mac's own trusted "Ghostty Dock
# Local" certificate, unless it carries a Developer ID signature already.
#
# A release built without a Developer ID is signed with its maintainer's local
# certificate, which no other Mac trusts. macOS's privacy service rejects such a
# signature and keeps switching Full Disk Access back off, so every session asks
# for every folder again. Signed here, with a certificate this Mac trusts and
# that stays the same across updates, the grants stick. Called by install.sh.
#
# With sign_identity in update.conf (scripts/update-config.sh), it signs with
# that identity instead, whatever signed the app: an organisation's own
# Developer ID, say.
set -uo pipefail

NAME="Ghostty Dock Local"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

function usage() {
    echo "usage: $(basename "$0") [-h] <path/to/Ghostty Dock.app>"
    echo "  re-sign the app with this Mac's '$NAME' certificate (skipped for Developer ID builds)"
    exit 0
}

function sign() {
    # A Developer ID signature needs a secure timestamp to be notarized.
    local stamp=()
    [[ "$NAME" == "Developer ID Application:"* ]] && stamp=(--timestamp)
    codesign --force --options runtime --preserve-metadata=identifier,entitlements,flags \
        ${stamp[@]+"${stamp[@]}"} --sign "$NAME" "$@" || exit 1
}

# The SHA-1 of the certificate that signed app $1.
function leaf_of() {
    codesign -d -r- "$1" 2>&1 | sed -n 's/.*certificate leaf = H"\([0-9a-f]*\)".*/\1/p'
}

function main() {
    case "${1:-}" in -h | --help | "") usage ;; esac
    local app="$1"
    [ -d "$app" ] || { echo "Error: no app at $app" >&2; exit 1; }

    # shellcheck source=update-config.sh
    source "$ROOT/scripts/update-config.sh" && dock_update_config
    if [ -n "${DOCK_SIGN_IDENTITY:-}" ]; then
        NAME="$DOCK_SIGN_IDENTITY"
        grep -qF "\"$NAME\"" <<<"$(security find-identity -v -p codesigning)" || {
            echo "Error: sign_identity '$NAME' is not a valid codesigning identity on this Mac" >&2
            exit 1
        }
    elif grep -q '^Authority=Developer ID Application:' <<<"$(codesign -dvv "$app" 2>&1)"; then
        echo "== Developer ID signed: keeping its signature"
        return 0
    fi

    if [ -z "${DOCK_SIGN_IDENTITY:-}" ]; then
        bash "$ROOT/scripts/make-sign-id.sh" || exit 1
        grep -q "\"$NAME\"" <<<"$(security find-identity -v -p codesigning)" || {
            echo "Error: '$NAME' is not trusted for code signing; Full Disk Access would not stick" >&2
            exit 1
        }
    fi
    # This Mac's certificate already signed it: nothing to do, and re-signing
    # would only change the hash for no reason.
    local mine have
    mine=$(security find-identity -v -p codesigning | grep -F "\"$NAME\"" | awk '{print tolower($2); exit}')
    have=$(leaf_of "$app")
    if [ -n "$mine" ] && [ "$mine" = "$have" ]; then
        echo "== already signed with '$NAME'"
        return 0
    fi

    echo "== signing with '$NAME' so macOS keeps its permissions"
    # Inside out: nested code first, the app's own seal last.
    local item
    for item in "$app/Contents/Frameworks/"*.framework; do
        [ -e "$item" ] && sign --deep "$item"
    done
    for item in "$app/Contents/Frameworks/"*.app; do
        [ -e "$item" ] && sign "$item"
    done
    [ -f "$app/Contents/MacOS/ghostty-dock-hold" ] && sign "$app/Contents/MacOS/ghostty-dock-hold"
    sign "$app"
    codesign --verify --deep --strict "$app" || exit 1
}

main "$@"
