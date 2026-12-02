#!/usr/bin/env bash

# Tests where updates come from (scripts/update-config.sh): which config
# wins, what is refused, that get.sh carries the same reader, and that
# update.sh --check reads a mirror's latest.json. s3:// is read through a
# stand-in aws command that copies from a folder, so nothing leaves the Mac.

SCRIPT_NAME=$(basename "$0")
ROOT=$(cd "$(dirname "$0")/.." && pwd)
PASSED=0
FAILED=0

function usage() {
    cat <<EOM

Tests the update source config. Exits non-zero on any failure.

usage: ${SCRIPT_NAME}

EOM
    exit 1
}

function check() {
    local name=$1 got=$2 want=$3
    if [ "$got" = "$want" ]; then
        echo "PASS $name"
        PASSED=$((PASSED + 1))
    else
        echo "FAIL $name: got '$got', want '$want'"
        FAILED=$((FAILED + 1))
    fi
}

# Prints "url|mode|signers|identity|managed" for the given files and environment.
function config() {
    (
        unset GHOSTTY_DOCK_UPDATE_URL GHOSTTY_DOCK_UPDATE_MODE GHOSTTY_DOCK_SIGNERS GHOSTTY_DOCK_SIGN_ID
        export "$@" 2>/dev/null
        source "$ROOT/scripts/update-config.sh"
        dock_update_config
        echo "$DOCK_UPDATE_URL|$DOCK_UPDATE_MODE|${DOCK_UPDATE_SIGNERS[*]}|$DOCK_SIGN_IDENTITY|$DOCK_UPDATE_MANAGED"
    )
}

function config_error() {
    (
        export "$@"
        source "$ROOT/scripts/update-config.sh"
        dock_update_config
        dock_update_config_error
    )
}

function main() {
    case "${1:-}" in -h | --help) usage ;; esac
    local tmp
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/update-config-test.XXXXXX") || exit 1
    trap 'rm -rf "$tmp"' EXIT
    local user="$tmp/user.conf" managed="$tmp/managed.conf" none="$tmp/none.conf"

    check "defaults" "$(config DOCK_USER_CONF="$none" DOCK_MANAGED_CONF="$none")" "|download|||false"

    cat >"$user" <<'EOF'
# a comment
url = https://mirror.example.com/dock/   # trailing slash and comment
mode=build
signers = AB:CD:EF:00:11:22:33:44:55:66:77:88:99:aa:bb:cc:dd:ee:ff:00, 1111111111111111111111111111111111111111
sign_identity = "Developer ID Application: Example Ltd (AB12CD34EF)"
EOF
    check "user file" "$(config DOCK_USER_CONF="$user" DOCK_MANAGED_CONF="$none")" \
        "https://mirror.example.com/dock|build|abcdef00112233445566778899aabbccddeeff00 1111111111111111111111111111111111111111|Developer ID Application: Example Ltd (AB12CD34EF)|false"
    check "environment beats user" \
        "$(config DOCK_USER_CONF="$user" DOCK_MANAGED_CONF="$none" GHOSTTY_DOCK_UPDATE_URL=s3://env/x GHOSTTY_DOCK_UPDATE_MODE=download | cut -d'|' -f1-2)" \
        "s3://env/x|download"

    printf 'url = s3://managed/dock\nmode = download\n' >"$managed"
    check "managed beats environment and user" \
        "$(config DOCK_USER_CONF="$user" DOCK_MANAGED_CONF="$managed" GHOSTTY_DOCK_UPDATE_URL=https://env.example.com | cut -d'|' -f1,2,5)" \
        "s3://managed/dock|download|true"
    check "keys the managed file leaves out still come from the user" \
        "$(config DOCK_USER_CONF="$user" DOCK_MANAGED_CONF="$managed" | cut -d'|' -f4)" \
        "Developer ID Application: Example Ltd (AB12CD34EF)"

    check "valid config" "$(config_error DOCK_USER_CONF="$user" DOCK_MANAGED_CONF="$none")" ""
    check "bad mode refused" "$(config_error DOCK_USER_CONF="$none" DOCK_MANAGED_CONF="$none" GHOSTTY_DOCK_UPDATE_MODE=fast)" \
        "mode must be download or build, not 'fast'"
    check "http refused" "$(config_error DOCK_USER_CONF="$none" DOCK_MANAGED_CONF="$none" GHOSTTY_DOCK_UPDATE_URL=http://x)" \
        "url must start with https:// or s3://, not 'http://x'"
    check "bad signer refused" "$(config_error DOCK_USER_CONF="$none" DOCK_MANAGED_CONF="$none" GHOSTTY_DOCK_SIGNERS=abc)" \
        "signers must be certificate SHA-1s (40 hex digits), not 'abc'"

    # get.sh runs before anything is unpacked, so it carries its own copy.
    local block='/^# ---- update-config (shared with get.sh) ----$/,/^# ---- end update-config ----$/p'
    check "get.sh carries the same config reader" \
        "$(sed -n "$block" "$ROOT/get.sh" | shasum)" "$(sed -n "$block" "$ROOT/scripts/update-config.sh" | shasum)"
    check "the shared block is not empty" "$(sed -n "$block" "$ROOT/get.sh" | wc -l | tr -d ' ')" \
        "$(sed -n "$block" "$ROOT/scripts/update-config.sh" | wc -l | tr -d ' ')"

    # update.sh --check from an s3:// mirror, as a release install (no .git).
    local home="$tmp/home" install="$tmp/install" bucket="$tmp/bucket"
    mkdir -p "$home/.local/bin" "$home/.config/ghostty-dock" "$install/scripts" "$bucket/dock"
    cp "$ROOT/scripts/update.sh" "$ROOT/scripts/update-config.sh" "$install/scripts/"
    cat >"$home/.local/bin/aws" <<'EOF'
#!/bin/bash
# s3 cp [--only-show-errors] s3://bucket/key out: copies from $FAKE_S3/key.
args=(); for a in "$@"; do [[ "$a" == --* ]] || args+=("$a"); done
[ "${args[0]}" = s3 ] && [ "${args[1]}" = cp ] || exit 2
key="${args[2]#s3://*/}"
cp "$FAKE_S3/$key" "${args[3]}" 2>/dev/null || { echo "fatal error: Not Found" >&2; exit 1; }
EOF
    chmod +x "$home/.local/bin/aws"
    printf 'url = s3://bucket/dock\n' >"$home/.config/ghostty-dock/update.conf"
    jq -n '{version: "9.9.9", commit: "abcdef1234", published: "2026-12-02T10:00:00Z", changes: ["First thing", "Second thing"]}' >"$bucket/dock/latest.json"
    local out
    out=$(HOME="$home" FAKE_S3="$bucket" DOCK_MANAGED_CONF="$none" bash "$install/scripts/update.sh" --check)
    check "check names the mirror" "$(grep '^source' <<<"$out")" "$(printf 'source\ts3://bucket/dock')"
    check "check reads the version" "$(grep '^latest' <<<"$out")" "$(printf 'latest\t9.9.9\tabcdef1')"
    check "check says behind" "$(grep '^behind' <<<"$out")" "$(printf 'behind\t1')"
    check "check lists the changes" "$(grep -c '^commit' <<<"$out")" "2"
    check "a change line" "$(grep '^commit' <<<"$out" | head -1)" "$(printf 'commit\tv9.9.9\t2026-12-02T10:00:00Z\tFirst thing')"
    rm "$bucket/dock/latest.json"
    out=$(HOME="$home" FAKE_S3="$bucket" DOCK_MANAGED_CONF="$none" bash "$install/scripts/update.sh" --check)
    check "missing latest.json is an error" "$(grep '^error' <<<"$out")" "$(printf 'error\tcould not read latest.json from s3://bucket/dock')"
    printf 'mode = fast\n' >>"$home/.config/ghostty-dock/update.conf"
    out=$(HOME="$home" FAKE_S3="$bucket" DOCK_MANAGED_CONF="$none" bash "$install/scripts/update.sh" --check)
    check "a bad config fails the check" "$(grep '^error' <<<"$out")" "$(printf "error\tupdate.conf: mode must be download or build, not 'fast'")"

    # get.sh saves what it is given, for the app's Update button.
    local conf="$tmp/saved.conf"
    (
        export DOCK_USER_CONF="$conf" DOCK_MANAGED_CONF="$none"
        source "$ROOT/get.sh"
        save_setting url https://a.example.com/x
        save_setting mode build
        save_setting url https://b.example.com/y
        save_setting signers "$(printf '%040d' 1)"
    ) 2>/dev/null
    check "get.sh saves settings, replacing old values" "$(cat "$conf")" \
        "$(printf 'mode = build\nurl = https://b.example.com/y\nsigners = %040d' 1)"

    echo
    echo "$PASSED passed, $FAILED failed"
    [ "$FAILED" -eq 0 ]
}

main "$@"
