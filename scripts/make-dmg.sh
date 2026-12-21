#!/bin/bash
# Builds a drag-to-install disk image: the app on the left, an Applications
# shortcut on the right, in a fixed icon-view window. Uses dmgbuild (Python),
# kept in a private virtualenv, so no Finder scripting is needed.
#
# usage: make-dmg.sh <path/to/App.app> <volume name> <out.dmg>
set -euo pipefail

APP="$1" VOL="$2" OUT="$3"
[ -d "$APP" ] || { echo "Error: $APP missing" >&2; exit 1; }
VENV="$HOME/.cache/dmgbuild-venv"
if [ ! -x "$VENV/bin/dmgbuild" ]; then
    python3 -m venv "$VENV" && "$VENV/bin/pip" -q install dmgbuild
fi
NAME=$(basename "$APP")
SETTINGS=$(mktemp -t dmgsettings).py
cat >"$SETTINGS" <<PY
files = [defines["app"]]
symlinks = {"Applications": "/Applications"}
icon_locations = {"$NAME": (150, 170), "Applications": (450, 170)}
window_rect = ((200, 200), (600, 380))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
icon_size = 112
text_size = 13
format = "UDZO"
filesystem = "HFS+"
PY
rm -f "$OUT"
"$VENV/bin/dmgbuild" -s "$SETTINGS" -D app="$APP" "$VOL" "$OUT" >/dev/null
rm -f "$SETTINGS"
