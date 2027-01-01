#!/usr/bin/env bash

# Runs the pure-Zig dock tests of one Ghostty tree (no GTK, no app build):
# zig test on <tree>/src/apprt/gtk/dock/test.zig, under the shared build
# lock and cache like scripts/linux/dock-build.sh.
#
#   scripts/linux/dock-test.sh <tree> [zig test args, e.g. --test-filter order]

set -u
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
VENDOR="$ROOT/vendor"
[ $# -ge 1 ] || { echo "usage: $(basename "$0") <tree> [zig test args...]" >&2; exit 1; }
tree=$(cd "$1" 2>/dev/null && pwd) || { echo "no tree at $1" >&2; exit 1; }
shift
root="$tree/src/apprt/gtk/dock/test.zig"
[ -f "$root" ] || { echo "no $root" >&2; exit 1; }
exec 9>"$VENDOR/.build.lock" || exit 1
flock -w "${DOCK_LOCK_WAIT:-3600}" 9 || { echo "gave up waiting for the build lock" >&2; exit 1; }
# The agent catalogue the catalog.zig test loads.
export GHOSTTY_DOCK_CATALOG=${GHOSTTY_DOCK_CATALOG:-$ROOT/Resources/agent-catalog/catalog.json.deflate}
cd "$tree" && "$VENDOR/zig/zig" test -lc "$root" \
    --cache-dir "$VENDOR/.zig-cache" --global-cache-dir "$VENDOR/.zig-global-cache" "$@"
