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
    RUN_ALL_JOBS     tests run at once (default 3; 1 runs them one by one)

EOM
    exit 1
}

# Runs one test in its own session, so whatever it leaves running is
# ended with it (a leftover holding the output used to stall the whole run),
# then prints its log and writes its summary line to <log>.result.
function run_one() {
    local f=$1 base log start rc secs leader
    base=$(basename "$f" .sh)
    log="$LOG_DIR/$base.log"
    start=$SECONDS
    # --kill-after: a test that ignores TERM (or its app) still goes.
    # GNU's timeout where there is one: Ubuntu 25.10's default (uutils
    # 0.2) exits 125, not 124, when --kill-after's time runs out.
    setsid "$(command -v gnutimeout || echo timeout)" --kill-after=20 "$LIMIT" bash "$f" </dev/null >"$log" 2>&1 &
    leader=$!
    wait "$leader"
    rc=$?
    kill -- -"$leader" 2>/dev/null
    secs=$((SECONDS - start))
    {
        echo "=== $base (${secs}s)"
        cat "$log"
    }
    if [ "$rc" -eq 0 ]; then
        echo "ok    $base (${secs}s)" >"$LOG_DIR/$base.result"
    elif [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then
        echo "FAIL  $base: timed out after ${LIMIT}s" >"$LOG_DIR/$base.result"
    else
        echo "FAIL  $base: exit $rc (${secs}s, log ${log#"$ROOT"/})" >"$LOG_DIR/$base.result"
    fi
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

    # Up to RUN_ALL_JOBS tests at once (default 3; tests/linux/lib.sh hands
    # each headless app one of DOCK_GUI_SLOTS slots, so they never share an
    # X display). Each test's output goes to its log, shown when it ends.
    local jobs=${RUN_ALL_JOBS:-3} running=0 f
    for f in "${tests[@]}"; do
        if [ "$running" -ge "$jobs" ]; then
            wait -n
            running=$((running - 1))
        fi
        run_one "$f" &
        running=$((running + 1))
    done
    wait

    local summary=() failed=0 base line
    for f in "${tests[@]}"; do
        base=$(basename "$f" .sh)
        line=$(cat "$LOG_DIR/$base.result" 2>/dev/null || echo "FAIL  $base: no result")
        summary+=("$line")
        case "$line" in ok*) ;; *) failed=$((failed + 1)) ;; esac
        rm -f "$LOG_DIR/$base.result"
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
