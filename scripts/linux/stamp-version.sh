#!/usr/bin/env bash

# Stamps Ghostty Dock's own version beside a Linux build, as
# build-terminal.sh writes it into the Mac app's Info.plist: 1.0.<commits>,
# the commit it was built from ("+" when the working tree had changes), the
# clone it came from (which About → Update pulls and rebuilds) and when.
#
#   scripts/linux/stamp-version.sh <tree>   writes <tree>/zig-out/share/ghostty-dock/version.env
#
# dock-build.sh runs it after each build. The app reads it from
# <prefix>/share/ghostty-dock/version.env beside its bin/ (dock_about.zig).

set -u
ROOT=$(cd "$(dirname "$0")/../.." && pwd)

function main() {
    [ $# -ge 1 ] || { echo "usage: $(basename "$0") <tree>" >&2; exit 1; }
    local tree out count sha
    tree=$(cd "$1" 2>/dev/null && pwd) || { echo "no tree at $1" >&2; exit 1; }
    if [ ! -e "$ROOT/.git" ] && [ -f "$ROOT/source.env" ]; then
        # A release's source (scripts/release.sh writes source.env): no history.
        count=$(sed -n 's/^count=\([0-9]*\)$/\1/p' "$ROOT/source.env")
        sha=$(sed -n 's/^commit=\([0-9a-f]*\)$/\1/p' "$ROOT/source.env")
    else
        count=$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null)
        sha=$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null)
        [ -n "$sha" ] && [ -n "$(git -C "$ROOT" status --porcelain -- . ':!vendor' 2>/dev/null)" ] && sha="$sha+"
    fi
    [ -n "$count" ] && [ -n "$sha" ] || { echo "$(basename "$0"): no commit count or commit for $ROOT" >&2; exit 1; }
    out="$tree/zig-out/share/ghostty-dock"
    mkdir -p "$out" || exit 1
    {
        printf 'version=1.0.%s\n' "$count"
        printf 'commit=%s\n' "$sha"
        printf 'source=%s\n' "$ROOT"
        printf 'built=%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    } >"$out/version.env.tmp" && mv "$out/version.env.tmp" "$out/version.env" || exit 1
    echo "== stamped 1.0.$count ($sha)"
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
