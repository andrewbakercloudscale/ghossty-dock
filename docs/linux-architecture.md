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
| `dock/hold.zig` | Keep tabs running (DockHold.swift), pure part: `wrapExec` (called from `termio/Exec.zig` on Linux) takes `GHOSTTY_DOCK_HOLD_WRAP` / `GHOSTTY_DOCK_HOLD_ATTACH` out of the environment and puts `ghostty-dock-hold new [--shell <sh>] --` (or `attach <name>`) in front of Ghostty's own argv, so shell integration survives; `parseList` reads `ghostty-dock-hold list`. |
| `dock/theme.zig` | The 43 themes in three groups, theme files, the sidebar colours and CSS for a theme, the config's `theme` (light/dark), `theme.conf`, Claude Code's light/dark. |
| `dock/options.zig` | `~/.config/claude-panel/options` (permissions skipped, keep awake, Remote Control mode). |
| `dock/updates.zig` | The build stamp (`version.env`), `update.sh --check` output, the update log, the daily check. |
| `dock/autostart.zig`, `dock/shortcuts.zig` | The XDG autostart entry (open at login); what Settings → Shortcuts calls each window action. |

GTK classes (`class/`):

| File | What it does |
| --- | --- |
| `dock_state.zig` | App-wide singleton `DockState.get()`: paths, settings, session store, seen, the sessions-dir `Gio.FileMonitor` (80 ms debounce), the 1 s tick (relative times; reload every 2 s as a safety net; registry ticks), saving settings/seen (debounced), the CSS, window-action accelerators, the debug files. `DockState.shutdown()` (from `Application.deinit`) stops the monitor, its handler and the timers, writes pending saves and frees it. |
| `dock_sidebar.zig` + `ui/1.5/dock-sidebar.blp` | One per window, left of the tabs in a `Gtk.Paned` (`window.blp`: `dock_paned`, `dock_sidebar`). Header ("N Sessions", header buttons), counters (click to filter, click again for all; a header button's hint replaces them while pointed at), the `Gtk.ListView`, the footer. Width saved as `dock.sidebarWidth`, 240 to 520. |
| `dock_item.zig` | `DockItem`, one per tab page (weak ref to the `Adw.TabPage`), holding a `Row` (name, key, status, since, status text, prompt, session, surfaces, selected, pinned, tag) and its rank. Signal `changed`. |
| `dock_row.zig` + `ui/1.5/dock-row.blp` | The row widget: status icon and colour, name, status text, waiting prompt, and the slots registry parts go in. Right-click opens the row menu. |
| `dock_registry.zig` | The extension registry (below). |
| `dock_extensions.zig` | The one registration file: one line per feature package. |
| `dock_settings.zig` | The Settings window (`Adw.PreferencesWindow`, one page per registered settings page: Sidebar 10, Theme 20, Notifications 30, Bell 35 (`notify.page`), Shortcuts 40, Usage 45 (`usage.page`), App 50, Automation 60 (`assorted.automation`), Viewer & Browser 60 (`viewer.page`), About 90; a setting lives on one page only, so cost, personal and compact register no page of their own: their switches are on Sidebar and Notifications, as on the Mac), the ⚙ header button, `app.dock-settings "<page>"`, `app.dock-setting "<name>\t<value>"` (sets a setting through its widget), `app.dock-jump` (the GNOME ⌃⌥J), Ctrl+, (Ghostty's `open_config`, redirected in `application.zig`), hiding Ghostty's tab bar while the sidebar shows (`window.zig` asks `hidesTabBar`). |
| `dock_theme.zig` | Settings → Theme; `apply` writes `<state>/theme.conf` and reloads the config; `loadConfig` (used by `application.zig` in place of `Config.load`) reads `theme.conf` last; the sidebar's theme stylesheet. |
| `dock_about.zig` | Settings → About, the version from `<prefix>/share/ghostty-dock/version.env` (`scripts/linux/stamp-version.sh`, run by `dock-build.sh`), the update check (`update.sh --check` 5 s after launch, then daily), the update banner (a footer section moved to the top of the sidebar). |
| `dock_core.zig` | The core's own registrations: row ✕, header +, Mark as Read / Unread, Close Tab, `win.dock-next-waiting` (Ctrl+Alt+J). Read it as the worked example. |
| `dock_hold.zig` | Keep tabs running, GTK part: `prepareEnv` (from `surface.zig`'s env builder) asks for the holder beside the app (or `$GHOSTTY_DOCK_HOLD_BIN`) while `dock.holdSessions` is on; the app's first terminal reattaches the oldest holder the last app left detached and opens a tab running `ghostty-dock-hold attach <name>` for each other one; `quitting()` (from `Application.quitNow`) writes `hold/quitting`. The holder itself (repo `hold/`, built by `dock-build.sh` into `zig-out/bin`) owns the pty, the 0600 socket, `hold/<name>.surface` and the 4 MB replay. Test: `tests/linux/hold-test.sh`. |
| `dock_personal.zig` (+ pure `dock/personal.zig`, `dock/clash.zig`) | The personal package (DockTint, DockOrdering, DockClash): Rename…, Pin, Colour (🎨 header button, Colour… picker, Colourise submenu), row and terminal tint (`dock.colourStrength`, `<state>/backgrounds/<sid>`), ⋮⋮ drag and Move Up / Down (`dock.order` manual, `dock.manualOrder`), group headings and folds (`dock.collapsed`, `dock.groupNames`), Child Terminal Here…, New Session in a Worktree…, the "Same folder as …" clash warning. Per-row data lives in `dock.rowMeta`. Debug dump: `GHOSTTY_DOCK_DEBUG_PERSONAL`. Test: `tests/linux/personal-test.sh`. |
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
badges), `tick` (every N seconds, app-wide), `arranger` (after the sort,
before the list: permutes `order`, hides via `shown`, sets a row's `group`,
`stub`, `parent`, `more_below`; `done` runs once the rows are in the list).
A `menuItem` with `choices`/`choose` is a submenu.

A `windowAction` accelerator wins over a Ghostty menu accelerator on the
same keys: `DockState` takes the keys off the other action at startup and
again after each config reload (Ctrl+Shift+O is the Overview, not Ghostty's
split-right). Keybinds Ghostty handles inside the terminal without a menu
accelerator (e.g. select_all on Ctrl+Shift+A) are already behind app
accelerators.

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
| `GHOSTTY_DOCK_DEBUG_API=<file>` | Appends `<action>\t<parameter>` for each app action the API activates (api package). |
| `GHOSTTY_DOCK_DEBUG_COST=<file>` | After each cost pass, writes the figures, the lines shown and the alerts sent as JSON (cost package). |
| `GHOSTTY_DOCK_COST_EVERY=<seconds>` | Seconds between cost passes (default 15; cost-test.sh uses 2). |
| `GHOSTTY_DOCK_DEBUG_AGENTS=<file>` | Writes the Agents window as JSON (`open`, `page`, `running`, `activity`, `setup`, `find`) whenever it changes (agents package). |
| `GHOSTTY_DOCK_CATALOG=<file>` | The `catalog.json.deflate` the catalog.zig test loads (dock-test.sh sets it; the app looks in `<prefix>/share/ghostty-dock/agent-catalog`, then the XDG data dirs). |
| `GHOSTTY_DOCK_DEBUG_SETTINGS=<file>` | The Settings window (open, page, pages), whether Ghostty's tab bar is hidden, the theme (selected, config, sidebar, base colour) and the update check (version, state, latest, banner) as JSON. |
| `GHOSTTY_DOCK_UPDATE_SCRIPT=<file>`, `GHOSTTY_DOCK_UPDATE_DELAY=<s>` | Runs that script in place of `update.sh` for the update check; the first check's delay (default 5). |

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
| `list` | Every window's rows as the Mac writes them: `name`, `status`, `folder`, `selected`, `session_id`, `prompt`, `branch` (`.git/HEAD`), `ports` (TCP listeners under `claude_pid`, from `/proc`), `cost` and `context` (the transcript, priced as DockCost), plus `surface`. |
| `focus` | `target`: session id, exact name, folder, then name prefix (`dock/api.zig` `find`); `--next`: the next waiting row after the selected one, else the next finished one. Selects the tab and presents its window. |
| `send` / `keys` / `read` | Paste text (+ Enter); named keys (`enter esc tab backspace up down left right space delete home end pageup pagedown ctrl-<letter>`); the visible screen or `scrollback`, `lines` = last N non-blank-footed lines. `wait` is the CLI polling `read`. |
| `notify` | Activates `app.dock-notify` `{"title","body","surface","urgent"}`; with no owner, a plain GNotification. |
| `view` / `url` / `browser` | Activate `app.dock-view` `<path>` / `app.dock-browse` `<url>` (`about:blank` for `browser --show`); "not in this build" when no package owns them. |
| `open` | `{"cwd","command","name","window"}`: a new tab (or window) in `cwd` running `command` (closes when it ends) titled `name`; answers the new terminal's id. The same as `app.dock-open`, which this package registers. |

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
