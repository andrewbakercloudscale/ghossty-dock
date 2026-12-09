#!/usr/bin/env bash

# Runs every tests/linux/*-test.sh one after another, each under its own
# time limit, prints a summary, and exits non-zero if any failed. Each test
# runs itself under Xvfb and a private D-Bus session (tests/linux/lib.sh),
# so this needs no display; CI runs it after scripts/linux/build.sh.
#
#   bash tests/linux/run-all.sh                 # every test
#   bash tests/linux/run-all.sh core stress     # only core-test.sh and stress-test.sh
#   bash tests/linux/run-all.sh --list
#
# Logs: build/test-logs/linux/<name>.log (also shown as the test runs).

set -u
SCRIPT_NAME=$(basename "$0")
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
TEST_DIR=${RUN_ALL_DIR:-$ROOT/tests/linux}
LOG_DIR=${RUN_ALL_LOGS:-$ROOT/build/test-logs/linux}
LIMIT=${RUN_ALL_TIMEOUT:-900}

function usage() {
    cat <<EOM

Runs the headless Linux GUI tests (tests/linux/*-test.sh) and sums them up.
Exits non-zero if any test fails or runs out of time.

usage: ${SCRIPT_NAME} [options] [name...]

    name           only these tests (core or core-test or core-test.sh)

options:
    --list         Print the tests it would run and stop
    -h|--help      Show this help message

environment:
    DOCK_BIN         the app to test (default vendor/ghostty/zig-out/bin/ghostty)
    RUN_ALL_TIMEOUT  seconds each test may take (default 900)

EOM
    exit 1
}

function main() {
    local list=false names=() a
    while [ $# -gt 0 ]; do
        case "$1" in
        --list) list=true ;;
        -h | --help) usage ;;
        -*) echo "Unknown option: $1" >&2; usage ;;
        *) a=${1%.sh}; names+=("${a%-test}") ;;
        esac
        shift
    done
    command -v timeout >/dev/null || { echo "$SCRIPT_NAME: timeout (coreutils) is required" >&2; exit 1; }

    local tests=() f base n
    for f in "$TEST_DIR"/*-test.sh; do
        [ -f "$f" ] || continue
        base=$(basename "$f" -test.sh)
        if [ ${#names[@]} -gt 0 ]; then
            local want=false
            for n in "${names[@]}"; do [ "$n" = "$base" ] && want=true; done
            $want || continue
        fi
        tests+=("$f")
    done
    if [ ${#tests[@]} -eq 0 ]; then
        echo "$SCRIPT_NAME: no tests to run in $TEST_DIR" >&2
        exit 1
    fi
    if $list; then
        printf '%s\n' "${tests[@]}"
        exit 0
    fi
    mkdir -p "$LOG_DIR" || exit 1

    local summary=() failed=0 start rc secs log
    for f in "${tests[@]}"; do
        base=$(basename "$f" .sh)
        log="$LOG_DIR/$base.log"
        echo "=== $base"
        start=$SECONDS
        # --kill-after: a test that ignores TERM (or its app) still goes.
        # Each test runs in its own session, and whatever it leaves running
        # is ended with it: a leftover holding the output pipe used to keep
        # the run waiting until it exited on its own (10 minutes, once).
        : >"$log"
        tail -n +1 -f "$log" &
        local tailer=$!
        setsid timeout --kill-after=20 "$LIMIT" bash "$f" </dev/null >>"$log" 2>&1 &
        local leader=$!
        wait "$leader"
        rc=$?
        kill -- -"$leader" 2>/dev/null
        sleep 0.3
        kill "$tailer" 2>/dev/null
        wait "$tailer" 2>/dev/null
        secs=$((SECONDS - start))
        if [ "$rc" -eq 0 ]; then
            summary+=("ok    $base (${secs}s)")
        elif [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then
            summary+=("FAIL  $base: timed out after ${LIMIT}s")
            failed=$((failed + 1))
        else
            summary+=("FAIL  $base: exit $rc (${secs}s, log ${log#"$ROOT"/})")
            failed=$((failed + 1))
        fi
    done

    echo
    echo "=== summary"
    printf '%s\n' "${summary[@]}"
    echo "== $((${#tests[@]} - failed)) of ${#tests[@]} passed"
    [ "$failed" -eq 0 ]
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
