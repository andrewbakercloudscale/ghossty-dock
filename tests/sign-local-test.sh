#!/usr/bin/env bash

# Tests that scripts/sign-local.sh keeps a Developer ID signature. A grep on
# codesign's output under pipefail used to fail on SIGPIPE, so every release
# install was re-signed with the Mac's own certificate; with library
# validation on, that app no longer launches. Needs the Developer ID in the
# keychain; skips without it.

ROOT=$(cd "$(dirname "$0")/.." && pwd)
ID="${DEVELOPER_ID:-Developer ID Application: Andrew Baker (6FFVAKTKNB)}"

function main() {
    case "${1:-}" in -h | --help) echo "usage: $(basename "$0")"; exit 1 ;; esac
    if ! grep -qF "$ID" <<<"$(security find-identity -v -p codesigning)"; then
        echo "skip: '$ID' is not in the keychain"
        exit 0
    fi
    local tmp out
    tmp=$(mktemp -d) && trap 'rm -rf "$tmp"' EXIT
    mkdir -p "$tmp/home" "$tmp/A.app/Contents/MacOS"
    cp /usr/bin/true "$tmp/A.app/Contents/MacOS/A"
    printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleExecutable</key><string>A</string><key>CFBundleIdentifier</key><string>test.sign-local</string></dict></plist>' \
        >"$tmp/A.app/Contents/Info.plist"
    codesign --force --options runtime --sign "$ID" "$tmp/A.app" 2>/dev/null || { echo "FAIL could not sign the test app"; exit 1; }
    out=$(HOME="$tmp/home" bash "$ROOT/scripts/sign-local.sh" "$tmp/A.app" 2>&1)
    if grep -q "Developer ID signed: keeping" <<<"$out" &&
        grep -q '^Authority=Developer ID Application:' <<<"$(codesign -dvv "$tmp/A.app" 2>&1)"; then
        echo "PASS a Developer ID app keeps its signature"
        echo "1 passed, 0 failed"
    else
        echo "FAIL a Developer ID app was re-signed: $out"
        echo "0 passed, 1 failed"
        exit 1
    fi
}

main "$@"
