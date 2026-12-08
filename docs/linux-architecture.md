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
| `dock/rows.zig` | (rows) Answer buttons and the keys they type (Return allows, Escape denies, down arrows + Return picks a choice; only for the same `since`), step-in widths, ring looks, the header title, undocked sessions, the resume argv. |
| `dock/resume.zig` | Port of Sources/DockCore/Resume.swift: claude's flags with `--resume <id>` (shared API with `restore`), `/proc/<pid>/cmdline` split. |
| `dock/prompts.zig` | (rows) View Prompts: the prompts you typed, from a transcript (DockPrompts.swift). |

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
| `dock_rows.zig` | (rows) Allow/Deny and choices under a waiting row, ↻ Restart, Undock, the Undocked footer with Dock, the rings and stepping in, double-click on the sidebar's edge, "16" when narrow, View Prompts. App actions `app.dock-answer`, `app.dock-restart-session`, `app.dock-undock-session` (surface id), `app.dock-dock-session` (session id or claude pid); `scripts/move-to-dock.sh` on Linux calls them over D-Bus (`gapplication action`). |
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

Rows line up: the status icon sits in a fixed 18 px box. A running row
steps in 20 px (28 when selected), the selected row 14 px otherwise (README
"Busy rows step in"; the 14/28 and the rings come with the `rows` package).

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
| `GHOSTTY_DOCK_DEBUG_ROWS=<file>` | (rows) Every second: `title`, `edge` (the sidebar's edge x, y, width), `row` (name, X-window x y w h, CSS classes), `button` (kind, label, x y w h, sensitive) and `undocked` lines, tab-separated, for clicking real buttons with xdotool (`tests/linux/rows-test.sh`). |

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
