#!/usr/bin/env bash

# Tests which get.sh a release install's update runs (scripts/update.sh
# --install): main's newest from GitHub, so an old install's own copy cannot
# hold it back; this install's copy when GitHub can't be read, hands back
# something that is not get.sh, a mirror is set, or the newest one fails.
# curl, get.sh and the restart script are stand-ins in a throwaway HOME, so
# nothing is downloaded or installed.

SCRIPT_NAME=$(basename "$0")
ROOT=$(cd "$(dirname "$0")/.." && pwd)
PASSED=0
FAILED=0

function usage() {
    cat <<EOM

Tests which get.sh an update runs. Exits non-zero on any failure.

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

# Runs an update in a fresh release install and prints which get.sh ran
# ("newest", "local", space separated), then "ok" or "failed".
#   $1  what the stand-in curl serves: good, bad (not get.sh), broken (fails), none (unreachable)
#   $2  whether this install's get.sh succeeds: ok or fail
#   $3  the mirror URL in update.conf, or empty
function run_update() {
    local serve=$1 local_result=$2 mirror=$3
    local tmp
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/ghostty-dock-update-test.XXXXXX") || exit 1
    local home="$tmp/home" install="$tmp/install"
    mkdir -p "$home/.local/bin" "$home/.config/ghostty-dock" "$install/scripts" || exit 1
    cp "$ROOT/scripts/update.sh" "$ROOT/scripts/update-config.sh" "$install/scripts/" || exit 1
    local ran="$tmp/ran"

    # This install's get.sh (a release install: no .git).
    cat >"$install/get.sh" <<EOF
#!/usr/bin/env bash
echo -n "local " >>"$ran"
[ "$local_result" = ok ]
EOF
    printf '#!/usr/bin/env bash\nexit 0\n' >"$install/scripts/restart-dock.sh"
    chmod +x "$install/scripts/restart-dock.sh"

    # curl: serves the newest get.sh, as told.
    cat >"$home/.local/bin/curl" <<EOF
#!/usr/bin/env bash
out=""
while [ \$# -gt 0 ]; do [ "\$1" = -o ] && { out=\$2; shift; }; shift; done
case "$serve" in
none) exit 6 ;;
bad) echo '<html>rate limited</html>' >"\$out" ;;
good | broken)
    cat >"\$out" <<'GET'
#!/usr/bin/env bash
SIGNERS=(
)
GET
    if [ "$serve" = good ]; then
        echo 'echo -n "newest " >>"$ran"' >>"\$out"
    else
        echo 'echo -n "newest " >>"$ran"; exit 1' >>"\$out"
    fi ;;
esac
EOF
    chmod +x "$home/.local/bin/curl"
    [ -n "$mirror" ] && echo "url=$mirror" >"$home/.config/ghostty-dock/update.conf"

    local result=ok
    HOME="$home" DOCK_MANAGED_CONF="$tmp/no-managed.conf" XDG_CONFIG_HOME="" \
        bash "$install/scripts/update.sh" --install >/dev/null 2>&1 || result=failed
    echo "$(cat "$ran" 2>/dev/null)$result"
    rm -rf "$tmp"
}

function main() {
    [ $# -eq 0 ] || usage
    check "GitHub has a newer get.sh: it runs" "$(run_update good ok '')" "newest ok"
    check "GitHub unreachable: this install's runs" "$(run_update none ok '')" "local ok"
    check "GitHub answers with something else: this install's runs" "$(run_update bad ok '')" "local ok"
    check "the newest fails: this install's runs after it" "$(run_update broken ok '')" "newest local ok"
    check "both fail: the update fails" "$(run_update broken fail '')" "newest local failed"
    check "a mirror is set: GitHub is not asked" "$(run_update good ok 'https://example.invalid/dock')" "local ok"

    echo
    echo "$PASSED passed, $FAILED failed"
    [ "$FAILED" -eq 0 ]
}

main "$@"
