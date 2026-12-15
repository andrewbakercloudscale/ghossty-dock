// ghostty-dock-hold: keeps a terminal's program running when Ghostty Dock
// quits, crashes or restarts, so its tabs come back as they were.
//
// Ghostty Dock runs every tab as `ghostty-dock-hold new -- <command>`. That
// starts a holder (the "master"): a small process of its own, outside the
// app, that runs the command in a pseudo-terminal and keeps the last few MB
// of its output. The tab itself is only a client that passes keys in and
// output out over a socket in ~/.local/state/ghostty-dock/hold.
//
// When the tab is closed the command is hung up, as in any terminal. When
// the app goes away (quit, crash, restart) the holder keeps the command
// running, and the next app reattaches a tab to it with `attach <name>`:
// the kept output is replayed, so scrollback and search still work, and a
// full-screen program is asked to redraw.

#ifdef __linux__
// Linux: /proc in place of libproc and sysctl, pty.h in place of util.h,
// and a systemd scope of its own in place of the launchd job (own_scope).
#define _GNU_SOURCE
#endif
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#ifdef __APPLE__
#include <libproc.h>
#endif
#include <limits.h>
#include <poll.h>
#include <pwd.h>
#include <signal.h>
#include <spawn.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#ifdef __APPLE__
#include <sys/proc.h>
#endif
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/stat.h>
#ifdef __APPLE__
#include <sys/sysctl.h>
#endif
#include <sys/time.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>
#ifdef __APPLE__
#include <util.h>
#else
#include <pty.h>

// libproc's names, from /proc.
#define PROC_PIDPATHINFO_MAXSIZE 4096

// The process's name (its comm, as ps shows it); "" when it is gone.
static void proc_name(pid_t pid, char *out, size_t n) {
    char path[64];
    out[0] = 0;
    snprintf(path, sizeof path, "/proc/%d/comm", (int)pid);
    FILE *f = fopen(path, "r");
    if (!f) return;
    if (!fgets(out, (int)n, f)) out[0] = 0;
    fclose(f);
    out[strcspn(out, "\n")] = 0;
}

// /proc/<pid>/stat past the name: state, ppid, pgrp, ... (the name can
// hold spaces and parentheses, so it is skipped from the last ')').
static int proc_stat(pid_t pid, char *state, pid_t *ppid, pid_t *pgrp, unsigned long *flags) {
    char path[64], buf[1024];
    snprintf(path, sizeof path, "/proc/%d/stat", (int)pid);
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return -1;
    ssize_t n = read(fd, buf, sizeof buf - 1);
    close(fd);
    if (n <= 0) return -1;
    buf[n] = 0;
    char *p = strrchr(buf, ')');
    if (!p) return -1;
    char st = 0;
    int pp = 0, pg = 0, sess = 0, tty = 0, tpgid = 0;
    unsigned long fl = 0;
    if (sscanf(p + 1, " %c %d %d %d %d %d %lu", &st, &pp, &pg, &sess, &tty, &tpgid, &fl) < 7) return -1;
    if (state) *state = st;
    if (ppid) *ppid = pp;
    if (pgrp) *pgrp = pg;
    if (flags) *flags = fl;
    return 0;
}

extern char **environ;

// Moves the holder into a systemd scope of its own, as the Mac makes it a
// launchd job of its own: a holder left in the app's cgroup is killed with
// it when the app runs as a systemd service (D-Bus activation) and that
// stops. Programs started after the move are in the scope too. Without a
// systemd user manager (headless tests) the call fails and nothing changes.
static void own_scope(const char *name) {
    if (getenv("GHOSTTY_DOCK_HOLD_NO_SCOPE")) return;
    char unit[96], pid[24];
    snprintf(unit, sizeof unit, "ghostty-dock-hold-%s.scope", name);
    snprintf(pid, sizeof pid, "%d", (int)getpid());
    char *args[] = {"busctl", "--user", "--quiet", "--timeout=1", "call", "org.freedesktop.systemd1",
                    "/org/freedesktop/systemd1", "org.freedesktop.systemd1.Manager", "StartTransientUnit",
                    "ssa(sv)a(sa(sv))", unit, "fail", "2", "PIDs", "au", "1", pid,
                    "CollectMode", "s", "inactive-or-failed", "0", NULL};
    pid_t c;
    if (posix_spawnp(&c, "busctl", NULL, NULL, args, environ) != 0) return;
    int st = 0;
    while (waitpid(c, &st, 0) < 0) if (errno != EINTR) return;
    if (!WIFEXITED(st) || WEXITSTATUS(st) != 0) return;
    // The move happens as the job runs, just after the answer.
    for (int i = 0; i < 50; i++) {
        char buf[1024] = "";
        int fd = open("/proc/self/cgroup", O_RDONLY | O_CLOEXEC);
        if (fd < 0) return;
        ssize_t n = read(fd, buf, sizeof buf - 1);
        close(fd);
        if (n > 0) { buf[n] = 0; if (strstr(buf, unit)) return; }
        usleep(10000);
    }
}
#endif

// The output kept for a reattach: 4 MB, or 1 MB on a Mac with 8 GB or
// less, where 20 tabs' worth was 80 MB (see ring_size_for_mac).
static size_t RING_SIZE = 4 * 1024 * 1024;
#define MAX_MODES 32
#define MAX_KITTY 16

enum { PKT_HELLO = 'H', PKT_INPUT = 'I', PKT_WINSIZE = 'W', PKT_INFO = 'Q', PKT_KILL = 'K',
       PKT_DETACH = 'D', PKT_CLOSE = 'C', PKT_PARK = 'P' };

static char hold_dir[512];
static char state_dir[512];

static void die(const char *what) {
    fprintf(stderr, "ghostty-dock-hold: %s: %s\n", what, strerror(errno));
    exit(1);
}

static void set_dirs(void) {
    const char *s = getenv("GHOSTTY_DOCK_STATE");
    const char *home = getenv("HOME");
    if (!home) home = getpwuid(getuid())->pw_dir;
    if (s && *s) snprintf(state_dir, sizeof state_dir, "%s", s);
    else snprintf(state_dir, sizeof state_dir, "%s/.local/state/ghostty-dock", home);
    snprintf(hold_dir, sizeof hold_dir, "%s/hold", state_dir);
    mkdir(state_dir, 0700);
    mkdir(hold_dir, 0700);
}

// One line per ended session in hold-exits.log, so a mass exit can be told
// apart from a user close afterwards: how the command ended (exit code or
// signal), whether the app had hung up on it, and how long it ran.
extern char **environ;

static char hold_label[128];  // set when running as a launchd job

static void log_exit(const char *name, pid_t child, time_t created, int st, int hung_up) {
    char path[600], when[32], how[48];
    snprintf(path, sizeof path, "%s/hold-exits.log", state_dir);
    time_t now = time(NULL);
    strftime(when, sizeof when, "%Y-%m-%d %H:%M:%S", localtime(&now));
    if (st == -1) snprintf(how, sizeof how, "unknown");
    else if (WIFSIGNALED(st)) snprintf(how, sizeof how, "signal %d (%s)", WTERMSIG(st), strsignal(WTERMSIG(st)));
    else if (WIFEXITED(st)) snprintf(how, sizeof how, "exit %d", WEXITSTATUS(st));
    else snprintf(how, sizeof how, "status 0x%x", st);
    FILE *f = fopen(path, "a");
    if (!f) return;
    fprintf(f, "%s epoch=%ld hold=%s holder=%d child=%d ran=%lds how=%s%s\n", when, (long)now, name,
            (int)getpid(), (int)child, (long)(now - created), how, hung_up ? " app-hung-up" : "");
    fclose(f);
}

// A tab that stopped taking output or keys, for finding out why (the app's
// own stalls are in stalls.log beside it).
static void log_stall(const char *name, const char *fmt, ...) {
    char path[600], when[32], text[256];
    snprintf(path, sizeof path, "%s/hold-stalls.log", state_dir);
    time_t now = time(NULL);
    strftime(when, sizeof when, "%Y-%m-%d %H:%M:%S", localtime(&now));
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(text, sizeof text, fmt, ap);
    va_end(ap);
    FILE *f = fopen(path, "a");
    if (!f) return;
    fprintf(f, "%s hold=%s pid=%d %s\n", when, name, (int)getpid(), text);
    fclose(f);
}

static void sock_path(const char *name, char *out, size_t n) { snprintf(out, n, "%s/%s.sock", hold_dir, name); }

static int write_all(int fd, const void *buf, size_t len) {
    const char *p = buf;
    while (len > 0) {
        ssize_t w = write(fd, p, len);
        if (w < 0) {
            if (errno == EINTR) continue;
            if (errno == EAGAIN) { struct pollfd pf = {fd, POLLOUT, 0}; if (poll(&pf, 1, 5000) <= 0) return -1; continue; }
            return -1;
        }
        p += w;
        len -= (size_t)w;
    }
    return 0;
}

static int read_all(int fd, void *buf, size_t len) {
    char *p = buf;
    while (len > 0) {
        ssize_t r = read(fd, p, len);
        if (r < 0 && errno == EINTR) continue;
        if (r <= 0) return -1;
        p += r;
        len -= (size_t)r;
    }
    return 0;
}

static int send_pkt(int fd, char type, const void *data, uint32_t len) {
    char hdr[5] = {type, (char)(len & 0xff), (char)((len >> 8) & 0xff), (char)((len >> 16) & 0xff), (char)(len >> 24)};
    if (write_all(fd, hdr, 5) < 0) return -1;
    return len ? write_all(fd, data, len) : 0;
}

static int connect_to(const char *name) {
    struct sockaddr_un a = {.sun_family = AF_UNIX};
    sock_path(name, a.sun_path, sizeof a.sun_path);
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    if (connect(fd, (struct sockaddr *)&a, sizeof a) < 0) { close(fd); return -1; }
    return fd;
}

// True while the process runs and is not exiting: a crashed or quitting
// app is still there for a moment, closing its terminals.
static int alive(pid_t pid) {
    if (pid <= 0) return 0;
#ifdef __linux__
    // PF_EXITING (0x4): set as it starts exiting, before its files (the
    // terminals' ptys) are closed.
    char st = 0;
    unsigned long flags = 0;
    if (proc_stat(pid, &st, NULL, NULL, &flags) < 0) return 0;
    return st != 'Z' && st != 'X' && st != 'x' && !(flags & 0x4);
#else
    struct kinfo_proc kp;
    size_t len = sizeof kp;
    int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, pid};
    if (sysctl(mib, 4, &kp, &len, NULL, 0) < 0 || len == 0) return 0;
    if (kp.kp_proc.p_stat == SZOMB || (kp.kp_proc.p_flag & P_WEXIT)) return 0;
    return 1;
#endif
}

// The Ghostty process this runs in, from the parent chain.
static pid_t find_app(void) {
    const char *test = getenv("GHOSTTY_DOCK_HOLD_TEST_APP");
    if (test) return atoi(test);
    pid_t pid = getppid();
    for (int hops = 0; pid > 1 && hops < 20; hops++) {
        char name[PROC_PIDPATHINFO_MAXSIZE] = "";
        proc_name(pid, name, sizeof name);
        // "Ghostty Dock" from 1.0.321; "ghostty" before.
        if (strcmp(name, "ghostty") == 0 || strcmp(name, "Ghostty Dock") == 0) return pid;
#ifdef __linux__
        pid_t pp = 0;
        if (proc_stat(pid, NULL, &pp, NULL, NULL) < 0) break;
        pid = pp;
#else
        struct kinfo_proc kp;
        size_t len = sizeof kp;
        int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, pid};
        if (sysctl(mib, 4, &kp, &len, NULL, 0) < 0 || len == 0) break;
        pid = kp.kp_eproc.e_ppid;
#endif
    }
    return 0;
}

// The app writes its pid to hold/quitting as it quits: its terminals then
// let go of their holders instead of hanging them up.
static int app_quitting(pid_t app) {
    if (app <= 0) return 0;
    char path[600], buf[32] = "";
    snprintf(path, sizeof path, "%s/quitting", hold_dir);
    FILE *f = fopen(path, "r");
    if (!f) return 0;
    if (!fgets(buf, sizeof buf, f)) buf[0] = 0;
    fclose(f);
    return atoi(buf) == app;
}

// The app writes hold/letgo/<surface> for each terminal of a window it is
// closing with its sessions kept: that terminal lets go of its holder, the
// holder keeps running, and the app reattaches it in another window.
static int let_go(void) {
    const char *surface = getenv("GHOSTTY_DOCK_SURFACE");
    if (!surface || !*surface || strchr(surface, '/')) return 0;
    char path[700];
    snprintf(path, sizeof path, "%s/letgo/%s", hold_dir, surface);
    return unlink(path) == 0;
}

// ---- master ----------------------------------------------------------------

static char *ring;
static size_t ring_head, ring_len;

// The terminal modes a program set before the kept output began, so a
// reattached tab gets keys and mouse reports in the form the program expects.
static struct { int mode; int on; } modes[MAX_MODES];
static int nmodes;
static int kitty[MAX_KITTY], nkitty;
static int other_keys = -1, keypad;
static char title[512], cwd_osc[1024];

static enum { P_GROUND, P_ESC, P_CSI, P_OSC, P_OSC_ESC } pstate;
static char pbuf[1100];
static size_t plen;

static void set_mode(int mode, int on) {
    for (int i = 0; i < nmodes; i++) if (modes[i].mode == mode) { modes[i].on = on; return; }
    if (nmodes < MAX_MODES) { modes[nmodes].mode = mode; modes[nmodes].on = on; nmodes++; }
}

static int mode_on(int mode) {
    for (int i = 0; i < nmodes; i++) if (modes[i].mode == mode) return modes[i].on;
    return 0;
}

static void end_csi(char final) {
    pbuf[plen] = 0;
    if (pbuf[0] == '?' && (final == 'h' || final == 'l')) {
        char *p = pbuf + 1;
        while (*p) {
            set_mode((int)strtol(p, &p, 10), final == 'h');
            if (*p == ';') p++; else break;
        }
    } else if (final == 'u' && pbuf[0] == '>') {
        if (nkitty < MAX_KITTY) kitty[nkitty++] = atoi(pbuf + 1);
    } else if (final == 'u' && pbuf[0] == '<') {
        // pbuf takes '-': "ESC[<-50u" made nkitty 50, and the next "=" wrote
        // past kitty[MAX_KITTY] (a cat of a binary file could do it).
        int n = pbuf[1] ? atoi(pbuf + 1) : 1;
        if (n < 0) n = 0;
        nkitty = n >= nkitty ? 0 : nkitty - n;
    } else if (final == 'u' && pbuf[0] == '=') {
        int flags = atoi(pbuf + 1), how = 1;
        char *semi = strchr(pbuf, ';');
        if (semi) how = atoi(semi + 1);
        if (nkitty <= 0 || nkitty > MAX_KITTY) { nkitty = 0; kitty[nkitty++] = 0; }
        int *top = &kitty[nkitty - 1];
        *top = how == 2 ? (*top | flags) : how == 3 ? (*top & ~flags) : flags;
    } else if (final == 'm' && pbuf[0] == '>' && strncmp(pbuf, ">4", 2) == 0) {
        other_keys = pbuf[2] == ';' ? atoi(pbuf + 3) : 0;
    }
}

static void end_osc(void) {
    pbuf[plen] = 0;
    if ((pbuf[0] == '0' || pbuf[0] == '2') && pbuf[1] == ';') snprintf(title, sizeof title, "%s", pbuf + 2);
    else if (pbuf[0] == '7' && pbuf[1] == ';') snprintf(cwd_osc, sizeof cwd_osc, "%s", pbuf + 2);
}

static void track(const char *buf, size_t n) {
    for (size_t i = 0; i < n; i++) {
        unsigned char c = (unsigned char)buf[i];
        switch (pstate) {
        case P_GROUND:
            if (c == 0x1b) pstate = P_ESC;
            break;
        case P_ESC:
            if (c == '[') { pstate = P_CSI; plen = 0; }
            else if (c == ']') { pstate = P_OSC; plen = 0; }
            else { if (c == '=') keypad = 1; else if (c == '>') keypad = 0; pstate = P_GROUND; }
            break;
        case P_CSI:
            if (c >= 0x40 && c <= 0x7e) { end_csi((char)c); pstate = P_GROUND; }
            else if (plen < 64) pbuf[plen++] = (char)c;
            else pstate = P_GROUND;
            break;
        case P_OSC:
            if (c == 0x07) { end_osc(); pstate = P_GROUND; }
            else if (c == 0x1b) pstate = P_OSC_ESC;
            else if (plen < sizeof pbuf - 1) pbuf[plen++] = (char)c;
            break;
        case P_OSC_ESC:
            if (c == '\\') end_osc();
            pstate = c == 0x1b ? P_ESC : P_GROUND;
            if (c == '[') { pstate = P_CSI; plen = 0; }
            break;
        }
    }
}

static void keep(const char *buf, size_t n) {
    track(buf, n);
    if (n >= RING_SIZE) { buf += n - RING_SIZE; n = RING_SIZE; }
    size_t tail = (ring_head + ring_len) % RING_SIZE;
    size_t first = n < RING_SIZE - tail ? n : RING_SIZE - tail;
    memcpy(ring + tail, buf, first);
    memcpy(ring, buf + first, n - first);
    ring_len += n;
    if (ring_len > RING_SIZE) { ring_head = (ring_head + ring_len - RING_SIZE) % RING_SIZE; ring_len = RING_SIZE; }
}

// The kept output as one block, from the first line start once it has wrapped.
static char *kept(size_t *n) {
    char *out = malloc(ring_len + 1);
    if (!out) { *n = 0; return NULL; }
    size_t first = ring_len < RING_SIZE - ring_head ? ring_len : RING_SIZE - ring_head;
    memcpy(out, ring + ring_head, first);
    memcpy(out + first, ring, ring_len - first);
    size_t skip = 0;
    if (ring_len == RING_SIZE) {
        char *nl = memchr(out, '\n', ring_len < 65536 ? ring_len : 65536);
        if (nl) skip = (size_t)(nl - out) + 1;
    }
    *n = ring_len - skip;
    memmove(out, out + skip, *n);
    return out;
}

// Whether the alternate screen was last switched on or off in the replay
// (1), not at all (-1) or off (0).
static int replay_alt(const char *buf, size_t n) {
    for (size_t i = n; i-- > 3;) {
        if (buf[i] != 'h' && buf[i] != 'l') continue;
        const char *pats[] = {"\x1b[?1049", "\x1b[?1047", "\x1b[?47"};
        for (int k = 0; k < 3; k++) {
            size_t pl = strlen(pats[k]);
            if (i >= pl && memcmp(buf + i - pl, pats[k], pl) == 0) return buf[i] == 'h';
        }
    }
    return -1;
}

static int is_shell(pid_t pid) {
    char name[PROC_PIDPATHINFO_MAXSIZE] = "";
    proc_name(pid, name, sizeof name);
    const char *shells[] = {"zsh", "bash", "fish", "sh", "dash", "tcsh", "csh", "ksh", "nu", "elvish"};
    for (size_t i = 0; i < sizeof shells / sizeof *shells; i++) if (strcmp(name, shells[i]) == 0) return 1;
    return 0;
}

// Whether the foreground group is just a shell at its prompt. A script that
// launches a program (a wrapper around claude) keeps it in its own group.
static int shell_only(pid_t pgrp) {
#ifdef __linux__
    DIR *d = opendir("/proc");
    if (!d) return is_shell(pgrp);
    struct dirent *e;
    int any = 0, only = 1;
    while ((e = readdir(d))) {
        if (e->d_name[0] < '1' || e->d_name[0] > '9') continue;
        pid_t pid = (pid_t)atoi(e->d_name), pg = 0;
        if (proc_stat(pid, NULL, NULL, &pg, NULL) < 0 || pg != pgrp) continue;
        any = 1;
        if (!is_shell(pid)) { only = 0; break; }
    }
    closedir(d);
    return any ? only : is_shell(pgrp);
#else
    pid_t pids[256];
    int n = proc_listpids(PROC_PGRP_ONLY, (uint32_t)pgrp, pids, sizeof pids) / (int)sizeof *pids;
    if (n <= 0) return is_shell(pgrp);
    for (int i = 0; i < n; i++) if (pids[i] > 0 && !is_shell(pids[i])) return 0;
    return 1;
#endif
}

// What is on its way to the tab. The tab's socket never blocks the holder:
// output waits here, and a tab that falls this far behind is redrawn
// from the kept output instead once it reads again.
#define OQ_MAX (3 * RING_SIZE)
static char *oq;
static const char *hold_name = "";
static size_t oq_len, oq_off, oq_cap;

static void oq_reset(void) { oq_len = oq_off = 0; }

// Since when output has been waiting for a tab that takes none, and whether
// that was written down.
static time_t stuck_since;
static int stuck_logged;

static int oq_add(const void *p, size_t n) {
    if (oq_len - oq_off + n > OQ_MAX) { oq_reset(); return -1; }
    if (oq_off && oq_len + n > oq_cap) {
        memmove(oq, oq + oq_off, oq_len - oq_off);
        oq_len -= oq_off;
        oq_off = 0;
    }
    if (oq_len + n > oq_cap) {
        size_t c = oq_cap ? oq_cap : 65536;
        while (c < oq_len + n) c *= 2;
        char *q = realloc(oq, c);
        if (!q) { oq_reset(); return -1; }
        oq = q;
        oq_cap = c;
    }
    memcpy(oq + oq_len, p, n);
    oq_len += n;
    return 0;
}

// Sends what the tab takes now, without waiting.
static void oq_flush(int fd) {
    while (oq_off < oq_len) {
        ssize_t w = write(fd, oq + oq_off, oq_len - oq_off);
        if (w > 0) { oq_off += (size_t)w; continue; }
        if (w < 0 && errno == EINTR) continue;
        break;
    }
    if (oq_off < oq_len && !stuck_since) stuck_since = time(NULL);
    if (oq_off == oq_len) {
        if (stuck_logged) log_stall(hold_name, "tab taking output again after %lds", (long)(time(NULL) - stuck_since));
        stuck_since = 0;
        stuck_logged = 0;
        oq_reset();
        if (oq_cap > 1024 * 1024) { free(oq); oq = NULL; oq_cap = 0; }
    }
}

// Queues the kept output and the modes for the tab; -1 when it is too far
// behind to take it.
static int replay(int pty, struct winsize ws) {
    size_t n;
    char *buf = kept(&n);
    if (!buf) return -1;
    if (oq_add("\x1b[0m", 4) < 0 || oq_add(buf, n) < 0) { free(buf); return -1; }
    char out[2048];
    size_t o = 0;
    o += (size_t)snprintf(out + o, sizeof out - o, "\x1b[0m\x1b[?2026l");
    int alt = replay_alt(buf, n), want = mode_on(1049) || mode_on(1047) || mode_on(47);
    if (alt == -1 ? want : alt != want) o += (size_t)snprintf(out + o, sizeof out - o, "\x1b[?1049%c", want ? 'h' : 'l');
    for (int i = 0; i < nmodes; i++) {
        int m = modes[i].mode;
        if (m == 1049 || m == 1047 || m == 47 || m == 2026) continue;
        o += (size_t)snprintf(out + o, sizeof out - o, "\x1b[?%d%c", m, modes[i].on ? 'h' : 'l');
    }
    for (int i = 0; i < nkitty && o < sizeof out - 32; i++) o += (size_t)snprintf(out + o, sizeof out - o, "\x1b[>%du", kitty[i]);
    if (other_keys >= 0) o += (size_t)snprintf(out + o, sizeof out - o, "\x1b[>4;%dm", other_keys);
    if (keypad) o += (size_t)snprintf(out + o, sizeof out - o, "\x1b=");
    free(buf);
    if (oq_add(out, o) < 0) return -1;
    if (title[0] && (oq_add("\x1b]2;", 4) < 0 || oq_add(title, strlen(title)) < 0
                     || oq_add("\x07", 1) < 0)) return -1;
    if (cwd_osc[0] && (oq_add("\x1b]7;", 4) < 0 || oq_add(cwd_osc, strlen(cwd_osc)) < 0
                       || oq_add("\x07", 1) < 0)) return -1;

    // A program redraws on a size change; a shell would only print its prompt again.
    pid_t fg = pty >= 0 ? tcgetpgrp(pty) : 0;
    if (fg > 0 && !shell_only(fg) && ws.ws_col > 2) {
        struct winsize nudge = ws;
        nudge.ws_col--;
        ioctl(pty, TIOCSWINSZ, &nudge);
        usleep(50000);
    }
    ioctl(pty, TIOCSWINSZ, &ws);
    return 0;
}

static void cwd_of(pid_t pid, char *out, size_t n) {
#ifdef __linux__
    char path[64];
    out[0] = 0;
    snprintf(path, sizeof path, "/proc/%d/cwd", (int)pid);
    ssize_t r = readlink(path, out, n - 1);
    out[r > 0 ? r : 0] = 0;
#else
    struct proc_vnodepathinfo vpi;
    out[0] = 0;
    if (proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vpi, sizeof vpi) == sizeof vpi)
        snprintf(out, n, "%s", vpi.pvi_cdir.vip_path);
#endif
}

static volatile sig_atomic_t child_exited;
static void on_chld(int sig) { (void)sig; child_exited = 1; }

struct hello { uint16_t rows, cols; int32_t app; };

static size_t ring_size_for_mac(void) {
#ifdef __linux__
    // The same rule on Linux: 1 MB with 8 GB or less.
    long pages = sysconf(_SC_PHYS_PAGES), page = sysconf(_SC_PAGESIZE);
    uint64_t mem = pages > 0 && page > 0 ? (uint64_t)pages * (uint64_t)page : 0;
    if (mem && mem <= (8ULL << 30)) return 1024 * 1024;
    return 4 * 1024 * 1024;
#else
    uint64_t mem = 0;
    size_t len = sizeof mem;
    if (sysctlbyname("hw.memsize", &mem, &len, NULL, 0) == 0 && mem && mem <= (8ULL << 30)) return 1024 * 1024;
    return 4 * 1024 * 1024;
#endif
}

// Starts argv in a new pseudo-terminal: its pid, and the pty in *pty.
static pid_t spawn(int *pty, struct winsize *ws, int login, char **argv, char *hold_env) {
    pid_t child = forkpty(pty, NULL, NULL, ws);
    if (child < 0) return -1;
    if (child == 0) {
#ifndef __APPLE__
        // Ignored signals stay ignored across exec: the program gets the
        // defaults, or a parked tab's resumed shell would ignore its hangup
        // and `yes | head` would never end.
        signal(SIGHUP, SIG_DFL);
        signal(SIGPIPE, SIG_DFL);
        signal(SIGCHLD, SIG_DFL);
#endif
        putenv(hold_env);
        // Ghostty sets up its shell integration only for a shell it starts
        // itself; this one is started here, so do the same for zsh.
        const char *base = strrchr(argv[0], '/');
        base = base ? base + 1 : argv[0];
        const char *res = getenv("GHOSTTY_RESOURCES_DIR");
        if (strcmp(base, "zsh") == 0 && res && !getenv("GHOSTTY_DOCK_NO_INTEGRATION")) {
            char integ[1024];
            snprintf(integ, sizeof integ, "%s/shell-integration/zsh", res);
            struct stat st;
#ifdef __APPLE__
            if (stat(integ, &st) == 0) {
#else
            // Linux: Ghostty already set it up for the shell it runs (the
            // holder wraps Ghostty's own argv); doing it again would lose
            // the user's own ZDOTDIR.
            const char *cur = getenv("ZDOTDIR");
            if (stat(integ, &st) == 0 && !(cur && strcmp(cur, integ) == 0)) {
#endif
                const char *old = getenv("ZDOTDIR");
                if (old) setenv("GHOSTTY_ZSH_ZDOTDIR", old, 1);
                setenv("ZDOTDIR", integ, 1);
            }
        }
        char *file = argv[0];
        if (login) {
            char *a0 = malloc(strlen(base) + 2);
            sprintf(a0, "-%s", base);
            argv[0] = a0;
        }
        execvp(file, argv);
        fprintf(stderr, "ghostty-dock-hold: %s: %s\n", file, strerror(errno));
        _exit(127);
    }
    // Typed input is queued and written as the program takes it (iq_flush):
    // a blocking write of a big paste while the program was busy writing
    // stopped this loop reading its output, and both waited for ever.
    fcntl(*pty, F_SETFL, fcntl(*pty, F_GETFL) | O_NONBLOCK);
    return child;
}

// Input for the program, written as its pty takes it.
#define IQ_SIZE (64 * 1024)
static char iq[IQ_SIZE];
static size_t iq_len, iq_off;

static void iq_reset(void) { iq_len = iq_off = 0; }

static void iq_flush(int pty) {
    while (pty >= 0 && iq_off < iq_len) {
        ssize_t w = write(pty, iq + iq_off, iq_len - iq_off);
        if (w > 0) { iq_off += (size_t)w; continue; }
        if (w < 0 && errno == EINTR) continue;
        if (w < 0 && errno == EAGAIN) return;
        iq_reset();   // the program is gone: its input with it
        return;
    }
    iq_reset();
}

// Room for one more read of the tab's packets.
static int iq_room(size_t need) {
    if (iq_off > 0) { memmove(iq, iq + iq_off, iq_len - iq_off); iq_len -= iq_off; iq_off = 0; }
    return IQ_SIZE - iq_len >= need;
}

static void iq_add(int pty, const char *p, size_t n) {
    if (!iq_room(n)) return;   // cannot happen: the tab is read only with room
    memcpy(iq + iq_len, p, n);
    iq_len += n;
    iq_flush(pty);
}

// Parking: the Dock ends an idle Claude Code session to give its memory
// back (about 400 MB) and keeps the tab. The tab says it is parked, and
// the first key resumes it with the command the Dock gave.
static char park_cmd[4096];
static char park_shell[512];
#ifndef __APPLE__
// Linux: `new --shell <path>` names the tab's shell without making it a
// login shell (terminals there run plain interactive shells).
static char shell_opt[512];
#endif

// The command that resumes a parked tab: under the login shell it had, so
// quitting claude afterwards leaves that shell, as before; else as is.
static void park_argv(char **out, char *buf, size_t n) {
#ifndef __APPLE__
    if (park_shell[0] && shell_opt[0]) {
        snprintf(buf, n, "%s; exec %s", park_cmd, park_shell);
        out[0] = park_shell; out[1] = "-c"; out[2] = buf; out[3] = NULL;
        return;
    }
#endif
    if (park_shell[0]) {
        snprintf(buf, n, "%s; exec %s -l", park_cmd, park_shell);
        out[0] = park_shell; out[1] = "-l"; out[2] = "-c"; out[3] = buf; out[4] = NULL;
    } else {
        snprintf(buf, n, "%s", park_cmd);
        out[0] = "/bin/sh"; out[1] = "-c"; out[2] = buf; out[3] = NULL;
    }
}

static void master(const char *name, int listen_fd, int ready_fd, struct winsize ws, int login, char **argv) {
    hold_name = name;
    RING_SIZE = ring_size_for_mac();
    ring = malloc(RING_SIZE);
    if (!ring) exit(1);
    int pty;
    static char hold_env[64];
    snprintf(hold_env, sizeof hold_env, "GHOSTTY_DOCK_HOLD=%s", name);
    if (login) snprintf(park_shell, sizeof park_shell, "%s", argv[0]);
#ifndef __APPLE__
    if (!login && shell_opt[0]) snprintf(park_shell, sizeof park_shell, "%s", shell_opt);
    own_scope(name);
#endif
    pid_t child = spawn(&pty, &ws, login, argv, hold_env);
    if (child < 0) exit(1);
    signal(SIGCHLD, on_chld);
    signal(SIGPIPE, SIG_IGN);
    signal(SIGHUP, SIG_IGN);
    if (ready_fd >= 0) {
        write(ready_fd, "1", 1);
        close(ready_fd);
    }

    time_t created = time(NULL);
    int client = -1;
    pid_t client_app = 0;
    char pending[8192 + 5];
    size_t pend = 0;
    int hung_up = 0;
    time_t hup_at = 0;
    // The tab fell too far behind (Ghostty busy, the Mac stalled). It is
    // kept, never dropped: output goes only to the kept ring until it takes
    // output again, and then the screen is redrawn from the ring.
    int lagging = 0;
    char buf[65536];
    int st = -1;
    // Parking: asked (and when, to make sure), then parked with no program.
    int parking = 0, parked = 0;
    time_t park_at = 0;
    struct winsize cur = ws;

    for (;;) {
        if (child_exited && !parked) {
            if (waitpid(child, &st, WNOHANG) == child) {
                // Drain what it wrote last.
                ssize_t r;
                fcntl(pty, F_SETFL, O_NONBLOCK);
                while ((r = read(pty, buf, sizeof buf)) > 0) {
                    if (parking) keep(buf, (size_t)r);
                    if (client >= 0 && !lagging) oq_add(buf, (size_t)r);
                }
                if (!parking || hung_up) break;
                // Parked: the tab stays, with no program, until a key.
                close(pty);
                pty = -1;
                child = 0;
                parking = 0;
                parked = 1;
                child_exited = 0;
                // Modes claude set are put back, so the key arrives plainly.
                const char *note =
                    "\x1b[0m\x1b[?25h\x1b[?1000l\x1b[?1002l\x1b[?1003l\x1b[?1006l\x1b[?2004l\x1b[<99u\x1b[>4;0m\x1b>"
                    "\r\n\x1b[2m-- Parked to free memory while idle. Press any key to resume it. --\x1b[0m\r\n";
                keep(note, strlen(note));
                if (client >= 0 && !lagging) { oq_add(note, strlen(note)); oq_flush(client); }
                log_stall(name, "parked: its program ended to free memory");
                continue;
            }
            child_exited = 0;
        }
        if (hung_up && time(NULL) - hup_at > 5 && child > 0) kill(-child, SIGKILL);
        // A session that does not end when asked is made to.
        if (parking && time(NULL) - park_at > 10 && child > 0) kill(-child, SIGKILL);
        // Closed or killed while parked: nothing left to wait for.
        if (parked && hung_up) break;
        if (client >= 0 && stuck_since && !stuck_logged && time(NULL) - stuck_since >= 3) {
            stuck_logged = 1;
            log_stall(name, "tab not taking output for 3s+ (%zu KB waiting)", (oq_len - oq_off) / 1024);
        }

        // The tab's input is read only while there is room to queue it.
        short client_in = iq_room(sizeof pending) ? POLLIN : 0;
        struct pollfd pf[3] = {{listen_fd, POLLIN, 0},
                               {pty, (short)(pty >= 0 ? POLLIN | (iq_len > iq_off ? POLLOUT : 0) : 0), 0},
                               {client, (short)(client_in | (lagging || oq_len > oq_off ? POLLOUT : 0)), 0}};
        int np = client >= 0 ? 3 : 2;
        if (poll(pf, (nfds_t)np, 1000) < 0) { if (errno == EINTR) continue; break; }

        if (pty >= 0 && (pf[1].revents & POLLOUT)) iq_flush(pty);
        if (pty >= 0 && (pf[1].revents & (POLLIN | POLLHUP | POLLERR))) {
            ssize_t r = read(pty, buf, sizeof buf);
            if (r > 0) {
                keep(buf, (size_t)r);
                if (client >= 0 && !lagging) {
                    if (oq_add(buf, (size_t)r) < 0) {
                        lagging = 1;
                        log_stall(name, "tab fell %d MB behind: it is redrawn when it reads again", (int)(OQ_MAX >> 20));
                    }
                    else oq_flush(client);
                }
            } else if (r == 0 || (errno != EINTR && errno != EAGAIN)) {
                if (parking && !hung_up) { child_exited = 1; continue; }
                waitpid(child, &st, 0);
                break;
            }
        }

        if (np == 3 && (pf[2].revents & POLLOUT) && !(pf[2].revents & (POLLHUP | POLLERR))) {
            if (lagging) {
                // Taking output again: redraw it from the ring, as on a
                // reattach. CAN ends any sequence the dropped output cut short.
                lagging = 0;
                oq_reset();
                struct winsize w = {0};
                if (pty >= 0) ioctl(pty, TIOCGWINSZ, &w); else w = cur;
                if (oq_add("\x18\x1b[0m\x1b[H\x1b[2J\x1b[3J", 16) < 0 || replay(pty, w) < 0) lagging = 1;
            }
            oq_flush(client);
        }

        if (np == 3 && (pf[2].revents & (POLLIN | POLLHUP | POLLERR))) {
            ssize_t r = read(client, pending + pend, sizeof pending - pend);
            int closed = r <= 0, verdict = 0;
            if (r > 0) pend += (size_t)r;
            while (pend >= 5) {
                uint32_t len = (uint8_t)pending[1] | (uint8_t)pending[2] << 8 | (uint8_t)pending[3] << 16 | (uint32_t)(uint8_t)pending[4] << 24;
                if (len > 8192) { closed = 1; pend = 0; break; }
                if (pend < 5 + len) break;
                char type = pending[0];
                if (type == PKT_INPUT && parked) {
                    // The key that resumes it is not passed on.
                    char *pa[6], line[4700];
                    park_argv(pa, line, sizeof line);
                    iq_reset();
                    pid_t c = spawn(&pty, &cur, 0, pa, hold_env);
                    if (c > 0) {
                        child = c;
                        parked = 0;
                        const char *go = "\r\n\x1b[2m-- Resuming... --\x1b[0m\r\n";
                        keep(go, strlen(go));
                        oq_add(go, strlen(go));
                        log_stall(name, "resumed after parking");
                    } else pty = -1;
                } else if (type == PKT_INPUT) iq_add(pty, pending + 5, len);
                else if (type == PKT_WINSIZE && len >= 4) {
                    struct winsize w = {0};
                    memcpy(&w.ws_row, pending + 5, 2);
                    memcpy(&w.ws_col, pending + 7, 2);
                    cur = w;
                    if (pty >= 0) ioctl(pty, TIOCSWINSZ, &w);
                } else if (type == PKT_DETACH || type == PKT_CLOSE) verdict = type;
                memmove(pending, pending + 5 + len, pend - 5 - len);
                pend -= 5 + len;
            }
            if (closed || verdict) {
                close(client);
                client = -1;
                pend = 0;
                lagging = 0;
                oq_reset();
                if (stuck_logged) log_stall(name, "tab went while not taking output (%lds)", (long)(time(NULL) - stuck_since));
                stuck_since = 0;
                stuck_logged = 0;
                // The tab told us whether it was closed or the app went away;
                // a tab that died without saying is judged here the same way.
                int keep_it = verdict == PKT_DETACH ||
                              (verdict == 0 && (!alive(client_app) || app_quitting(client_app)));
                if (!keep_it && !hung_up) {
                    pid_t fg = pty >= 0 ? tcgetpgrp(pty) : 0;
                    if (fg > 0) kill(-fg, SIGHUP);
                    if (child > 0) kill(-child, SIGHUP);
                    hung_up = 1;
                    hup_at = time(NULL);
                }
            }
        }

        if (pf[0].revents & POLLIN) {
            int fd = accept(listen_fd, NULL, NULL);
            if (fd < 0) continue;
            struct timeval tv = {2, 0};
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof tv);
#ifdef SO_NOSIGPIPE
            int on = 1;
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
#endif
            char hdr[5];
            if (read_all(fd, hdr, 5) < 0) { close(fd); continue; }
            uint32_t len = (uint8_t)hdr[1] | (uint8_t)hdr[2] << 8 | (uint8_t)hdr[3] << 16 | (uint32_t)(uint8_t)hdr[4] << 24;
            char body[4096];
            if (len > sizeof body || read_all(fd, body, len) < 0) { close(fd); continue; }
            if (hdr[0] == PKT_INFO) {
                char cwd[1100], line[2048];
                pid_t fg = pty >= 0 ? tcgetpgrp(pty) : 0;
                if (child > 0 || fg > 0) cwd_of(fg > 0 ? fg : child, cwd, sizeof cwd);
                else cwd[0] = 0;
                char fgname[PROC_PIDPATHINFO_MAXSIZE] = "";
                if (parked) snprintf(fgname, sizeof fgname, "parked");
                else proc_name(fg > 0 ? fg : child, fgname, sizeof fgname);
                int n = snprintf(line, sizeof line, "%s\t%d\t%d\t%s\t%ld\t%d\t%s\n", name, getpid(), client >= 0,
                                 cwd, (long)created, child, fgname);
                write_all(fd, line, (size_t)n);
                close(fd);
            } else if (hdr[0] == PKT_KILL) {
                if (child > 0) kill(-child, SIGHUP);
                hung_up = 1;
                hup_at = time(NULL);
                close(fd);
            } else if (hdr[0] == PKT_PARK && len > 0 && len < sizeof park_cmd && !parked && !parking && !hung_up) {
                // Ends the program, keeping the tab; the body is the command that resumes it.
                memcpy(park_cmd, body, len);
                park_cmd[len] = 0;
                parking = 1;
                park_at = time(NULL);
                pid_t fg = tcgetpgrp(pty);
                if (fg > 0 && fg != child) kill(-fg, SIGHUP);
                kill(-child, SIGHUP);
                write_all(fd, "ok\n", 3);
                close(fd);
            } else if (hdr[0] == PKT_HELLO && len >= sizeof(struct hello) && !hung_up) {
                struct hello h;
                memcpy(&h, body, sizeof h);
                // One tab at a time: a newer one takes over.
                if (client >= 0) close(client);
                client = fd;
                client_app = h.app;
                pend = 0;
                lagging = 0;
                oq_reset();
                if (stuck_logged) log_stall(name, "tab replaced while not taking output (%lds)", (long)(time(NULL) - stuck_since));
                stuck_since = 0;
                stuck_logged = 0;
                struct winsize w = {.ws_row = h.rows, .ws_col = h.cols};
                cur = w;
                struct timeval none = {0, 0};
                setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &none, sizeof none);
                fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK);
                if (replay(pty, w) < 0) lagging = 1;
                oq_flush(fd);
            } else {
                close(fd);
            }
        }
    }
    // The socket goes first: a tab that then finds it gone knows the program
    // ended, and closes, rather than trying to attach again.
    char path[600];
    sock_path(name, path, sizeof path);
    unlink(path);
    if (client >= 0) {
        // The last output, given a moment to reach the tab.
        fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK);
        struct timeval two = {2, 0};
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &two, sizeof two);
        if (oq_len > oq_off) write_all(client, oq + oq_off, oq_len - oq_off);
        close(client);
    }
    log_exit(name, child, created, st, hung_up);
    if (hold_label[0]) {
        // A job that ran once stays listed in launchd until removed.
        char pl[600];
        snprintf(pl, sizeof pl, "%s/%s.plist", hold_dir, name);
        unlink(pl);
        char *args[] = {"launchctl", "remove", hold_label, NULL};
        pid_t pid;
        posix_spawn(&pid, "/bin/launchctl", NULL, NULL, args, environ);
    }
    exit(0);
}

// ---- client ----------------------------------------------------------------

static struct termios saved_tio;
static int tio_saved;
static volatile sig_atomic_t got_winch, got_hup;
static void on_winch(int sig) { (void)sig; got_winch = 1; }
static void on_hup(int sig) { (void)sig; got_hup = 1; }

static void restore_tty(void) {
    if (tio_saved) tcsetattr(STDIN_FILENO, TCSANOW, &saved_tio);
}

static void winsize_of(struct winsize *ws) {
    if (ioctl(STDIN_FILENO, TIOCGWINSZ, ws) < 0 || ws->ws_row == 0) { ws->ws_row = 24; ws->ws_col = 80; }
}

// Records this tab's surface for the holder, so Claude Code's hook writes
// its status under the tab it is in now, and moves the status already
// written under the tab it was in before.
static void record_surface(const char *name) {
    const char *surface = getenv("GHOSTTY_DOCK_SURFACE");
    if (!surface || !*surface) return;
    char path[600], tmp[620], old[128] = "";
    snprintf(path, sizeof path, "%s/%s.surface", hold_dir, name);
    FILE *f = fopen(path, "r");
    if (f) { if (!fgets(old, sizeof old, f)) old[0] = 0; fclose(f); old[strcspn(old, "\n")] = 0; }
    snprintf(tmp, sizeof tmp, "%s.%d", path, getpid());
    f = fopen(tmp, "w");
    if (f) { fprintf(f, "%s\n", surface); fclose(f); rename(tmp, path); }
    if (old[0] && strcmp(old, surface) != 0) {
        char from[700], to[700];
        snprintf(from, sizeof from, "%s/sessions/srf-%s.json", state_dir, old);
        snprintf(to, sizeof to, "%s/sessions/srf-%s.json", state_dir, surface);
        rename(from, to);
    }
}

static int query(const char *name, char type, char *out, size_t n);

// Connects to the holder and says hello; the holder replays its output.
static int attach_to(const char *name, pid_t app) {
    int fd = connect_to(name);
    if (fd < 0) return -1;
#ifdef SO_NOSIGPIPE
    int on = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
#endif
    // Keys that cannot be handed over within this long mean the holder is
    // not responding: the tab then asks what to do, never closes by itself.
    struct timeval tv = {5, 0};
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof tv);
    struct winsize ws;
    winsize_of(&ws);
    struct hello h = {ws.ws_row, ws.ws_col, app};
    if (send_pkt(fd, PKT_HELLO, &h, sizeof h) < 0) { close(fd); return -1; }
    return fd;
}

// After the holder's connection ended: 0 when the program ended (its socket
// is gone) or another tab has it now, 1 when it is still running with no
// tab, so this one attaches again, -1 when it does not answer.
static int still_ours(const char *name) {
    char line[2048] = "";
    if (query(name, PKT_INFO, line, sizeof line) < 0) return 0;
    if (!line[0]) return -1;
    char *t = strchr(line, '\t');
    t = t ? strchr(t + 1, '\t') : NULL;
    return t && t[1] == '0' ? 1 : 0;
}

// Writes to the tab; gives up when the tab is being closed, so a terminal
// that stopped reading never keeps a closed tab's process around.
static int out(const void *buf, size_t len) {
    const char *p = buf;
    while (len > 0) {
        ssize_t w = write(STDOUT_FILENO, p, len);
        if (w > 0) { p += w; len -= (size_t)w; continue; }
        if (w < 0 && errno == EINTR && !got_hup) continue;
        return -1;
    }
    return 0;
}
static int say(const char *s) { return out(s, strlen(s)); }

// Asks in the tab what to do with a session that is not responding, and
// waits for an answer. Returns 1 to carry on, 0 to close the tab. With a
// packet (fd >= 0), it keeps handing it over meanwhile and carries on by
// itself once it is through; W only stops the question.
static int ask_unresponsive(const char *name, const char *why, int fd, const char *pkt, size_t *off, size_t total) {
    char msg[768];
    snprintf(msg, sizeof msg,
        "\x1b[0m\r\n\x1b[1;33m Ghostty Dock: %s \x1b[0m\r\n"
        "  Press W to keep waiting, or K to close this tab and end the session.\r\n"
        "  (Nothing is lost by waiting: the session keeps running.)\r\n", why);
    log_stall(name, "tab asked: %s", why);
    if (say(msg) < 0) return 0;
    int waiting = 0;
    for (;;) {
        struct pollfd pf[2] = {{STDIN_FILENO, POLLIN, 0}, {fd, POLLOUT, 0}};
        int np = fd >= 0 ? 2 : 1;
        if (poll(pf, (nfds_t)np, 1000) < 0 && (errno != EINTR || got_hup)) return 0;
        if (got_hup) return 0;
        // Keys first: what was typed into the stuck session is dropped here,
        // apart from the answer.
        if (pf[0].revents & (POLLIN | POLLHUP | POLLERR)) {
            char keys[256];
            ssize_t r = read(STDIN_FILENO, keys, sizeof keys);
            if (r == 0 || (r < 0 && errno != EINTR)) return 0;
            for (ssize_t i = 0; i < r; i++) {
                char c = keys[i];
                if (c == 'k' || c == 'K') {
                    log_stall(name, "answer: K, close the tab and end the session");
                    if (query(name, PKT_KILL, NULL, 0) < 0) {
                        say(" Could not reach it; it is left running in the background.\r\n");
                        sleep(2);
                    }
                    return 0;
                }
                if ((c == 'w' || c == 'W') && !waiting) {
                    log_stall(name, "answer: W, keep waiting");
                    if (fd < 0) return 1;
                    waiting = 1;
                    say("\x1b[2m Waiting... (K still closes it)\x1b[0m\r\n");
                }
            }
        }
        if (np == 2 && (pf[1].revents & POLLOUT)) {
            ssize_t w = send(fd, pkt + *off, total - *off, MSG_DONTWAIT);
            if (w > 0) *off += (size_t)w;
            else if (w < 0 && errno != EAGAIN && errno != EINTR) return 0;
            if (*off == total) {
                say("\x1b[1;32m Responding again. \x1b[0m\r\n");
                log_stall(name, "responding again");
                return 1;
            }
            if (w <= 0) usleep(100000);
        }
    }
}

// Sends one packet, asking the user instead of giving up when the holder
// does not take it. 0 sent, -1 the tab is to close, -2 the connection is
// gone (the read side then finds it ended and attaches again).
static int send_or_ask(const char *name, int fd, char type, const void *data, uint32_t len) {
    char pkt[5 + 8192];
    if (len > 8192) return -1;
    pkt[0] = type;
    pkt[1] = (char)(len & 0xff); pkt[2] = (char)((len >> 8) & 0xff);
    pkt[3] = (char)((len >> 16) & 0xff); pkt[4] = (char)(len >> 24);
    if (len) memcpy(pkt + 5, data, len);
    size_t off = 0, total = 5 + (size_t)len;
    while (off < total) {
        ssize_t w = write(fd, pkt + off, total - off);
        if (w > 0) { off += (size_t)w; continue; }
        if (w < 0 && errno == EINTR && !got_hup) continue;
        if (w < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            if (!ask_unresponsive(name, "this session is not responding to keys", fd, pkt, &off, total)) return -1;
            continue;
        }
        return got_hup ? -1 : -2;
    }
    return 0;
}

static int client(const char *name) {
    pid_t app = find_app();
    int fd = attach_to(name, app);
    if (fd < 0) return -1;
    record_surface(name);

    if (isatty(STDIN_FILENO) && tcgetattr(STDIN_FILENO, &saved_tio) == 0) {
        tio_saved = 1;
        struct termios raw = saved_tio;
        cfmakeraw(&raw);
        tcsetattr(STDIN_FILENO, TCSANOW, &raw);
        atexit(restore_tty);
    }
    struct sigaction sa = {0};
    sa.sa_handler = on_winch;
    sigaction(SIGWINCH, &sa, NULL);
    sa.sa_handler = on_hup;
    sigaction(SIGHUP, &sa, NULL);
    sigaction(SIGTERM, &sa, NULL);
    signal(SIGPIPE, SIG_IGN);

    char buf[65536];
    int fails = 0;
    for (;;) {
        if (got_hup) break;
        if (got_winch) {
            got_winch = 0;
            struct winsize ws;
            winsize_of(&ws);
            uint16_t sz[2] = {ws.ws_row, ws.ws_col};
            if (send_or_ask(name, fd, PKT_WINSIZE, sz, sizeof sz) == -1) break;
        }
        struct pollfd pf[2] = {{STDIN_FILENO, POLLIN, 0}, {fd, POLLIN, 0}};
        if (poll(pf, 2, -1) < 0) { if (errno == EINTR) continue; break; }
        if (pf[1].revents & (POLLIN | POLLHUP | POLLERR)) {
            ssize_t r = read(fd, buf, sizeof buf);
            if (r < 0 && errno == EINTR) continue;
            if (r > 0) {
                fails = 0;
                if (out(buf, (size_t)r) < 0) break;
                continue;
            }
            // The holder's end closed. The program ended, or another tab
            // took over: close, as any terminal does. Anything else and the
            // tab stays: it attaches again, and asks when it cannot.
            close(fd);
            fd = -1;
            for (;;) {
                int ours = still_ours(name);
                if (ours == 0) return 0;
                if (ours == 1 && fails < 3) {
                    fails++;
                    say("\x1b[0m\x1b[H\x1b[2J\x1b[3J");
                    fd = attach_to(name, app);
                    if (fd >= 0) break;
                }
                if (!ask_unresponsive(name, "lost touch with this session's holder", -1, NULL, NULL, 0)) {
                    if (fd >= 0) close(fd);
                    return 0;
                }
                fails = 0;
            }
            continue;
        }
        if (pf[0].revents & (POLLIN | POLLHUP | POLLERR)) {
            ssize_t r = read(STDIN_FILENO, buf, 8192);
            if (r < 0 && errno == EINTR) continue;
            if (r <= 0) break;
            if (send_or_ask(name, fd, PKT_INPUT, buf, (uint32_t)r) == -1) {
                // Asked and told to close: the session was ended (or left).
                close(fd);
                return 0;
            }
        }
    }
    // The terminal went away: the tab was closed, or the app is going.
    send_pkt(fd, !alive(app) || app_quitting(app) || let_go() ? PKT_DETACH : PKT_CLOSE, NULL, 0);
    close(fd);
    return 0;
}

// ---- commands --------------------------------------------------------------

static void new_name(char *out, size_t n) {
    unsigned char b[6];
    arc4random_buf(b, sizeof b);
    snprintf(out, n, "%02x%02x%02x%02x%02x%02x", b[0], b[1], b[2], b[3], b[4], b[5]);
}

#ifdef __APPLE__
// ---- Its own launchd job --------------------------------------------------
//
// macOS groups processes into coalitions, and force-quitting an app ends
// everything in its coalition. A holder forked from the app stays in the
// app's coalition for life, and so does whatever its session starts. On
// 2026-11-22 21:05 one Chrome, started by a session, was force-quit from
// the Dock, and macOS ended the 14 sessions sharing its coalition with it.
// So the holder's server runs as a launchd job of its own: launchd gives
// every job a fresh coalition, and nothing outside it can take it down.


static void xml(FILE *f, const char *s) {
    for (; *s; s++) {
        if (*s == '&') fputs("&amp;", f);
        else if (*s == '<') fputs("&lt;", f);
        else if (*s == '>') fputs("&gt;", f);
        else fputc(*s, f);
    }
}

// XML 1.0 cannot carry most control characters; a variable that has one
// is left out rather than breaking the whole job.
static int xml_ok(const char *s) {
    for (; *s; s++) {
        unsigned char c = (unsigned char)*s;
        if (c < 0x20 && c != '\t' && c != '\n' && c != '\r') return 0;
        if (c == 0x7f) return 0;
    }
    return 1;
}

static void plist_path(const char *name, char *out, size_t n) { snprintf(out, n, "%s/%s.plist", hold_dir, name); }

static int launchctl(char *const args[]) {
    pid_t pid;
    if (posix_spawn(&pid, "/bin/launchctl", NULL, NULL, args, environ) != 0) return -1;
    int st;
    while (waitpid(pid, &st, 0) < 0) if (errno != EINTR) return -1;
    return WIFEXITED(st) && WEXITSTATUS(st) == 0 ? 0 : -1;
}

static void job_label(const char *name, char *out, size_t n) {
    snprintf(out, n, "consulting.cloudscale.ghosttydock.hold.%s", name);
}

static void job_remove(const char *label, int wait) {
    char *args[] = {"launchctl", "remove", (char *)label, NULL};
    if (wait) { launchctl(args); return; }
    pid_t pid;
    posix_spawn(&pid, "/bin/launchctl", NULL, NULL, args, environ);
}

// Starts `serve` as a launchd job; 0 once launchd has taken it.
static int launch_server(const char *name, struct winsize ws, int login, char **argv) {
    char self[PROC_PIDPATHINFO_MAXSIZE], cwd[PATH_MAX], path[600], label[128], tmp[620];
    if (proc_pidpath(getpid(), self, sizeof self) <= 0) return -1;
    if (!getcwd(cwd, sizeof cwd)) snprintf(cwd, sizeof cwd, "/");
    plist_path(name, path, sizeof path);
    job_label(name, label, sizeof label);
    snprintf(tmp, sizeof tmp, "%s.tmp", path);
    FILE *f = fopen(tmp, "w");
    if (!f) return -1;
    fputs("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
          "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
          "<plist version=\"1.0\"><dict>\n", f);
    fputs("<key>Label</key><string>", f); xml(f, label); fputs("</string>\n", f);
    fputs("<key>ProgramArguments</key><array>", f);
    char num[32];
    const char *fixed[] = {self, "serve", name, login ? "1" : "0", NULL, NULL, "--"};
    snprintf(num, sizeof num, "%u %u %u %u", ws.ws_row, ws.ws_col, ws.ws_xpixel, ws.ws_ypixel);
    fixed[4] = num;
    fixed[5] = "-";
    for (int i = 0; i < 7; i++) {
        if (i == 5) continue;
        fputs("<string>", f); xml(f, fixed[i]); fputs("</string>", f);
    }
    for (char **a = argv; *a; a++) {
        if (!xml_ok(*a)) { fclose(f); unlink(tmp); return -1; }
        fputs("<string>", f); xml(f, *a); fputs("</string>", f);
    }
    fputs("</array>\n<key>WorkingDirectory</key><string>", f); xml(f, cwd); fputs("</string>\n", f);
    fputs("<key>EnvironmentVariables</key><dict>", f);
    for (char **e = environ; *e; e++) {
        char *eq = strchr(*e, '=');
        if (!eq || eq == *e || !xml_ok(*e)) continue;
        if (strncmp(*e, "XPC_SERVICE_NAME=", 17) == 0) continue;
        fputs("<key>", f); fwrite(*e, 1, (size_t)(eq - *e), f); fputs("</key><string>", f);
        xml(f, eq + 1); fputs("</string>", f);
    }
    fputs("<key>GHOSTTY_DOCK_HOLD_LABEL</key><string>", f); xml(f, label); fputs("</string>", f);
    fputs("</dict>\n", f);
    // The tab's limits, not launchd's defaults (256 open files).
    struct rlimit rl;
    if (getrlimit(RLIMIT_NOFILE, &rl) == 0 && rl.rlim_cur != RLIM_INFINITY)
        fprintf(f, "<key>SoftResourceLimits</key><dict><key>NumberOfFiles</key><integer>%llu</integer></dict>\n",
                (unsigned long long)rl.rlim_cur);
    // Interactive: not throttled as a background job would be.
    fputs("<key>ProcessType</key><string>Interactive</string>\n"
          "<key>RunAtLoad</key><true/>\n"
          "<key>AbandonProcessGroup</key><true/>\n"
          "</dict></plist>\n", f);
    if (fclose(f) != 0 || rename(tmp, path) != 0) { unlink(tmp); return -1; }
    char domain[32];
    snprintf(domain, sizeof domain, "gui/%d", (int)getuid());
    char *args[] = {"launchctl", "bootstrap", domain, path, NULL};
    if (launchctl(args) != 0) { unlink(path); return -1; }
    return 0;
}

// The launchd job: makes the socket the tab attaches to, then serves it.
static int cmd_serve(int argc, char **argv) {
    // serve <name> <login> "<rows> <cols> <xpix> <ypix>" -- <command...>
    if (argc < 7 || strcmp(argv[5], "--") != 0) return 2;
    const char *name = argv[2];
    int login = strcmp(argv[3], "1") == 0;
    struct winsize ws = {0};
    unsigned r = 24, c = 80, x = 0, y = 0;
    sscanf(argv[4], "%u %u %u %u", &r, &c, &x, &y);
    ws.ws_row = (unsigned short)r; ws.ws_col = (unsigned short)c;
    ws.ws_xpixel = (unsigned short)x; ws.ws_ypixel = (unsigned short)y;
    const char *l = getenv("GHOSTTY_DOCK_HOLD_LABEL");
    if (l) snprintf(hold_label, sizeof hold_label, "%s", l);
    unsetenv("GHOSTTY_DOCK_HOLD_LABEL");
    unsetenv("XPC_SERVICE_NAME");
    char path[600];
    sock_path(name, path, sizeof path);
    int lfd = socket(AF_UNIX, SOCK_STREAM, 0);
    struct sockaddr_un a = {.sun_family = AF_UNIX};
    snprintf(a.sun_path, sizeof a.sun_path, "%s", path);
    if (lfd < 0 || bind(lfd, (struct sockaddr *)&a, sizeof a) < 0 || listen(lfd, 8) < 0) {
        if (hold_label[0]) job_remove(hold_label, 0);
        return 1;
    }
    chmod(path, 0600);
    fcntl(lfd, F_SETFD, FD_CLOEXEC);
    // Start the program once its tab has come for it (or after 5s), so a
    // program that ends at once is still seen ending, not missed.
    struct pollfd pf = {lfd, POLLIN, 0};
    poll(&pf, 1, 5000);
    master(name, lfd, -1, ws, login, argv + 6);
    return 0;
}

static int can_connect(const char *path) {
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return 0;
    struct sockaddr_un a = {.sun_family = AF_UNIX};
    snprintf(a.sun_path, sizeof a.sun_path, "%s", path);
    int ok = connect(fd, (struct sockaddr *)&a, sizeof a) == 0;
    close(fd);
    return ok;
}
#endif

static int cmd_new(int login, char **argv) {
    char name[32], path[600];
    new_name(name, sizeof name);
    sock_path(name, path, sizeof path);
    struct winsize ws;
    winsize_of(&ws);

#ifdef __APPLE__
    if (!getenv("GHOSTTY_DOCK_HOLD_NO_LAUNCHD") && launch_server(name, ws, login, argv) == 0) {
        for (int i = 0; i < 100; i++) {
            if (can_connect(path)) return client(name) == 0 ? 0 : 1;
            usleep(30000);
        }
        // launchd took it but it never came up: take it back and fork.
        char label[128], pl[600];
        job_label(name, label, sizeof label);
        job_remove(label, 1);
        plist_path(name, pl, sizeof pl);
        unlink(pl);
        unlink(path);
    }
#endif

    int lfd = socket(AF_UNIX, SOCK_STREAM, 0);
    struct sockaddr_un a = {.sun_family = AF_UNIX};
    snprintf(a.sun_path, sizeof a.sun_path, "%s", path);
    int ready[2];
    if (lfd < 0 || bind(lfd, (struct sockaddr *)&a, sizeof a) < 0 || listen(lfd, 8) < 0 || pipe(ready) < 0) goto direct;
    chmod(path, 0600);

    pid_t pid = fork();
    if (pid < 0) goto direct;
    if (pid == 0) {
        // Its own session, so closing the tab's terminal does not reach it,
        // and reparented to launchd once the middle process exits.
        setsid();
        if (fork() != 0) _exit(0);
        close(ready[0]);
        int null = open("/dev/null", O_RDWR);
        dup2(null, 0); dup2(null, 1); dup2(null, 2);
        if (null > 2) close(null);
        fcntl(lfd, F_SETFD, FD_CLOEXEC);
        fcntl(ready[1], F_SETFD, FD_CLOEXEC);
        master(name, lfd, ready[1], ws, login, argv);
    }
    close(lfd);
    close(ready[1]);
    waitpid(pid, NULL, 0);
    char ok = 0;
    struct pollfd pf = {ready[0], POLLIN, 0};
    if (poll(&pf, 1, 3000) > 0 && read(ready[0], &ok, 1) == 1 && ok == '1') {
        close(ready[0]);
        if (client(name) == 0) return 0;
    }
    close(ready[0]);
    unlink(path);

direct:
    // Never leave the tab without its program: run it here instead.
#ifndef SO_NOSIGPIPE
    signal(SIGPIPE, SIG_DFL);
#endif
    if (login) {
        const char *base = strrchr(argv[0], '/');
        base = base ? base + 1 : argv[0];
        char *file = argv[0], *a0 = malloc(strlen(base) + 2);
        sprintf(a0, "-%s", base);
        argv[0] = a0;
        execvp(file, argv);
    } else {
        execvp(argv[0], argv);
    }
    die(argv[0]);
    return 1;
}

static int query(const char *name, char type, char *out, size_t n) {
    int fd = connect_to(name);
    if (fd < 0) return -1;
    struct timeval tv = {2, 0};
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
    if (send_pkt(fd, type, NULL, 0) < 0) { close(fd); return -1; }
    size_t got = 0;
    ssize_t r;
    while (out && got < n - 1 && (r = read(fd, out + got, n - 1 - got)) > 0) got += (size_t)r;
    if (out) out[got] = 0;
    close(fd);
    return 0;
}



// Parks holder <name>: its program ends and the tab stays, and the next
// key in it runs <command> (claude --resume <id> ...).
static int cmd_park(const char *name, const char *command) {
    size_t len = strlen(command);
    if (len == 0 || len >= 4000) return 2;
    int fd = connect_to(name);
    if (fd < 0) return 1;
    struct timeval tv = {3, 0};
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
    char ok[8] = "";
    int bad = send_pkt(fd, PKT_PARK, command, (uint32_t)len) < 0 || read(fd, ok, sizeof ok - 1) < 2;
    close(fd);
    return bad;
}

// One line per holder: name, holder pid, attached (1/0), folder, started
// (epoch), program pid, foreground program.
static int cmd_list(int detached_only, int kill_them) {
    DIR *d = opendir(hold_dir);
    if (!d) return 0;
    struct dirent *e;
    while ((e = readdir(d))) {
        size_t l = strlen(e->d_name);
        if (l < 6 || strcmp(e->d_name + l - 5, ".sock") != 0) continue;
        char name[64];
        snprintf(name, sizeof name, "%.*s", (int)(l - 5), e->d_name);
        char line[2048];
        if (query(name, PKT_INFO, line, sizeof line) < 0) {
            // Its holder is gone.
            char path[600];
            sock_path(name, path, sizeof path);
            if (errno == ECONNREFUSED || errno == ENOENT) {
                unlink(path);
                char surf[620];
                snprintf(surf, sizeof surf, "%s/%s.surface", hold_dir, name);
                unlink(surf);
            }
            continue;
        }
        char *tab = strchr(line, '\t');
        int attached = tab && strchr(tab + 1, '\t') && strchr(tab + 1, '\t')[1] == '1';
        if (detached_only && attached) continue;
        if (kill_them) query(name, PKT_KILL, NULL, 0);
        else fputs(line, stdout);
    }
    closedir(d);
    return 0;
}

#ifdef __APPLE__
// macOS asks the app that started a process before letting it into the
// Desktop, Documents and the like. A tab's holder outlives the app that
// started it, so it answers for itself instead: it is signed as the app,
// and its shell gets the app's permissions before and after a restart.
extern int responsibility_get_pid_responsible_for_pid(pid_t);
extern int responsibility_spawnattrs_setdisclaim(posix_spawnattr_t *, bool);

static void disclaim(char **argv) {
    if (responsibility_get_pid_responsible_for_pid(getpid()) == getpid()) return;
    char self[PROC_PIDPATHINFO_MAXSIZE];
    if (proc_pidpath(getpid(), self, sizeof self) <= 0) return;
    posix_spawnattr_t attr;
    if (posix_spawnattr_init(&attr) != 0) return;
    posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETEXEC);
    responsibility_spawnattrs_setdisclaim(&attr, true);
    posix_spawn(NULL, self, NULL, &attr, argv, environ);
    // Only returns if it could not: run on as the app's.
    posix_spawnattr_destroy(&attr);
}
#endif

static void usage(void) {
#ifdef __APPLE__
    fputs("usage: ghostty-dock-hold new [--login] -- <command> [args...]\n"
#else
    fputs("usage: ghostty-dock-hold new [--login | --shell <path>] -- <command> [args...]\n"
#endif
          "       ghostty-dock-hold attach <name>\n"
          "       ghostty-dock-hold list [--detached]\n"
          "       ghostty-dock-hold kill <name>\n"
          "       ghostty-dock-hold park <name> <command>   end it, keep the tab; a key resumes it with <command>\n"
          "       ghostty-dock-hold kill-detached\n",
          stderr);
    exit(2);
}

int main(int argc, char **argv) {
    if (argc < 2) usage();
#ifndef SO_NOSIGPIPE
    // A holder that goes mid-write must not kill the tab's client.
    signal(SIGPIPE, SIG_IGN);
#endif
    set_dirs();
    const char *cmd = argv[1];
    if (strcmp(cmd, "new") == 0) {
        int login = 0, i = 2;
        for (; i < argc && strcmp(argv[i], "--") != 0; i++)
            if (strcmp(argv[i], "--login") == 0) login = 1;
#ifndef __APPLE__
            else if (strcmp(argv[i], "--shell") == 0 && i + 1 < argc) snprintf(shell_opt, sizeof shell_opt, "%s", argv[++i]);
#endif
        if (i + 1 >= argc) usage();
#ifdef __APPLE__
        disclaim(argv);
#endif
        unsetenv("GHOSTTY_DOCK_HOLD");
        return cmd_new(login, argv + i + 1);
    }
#ifdef __APPLE__
    if (strcmp(cmd, "serve") == 0) return cmd_serve(argc, argv);
#endif
    if (strcmp(cmd, "attach") == 0 && argc == 3) {
        if (client(argv[2]) == 0) return 0;
        fprintf(stderr, "ghostty-dock-hold: %s has ended\n", argv[2]);
        return 1;
    }
    if (strcmp(cmd, "list") == 0) return cmd_list(argc > 2 && strcmp(argv[2], "--detached") == 0, 0);
    if (strcmp(cmd, "kill") == 0 && argc == 3) return query(argv[2], PKT_KILL, NULL, 0) < 0;
    if (strcmp(cmd, "park") == 0 && argc == 4) return cmd_park(argv[2], argv[3]);
    if (strcmp(cmd, "kill-detached") == 0) return cmd_list(1, 1);
    usage();
    return 2;
}
