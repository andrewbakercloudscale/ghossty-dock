#!/usr/bin/env bash
# Writes Casks/ghostty-dock.rb in andrewbakercloudscale/homebrew-tap for a
# published release, and pushes it, so that
#   brew install --cask andrewbakercloudscale/tap/ghostty-dock
# installs that release. release.sh --publish calls this after the GitHub
# release exists; run it by hand to redo one:
#   scripts/update-tap.sh 1.0.491
#
# The checksum comes from the release's own .sha256 asset, so the cask names
# exactly the zip GitHub serves. --dry-run prints the cask and pushes nothing.
set -uo pipefail

REPO="andrewbakercloudscale/ghossty-dock"
TAP="andrewbakercloudscale/homebrew-tap"

function usage() {
    echo "Usage: $(basename "$0") <version> [--dry-run]"
}

# The cask for version $1 whose zip has checksum $2.
function cask() {
    cat <<EOF
cask "ghostty-dock" do
  version "$1"
  sha256 "$2"

  url "https://github.com/$REPO/releases/download/v#{version}/Ghostty-Dock-#{version}.zip"
  name "Ghostty Dock"
  desc "Ghostty terminal with a sidebar for running many Claude Code and Codex sessions"
  homepage "https://github.com/$REPO"

  # The app updates itself; brew upgrade leaves it alone unless --greedy.
  auto_updates true
  depends_on macos: :ventura

  app "Ghostty Dock/Ghostty Dock.app"

  # On first launch the app runs its bundled installer (hooks, CLI, LaunchAgent).
  uninstall launchctl: "consulting.cloudscale.ghosttydock",
            quit:      "consulting.cloudscale.ghosttydock"

  zap trash: [
    "~/.config/claude-panel",
    "~/.local/state/ghostty-dock",
    "~/Library/Caches/consulting.cloudscale.ghosttydock",
    "~/Library/HTTPStorages/consulting.cloudscale.ghosttydock",
    "~/Library/Preferences/consulting.cloudscale.ghosttydock.plist",
    "~/Library/Saved Application State/consulting.cloudscale.ghosttydock.savedState",
  ]

  caveats <<~EOS
    Open Ghostty Dock once: it installs its Claude Code hooks and the
    ghostty-dock command. To remove those too before uninstalling, run
      "/Applications/Ghostty Dock.app/Contents/Resources/setup/install.sh" --uninstall
  EOS
end
EOF
}

function main() {
    local version="" dry=false
    while [ $# -gt 0 ]; do
        case "$1" in
            --dry-run) dry=true ;;
            -h|--help) usage; exit 0 ;;
            -*) usage >&2; exit 2 ;;
            *) version="$1" ;;
        esac
        shift
    done
    [ -n "$version" ] || { usage >&2; exit 2; }
    command -v gh >/dev/null || { echo "Error: gh is required" >&2; exit 1; }

    local sha
    sha=$(curl -fsSL "https://github.com/$REPO/releases/download/v$version/Ghostty-Dock-$version.zip.sha256" | awk '{print $1}')
    [[ "$sha" =~ ^[0-9a-f]{64}$ ]] || { echo "Error: no checksum for release v$version" >&2; exit 1; }

    if $dry; then
        cask "$version" "$sha"
        exit 0
    fi

    TMP_TAP=$(mktemp -d) || exit 1; local dir="$TMP_TAP"
    trap 'rm -rf "$TMP_TAP"' EXIT
    gh repo clone "$TAP" "$dir" -- -q || { echo "Error: could not clone $TAP" >&2; exit 1; }
    mkdir -p "$dir/Casks" || exit 1
    cask "$version" "$sha" >"$dir/Casks/ghostty-dock.rb" || exit 1
    if git -C "$dir" diff --quiet -- Casks && [ -z "$(git -C "$dir" status --porcelain Casks)" ]; then
        echo "Tap already at $version"
        exit 0
    fi
    git -C "$dir" add Casks/ghostty-dock.rb || exit 1
    git -C "$dir" commit -q -m "ghostty-dock $version" || exit 1
    git -C "$dir" push -q origin HEAD || { echo "Error: could not push $TAP" >&2; exit 1; }
    echo "Tap: ghostty-dock $version"
}

main "$@"
