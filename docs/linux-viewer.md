# The file viewer and browser on Linux

The GTK port of DockViewer / DockBrowser (Mac: `DockViewer*.swift`,
`DockBrowser*.swift`). Code: `vendor/ghostty/src/apprt/gtk/dock/viewer.zig`
(pure logic, tested by `scripts/linux/dock-test.sh`),
`class/dock_viewer.zig`, `class/dock_browser.zig`, `class/dock_webkit.zig`
(hand-written WebKitGTK 6.0 declarations: zig-gobject has no WebKit
bindings). Test: `tests/linux/viewer-test.sh`.

## What you get

Each terminal tab gets, the first time either is used, a side panel right of
its terminal: `[handle | viewer | handle | browser]`. Drag a handle to resize
(saved as `viewer.width` / `browser.width`, 320 to 2000).

**Viewer** (WebKitGTK views of `dockview://app/viewer.html#<path>`, the page
in `Resources/viewer`, installed to `share/ghostty-dock/viewer`):

- Markdown rendered (tables, task lists, highlighted code, Mermaid); source
  and text with line numbers and highlighting; images and PDFs as they are;
  a folder as a listing (click an entry to open it). HTML and anything binary
  or over 20 MB go to their usual app.
- A tab per file; reloads when the file changes (`Gio.FileMonitor`, also when
  an editor renames a new file over it), keeping its place.
- The bar: reload, Show in Files (`org.freedesktop.FileManager1.ShowItems`,
  else the folder in its usual app), open in its usual app, × (close it and
  its files). Ctrl+Shift+E hides and shows it (Ghostty's own Ctrl+Shift+E,
  Split Down, is dropped from the defaults on Linux; Split Down stays in the
  terminal's menu).
- Ways in: Ctrl-click a file name in the terminal (relative to the
  terminal's folder; `path:12` scrolls to line 12); right-click → View on
  selected text (a file, a folder, or a web link → the browser);
  `app.dock-view`.
- Only the viewer's own pages may read `dockview://`: a web page in the
  browser gets 403.

**Browser** (one per terminal tab, a WebKitGTK view per page): tabs (+, ×),
back, forward, reload, an address bar (`localhost:3000` is http), × to close
it and its tabs; Ctrl+Shift+B hides and shows it, keeping its pages. Links a
page opens in a new window open as a tab after it; `mailto:` and the like go
to their app only from a click of yours and after an "Open in another app?"
dialog (a page's script alone never starts another app). Right-click → Inspect Element opens WebKit's inspector.

Ctrl-clicking a web link follows Settings → Viewer & Browser (`linkClick`):
ask with a menu, the browser beside the tab, or your usual browser.

## Actions (for other packages and scripts)

| Action | Parameter |
| --- | --- |
| `app.dock-view` | `"<path[:line]>"` or `"<surface-uuid>\t<path[:line]>[\thidden]"`. Relative paths are taken from that terminal's folder. Without a surface: the active window's tab. |
| `app.dock-browse` | `"<url>"` or `"<surface-uuid>\t<url>"`. An empty url just opens the browser (at the last address). |
| `win.dock-viewer-toggle` (Ctrl+Shift+E), `win.dock-browser-toggle` (Ctrl+Shift+B), `win.dock-viewer-view` (right-click → View) | none |

From a shell:

```sh
gdbus call --session --dest consulting.cloudscale.ghosttydock \
  --object-path /consulting/cloudscale/ghosttydock \
  --method org.freedesktop.Application.ActivateAction dock-view "[<'$GHOSTTY_DOCK_SURFACE\tREADME.md:10'>]" '{}'
```

`$BROWSER` in the terminals is `bin/ghostty-dock-browse`: a web page Claude
Code, `gh` or Python opens goes to `app.dock-browse` with the terminal's
`GHOSTTY_DOCK_SURFACE`, so it opens beside that tab. Sign-in pages (OAuth,
device login) and everything with "Open links from sessions in the browser
beside the tab" off (or `GHOSTTY_DOCK_BROWSE=external`) go to `xdg-open`.

## Claude's browser tools (`ghostty-dock-browser-mcp`)

On the Mac the browser beside the tab is Chromium (CEF), and Claude's
`dock-browser` tools drive it over the DevTools protocol on port 9223.
WebKitGTK has no DevTools protocol (its remote inspector speaks WebKit's own
protocol, which chrome-devtools-mcp cannot use), so on Linux:

- `ghostty-dock-browser-mcp` starts a real Chromium the first time a tool
  needs it: `GHOSTTY_DOCK_CHROMIUM`, else `chromium`, `chromium-browser`,
  `google-chrome(-stable)`, `brave-browser`, `microsoft-edge`, with
  `--remote-debugging-port=9223 --remote-debugging-address=127.0.0.1` and a
  profile of its own (`~/.local/state/ghostty-dock/chromium`, 0700; a snap's
  Chromium uses `~/snap/chromium/common/ghostty-dock-browser`).
- Every tool works (pages, clicks, forms, screenshots, console, network,
  performance traces), but in that Chromium's own window, not in the
  browser beside the tab. With no Chromium installed the tools fail with a
  message saying so.

## Debug hook (tests)

`GHOSTTY_DOCK_DEBUG_VIEWER=<file>`: every 300 ms, every side panel's state
as JSON: the viewer's files (path, line, folder, and what each page drew,
read from inside the page: rendered, kind md/code/folder/image, first
heading, tables, task-list items, highlighted tokens, line numbers,
scrollY), whether each pane shows the sandbox notice (`notice`), and the
browser's tabs (url, title, selected) and address.

Under Xvfb in a VM the test sets `WEBKIT_DISABLE_DMABUF_RENDERER=1`, and
`WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS=1` only where Ubuntu's AppArmor
forbids the user namespaces WebKit's sandbox needs; the app itself sets
neither.

## When WebKit's sandbox can't start

WebKit runs its web and D-Bus proxy processes under bubblewrap. On Ubuntu
23.10 and later, AppArmor stops bubblewrap from setting up a user namespace
for apps without a profile, and WebKit then calls `g_error`: the first page
used to take the whole app down, windows and all (the tabs survived in
their holders).

`class/dock_webkit.zig` (`sandboxUsable`) now runs bwrap once, the way
WebKit needs it, before the first web view. If it fails, the viewer and
browser show a notice in place of their pages, with the AppArmor profile
that allows it for this binary, and the app logs a warning. No bwrap at all,
or `WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS` set, is left to WebKit.

The profile (the same shape Ubuntu ships for Epiphany):

```
abi <abi/4.0>,
include <tunables/global>

profile ghostty-dock /path/to/ghostty-dock/bin/ghostty flags=(unconfined) {
  userns,
  include if exists <local/ghostty-dock>
}
```

saved as `/etc/apparmor.d/ghostty-dock` and loaded with
`sudo apparmor_parser -r /etc/apparmor.d/ghostty-dock`, then restart the app.

`tests/linux/sandbox-test.sh` puts a bwrap that fails the same way first on
PATH, so it holds on any machine, including VMs where AppArmor allows it.

## Known limits

- The panel belongs to one terminal tab (as on the Mac); a split tab shares
  one panel.
- Show in Files needs a file manager implementing `FileManager1` (Nautilus,
  Dolphin, Nemo, Caja); otherwise the folder opens in its usual app.
