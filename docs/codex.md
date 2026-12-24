# Codex CLI support: what it would take

Status (December 2026): **partly supported**, steps 1–4 below. Ghostty
Dock is built on Claude Code; a Codex tab now gets live status, Allow and
Deny in the sidebar, the browser beside the tab, the wrong-tab check and
the screen gate, and comes back after a restart. Usage, Remote Control,
notifications and Messages are still Claude-only.

This note says, feature by feature, what Ghostty Dock relies on in Claude
Code, what Codex offers instead, and how far each one has got.

## Why it is feasible now

Codex CLI has Claude-style command hooks: `~/.codex/hooks.json` or
`[[hooks.EVENT]]` tables in `~/.codex/config.toml`, with a `matcher` and
`type = "command"`, and the events `SessionStart`, `UserPromptSubmit`,
`PreToolUse`, `PermissionRequest`, `PostToolUse`, `Stop`, `SubagentStart`,
`SubagentStop`, `PreCompact` and `PostCompact`. New hooks have to be trusted
once in `/hooks`. Its sessions are saved as JSONL rollouts under
`~/.codex/sessions/YYYY/MM/DD/`, `codex resume <id>` reopens one, and
`codex login status` reports the login. So most of the dock's design
carries over; the work is mapping and testing each piece, not inventing it.

## Feature by feature

| Feature | Claude Code today | Codex | Effort |
|---|---|---|---|
| Sidebar status (running, waiting, done) | `ghostty-dock-hook` on 8 events in `~/.claude/settings.json` | Same idea in `~/.codex/hooks.json`. No `Notification`, `StopFailure` or `SessionEnd`: "waiting for you" would come from `PermissionRequest`, and the end of a session from the process exiting | Medium |
| Questions and plan approval badges | `PreToolUse` on `AskUserQuestion` and `ExitPlanMode` | No such tools: `PermissionRequest` is the nearest "needs you" signal | Small |
| Browser beside the tab (dock-browser MCP) | `claude mcp add --scope user` | `codex mcp add`, or `[mcp_servers]` in `config.toml`; same server binary | Small |
| Session note (browser, file viewer) | `SessionStart` hook's `additionalContext` | `SessionStart` hook, or a note in `~/.codex/AGENTS.md` | Small |
| Screen gate, wrong-tab check | `PreToolUse` hooks that deny with a reason | `PreToolUse` exists; tool names differ (`shell`, `apply_patch`), so matchers and the path reading change | Medium |
| Held tabs, restart, move to dock | Generic: any program in a held tab | Works as is for the terminal; resuming needs `codex resume <id>` and the id from the hook or rollout | Medium |
| Reopen sessions after a crash | `claude --resume <session>` from `~/.claude/projects` | `codex resume <id>`, ids from `~/.codex/sessions` | Medium |
| Usage, cost, budgets | Reads Claude's JSONL token counts and prices | Rollouts record token counts; needs OpenAI prices and plan limits, which differ | Large |
| Login banner | `claude auth status --json` | `codex login status` (text, not JSON) | Small |
| Remote Control, phone titles | Claude-only | No equivalent | Not possible |
| Agents, Goals, skills | `~/.claude/agents`, Claude skills | `AGENTS.md`; any skills support would need checking and mapping | Large |
| Themes | Claude Code theme files | Codex has its own TUI colours | Small, optional |
| AI Session Messages | Claude peer sockets | None | Not possible |

## Suggested order, if we go ahead

1. **Detect it** (done): a tab whose foreground program is `codex` says
   "Codex" in the sidebar instead of "Shell", and while one is open the
   sidebar checks `codex login status` (every minute, every ten once logged
   in) and offers "Log In to Codex…" if you are signed out. Code:
   `DockCodex.swift`, `CodexTests.swift`.
2. **Status hooks** (done, live test pending): `install.sh` adds
   `ghostty-dock-hook --codex` to `~/.codex/hooks.json` (backup in
   `~/.local/state/ghostty-dock/backup/`, your own hooks kept; `--uninstall`
   takes it out). A prompt or tool call is Running, a permission request is
   Waiting with Allow and Deny in the sidebar (they press Return or Esc in
   the tab; live check pending), Stop is Done, Interrupt is Idle. Codex runs
   a new hook only after you trust it: type `/hooks` in Codex once. Codex
   rows carry no session id, so nothing tries `claude --resume` on them.
   Tests: the codex cases in `tests/hook-test.sh` and `tests/install-test.sh`.
   Pinned against codex-cli 0.180.0. If a Codex tab has no status a minute
   after it starts, the sidebar says to type `/hooks` (dismissible, once).
3. **Resume and held tabs** (done): held tabs already keep Codex running
   through a restart or crash of the app. For the rest (a reboot, a tab not
   held) `scripts/restart-dock.sh` lists each Codex as `codex:<id>` in
   `open-sessions.tsv`, from its hook record, and reopens it with
   `codex resume <id>` in the folder and split it was in. A restart waits
   while a Codex turn is running. Not yet: the sidebar's "Didn't reopen" and
   closed-tab history (they would run `claude --resume`), carrying Codex's own
   flags over (they may hold the first prompt), and move-to-dock.
   Tests: the codex cases in `tests/restart-test.sh`.
4. **Browser MCP and the wrong-tab check** (done): `install.sh` adds
   `ghostty-dock-repo-guard` (matcher `Bash|apply_patch`: the paths in a
   patch are checked), `ghostty-dock-screen-gate` and the `SessionStart`
   note (`ghostty-dock-context`) to `hooks.json`, and `[mcp_servers.dock-browser]`
   to `config.toml` with `env_vars` for the tab's ids: Codex starts MCP servers
   with almost no environment, so without them the browser could not tell
   which tab it belongs to. An entry you made yourself gets just the
   `env_vars` line. Deny works as in Claude (`permissionDecision: "deny"`).
   Tests: `tests/install-test.sh`, `tests/repo-guard-test.sh`.
5. Usage and cost last, only if people ask: it is the biggest and the
   most likely to be wrong.

Steps 1–4 make Codex a first-class tab for most people. Remote Control,
Messages and the Claude-specific agents stay Claude-only.

## Testing

None of this can ship to thousands of people on trust. Each step needs a
`tests/codex-*.sh` suite that runs the hooks against recorded Codex hook
payloads, and one live run against an installed `codex` before release, as
the Claude suites do now. Codex changes quickly, so
pin the version it is tested against in this file.

## Sources

- [Codex hooks](https://developers.openai.com/codex/hooks)
- [Codex MCP](https://learn.chatgpt.com/docs/extend/mcp)
- [Codex CLI commands](https://learn.chatgpt.com/docs/developer-commands)
- [Codex advanced configuration](https://developers.openai.com/codex/config-advanced)
- [Codex session files and resume](https://codex.danielvaughan.com/2026/04/13/codex-cli-session-management-resume-fork-transcripts) (third party)
