# Sourced. Where Ghostty Dock's updates come from, how they are installed and
# what signs them: GitHub's releases by default, or an organisation's own
# mirror (an S3 bucket or any HTTPS folder) filled by scripts/mirror.sh.
#
# Read from, strongest first:
#   /Library/Application Support/Ghostty Dock/update.conf   managed (MDM); a user cannot override it
#                    (on Linux /etc/ghostty-dock/update.conf)
#   GHOSTTY_DOCK_UPDATE_URL, _UPDATE_MODE, _SIGNERS, _SIGN_ID, _AWS_PROFILE,
#   _GHOSTTY_GIT, _ZIG_URL, _CEF_URL                         environment
#   ~/.config/ghostty-dock/update.conf                      this user's (get.sh --url etc. write it)
#
# Lines are "key = value"; # starts a comment. The file is read, never run.
#   url            https://bucket.s3.region.amazonaws.com/prefix, or s3://bucket/prefix
#                  (private bucket, through the aws CLI). Empty: GitHub.
#   mode           download (a ready-built app) or build (compile on this Mac)
#   signers        SHA-1s of the certificates an app may be signed with, comma
#                  separated. Empty: the maintainer's (SIGNERS in get.sh).
#   sign_identity  the codesigning identity this Mac signs with: a build's, or a
#                  downloaded app's re-signature. Any identity in the keychain,
#                  e.g. "Developer ID Application: Example Ltd (AB12CD34EF)".
#   aws_profile    the AWS profile s3:// URLs are read with
#   ghostty_git, zig_url, cef_url
#                  build mode only: where Ghostty's source, the Zig compiler
#                  and Chromium (CEF) come from, if not their own servers.
#                  CEF is checked against the SHA-1 browser/build.sh pins.
#
# get.sh carries a copy of this block (it runs before anything is unpacked);
# tests/update-config-test.sh fails when the two differ.

# Linux: the managed file is /etc/ghostty-dock/update.conf (set before the
# shared block, which keeps the Mac's path as its default).
[ "$(uname -s)" = Linux ] && : "${DOCK_MANAGED_CONF:=/etc/ghostty-dock/update.conf}"

# ---- update-config (shared with get.sh) ----
DOCK_MANAGED_CONF="${DOCK_MANAGED_CONF:-/Library/Application Support/Ghostty Dock/update.conf}"
DOCK_USER_CONF="${DOCK_USER_CONF:-$HOME/.config/ghostty-dock/update.conf}"

# Prints a key's value from a conf file, or nothing.
function dock_conf_get() {
    local file="$1" key="$2" line k v
    [ -f "$file" ] || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        line="${line%%#*}"
        [[ "$line" == *=* ]] || continue
        k="${line%%=*}"; v="${line#*=}"
        k="${k//[[:space:]]/}"
        v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"
        v="${v#\"}"; v="${v%\"}"
        [ "$k" = "$key" ] && { printf '%s' "$v"; return 0; }
    done <"$file"
}

# Sets DOCK_UPDATE_URL, DOCK_UPDATE_MODE, DOCK_UPDATE_SIGNERS (array),
# DOCK_SIGN_IDENTITY, DOCK_AWS_PROFILE, DOCK_GHOSTTY_GIT, DOCK_ZIG_URL,
# DOCK_CEF_URL and DOCK_UPDATE_MANAGED (true when any came from the managed file).
function dock_update_config() {
    local key var env value managed
    DOCK_UPDATE_MANAGED=false
    for key in url mode signers sign_identity aws_profile ghostty_git zig_url cef_url; do
        case $key in
        url) var=DOCK_UPDATE_URL; env=GHOSTTY_DOCK_UPDATE_URL ;;
        mode) var=DOCK_UPDATE_MODE; env=GHOSTTY_DOCK_UPDATE_MODE ;;
        signers) var=DOCK_SIGNERS_TEXT; env=GHOSTTY_DOCK_SIGNERS ;;
        sign_identity) var=DOCK_SIGN_IDENTITY; env=GHOSTTY_DOCK_SIGN_ID ;;
        aws_profile) var=DOCK_AWS_PROFILE; env=GHOSTTY_DOCK_AWS_PROFILE ;;
        ghostty_git) var=DOCK_GHOSTTY_GIT; env=GHOSTTY_DOCK_GHOSTTY_GIT ;;
        zig_url) var=DOCK_ZIG_URL; env=GHOSTTY_DOCK_ZIG_URL ;;
        cef_url) var=DOCK_CEF_URL; env=GHOSTTY_DOCK_CEF_URL ;;
        esac
        managed=$(dock_conf_get "$DOCK_MANAGED_CONF" "$key")
        if [ -n "$managed" ]; then
            value="$managed"
            DOCK_UPDATE_MANAGED=true
        elif [ -n "${!env:-}" ]; then
            value="${!env}"
        else
            value=$(dock_conf_get "$DOCK_USER_CONF" "$key")
        fi
        printf -v "$var" '%s' "$value"
    done
    DOCK_UPDATE_URL="${DOCK_UPDATE_URL%/}"
    DOCK_UPDATE_MODE="${DOCK_UPDATE_MODE:-download}"
    DOCK_UPDATE_SIGNERS=()
    local sha
    for sha in ${DOCK_SIGNERS_TEXT//,/ }; do
        sha=$(tr 'A-F' 'a-f' <<<"${sha//:/}")
        DOCK_UPDATE_SIGNERS+=("$sha")
    done
}

# An error when the config cannot work, else nothing.
function dock_update_config_error() {
    case "$DOCK_UPDATE_MODE" in
    download | build) ;;
    *) echo "mode must be download or build, not '$DOCK_UPDATE_MODE'"; return ;;
    esac
    case "$DOCK_UPDATE_URL" in
    "" | https://* | s3://*) ;;
    *) echo "url must start with https:// or s3://, not '$DOCK_UPDATE_URL'"; return ;;
    esac
    local sha
    for sha in ${DOCK_UPDATE_SIGNERS[@]+"${DOCK_UPDATE_SIGNERS[@]}"}; do
        [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || { echo "signers must be certificate SHA-1s (40 hex digits), not '$sha'"; return; }
    done
}

# Where updates come from, for people: "GitHub" or the mirror's address.
function dock_update_source_name() {
    if [ -z "$DOCK_UPDATE_URL" ]; then echo GitHub; else echo "$DOCK_UPDATE_URL"; fi
}

# Downloads file $1 of the update source (Ghostty-Dock.zip, latest.json) to $2.
# GitHub's latest release, an HTTPS mirror, or an s3:// one through the aws CLI.
function dock_fetch() {
    local name="$1" out="$2" base="$DOCK_UPDATE_URL"
    [ -n "$base" ] || base="https://github.com/andrewbakercloudscale/ghossty-dock/releases/latest/download"
    case "$base" in
    s3://*)
        command -v aws >/dev/null 2>&1 || { echo "the aws CLI is needed to read $base" >&2; return 1; }
        if [ -n "${DOCK_AWS_PROFILE:-}" ]; then
            AWS_PROFILE="$DOCK_AWS_PROFILE" aws s3 cp --only-show-errors "$base/$name" "$out"
        else
            aws s3 cp --only-show-errors "$base/$name" "$out"
        fi
        ;;
    *) curl -fsSL --proto '=https' --tlsv1.2 --max-time 600 -o "$out" "$base/$name" ;;
    esac
}
# ---- end update-config ----
