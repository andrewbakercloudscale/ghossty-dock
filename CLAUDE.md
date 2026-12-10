# Ghostty Dock: working rules

Ghostty Dock is Ghostty v1.3.1 plus `patches/ghostty-dock.patch` (the Mac app:
Swift/AppKit under `macos/Sources/Features/Dock/` and small cross-platform
Zig changes). The Linux port adds `patches/ghostty-dock-gtk.patch` (GTK,
Zig + zig-gobject + Blueprint), applied on top of the Mac patch.

## Where things run

- Linux work happens in the Ubuntu 24.04 VM `gdock` (OrbStack, arm64).
  The canonical clone is `/home/ross/ghostty-dock` in the VM, which the Mac
  sees as `/Users/ross/OrbStack/gdock/home/ross/ghostty-dock`. Read and edit
  files through the Mac path; run commands in the VM:
  `orb -m gdock bash -lc 'cd ~/ghostty-dock && <command>'`.
- Never build on the shared `/Users/...` mount from inside the VM: Zig's
  cache and `flock` need the VM's own disk.

- The VM has hung several times under load. Wrap every VM command in a
  time limit (`timeout 900 orb -m gdock ...`, and `timeout` around app runs
  inside it), never run gdb/valgrind on the GUI app, and always kill the
  apps and Xvfb a test started. `tests/linux/lib.sh` runs one headless app
  at a time (vendor/.gui.lock).

## vendor/ghostty (not committed to this repo)

- `scripts/linux/setup.sh` makes it: Ghostty v1.3.1, the Mac patch committed
  as branch `dock-base`, then the GTK patch if there is one. Branch `main`
  is the integration branch.
- Never put a tag on a vendor commit: Ghostty's build reads a tag on HEAD as
  a release and panics. Use branches.
- Feature work: one git worktree per package, `vendor/wt/<name>` on branch
  `dock/<name>`, made from `core`:
  `git -C vendor/ghostty worktree add ../wt/<name> -b dock/<name> core`.
  Stay inside your own worktree. Commit there; never commit to `main` (the
  integrator merges, one at a time).
- `scripts/linux/build.sh --save-patch` writes everything past `dock-base`
  (except `macos/`) to `patches/ghostty-dock-gtk.patch`. Only the final step
  saves it; feature agents do not.

## Building and testing

- Build only with `scripts/linux/dock-build.sh <tree> [step args]`. It takes
  `vendor/.build.lock` (one build at a time, which saves RAM and disk),
  shares `vendor/.zig-cache`, and installs to `<tree>/zig-out`. Never call
  `zig build` directly. `DOCK_OPTIMIZE=Debug` builds faster for a quick check.
- Pure dock logic lives in `src/apprt/gtk/dock/*.zig` (no GTK imports) and is
  tested with `scripts/linux/dock-test.sh <tree>` (`zig test` on
  `src/apprt/gtk/dock/test.zig`, under the same lock). Golden inputs come from
  the Swift fixtures in `tests/dock-logic`.
- GUI checks run headless: `tests/linux/lib.sh` (Xvfb + private D-Bus + a
  temp HOME; `dock_fake_session` writes hook files). Screenshots go to
  `build/screenshots/`.
- Shell tests: `bash tests/hook-test.sh`, `tests/rc-titles-test.sh`,
  `tests/screen-gate-test.sh`, `tests/hold-test.sh`, `tests/linux/*.sh`.

## The GTK code

- Classes: `src/apprt/gtk/class/dock_*.zig`; UI: `src/apprt/gtk/ui/1.5/dock-*.blp`,
  each registered in `src/apprt/gtk/build/gresource.zig`.
- Add features through the extension registry (`src/apprt/gtk/dock/registry.zig`
  and `class/dock_registry.zig`): row parts, row context-menu items, header
  buttons, settings pages. Feature packages add `class/dock_<name>.zig` with
  `register(r)` and uncomment their one line in `class/dock_extensions.zig`;
  they rarely edit shared lines in window.zig or the sidebar. Map, API and
  examples: `docs/linux-architecture.md`.
- GUI tests read the sidebar through `GHOSTTY_DOCK_DEBUG_SURFACES=<file>`
  (real surface ids) and `GHOSTTY_DOCK_DEBUG_DUMP=<file>` (rows as JSON);
  see `tests/linux/core-test.sh`.
- Behaviour reference: the matching `macos/Sources/Features/Dock/Dock*.swift`
  in the vendor tree. Port the behaviour, not the AppKit structure.
- App id `consulting.cloudscale.ghosttydock`, so it never merges with stock
  Ghostty over D-Bus. Settings: `~/.config/ghostty-dock/settings.json`.
- Every terminal gets `GHOSTTY_DOCK_SURFACE` (a UUID) and `BROWSER`; the hook
  writes `~/.local/state/ghostty-dock/sessions/srf-<uuid>.json`.
- On Linux the app binary is still named `ghostty`; scripts tell Ghostty Dock
  from stock Ghostty by `/proc/<pid>/exe` lying under a `ghostty-dock` folder.

## Rules

- The Mac app and its tests must not change: no edits under `vendor/ghostty/macos`,
  `Sources/`, `tests/dock-logic`, `tests/DockCoreTests`, or
  `patches/ghostty-dock.patch`. Shared scripts get `uname` branches; the
  Darwin path stays byte-for-byte the same behaviour.
- Upstream (andrewbakercloudscale/ghossty-dock) has no licence: no PRs,
  issues or published builds there. Nobody but the lead pushes, and only to
  the fork RossDG96/ghostty-dock, branch `linux-gtk`, after the user agrees.
- IPC and state files are the user's only: directories 0700, files 0600.
  Quote everything that reaches a shell.
