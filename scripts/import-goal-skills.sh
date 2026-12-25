#!/bin/bash
# Copies the skills Goals offers into Resources/goals/skills, each from its
# repo at the commit pinned below, with its licence beside it. Read every
# script before changing a pin: thousands of Macs run them.
#
#     scripts/import-goal-skills.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/Resources/goals/skills"

# name  repo  commit  path of the skill in the repo  its licence in the repo
SO=https://github.com/obra/superpowers@522986dabe61efd8bee711a6ffe30df679cf6195
AN=https://github.com/anthropics/skills@c82f95bc9d46711013adb11f692bcd915f559ce0
AO=https://github.com/addyosmani/web-quality-skills@afa8da942115f2961fdbfa80807ea0b232ff6c00
JA=https://github.com/Jeffallan/claude-skills@2a775921812cc1621a104c29adc2a72d0d243b9d
CF=https://github.com/cloudflare/skills@632f781b4a1f889050af7dbf70e83375135ba1ad
# SwiftUI App Design was taken out of uxkin's repo after this commit; the pin keeps it.
UX=https://github.com/uxkin/agent@0d9eef2dba685fe3c898145506fd0e81ac5a6e9a
RS=https://github.com/rshankras/claude-code-apple-skills@b0ae414a3765452a7f16760f740e30b862ff7f30
PINS=(
    "ios-simulator-skill https://github.com/conorluddy/ios-simulator-skill@86fb9ba90a438bd2ee7ab640165bd77da396d941 ios-simulator-skill/skills/ios-simulator-skill LICENSE.md"
    "android-emulator-skill https://github.com/fluxxion82/android-emulator-skill@7c52454b28e10d26173b096156ca3a481ddd7952 android-emulator-skill/skills/android-emulator-skill LICENSE.md"
    "systematic-debugging $SO skills/systematic-debugging LICENSE"
    "test-driven-development $SO skills/test-driven-development LICENSE"
    "writing-plans $SO skills/writing-plans LICENSE"
    "frontend-design $AN skills/frontend-design skills/frontend-design/LICENSE.txt"
    "webapp-testing $AN skills/webapp-testing skills/webapp-testing/LICENSE.txt"
    "mcp-builder $AN skills/mcp-builder skills/mcp-builder/LICENSE.txt"
    "accessibility $AO skills/accessibility LICENSE"
    "seo $AO skills/seo LICENSE"
    "dotnet-webapi https://github.com/dotnet/skills@33c0c744b09ba5c8c0f73b0ec12cbedbc8806412 plugins/dotnet-aspnetcore/skills/dotnet-webapi LICENSE"
    "sql-pro $JA plugin/skills/sql-pro LICENSE"
    "legacy-modernizer $JA plugin/skills/legacy-modernizer LICENSE"
    "spring-boot-engineer $JA plugin/skills/spring-boot-engineer LICENSE"
    "pandas-pro $JA plugin/skills/pandas-pro LICENSE"
    "code-documenter $JA plugin/skills/code-documenter LICENSE"
    "terraform-style-guide https://github.com/hashicorp/agent-skills@5e30fa5c867ba6777c37e4206babfd08049c396f plugins/terraform/skills/terraform-style-guide LICENSE"
    "react-native-best-practices https://github.com/callstackincubator/agent-skills@59e9d17446a248b21d86f078fcd0bd2d36db1ca4 skills/react-native-best-practices LICENSE"
    "gdpr-compliance https://github.com/Sushegaad/Claude-Skills-Governance-Risk-and-Compliance@f6442e929cb86f56649104d8e6e09949193e32b8 plugins/gdpr-compliance/skills/gdpr-compliance LICENSE"
    "cloudflare $CF skills/cloudflare LICENSE"
    "workers-best-practices $CF skills/workers-best-practices LICENSE"
    "frameworks-on-cloudflare $CF skills/frameworks-on-cloudflare LICENSE"
    "swiftui-screens $UX plugins/swiftui-app-design/skills/swiftui-screens plugins/swiftui-app-design/skills/swiftui-screens/LICENSE"
    "swiftui-review $UX plugins/swiftui-app-design/skills/swiftui-review plugins/swiftui-app-design/skills/swiftui-review/LICENSE"
    # The plugin copy of apple-design only: the full skill carries Apple's own guideline text.
    "apple-design https://github.com/dickwu/apple-design-skill@1a49b2289d23e34be196334786c8d176827586a5 plugin/skills/apple-design LICENSE"
    "apple-design-skills $RS skills/design LICENSE"
    "apple-swiftui $RS skills/swiftui LICENSE"
)

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$OUT"
for pin in "${PINS[@]}"; do
    read -r name source path licence <<<"$pin"
    repo=${source%@*} commit=${source##*@}
    git -C "$tmp" init -q "$name"
    git -C "$tmp/$name" fetch -q --depth 1 "$repo" "$commit"
    git -C "$tmp/$name" checkout -q FETCH_HEAD
    rm -rf "${OUT:?}/$name"
    cp -R "$tmp/$name/$path" "$OUT/$name"
    cp "$tmp/$name/$licence" "$OUT/$name/LICENSE.md"
    # Codex's manifest: Claude Code doesn't read it.
    rm -rf "$OUT/$name/agents"
    find "$OUT/$name" \( -name __pycache__ -o -name .DS_Store \) -prune -exec rm -rf {} +
    printf '%s @ %s\n' "$repo" "$commit" >"$OUT/$name/.source"
    echo "$name: $(find "$OUT/$name" -type f | wc -l | tr -d ' ') files"
done
