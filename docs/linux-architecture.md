# Ghostty Dock on Linux: architecture

The GTK port is Ghostty v1.3.1 + the Mac patch + the GTK code in
`vendor/ghostty/src/apprt/gtk/` (branch `main`, feature work from branch
`core`). This page is the map for feature packages.

## Module map

Pure logic (std only, no GTK; tested by `scripts/linux/dock-test.sh` and
reachable from Ghostty's own test root through `src/apprt/gtk.zig`):

| File | What it does |
| --- | --- |
| `dock/paths.zig` | Where things live: `~/.local/state/ghostty-dock` (or `GHOSTTY_DOCK_STATE`), `sessions/`, `api/`, `hold/`, `~/.config/ghostty-dock/settings.json`, `seen.json`. `ensureAll` makes dirs 0700. `browseCommand` finds `ghostty-dock-browse` for `BROWSER`. |
| `dock/session.zig` | One hook file (`srf-<uuid>.json` / `sid-<id>.json`): tolerant `parse`, `Status` (waiting, running, unread = "finished", idle, shell), `Store.read` (mtime cache, skips half-written files, prunes files whose `claude_pid` is dead), `newSurfaceId`. |
| `dock/order.zig` | Port of DockOrdering.swift and the row rules of DockSessions.swift: sort orders, manual moves, grouping, folder names, `cleanTitle`, duplicate-name numbering, counters, the counter filter, `Seen` (finished vs looked-at, Mark as Unread), `bestOf` (most urgent session of a tab's surfaces), `ago`. Golden tests from OrderingTests.swift. |
| `dock/settings.zig` | `settings.json` with every Mac key (`dock.*`) and its Mac default; unknown keys kept; atomic 0600 writes. |
| `dock/registry.zig` | The registry's pure parts: slots, menu sections, `Ordered(T)`, status `transitions`. |

GTK classes (`class/`):

| File | What it does |
| --- | --- |
| `dock_state.zig` | App-wide singleton `DockState.get()`: paths, settings, session store, seen, the sessions-dir `Gio.FileMonitor` (80 ms debounce), the 1 s tick (relative times; reload every 2 s as a safety net; registry ticks), saving settings/seen (debounced), the CSS, window-action accelerators, the debug files. `DockState.shutdown()` (from `Application.deinit`) stops the monitor, its handler and the timers, writes pending saves and frees it. |
| `dock_sidebar.zig` + `ui/1.5/dock-sidebar.blp` | One per window, left of the tabs in a `Gtk.Paned` (`window.blp`: `dock_paned`, `dock_sidebar`). Header ("N Sessions", header buttons), counters (click to filter, click again for all; a header button's hint replaces them while pointed at), the `Gtk.ListView`, the footer. Width saved as `dock.sidebarWidth`, 240 to 520. |
| `dock_item.zig` | `DockItem`, one per tab page (weak ref to the `Adw.TabPage`), holding a `Row` (name, key, status, since, status text, prompt, session, surfaces, selected, pinned, tag) and its rank. Signal `changed`. |
| `dock_row.zig` + `ui/1.5/dock-row.blp` | The row widget: status icon and colour, name, status text, waiting prompt, and the slots registry parts go in. Right-click opens the row menu. |
| `dock_registry.zig` | The extension registry (below). |
| `dock_extensions.zig` | The one registration file: one line per feature package. |
| `dock_core.zig` | The core's own registrations: row ✕, header +, Mark as Read / Unread, Close Tab, `win.dock-next-waiting` (Ctrl+Alt+J). Read it as the worked example. |
| `css/dock.css` | Status colours (Catppuccin: waiting peach, running green, finished blue, idle mauve, shell teal), counters, `dock-hb-<colour>` header-button classes. |

Elsewhere: `class/surface.zig` gives every surface a UUID (`getDockId()`) and
puts `GHOSTTY_DOCK_SURFACE` and `BROWSER` (unless the user has one) in the
shell's environment; `App.zig` sets the app id
`consulting.cloudscale.ghosttydock` (`-debug` in Debug builds), and
`src/build/GhosttyResources.zig` installs the desktop file, D-Bus service,
systemd unit and metainfo under that id, named "Ghostty Dock", so they never
replace stock Ghostty's `com.mitchellh.ghostty` ones (the Dolphin / Nautilus
actions are not installed; the icons keep Ghostty's name);
`src/Surface.zig` opens links with Ctrl+click on Linux (Cmd on the Mac).

`class/window.zig`, closing the last tab: `releaseFocusFromLastPage` drops
the window's focus first when it is inside that page (GTK 4.14 leaks a ref
on the page's bin otherwise, so the Tab and Surface outlive the app and
`App.deinit` crashes), and the empty window closes on idle, after
AdwTabView's detach has finished. `tests/linux/stress-test.sh` guards it.

## Tab to surface to session

On each refresh (idle-coalesced; triggered by tabs added, closed, moved or
selected, a tab's title changing, window focus, the file monitor and the
1 s tick) the sidebar walks
`tab_view.getNthPage(i)`:

1. page → `Tab` (`page.getChild()`) → `tab.getSurfaceTree().iterator()` →
   each `Surface.getDockId()`: the tab's surface ids (splits give several).
2. Each id → `DockState.sessions.get(id)` (from `srf-<id>.json`). The most
   urgent one wins (`order.bestOf`, with `Seen` turning done into finished
   or idle). No file: status `shell`.
3. Name: the session's `name`, else the tab title (cleaned), else the
   folder of the active surface's pwd. Your rename/pin/colour come from
   `dock.rowMeta` by key (`session_id`, or `dir:<pwd>` for a shell).
4. Same names get " (2)" in tab order; rows are ranked by `dock.order`
   (`order.sorted`), filtered by the clicked counter, and the `DockItem`s
   updated in place (items of closed pages are dropped).

The list model is `Gio.ListStore` → `Gtk.SortListModel` (rank) →
`Gtk.FilterListModel` (counter filter) → `Gtk.SingleSelection`. Selecting a
row selects its tab and focuses its terminal; selecting a tab selects its row.
While a refresh changes the models the selection's moves are ignored
(`syncing`) until it is put back on the selected tab: acting on them sent the
TabView back to the previous tab, and a tab just opened lost the selection
and the keyboard focus.

Rows line up: the status icon sits in a fixed 18 px box. Only a running row
steps in (20 px, README "Busy rows step in").

Known limit: each window's sidebar lists that window's tabs only (the Mac
lists every window).

## The extension registry

Everything visible in the sidebar beyond the core list is added through
`class/dock_registry.zig`. A package adds `class/dock_<name>.zig` with

```zig
pub fn register(r: *reg.Registry) void { ... }
```

and uncomments its one line in `class/dock_extensions.zig`. Ids are unique
(`"<package>.<thing>"`); `order` sorts within a kind (then registration
order). Callbacks get a `reg.Context`:

- `ctx.window()`, `ctx.tabView()`, `ctx.state()` (`*DockState`: settings,
  sessions, seen, paths)
- `ctx.items()`: the rows in the order shown (`item.getRow()` for data)
- `ctx.newTab()`, `ctx.closeRow(item)`, `ctx.selectRow(item)`,
  `ctx.refresh()`, `ctx.hint(text)` (null to clear)

Kinds: `rowPart`, `menuItem`, `headerButton`, `footerSection`,
`settingsPage`, `windowAction` (`win.dock-<id>` with accelerators),
`listener` (status transitions after each refresh: notifications, bell,
badges), `tick` (every N seconds, app-wide).

### A row part

Slots: `.leading`, `.badges` (after the name), `.status_line_end`, `.below`
(under the status line), `.trailing_buttons`. Rows are recycled, so `create`
makes a widget per row widget and `update` fills it for whichever item it
shows now; keep `update` cheap.

```zig
r.rowPart(.{
    .id = "cost.badge",
    .slot = .badges,
    .create = struct {
        fn f(_: reg.Context) *gtk.Widget {
            const l = gtk.Label.new("");
            l.as(gtk.Widget).addCssClass("dock-cost");
            return l.as(gtk.Widget);
        }
    }.f,
    .update = struct {
        fn f(w: *gtk.Widget, _: reg.Context, _: *DockItem, row: *const reg.Row) void {
            const l = gobject.ext.cast(gtk.Label, w) orelse return;
            l.setLabel(if (row.session != null) "$1.20" else "");
            w.setVisible(@intFromBool(row.session != null));
        }
    }.f,
});
```

A button in a row finds its row on click with
`ext.getAncestor(DockRow, button.as(gtk.Widget))`, then `row.getItem()` and
`row.context()` (see `dock_core.zig`'s ✕).

### A menu item

Sections, top to bottom: `.session`, `.row`, `.colour`, `.arrange`, `.close`.

```zig
r.menuItem(.{
    .id = "meta.rename",
    .section = .row,
    .label = "Rename…",
    .enabled = struct {
        fn f(_: reg.Context, row: *const reg.Row) bool { return row.key.len > 0; }
    }.f,
    .activate = struct {
        fn f(ctx: reg.Context, item: *DockItem) void {
            _ = item; // open a rename dialog on ctx.window(), save to dock.rowMeta
            ctx.refresh();
        }
    }.f,
});
```

### A header button

```zig
r.headerButton(.{
    .id = "search.open",
    .order = 10,
    .icon_name = "system-search-symbolic",
    .hint = "Search sessions",
    .css_class = "dock-hb-blue",
    .clicked = struct {
        fn f(ctx: reg.Context) void { _ = ctx; }
    }.f,
});
```

The hint replaces the counters line while the pointer is on the button.

### A settings page

The Settings window itself is a feature package (`settings`): it lists
`reg.registry().settings_pages.items()`, calls each `build` once and shows
`title`. Pages read and write `ctx.state.settings` and call
`ctx.state.settingsChanged()` (saves after 300 ms and refreshes every
sidebar).

```zig
r.settingsPage(.{
    .id = "notify.page",
    .order = 30,
    .title = "Notifications",
    .icon_name = "preferences-system-notifications-symbolic",
    .build = struct {
        fn f(ctx: reg.SettingsContext) *gtk.Widget {
            const sw = gtk.Switch.new();
            sw.setActive(@intFromBool(ctx.state.settings.get(.notifyWaiting)));
            // on notify::active: ctx.state.settings.set(.notifyWaiting, v); ctx.state.settingsChanged();
            return sw.as(gtk.Widget);
        }
    }.f,
});
```

## Debug hooks (for tests)

| Variable | Effect |
| --- | --- |
| `GHOSTTY_DOCK_DEBUG_SURFACES=<file>` | After each refresh, writes one line per terminal: `window<TAB>tab<TAB>surface-uuid<TAB>selected`. |
| `GHOSTTY_DOCK_DEBUG_DUMP=<file>` | After each refresh (50 ms debounce), writes the sidebars as shown: `{"windows":[{"title","visible","filter","counts","selected_position","shown","rows":[{"name","key","status","text","prompt","title","selected","shown","tab","surfaces"}]}]}`. |
| `GHOSTTY_DOCK_STATE=<dir>` | State dir in place of `~/.local/state/ghostty-dock`. |
| `GHOSTTY_DOCK_DEBUG_ACTIONS=<file>` | (restore) Each second, lines `<app action> [<string parameter>]` in the file are activated on the application, then the file is removed: headless tests reach `app.dock-*` actions without D-Bus (a `--gtk-single-instance=false` app owns no bus name). Also adds `app.dock-debug-fail <surface>`, which puts a terminal in Ghostty's error state. |
| `<dump>.restore` | (restore) With the dump on, what the restore banner and Restart show: `{restored, missing, stale, waiting, clean, wait_text, leaving, failed, closed, pending}`. |
| `GHOSTTY_DOCK_RESTORE_CHECK_SECS=<n>` | (restore) Seconds before a reopened session is checked (20). |

`tests/linux/core-test.sh` shows the pattern: launch with `lib.sh`, read real
surface ids from the surfaces file, write `srf-<id>.json` with
`dock_fake_session`, check the dump with `jq`, take screenshots.
`tests/linux/stress-test.sh` opens and closes tabs fast while session files
churn, then closes the last tab and checks the app quits cleanly.

## Feature packages: what each adds

Each package works in `vendor/wt/<name>` on `dock/<name>` from `core`, and adds:

- `src/apprt/gtk/class/dock_<name>.zig` with `register` (and its
  line in `dock_extensions.zig`);
- pure logic in `src/apprt/gtk/dock/<name>.zig` with tests, imported from
  `dock/test.zig`;
- UI in `src/apprt/gtk/ui/1.5/dock-<name>*.blp`, listed in
  `build/gresource.zig`; CSS appended to `css/dock.css` under a
  `/* <name> */` heading;
- a headless test `tests/linux/<name>-test.sh` using `lib.sh`.

Planned modules not in the core (each is its package's job): `api`
(control socket and `ghostty-dock` CLI), `cost`/`usage`, `layout`
(restoring windows), `history`, `resume`, `agents` (catalogue), plus
notify, answer, meta (rename/pin/colour), arrange (groups, drag order),
workspace, images, overview, search, settings, theme, viewer, about.

## Restore (package `restore`)

Pure: `dock/resume.zig` (Resume.swift with the ResumeTests goldens; the
script's with_bypass / with_remote / claude_cmd; the shell line a restored
tab runs, under `systemd-inhibit` when CLAUDE_PANEL_CAFFEINATE is on and it
works), `dock/layout.zig` (layout.json, prune, DockSaveSchedule),
`dock/procs.zig` (claude sessions, their argv, folder, start time and
environment from /proc), `dock/restart.zig` (missing-sessions.tsv,
clean-restart.tsv and handover names, the quiet wait, turn_ended, the old
login). GTK: `class/dock_restore.zig`.

- **layout.json** (`<state>`, 0600), written every 10 s when it changed
  (and each minute): `{"version", "saved", "reason", "windows": [{"width",
  "height", "selected", "tabs": [node]}]}`; a node is a terminal `{"s":
  surface, "cwd", "sid", "argv": [claude's own args], "name", "handover"}`
  or a split `{"d": "right"|"down", "ratio", "l", "r"}` (the Mac's keys).
  Not written before the launch's restore ran, during a restart, or with no
  window open (a quit closes them one by one: the last save stays).
- **At launch** (first sidebar refresh): `layout-restart.json` (a restart's,
  under 30 min old, used once) or, with Reopen Sessions on, layout.json.
  Sessions already running elsewhere (/proc: a claude with a terminal on
  that id) or in this app, and sessions whose folder is gone, are dropped
  from their tree; the first window's lone fresh shell tab is closed once
  a restored terminal has started (closing it first left Ghostty with no
  surface, and `quit-after-last-window-closed` quit the app). Each
  resumed session is checked after 20 s, opened once more, and then listed
  in `missing-sessions.tsv` (the banner above the list: "N sessions didn't
  come back", Reopen / Dismiss; plus `app.dock-notify`). A second instance
  of the same binary does not restore.
- **Restart** (header ↻, order 900): asks; waits for no busy session (hook
  running and turn not over, or transcript written in the last 10 s) and
  10 s without typing (Mutter's IdleMonitor when there is one, and key
  presses in the app's windows); ⏳ flashes and the orange line counts down;
  click it for Restart Now / Cancel Restart. Then it writes
  layout-restart.json, ends its claudes (SIGTERM, 3 s), and a detached
  helper ends the app and starts the same binary with the same arguments.
  Clean Restart types the handover prompt into each Claude session, lists
  them in clean-restart.tsv, waits for the files (15 min at most), and the
  new app starts each from its handover. Held tabs (Keep tabs running) are
  the hold package's: a Linux restart restarts every tab.
- **Actions**: `app.dock-resume "<sid>"` (folder and flags from the closed
  tabs, the terminals seen, `resume-index.tsv`, else the transcript's cwd),
  `app.dock-restart "quiet|now|clean|cancel"`, `app.dock-reopen-missing`,
  `app.dock-reopen-closed`, `app.dock-save-layout`; `win.dock-reopen-closed`
  is **Ctrl+Shift+Alt+T**: on Linux Ghostty binds Ctrl+Shift+T to New Tab
  and has no undo of a close (`undo` is unimplemented in GTK), so Reopen
  Closed reopens the last closed tab at once: its sessions resumed with
  their flags, its shells in their folders.
- **A terminal that could not start** (Ghostty's `error` state: no OpenGL
  context): the page says why, Try Again (same command and folder; a
  session already running again only has the dead tab closed) and Close
  Tab; its row shows "didn't start". (No retry on wake yet.)
- **Old login**: when ~/.claude.json's `oauthAccount` changes, sessions
  whose claude started (/proc) before the new `.credentials.json` was
  written are counted ("N sessions still on your old Claude login",
  Resume Them… which activates `app.dock-restart-session` for each, the rows
  package's, 1.5 s apart). The macOS case of a login window that crashed
  or a logout that left tabs in an ended login does not exist on Linux:
  terminals are children of the app, so they end with the graphical
  session (and the hold package's holders are per user, not per login
  window).
- **Stall watch**: the main thread not answering for 2 s is written to
  `stalls.log`; once a minute each thread's state, wait channel and
  syscall (`/proc/self/task`) to `stalls/stall-<epoch>.txt` (Linux has no
  `sample`; no debugger is attached).
- `scripts/restart-dock.sh` on Linux (`$OSTYPE` linux*): finds the app
  through /proc (a `ghostty` under a ghostty-dock folder, or
  `$GHOSTTY_DOCK_APP_BIN`; with `$GHOSTTY_DOCK_STATE` only the app using
  it), waits for quiet unless `--now`, asks the app to save, keeps
  layout.json as layout-restart.json (with the handovers for `--clean`),
  ends the claudes and the app, and starts the same binary again with its
  arguments and environment. `--save`/`--restore`/`--reattach` do nothing
  (the app does it), `--reopen-missing` activates the app's action over
  D-Bus, `--dry-run` lists the sessions.

`tests/linux/restore-test.sh` covers it with a fake `claude`.

