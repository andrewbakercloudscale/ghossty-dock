# Ghostty Dock on Linux: architecture

The GTK port is Ghostty v1.4.0 (Zig 0.17) + the Mac patch + the GTK code in
`vendor/ghostty/src/apprt/gtk/` (branch `main`, feature work from branch
`core`). This page is the map for feature packages.

Zig 0.17 moved files, clocks, processes and the environment behind
`std.Io`; the dock reaches them through `dock/sys.zig`, whose `io()` is
Ghostty's global `Io` in the app (set in `App.init`) and `std.testing.io`
in tests.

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
| `dock/hold.zig` | Keep tabs running (DockHold.swift), pure part: `wrapExec` (called from `termio/Exec.zig` on Linux) takes `GHOSTTY_DOCK_HOLD_WRAP` / `GHOSTTY_DOCK_HOLD_ATTACH` out of the environment and puts `ghostty-dock-hold new [--shell <sh>] --` (or `attach <name>`) in front of Ghostty's own argv, so shell integration survives; `parseList` reads `ghostty-dock-hold list`. |
| `dock/theme.zig` | The 43 themes in three groups, theme files, the sidebar colours and CSS for a theme, the config's `theme` (light/dark), `theme.conf`, Claude Code's light/dark. |
| `dock/options.zig` | `~/.config/claude-panel/options` (permissions skipped, keep awake, Remote Control mode). |
| `dock/updates.zig` | The build stamp (`version.env`), `update.sh --check` output, the update log, the daily check. |
| `dock/autostart.zig`, `dock/shortcuts.zig` | The XDG autostart entry (open at login); what Settings → Shortcuts calls each window action, and your own keys (DockShortcutBindings): `dock.shortcuts` (action id → accelerator, "" none), a key another shortcut had moves, `refusal` (needs Ctrl/Alt/Super; no terminal Ctrl+letter, no Ghostty copy/paste/tab keys, Alt+1–9 fixed), export/import. |
| `dock/logs.zig` | Settings → Logs (DockLogsSettings): which files Save Logs takes, `scrub` (home → `~`, user name → `user`, wherever they appear, as the Mac's), `dropHostnames` (journalctl's host name field out of app.log), a stored-zip writer, update.conf's `url` (`confUrl`, `setUrl`, `validUrl`; managed file `/etc/ghostty-dock/update.conf`). |
| `dock/rows.zig` | (rows) Answer buttons and the keys they type (Return allows, Escape denies, down arrows + Return picks a choice; only for the same `since`), step-in widths, ring looks, the header title, undocked sessions, the resume argv. |
| `dock/resume.zig` | Port of Sources/DockCore/Resume.swift: claude's flags with `--resume <id>` (shared API with `restore`), `/proc/<pid>/cmdline` split. |
| `dock/prompts.zig` | (rows) View Prompts: the prompts you typed, from a transcript (DockPrompts.swift); `parseFile` reads it a line at a time (`dock_rows.zig` on a worker thread). |
| `dock/usage_look.zig` | The Usage pane's look (always `.theme`, as the Mac's: the sidebar theme's colours from `dock_theme.currentColours()`, else Dark or Light by the app's own; the header button is `dock_theme.toggleDark`, the whole app light or dark): the palettes, each card's Adwaita icon and colour by title, the pane's generated CSS (`class/dock_usage.zig` loads it above dock.css and reapplies it each second, so the pane follows Settings → Theme and Appearance). |
| `dock/num.zig` | Whole numbers from JSON floats (`toInt`, `count`): every float read from a file, curl or a request goes through it, never a bare `@intFromFloat`. |

GTK classes (`class/`):

| File | What it does |
| --- | --- |
| `dock_state.zig` | App-wide singleton `DockState.get()`: paths, settings, session store, seen, the sessions-dir `Gio.FileMonitor` (80 ms debounce), the 1 s tick (relative times; reload every 2 s as a safety net; registry ticks), saving settings/seen (debounced), the CSS, window-action accelerators, the debug files. `DockState.shutdown()` (from `Application.deinit`) stops the monitor, its handler and the timers, writes pending saves and frees it. |
| `dock_sidebar.zig` + `ui/1.5/dock-sidebar.blp` | One per window, left of the tabs in a `Gtk.Paned` (`window.blp`: `dock_paned`, `dock_sidebar`). Header ("N Sessions", header buttons), counters (click to filter, click again for all; a header button's hint replaces them while pointed at), the `Gtk.ListView`, the footer. Width saved as `dock.sidebarWidth`, 240 to 520. |
| `dock_item.zig` | `DockItem`, one per tab page (weak ref to the `Adw.TabPage`), holding a `Row` (name, key, status, since, status text, prompt, session, surfaces, selected, pinned, tag) and its rank. Signal `changed`. |
| `dock_row.zig` + `ui/1.5/dock-row.blp` | The row widget: status icon and colour, name, status text, waiting prompt, and the slots registry parts go in. Right-click opens the row menu. |
| `dock_registry.zig` | The extension registry (below). |
| `dock_extensions.zig` | The one registration file: one line per feature package. |
| `dock_settings.zig` | The Settings window (`Adw.PreferencesWindow`, one page per registered settings page: Sidebar 10, Theme 20 (with Appearance: As the theme is, Light, Dark, Follow the system; `dock.appearance`, `dock.theme.light`, `dock.theme.dark`), Alerts 30, Bell 35 (`notify.page`), Shortcuts 40, Usage 45 (`usage.page`), App 50, Automation 60 (`assorted.automation`), Viewer & Browser 60 (`viewer.page`), Logs 80 (`settings.logs`), About 90; a setting lives on one page only, so cost, personal and compact register no page of their own: their switches are on Sidebar and Notifications, as on the Mac), the ⚙ header button, `app.dock-settings "<page>"`, `app.dock-setting "<name>\t<value>"` (sets a setting through its widget), `app.dock-jump` (the GNOME ⌃⌥J), Ctrl+, (Ghostty's `open_config`, redirected in `application.zig`), hiding Ghostty's tab bar while the sidebar shows (`window.zig` asks `hidesTabBar`). Shortcuts: a recorder per window action (`app.dock-setting "shortcut.<id>\t<accel|none|default>"`, `"shortcuts.resetAll\t1"`); `DockState.applyShortcuts` gives Ghostty back the keys the dock let go of and installs yours. |
| `dock_logs.zig` | Settings → Logs (order 80): where the logs are, open each (`app.dock-view`, else xdg-open), Save Logs… (`app.dock-save-logs "<zip>"`; the journal through `journalctl`, or `$GHOSTTY_DOCK_JOURNALCTL`), Report on GitHub… only with `dock.crash.reportURL`; Updates: GitHub or a mirror in `~/.config/ghostty-dock/update.conf` (`DOCK_USER_CONF`), Save & Check; `/etc/ghostty-dock/update.conf` (`DOCK_MANAGED_CONF`) wins, read-only (`app.dock-setting "updates.url\t<url|github>"`). |
| `dock_theme.zig` | Settings → Theme; `apply` writes `<state>/theme.conf` and reloads the config; `loadConfig` (used by `application.zig` in place of `Config.load`) reads `theme.conf` last; the sidebar's theme stylesheet. |
| `dock_about.zig` | Settings → About, the version from `<prefix>/share/ghostty-dock/version.env` (`scripts/linux/stamp-version.sh`, run by `dock-build.sh`), the update check (`update.sh --check` 5 s after launch, then daily), the update banner (a footer section moved to the top of the sidebar). |
| `dock_core.zig` | The core's own registrations: row ✕, header +, Mark as Read / Unread, Close Tab, `win.dock-next-waiting` (Ctrl+Alt+J, every window's rows), the session keys (Alt+1–8 and Alt+9, Ctrl+Tab and Ctrl+Shift+Tab by the sidebar's order, by tab order with it hidden; Ctrl+Shift+S shows or hides the sidebar). Read it as the worked example. |
| `dock_status.zig` | (status) What the hook's files miss (`DockState.fixes`, `session.Fixes`; pure half `dock/status.zig`): Esc or an API error ends a turn with no Stop hook (transcript), a question answered whose hook was cancelled, a screen with no sign of work for three checks, a done session working again on screen, subagents at work, a tab with no session showing Claude's "Do you trust this folder?" (`trusting`, by surface: the row is waiting, named for its folder). Writes the row file of a resuming tab whose start hook was cut off (20 s). Optimise for Memory Use: parks a session idle 30 min (`ghostty-dock-hold park`, `DockState.parked`); `GHOSTTY_DOCK_PARK_SECS` for tests. `tests/linux/status-test.sh` (trust rows: `sidebar2-test.sh`). |
| `dock_hold.zig` | Keep tabs running, GTK part: `prepareEnv` (from `surface.zig`'s env builder) asks for the holder beside the app (or `$GHOSTTY_DOCK_HOLD_BIN`) while `dock.holdSessions` is on; the app's first terminal reattaches the oldest holder the last app left detached and opens a tab running `ghostty-dock-hold attach <name>` for each other one; `quitting()` (from `Application.quitNow`) writes `hold/quitting`. The holder itself (repo `hold/`, built by `dock-build.sh` into `zig-out/bin`) owns the pty, the 0600 socket, `hold/<name>.surface` and the 4 MB replay. Test: `tests/linux/hold-test.sh`. |
| `dock_personal.zig` (+ pure `dock/personal.zig`, `dock/clash.zig`) | The personal package (DockTint, DockOrdering, DockClash): Rename…, Pin, Colour (🎨 header button, Colour… picker, Colourise submenu), row and terminal tint (`dock.colourStrength`, `<state>/backgrounds/<sid>`), ⋮⋮ drag and Move Up / Down (`dock.order` manual, `dock.manualOrder`; in that order no row moves by itself: a row first seen is written into it where it appears, a tab keeps its place when its key changes, and its name and colour go with it only from a shell or within one folder), group headings and folds (`dock.collapsed`, `dock.groupNames`), Child Terminal Here…, New Session in a Worktree…, the "Same folder as …" clash warning. Per-row data lives in `dock.rowMeta`. Debug dump: `GHOSTTY_DOCK_DEBUG_PERSONAL`. Tests: `tests/linux/personal-test.sh`, `tests/linux/sidebar2-test.sh`. |
| `dock_rows.zig` | (rows) Allow/Deny and choices under a waiting row, ↻ Restart, Undock, the Undocked footer with Dock, the rings and stepping in, double-click on the sidebar's edge, "16" when narrow, View Prompts. App actions `app.dock-answer`, `app.dock-restart-session`, `app.dock-undock-session` (surface id), `app.dock-dock-session` (session id or claude pid); `scripts/move-to-dock.sh` on Linux calls them over D-Bus (`gapplication action`). The header buttons never squash: with every package merged they need about 365 px, so that is the sidebar's real minimum, where a double-click on the edge lands and what is saved. |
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
   or idle, and `DockState.fixes` correcting the hook's word: see "Status
   corrections" below). No file: a parked tab (`DockState.parked`) is still
   its session's row, idle; a tab opened with `claude --resume <id>`
   (`Surface.getResumedSession`) is keyed by that session for its first
   two minutes (`starting`); else status `shell`.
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

### Status corrections

The hook's word is not always right: Claude Code runs no Stop hook after
Esc or an API error, cancels hooks it gives up on, and a blocking Stop hook
sends Claude back to work with no new hook. `class/dock_status.zig` keeps
`DockState.fixes` (session ids), as DockSessions does on the Mac:
`interrupted` (a busy session whose transcript's last entry is the turn's
end marker or "[Request interrupted by user…]", or whose screen has shown
no sign of work for three 3 s checks with its transcript unchanged for
10 s), `answered` (a waiting session whose conversation went on),
`resumed` (a done one whose screen shows Claude working), `with_agents`
(subagents at work), `trusting` (terminals, not sessions: Claude's first-run
"Do you trust this folder?" before its start hook ran). `session.fixedStatus` applies them in the Mac's
order. A row is `selected` when it is its window's selected tab, and
`on_screen` when that window is also active: notifications and the raise
go by `on_screen`, as the Mac's `selected` (key window only).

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
badges), `tick` (every N seconds, app-wide), `arranger` (after the sort,
before the list: permutes `order`, hides via `shown`, sets a row's `group`,
`stub`, `parent`, `more_below`; `done` runs once the rows are in the list).
A `menuItem` with `choices`/`choose` is a submenu.

A `windowAction` accelerator wins over a Ghostty menu accelerator on the
same keys: `DockState` takes the keys off the other action at startup and
again after each config reload (Ctrl+Shift+O is the Overview, not Ghostty's
split-right). Keybinds Ghostty handles inside the terminal without a menu
accelerator (e.g. select_all on Ctrl+Shift+A) are already behind app
accelerators. App accelerators run before the terminal sees the key, so a
dock shortcut never uses a key terminal programs need (Ctrl+letter, as
Ctrl+P is previous-history in shells, up in vim and Claude Code): Find is
Ctrl+Shift+P. Settings → Shortcuts lists the Ghostty defaults the dock took
(`dock/shortcuts.zig` `displaced`): select_all, the inspector, split
right/down, the command palette, and goto_tab / next_tab while the sidebar
shows.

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
| `GHOSTTY_DOCK_DEBUG_DUMP=<file>` | After each refresh (50 ms debounce), writes the sidebars as shown: `{"windows":[{"title","visible","filter","counts","selected_position","shown","scroll","scroll_max","rows":[{"name","key","status","text","prompt","title","selected","shown","tab","surfaces"}]}]}` (`scroll`: the list's scroll position in pixels). |
| `GHOSTTY_DOCK_STATE=<dir>` | State dir in place of `~/.local/state/ghostty-dock`. |
| `GHOSTTY_DOCK_DEBUG_API=<file>` | Appends `<action>\t<parameter>` for each app action the API activates (api package). |
| `GHOSTTY_DOCK_DEBUG_COST=<file>` | After each cost pass, writes the figures, the lines shown and the alerts sent as JSON (cost package). |
| `GHOSTTY_DOCK_COST_EVERY=<seconds>` | Seconds between cost passes (default 15; cost-test.sh uses 2). |
| `GHOSTTY_DOCK_DEBUG_AGENTS=<file>` | Writes the Agents window as JSON (`open`, `page`, `running`, `activity`, `setup`, `find`) whenever it changes (agents package). |
| `GHOSTTY_DOCK_CATALOG=<file>` | The `catalog.json.deflate` the catalog.zig test loads (dock-test.sh sets it; the app looks in `<prefix>/share/ghostty-dock/agent-catalog`, then the XDG data dirs). |
| `GHOSTTY_DOCK_DEBUG_SETTINGS=<file>` | The Settings window (open, page, pages), whether Ghostty's tab bar is hidden, the theme (selected, config, sidebar, base colour, appearance, light, dark, app_dark), the shortcuts in effect (`shortcuts`: id → accelerators, `shortcut_note`), Logs (`logs`: status, saved, opened, include_private, report, managed, mirror, update_note, source) and the update check (version, state, latest, banner) as JSON. |
| `GHOSTTY_DOCK_UPDATE_SCRIPT=<file>`, `GHOSTTY_DOCK_UPDATE_DELAY=<s>` | Runs that script in place of `update.sh` for the update check; the first check's delay (default 5). |
| `GHOSTTY_DOCK_DEBUG_ACTIONS=<file or folder>` | A folder: each `*.act` file in it (`action<TAB>param`) is activated, then deleted (assorted package, every 0.3 s). A file: (restore) each second, lines `<app action> [<string parameter>]` in the file are activated on the application, then the file is removed: headless tests reach `app.dock-*` actions without D-Bus (a `--gtk-single-instance=false` app owns no bus name). Also adds `app.dock-debug-fail <surface>`, which puts a terminal in Ghostty's error state. |
| `<dump>.restore` | (restore) With the dump on, what the restore banner and Restart show: `{restored, missing, stale, waiting, clean, wait_text, leaving, failed, closed, pending}`. |
| `GHOSTTY_DOCK_RESTORE_CHECK_SECS=<n>` | (restore) Seconds before a reopened session is checked (20). |
| `GHOSTTY_DOCK_NO_RESTORE=1` | (restore) No reopening from layout.json at launch (a restart's layout-restart.json still is). `tests/linux/lib.sh` sets it unless the test sets `DOCK_RESTORE=1`, so tests that relaunch the app do not get the last run's tabs back. |
| `GHOSTTY_DOCK_DEBUG_ROWS=<file>` | (rows) Every second: `title`, `edge` (the sidebar's edge x, y, width), `row` (name, X-window x y w h, CSS classes), `button` (kind, label, x y w h, sensitive), `undocked` and `counter` (the header's undocked count) lines, tab-separated, for clicking real buttons with xdotool (`tests/linux/rows-test.sh`). |

`tests/linux/core-test.sh` shows the pattern: launch with `lib.sh`, read real
surface ids from the surfaces file, write `srf-<id>.json` with
`dock_fake_session`, check the dump with `jq`, take screenshots.
`tests/linux/stress-test.sh` opens and closes tabs fast while session files
churn, then closes the last tab and checks the app quits cleanly.

## The `ghostty-dock` command (package `api`)

`class/dock_api.zig` is DockAPI.swift: the app watches `<state>/api` (0700,
a `Gio.FileMonitor` plus a 1 s sweep from a registry tick) for
`req-<id>.json` (the CLI writes `.req-<id>.json`, then renames it), deletes
it and answers `res-<id>.json` (written as `.res-<id>.json`, 0600, then
renamed); answers nobody collected go after a minute. `bin/ghostty-dock`
runs unchanged on Linux except `open` (a request, not the AppleScript
opener) and fallbacks for a missing `uuidgen` / `column`.

| Op | What it does |
| --- | --- |
| `list` | Every window's rows as the Mac writes them: `name`, `status`, `folder`, `selected`, `session_id`, `prompt`, `branch` (`.git/HEAD`), `ports` (TCP listeners under `claude_pid`, from `/proc`), `cost` and `context` (the transcript, priced as DockCost), `pr` (the branch's pull request number, from the cost package's `gh` lookup), plus `surface`. `selected` is true for one row: the selected tab of the window last active. |
| `focus` | `target`: session id, exact name, folder, then name prefix (`dock/api.zig` `find`); `--next`: the next waiting row after the selected one, else the next finished one. Selects the tab and presents its window. |
| `send` / `keys` / `read` | Paste text (+ Enter); named keys (`enter esc tab backspace up down left right space delete home end pageup pagedown ctrl-<letter>`); the visible screen or `scrollback`, `lines` = last N non-blank-footed lines. `wait` is the CLI polling `read`. |
| `notify` | Activates `app.dock-notify` `{"title","body","surface","urgent"}`; with no owner, a plain GNotification. |
| `view` / `url` / `browser` | Activate `app.dock-view` / `app.dock-browse` with `<surface>\t<path or url>[\thidden]` (beside the caller's terminal, the CLI's `GHOSTTY_DOCK_SURFACE`; the bare payload with none): `view --hidden` loads without showing, `url` takes http(s) only, `browser` readies the pane beside the tab (hidden unless `--show`). The CLI's `browser` does not wait for a debugging port on Linux: the WebKit pane has none, and the dock-browser tools start their own Chromium on 9223 (`docs/linux-viewer.md`). "not in this build" when no package owns them. |
| `open` | `{"cwd","command","name","window"}`: a new tab (or window) in `cwd` running `command` (closes when it ends) titled `name`; answers the new terminal's id. The same as `app.dock-open`, which this package registers. |

`list` and `focus` copy their rows on the main thread and answer from a
worker thread (one at a time): branch, ports and cost read `.git`, `/proc`
and transcripts of hundreds of MB, which the main loop never waits for.
Transcript paths are remembered between requests; the meter reads each one
in 1 MB chunks from where it last stopped.

Pure parts: `dock/api.zig` (file names, matching, `--next`, keys, last
lines, row JSON, open/notify parameters) and `dock/api_facts.zig` (branch,
ports, cost). `GHOSTTY_DOCK_DEBUG_API=<file>` appends `<action>\t<param>`
for each action the API activates. Test: `tests/linux/api-test.sh`.

## Cost, the git line and spend alerts (package `cost`)

`class/dock_cost.zig` is DockCost.swift, DockBudget.swift and the row line of
DockWorkspace.swift. Each row's status line ends with `168k ctx · $3.02`
(the $ only with `dock.showCost`; subagents included), and a line under the
row shows branch, PR and ports (`feat ↑1 ●1 · #42 · :38123`). The row menu
gets "Open Pull Request #N" and "Open localhost:PORT"; its settings (show
cost, git line, Spend) are on Settings → Sidebar and → Notifications
(`dock_settings.zig`). Alerts (warning, cap, today) go through
`app.dock-notify`; the cap presses Escape in the running session's surface.

A 1 s registry tick starts a pass every 15 s (or at once when a session
opens). Transcripts and `/proc` are read on a worker thread; git and gh run
as async `Gio.Subprocess`, killed after 10 s, one per folder at a time, a PR
lookup at most every 2 minutes per folder and branch. What was read is kept in
`<state>/cost-cache.json` (0600). Pure parts: `dock/cost.zig` (prices, the
incremental transcript `Meter`, `Budget` alert rules) and
`dock/cost_workspace.zig` (git/gh output, ports from `/proc`).
`dock/api_facts.zig` prices transcripts through `dock/cost.zig`. Test:
`tests/linux/cost-test.sh` (fixtures in `tests/linux/fixtures/cost`).

## The Agents window (package `agents`)

`class/dock_agents.zig` is DockAgents*.swift: a header button (mauve, green
with a count while subagents run; a 1 s registry tick counts them),
`win.dock-agents` on Ctrl+Shift+A and `app.dock-agents` `<page>`
(`activity`, `setup`, `find`). Three pages, Ctrl+1..3:

- Activity: tiles, the Spend line, agents used today, background
  `claude -p` runs and each session's subagents (Live / Today / All),
  rebuilt on a worker thread; a click goes to the session's tab.
- Set Up (`class/dock_agents_setup.zig`): user, project, plugin and
  built-in agent definitions, with an editor (Ctrl+S saves).
- Find Agents (`class/dock_agents_find.zig`): the shipped catalogue
  (`Resources/agent-catalog`, copied to `zig-out/share/ghostty-dock` by
  dock-build.sh), search, Space ticks, Return installs into the selected
  session's project; installs are recorded in `<state>/added-agents.json`
  (0600). "Start a Session as It" uses `app.dock-open`.

Pure parts: `dock/agents.zig` (transcripts, meta files, the Activity model;
prices through `dock/cost.zig`) and `dock/catalog.zig` (definitions, the
catalogue, install ledger). Test: `tests/linux/agents-test.sh`.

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

## notify (notifications, the bell, the badge, raising the window)

`dock/notify.zig` (pure: the 🔔 list, which status change does what,
raise timing, Mute in `dock.rowMeta`, button targets) and
`class/dock_notify.zig` (GTK). A listener turns transitions into:

- a `GNotification` per session (id `ghostty-dock-<key>`, titled with the
  row's name), unless you are looking at it (a window of the app active and
  that tab selected). Waiting ones carry Allow/Deny or up to 4 choices,
  each activating `app.dock-answer "<surface>\t<choice>\t<since>"`; the
  default action is `app.dock-focus "<surface>"`. Withdrawn once the row
  stops waiting. Settings `dock.notifyWaiting` / `dock.notifyFinished`.
- a line in the 🔔 (`<state>/notices.json`, 0600, `dock.bell.*`), muted or not.
- the Ubuntu Dock badge: `com.canonical.Unity.LauncherEntry.Update` with
  `application://<app id>.desktop` and the count needing you (`dock.dockBadge`).
- a raise (from another app only): waits while a session runs
  (`dock.raiseWhenAllQuiet`) and for 10 s without input
  (`org.gnome.Mutter.IdleMonitor.GetIdletime`, else libXss on X11, else no
  wait), then a heads-up notification (Show now / Not now,
  `app.dock-raise "now|skip"`) for 3 s (input meanwhile puts it off), then
  `present()` with a 1.4 s fade in.

App actions it owns: `app.dock-focus`, `app.dock-notify` (JSON
`{"title","body","surface"}`), `app.dock-next-waiting` (any window: needs
you, then finished), `app.dock-jump-hotkey` (the same, only if
`dock.jumpHotKey`: what the GNOME shortcut should run, e.g.
`gapplication action consulting.cloudscale.ghosttydock dock-jump-hotkey`),
`app.dock-bell` (open the 🔔 list), `app.dock-raise`. Settings page id
`notify.page` (Bell; the alert switches are on Settings → Notifications). Mute Notifications (row menu ids `notify.mute` /
`notify.unmute`, `dock.rowMeta.<key>.muted`) belongs to notify, not meta.
Once cost is merged, a finished notification, its 🔔 line and the raise
heads-up add " · $1.23 so far" (`dock_cost.dollarsOf`, as on the Mac).
Debug: `GHOSTTY_DOCK_DEBUG_NOTIFY=<file>` appends one JSON
line per thing done. Test: `tests/linux/notify-test.sh` (fake
notification server + idle monitor in `tests/linux/fake-notifyd.py`,
`dbus-monitor` for the badge, `focus-thief.py` as "another app").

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
  resumed session is checked after 20 s (one whose tab you closed after it
  started, by `history.json`'s closedAt, is dropped: neither opened again
  nor listed), opened once more, and then listed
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

