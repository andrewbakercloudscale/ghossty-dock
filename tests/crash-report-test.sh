#!/usr/bin/env bash

# Tests the crash reports Ghostty Dock shows at launch (DockCrashReport.swift):
# its own and its tab holders' crash reports are found and made readable
# (what happened, the crashed thread's stack), and other programs' reports,
# hangs and stock Ghostty's are left alone. Reads made-up .ips files in a
# temporary folder, so it crashes nothing. macOS only; needs the patch
# applied to vendor/ghostty.

SCRIPT_NAME=$(basename "$0")
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SOURCE="$ROOT/vendor/ghostty/macos/Sources/Features/Dock/DockCrashReport.swift"
PASSED=0
FAILED=0

function usage() {
    cat <<EOM

Tests the crash report reader. Exits non-zero on any failure.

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

function has() {
    if grep -qE -- "$3" <<<"$2"; then check "$1" yes yes; else check "$1" "missing /$3/" found; fi
}

# A report: $1 file, $2 header name, $3 bundle id, $4 bug type.
function ips() {
    jq -cn --arg n "$2" --arg b "$3" --arg t "$4" \
        '{app_name: $n, name: $n, bug_type: $t, timestamp: "2026-12-02 12:00:00.00 +0200",
          app_version: "1.3.1", build_version: "1.0.323", os_version: "macOS 27.2"} + (if $b == "" then {} else {bundleID: $b} end)' >"$1"
    jq -cn '{exception: {type: "EXC_BREAKPOINT", signal: "SIGTRAP"},
             termination: {namespace: "SIGNAL", indicator: "Trace/BPT trap: 5"},
             asi: {"libswiftCore.dylib": ["Fatal error: Index out of range"]},
             faultingThread: 1,
             usedImages: [{name: "Ghostty Dock"}, {name: "libswiftCore.dylib"}],
             threads: [{frames: []},
                       {queue: "com.apple.main-thread",
                        frames: [{imageIndex: 1, symbol: "_assertionFailure", symbolLocation: 236},
                                 {imageIndex: 0, symbol: "DockSessions.refresh()", symbolLocation: 88},
                                 {imageIndex: 0, imageOffset: 4096}]}]}' >>"$1"
}

function main() {
    case "${1:-}" in -h | --help) usage ;; esac
    [ -f "$SOURCE" ] || { echo "$SOURCE is missing: apply the patch first" >&2; exit 1; }
    local tmp
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    swiftc -o "$tmp/read" "$ROOT/tests/crash-report/main.swift" "$SOURCE" 2>"$tmp/build.log" ||
        { cat "$tmp/build.log" >&2; exit 1; }
    mkdir "$tmp/reports"
    ips "$tmp/reports/Ghostty Dock-2026-12-02-120000.ips" "Ghostty Dock" consulting.cloudscale.ghosttydock 309
    ips "$tmp/reports/ghostty-2026-12-02-110000.ips" ghostty consulting.cloudscale.ghosttydock 309
    ips "$tmp/reports/ghostty-dock-hold-2026-12-02-100000.ips" ghostty-dock-hold "" 309
    ips "$tmp/reports/ghostty-2026-12-02-090000.ips" ghostty com.mitchellh.ghostty 309
    ips "$tmp/reports/Other-2026-12-02-080000.ips" Other com.example.other 309
    ips "$tmp/reports/Ghostty Dock-hang.ips" "Ghostty Dock" consulting.cloudscale.ghosttydock 298
    printf 'not json\n' >"$tmp/reports/broken.ips"
    touch -t 202612021200 "$tmp/reports/Ghostty Dock-2026-12-02-120000.ips"
    touch -t 202612021100 "$tmp/reports/ghostty-2026-12-02-110000.ips"
    touch -t 202612021000 "$tmp/reports/ghostty-dock-hold-2026-12-02-100000.ips"

    local out
    out=$(GHOSTTY_DOCK_CRASH_REPORTS="$tmp/reports" "$tmp/read" 2>&1)
    check "its own, the old program name's and the holder's, newest first" "$(grep '^== ' <<<"$out" | tr '\n' '|')" \
        "== Ghostty Dock-2026-12-02-120000.ips|== ghostty-2026-12-02-110000.ips|== ghostty-dock-hold-2026-12-02-100000.ips|"
    has "says what crashed" "$out" "^Ghostty Dock crashed: 2026-12-02 12:00"
    has "a holder's says so" "$out" "^A tab's holder \(ghostty-dock-hold\) crashed"
    has "the version" "$out" "^Version: 1.0.323 \(Ghostty 1.3.1\)"
    has "the exception" "$out" "^Exception: EXC_BREAKPOINT SIGTRAP"
    has "the reason" "$out" "^Reason: Fatal error: Index out of range"
    has "the crashed thread" "$out" "^Crashed thread 1 \(com.apple.main-thread\):"
    has "its frames, with symbols" "$out" "^  1  Ghostty Dock  DockSessions.refresh\(\) \+ 88"
    has "and without" "$out" "^  2  Ghostty Dock  \+0x1000"
    has "where the report is" "$out" "^Report: .*Ghostty Dock-2026-12-02-120000.ips"

    echo
    echo "$PASSED passed, $FAILED failed"
    [ "$FAILED" -eq 0 ]
}

main "$@"
