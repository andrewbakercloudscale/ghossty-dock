#!/usr/bin/env bash
# The Linux CI job, checked where it can be without GitHub:
#   - .github/workflows/ci.yml parses, keeps the Mac jobs, and its linux job
#     runs every step it should (each script it names exists)
#   - tests/linux/run-all.sh runs every *-test.sh, sums up, fails on a
#     failure or a test that runs out of time, and picks tests by name
#   - tests/patch-test.sh against a stand-in Ghostty (no network): the Mac
#     check alone says what it always said; the GTK patch is checked on top
#     of the Mac patch, fails the pinned release and only warns for the newest
#   - the same with the real patches: patches/ghostty-dock.patch and this
#     tree's GTK changes on a pristine Ghostty (the tree's dock-base parent)
#   - scripts/linux/setup.sh picks the x86_64 Zig tarball on x86_64 (CI) and
#     the aarch64 one on arm64, and the x86_64 one exists
#   - the built app starts headless and shows its sidebar (what run-all.sh
#     needs from the build step). Screenshot: build/screenshots/ci-app.png.
#
#   bash tests/linux/ci-test.sh       # after scripts/linux/dock-build.sh vendor/ghostty

source "$(dirname "$0")/lib.sh"
dock_headless bash "$0" "$@"

for cmd in jq xdotool import python3 git; do
    command -v "$cmd" >/dev/null || { echo "$cmd is required" >&2; exit 1; }
done
python3 -c 'import yaml' 2>/dev/null || { echo "python3-yaml is required" >&2; exit 1; }

dock_sandbox
ROOT=$DOCK_ROOT

# ---- ci.yml ---------------------------------------------------------------
yaml_out=$(cd "$ROOT" && python3 - <<'PY' 2>&1
import os, re, yaml
d = yaml.safe_load(open(".github/workflows/ci.yml"))
jobs = d["jobs"]
def runs(job): return [s.get("run", "").strip() for s in jobs[job]["steps"] if "run" in s]
def say(ok, what): print(("ok " if ok else "FAIL ") + what)
say(runs("hook") == ["bash tests/hook-test.sh", "bash tests/browser-tools-test.sh", "bash tests/restart-test.sh",
                     "bash tests/install-test.sh"]
    and jobs["hook"]["runs-on"] == "ubuntu-latest", "the hook job is unchanged")
say(runs("patch") == ["bash tests/patch-test.sh --latest"] and jobs["patch"]["runs-on"] == "ubuntu-latest",
    "the patch job is unchanged")
say(jobs["swift"]["runs-on"] == "macos-15" and "swift test" in runs("swift")
    and "swift test --package-path tests/dock-logic" in runs("swift"), "the swift job is unchanged")
lx = jobs["linux"]
say(lx["runs-on"] == "ubuntu-24.04" and lx.get("container") == "ubuntu:25.10",
    "the linux job runs in ubuntu:25.10 (libadwaita 1.7) on an x86_64 runner")
say(d.get("permissions") == {"contents": "read"}, "the workflow's token can only read")
r = "\n".join(runs("linux"))
for want in ["bash scripts/linux/build.sh", "bash scripts/linux/dock-test.sh vendor/ghostty",
             "dock-build.sh vendor/ghostty test -Dtest-filter=dock", "bash tests/hook-test.sh",
             "bash tests/rc-titles-test.sh", "bash tests/screen-gate-test.sh", "bash tests/hold-test.sh",
             "bash tests/linux/run-all.sh"]:
    say(want in r, "the linux job runs " + want)
apt = next(s["run"] for s in lx["steps"] if "apt-get install" in s.get("run", ""))
for pkg in ["libgtk-4-dev", "libadwaita-1-dev", "python3-gi", "python3-venv", "gettext", "libxml2-utils",
            "xvfb", "xdotool", "imagemagick", "jq", "clang", "python3-yaml"]:
    say(re.search(r"(^|\s)" + re.escape(pkg) + r"(\s|$)", apt) is not None, "apt installs " + pkg)
cached = [s["with"]["path"] for s in lx["steps"] if s.get("uses", "").startswith("actions/cache")]
say("vendor/zig" in cached and "vendor/.zig-global-cache" in cached, "it caches vendor/zig and the zig global cache")
paths = set(re.findall(r"\b((?:scripts|tests)/[\w./-]+\.sh)\b", r))
missing = [p for p in sorted(paths) if not os.path.isfile(p)]
say(not missing, "every script the linux job names exists " + " ".join(missing))
PY
)
while IFS= read -r line; do
    case "$line" in
    "ok "*) ok "${line#ok }" ;;
    "FAIL "*) fail "${line#FAIL }" ;;
    *) fail "ci.yml: $line" ;;
    esac
done <<<"$yaml_out"

# ---- run-all.sh -------------------------------------------------------------
RA="$DOCK_TMP/run-all"
mkdir -p "$RA/tests"
printf 'echo hi from a\nexit 0\n' >"$RA/tests/a-test.sh"
printf 'echo hi from b\nexit 3\n' >"$RA/tests/b-test.sh"
printf 'sleep 60\n' >"$RA/tests/c-test.sh"
printf 'exit 1\n' >"$RA/tests/helper.sh"
function run_all() {
    RUN_ALL_DIR="$RA/tests" RUN_ALL_LOGS="$RA/logs" RUN_ALL_TIMEOUT=2 \
        bash "$ROOT/tests/linux/run-all.sh" "$@" >"$RA/out" 2>&1
}
run_all --list
[ "$(xargs -n1 basename <"$RA/out" | tr '\n' ' ')" = "a-test.sh b-test.sh c-test.sh " ] &&
    ok "run-all lists every *-test.sh and nothing else" || fail "run-all --list: $(tr '\n' ' ' <"$RA/out")"
start=$SECONDS
run_all
rc=$?
grep -q '^ok    a-test' "$RA/out" && grep -q '^FAIL  b-test: exit 3' "$RA/out" &&
    grep -q '^FAIL  c-test: timed out after 2s' "$RA/out" && grep -q '^== 1 of 3 passed' "$RA/out" &&
    ok "run-all sums up: a passed, b failed, c timed out" || { fail "run-all's summary"; sed 's/^/      /' "$RA/out"; }
[ "$rc" -ne 0 ] && ok "run-all exits non-zero when a test fails" || fail "run-all exited 0 with failures"
((SECONDS - start < 30)) && ok "a test that hangs is stopped at its time limit" || fail "run-all took $((SECONDS - start))s"
grep -q 'hi from b' "$RA/logs/b-test.log" 2>/dev/null && grep -q 'hi from b' "$RA/out" &&
    ok "a test's output is shown and kept in its log" || fail "run-all's logs"
run_all a
[ $? -eq 0 ] && grep -q '^== 1 of 1 passed' "$RA/out" && ok "run-all a runs only a-test.sh and passes" ||
    { fail "run-all a"; sed 's/^/      /' "$RA/out"; }
run_all nosuch
[ $? -ne 0 ] && ok "run-all with no matching test fails" || fail "run-all nosuch exited 0"
for t in core stress ci; do
    bash "$ROOT/tests/linux/run-all.sh" --list | grep -q "/$t-test.sh$" &&
        ok "run-all finds tests/linux/$t-test.sh" || fail "run-all does not find $t-test.sh"
done

# ---- patch-test.sh: a stand-in Ghostty ---------------------------------------
PT="$DOCK_TMP/pt"
mkdir -p "$PT/root/scripts" "$PT/root/patches" "$PT/root/tests" "$PT/gh"
cp "$ROOT/tests/patch-test.sh" "$PT/root/tests/"
printf 'GHOSTTY_TAG="v1.3.1"\n' >"$PT/root/scripts/build-terminal.sh"
G=(git -C "$PT/gh" -c user.name=t -c user.email=t@localhost -c commit.gpgsign=false -c tag.gpgsign=false)
"${G[@]}" init -q -b main
L=(one two three four five six seven eight nine ten eleven twelve)
function lines() { printf '%s\n' "${L[@]}" >"$PT/gh/a.txt"; }
lines
"${G[@]}" add a.txt && "${G[@]}" commit -qm v1.3.1 && "${G[@]}" tag v1.3.1
# The Mac patch changes line 2; the GTK patch changes line 3 (with the Mac
# patch's "two-mac" as context, so it applies only on top of it) and line 10.
L[1]=two-mac; lines
"${G[@]}" diff >"$PT/mac.patch"
"${G[@]}" commit -qam mac
L[2]=three-gtk; L[9]=ten-gtk; lines
"${G[@]}" diff >"$PT/gtk.patch"
"${G[@]}" reset -q --hard v1.3.1
# Newest release: line 11 moved, which only the GTK patch's context sees.
L=(one two three four five six seven eight nine ten ELEVEN twelve); lines
"${G[@]}" commit -qam v1.4.0 && "${G[@]}" tag v1.4.0
cp "$PT/mac.patch" "$PT/root/patches/ghostty-dock.patch"
sed 's/^-ten$/-nothere/' "$PT/gtk.patch" >"$PT/gtk-bad.patch"
function patch_test() {
    GHOSTTY_DOCK_PATCH_REPO="file://$PT/gh" bash "$PT/root/tests/patch-test.sh" "$@" >"$PT/out" 2>&1
}

patch_test
rc=$?
[ $rc -eq 0 ] && [ "$(cat "$PT/out")" = "ok    patch applies to Ghostty v1.3.1" ] &&
    ok "no GTK patch: the Mac check says just what it said before" || { fail "Mac-only check (rc $rc)"; sed 's/^/      /' "$PT/out"; }
patch_test --latest
rc=$?
[ $rc -eq 0 ] && [ "$(tr '\n' '|' <"$PT/out")" = "ok    patch applies to Ghostty v1.3.1|ok    patch applies to Ghostty v1.4.0|" ] &&
    ok "no GTK patch, --latest: unchanged too" || { fail "Mac-only --latest (rc $rc)"; sed 's/^/      /' "$PT/out"; }

cp "$PT/gtk.patch" "$PT/root/patches/ghostty-dock-gtk.patch"
patch_test
rc=$?
[ $rc -eq 0 ] && grep -qx 'ok    patch applies to Ghostty v1.3.1' "$PT/out" &&
    grep -qx 'ok    GTK patch applies on top of it (Ghostty v1.3.1)' "$PT/out" &&
    ok "the GTK patch is checked on top of the Mac patch" || { fail "GTK on top (rc $rc)"; sed 's/^/      /' "$PT/out"; }
patch_test --latest
rc=$?
[ $rc -eq 0 ] && grep -q 'WARN  Ghostty v1.4.0 is out: the GTK patch needs work' "$PT/out" &&
    grep -qx 'ok    patch applies to Ghostty v1.4.0' "$PT/out" &&
    ok "--latest: a GTK patch that misses the newest release is a warning" || { fail "GTK --latest warning (rc $rc)"; sed 's/^/      /' "$PT/out"; }
cp "$PT/gtk-bad.patch" "$PT/root/patches/ghostty-dock-gtk.patch"
patch_test
rc=$?
[ $rc -ne 0 ] && grep -q 'FAIL  GTK patch does not apply on top of the patch (Ghostty v1.3.1)' "$PT/out" &&
    ok "a GTK patch that misses the pinned release fails the check" || { fail "GTK pinned failure (rc $rc)"; sed 's/^/      /' "$PT/out"; }
# The GTK patch alone (no Mac patch under it) must not count as applying.
"${G[@]}" checkout -q v1.3.1 2>/dev/null
git -C "$PT/gh" apply --check "$PT/gtk.patch" 2>/dev/null && fail "the stand-in GTK patch applies without the Mac patch" ||
    ok "the stand-in GTK patch needs the Mac patch under it"

# ---- patch-test.sh: the real patches on pristine Ghostty -------------------------
TREE=$(cd "$(dirname "$DOCK_BIN")/../.." 2>/dev/null && pwd)
if [ -n "$TREE" ] && git -C "$TREE" rev-parse -q --verify 'dock-base^{commit}' >/dev/null 2>&1 &&
    git -C "$TREE" rev-parse -q --verify 'dock-base~1^{commit}' >/dev/null 2>&1; then
    RP="$DOCK_TMP/real"
    mkdir -p "$RP/root/scripts" "$RP/root/patches" "$RP/root/tests" "$RP/gh"
    cp "$ROOT/tests/patch-test.sh" "$RP/root/tests/"
    cp "$ROOT/scripts/build-terminal.sh" "$RP/root/scripts/"
    cp "$ROOT/patches/ghostty-dock.patch" "$RP/root/patches/"
    pinned=$(sed -nE 's/^GHOSTTY_TAG="(.*)"/\1/p' "$ROOT/scripts/build-terminal.sh")
    R=(git -C "$RP/gh" -c user.name=t -c user.email=t@localhost -c commit.gpgsign=false -c tag.gpgsign=false)
    "${R[@]}" init -q -b main && git -C "$TREE" archive 'dock-base~1' | tar -x -C "$RP/gh" &&
        "${R[@]}" add -A && "${R[@]}" commit -qm pristine && "${R[@]}" tag "$pinned"
    # What scripts/linux/build.sh --save-patch would write for this tree.
    git -C "$TREE" diff --binary dock-base HEAD -- . ':(exclude)macos' ':(exclude)zig-out' \
        ':(exclude).zig-cache' ':(exclude,glob)**/.omc/**' >"$RP/root/patches/ghostty-dock-gtk.patch"
    GHOSTTY_DOCK_PATCH_REPO="file://$RP/gh" bash "$RP/root/tests/patch-test.sh" >"$RP/out" 2>&1
    rc=$?
    nfiles=$(grep -c '^diff --git' "$RP/root/patches/ghostty-dock-gtk.patch")
    [ $rc -eq 0 ] && grep -qx "ok    GTK patch applies on top of it (Ghostty $pinned)" "$RP/out" &&
        ok "the real Mac patch and this tree's GTK changes ($nfiles files) apply to pristine Ghostty $pinned" ||
        { fail "real patches (rc $rc)"; sed 's/^/      /' "$RP/out"; }
else
    echo "skip  real patches: $TREE has no dock-base with a parent"
fi

# ---- setup.sh: the Zig tarball for the machine -------------------------------
FB="$DOCK_TMP/fakebin"
mkdir -p "$FB"
cat >"$FB/uname" <<'EOF'
#!/bin/sh
case "$1" in
-s) echo Linux ;;
-m) echo "$FAKE_ARCH" ;;
*) exec /usr/bin/uname "$@" ;;
esac
EOF
cat >"$FB/curl" <<'EOF'
#!/bin/sh
for a; do last=$a; done
echo "$last" >"$CURL_LOG"
exit 22
EOF
chmod +x "$FB/uname" "$FB/curl"
zig_version=$(sed -nE 's/^ZIG_VERSION="(.*)"/\1/p' "$ROOT/scripts/build-terminal.sh")
# The stand-in vendor/ goes on the disk the real one is on: check_host
# wants 6 GB free there, and $DOCK_TMP may be a small tmpfs (/tmp).
mkdir -p "$ROOT/build"
PROBE_VENDOR=$(mktemp -d "$ROOT/build/ci-probe.XXXXXX")
for pair in x86_64:x86_64 amd64:x86_64 aarch64:aarch64 arm64:aarch64; do
    machine=${pair%%:*} want=${pair#*:}
    rm -f "$DOCK_TMP/curl.log"
    # $0 is a name beside setup.sh (its ROOT) but not setup.sh, so sourcing
    # it does not run its main. check_host checks tools and disk, then fetch_zig asks
    # curl (the stand-in) for the tarball; VENDOR is a temp dir, so the real
    # vendor/zig is never touched.
    FAKE_ARCH=$machine CURL_LOG="$DOCK_TMP/curl.log" PATH="$FB:$PATH" \
        bash -c 'source "$1"; VENDOR="$2"; check_host; fetch_zig' "$ROOT/scripts/linux/ci-probe" \
        "$ROOT/scripts/linux/setup.sh" "$PROBE_VENDOR/vendor-$machine" \
        >"$DOCK_TMP/setup.out" 2>&1
    url=$(cat "$DOCK_TMP/curl.log" 2>/dev/null)
    [ "$url" = "https://ziglang.org/download/$zig_version/zig-$want-linux-$zig_version.tar.xz" ] &&
        ok "setup.sh on $machine fetches zig-$want-linux-$zig_version" ||
        { fail "setup.sh on $machine fetched '$url'"; sed 's/^/      /' "$DOCK_TMP/setup.out"; }
done
rm -rf "$PROBE_VENDOR"
x86_url="https://ziglang.org/download/$zig_version/zig-x86_64-linux-$zig_version.tar.xz"
if curl -fsIL --max-time 20 "$x86_url" >/dev/null 2>&1; then
    ok "the x86_64 Zig tarball is there ($x86_url)"
elif curl -fsI --max-time 10 https://ziglang.org/ >/dev/null 2>&1; then
    fail "ziglang.org answers but has no $x86_url"
else
    echo "skip  x86_64 Zig tarball: no network"
fi

# ---- the built app starts headless --------------------------------------------
if [ -x "$DOCK_BIN" ]; then
    export GHOSTTY_DOCK_DEBUG_DUMP="$DOCK_TMP/dump.json"
    dock_launch "$DOCK_BIN"
    if dock_wait_window 30 >/dev/null; then
        ok "the app opens a window under Xvfb"
        for _ in $(seq 100); do
            [ -s "$GHOSTTY_DOCK_DEBUG_DUMP" ] && jq -e '.windows[0].rows | length == 1' "$GHOSTTY_DOCK_DEBUG_DUMP" >/dev/null 2>&1 && break
            sleep 0.2
        done
        jq -e '.windows[0].rows | length == 1' "$GHOSTTY_DOCK_DEBUG_DUMP" >/dev/null 2>&1 &&
            ok "its sidebar lists the first tab" || fail "the sidebar dump has no row"
        sleep 1
        dock_shot ci-app
        ok "screenshot build/screenshots/ci-app.png"
    else
        fail "the app opens a window under Xvfb"
        sed 's/^/      /' "$DOCK_TMP/app.log" | tail -20
    fi
    kill "$DOCK_PID" 2>/dev/null
    for _ in $(seq 25); do kill -0 "$DOCK_PID" 2>/dev/null || break; sleep 0.2; done
    kill -9 "$DOCK_PID" 2>/dev/null
else
    fail "no app at $DOCK_BIN: run scripts/linux/dock-build.sh vendor/ghostty"
fi

finish
