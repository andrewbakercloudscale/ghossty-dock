#!/usr/bin/env bash
# install.sh on Linux, into a temp HOME, then --uninstall: nothing of the
# real user's is touched and nothing is left behind. No GUI.
#
#   bash tests/linux/install-test.sh [app-tree]
#
# The app tree defaults to the one DOCK_BIN lies in (vendor/ghostty/zig-out).
# Also: the GNOME keybinding (against a stand-in media-keys schema, keyfile
# backend), the launcher and icons, idempotence, undo.sh and
# ghostty-dock-open's fallback to stock Ghostty (a stand-in ghostty),
# update.sh --check reading version.env, and release.sh: --publish refused,
# a package made, installed from in a second HOME.

DOCK_ROOT=$(cd "$(dirname "$0")/../.." && pwd)
DOCK_BIN=${DOCK_BIN:-$DOCK_ROOT/vendor/ghostty/zig-out/bin/ghostty}
TREE=${1:-$(cd "$(dirname "$DOCK_BIN")/.." 2>/dev/null && pwd)}
PASSES=0
FAILS=0

function ok() { PASSES=$((PASSES + 1)); echo "ok    $*"; }
function fail() { FAILS=$((FAILS + 1)); echo "FAIL  $*"; }
function check() {
    if [ "$2" = "$3" ]; then ok "$1"; else fail "$1: got '$2', want '$3'"; fi
}

[ "$(uname -s)" = Linux ] || { echo "Linux only" >&2; exit 1; }
[ -x "$TREE/bin/ghostty" ] || { echo "no app tree at $TREE (scripts/linux/dock-build.sh first)" >&2; exit 1; }
for cmd in jq python3 gsettings glib-compile-schemas; do
    command -v "$cmd" >/dev/null || { echo "$cmd is required" >&2; exit 1; }
done

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# A private world: no claude (so no `claude mcp add`), no real config.
function world() {
    export HOME="$1"
    export XDG_CONFIG_HOME="$HOME/.config" XDG_DATA_HOME="$HOME/.local/share" XDG_STATE_HOME="$HOME/.local/state"
    export PATH="$TMP/fakebin:$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin"
    export XDG_CURRENT_DESKTOP=GNOME GSETTINGS_BACKEND=keyfile GSETTINGS_SCHEMA_DIR="$TMP/schemas" NO_COLOR=1
    unset GHOSTTY_DOCK_STATE GHOSTTY_DOCK_APP_TREE BROWSER
    mkdir -p "$HOME/.claude"
}

# Stand-ins: GNOME's media-keys schemas, and a stock ghostty that records its arguments.
mkdir -p "$TMP/schemas" "$TMP/fakebin"
cat >"$TMP/schemas/test.gschema.xml" <<'EOF'
<schemalist>
  <schema id="org.gnome.settings-daemon.plugins.media-keys" path="/org/gnome/settings-daemon/plugins/media-keys/">
    <key name="custom-keybindings" type="as"><default>[]</default></key>
  </schema>
  <schema id="org.gnome.settings-daemon.plugins.media-keys.custom-keybinding">
    <key name="name" type="s"><default>''</default></key>
    <key name="command" type="s"><default>''</default></key>
    <key name="binding" type="s"><default>''</default></key>
  </schema>
</schemalist>
EOF
glib-compile-schemas "$TMP/schemas" || exit 1
cat >"$TMP/fakebin/ghostty" <<EOF
#!/bin/bash
printf '%s\n' "\$PWD" "\$@" >"$TMP/ghostty-args"
EOF
chmod +x "$TMP/fakebin/ghostty"

world "$TMP/home"
# A Debug build's app id ends in -debug.
ID=consulting.cloudscale.ghosttydock
[ -f "$TREE/share/dbus-1/services/$ID.service" ] || ID=$ID-debug
KB=org.gnome.settings-daemon.plugins.media-keys
KBP=/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/ghostty-dock-jump/
gsettings set $KB custom-keybindings "['/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/custom0/']"
ORIGINAL='{"model":"opus","hooks":{"Stop":[{"matcher":"","hooks":[{"type":"command","command":"/usr/bin/true"}]}]}}'
echo "$ORIGINAL" >"$HOME/.claude/settings.json"

# ---- install ----
out=$(bash "$DOCK_ROOT/install.sh" --app-tree "$TREE" 2>&1)
rc=$?
check "install.sh succeeds" "$rc" 0
[ $rc -eq 0 ] || echo "$out" | sed 's/^/      /'
APP="$HOME/.local/share/ghostty-dock"
check "the app is in ~/.local/share/ghostty-dock" "$([ -x "$APP/bin/ghostty" ] && echo yes)" yes
check "version.env names the version" "$(grep -c '^version=1\.0\.[0-9][0-9]*$' "$APP/version.env")" 1
check "no launch file names the build folder" "$(grep -rlF "$TREE/" "$APP/share" 2>/dev/null | wc -l)" 0
svc="$HOME/.local/share/dbus-1/services/$ID.service"
check "the D-Bus service starts the installed app" \
    "$(sed -n 's/^Exec=\([^ ]*\).*/\1/p' "$svc" 2>/dev/null)" "$APP/bin/ghostty"
check "the systemd unit is installed" \
    "$([ -f "$HOME/.local/share/systemd/user/app-$ID.service" ] && echo yes)" yes
for f in ghostty-dock ghostty-dock-open ghostty-dock-hook ghostty-dock-context ghostty-dock-browse \
    ghostty-dock-rc-titles ghostty-dock-screen-gate ghostty-dock-browser-mcp ghostty-dock-move ghostty-dock-restart; do
    [ -x "$HOME/.local/bin/$f" ] || fail "script $f installed"
done
ok "scripts in ~/.local/bin"
desk="$HOME/.local/share/applications/$ID.desktop"
check "the launcher runs the installed app" "$(grep -c "^Exec=\"$APP/bin/ghostty\" --gtk-single-instance=true$" "$desk" 2>/dev/null)" 2
check "the launcher has no placeholders left" "$(grep -c '@APP@\|@BIN@' "$desk")" 0
check "the launcher is tied to the app's id" "$(grep -c "^StartupWMClass=$ID$" "$desk")" 1
if command -v desktop-file-validate >/dev/null; then
    check "the launcher validates" "$(desktop-file-validate "$desk" 2>&1 | grep -c error)" 0
fi
check "the launcher names the installed icon file" "$(grep -c "^Icon=$APP/share/icons/$ID.png$" "$desk")" 1
[ -s "$APP/share/icons/$ID.png" ] && ok "the launcher's icon file is there" || fail "the launcher's icon file is there"
for size in 64 128 256 512; do
    icon="$HOME/.local/share/icons/hicolor/${size}x${size}/apps/consulting.cloudscale.ghosttydock.png"
    check "a ${size}px icon from AppIcon.icns" \
        "$(python3 -c 'import struct,sys; d=open(sys.argv[1],"rb").read(24); print(struct.unpack(">I",d[16:20])[0])' "$icon" 2>/dev/null)" "$size"
done
S="$HOME/.claude/settings.json"
check "every hook event is registered" \
    "$(jq '[.hooks | (.SessionStart, .UserPromptSubmit, .PreToolUse, .PostToolUse, .Notification, .Stop, .SessionEnd)[]
        | select(any(.hooks[]; .command | endswith("/ghostty-dock-hook")))] | length' "$S")" 7
check "the question matcher is the Mac's" \
    "$(jq -r '.hooks.PreToolUse[] | select(any(.hooks[]; .command | endswith("ghostty-dock-hook"))) | .matcher' "$S")" \
    "AskUserQuestion|ExitPlanMode"
check "context and screen-gate hooks" \
    "$(jq '[.hooks[][] | .hooks[] | .command | select(test("ghostty-dock-(context|screen-gate)$"))] | length' "$S")" 3
check "BROWSER is the screen gate" "$(jq -r .env.BROWSER "$S")" "$HOME/.local/bin/ghostty-dock-screen-gate --open %s"
check "the user's own settings stay" "$(jq -c '[.model, .hooks.Stop[0].hooks[0].command]' "$S")" '["opus","/usr/bin/true"]'
check "the keybinding is added after the user's own" "$(gsettings get $KB custom-keybindings)" \
    "['/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/custom0/', '$KBP']"
check "Ctrl+Alt+J" "$(gsettings get $KB.custom-keybinding:$KBP binding)" "'<Control><Alt>j'"
check "it runs ghostty-dock focus --next" "$(gsettings get $KB.custom-keybinding:$KBP command)" \
    "'$HOME/.local/bin/ghostty-dock focus --next'"

# ---- again: nothing doubled ----
bash "$DOCK_ROOT/install.sh" --skip-app >/dev/null 2>&1
# 12: the 9 events' hook, the context, the screen gate twice (Bash, and
# the browser tools) and the repo guard.
check "a second install adds no hooks" "$(jq '[.hooks[][] | .hooks[] | select(.command | test("ghostty-dock"))] | length' "$S")" 12
check "a second install adds no keybinding" "$(gsettings get $KB custom-keybindings | grep -o ghostty-dock | wc -l)" 1

# ---- off GNOME: quietly no keybinding ----
(
    world "$TMP/kde"
    export XDG_CURRENT_DESKTOP=KDE
    out=$(bash "$DOCK_ROOT/install.sh" --skip-app 2>&1)
    check "off GNOME: installs" "$?" 0
    check "off GNOME: no keybinding, no message" "$(gsettings get $KB custom-keybindings):$(grep -c 'Ctrl+Alt+J' <<<"$out")" "@as []:0"
) | tee "$TMP/kde.out"
PASSES=$((PASSES + $(grep -c '^ok' "$TMP/kde.out"))); FAILS=$((FAILS + $(grep -c '^FAIL' "$TMP/kde.out")))

# ---- ghostty-dock-open after undo: stock Ghostty, caffeinate made Linux ----
mkdir -p "$HOME/proj" "$HOME/.local/state/ghostty-dock"
touch "$HOME/.local/state/ghostty-dock/disabled"
"$HOME/.local/bin/ghostty-dock-open" --command "caffeinate -i claude --resume x" "$HOME/proj"
sleep 0.5
check "undone: ghostty-dock-open runs stock ghostty in the folder" "$(head -1 "$TMP/ghostty-args" 2>/dev/null)" "$HOME/proj"
check "with --working-directory" "$(grep -c "^--working-directory=$HOME/proj$" "$TMP/ghostty-args")" 1
check "caffeinate does not reach Linux" "$(grep -c caffeinate "$TMP/ghostty-args")" 0
check "the command still runs claude" "$(grep -c "claude --resume x$" "$TMP/ghostty-args")" 1
rm -f "$HOME/.local/state/ghostty-dock/disabled" "$TMP/ghostty-args"

# ---- undo.sh: a recorded session reopens in stock Ghostty ----
sid=0b1d2a6e-1111-4222-8333-944455556666
printf '%s\t%s\t%s\n' "$sid" "proj" "--model opus" >"$HOME/.local/state/ghostty-dock/sessions-snapshot.tsv"
mkdir -p "$HOME/.claude/projects/-proj"
jq -nc --arg cwd "$HOME/proj" '{type: "user", cwd: $cwd}' >"$HOME/.claude/projects/-proj/$sid.jsonl"
out=$(bash "$DOCK_ROOT/scripts/undo.sh" --list 2>&1)
check "undo --list shows the session's resume" "$(grep -c "claude.* --resume $sid --model opus" <<<"$out")" 1
check "undo --list: no caffeinate on Linux" "$(grep -c caffeinate <<<"$out")" 0
out=$(bash "$DOCK_ROOT/scripts/undo.sh" 2>&1)
sleep 0.5
check "undo reopens it in its own Ghostty" "$(grep -c 'reopened in its own Ghostty' <<<"$out")" 1
check "undo: in its folder, resuming it" \
    "$(head -1 "$TMP/ghostty-args" 2>/dev/null):$(grep -c -- "^--command=.*claude.* --resume $sid --model opus" "$TMP/ghostty-args")" "$HOME/proj:1"
check "undo leaves the disabled mark" "$([ -e "$HOME/.local/state/ghostty-dock/disabled" ] && echo yes)" yes
rm -f "$HOME/.local/state/ghostty-dock/disabled"

# ---- update.sh --check reads the installed version.env ----
mkdir -p "$TMP/rel/scripts" "$TMP/bucket/dock" "$HOME/.config/ghostty-dock"
cp "$DOCK_ROOT/scripts/update.sh" "$DOCK_ROOT/scripts/update-config.sh" "$TMP/rel/scripts/"
# update.sh sets its own PATH: the stand-in goes where it looks first.
cat >"$HOME/.local/bin/aws" <<'EOF'
#!/bin/bash
args=(); for a in "$@"; do [[ "$a" == --* ]] || args+=("$a"); done
cp "$FAKE_S3/${args[2]#s3://*/}" "${args[3]}" 2>/dev/null
EOF
chmod +x "$HOME/.local/bin/aws"
printf 'url = s3://bucket/dock\n' >"$HOME/.config/ghostty-dock/update.conf"
jq -n '{version: "1.0.99999", commit: "abcdef1234", published: "2026-12-02T10:00:00Z", changes: ["New"]}' >"$TMP/bucket/dock/latest.json"
out=$(FAKE_S3="$TMP/bucket" DOCK_MANAGED_CONF=/nonexistent bash "$TMP/rel/scripts/update.sh" --check)
check "update --check: installed commit from version.env" "$(grep '^installed' <<<"$out" | cut -f2)" \
    "$(sed -n 's/^commit=//p' "$APP/version.env")"
check "update --check: behind a newer release" "$(grep '^behind' <<<"$out" | cut -f2)" 1
rm -f "$HOME/.config/ghostty-dock/update.conf" "$HOME/.local/bin/aws"

# ---- release.sh: refuses to publish; packages; the package installs ----
out=$(bash "$DOCK_ROOT/scripts/release.sh" --publish 2>&1)
check "release --publish refuses on Linux without the say-so" "$?:$(grep -c 'GHOSTTY_DOCK_ALLOW_PUBLISH=1' <<<"$out")" "1:1"
head=$(git -C "$DOCK_ROOT" rev-parse --short HEAD)
sed -i "s/^commit=.*/commit=$head/" "$APP/version.env"
version=$(sed -n 's/^version=//p' "$APP/version.env")
out=$(bash "$DOCK_ROOT/scripts/release.sh" 2>&1)
tgz="$DOCK_ROOT/build/release/Ghostty-Dock-linux-$(uname -m)-$version.tar.gz"
check "release packages the app" "$([ -f "$tgz" ] && [ -f "$tgz.sha256" ] && echo yes)" yes
[ -f "$tgz" ] || echo "$out" | sed 's/^/      /'
if [ -f "$tgz" ]; then
    mkdir -p "$TMP/unpacked"
    tar -xzf "$tgz" -C "$TMP/unpacked"
    check "the package's launch files carry @APP@, not this machine's path" \
        "$(grep -rlF "$APP/" "$TMP/unpacked/Ghostty Dock/app/share" | wc -l):$(grep -c '@APP@' "$TMP/unpacked/Ghostty Dock/app/share/dbus-1/services/$ID.service")" "0:1"
    (
        world "$TMP/home2"
        out=$(bash "$TMP/unpacked/Ghostty Dock/install.sh" 2>&1)
        check "a second machine installs from the package (no build)" "$?:$(grep -c 'Install the app from' <<<"$out")" "0:1"
        check "its D-Bus service names its own install" \
            "$(sed -n 's/^Exec=\([^ ]*\).*/\1/p' "$HOME/.local/share/dbus-1/services/$ID.service")" \
            "$HOME/.local/share/ghostty-dock/bin/ghostty"
        check "it keeps the release's version" "$(sed -n 's/^commit=//p' "$HOME/.local/share/ghostty-dock/version.env")" "$head"
        bash "$TMP/unpacked/Ghostty Dock/install.sh" --uninstall >/dev/null 2>&1
    ) | tee "$TMP/rel.out"
    PASSES=$((PASSES + $(grep -c '^ok' "$TMP/rel.out"))); FAILS=$((FAILS + $(grep -c '^FAIL' "$TMP/rel.out")))
    rm -f "$tgz" "$tgz.sha256" "$DOCK_ROOT/build/release/Ghostty-Dock-src-$version.tar.gz"*
fi

# ---- uninstall ----
# What the app and the browser tools leave behind: the login item, the
# Chromium profile, pasted images, and get.sh's source tree.
AUTOSTART="$XDG_CONFIG_HOME/autostart/consulting.cloudscale.ghosttydock.desktop"
mkdir -p "$(dirname "$AUTOSTART")" "$XDG_STATE_HOME/ghostty-dock/chromium/Default" "$HOME/.cache/ghostty-dock/images" \
    "$XDG_DATA_HOME/ghostty-dock-src/vendor"
printf '[Desktop Entry]\nExec=%s\n' "$APP/bin/ghostty" >"$AUTOSTART"
echo cookie >"$XDG_STATE_HOME/ghostty-dock/chromium/Default/Cookies"
echo png >"$HOME/.cache/ghostty-dock/images/a.png"
out=$(bash "$DOCK_ROOT/install.sh" --uninstall 2>&1 </dev/null)
check "uninstall succeeds" "$?" 0
check "the login item is gone" "$([ -e "$AUTOSTART" ] && echo left || echo gone)" gone
check "the browser profile is gone" "$([ -e "$XDG_STATE_HOME/ghostty-dock/chromium" ] && echo left || echo gone)" gone
check "without a terminal the image cache and source tree are kept" \
    "$(ls -d "$HOME/.cache/ghostty-dock/images" "$XDG_DATA_HOME/ghostty-dock-src" 2>/dev/null | wc -l)" 2
grep -q "ghostty-dock-src (get.sh" <<<"$out" && ok "uninstall says what it kept" || fail "uninstall says what it kept: $out"
out=$(bash "$DOCK_ROOT/install.sh" --uninstall --purge 2>&1 </dev/null)
check "--purge removes them" \
    "$(ls -d "$HOME/.cache/ghostty-dock" "$XDG_DATA_HOME/ghostty-dock-src" 2>/dev/null | wc -l)" 0
check "the app is gone" "$(ls -d "$APP"* 2>/dev/null | wc -l)" 0
check "the scripts are gone" "$(ls "$HOME/.local/bin" 2>/dev/null | grep -c ghostty-dock)" 0
check "the launcher, icons and services are gone" \
    "$(find "$HOME/.local/share" -name '*ghosttydock*' 2>/dev/null | wc -l)" 0
# The theme and tui "default" (Claude's classic view) stay, as on the Mac.
check "settings.json is as it was (the theme and tui aside)" "$(jq -cS 'del(.theme, .tui)' "$S")" "$(jq -cS . <<<"$ORIGINAL")"
check "the keybinding is gone, the user's own kept" "$(gsettings get $KB custom-keybindings)" \
    "['/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/custom0/']"
check "its keys are reset" "$(gsettings get $KB.custom-keybinding:$KBP binding)" "''"
check "no Claude theme file left" "$(ls "$HOME/.claude/themes" 2>/dev/null | wc -l)" 0

echo "== $PASSES passed, $FAILS failed"
[ "$FAILS" -eq 0 ]
