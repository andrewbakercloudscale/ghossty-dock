#!/usr/bin/env bash

# Drives hold/ghostty-dock-hold through a tab's life in pseudo-terminals:
# start, the app going away, reattach with the output replayed, a second tab
# taking over, the tab closed, the program ending, a tab that stops reading,
# a holder that stops responding. No Ghostty.

SCRIPT_NAME=$(basename "$0")
ROOT=$(cd "$(dirname "$0")/.." && pwd)

function usage() {
    cat <<EOM

Tests ghostty-dock-hold. Exits non-zero on any failure.

usage: ${SCRIPT_NAME}

EOM
    exit 1
}

function main() {
    case "${1:-}" in
    -h | --help) usage ;;
    esac
    local tmp
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    if [ "$(uname)" = Linux ]; then
        # gcc's -O2 truncation and unused-result warnings flag bounded
        # snprintf copies and a best-effort write the Mac's clang accepts.
        cc -O2 -Wall -Werror -Wno-format-truncation -Wno-unused-result \
            -o "$tmp/hold" "$ROOT/hold/ghostty-dock-hold.c" || exit 1
    else
        clang -O2 -Wall -Werror -o "$tmp/hold" "$ROOT/hold/ghostty-dock-hold.c" || exit 1
    fi
    # Run outside ~/Desktop: each build is a new unsigned "hold", and as its
    # own launchd job it would get a macOS privacy prompt for the folder.
    cd "$tmp" || exit 1
    HOLD="$tmp/hold" STATE="$tmp/state" python3 - <<'PY'
import os, pty, time, subprocess, signal, select, sys, fcntl, termios, struct
HOLD, st = os.environ["HOLD"], os.environ["STATE"]
os.makedirs(st + "/sessions")
env = dict(os.environ, GHOSTTY_DOCK_STATE=st, GHOSTTY_DOCK_SURFACE="S1")
passed = failed = 0
def check(what, ok):
    global passed, failed
    print(("  ok   " if ok else "  FAIL ") + what)
    if ok: passed += 1
    else: failed += 1
def app():
    # Stands in for Ghostty Dock: its pid is what the tab reports.
    p = subprocess.Popen(["sleep", "300"]); env["GHOSTTY_DOCK_HOLD_TEST_APP"] = str(p.pid); return p
def spawn(args):
    pid, fd = pty.fork()
    if pid == 0:
        fcntl.ioctl(0, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 80, 0, 0))
        os.execve(HOLD, ["ghostty-dock-hold"] + args, env)
    return pid, fd
def read(fd, t=1.0):
    out = b""; end = time.time() + t
    while time.time() < end:
        if select.select([fd], [], [], 0.1)[0]:
            try: out += os.read(fd, 65536)
            except OSError: break
    return out
def lst(*a): return subprocess.run([HOLD, "list", *a], env=env, capture_output=True, text=True).stdout

fake = app()
pid, fd = spawn(["new", "--", "/bin/sh", "-c", "printf '\\033[?2004h\\033]2;mytitle\\007'; echo hello; cat"])
check("runs the program", b"hello" in read(fd, 3))
os.write(fd, b"abc\r")
check("passes keys to it", b"abc" in read(fd))
check("lists it as attached", "\t1\t" in lst())

open(st + "/sessions/srf-S1.json", "w").write("{}")
fake.kill(); fake.wait(); os.kill(pid, signal.SIGKILL); os.waitpid(pid, 0); time.sleep(0.5)
check("keeps running when the app goes", "\t0\t" in lst("--detached"))

name = lst().split("\t")[0]
fake = app(); env["GHOSTTY_DOCK_SURFACE"] = "S2"
pid, fd = spawn(["attach", name])
out = read(fd)
check("replays the output on reattach", b"hello" in out and b"abc" in out)
check("restores the modes and title", out.rstrip().endswith(b"\x1b[?2004h\x1b]2;mytitle\x07"))
check("moves the status to the new surface", os.listdir(st + "/sessions") == ["srf-S2.json"]
      and open(f"{st}/hold/{name}.surface").read().strip() == "S2")
os.write(fd, b"again\r")
check("keys reach it after reattach", b"again" in read(fd))

pid2, fd2 = spawn(["attach", name]); read(fd2, 0.5)
check("a newer tab takes over", os.waitpid(pid, os.WNOHANG)[0] == pid)

os.kill(pid2, signal.SIGHUP); time.sleep(1.5)
check("closing the tab ends the program", lst() == "")
fake.kill()

pid, fd = spawn(["new", "--login", "--", "/bin/sh", "-c", "echo bye"])
check("the program ending closes the tab", b"bye" in read(fd) and os.waitpid(pid, 0)[1] == 0 and lst() == "")

# A program a wrapper script started is asked to redraw like one started
# directly; the script is a shell, but not one at its prompt.
fake = app(); env["GHOSTTY_DOCK_SURFACE"] = "S3"
prog = "import signal,sys,time; signal.signal(signal.SIGWINCH, lambda *a: print('redraw', flush=True)); print('up', flush=True); time.sleep(30)"
pid, fd = spawn(["new", "--", "/bin/bash", "-c", f"python3 -c \"{prog}\"; true"])
before = read(fd).count(b"redraw")
fake.kill(); fake.wait(); os.kill(pid, signal.SIGKILL); os.waitpid(pid, 0); time.sleep(0.5)
fake = app()
pid, fd = spawn(["attach", lst().split("\t")[0]])
check("a wrapped program redraws on reattach", read(fd, 1.5).count(b"redraw") > before)
os.kill(pid, signal.SIGHUP); time.sleep(1.5); fake.kill()

# A window closed with its sessions kept: the app marks the terminal first.
fake = app(); env["GHOSTTY_DOCK_SURFACE"] = "S4"
pid, fd = spawn(["new", "--", "/bin/sh", "-c", "echo kept; cat"])
read(fd)
os.makedirs(st + "/hold/letgo", exist_ok=True); open(st + "/hold/letgo/S4", "w").close()
os.kill(pid, signal.SIGHUP); os.waitpid(pid, 0); time.sleep(1.5)
check("a let-go tab leaves its program running", "\t0\t" in lst("--detached")
      and not os.path.exists(st + "/hold/letgo/S4"))
name = lst().split("\t")[0]
pid, fd = spawn(["attach", name])
check("and it reattaches", b"kept" in read(fd))
os.kill(pid, signal.SIGHUP); time.sleep(1.5)
check("closing it then ends it", lst() == "")
fake.kill()

pid, fd = spawn(["new", "--", "/nonexistent/prog"])
read(fd); os.waitpid(pid, 0)
check("a program that cannot start leaves no holder", lst() == "")

# A tab that stops taking output (Ghostty busy, the Mac stalled) is kept,
# never closed: once it reads again it is redrawn from the kept output.
fake = app(); env["GHOSTTY_DOCK_SURFACE"] = "S5"
pid, fd = spawn(["new", "--", "/usr/bin/yes", "spam-spam-spam-spam-spam-spam-spam"])
read(fd, 0.5)
time.sleep(10)
out = read(fd, 3)
check("a tab that stops reading is not closed", os.waitpid(pid, os.WNOHANG)[0] == 0 and "\t1\t" in lst())
check("and is redrawn when it reads again", b"\x1b[2J" in out and b"spam" in read(fd, 1))
subprocess.run([HOLD, "kill-detached"], env=env)
subprocess.run([HOLD, "kill", lst().split("\t")[0]], env=env)
os.kill(pid, signal.SIGKILL); os.waitpid(pid, 0); time.sleep(1.5); fake.kill()

# Output that pops the keyboard-mode stack below zero then sets a mode
# (a cat of a binary file can) wrote past the stack and could kill the holder.
fake = app(); env["GHOSTTY_DOCK_SURFACE"] = "S7"
pid, fd = spawn(["new", "--", "/bin/sh", "-c",
                 "printf '\\033[<-50u'; i=0; while [ $i -lt 200 ]; do printf '\\033[=1u'; i=$((i+1)); done; echo survived; cat"])
check("a negative keyboard-mode pop does not harm it", b"survived" in read(fd, 2) and "\t1\t" in lst())
name = lst().split("\t")[0]
fake.kill(); fake.wait(); os.kill(pid, signal.SIGKILL); os.waitpid(pid, 0); time.sleep(0.5)
fake = app()
pid, fd = spawn(["attach", name])
check("and it still replays", b"survived" in read(fd))
os.kill(pid, signal.SIGHUP); os.waitpid(pid, 0); time.sleep(1.5); fake.kill()

# A big paste into a program that is busy writing and not reading its input,
# in raw mode as Claude Code is: the holder blocked writing it, stopped
# reading the output, and the tab froze for good.
fake = app(); env["GHOSTTY_DOCK_SURFACE"] = "S8"
pid, fd = spawn(["new", "--", "/bin/sh", "-c", "stty raw -echo; while :; do echo busy; sleep 0.01; done"])
read(fd, 0.5)
# Written from a thread while the output is read: the tab's own terminal
# would otherwise fill and stop the test, not the holder.
import threading
writer = threading.Thread(target=lambda: (os.write(fd, b"p" * 6000), os.write(fd, b"q" * 6000)), daemon=True)
writer.start(); read(fd, 3); writer.join(5)
check("a big paste into a busy program does not freeze the tab", b"busy" in read(fd, 2))
os.kill(pid, signal.SIGHUP); os.waitpid(pid, 0); time.sleep(1.5); fake.kill()
check("and closing it still ends it", lst() == "")

# A holder that stops taking keys: the tab asks, waits when told to, and
# carries on when the holder recovers.
fake = app(); env["GHOSTTY_DOCK_SURFACE"] = "S6"
pid, fd = spawn(["new", "--", "/bin/sh", "-c", "stty raw -echo; echo ready; cat >/dev/null"])
read(fd)
holder = int(lst().split("\t")[1])
os.kill(holder, signal.SIGSTOP)
os.set_blocking(fd, False)
end = time.time() + 3
while time.time() < end:
    try: os.write(fd, b"x" * 512)
    except BlockingIOError: time.sleep(0.05)
os.set_blocking(fd, True)
out = read(fd, 7)
check("an unresponsive session is asked about, not closed",
      b"not responding" in out and os.waitpid(pid, os.WNOHANG)[0] == 0)
os.write(fd, b"W"); read(fd, 0.5)
os.kill(holder, signal.SIGCONT)
time.sleep(2)
check("waiting keeps the tab and the session", os.waitpid(pid, os.WNOHANG)[0] == 0 and "\t1\t" in lst())

# K closes the tab and ends the session.
os.kill(holder, signal.SIGSTOP)
os.set_blocking(fd, False)
end = time.time() + 3
while time.time() < end:
    try: os.write(fd, b"y" * 512)
    except BlockingIOError: time.sleep(0.05)
os.set_blocking(fd, True)
read(fd, 7)
os.write(fd, b"K")
time.sleep(3)
os.kill(holder, signal.SIGCONT)
time.sleep(2)
check("K closes the tab and ends the session", os.waitpid(pid, os.WNOHANG)[0] == pid and lst() == "")
fake.kill()

# Parking: the program ends to free memory and the tab stays; the first key
# runs the resume command (under the login shell it had), and closing a
# parked tab ends the holder.
fake = app(); env["GHOSTTY_DOCK_SURFACE"] = "S7"
pid, fd = spawn(["new", "--login", "--", "/bin/sh"])
read(fd, 1)
os.write(fd, b"sleep 300; echo first-ended\r"); read(fd, 1)
name = lst().split("\t")[0]
r = subprocess.run([HOLD, "park", name, "echo resumed-$((40+2))"], env=env)
out = read(fd, 3)
check("park answers", r.returncode == 0)
check("a parked tab stays and says so", b"Parked to free memory" in out and os.waitpid(pid, os.WNOHANG)[0] == 0)
check("it lists as parked", lst().rstrip("\n").endswith("\tparked"))
os.write(fd, b"x")
out = read(fd, 3)
check("a key resumes it with the command", b"resumed-42" in out)
check("then the login shell, not the end of the tab", os.waitpid(pid, os.WNOHANG)[0] == 0 and "\t1\t" in lst())
os.write(fd, b"echo still-here\r")
check("which takes keys", b"still-here" in read(fd, 2))
name = lst().split("\t")[0]
subprocess.run([HOLD, "park", name, "true"], env=env); read(fd, 3)
os.kill(pid, signal.SIGHUP); time.sleep(1.5)
check("closing a parked tab ends its holder", lst() == "")
fake.kill()

stalls = open(st + "/hold-stalls.log").read() if os.path.exists(st + "/hold-stalls.log") else ""
check("stalls are written down", "not taking output" in stalls and "tab asked" in stalls and "answer: K" in stalls)

print(f"{passed} passed, {failed} failed")
sys.exit(1 if failed else 0)
PY
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
