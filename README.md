# Ghostty Dock

Ghostty with a Chrome-style vertical tab sidebar: one window, one Dock icon,
every Claude Code session as a tab, coloured by status (needs you, running,
finished, idle, shell) and listed by name so rows stay put. Give a session one of
28 colours and its row and terminal both take it. Ctrl-Opt-J jumps to the
next session waiting for you.

⭐ **Find it useful? [Star it on GitHub](https://github.com/andrewbakercloudscale/ghossty-dock)** so others can find it too.

**Help:** [cloudscale.consulting/ghostty-dock](https://cloudscale.consulting/ghostty-dock/)
(also Help → Ghostty Dock Help, ⌘?).

<p><a href="https://cloudscale.consulting/video/ghostty-dock-90s.mp4"><img alt="Watch Ghostty Dock in 90 seconds" src="docs/video/poster.jpg" width="640"></a><br>
<a href="https://cloudscale.consulting/video/ghostty-dock-90s.mp4">▶ Watch Ghostty Dock in 90 seconds</a></p>

<p><a href="https://github.com/andrewbakercloudscale/ghossty-dock/releases/latest/download/Ghostty-Dock.zip"><img alt="Download Ghostty Dock for Mac" src="https://img.shields.io/badge/Download-Ghostty%20Dock%20for%20Mac-2ea44f?style=for-the-badge&logo=apple&logoColor=white"></a>
<a href="https://github.com/andrewbakercloudscale/ghossty-dock/releases/latest/download/Ghostty-Dock.dmg"><img alt="Download Ghostty Dock DMG" src="https://img.shields.io/badge/Download-DMG-2ea44f?style=for-the-badge&logo=apple&logoColor=white"></a>
<a href="https://github.com/andrewbakercloudscale/ghossty-dock/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/andrewbakercloudscale/ghossty-dock?style=for-the-badge&label=latest"></a></p>

Signed with Developer ID and notarized by Apple. Unzip it and run
`bash "Ghostty Dock/install.sh"`, or use the one line install below. Prefer a
disk image? Download
[Ghostty-Dock.dmg](https://github.com/andrewbakercloudscale/ghossty-dock/releases/latest/download/Ghostty-Dock.dmg),
open it, drag Ghostty Dock onto Applications, then open it and click
**Install**. Once
installed, it updates itself: About → **Update now**.

## Install

### The easy way (nothing to build)

You need a Mac with Apple silicon (M1 or newer) and macOS 13 or later.

1. Open **Terminal** (press Cmd-Space, type `Terminal`, press Return).
2. Paste this line and press Return:

       curl -fsSL https://raw.githubusercontent.com/andrewbakercloudscale/ghossty-dock/main/get.sh | bash

3. Ghostty Dock opens by itself. It is in `~/Applications` from then on.

Or with Homebrew (installs to `/Applications`; the app sets itself up the first time it opens):

       brew trust --cask andrewbakercloudscale/tap/ghostty-dock && brew install --cask andrewbakercloudscale/tap/ghostty-dock

- It downloads the latest [release](https://github.com/andrewbakercloudscale/ghossty-dock/releases/latest),
  installs it and opens the app. Nothing is built, and macOS does not ask
  before opening it.
- macOS 15 and later include everything it needs. On macOS 13 or 14, run
  `brew install jq` first.
- No Claude Code yet? The sidebar shows **Install and Log In…**, which
  installs it and opens your browser to sign in; then **Open Your First
  Session…** picks a project folder. Or by hand:
  `curl -fsSL https://claude.ai/install.sh | bash && claude auth login`.
  You need a Claude Pro or Max plan, or an Anthropic API key: a free account
  can sign in but can't run sessions.
- **Built for Claude Code.** OpenAI's Codex CLI works too, mostly: a Codex
  tab says "Codex" with live Running, Waiting and Done and Allow/Deny in the
  sidebar (type `/hooks` in Codex once to trust Ghostty Dock's hooks), gets
  the browser beside it and the wrong-tab check, comes back after a restart
  (`codex resume`), and warns if Codex isn't logged in. No usage, Remote
  Control or notifications for Codex yet. See [docs/codex.md](docs/codex.md).
- To update: **About → Update**, or paste the line again.
- Not allowed to take software from GitHub? Your organisation can serve it
  from its own S3 bucket, build it on each Mac and sign it with its own
  Developer ID: see [For organisations](#for-organisations-your-own-mirror-building-on-the-mac-your-own-signature).
- To remove: `bash ~/.local/share/ghostty-dock/install.sh --uninstall && rm -rf ~/.local/share/ghostty-dock`
- **Help → Share Ghostty Dock with a Friend…** opens a small Share window:
  the message (the DMG link and the one-line install), **Share…** (Messages,
  WhatsApp, Mail or AirDrop), and buttons
  to copy the message or just the install line. About has a Share button too.

### From source

Needs Xcode (for `swift` and `xcodebuild`); the build fetches Ghostty and zig itself.

    git clone https://github.com/andrewbakercloudscale/ghossty-dock.git && cd ghossty-dock
    ./install.sh                     # hooks, opener, Finder Quick Actions, app
    scripts/build-terminal.sh        # rebuild the app only
    ghostty-dock-move --detach       # move sessions from separate Ghostty apps into tabs

Ghostty 1.4.0 needs Zig 0.17. If Zig can't link against your macOS SDK
(every libSystem symbol comes back undefined), the build retries against
the newest older SDK it finds. If there is none, install Command Line Tools
for an earlier Xcode from developer.apple.com, or name one:
`GHOSTTY_DOCK_SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk ./install.sh`.
The prebuilt release (`get.sh`) needs none of this.

### Making a release (maintainers)

    scripts/release.sh               # build/release/Ghostty-Dock-<version>.zip
    scripts/release.sh --publish     # and a GitHub release with it

The zip holds the app, the scripts and `install.sh`, which installs the
ready-built app instead of building one. Beside it the release carries
`Ghostty-Dock-src.tar.gz` (the same commit's source, for Macs that build;
`source.env` in it says which version it is) and `latest.json` (the version,
commit and changes, which mirrors serve), each with a `.sha256`. With `DEVELOPER_ID` (a "Developer ID
Application" certificate) and `NOTARY_PROFILE` (`xcrun notarytool
store-credentials`) set, it is signed and notarized and opens anywhere
(releases from 1.0.419 on are);
without them it is signed for this Mac only, and other Macs must allow it in
System Settings → Privacy & Security first (`get.sh` downloads with curl,
which macOS does not quarantine, so it opens either way). Installed from a
release, Update checks GitHub's latest release and installs it with `get.sh`.

Without a Developer ID, `install.sh` re-signs the app with the Mac's own
"Ghostty Dock Local" certificate (`scripts/sign-local.sh`, which creates and
trusts it once, asking for the login password). macOS's privacy service
rejects a signature from a certificate the Mac does not trust and keeps
switching Full Disk Access back off, so every session asks for every folder.
A Developer ID build keeps its own signature.

### For organisations: your own mirror, building on the Mac, your own signature

Where your Macs get Ghostty Dock from is up to you. Three settings decide it:

| | Default | Or |
|---|---|---|
| **Source** (`url`) | GitHub's latest release | your S3 bucket (`s3://bucket/prefix`, read with the `aws` CLI, so it can stay private) or any HTTPS folder (`https://bucket.s3.eu-west-1.amazonaws.com/prefix`) |
| **Mode** (`mode`) | `download`: the ready-built app | `build`: the release's source, compiled on each Mac (needs Xcode) |
| **Signature** (`signers`, `sign_identity`) | the maintainer's certificate, re-signed with the Mac's own "Ghostty Dock Local" | any identity you choose, such as your Developer ID |

**1. Fill the mirror** on one trusted Mac, after reviewing the release:

    scripts/mirror.sh --to s3://acme-tools/ghostty-dock \
        --sign "Developer ID Application: Acme Ltd (AB12CD34EF)" --notary-profile acme

It downloads the latest release from GitHub (or `--version 1.0.317`), checks
its checksums and that the maintainer signed it, re-signs it with your
identity (and notarizes it with `--notary-profile`), and uploads:
`Ghostty-Dock.zip`, `Ghostty-Dock-src.tar.gz`, `get.sh`, their `.sha256`s, a
copy of each under its version, and `latest.json` last, so a Mac never sees
a version whose files are not there yet. `--out DIR` writes the files to a
folder instead, for your own upload or web server. `--sign` and
`--notary-profile` are optional: without them the mirror serves the
maintainer's signature unchanged. Run it again for each release you approve;
Macs see nothing new until you do.

It also writes an `update.conf` for your Macs, for example:

    url = s3://acme-tools/ghostty-dock
    mode = download
    signers = 3f2a…c9           # SHA-1 of the certificate the mirror signed with
    sign_identity = Developer ID Application: Acme Ltd (AB12CD34EF)

**2. Point the Macs at it.** Either deploy that file with MDM as
`/Library/Application Support/Ghostty Dock/update.conf`, which users cannot
override, or install each Mac from the mirror, which saves the same settings
in `~/.config/ghostty-dock/update.conf`:

    aws s3 cp s3://acme-tools/ghostty-dock/get.sh - | bash -s -- \
        --url s3://acme-tools/ghostty-dock --signer 3f2a…c9

From then on **About → Update** checks the mirror's `latest.json`, not
GitHub, and says where it looks ("Version 1.0.317 is available from
s3://acme-tools/ghostty-dock").

The settings, strongest first: the managed file, then environment variables
(`GHOSTTY_DOCK_UPDATE_URL`, `_UPDATE_MODE`, `_SIGNERS`, `_SIGN_ID`,
`_AWS_PROFILE`), then the user's file. `get.sh` options set the user's file:

| `get.sh` option | `update.conf` key | What it does |
|---|---|---|
| `--url URL` / `--github` | `url` | Where releases come from (`https://` or `s3://` only) |
| `--download` / `--build` | `mode` | Install the ready-built app, or compile on this Mac |
| `--signer SHA1` (repeatable) | `signers` | The only certificates a downloaded app may be signed by; replaces the maintainer's |
| `--sign-identity NAME` | `sign_identity` | The keychain identity this Mac signs with |
| `--aws-profile NAME` | `aws_profile` | The AWS profile `s3://` is read with |
| | `ghostty_git`, `zig_url`, `cef_url` | Build mode only: your mirrors of Ghostty's source (a git URL), the Zig compiler (a folder holding `zig-aarch64-macos-0.15.2.tar.xz`) and Chromium (a folder holding the CEF build `browser/build.sh` names) |

**What gets checked.** Every download must match the SHA-256 published beside
it. A ready-built app must have an intact signature from a certificate in
`signers` (the maintainer's if you name none), or nothing is installed; a
mirror that re-signs therefore needs its certificate in `signers`, and
`get.sh` names the certificate it found when it refuses one. A build is
checked by its checksum only, since this Mac signs it. Chromium is checked
against the SHA-1 `browser/build.sh` pins, wherever it comes from.

**Building on the Mac** (`mode = build`) unpacks the source into
`~/.local/share/ghostty-dock`, builds it with `scripts/build-terminal.sh` and
signs it with `sign_identity` (else the Mac's own "Ghostty Dock Local"). The
first build fetches Ghostty, Zig and Chromium (about 3 GB with build files,
several minutes); later updates reuse them. Unless you set `ghostty_git`,
`zig_url` and `cef_url`, those come from github.com/ghostty-org, ziglang.org
and Spotify's CEF CDN, and Zig fetches Ghostty's own dependencies from their
upstream hosts while building. If no Mac may reach those, use `download`
mode: it touches nothing but your mirror.

**Your own signature.** `sign_identity` can be any codesigning identity in
the Mac's keychain (`security find-identity -v -p codesigning`). A Developer
ID with a notarized mirror opens without any Gatekeeper prompt. macOS keeps
Full Disk Access and folder permissions per signature, so the first time the
identity changes Ghostty Dock asks for them again: grant Full Disk Access to
the new build before restarting into it. Maintainers releasing to GitHub use
`DEVELOPER_ID` and `NOTARY_PROFILE` with `scripts/release.sh` instead.


![Ghostty Dock window](docs/window.png)

<img src="docs/statuses.png" width="268" alt="Session sidebar"> <img src="docs/icon.png" width="128" alt="Ghostty Dock icon">

It is Ghostty 1.4.0 plus `patches/ghostty-dock.patch`, built as
`~/Applications/Ghostty Dock.app` (or `/Applications`, when dragged there from
the disk image). A Claude Code hook (`bin/ghostty-dock-hook`)
reports each session's status.

### Linux (Ubuntu 25.04 or newer, GTK)

Ghostty Dock also runs on Linux as a GTK 4 / libadwaita app: the same
sidebar, statuses, Allow/Deny, Usage pane, viewer, browser, Overview,
Agents, restore and held tabs, ported from the Mac code by
[@RossDG96](https://github.com/RossDG96). It is Ghostty 1.4.0 plus
`patches/ghostty-dock.patch` plus `patches/ghostty-dock-gtk.patch` (the GTK
port, under `src/apprt/gtk`). Built and tested on Ubuntu 25.10 (arm64;
x86_64 uses the same scripts). Ghostty 1.4 needs libadwaita 1.7, so Ubuntu
24.04 LTS (libadwaita 1.5) cannot build it. There is no ready-built Linux
release: it is built from source on the machine that runs it.

<img src="docs/linux/sidebar.png" width="800" alt="Ghostty Dock on Linux: three sessions waiting, with Allow and Deny on each row, and the Usage pane">

#### Packages

GTK 4.14 and libadwaita 1.7 or newer (Ubuntu 25.04 and later, Fedora 42
and later), WebKitGTK 6.0 for the viewer and browser, and the tools the
build uses:

    sudo apt install jq python3 git curl tar xz-utils pkg-config gettext libxml2-utils build-essential \
      python3-gi python3-venv gir1.2-gtk-4.0 gir1.2-adw-1 libgtk-4-dev libadwaita-1-dev libwebkitgtk-6.0-dev \
      libgtk4-layer-shell-dev libfontconfig-dev libglib2.0-bin xdg-utils

Optional: `systemd-coredump` (crash reports, see [When it crashes](#when-it-crashes)).
No Claude Code yet? `curl -fsSL https://claude.ai/install.sh | bash`

#### Build and install

From a clone that has the Linux port:

    scripts/linux/build.sh           # fetch Zig, blueprint-compiler and Ghostty, apply both patches, build
    ./install.sh                     # install the app, scripts, hooks, launcher and Ctrl+Alt+J

`scripts/linux/build.sh` fetches Zig 0.17.0 into `vendor/zig`,
blueprint-compiler 0.20 into a venv in `vendor/blueprint` (what Ghostty
1.4's UI files need; most distributions have an older one) and Ghostty
v1.4.0 into `vendor/ghostty`,
applies the Mac patch and then the GTK patch, and builds ReleaseFast into
`vendor/ghostty/zig-out` (`scripts/linux/dock-build.sh`; about 6 GB free
disk, a few minutes on a fast machine; `DOCK_OPTIMIZE=Debug` for a quicker
build). On Linux `./install.sh` runs `scripts/linux/install.sh`, which
builds first if needed (`--no-build` installs the build as it is,
`--skip-app` installs scripts and hooks only). It puts:

| Where | What |
|---|---|
| `~/.local/share/ghostty-dock` | the app: `bin/ghostty` (Ghostty with the sidebar), `bin/ghostty-dock-hold`, `share/`, `version.env` |
| `~/.local/bin` | `ghostty-dock`, `ghostty-dock-open`, `ghostty-dock-hook` and the other scripts |
| `~/.claude/settings.json` | the Claude Code hooks, as on the Mac |
| `~/.local/share/applications/consulting.cloudscale.ghosttydock.desktop` | the launcher (**Ghostty Dock** in the app grid; New Window and Go to the Next Waiting Session in its menu) and its icons in `~/.local/share/icons/hicolor` |
| `~/.local/share/dbus-1/services`, `~/.local/share/systemd/user` | so the launcher and notification clicks can start it |
| GNOME custom keybinding | **Ctrl+Alt+J**: `ghostty-dock focus --next` (skipped quietly on other desktops; kept in step with the "Ctrl+Alt+J jumps to the next session" setting) |

Settings are in `~/.config/ghostty-dock/settings.json`, state (session
files, `layout.json`, logs) in `~/.local/state/ghostty-dock` (folders 0700,
files 0600). To remove it all: `./install.sh --uninstall` (`--purge` also
removes the pasted-image cache without asking).

The app id is `consulting.cloudscale.ghosttydock`, not stock Ghostty's
`com.mitchellh.ghostty`, so it runs beside a stock Ghostty and never joins
its windows over D-Bus. The binary is still called `ghostty`; the scripts
tell the two apart by `/proc/<pid>/exe` lying under a `ghostty-dock` folder.

#### How Linux differs

- **Notifications** are GNOME notifications (`GNotification`), one per
  session: waiting ones carry Allow/Deny (or the question's choices), a
  click goes to the tab, and they are withdrawn once the session stops
  waiting. Settings → Automation → Permissions only says whether GNOME lets
  them show.
- **The badge** is on the Ubuntu Dock icon (the `com.canonical.Unity.LauncherEntry`
  signal): the number of sessions that need you.
- **Raising the window** waits for 10 s without input (Mutter's idle
  monitor, else XScreenSaver on X11), shows a heads-up notification for 3 s
  (Show now / Not now), then fades the window in.
- **The viewer and browser** beside each tab are WebKitGTK 6.0 views
  (Markdown, code, images, PDFs, folders; Ctrl+Shift+E shows the viewer,
  Ctrl+Shift+B the browser). See [docs/linux-viewer.md](docs/linux-viewer.md).
- **Keeping the machine awake**: sessions run under `systemd-inhibit
  --what=idle:sleep` in place of `caffeinate -i` (and without it where
  logind refuses, as in a container).
- **The Claude login** is read from `~/.claude/.credentials.json` (where
  Claude Code keeps it on Linux) instead of the Keychain: for Remote
  Control names and for spotting sessions still on an old login.
- **Crash reports** come from `coredumpctl` (systemd-coredump), not
  `~/Library/Logs/DiagnosticReports`; logs go to the journal
  (`journalctl --user -t ghostty-dock`). See [Logs](#logs) and
  [When it crashes](#when-it-crashes).
- **Held tabs** (`ghostty-dock-hold`) each ask systemd for a scope of their
  own so they outlive the app, in place of the Mac's launchd job.
- **The Usage pane** follows the app's theme, as on the Mac. The sun / moon
  button in its header switches the whole app light, then dark (it sets
  Settings → Theme → Appearance); there is no Dazzle, so no sparkles.
  `dock.usage.look`, the pane's own look in earlier Linux builds, is no
  longer read.
- **Reopen Closed** is **Ctrl+Shift+Alt+T** (Ghostty binds Ctrl+Shift+T to
  New Tab on Linux) and reopens the last closed tab at once: GTK Ghostty
  has no undo of a close.
- **Settings → Logs**: the logs are the state folder's `*.log` files and
  the journal (`journalctl --user -t ghostty-dock`); each opens in the file
  viewer. **Save Logs…** zips them (no `zip` program needed). **Report on
  GitHub…** only shows once Settings → Automation names an issue page
  (`dock.crash.reportURL`): there is none by default. The zip's `app.log`
  is the journal without the machine's host name (the Mac's log has none),
  and with names and paths taken out the home folder and user name are
  replaced wherever they appear, as on the Mac. The managed update
  source is `/etc/ghostty-dock/update.conf` (read by `scripts/update-config.sh`
  too), not `/Library/Application Support/Ghostty Dock/update.conf`.
- **Shortcuts** you change are kept in `settings.json` (`dock.shortcuts`).
  A dock shortcut needs Ctrl, Alt or Super, and may not take a key the
  terminal needs (Ctrl+letter) or Ghostty's copy, paste, new tab, close
  tab and new window. Alt+1–8 are fixed; Alt+9 (go to the last session)
  can be changed, as ⌘9 can on the Mac. **Appearance** has **Follow the
  system** (GNOME's dark style, else the desktop's portal setting) in
  place of Follow macOS, and no Dazzle.
- **Save to Downloads** in the image viewer names the copy for its image
  number (`Image #84.png`), as the strip and the grid do; the Mac's viewer
  takes the number from the cached file's name, so it often saves the
  cache name instead.

<img src="docs/linux/viewer-browser.png" width="800" alt="The Markdown viewer and the WebKit browser beside a tab, and the Usage pane">

#### Left out on Linux, and why

- **Full Disk Access and Grant All**: Linux has no per-app folder
  permissions, so there is nothing to grant but notifications, and no
  launch gate.
- **Code signing and notarization** (`sign-local.sh`, `sign-id.sh`,
  `DEVELOPER_ID`, `NOTARY_PROFILE`): Linux has no Gatekeeper and no
  privacy service that checks a signature; the app is built on the machine
  that runs it.
- **Finder Quick Actions**: there is no Finder. Open Folder uses the
  default file manager, and Show in Files its `FileManager1` interface.
- **The LaunchAgent** (start at login and keep held tabs alive): held tabs
  use systemd scopes instead, and the launcher is a `.desktop` file.
- **"One Dock icon" (`macos-hidden`)**: a macOS Dock setting with no Linux
  counterpart.
- The Mac's titlebar double-click, menu-bar icon and bypass panels, and the
  first-launch "swap from the Cost Sidebar" prompt, are macOS only.

<img src="docs/linux/overview.png" width="400" alt="Overview: a tile per session, with Allow and Deny on the waiting one"> <img src="docs/linux/settings.png" width="400" alt="Settings, Sidebar page">

#### Known limitations

- An intermittent crash was seen once in four runs, right after closing the
  Overview and opening the Daily Recap. It has not happened again since and
  has no known cause yet.
- Small visual faults: the Agents Activity "Needs you" card sits about 7 px
  lower than the other three; two Settings tab labels are cut off
  ("Viewer & …", "Automati…"); the Usage and Viewer settings pages are not
  in boxed lists like the others.
- Tested headless on Xvfb (X11, no window manager), not on a real GNOME
  Wayland desktop. On Wayland the window only fades in (it cannot slide),
  and `present()` without an activation token may only show a "ready"
  prompt instead of raising it; a notification click does raise it.
- No idle wait before a raise without Mutter unless `libXss.so.1` is
  installed, and mouse movement also counts as input.
- The global Ctrl+Alt+J is a GNOME custom keybinding: other desktops get no
  global hotkey.
- Each window's sidebar lists only that window's tabs, so groups, child
  terminals and banners are per window. Child-terminal links do not
  survive a restart (names, pins, colours, order and groups do).
- A restart (header ↻) restarts every tab, held ones too. Without a systemd
  user manager a holder stays in the app's cgroup and simply outlives it.
- A terminal that failed to start is not retried when the computer wakes;
  Try Again is manual.
- The Claude browser tools (`ghostty-dock-browser-mcp`) drive their own
  Chromium window, not the WebKit browser beside the tab: WebKitGTK has no
  Chrome DevTools protocol.
- `ghostty-dock list` leaves out the pull request number. `view` and `url`
  exit 0 even when the app answers an error, as on the Mac.
  `ghostty-dock-open --split`, `--direction` and `--print-terminal` are
  macOS only.
- Crash reports need `systemd-coredump`; Ubuntu's default (apport,
  `/var/crash`) is not read. Stalls record each thread's kernel wait
  channel, not a stack sample.
- `get.sh` and `update.sh --install` on Linux have not been run end to end
  (only option handling and `--check`).

## Sidebar

| Icon | Colour | Means |
|---|---|---|
| ? (pulsing) | peach | needs you: a question or permission prompt |
| ✓ | blue | finished, not looked at yet |
| moon | mauve | idle |
| spinning arrows | green | running |
| terminal | teal | plain shell, no Claude Code |

- Under "Sessions", a counter per state (needs you, running, finished, idle,
  shell, and undocked when there are any) shows how many tabs are in it.
- Click a row to switch to it; ✕ closes it; the terminal button in the header (⌘T) opens a new tab.
- **New Claude session** (the green **+** in the header): the folders Claude
  was used in lately, newest first (from `~/.claude.json`), with a filter box
  (type, then Return starts the first). **Choose Folder…** starts one anywhere;
  **Clone Repo…** takes a git URL (https, ssh or `git@`; the clipboard's, if it
  is one), clones it into a new folder of its own named after the repo
  (`repo-2` if that is taken) and starts Claude there, the clone showing in
  the new tab. Sessions start with the same flags as any other (permissions,
  Remote Control, caffeinate).
- **New rows glow** green with a "New" tag for 8 seconds where they appear
  (not the ones coming back at launch). Nothing moves.
- **Remote Control on a row**: a small antenna beside the name when it is
  on; orange and slashed when it dropped, and pointing at it says why and
  whether it will be typed back in by itself.
- Each row shows its status, how long it has been in it, and **context size**
  (e.g. `168k ctx`: the tokens its last reply read, so you can see which
  sessions are near compaction).
- **Compact** (⤡, above Restart; or right-click → Compact (Pauseless)) types
  `/compact-async` into the session, so [Claude Burst](https://github.com/andrewbakercloudscale/claude-burst)'s
  Pauseless Compaction summarises it in the background and swaps the summary
  in with your next prompt. Never greyed out: clicked while the session is
  running or asking, it waits (a spinner) and is typed in as soon as the session
  is back at its prompt, so it never answers a question or queues behind a turn.
  Needs Claude Burst: without it the button offers to set it up (see below).
- **Restart** (↻, beside Undock; or right-click → Restart Session) stops claude
  and resumes the same session in a fresh tab at once. Same as
  `ghostty-dock-move --restart <session id>`.
- Drag the sidebar's right edge to make it wider or narrower, from 240 to 520 points
  (double-click the edge to reset to 320). When it is narrow, "16 Sessions" shortens to "16" so
  the header buttons keep their size.
- **Busy rows step in**: a running session, or one waiting on a script, is
  indented 20 points (28 when selected), so the busy ones stand out down the list.
  The selected row steps in 14 points when idle, so its raised card sits
  inside the list instead of against the edge.
- **"Shell still running" badge**: while a session is waiting on a shell
  command, script or background agent, a pulsing orange capsule at the top right
  of its terminal says so ("2 shells still running"). Clicks go through it.
- **⌘V pastes an image** into Claude Code: with only an image on the clipboard
  (a screenshot, say), ⌘V sends Claude Code's own Ctrl-V, so you no longer
  need to remember it. Text pastes as before.
- **Images** (at the foot of the sidebar): the selected session's pasted
  images, the newest two. Swipe with two fingers over them (or turn the
  scroll wheel) to step back and forward one at a time; "3–4 of 51" shows
  where you are, and clicking it goes back to the newest. With the pointer
  over the strip, ← → step through and Esc folds it. An image on the
  clipboard that is not pasted yet comes first, with a flashing green
  border. **More** shows them all in a grid. Double-click an image (or
  right-click → Open) to see it in Ghostty Dock's own viewer; Esc closes it.
  **Copy** and **Save to Downloads** sit in its top right corner: on a
  thumbnail while the pointer is over it, always in the viewer. Saved copies
  are named `Image #84.png` and never replace a file.
- **`[Image #N]` in the terminal**: point at it to see that image beside
  the pointer, whether Claude Code shows it as plain text or as a link to the
  image file; click it to open it in the viewer. The thumbnail stays up while
  you move onto it: **Copy** puts the image on the clipboard, **Open** (or a
  click on the picture) opens it full size.
- **Pasting an image** (⌘V or Ctrl+V) shows it under the prompt for 5
  seconds, so you can see what the new `[Image #N]` is. "Pasted image" sits
  above it with the seconds left and a ring that empties as they run out.
- Click a row's **Undock** icon (↗, under ✕; or right-click → Undock to Its Own Window) to move that session out
  to its own Ghostty window: claude is stopped and resumed there at once.
- **Undocked**: Claude Code sessions in their own Ghostty windows are listed
  under the tabs, grey with a dashed outline. Click one to show its window, or
  its **Dock** icon (↙) to restart it in a tab here at once.
  Same as `ghostty-dock-move --pid <pid>`, `--undock <session id>`, `--detach`.
  A Ghostty window with only shells in it is listed there too, with what its
  tabs are running (such as a backup script). Its **Dock** icon waits for
  that to finish (moving a running shell would stop it), then opens a shell
  tab here in each tab's folder and closes the window. Same as
  `ghostty-dock-move --shells <pid>`.
- ⌘⇧J (Ctrl-Opt-J from any app): jump to the next session that needs you (then finished ones).
- The window title (the session's name) sits in the middle of the title bar.
- Dock badge: how many sessions need you.
- **What it's waiting on**: a row that needs you shows the question, or the
  tool call to allow ("Allow Bash: npm test"), so you know before you switch.
- **Answer without switching**: a permission has **Allow** and **Deny** under
  it, and a single-choice question one button per choice. The notification
  has the same buttons (hover it, or Options). A button only answers the
  wait it was drawn for, never a newer prompt.
- **Edits clash**: when another session in the same folder has edited the
  same files and not committed them, the row says "Edits clash with another
  session" in orange. Click it, or right-click → **New Session in a
  Worktree…**, for a session in its own copy of the repo (`claude
  --worktree <name>`: a new branch in `.claude/worktrees/<name>`).
- **History** (the bar at the foot of the sidebar): sessions closed in the
  last 3 months; click one to reopen it. Its search matches names, folders
  and, from three letters, what was said in them, with the line it was said
  in. Open sessions it was said in show under "Open now"; click to go there.
  ⇅ beside the search flips it to oldest first. A click anywhere else folds
  it away.
- **Cost**: each row ends with what the session has cost so far, subagents
  included, priced like the Cost Sidebar below. Off in Settings, Sidebar.
- **Branch, pull request and ports**: a line under each row like
  `main ↑2 ●3 · #42 · :3000` (commits not pushed, files changed, the open PR
  via `gh`, ports the session's processes listen on). Right-click to open
  the PR or the port. Off in Settings, Sidebar.
- **View Changes** (right-click, or click the git line when files changed):
  what the session changed, to review before you keep it. **Since It
  Started** shows every change since the session began, its commits
  listed above the files (another session's commits in the same folder
  show too); **Uncommitted** shows only what is not committed yet. Tick the
  files to keep, write a message and **Commit** (⌘↩): only the ticked files
  are committed, and anything else staged stays staged. Right-click a file
  to **Discard** its changes (asks first; a new file goes to the Trash).
- **Spend alerts and a cap** (Settings, Alerts, Spend): a
  notification when a session passes $25 and when today passes $100, again
  at each multiple, and, if you set one, a cap that stops a running
  session's turn (Escape, as you would press it). Type to carry on; it stops
  again at the next multiple. Spend already over at launch is not told.
- **A glowing ring** around a row that needs you.
- **Notifications** when a session needs you or finishes, unless you are
  looking at it. Click one to go to its tab. Each can be turned off. The 🔔 in
  the header lists the last 200; going to a session marks its ones read.
  Right-click a row → **Mute Notifications** to silence one session (no
  macOS notifications and no window raising; 🔕 on its status line, and
  the 🔔 list still gets its lines). Each notification is titled with the
  session's name. Settings, Bell sets whether the 🔔 shows, how many it keeps
  (200), what goes in it, and whether going to a session marks its ones read.
- **The tab you are in** has a blue ring, gold while it runs (Settings,
  Sidebar, Selected row border: 8 colours each); **other running sessions**
  have a chrome one. A glint runs round the ring while the session works.
- **Esc stops a turn**: Claude Code runs no hook when you interrupt it, so
  the Dock reads the transcript and shows the session as idle within a few
  seconds.
- **Esc closes Ghostty Dock's own windows** (Settings, Agents, Overview,
  View Changes, Prompts, Daily Recap, a crash report, an image), like a
  dialog. Terminals and the browser still get Esc.
- **Header buttons** each have their own colour; point at one and the
  counters line says what it does, so no tooltip covers a button.
- **Loading screen** at startup: a turning gold ring and "Loading…" with how many sessions are back, until they all are (Skip to dismiss).
- **Filter by state**: click a counter under the header (needs you, running,
  finished, idle, shell) to show only those sessions; click it again to show
  all.
- **Find** (the field under the counters, or ⌘P): type part of a name or
  folder and the rows narrow to the matches; Return goes to the first, Esc
  clears it. With the sidebar hidden, ⌘P opens a Find panel instead.
- **Agents (⌘⇧A or the 👥 button)**: the 👥 button turns green with a count
  while your sessions' agents are running. Four tiles at the top (spending now,
  today, agents running, sessions that need you; click that one to go to
  it), then **Agents used today**: each session that used agents today, how
  many and what they cost, most first (click one to go to it), then
  **Background runs today**: `claude -p` runs with no tab (git hooks,
  scripts, compactions) by project, with their agents and cost, then every subagent your sessions have started, one row each, grouped
  by session: what it is doing, type, model, tool calls, tokens, cost and how
  long ago. Busy sessions without agents show as "working on its own". Live,
  Today or All at the top right; point at a row for the token breakdown,
  click it to go to its session. (An agent is a helper a session starts with
  Claude Code's Agent tool: its own context, often in the background or its
  own worktree.) The **?** explains how to prompt for them (say subagents,
  parallel, background or worktree) and how to make your own (/agents or
  .claude/agents/*.md).
  **Set Up** lists every agent Claude Code can start (yours in
  ~/.claude/agents, each open project's .claude/agents, the plugins' and the
  built-in ones) with how often each ran, and lets you change yours: the
  description Claude chooses by, model, colour, tools, tools it may not use
  and its instructions. New agent (+), Duplicate as Mine (to customise a
  plugin's), Open in Editor, Move to Trash.
  **Find Agents** (third tab, or the button at the top of Set Up) has 647
  ready-made agents from [Plexiform](https://github.com/CallumJB125/claude-traffic-light)'s
  catalogue by Callum Baker: four MIT collections (agency-agents, VoltAgent,
  wshobson, 0xfurai), pinned and hash-checked, with risky instructions flagged.
  Search or pick a kind, tick the ones you want and press **Install** (Return):
  they go to the selected session's project (.claude/agents there), or pick
  ~/.claude/agents for every project, or another open project. Each shows
  what it does, a warning if it can run commands or use every tool, its
  instructions, and how to use it: "Use the code-reviewer agent to …" (Copy),
  or **Start a Session as It** (`claude --agent <name>` in a new tab). Remove
  puts it in the Trash. Installed files are as their authors wrote them, named
  by their slug and with dated model ids swapped for sonnet/opus/haiku.
  `scripts/import-agent-catalog.py` refreshes the catalogue from a Plexiform
  checkout; licences are in Resources/agent-catalog.
  **Goals** (⌘⇧G, the ◎ button, or the fourth tab) is for saying what you
  want help with: build iPhone and iPad apps, build Android apps, get my code
  reviewed, write tests, build a better website, find and fix bugs. **Set Up**
  adds that goal's skills and agents to the selected session's project (or
  every project); it then checks what the Mac still needs (Xcode, idb, the
  Android SDK…) and shows the command to paste for anything missing, and
  example prompts to paste into a session (Copy) or start one with. The iOS
  and Android goals add the MIT-licensed
  [ios-simulator-skill](https://github.com/conorluddy/ios-simulator-skill) and
  [android-emulator-skill](https://github.com/fluxxion82/android-emulator-skill):
  Claude builds the app, runs it in the Simulator or an emulator, taps through
  it and reads the logs. The iOS goal also adds MIT-licensed SwiftUI and
  Apple design skills: UXKIN's swiftui-screens and swiftui-review, Peilin Wu's
  apple-design (a Human Interface Guidelines review), and Ravi Shankar's
  design-system and SwiftUI skills. All ship in the app at a pinned commit
  (`scripts/import-goal-skills.sh`); nothing is downloaded. Remove puts what
  a goal added in the Trash.
  A **Spend** line shows how fast money is going across every open session,
  agents included: $/hr now (last 10 minutes), last hour, today's average
  $/hr, today, and tokens a minute.

  ![Agents window: four tiles, then each session's agents](docs/agents.png)

  ![Agents Set Up: every agent definition, with an editor](docs/agent-setup.png)

  ![Find Agents: 647 ready-made agents to search, tick and install](docs/agent-find.png)

  New to agents? See [Agents: getting started](#agents-getting-started).
- **Usage pane (⌘⇧I, or Settings → Sidebar)**: a side panel at the right of
  each Claude session, on until you hide it (× asks first; ⌘⇧I brings it
  back; shell tabs hide it, and ⌘⇧I on one shows it there too). » folds it
  to a slim strip of cost, context and $/hour; drag its edge by the grip to
  widen it. It follows the app's theme; the sun/moon/sparkles button in its header
  switches the whole app between light, dark and Dazzle (see [Themes](#themes)). Each card has its
  own colour and icon. Three tabs:
  - *This Session*: what it has spent (agents too), its $/hour and turns.
    **Context** shows the size once, large, with the share of the window in
    brackets (`97k (10%)`), coloured like a traffic light with a label:
    green **Healthy**, amber **Near auto compaction** (70% of the way to compaction)
    or **Expensive** (40% of the window), red **Auto compaction soon** (90%) or
    **Wasteful** (70% of the window); "79% of the way to auto compaction" under it.
    A **Compact** button beside the size does what the row's Compact does
    (Pauseless, via Claude Burst; queued until claude is at its prompt). Under
    it, the context by part against the window, with where it gets
    expensive, wasteful and compacts. Then **Turns**, newest first (20, then
    More, All and Fewer), coloured as in the old panel (context: green,
    yellow over 30%, red over 50%, purple over 70%; cache under 95% red,
    under 90% purple; a row turns yellow or red when it wrote 1.5× or 2× the
    session's average, or when the context was sent again in full; a
    compaction row is blue). Then charts of context and cost per turn (hover
    for a turn), what stands out (when to /compact, growth per turn, a pause
    that cost a cache rewrite, cache hit, costly turns), today across every
    session (spend and where the day will end, what pauses cost, a typical
    day by hour, the 5-hour block and its burn rate, each session's spend,
    the costliest turns and why), and **Plan and proxy** (Claude Burst): its route,
    today's requests and recent alerts, failures in red. Without Burst it
    links to setting it up.
  - *Long Term*: spend by day over 7, 30 or 60 days against the span
    before, the peak, this week and month, **By model** (a ring with each
    model's share and dollars over 30 days; the key goes under it when the
    pane is narrow), projects over 30 or 7 days, this Mac's memory (with
    the **Optimise for Memory Use** switch and any parked sessions), and each
    Claude session's memory.
  - *Scripts*: every command a Claude session is running, with a count on
    the tab (green while any run). A summary tile on top gives the totals
    across every session: commands running, sessions, CPU and memory. Then
    this tab's session comes first, then the
    others by their newest command; each session's commands are grouped,
    newest first. Each shows how long it has run, its CPU and memory
    (everything it started counted; CPU is a share of one core, so it can
    pass 100%), its busiest process, and a **Stop** button that ends it and
    all it started (asks first). The scripts a command started show in
    panels of their own under it, on a dotted line.

  Read from Claude Code's transcripts (the first 60-day read takes a minute
  or so, then only what is new). Claude Burst makes the context breakdown
  and compaction point exact when it runs here. The pane replaces the
  [Claude Code Cost Sidebar](https://github.com/andrewbakercloudscale/claude-code-cost-sidebar):
  with that text panel installed, Ghostty Dock asks once, at launch,
  whether to swap (Settings, Sidebar, Cost usage panel has Install… and
  Remove…).
- **Daily Recap (⌘⇧Y or the 📅 button)**: what the day's sessions did. Tiles
  for spend, how long Claude worked, prompts, sessions, files changed and
  commits, then one card per repo (sessions in its subfolders and worktrees
  count toward it), most spent first: each session by its first prompt (click
  to go to it, or reopen it if closed), the files Claude edited, and your
  commits that day on any branch. ‹ › step back through earlier days, and the
  PDF button saves the day as A4 pages and opens them. Read from the
  transcripts and git when it opens; nothing is tracked.
- **Reopen closed (⌘⇧T)**: within a few seconds Ghostty brings the tab back as
  it was; after that, the session is resumed in a new tab with its old flags.
- **Right-click a row** to rename it, pin it to the top or give it a colour.
  These stick to the session, across restarts.
- **Child Terminal Here…** (right-click) opens a plain shell in the
  session's folder, for what you must type yourself (`sudo`, a password). It
  is listed under the session, with a dotted line, whatever the sort; `exit`
  closes it, and you land back on its session. Right-click a child → **Stand on Its Own** to make it a row like
  any other, for good.
- **Colour a session** with the 🎨 header button or right-click → Colourise
  (pick straight from the menu): 28 colours in four rows of seven, the third
  electric and the fourth super high contrast (white, black, pure red, yellow
  and blue, deep green, oxblood), and a pattern of lines or dots over it if
  you like. Its row is tinted in it and its
  terminal's background takes a little of it, so you can tell at a glance
  which session you are typing in. None takes it off. Settings → Sidebar →
  Session colours sets how strongly: Subtle (a pale wash), Vivid (about half
  the colour) or Electric (the row filled with the full colour, its text dark
  or light to read, and a much stronger terminal tint).

  <img src="docs/colour-picker.png" width="340" alt="Colour picker: colours for the selected session">

  ![A violet session: its row and its terminal are both tinted](docs/colour-tint.png)
- **Drag rows** by the ⋮⋮ grip on their right to put them in your own order
  (the sort becomes "As you drag them"), or right-click → Move Up / Move Down.
  In that order a row never moves by itself, so you never type into the
  wrong session: a new session is fixed where it first appears (Settings,
  Sidebar, **New sessions go**: at the top, or at the bottom), and a tab
  keeps its place when its session changes.
- **View Prompts** (right-click): what you typed to the session, oldest
  first.
- **Groups** (Settings): fold rows under their folder (the project's parent
  folder) or their colour. Click a heading to fold it; a folded group still
  shows how many need you. Right-click a heading → **Rename Group…** to name
  it after a client or project (group by colour, then colour each project's
  sessions alike); **Use the Default Name** puts it back.
- **Mark as Unread** (right-click an idle session) shows it as Finished
  again, to come back to; it reads when you go to it or when it does
  something new. A finished one has **Mark as Read**.
- **Overview (⌘⇧O or the ▦ button)**: every session on one screen, needs
  you first. Each tile shows its status, cost, the question it is asking
  and the last lines of its screen, with **Allow**/**Deny** or the choices
  for a question, or a **Reply** box that types into it and presses Return
  (while it runs, the message queues). Click a tile's name to go to its tab.
  **Needs you or finished** hides the rest.
- **Old login**: after you log in to Claude as someone else, sessions
  started before still use the old account (Remote Control goes quiet).
  The sidebar says how many; **Resume Them…** resumes each in a fresh tab
  with its flags, so `--remote-control` keeps its name.
- **After a logout or login window crash**, the tabs come back but what runs
  in them is still in the ended login (no network lookups, Keychain,
  clipboard or opening apps). Each Claude session there is resumed in the
  current login, once it has been quiet for a while, with its flags and
  conversation; checked every minute. Plain shells are left as they are.
- **macOS permissions in one go**: until Full Disk Access and Notifications
  are granted, the sidebar shows **Grant All** and **Details…**. It asks for notifications,
  then opens Full Disk Access in System Settings, which covers every
  Desktop, Documents, Downloads and drive prompt for the app and what its
  tabs run. At launch without Full Disk Access (a new Mac), Ghostty
  Dock starts no session or shell until it is on: it opens that page and
  waits, so a new install never shows a storm of folder prompts. Continue
  Without goes on anyway. **Details…** (or Settings, App, Permissions, **Show
  All…**) opens the Permissions sheet: Full Disk Access (recommended), the
  Desktop, Documents and Downloads folders and Notifications, each with its
  state and an Allow or Open Settings button, and Grant All. An ad-hoc signed
  build loses these at each rebuild; a stable signing identity
  (`scripts/sign-id.sh`) keeps them.
  On Linux there is nothing to grant but notifications: Full Disk Access,
  Grant All and the launch gate are left out, and Settings → Automation →
  Permissions only says whether GNOME lets Ghostty Dock's notifications
  show (Open Settings goes to GNOME's Notifications page). The Finder Quick
  Actions are Mac only too.
- **Permissions skipped** (Settings, App, off by default): when on, new,
  restarted, moved and reopened sessions start with
  `--dangerously-skip-permissions`, unless given a `--permission-mode`. Off,
  Claude Code asks as usual: on, a cloned repo's files could talk it into
  running anything. Saved as `CLAUDE_PANEL_BYPASS_PERMISSIONS` in
  `~/.config/claude-panel/options`, which `ghostty-claude-launcher` reads too.
- **Agents wait for a pause in your typing** (Settings, App, on by default):
  before an agent drives Chrome, a Playwright browser or the mouse, a small
  panel at the top right says which session and what it is about to do
  ("Chrome: navigate https://…"), and the agent waits until you have not
  typed or moved the mouse for 10 seconds (3–60 in Settings). The panel never
  takes focus, so you can finish what you are typing. **Go Now** lets it go
  at once and **Not Now** tells the agent to carry on without the screen.
  Its next actions within 30 seconds go straight on, and reading a page or
  a desktop screenshot never waits. A command that opens a page (`open
  https://…`, `gh … --web`, a script calling Python's `webbrowser.open`) waits
  the same way, before the page comes up: the gate also checks Bash commands
  and is the `BROWSER` of Claude's commands. It is the
  `ghostty-dock-screen-gate` hook; without the app running it is a
  notification.
  On Linux the panel sits at the top right of each Ghostty Dock window, over
  the terminals (GNOME has no panel that floats over every app without
  taking focus), and when no Ghostty Dock window is active the same comes
  as a notification with Go Now and Not Now. The countdown reads GNOME's
  idle time (Mutter's IdleMonitor).
- **Wrong-tab check** (Settings, App, on by default): with many sessions
  open, it is easy to type a prompt into the wrong tab. When a session
  started in one repo goes to read, edit or run commands in a different
  repo, Claude is stopped once and asks you whether the request was meant
  for that session; say yes and it carries on in that repo. A repo inside
  the session's own (a vendored repo) is fine, paths in no repo (`/tmp`,
  `~/.claude`) are never checked, and a session started in a folder that is
  not a repo, to work across all of them, is never checked. It is the
  `ghostty-dock-repo-guard` hook; the setting is
  `~/.local/state/ghostty-dock/repo-guard-off`.
- **Remote Control on every session** (Settings, App, Remote Control for new
  sessions): **Always on** (the default) gives every new, restarted, moved
  and reopened session `--remote-control <repo>`. **Remembered per repo**
  turns it on in a repo once used there (right-click → Remote Control in This
  Repo). **Off** leaves sessions as started. Saved as
  `CLAUDE_PANEL_REMOTE_CONTROL` in `~/.config/claude-panel/options`.
- **Optimise for Memory Use** (Settings, App; on by default on Macs with 8 GB
  or less; needs Keep tabs running): a Claude session idle for 30 minutes,
  not selected and running nothing, is parked. Claude ends, freeing about
  400 MB, and the tab stays; any key resumes it.
- **Remote Control reconnects by itself** (Settings, App, on by default):
  when a session's Remote Control drops because the server was unreachable
  or the connection kept dropping, Ghostty Dock types `/remote-control` into
  it once it is idle at an empty prompt and you are not typing in it. It
  tries again after 1, 5, 15 and 30 minutes, up to 6 times in a row. Drops
  that need you (another device took over, the session was ended elsewhere,
  your login changed) are left alone. Each try is logged to
  `~/.local/state/ghostty-dock/rc-reconnect.log`.
- **Remote Control names** (Settings, App, off by default): every five minutes,
  each running session's title on the phone is set to its repo, so the
  phone's AI titles are undone. The title lives on Anthropic's server, and
  neither `--remote-control <name>` nor a rename from the Mac changes one the
  phone already has, so `ghostty-dock-rc-titles` sets it there with the call
  Claude Code itself makes, using your Claude login from the Keychain. It is
  an internal API and may change. Sessions are not restarted; the grey line
  under each title is the phone app's.

## Agents: getting started

An agent is a helper with its own instructions that a Claude session can hand
work to. The Agents window (⌘⇧A, or 👥 at the top of the sidebar) has three
tabs: **Activity** shows what agents are doing and what they cost, **Set Up**
shows the agents you have, and **Find Agents** has 647 ready-made ones.

1. **Find one.** Open Agents → **Find Agents**. Type what you need (reviewer,
   react, security, sql…) or choose a kind from **All kinds**. Click a row to
   read what the agent does, whether it can run commands, and its full
   instructions.
2. **Install it.** Tick the agents you want. Under **Install to**, choose
   **Every project** (`~/.claude/agents`) or one open project
   (`<project>/.claude/agents`), then press **Install** (or Return). Installed
   rows get a green tick.
3. **Use it.** In any session, ask for it by name, for example *"Use the
   code-reviewer agent to review my last commit"*. The agent's detail shows
   that line with a **Copy** button. Or use **Start a Session as It** to
   open a new tab running `claude --agent <name>`, where the whole session is
   that agent.
4. **Watch it.** **Activity** lists each agent as it runs: what it is doing,
   its model, tool calls, tokens and cost. Click a row to go to its session.
   While agents run, the 👥 button turns green and shows a count.
5. **Change it.** In **Set Up**, pick an agent to edit its description (which
   Claude uses to decide when to call it), model, colour, tools and
   instructions. **Duplicate as Mine** copies a plugin's agent so you can
   change it. **+** makes a new one, and **Move to Trash** removes one.

Sessions start in the folder they were opened in, so an agent installed for
one project is only offered there. Agents for every project are offered
everywhere. Installed files are as their authors wrote them, so read the
instructions before you install, especially when the agent is flagged as able
to run commands.

## Keyboard shortcuts

| Keys | Does |
|---|---|
| ⌘1 – ⌘8, ⌘9 | Go to that session in the sidebar, or the last one |
| ⌃⇥ / ⌃⇧⇥, ⌘⇧] / ⌘⇧[ | Next / previous session, in the sidebar's order |
| ⌘⇧J (⌃⌥J from any app) | Next session that needs you, then finished ones |
| ⌘⇧R | Restart this session |
| ⌘⇧U | Undock this session to its own window |
| ⌘⇧S | Show or hide the sidebar |
| ⌘P | Find a session by name or folder |
| ⌘⇧A | Agents across all sessions |
| ⌘⇧G | Goals: skills and agents for what you want help with |
| ⌘⇧O | Overview: every session on one screen |
| ⌘⇧Y | Daily recap |
| ⌘⇧T | Reopen the last closed session |
| ⌘⇧B | Show or hide this tab's browser |
| ⌘⇧E | Show or hide this tab's file viewer |
| ⌘⇧I | Show or hide the Usage pane |
| ⌘-click a file name | Open it in the file viewer (web links open as before) |
| ⇧ (tap alone, with text selected) | Type the selection at the prompt, without Enter |

While the sidebar is hidden, ⌘1–9 and the next/previous keys are Ghostty's
own again (tab order). Everything else in Ghostty (⌘T, ⌘W, splits) is unchanged.

**Tap Shift** (press and let go within 0.4s, no other key) with text selected
in a terminal to type it at the prompt, as a paste, without pressing Enter:
select a command, a path or an error, tap Shift, edit, then Enter. It works with
Claude Code's full-screen view too (what it copied when you dragged over it),
once per selection; trailing line ends are dropped so nothing runs.

**At the prompt**, typing over a selected word replaces it, and clicking on the
line you're typing moves the cursor there (Claude Code's classic view as well
as the shell).

**Change any of them** in Settings → Shortcuts: click a shortcut and press the
new keys (Esc cancels, Delete removes it, ↺ puts it back). A key already used
by another shortcut moves to the new one, and the page says which lost it.
**Reset All** restores the defaults; **Export…** and **Import…** save and load
them as a JSON file. ⌘1–⌘9 are fixed.
Double-clicking the title bar zooms the window; ⌥-double-click a tab to rename
it, or use its right-click menu.

**In Finder:** right-click a folder → **Quick Actions** → **Launch Claude Code
in Ghostty** or **Continue last Claude Code session in Ghostty** opens it as a
tab. `install.sh` adds both if they are missing. Settings → Shortcuts → In
Finder gives each a key (**Add Shortcut**, **Remove Shortcut**), with a picture
of the menu.

## Browser

⌘⇧B opens a Chromium browser beside the tab's terminal, for watching the app
a session is building. Each terminal tab has its own, with tabs of its own:
**+** for a new one, × on a tab to close it, and links that open a new tab or
window open as one. Drag its left edge to resize it.

Settings, App, **Clicking a web link** decides where a link goes: **Ask,
with a menu** (the default: open in Ghostty Dock, open in your browser, or
copy it), or always one of them. Opened in Ghostty Dock, web links come here
as a new tab with the browser shown: a link you
⌘-click in the terminal, one you click in Claude Code, a web link in a file
in the viewer, and a page a program opens, such as Claude Code's `/login`.
Ghostty Dock sets `$BROWSER` in its terminals to `ghostty-dock-browse`,
which Claude Code, `gh` and Python's `webbrowser` follow; it falls back to
your usual browser when the app does not answer. A `$BROWSER` Ghostty Dock
was started with is kept. `ghostty-dock url <url>` opens a page from a
script.

⌘⇧B again hides it, and its pages keep running out of sight. The × at the end
of the address bar closes the browser and all its tabs. Chromium starts the
first time a browser opens, and its shared helpers run until Ghostty Dock
quits.

Every Claude Code session in a Ghostty Dock tab knows it is there and can
drive it. `install.sh` adds the **dock-browser** tools for every Claude Code
(`claude mcp add --scope user dock-browser`), which run `chrome-devtools-mcp`
against the browser's debugging port. That port is a free one picked each
time the browser starts, written to `~/.local/state/ghostty-dock/browser-port`
(readable by you only), not a fixed one other programs could guess. They start the browser beside
the session's tab the first time Claude uses them, so a session that never
needs a browser does not start one. And a `SessionStart` hook
(`ghostty-dock-context`) tells each session in a dock tab about the browser
and its tools; elsewhere it says nothing. They need Node.js.

Clicks and screenshots work on tabs you are not looking at, and while the
browser is hidden. A page Claude opens (`new_page`) appears as a tab in its
own terminal tab's browser; one it closes loses only its tab. Pages never
take the keyboard from the terminal when they load: only clicking in a page
does. Claude sees the pages of every terminal tab's browser on the one port,
and is told to keep to its own.

## File viewer

⌘-click a file name in a terminal, such as the `plan.md` Claude Code just
wrote, and it opens beside the terminal, left of the browser:

- Markdown is rendered, with tables, task lists and highlighted code blocks.
- Source and text files show with line numbers and highlighting, and are
  never run: a ⌘-clicked `.sh` used to offer to run it in Terminal.
- Images and PDFs show as they are.
- HTML files and anything else open in their usual app, as before; web
  links follow Clicking a web link (see [Browser](#browser)).

**Right-click → View** on selected text does the same without ⌘: a selected
file name opens in the viewer, a folder is listed there (click a file to open
it in a tab of its own, a subfolder to list it), and a selected web link opens
in the browser beside the terminal. It works on a name relative to the
terminal's folder and on `path:12`. The terminal's right-click menu has no
Split items; the View menu and its keys still split.

**Right-click → Copy Command**, with nothing selected, copies the command
under the pointer as one line, without a `!` or `$` prompt mark, though Claude
wrapped it onto several. Copying a selection joins Claude's wraps the same
way: a line break counts as a wrap when the next line is indented and its
first word could not have fit on the line above.

**Right-click → Copy Link** on a link copies just that link, whole, though
Claude broke it over several lines, inside a table cell too: the cell's
borders and the other columns are left out.

It reloads as the file changes, keeping your place. Each file is a tab; ⌘-click
an open one to bring it to the front. ⌘⇧E hides and shows it, and the bar has
reload, Show in Finder, open in its usual app, and × to close it and its
files. Drag its left edge to resize it.

⌘-click works in Claude Code too, though it has the mouse: Ghostty Dock
looks for links whenever ⌘ is held, which no program sees. A name relative to
the terminal's folder works. `ghostty-dock view <file>` opens one from a
script, and every Claude Code session in a dock tab is told it can show you a
file this way.

## Command line and scripting

`ghostty-dock` drives the running app, for scripts and other agents:

```bash
ghostty-dock list                                 # status, name, branch, ports, cost, id
ghostty-dock focus aws-cli                        # go to its tab
ghostty-dock send aws-cli "run the tests" --enter # type into it
ghostty-dock keys aws-cli esc ctrl-c              # press keys
ghostty-dock read aws-cli --lines 20              # what is on its screen
ghostty-dock wait aws-cli 'passed|failed' --timeout 600
ghostty-dock notify "Deploy done" "prod is on 1.4.2"
ghostty-dock open ~/code/repo --command claude    # a new tab
ghostty-dock browser --show                       # start this tab's browser and show it
ghostty-dock url http://localhost:3000            # open a page in this tab's browser
ghostty-dock view docs/plan.md                    # show a file in this tab's viewer
```

A session is named by its session id, its name in the sidebar, its folder or
the start of its name. Requests go through files in
`~/.local/state/ghostty-dock/api`, a folder only you can open.

## Themes

Settings → Theme picks one of 43, in three groups: **Dark** (Catppuccin,
TokyoNight, Dracula, Nord, Gruvbox, Rose Pine, Kanagawa, Everforest, One Half,
GitHub, Monokai Pro, Ayu Mirage, Material Ocean), **Electric** (Synthwave,
Cyberpunk, Shades Of Purple, Laser, Neon, Electron Highlighter, Cobalt Neon,
Andromeda, Poimandres, Night Owl, Fairyfloss, Matrix, Red Planet, Hot Dog
Stand) and **Light** (Catppuccin Latte, GitHub, Rose Pine Dawn, Solarized,
Gruvbox, TokyoNight Day, Ayu, Flexoki, Everforest). The terminal and
the sidebar change together, in every window. The default follows the `theme`
in your Ghostty config. Your Ghostty config is never edited: the choice is
written to `~/.local/state/ghostty-dock/theme.conf`, which only Ghostty Dock
loads.

Every theme is made readable: colours a theme draws too close to its
background are lightened (dark themes) or darkened (light ones) in the same
hue until they read (text 7:1, the 15 terminal colours 3:1, selected text
4.5:1 on its highlight, as WCAG measures contrast), so dim blue on Shades Of
Purple, Matrix's green text or Everforest Light's pale colours can be read.
Themes that already read are untouched. Claude Code's own theme follows: its
light or dark (Ghostty Dock's pair included) switches with the theme, and text
you select with the mouse in its full-screen view sits on a deep blue on dark
and a pale blue on light, not the pale blue on both that hid light text.

**Appearance** (Settings → Theme): **As the theme is** (the default: a light
theme makes the app light, a dark one dark), **Light**, **Dark**, **Follow
macOS** or **Be Dazzled ✨**. With Light, Dark or Follow macOS you pick a **Light theme** and a
**Dark theme**, and everything (terminal, sidebar, Usage pane, menus and
windows) switches together; with Follow macOS it changes when macOS does.
Picking a theme by hand sets the appearance to its side. **Dazzle** is the
bling mode: dark, on an Electric theme (**Dazzle theme**, Synthwave unless you
pick another), with neon on top: a ring of neon turns slowly round the tab
you are in, and the Usage pane's cards are edged in glowing neon. And it celebrates, over
the row and never moving it: **confetti and "Done! 🎉"** when a session
finishes, **a neon ripple and "👋 Your turn!"** when one needs you,
**sparkles** for a new session, and **fireworks with "All done! ✨"** over the
sidebar when the last running session stops. When a session's spend passes
**$100, $500, $1k, $2k, $5k or $10k**, money flies over the sidebar with its
name: spinning coins thrown up from the bottom, more and bigger at each step,
then bags of money, then cash raining down from the top (a session already
past a mark when the app first sees it is not celebrated). It opens with a show over the
whole window: out of hyperspace, a synthwave sun rising over a neon grid, the
icon flipping in with a flash and a sonic boom, "Ghostty Dock" dropping in
letter by letter, rockets and a glitter finale (a click skips it). Then comes an
encore, one of thirty acts picked at random: fireworks, flowers, streamers,
fairies, pixie dust, a moonwalk, a dancing elephant, a cat conga, a UFO
beaming up a cow, a stomping dinosaur, a unicorn dash, pizza rain and more. **Be
Dazzled ✨** in Settings → Theme switches Dazzle on with that show; **Dazzle me!**
plays it again, with a random encore. Until you try it, a **Try Bedazzled Mode**
banner at the top of the sidebar offers it (× hides it for good). It holds
still with Reduce Motion on and while another app is in front. The button in
the Usage pane's header goes light → dark → Dazzle → light.

## Settings (Cmd-,)

<img src="docs/settings.png" width="420" alt="Ghostty Dock Settings">

Eight tabs: **Sidebar** (session colours, selected row border, Usage,
Compaction), **Theme** (with Appearance), **Alerts**, **Bell**, **Shortcuts**
(rebindable), **App** (with Permissions and Agents Using the Screen), **Logs**
(logs and where updates come from) and **About**.

| Setting | Default | What it does |
|---|---|---|
| Show the sessions sidebar | on | The tab list on the left. Off gives you plain Ghostty tabs. |
| Sort | Alphabetical (rows stay put) | **Alphabetical**: by name, rows never move. **Needs you, then recently idle, running last**: finished and idle together, most recently stopped first. **Running first, then needs you, then recently idle**. **Tab order**: as the tabs are arranged. **As you drag them**: your own order; dragging a row switches to it, and no row moves by itself. |
| New sessions go | At the top | Only with As you drag them: where a new session's row appears. It stays there. |
| Groups | No groups | Fold rows under their **folder** (the project's parent folder) or their **colour**. Pinned rows get a group at the top. |
| Show what each session has cost | on | The $ figure at the end of each row's status line. |
| Show git branch, pull request and ports | on | The line under each row's status. |
| Also show Ghostty's tab bar | off | Ghostty's own tab strip along the top, as well as the sidebar. |
| Show the selected session's pasted images | on | The Images strip at the foot of the sidebar. |
| Session colours: strength | Subtle | **Subtle**, **Vivid** or **Electric**: how strongly a colour tints its row and terminal. |
| Selected row border | Blue, Gold while running | The ring round the session you are in, idle or waiting, and while it runs. |
| Show the Usage pane | on | The panel at the right of each Claude session (⌘⇧I). |
| ⌃⌥J jumps to the next session that needs you | on | A global hotkey, from any app. With none waiting it goes to the next finished one. |
| Dock icon shows how many sessions need you | on | The red badge on the Dock icon. |
| Notify me when a session needs me / finishes | on | macOS notifications, not for the session on screen. If Claude Code already notifies you through the terminal, turn one off. |
| Bring the window to the front when a session needs me / finishes | on | Un-minimises Ghostty Dock and shows that session's tab, over whatever app you are in. Never while you are already looking at Ghostty Dock, so it can't switch tabs as you type. It waits until you have not typed or moved the mouse for 10 seconds, then a note at the top of the screen says it is coming up in 3 seconds (**Show now**, **Not now**; typing puts it off again). The window then fades in as it rises into place over about a second and a half. |
| …only once no session is running | on | Holds the window back until every session is idle or waiting on you, so it comes up once, when there is nothing left to wait for. |
| Show the 🔔 in the sidebar / Keep the last | on / 200 | The notification list in the header. Settings, Bell also picks what goes in it (needs me, finishes, a script sends one) and whether going to a session marks its ones read. |
| Tell me when a session passes / today passes | $25 / $100 | A notification and a line in the 🔔, again at each multiple. Off turns it off. |
| Stop a session's turn when it passes | Off | Presses Escape in a running session that passes the amount (costs are read every 15 seconds, so it can land a little past it). Type to carry on; the next stop is at the next multiple. |
| Ask before closing a tab | on | Asks when something is running in the tab. Off, ✕ and ⌘W close it and end what runs in it at once; the question has a **Don’t ask again** box that turns this off. Closing a window of several tabs still asks. |
| Reopen Claude sessions when Ghostty Dock starts | on | The app records its open sessions when they change, and otherwise once a minute; after a quit, crash or update they come back as tabs with `claude --resume`. Sessions already running elsewhere are skipped. |
| Keep tabs running when Ghostty Dock quits | on | Every tab runs in a small holder (`ghostty-dock-hold`, inside the app) instead of in the app itself. Closing a tab ends what runs in it, as usual; a quit, crash or restart does not. Shells, dev servers and Claude sessions carry on, and the next app reattaches a tab to each, replaying the last 4 MB of its output (1 MB on Macs with 8 GB or less) so scrollback and search still work. Applies to tabs opened after you change it. |
| Optimise for Memory Use | on with 8 GB or less | Parks a Claude session idle for 30 minutes, not selected and running nothing: Claude ends, the tab stays, any key resumes it. Needs Keep tabs running. |
| Start every session with permissions skipped | on | `--dangerously-skip-permissions`, unless a `--permission-mode` is given. |
| Remote Control for new sessions | Always on | **Always on**, **Remembered per repo** or **Off**. |
| Reconnect Remote Control when it drops / Name every Remote Control session after its repo | on / off | See [Sidebar](#sidebar). |
| Clicking a web link | Ask, with a menu | Open in Ghostty Dock's browser, in your own browser, or ask each time. |
| Agents Using the Screen: wait for a pause | on, 10 s | How long since you last typed or moved the mouse before an agent may drive the browser or the mouse (3–60 s). |
| Keep the Mac awake while sessions run | on | New, resumed and moved sessions start under `caffeinate -i`, so the Mac does not sleep mid-turn (the display still can). Saved as `CLAUDE_PANEL_CAFFEINATE` in `~/.config/claude-panel/options`. |
| Keep the screen on too | off | Sessions start under `caffeinate -di` instead, so the screen does not dim or sleep while a session is open. Saved as `CLAUDE_PANEL_KEEP_SCREEN_ON`. |
| Open Ghostty Dock at login | off | Adds it to macOS Login Items. |
| Version / About and Updates… | | The version, and an **Update…** button when GitHub (or your mirror) has something newer. |
| Edit Ghostty Config… | | Fonts, colours and keys live in Ghostty's own config file. |

Unlike stock Ghostty, programs cannot draw a progress bar along the top of
the window: Claude Code shows one sliding for its whole turn, which
distracted from the text, and the sidebar already shows which sessions are
working. Put `progress-style = true` in the Ghostty config to have it back.

Selecting text copies it to the clipboard, as Ghostty did before 1.4.0
(stock Ghostty 1.4.0 stopped doing this on macOS). Put
`copy-on-select = none` in the Ghostty config to turn it off.

The sidebar width is set by dragging its edge, not here. The settings are
ordinary macOS defaults (`defaults read consulting.cloudscale.ghosttydock`).

## About and updates

**About** is the last tab of Settings (⚙︎ at the top of the sidebar, or Ghostty
Dock → About Ghostty Dock, Help → About Ghostty Dock, or Check for Updates…). It shows the version
(`1.0.<commits>` and the commit it was built from), who made it, and links.
It checks GitHub (or your organisation's mirror, see
[For organisations](#for-organisations-your-own-mirror-building-on-the-mac-your-own-signature))
5 seconds after launch and then once a day; Check for Updates… checks at once. When there is
something new, a banner at the top of the sidebar has one **Update** button
(no dialog) and a **What's new** link listing every change since your version.
While it installs the banner shows progress; then it offers **Restart**, or
**Try Again** if the install failed. The sidebar's ⚙︎ also turns green and
flashes (click it for About). Update runs `scripts/update.sh --install` in the clone the app
was built from: pull, rebuild, install, then restart once your sessions are
quiet (they are resumed as tabs). Installed from a release, it downloads the
latest instead. With neither the clone nor a release install on the Mac (the
app was copied there, or its clone was moved or deleted), it uses the updater
inside the app (`Contents/Resources/updater`), which checks releases and
installs the latest with `get.sh`; from 1.0.319 on, every app can always check.
Log: `~/.local/state/ghostty-dock/update.log`.

The **Restart** button (↻) is always at the top of the sidebar; it turns
into a filled green circle when a newer build is installed under the running
app (for example after `scripts/build-terminal.sh --no-open`). It asks first, then restarts once
no session has been busy and you have not typed for 10 seconds (a key press
starts the 10 seconds again), and reopens them as tabs. While the tabs come
back the app stays in the background; it comes forward once, when all are
back, if you were in it. While it waits, a
flashing red ⏳ replaces the Restart button and an orange line under the
header says what for: "Restart waits for ghostty-dock to finish", then a
countdown ("Restarting in 8s"). Click the ⏳ to restart now (what is running
is interrupted) or cancel the restart.

With **Keep tabs running** on, a restart only waits for the sessions that are
not held (tabs opened before you turned it on). Held tabs are never stopped:
the app goes, and the new one reattaches them.

Because held sessions keep running, a restart does not give them anything
new (a login, Claude Burst's certificate, a setting). For that the Restart
dialog has **Clean Restart…**: each Claude session is asked to write a
handover (goal, what is done and uncommitted, next steps, your instructions)
to `~/.local/state/ghostty-dock/handovers/`. Once all have (15 minutes at
most; the orange line says who it waits for), Ghostty Dock and every tab,
held tabs and shells included, stop and start again, and each session comes
back as a new conversation in its folder, with its flags, reading its
handover. Old conversations stay resumable (`claude --resume <id>`); a
session that wrote no handover is resumed as usual.

## The Usage pane and the Cost Sidebar

The Usage pane (see [Sidebar](#sidebar)) is built in and does what the
[Claude Code Cost Sidebar](https://github.com/andrewbakercloudscale/claude-code-cost-sidebar)
did, inside Ghostty Dock: cost, $/hour, context by part, cost per turn,
today, the long term and the plan. The Cost Sidebar is still the one to use
in other terminals.

On This Mac, the **Claude sessions** card lists every open session with what
it has spent, the tokens its context holds now and its Claude process's
memory (RSS), with the totals at the top.

## Pairs well with: Claude Burst

[**Claude Burst**](https://github.com/andrewbakercloudscale/claude-burst) is a
free local gateway for Claude Code. With it, each row's **Compact** button
compacts that session in the background (Pauseless Compaction): the summary
swaps in with your next prompt, so you never sit through `/compact`.

Without Burst, Compact (or Settings → Compaction) offers **Set Up Claude
Burst**, which opens a tab running its one-line setup. Claude Code says what
will change and waits for your go-ahead:

    claude "$(curl -fsSL https://raw.githubusercontent.com/andrewbakercloudscale/claude-burst/main/SETUP_PROMPT.md)"

With Burst set up, Settings → Compaction has **Repair** (`burst-repair`),
**Turn Off…** (`burst-off`: back to plain Claude Code) and **Turn On**
(`claude-burst enable`). Each runs in a new tab so you see it work and can
type a password if asked.

## Tests

    bash tests/hook-test.sh                          # the Claude Code hook
    bash tests/screen-gate-test.sh                   # agents wait for a pause in your typing
    bash tests/repo-guard-test.sh                    # a session asks before working in another repo
    bash tests/browser-tools-test.sh                 # the browser note, dock-browser tools and $BROWSER
    bash tests/restart-test.sh                       # split tabs come back split after a restart
    bash tests/update-config-test.sh                 # update source config, mirror check (offline)
    bash tests/crash-report-test.sh                  # crash reports found and made readable (macOS)
    bash tests/viewer-test.sh                        # the file viewer's page (macOS, after a build)
    swift test --package-path tests/dock-logic       # sidebar order, groups, cost (after a build)
    bash tests/hold-test.sh                          # the tab holder: reattach, replay, stalls
    bash tests/move-test.sh                          # moving sessions in stops none that can't land
    bash tests/rc-titles-test.sh                     # Remote Control titles set to the repo
    bash tests/cpu-test.sh                           # background CPU budget (no polling loops)
    swift test                                       # DockCore: Ghostty config, resume, rows (after a build)
    bash tests/patch-test.sh --latest                # the patch still applies to Ghostty
    bash tests/leak-test.sh [--live]                 # memory leaks (--live measures the running app)

Every one runs offline, in a sandbox, without touching the running app (except
`leak-test.sh --live`). GitHub Actions runs all but `cpu-test.sh` (timing
depends on the machine) and `leak-test.sh --live` on every push, and the patch
check every Monday against the newest Ghostty release. `--latest` also says
when a newer Ghostty is out that the patch does not apply to yet.

## When sessions don't come back

- A restart or restore checks every session started; one that didn't is opened
  once more, and any still missing are listed in
  `~/.local/state/ghostty-dock/missing-sessions.tsv`. The sidebar then shows
  **Didn't reopen (N)** with **Reopen All** (same as
  `ghostty-dock-restart --reopen-missing`) and **Dismiss**, each session with
  its own Reopen and × (History still has it), and a macOS notification says
  so. A session you closed by hand is never reopened or listed.
- A restart while the screen is off waits for it to come on: terminals opened
  with the screen off can't start.
- A tab whose terminal failed to start says why and offers **Try Again** (same
  command, folder and environment) or **Close Tab**; its row reads "Didn't
  start". Failed tabs try again by themselves when the screen wakes, and a
  session already running again elsewhere only has the dead tab closed, so it
  never runs twice.
- Every step, with the screen state, app pid and PATH, is logged in
  `~/.local/state/ghostty-dock/restart-dock.log`.

## Logs

- The app logs failures (a save, a helper script or `git`/`gh` that failed or
  ran over its time limit, a file it could not write) and key events
  (restores, restarts, moves, reopens, updates). See them in Console.app
  (search `ghosttydock`) or with
  `log show --last 1h --predicate 'subsystem == "consulting.cloudscale.ghosttydock"'`.
- The scripts log to `~/.local/state/ghostty-dock/` (`restart-dock.log`,
  `update.log`, `move-to-dock.log`). A few minutes after the app starts these
  are cut to their last 2000 lines, and notes older than a week are removed.
- On Linux the app logs to the systemd journal, each line tagged
  `SYSLOG_IDENTIFIER=ghostty-dock` (and `DOCK_CATEGORY`):
  `journalctl --user -t ghostty-dock` (or `journalctl -t ghostty-dock`).
  Every `*.log` in the state folder is cut to its last 2000 lines a few
  minutes after start. A main thread stuck for 2 seconds or more is noted in
  `stalls.log` with what the kernel says it waits on (no sampling: a
  debugger attached to the app is not safe there).
- **Settings → Logs** shows where they are, opens each log, and **Save
  Logs…** zips them with the crash notes and the last hour of the app's own
  log for a bug report. Home folder and user names are replaced unless you
  turn on **Include names and paths when saving**. **Report on GitHub…** opens
  a new issue.
- **Updates** on the same tab: from GitHub (the default) or **your
  organisation's mirror** (an `https://` or `s3://` address, written to
  `~/.config/ghostty-dock/update.conf`). **Save & Check** checks at once. If
  IT has set `/Library/Application Support/Ghostty Dock/update.conf`, that
  wins and is shown read-only.

## When it crashes

Every crash is written down, and the next launch shows it:

- macOS writes a crash report for Ghostty Dock (and for a tab's holder,
  `ghostty-dock-hold`, whose crash closes that tab) in
  `~/Library/Logs/DiagnosticReports`, with the crashed thread's stack. An
  uncaught exception's reason and stack are also written as it happens, to
  `~/.local/state/ghostty-dock/exception.txt`.
- A few seconds after the next launch, Ghostty Dock finds the reports newer
  than the last one it showed, adds each, readable, to
  `~/.local/state/ghostty-dock/crashes.log`, and opens a **Ghostty Dock
  crashed** window with the newest: what happened, the version and the
  stack. **Copy Report** puts it on the clipboard to send; **Report on
  GitHub…** opens a new issue with it filled in; **Show in Finder** shows the
  macOS report.

`bash tests/crash-report-test.sh` checks the reader against made-up reports.

On Linux, systemd-coredump keeps the crashes (install `systemd-coredump`;
Ubuntu's default, apport, is not read). Three seconds after launch Ghostty
Dock asks `coredumpctl` for crashes of itself and of a tab's holder since
the last one shown (not stock Ghostty's), adds each, with the crashed
thread's stack from `coredumpctl info`, to `crashes.log`, and opens the
**Ghostty Dock crashed** window: **Copy Report**, **Show in Files**, and
**Report on GitHub…** only once Settings → Automation names an issue page
(none by default: the upstream repository takes no issues). The reader is
tested against `tests/crash-report/linux` (a stand-in `coredumpctl` and its
JSON) by `tests/linux/assorted-test.sh`, and in the dock's Zig tests.

## If it goes wrong: undo

    scripts/undo.sh --list           # what it would reopen
    scripts/undo.sh                  # do it

Reopens every Claude Code session that the move or restart scripts stopped,
each in its own stock Ghostty app with `claude --resume <id>` and its original
flags. Running sessions are left alone. It also brings Ghostty back to the Dock
and Cmd-Tab, restores the Finder Quick Actions, and makes `ghostty-dock-open`
use stock Ghostty again. `--sessions-only` skips those settings.

Sessions come from `~/.local/state/ghostty-dock/sessions-snapshot.tsv`, written
before anything is stopped, and from the scripts' logs. Pass session ids to
reopen specific ones.

`./install.sh --uninstall` removes everything.

## Do not

Quit Ghostty Dock while sessions run in tabs opened before Keep tabs running
was on: that ends them (held tabs carry on). Use `scripts/restart-dock.sh`,
which waits until they are quiet and resumes them.

## Contributors

- [@harbzar](https://github.com/harbzar) (JP Mario Harber): found and fixed
  the installer bug that broke every release install and update from 1.0.422
  to 1.0.436 (PR #10).
