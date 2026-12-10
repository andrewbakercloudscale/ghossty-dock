#!/usr/bin/env bash
# The "changes" package, headless: the Images strip, the "shell still
# running" badge, pasting an image as Claude Code's Ctrl+V, and View
# Changes (Since It Started / Uncommitted, commit the ticked files, discard).
#
#   DOCK_BIN=<tree>/zig-out/bin/ghostty bash tests/linux/changes-test.sh
#
# Besides the core's debug files it uses the package's own
# (class/dock_changes.zig):
#   GHOSTTY_DOCK_DEBUG_CHANGES      the package's state as JSON
#   GHOSTTY_DOCK_DEBUG_CHANGES_CMD  commands, read every second
# Screenshots: build/screenshots/changes-*.png.

source "$(dirname "$0")/lib.sh"
dock_headless bash "$0" "$@"

for cmd in jq xdotool import convert git python3 base64; do
    command -v "$cmd" >/dev/null || { echo "$cmd is required" >&2; exit 1; }
done
[ -x "$DOCK_BIN" ] || { echo "no app at $DOCK_BIN: run scripts/linux/dock-build.sh <tree>" >&2; exit 1; }

dock_sandbox
export GHOSTTY_DOCK_DEBUG_SURFACES="$DOCK_TMP/surfaces.tsv"
export GHOSTTY_DOCK_DEBUG_DUMP="$DOCK_TMP/dump.json"
export GHOSTTY_DOCK_DEBUG_CHANGES="$DOCK_TMP/changes.json"
export GHOSTTY_DOCK_DEBUG_CHANGES_CMD="$DOCK_TMP/changes.cmd"
SURF="$GHOSTTY_DOCK_DEBUG_SURFACES"
DUMP="$GHOSTTY_DOCK_DEBUG_DUMP"
CH="$GHOSTTY_DOCK_DEBUG_CHANGES"
PIDS=()
trap 'kill -- -"${FAKE_CLAUDE:-0}" 2>/dev/null; for p in "${PIDS[@]}"; do pkill -P "$p" 2>/dev/null; kill "$p" 2>/dev/null; done; dock_cleanup' EXIT

function wait_json() {
    local file=$1 secs=$2 expr=$3 i
    for ((i = 0; i < secs * 5; i++)); do
        [ -s "$file" ] && jq -e "$expr" "$file" >/dev/null 2>&1 && return 0
        sleep 0.2
    done
    return 1
}

function check() {
    local name=$1 secs=$2 expr=$3
    if wait_json "$CH" "$secs" "$expr"; then
        ok "$name"
    else
        fail "$name"
        echo "      wanted: $expr"
        jq -c . "$CH" 2>/dev/null | cut -c1-1500 | sed 's/^/      got: /'
    fi
}

# Sends test commands to the app (read within a second).
function cmd() {
    local i
    for ((i = 0; i < 25; i++)); do [ -e "$GHOSTTY_DOCK_DEBUG_CHANGES_CMD" ] || break; sleep 0.2; done
    printf '%s\n' "$@" >"$GHOSTTY_DOCK_DEBUG_CHANGES_CMD.tmp" && mv "$GHOSTTY_DOCK_DEBUG_CHANGES_CMD.tmp" "$GHOSTTY_DOCK_DEBUG_CHANGES_CMD"
}

# Keyboard focus to a window (no window manager here: --sync could wait forever).
function focus() { timeout 5 xdotool windowfocus --sync "$1" 2>/dev/null || xdotool windowfocus "$1" 2>/dev/null; sleep 0.3; }

function iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%S.000Z; }

NOW=$(date +%s)
START=$((NOW - 600))

# A repository: a commit before the session, another session's commit
# since, and open changes (modified, staged, new).
REPO="$DOCK_TMP/repo"
mkdir -p "$REPO"
(
    cd "$REPO" || exit 1
    git init -q -b main
    git config user.name Test && git config user.email test@localhost && git config commit.gpgsign false
    echo a >keep.txt && echo b >mod1.txt && echo c >mod2.txt && echo s >staged.txt
    git add . && GIT_AUTHOR_DATE="@$((NOW - 3600)) +0000" GIT_COMMITTER_DATE="@$((NOW - 3600)) +0000" git commit -qm "Before the session"
    echo other >other.txt
    git add other.txt && GIT_AUTHOR_DATE="@$((NOW - 60)) +0000" GIT_COMMITTER_DATE="@$((NOW - 60)) +0000" git commit -qm "Another session's commit"
    echo more >>mod1.txt && echo more >>mod2.txt
    echo s2 >>staged.txt && git add staged.txt
    echo new >new.txt
)

# The session's transcript: started at START, three pasted images.
PROJ="$HOME/.claude/projects/-repo"
mkdir -p "$PROJ"
T="$PROJ/sid-proj.jsonl"
jq -nc --arg t "$(iso "$START")" '{type:"user",message:{role:"user",content:"hello"},uuid:"00000000-start",timestamp:$t}' >"$T"
for n in 1 2 3; do
    colour=$(case $n in 1) echo '#f38ba8' ;; 2) echo '#a6e3a1' ;; 3) echo '#89b4fa' ;; esac)
    convert -size 480x300 "xc:$colour" -fill white -pointsize 96 -gravity center -annotate 0 "#$n" "$DOCK_TMP/img$n.png"
    jq -nc --arg d "$(base64 -w0 "$DOCK_TMP/img$n.png")" --arg t "$(iso $((START + n * 60)))" --argjson n "$n" \
        '{type:"user",message:{role:"user",content:[{type:"text",text:("screenshot " + ($n|tostring) + " [Image #" + ($n|tostring) + "]")},
          {type:"image",source:{type:"base64",media_type:"image/png",data:$d}}]},
          uuid:("1111111" + ($n|tostring) + "-aaaa"),timestamp:$t,imagePasteIds:[$n]}' >>"$T"
done

# A stand-in for claude: its child is a Bash-tool shell left running.
# (Not ending in a plain command: bash would exec it and lose the cmdline.)
# Its own session and no hold on our output: the trap ends the whole group.
setsid bash -c "bash -c 'source $HOME/.claude/shell-snapshots/snapshot-bash-1.sh 2>/dev/null; sleep 600; exit 0' & wait" </dev/null >/dev/null 2>&1 8>&- &
FAKE_CLAUDE=$!
PIDS+=("$FAKE_CLAUDE")

function session() { # status [claude pid]
    local now
    now=$(date +%s)
    jq -nc --arg k "srf-$S0" --arg st "$1" --arg cwd "$REPO" --argjson now "$now" --argjson created "$START" --argjson pid "${2:-null}" \
        '{key:$k,status:$st,since:$now,updated:$now,created:$created,session_id:"sid-proj",project:$cwd,cwd:$cwd,
          name:"proj",claude_pid:$pid,event:"Stop"}' >"$GHOSTTY_DOCK_STATE/sessions/srf-$S0.json.tmp" &&
        mv "$GHOSTTY_DOCK_STATE/sessions/srf-$S0.json.tmp" "$GHOSTTY_DOCK_STATE/sessions/srf-$S0.json"
}

# The terminals start here, never in a real repository.
cd "$DOCK_TMP" || exit 1
dock_launch "$DOCK_BIN"
WID=$(dock_wait_window 30) || { fail "the window opens"; cat "$DOCK_TMP/app.log"; finish; exit 1; }
ok "the window opens"
for _ in $(seq 50); do [ -s "$SURF" ] && break; sleep 0.2; done
S0=$(awk -F'\t' '$1 == 0 && $2 == 0 { print $3; exit }' "$SURF")
[ -n "$S0" ] && ok "the first terminal has an id" || fail "the first terminal has an id"
session idle "$FAKE_CLAUDE"
wait_json "$DUMP" 10 '.windows[0].rows[0].status == "idle"' && ok "the session is idle" || fail "the session is idle"

# --- Images ---------------------------------------------------------------
check "the strip shows the selected session's images" 15 \
    '.images.strips[0] | .sid == "sid-proj" and .visible and .count == 3 and ([.shown[].number] == [3, 2]) and .more'
check "the tiles carry what was said with them" 2 '.images.strips[0].shown[0].said == "screenshot 3"'
[ -n "$(ls "$HOME/.cache/ghostty-dock/images/" 2>/dev/null | grep -c png)" ] &&
    [ "$(stat -c %a "$HOME/.cache/ghostty-dock/images")" = 700 ] &&
    [ "$(stat -c %a "$(ls -d "$HOME"/.cache/ghostty-dock/images/*.png | head -1)")" = 600 ] &&
    ok "images are cached (0700 folder, 0600 files)" || fail "images are cached (0700 folder, 0600 files)"
sleep 1
dock_shot changes-images
cmd "img-step 1"
check "stepping back shows 2–3 of 3" 5 '.images.strips[0] | .place == "2–3 of 3" and ([.shown[].number] == [2, 1])'
cmd "img-step 5"
check "it stops at the oldest" 5 '.images.strips[0].place == "2–3 of 3"'
cmd "img-step -5"
check "and back to the newest" 5 '.images.strips[0] | .place == null and ([.shown[].number] == [3, 2])'
cmd "img-more"
check "More opens the grid" 5 '.images.strips[0].grid'
sleep 1
dock_shot changes-images-more
cmd "img-less"
check "and it closes" 5 '.images.strips[0].grid == false'

# --- Copy and Save to Downloads ---------------------------------------------
# What the clipboard offers, as another app sees it: its types, and the
# image read back ("texture <w> <h>").
cat >"$DOCK_TMP/clipread.py" <<'EOF'
import gi
gi.require_version("Gtk", "4.0")
gi.require_version("Gdk", "4.0")
from gi.repository import Gtk, Gdk, GLib
Gtk.init()
cb = Gdk.Display.get_default().get_clipboard()
loop = GLib.MainLoop()
def done(c, res):
    try:
        t = c.read_texture_finish(res)
        print("texture", t.get_width(), t.get_height())
    except Exception as e:
        print("error", e)
    loop.quit()
def go():
    print("formats", " ".join(cb.get_formats().get_mime_types() or []))
    cb.read_texture_async(None, done)
    return False
GLib.timeout_add(500, go)
GLib.timeout_add(5000, loop.quit)
loop.run()
EOF
# xclip when there is one (as a person would check), else GTK's own view.
function clip_types() {
    if command -v xclip >/dev/null; then
        timeout 5 xclip -selection clipboard -t TARGETS -o 2>/dev/null | tr '\n' ' '
    else
        GDK_BACKEND=x11 timeout 10 python3 "$DOCK_TMP/clipread.py" 2>/dev/null | sed -n 's/^formats //p'
    fi
}
DL="$HOME/Downloads"
cmd "img-copy 0"
check "Copy on a tile copies the image" 5 '.images.copies == 1'
types=$(clip_types)
[[ " $types " == *" image/png "* ]] && ok "the clipboard holds an image (image/png)" ||
    fail "the clipboard holds an image (types: $types)"
read_back=$(GDK_BACKEND=x11 timeout 10 python3 "$DOCK_TMP/clipread.py" 2>/dev/null | grep '^texture')
[ "$read_back" = "texture 480 300" ] && ok "and it pastes back as the image (480x300)" ||
    fail "and it pastes back as the image (got '$read_back')"
check "our own copy is not offered as a new clipboard image" 2 '.images.clip == false'
cmd "img-save 0"
check "Save to Downloads on a tile saves Image #3.png" 5 '.images.saved == ($ENV.HOME + "/Downloads/Image #3.png")'
cmp -s "$DL/Image #3.png" "$DOCK_TMP/img3.png" && ok "the saved file is the image" || fail "the saved file is the image"
[ "$(stat -c %a "$DL/Image #3.png" 2>/dev/null)" = 600 ] && ok "and only the user can read it (0600)" ||
    fail "and only the user can read it (0600)"
echo "keep me" >"$DL/Image #2.png"
cmd "img-save 1"
check "a name already taken gets a number: Image #2 2.png" 5 '.images.saved == ($ENV.HOME + "/Downloads/Image #2 2.png")'
[ "$(cat "$DL/Image #2.png")" = "keep me" ] && ok "and the file already there is left alone" ||
    fail "and the file already there is left alone"
cmp -s "$DL/Image #2 2.png" "$DOCK_TMP/img2.png" && ok "the second copy is image #2" || fail "the second copy is image #2"

cmd "img-open 0"
check "clicking a tile opens it" 5 '.images.viewer and (.images.viewer_file | test("^sid-proj-1111111.-0[.]png$"))'
check "the viewer always shows Copy and Save" 2 '.images.viewer_actions and .images.viewer_save_tip == "Save a copy to Downloads"'
sleep 1
dock_shot changes-image-viewer
cmd "img-save viewer"
check "Save in the viewer: Image #3 2.png, and it says so" 5 \
    '.images.saved == ($ENV.HOME + "/Downloads/Image #3 2.png") and .images.viewer_save_tip == "Saved as Image #3 2.png in Downloads. Click to show it"'
check "the tick goes after a moment" 8 '.images.viewer_save_tip == "Save a copy to Downloads"'
cmd "img-copy viewer"
check "Copy in the viewer copies the image" 5 '.images.copies == 2'
[ "$(ls "$DL" | wc -l)" = 4 ] && ok "nothing else landed in Downloads" || fail "nothing else landed in Downloads ($(ls "$DL" | tr '\n' ' '))"
xdotool key Escape
check "Escape closes the viewer" 5 '.images.viewer == false'
# With the real pointer: the buttons show on the tile under it, and a click
# on Save saves without opening the image.
check "a tile's buttons are hidden without the pointer" 2 '.images.strips[0].tiles[0].actions == false'
xy=$(jq -r '.images.strips[0].tiles[0].at | "\(.[0]) \(.[1])"' "$CH")
xdotool mousemove --window "$WID" $xy
check "the pointer on a tile shows its Copy and Save" 5 '.images.strips[0].tiles[0] | .actions and .save_at != null'
dock_shot changes-image-hover
sxy=$(jq -r '.images.strips[0].tiles[0].save_at | "\(.[0]) \(.[1])"' "$CH")
xdotool mousemove --window "$WID" $sxy click 1
check "clicking Save on the tile saves it (Image #3 3.png)" 5 '.images.saved == ($ENV.HOME + "/Downloads/Image #3 3.png")'
sleep 0.5
check "and does not open the image" 2 '.images.viewer == false'
xdotool mousemove --window "$WID" 5 5
check "the buttons go with the pointer" 5 '.images.strips[0].tiles[0].actions == false'
cmd "img-toggle"
check "the bar folds the strip" 5 '.images.strips[0].open == false'
cmd "img-toggle"
check "and unfolds it" 5 '.images.strips[0].open == true'

# --- The shell badge --------------------------------------------------------
focus "$WID"
check "a script still running shows the badge" 10 \
    '.badges | length == 1 and .[0].label == "A script is still running"'
sleep 1
dock_shot changes-badge
xdotool type --delay 15 "clear; echo 'x 2 shells still running'"
xdotool key Return
check "Claude Code's own count wins: 2 shells still running" 10 '[.badges[].label] == ["2 shells still running"]'
dock_shot changes-badge-shells
session running "$FAKE_CLAUDE"
check "a running session has no badge" 10 '.badges | length == 0'
# The fake claude goes; a file with a dead claude_pid would be pruned.
session idle
kill "$FAKE_CLAUDE" 2>/dev/null
xdotool type --delay 15 "clear"
xdotool key Return

# --- Pasting an image -------------------------------------------------------
cat >"$DOCK_TMP/clip.py" <<'EOF'
import sys, gi
gi.require_version("Gtk", "4.0")
gi.require_version("Gdk", "4.0")
from gi.repository import Gtk, Gdk, GLib
Gtk.init()
cb = Gdk.Display.get_default().get_clipboard()
# As a screenshot tool offers it: image/png only, or text only.
if sys.argv[1] == "image":
    cb.set_content(Gdk.ContentProvider.new_for_bytes("image/png", GLib.Bytes.new(open(sys.argv[2], "rb").read())))
else:
    cb.set_content(Gdk.ContentProvider.new_for_bytes("text/plain;charset=utf-8", GLib.Bytes.new(sys.argv[2].encode())))
GLib.MainLoop().run()
EOF
GDK_BACKEND=x11 python3 "$DOCK_TMP/clip.py" image "$DOCK_TMP/img1.png" >"$DOCK_TMP/clip.log" 2>&1 &
CLIP=$!
PIDS+=("$CLIP")
check "an image on the clipboard comes first in the strip" 10 '.images.clip == true'
sleep 1
dock_shot changes-clipboard
focus "$WID"
xdotool type --delay 15 "stty raw -echo; head -c 1 | od -An -tx1 > $DOCK_TMP/key; stty sane"
xdotool key Return
sleep 1
xdotool key ctrl+shift+v
for _ in $(seq 25); do [ -s "$DOCK_TMP/key" ] && break; sleep 0.2; done
[ "$(tr -d ' \n' <"$DOCK_TMP/key" 2>/dev/null)" = 16 ] &&
    ok "paste with only an image sends Ctrl+V (0x16) to the program" ||
    fail "paste with only an image sends Ctrl+V (got '$(cat "$DOCK_TMP/key" 2>/dev/null)')"
check "the app counted one image paste" 5 '.image_pastes == 1'
kill "$CLIP" 2>/dev/null
GDK_BACKEND=x11 python3 "$DOCK_TMP/clip.py" text "plain words" >>"$DOCK_TMP/clip.log" 2>&1 &
CLIP=$!
PIDS+=("$CLIP")
check "text on the clipboard: no clipboard tile" 10 '.images.clip == false'
rm -f "$DOCK_TMP/text"
xdotool type --delay 15 "cat > $DOCK_TMP/text"
xdotool key Return
sleep 0.5
xdotool key ctrl+shift+v
sleep 0.5
xdotool key Return ctrl+d
for _ in $(seq 25); do [ -s "$DOCK_TMP/text" ] && break; sleep 0.2; done
grep -q "plain words" "$DOCK_TMP/text" 2>/dev/null && ok "text still pastes as text" || fail "text still pastes as text"
check "and no Ctrl+V was sent for it" 2 '.image_pastes == 1'
kill "$CLIP" 2>/dev/null

# --- View Changes -------------------------------------------------------------
cmd "view $S0"
# Never commit or discard anywhere but the test's own repository.
export REPO
if ! wait_json "$CH" 10 '.diff.folder == $ENV.REPO'; then
    fail "View Changes is on the test repository (got $(jq -r .diff.folder "$CH"))"
    cmd close
    kill "$DOCK_PID" 2>/dev/null
    finish
    exit 1
fi
check "View Changes opens, since the session started" 10 \
    '.diff | .open and .scope == "session" and .scopes_shown and (.loading | not) and .branch == "main"'
check "it lists the commits since (another session's too)" 5 '.diff.commits == ["Another session'"'"'s commit"]'
check "and every file changed since, committed ones marked" 5 \
    '[.diff.files[] | {(.path): [.code, .uncommitted]}] | add == {"mod1.txt":["M",true],"mod2.txt":["M",true],"new.txt":["N",true],"other.txt":["A",false],"staged.txt":["M",true]}'
check "the summary counts them" 5 '.diff.summary == "main · 5 changed · 1 commit · 4 uncommitted"'
check "the first file's diff is shown" 5 '.diff.diff_path == "mod1.txt" and (.diff.diff_head | contains("+more"))'
DWID=$(xdotool search --onlyvisible --name "Changes in proj" 2>/dev/null | head -1)
sleep 1
dock_shot changes-diff
cmd "select new.txt"
check "a new file's diff is all added" 5 '.diff.diff_path == "new.txt" and (.diff.diff_head | contains("+new"))'
cmd "scope uncommitted"
check "Uncommitted lists only what is open" 10 \
    '.diff.scope == "uncommitted" and ([.diff.files[].path] | sort == ["mod1.txt","mod2.txt","new.txt","staged.txt"]) and .diff.commits == [] and .diff.summary == "main · 4 changed"'
cmd "scope session"
check "back to Since It Started" 10 '.diff.scope == "session" and (.diff.files | length == 5)'

cmd "untick staged.txt" "untick mod2.txt" "message Keep mod1 and new"
check "the button counts the ticked files" 5 '.diff.commit_label == "Commit 2 Files"'
if [ -n "$DWID" ]; then
    focus "$DWID"
    sleep 0.5
    xdotool key ctrl+Return
else
    fail "the changes window is found by its title"
    cmd commit
fi
check "Ctrl+Return commits" 15 '.diff.working == false and .diff.commits == ["Keep mod1 and new", "Another session'"'"'s commit"]'
(cd "$REPO" && git show --name-only --format= HEAD | sort | tr '\n' ' ') | grep -qx "mod1.txt new.txt " &&
    ok "only the ticked files were committed" || fail "only the ticked files were committed ($(cd "$REPO" && git show --name-only --format= HEAD | tr '\n' ' '))"
[ "$(cd "$REPO" && git diff --cached --name-only)" = staged.txt ] &&
    ok "the other staged file stays staged" || fail "the other staged file stays staged ($(cd "$REPO" && git diff --cached --name-only | tr '\n' ' '))"
[ "$(cd "$REPO" && git diff --name-only)" = mod2.txt ] && ok "the unticked file stays modified" || fail "the unticked file stays modified"
check "the message box is cleared" 5 '.diff.message == "" and .diff.commit_label == "Commit 2 Files"'

cmd "discard mod2.txt"
sleep 1.5
dock_shot changes-discard-ask
focus "$DWID"
xdotool key Escape
sleep 0.5
[ "$(cat "$REPO/mod2.txt")" = "$(printf 'c\nmore')" ] && ok "Cancel keeps the changes" || fail "Cancel keeps the changes"
cmd "discard-yes mod2.txt"
check "a discarded file leaves the list" 10 '[.diff.files[].path] | index("mod2.txt") == null'
[ "$(cat "$REPO/mod2.txt")" = c ] && ok "it is back to the last commit" || fail "it is back to the last commit"
echo junk >"$REPO/trashme.txt"
cmd refresh
check "a new file shows" 10 '[.diff.files[].path] | index("trashme.txt") != null'
cmd "discard-yes trashme.txt"
check "a discarded new file leaves the list" 10 '[.diff.files[].path] | index("trashme.txt") == null'
[ ! -e "$REPO/trashme.txt" ] && [ -e "$XDG_DATA_HOME/Trash/files/trashme.txt" ] &&
    ok "a discarded new file goes to the Trash" || fail "a discarded new file goes to the Trash"
sleep 0.5
dock_shot changes-diff-after

# Not a repository.
mkdir -p "$DOCK_TMP/plain"
jq -nc --arg k "srf-$S0" --arg cwd "$DOCK_TMP/plain" --argjson now "$(date +%s)" \
    '{key:$k,status:"idle",since:$now,updated:$now,created:$now,session_id:"sid-plain",project:$cwd,cwd:$cwd,name:"plain"}' \
    >"$GHOSTTY_DOCK_STATE/sessions/srf-$S0.json"
sleep 1.5
cmd "view $S0"
check "a folder that is not a repository says so" 10 '.diff.error == "Not a git repository." and .diff.files == []'
cmd close
check "the window closes" 5 '.diff.open == false'

kill "$DOCK_PID" 2>/dev/null
wait "$DOCK_PID" 2>/dev/null
grep -E "panic|Segmentation|CRITICAL" "$DOCK_TMP/app.log" >/dev/null &&
    { fail "no crash or critical warning in the log"; grep -E "panic|Segmentation|CRITICAL" "$DOCK_TMP/app.log" | head -5; } ||
    ok "no crash or critical warning in the log"
finish
