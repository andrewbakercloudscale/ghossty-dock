#!/usr/bin/env bash

# Installs Ghostty Dock: the opener and the Claude Code hooks into
# ~/.local/bin, the hooks into ~/.claude/settings.json, the dock-browser
# tools (the browser beside a tab) for every Claude Code, the "Launch ... in
# Ghostty" Finder Quick Actions added if missing and switched to open tabs,
# and the app (Ghostty
# with the session sidebar built in, scripts/build-terminal.sh) into
# ~/Applications. From a release zip, the app is already built and is copied.
# On Linux it runs scripts/linux/install.sh instead (the GTK app tree in
# ~/.local/share/ghostty-dock, a launcher, a GNOME keybinding).

DEPENDENCIES=(jq perl codesign launchctl)
SCRIPT_NAME=$(basename "$0")
ROOT=$(cd "$(dirname "$0")" && pwd)
BIN_DIR="$HOME/.local/bin"
SETTINGS="$HOME/.claude/settings.json"
CODEX_HOOKS="${CODEX_HOME:-$HOME/.codex}/hooks.json"
SERVICES="$HOME/Library/Services"
STATE_DIR="$HOME/.local/state/ghostty-dock"
AGENT_LABEL="consulting.cloudscale.ghosttydock"
AGENT_PLIST="$HOME/Library/LaunchAgents/$AGENT_LABEL.plist"
# The app in ~/Applications, or in /Applications when dragged there from the disk image.
APP="$HOME/Applications/Ghostty Dock.app"
[ -d "$APP" ] || [ ! -d "/Applications/Ghostty Dock.app" ] || APP="/Applications/Ghostty Dock.app"
# The app installing itself from /Applications (DockSelfInstall) stays there.
[[ "${DOCK_SOURCE_APP:-}" == /Applications/* ]] && APP="$DOCK_SOURCE_APP"
HOOK_EVENTS=(SessionStart UserPromptSubmit PreToolUse PostToolUse Notification Stop StopFailure SessionEnd)
# Claude Code's tools for the browser beside a tab (bin/ghostty-dock-browser-mcp).
MCP_NAME="dock-browser"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'
if [[ -n "${NO_COLOR:-}" ]] || [[ "${TERM:-}" == "dumb" ]]; then
    RED="" GREEN="" YELLOW="" BLUE="" NC=""
fi

function usage() {
    cat <<EOM

Installs (or removes) Ghostty Dock.

usage: ${SCRIPT_NAME} [options]

options:
    --skip-app       Install scripts, hooks and Quick Actions only; do not build the app
    --uninstall      Remove the hooks, scripts, LaunchAgent and app. Quick Actions
                     fall back to one Ghostty app per session on their own once
                     ghostty-dock-open is gone.
    -h|--help        Show this help message

dependencies: ${DEPENDENCIES[@]} (and swift to build the app)

EOM
    exit 1
}

function main() {
    # Linux: the app tree, launcher and keybinding (scripts/linux/install.sh).
    if [ "$(uname -s)" = Linux ]; then
        exec bash "$ROOT/scripts/linux/install.sh" "$@"
    fi
    local skip_app=false
    local uninstall=false
    while [ "$1" != "" ]; do
        case $1 in
        --skip-app) skip_app=true ;;
        --uninstall) uninstall=true ;;
        -h | --help) usage ;;
        *)
            echo "Error: Unknown option '$1'" >&2
            usage
            ;;
        esac
        shift
    done
    exit_on_missing_tools "${DEPENDENCIES[@]}"

    if $uninstall; then
        uninstall_all
        return
    fi

    print_step 1 4 "Scripts into $BIN_DIR"
    install_scripts || exit 1
    print_step 2 4 "Claude Code hooks in $SETTINGS, browser tools"
    install_hooks || exit 1
    install_codex_hooks
    install_browser_tools
    install_prompt_theme
    print_step 3 4 "Finder Quick Actions open tabs"
    add_quick_actions || exit 1
    switch_quick_actions || exit 1
    if $skip_app; then
        print_warning "skipped the app (--skip-app)"
        return
    fi
    # A release zip carries the app ready-built (scripts/release.sh). An app
    # dragged out of the disk image runs this from inside itself, naming
    # itself in DOCK_SOURCE_APP.
    local src_app="${DOCK_SOURCE_APP:-$ROOT/Ghostty Dock.app}"
    if [ -d "$src_app" ]; then
        print_step 4 4 "Install the app"
        # A copy left in ~/Applications by an older install would be a second app.
        if [ "$APP" != "$HOME/Applications/Ghostty Dock.app" ] && [ -d "$HOME/Applications/Ghostty Dock.app" ]; then
            mv "$HOME/Applications/Ghostty Dock.app" "$HOME/.Trash/Ghostty Dock $(date +%s).app" ||
                rm -rf "$HOME/Applications/Ghostty Dock.app"
        fi
        if [ "$src_app" != "$APP" ]; then
            mkdir -p "$(dirname "$APP")" && rm -rf "$APP" && ditto "$src_app" "$APP" || exit 1
        fi
        # Without a Developer ID the release carries its maintainer's local
        # signature, which this Mac does not trust: macOS would keep turning
        # Full Disk Access off. Signed with this Mac's own certificate instead.
        bash "$ROOT/scripts/sign-local.sh" "$APP" || exit 1
    else
        print_step 4 4 "Build and install the app"
        exit_on_missing_tools swift
        # A stable, trusted signature from the first build, never ad-hoc: the
        # update.conf sign_identity if there is one, else this Mac's own.
        source "$ROOT/scripts/update-config.sh" && dock_update_config
        if [ -z "$DOCK_SIGN_IDENTITY" ]; then
            bash "$ROOT/scripts/make-sign-id.sh" || exit 1
        fi
        bash "$ROOT/scripts/build-terminal.sh" --no-open || exit 1
    fi
    print_success "Ghostty Dock is installed: $APP"
    check_claude_login
    echo "  - Sessions already open keep their own Ghostty app until closed."
}

function install_scripts() {
    mkdir -p "$BIN_DIR" || return 1
    local f
    for f in ghostty-dock ghostty-dock-open ghostty-dock-hook ghostty-dock-context ghostty-dock-browser-mcp ghostty-dock-browse ghostty-dock-rc-titles ghostty-dock-screen-gate ghostty-dock-repo-guard; do
        install -m 0755 "$ROOT/bin/$f" "$BIN_DIR/$f" || { print_error "could not install $f"; return 1; }
    done
    install -m 0755 "$ROOT/scripts/move-to-dock.sh" "$BIN_DIR/ghostty-dock-move" ||
        { print_error "could not install ghostty-dock-move"; return 1; }
    install -m 0755 "$ROOT/scripts/restart-dock.sh" "$BIN_DIR/ghostty-dock-restart" ||
        { print_error "could not install ghostty-dock-restart"; return 1; }
    print_success "ghostty-dock, ghostty-dock-open, ghostty-dock-hook, ghostty-dock-context, ghostty-dock-browser-mcp, ghostty-dock-browse, ghostty-dock-rc-titles, ghostty-dock-screen-gate, ghostty-dock-repo-guard, ghostty-dock-move, ghostty-dock-restart"
}

function install_hooks() {
    if [ ! -f "$SETTINGS" ]; then
        mkdir -p "$(dirname "$SETTINGS")" && echo '{}' >"$SETTINGS"
    fi
    if ! jq -e . "$SETTINGS" >/dev/null 2>&1; then
        print_error "$SETTINGS is not valid JSON; not touching it"
        return 1
    fi
    local backup="$STATE_DIR/backup/settings.json.$(date +%Y%m%d-%H%M%S)"
    mkdir -p "$(dirname "$backup")" && cp "$SETTINGS" "$backup" || return 1

    local cmd="$BIN_DIR/ghostty-dock-hook"
    local context="$BIN_DIR/ghostty-dock-context"
    local gate="$BIN_DIR/ghostty-dock-screen-gate"
    local guard="$BIN_DIR/ghostty-dock-repo-guard"
    local events_json
    events_json=$(printf '%s\n' "${HOOK_EVENTS[@]}" | jq -R . | jq -s .)
    local tmp="$SETTINGS.ghostty-dock.tmp"
    # PreToolUse only matters for questions; every other tool call is already
    # "running" from the prompt, and PostToolUse clears a question once answered.
    # SessionStart also tells a session in a dock tab about the browser.
    # The screen gate holds an agent about to drive a browser or the mouse
    # until you pause typing, so its timeout is long. It also holds a Bash
    # command that opens a page, and is the BROWSER of Claude's commands, so
    # a script's own webbrowser.open waits too instead of jumping ahead.
    # The repo guard catches a prompt typed into the wrong tab: a session
    # started in one repo that reaches into another asks you first.
    # tui "default" keeps Claude in its classic view, where the terminal owns
    # the selection, so typing over a selected word replaces it; without it
    # the app starts Claude fullscreen. A tui you already chose is kept.
    jq --arg cmd "$cmd" --arg context "$context" --arg gate "$gate" --arg guard "$guard" --argjson events "$events_json" '
        def has($name): any(.hooks[]?; (.command // "") | contains($name));
        reduce $events[] as $ev (.;
            .hooks[$ev] = ((.hooks[$ev] // []) as $list
                | if any($list[]; has("ghostty-dock-hook")) then $list
                  else $list + [{
                      matcher: (if $ev == "PreToolUse" then "AskUserQuestion|ExitPlanMode" else "" end),
                      hooks: [{type: "command", command: $cmd, timeout: 5}]
                  }] end))
        | .hooks.SessionStart = ((.hooks.SessionStart // []) as $list
            | if any($list[]; has("ghostty-dock-context")) then $list
              else $list + [{matcher: "", hooks: [{type: "command", command: $context, timeout: 5}]}] end)
        | .hooks.PreToolUse = ((.hooks.PreToolUse // []) as $list
            | if any($list[]; has("ghostty-dock-screen-gate")) then $list
              else $list + [{matcher: "mcp__claude-in-chrome__.*|mcp__playwright__.*|mcp__computer-use__.*",
                             hooks: [{type: "command", command: $gate, timeout: 600}]}] end)
        | .hooks.PreToolUse = (.hooks.PreToolUse as $list
            | if any($list[]; .matcher == "Bash" and has("ghostty-dock-screen-gate")) then $list
              else $list + [{matcher: "Bash", hooks: [{type: "command", command: $gate, timeout: 600}]}] end)
        | .hooks.PreToolUse = (.hooks.PreToolUse as $list
            | if any($list[]; has("ghostty-dock-repo-guard")) then $list
              else $list + [{matcher: "Bash|Read|Edit|MultiEdit|Write|NotebookEdit|Glob|Grep",
                             hooks: [{type: "command", command: $guard, timeout: 5}]}] end)
        | .env.BROWSER //= ($gate + " --open %s")
        | .tui //= "default"
    ' "$SETTINGS" >"$tmp" && jq -e . "$tmp" >/dev/null && mv -f "$tmp" "$SETTINGS" || {
        rm -f "$tmp"
        print_error "could not update $SETTINGS (backup: $backup)"
        return 1
    }
    print_success "hooked ${HOOK_EVENTS[*]} (backup: $backup)"
}

# Codex's lifecycle hooks feed its row the same running/waiting/done as a
# Claude row. Only when Codex is here; your other Codex hooks are kept. Codex
# runs a new hook only once you trust it in /hooks, so nothing runs unasked.
# Only a warning on failure: the dock works without it.
function install_codex_hooks() {
    [ -d "$(dirname "$CODEX_HOOKS")" ] || command -v codex >/dev/null 2>&1 || return 0
    if [ ! -f "$CODEX_HOOKS" ]; then
        mkdir -p "$(dirname "$CODEX_HOOKS")" && echo '{"hooks":{}}' >"$CODEX_HOOKS" || return 0
    fi
    if ! jq -e . "$CODEX_HOOKS" >/dev/null 2>&1; then
        print_warning "$CODEX_HOOKS is not valid JSON; Codex rows show no status"
        return 0
    fi
    local backup="$STATE_DIR/backup/codex-hooks.json.$(date +%Y%m%d-%H%M%S)"
    mkdir -p "$(dirname "$backup")" && cp "$CODEX_HOOKS" "$backup" || return 0
    local tmp="$CODEX_HOOKS.ghostty-dock.tmp"
    local before
    before=$(jq -S . "$CODEX_HOOKS")
    # As for Claude: the wrong-tab check on its shell commands and file
    # edits (apply_patch), the screen gate before it drives a browser or
    # the mouse, and the note about the browser beside the tab.
    jq --arg cmd "$BIN_DIR/ghostty-dock-hook --codex" --arg context "$BIN_DIR/ghostty-dock-context" \
        --arg gate "$BIN_DIR/ghostty-dock-screen-gate" --arg guard "$BIN_DIR/ghostty-dock-repo-guard" '
        def has($name): any(.hooks[]?; (.command // "") | contains($name));
        def add($ev; $name; $entry): .hooks[$ev] = ((.hooks[$ev] // []) as $list
            | if any($list[]; has($name)) then $list else $list + [$entry] end);
        .hooks //= {}
        | reduce ("SessionStart", "UserPromptSubmit", "PermissionRequest", "PostToolUse", "Stop", "Interrupt", "SessionEnd") as $ev (.;
            add($ev; "ghostty-dock-hook"; {matcher: "", hooks: [{type: "command", command: $cmd,
                timeout: (if $ev == "Interrupt" or $ev == "SessionEnd" then 3 else 5 end)}]}))
        | add("SessionStart"; "ghostty-dock-context"; {matcher: "", hooks: [{type: "command", command: $context, timeout: 5}]})
        | add("PreToolUse"; "ghostty-dock-repo-guard"; {matcher: "Bash|apply_patch",
            hooks: [{type: "command", command: $guard, timeout: 5}]})
        | add("PreToolUse"; "ghostty-dock-screen-gate"; {matcher: "Bash|mcp__claude-in-chrome__.*|mcp__playwright__.*|mcp__computer-use__.*",
            hooks: [{type: "command", command: $gate, timeout: 600}]})
    ' "$CODEX_HOOKS" >"$tmp" && jq -e . "$tmp" >/dev/null && mv -f "$tmp" "$CODEX_HOOKS" || {
        rm -f "$tmp"
        print_warning "could not update $CODEX_HOOKS (backup: $backup)"
        return 0
    }
    install_codex_browser
    if [ "$before" = "$(jq -S . "$CODEX_HOOKS")" ]; then
        print_success "Codex hooks already in $CODEX_HOOKS"
    else
        print_success "hooked Codex in $CODEX_HOOKS (backup: $backup)"
        echo "  - In Codex, type /hooks once and trust Ghostty Dock's hook, so its rows show running and waiting."
    fi
}

# The dock-browser tools for Codex, in its config.toml. Codex starts an MCP
# server with only a few environment variables, so env_vars passes on the
# ones that say which tab it is in: without them the browser opened beside
# whichever tab was in front. An entry you added yourself gets env_vars too.
function install_codex_browser() {
    local config="${CODEX_HOOKS%/*}/config.toml"
    local vars='env_vars = ["GHOSTTY_DOCK_SURFACE", "GHOSTTY_DOCK_HOLD", "DOCK_TAB_ID"]'
    touch "$config" 2>/dev/null || return 0
    local state
    state=$(awk '
        /^[[:space:]]*\[/ { inside = ($0 ~ /^[[:space:]]*\[mcp_servers\.("dock-browser"|dock-browser)\][[:space:]]*$/); if (inside) found = 1; next }
        inside && /^[[:space:]]*env_vars[[:space:]]*=/ { vars = 1 }
        END { print (found ? (vars ? "done" : "novars") : "none") }' "$config")
    [ "$state" = done ] && return 0
    cp "$config" "$STATE_DIR/backup/codex-config.toml.$(date +%Y%m%d-%H%M%S)" 2>/dev/null || return 0
    if [ "$state" = none ]; then
        printf '\n[mcp_servers.%s]\ncommand = "%s"\n%s\nstartup_timeout_sec = 60\n' \
            "$MCP_NAME" "$BIN_DIR/ghostty-dock-browser-mcp" "$vars" >>"$config" || return 0
        print_success "browser tools: $MCP_NAME added for Codex"
    else
        awk -v vars="$vars" '
            { print }
            /^[[:space:]]*\[mcp_servers\.("dock-browser"|dock-browser)\][[:space:]]*$/ { print vars }' \
            "$config" >"$config.ghostty-dock.tmp" && mv -f "$config.ghostty-dock.tmp" "$config" || return 0
        print_success "browser tools: Codex's $MCP_NAME now knows its tab"
    fi
}

# The dock-browser MCP server, for every Claude Code of this user: the
# browser beside a tab. Only a warning when it cannot be added, since the
# rest of the dock works without it.
function install_browser_tools() {
    if ! command -v claude >/dev/null 2>&1; then
        print_warning "claude is not on PATH: add the browser tools with claude mcp add --scope user $MCP_NAME -- $BIN_DIR/ghostty-dock-browser-mcp"
        return 0
    fi
    command -v node >/dev/null 2>&1 || print_warning "the browser tools need Node.js (node and npx)"
    if claude mcp get "$MCP_NAME" >/dev/null 2>&1; then
        print_success "browser tools: $MCP_NAME already added"
        return 0
    fi
    if claude mcp add --scope user "$MCP_NAME" -- "$BIN_DIR/ghostty-dock-browser-mcp" >/dev/null 2>&1; then
        print_success "browser tools: $MCP_NAME added for every Claude Code session"
    else
        print_warning "could not add the browser tools: claude mcp add --scope user $MCP_NAME -- $BIN_DIR/ghostty-dock-browser-mcp"
    fi
}

# Sessions can't start until Claude Code is logged in: offers to log in
# now (the app also asks, with a Log In button in the sidebar).
function check_claude_login() {
    if ! command -v claude >/dev/null 2>&1; then
        print_warning "Claude Code is not installed: curl -fsSL https://claude.ai/install.sh | bash && claude auth login"
        echo "  - Or open Ghostty Dock and click Install and Log In… in the sidebar"
        echo "  - Needs a Claude Pro or Max plan, or an Anthropic API key"
        return 0
    fi
    local status
    status=$(claude auth status --json 2>/dev/null)
    if echo "$status" | jq -e '.loggedIn == true or (.apiProvider // "firstParty") != "firstParty"' >/dev/null 2>&1; then
        print_success "Claude Code: logged in$(echo "$status" | jq -r '.email // empty | " as " + .')"
        return 0
    fi
    print_warning "Claude Code is not logged in, so sessions won't start"
    echo "  - Needs a Claude Pro or Max plan, or an Anthropic API key"
    if [ -t 0 ]; then
        local answer
        read -r -p "  Log in now? [Y/n] " answer
        case "$answer" in
        [nN]*) echo "  - Later: claude auth login (or Log In… in Ghostty Dock's sidebar)" ;;
        *) claude auth login ;;
        esac
    else
        echo "  - Run: claude auth login (or Log In… in Ghostty Dock's sidebar)"
    fi
}

# Claude Code themes like its own light and dark, but with your prompts on
# 256-colour slots (255 light, 237 dark) rather than a fixed grey: in a tab
# you coloured, Ghostty Dock makes that slot a strong shade of the colour,
# so what you typed stands out from Claude's output. Elsewhere the slots
# are the greys Claude uses anyway. Text selected with the mouse sits on a
# highlight that reads with each side's text (Claude's own is pale blue on
# both, which hid light text). Switches to them from plain light/dark.
function install_prompt_theme() {
    local dir="$HOME/.claude/themes" base slot sel
    mkdir -p "$dir" || return 0
    for base in light dark; do
        [ "$base" = light ] && slot=255 sel="#b4d5ff" || slot=237 sel="#264f78"
        jq -n --arg base "$base" --arg c "ansi256($slot)" --arg s "$sel" '{
            name: ("Ghostty Dock " + $base), base: $base,
            overrides: {userMessageBackground: $c, selectionBg: $s}
        }' >"$dir/ghostty-dock-$base.json" || return 0
    done
    local theme
    theme=$(jq -r '.theme // "dark"' "$SETTINGS" 2>/dev/null)
    case "$theme" in
    light | dark)
        local tmp="$SETTINGS.ghostty-dock.tmp"
        jq --arg t "custom:ghostty-dock-$theme" '.theme = $t' "$SETTINGS" >"$tmp" && mv -f "$tmp" "$SETTINGS" &&
            print_success "Claude Code theme: Ghostty Dock $theme (prompts in a coloured tab's colour; /theme to change)"
        ;;
    custom:ghostty-dock-*) print_success "Claude Code theme: already Ghostty Dock's" ;;
    *) print_warning "Claude Code theme '$theme' kept: choose Ghostty Dock light or dark in /theme for coloured prompts" ;;
    esac
}

# Adds the two Quick Actions Settings → Shortcuts → In Finder gives keys
# to, from Resources/quick-actions, when they are not there (claude-burst
# installs its own; those are kept).
function add_quick_actions() {
    local src name added=0
    for src in "$ROOT/Resources/quick-actions"/*.workflow; do
        [ -d "$src" ] || continue
        name=$(basename "$src")
        # Before 1.0.467 "Continue last" ran claude --continue even in a folder
        # with no conversation, which fails: replaced by the one that starts afresh.
        if [ -e "$SERVICES/$name" ]; then
            grep -qF -- '--command "claude --continue" "$folder"' "$SERVICES/$name/Contents/document.wflow" 2>/dev/null || continue
            rm -rf "$SERVICES/$name"
        fi
        mkdir -p "$SERVICES" && ditto "$src" "$SERVICES/$name" || return 1
        echo "  - ${name%.workflow}"
        added=$((added + 1))
    done
    # Tells the Services menu to read them again, so they work straight away.
    ((added > 0)) && /System/Library/CoreServices/pbs -flush >/dev/null 2>&1
    print_success "$added Quick Action(s) added"
}

# Rewrites the `open -na Ghostty.app ... -e "<launcher>" "$folder" &` line of
# each installed Quick Action into the same shape claude-burst now writes:
# prefer ghostty-dock-open, else the old command.
function switch_quick_actions() {
    local changed=0
    local doc
    for doc in "$SERVICES"/*.workflow/Contents/document.wflow; do
        [ -f "$doc" ] || continue
        grep -q 'open -na Ghostty.app --args' "$doc" || continue
        grep -q 'ghostty-dock-open' "$doc" && continue
        local name
        name=$(basename "$(dirname "$(dirname "$doc")")")
        mkdir -p "$STATE_DIR/backup" && cp "$doc" "$STATE_DIR/backup/$name.document.wflow" || return 1
        perl -0pi -e '
            s{^(\s*)(open -na Ghostty\.app --args --window-save-state=never --quit-after-last-window-closed=true -e "([^"]+)" "\$folder" &amp;)$}
             {$1if [ -x "\$HOME/.local/bin/ghostty-dock-open" ]; then\n$1  "\$HOME/.local/bin/ghostty-dock-open" "$3" "\$folder" &amp;\n$1else\n$1  $2\n$1fi}mg
        ' "$doc" || return 1
        if grep -q 'ghostty-dock-open' "$doc" && plutil -lint "$doc" >/dev/null; then
            changed=$((changed + 1))
            echo "  - $name"
        else
            cp "$STATE_DIR/backup/$name.document.wflow" "$doc"
            print_warning "$name: unexpected shape, left as it was"
        fi
    done
    print_success "$changed Quick Action(s) switched"
}

function install_agent() {
    mkdir -p "$(dirname "$AGENT_PLIST")" || return 1
    cat >"$AGENT_PLIST" <<EOP
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$AGENT_LABEL</string>
	<key>ProgramArguments</key>
	<array>
		<string>$APP/Contents/MacOS/GhosttyDock</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<dict>
		<key>SuccessfulExit</key>
		<false/>
	</dict>
	<key>ProcessType</key>
	<string>Interactive</string>
</dict>
</plist>
EOP
    launchctl bootout "gui/$(id -u)/$AGENT_LABEL" 2>/dev/null
    pkill -x GhosttyDock 2>/dev/null
    launchctl bootstrap "gui/$(id -u)" "$AGENT_PLIST" || { print_error "launchctl bootstrap failed"; return 1; }
    print_success "LaunchAgent $AGENT_LABEL"
}

function uninstall_all() {
    launchctl bootout "gui/$(id -u)/$AGENT_LABEL" 2>/dev/null
    rm -f "$AGENT_PLIST"
    pkill -x GhosttyDock 2>/dev/null
    rm -rf "$APP"
    rm -f "$BIN_DIR/ghostty-dock" "$BIN_DIR/ghostty-dock-open" "$BIN_DIR/ghostty-dock-hook" "$BIN_DIR/ghostty-dock-move" "$BIN_DIR/ghostty-dock-restart" \
        "$BIN_DIR/ghostty-dock-context" "$BIN_DIR/ghostty-dock-browser-mcp" "$BIN_DIR/ghostty-dock-browse" "$BIN_DIR/ghostty-dock-rc-titles" "$BIN_DIR/ghostty-dock-screen-gate" \
        "$BIN_DIR/ghostty-dock-repo-guard"
    command -v claude >/dev/null 2>&1 && claude mcp remove --scope user "$MCP_NAME" >/dev/null 2>&1
    remove_hooks
    rm -f "$HOME/.claude/themes/ghostty-dock-light.json" "$HOME/.claude/themes/ghostty-dock-dark.json"
    # Settings > "One Dock icon" hid Ghostty from the Dock; put it back.
    local cfg="$HOME/.config/ghostty/config"
    if grep -q '^# ghostty-dock: one Dock icon' "$cfg" 2>/dev/null; then
        perl -0pi -e 's/\n?# ghostty-dock: one Dock icon[^\n]*\nmacos-hidden = always\n//' "$cfg"
        { pgrep -ax ghostty; pgrep -ax "Ghostty Dock"; } | xargs kill -USR2 2>/dev/null
    fi
    print_success "removed; Quick Actions now open a separate Ghostty per session again"
}

# Takes Ghostty Dock's hooks, BROWSER and theme out of ~/.claude/settings.json.
function remove_hooks() {
    if [ -f "$SETTINGS" ] && jq -e . "$SETTINGS" >/dev/null 2>&1; then
        local tmp="$SETTINGS.ghostty-dock.tmp"
        jq '
            if .hooks then .hooks |= with_entries(
                .value |= (map(.hooks |= map(select((.command // "") | test("ghostty-dock-(hook|context|screen-gate|repo-guard)") | not)))
                           | map(select(.hooks | length > 0))))
            else . end
            | if (.env.BROWSER // "") | contains("ghostty-dock-screen-gate") then del(.env.BROWSER) else . end
            | if (.theme // "") | startswith("custom:ghostty-dock-") then .theme |= ltrimstr("custom:ghostty-dock-") else . end
        ' "$SETTINGS" >"$tmp" && mv -f "$tmp" "$SETTINGS"
    fi
    if [ -f "$CODEX_HOOKS" ] && jq -e . "$CODEX_HOOKS" >/dev/null 2>&1; then
        local ctmp="$CODEX_HOOKS.ghostty-dock.tmp"
        jq 'if .hooks then .hooks |= with_entries(
                .value |= (map(.hooks |= map(select((.command // "") | test("ghostty-dock-(hook|context|screen-gate|repo-guard)") | not)))
                           | map(select(.hooks | length > 0))))
            else . end' "$CODEX_HOOKS" >"$ctmp" && mv -f "$ctmp" "$CODEX_HOOKS"
    fi
    local cconfig="${CODEX_HOOKS%/*}/config.toml"
    if grep -q 'ghostty-dock-browser-mcp' "$cconfig" 2>/dev/null; then
        awk '
            /^[[:space:]]*\[/ { skip = ($0 ~ /^[[:space:]]*\[mcp_servers\.("dock-browser"|dock-browser)(\.|\])/) }
            !skip' "$cconfig" >"$cconfig.ghostty-dock.tmp" && mv -f "$cconfig.ghostty-dock.tmp" "$cconfig"
    fi
    rm -f "$HOME/.claude/themes/ghostty-dock-light.json" "$HOME/.claude/themes/ghostty-dock-dark.json"
    # Settings > "One Dock icon" hid Ghostty from the Dock; put it back.
    local cfg="$HOME/.config/ghostty/config"
    if grep -q '^# ghostty-dock: one Dock icon' "$cfg" 2>/dev/null; then
        perl -0pi -e 's/\n?# ghostty-dock: one Dock icon[^\n]*\nmacos-hidden = always\n//' "$cfg"
        { pgrep -ax ghostty; pgrep -ax "Ghostty Dock"; } | xargs kill -USR2 2>/dev/null
    fi
    print_success "removed; Quick Actions now open a separate Ghostty per session again"
}

function print_step() {
    echo -e "${YELLOW}[$1/$2] $3${NC}"
}

function print_success() {
    echo -e "${GREEN}✅ $1${NC}"
}

function print_error() {
    echo -e "${RED}❌ Error: $1${NC}" >&2
}

function print_warning() {
    echo -e "${YELLOW}⚠️  Warning: $1${NC}"
}

function exit_on_missing_tools() {
    for cmd in "$@"; do
        if command -v "$cmd" &>/dev/null; then
            continue
        fi
        printf "Error: Required tool '%s' is not installed or not in PATH\n" "$cmd" >&2
        exit 1
    done
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
    exit 0
fi
