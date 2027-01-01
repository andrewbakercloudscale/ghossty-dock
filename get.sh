#! /usr/bin/env bash

# Installs Ghostty Dock from its latest release, or updates it. Run it with
# this one line rather than pasting the file's text into a shell:
#
#     curl -fsSL https://raw.githubusercontent.com/andrewbakercloudscale/ghossty-dock/main/get.sh | bash
#
# Organisations that do not take software from GitHub point it at their own
# mirror (scripts/mirror.sh fills one), and can build on each Mac instead of
# installing the ready-built app, signed with their own identity:
#
#     bash get.sh --url s3://acme-tools/ghostty-dock --build --sign-identity "Developer ID Application: Acme (AB12CD34EF)"
#
# Options given are saved to ~/.config/ghostty-dock/update.conf, so the app's
# Update button uses the same source. A managed
# "/Library/Application Support/Ghostty Dock/update.conf" overrides them.
#
# Every download is checked against the SHA-256 published beside it. A
# ready-built app's signature must be intact and made by a trusted
# certificate (SIGNERS below, or the config's signers) before anything is
# unpacked. Downloaded with curl, the app carries no quarantine flag.
#
# On Linux there is no ready-built app: it downloads the release's source
# (Ghostty-Dock-src.tar.gz, checked against its SHA-256), or clones a branch
# with --git, into ~/.local/share/ghostty-dock-src, and its install.sh builds
# and installs the GTK app (scripts/linux/install.sh). No codesigning there.

DEPENDENCIES=(curl ditto shasum codesign tar)
SCRIPT_NAME=$(basename "${0:-get.sh}")
REPO="andrewbakercloudscale/ghossty-dock"
DEST="$HOME/.local/share/ghostty-dock"
# SHA-1 of the certificates releases are signed with. They live here, in the
# repo, not in the release: a swapped zip would also need a change to this
# file. release.sh refuses to publish an app signed by anything else. Add a
# new certificate here (and release once) before switching to it. A mirror
# re-signed with its own identity lists that certificate in "signers".
# Only the Developer ID: releases from 1.0.419 on are signed with it, and the
# release Mac's own self-signed certificate, which signed earlier ones, is no
# longer trusted (a copy of its key could sign an app every Mac would take).
SIGNERS=(
    66e498d4cb375533069a5346ce6290052f92c971 # Developer ID Application: Andrew Baker (6FFVAKTKNB)
)
# The app in ~/Applications, or in /Applications when dragged there from the disk image.
APP="$HOME/Applications/Ghostty Dock.app"
[ -d "$APP" ] || [ ! -d "/Applications/Ghostty Dock.app" ] || APP="/Applications/Ghostty Dock.app"

function usage() {
    cat <<EOM

Installs or updates Ghostty Dock from its latest release.

usage: ${SCRIPT_NAME} [options]

options:
    --url URL              Take releases from this mirror instead of GitHub:
                           https://bucket.s3.region.amazonaws.com/prefix or s3://bucket/prefix
    --github               Take releases from GitHub again
    --build                Compile on this Mac from the release's source (needs Xcode)
    --download             Install the ready-built app (the default)
    --signer SHA1          Trust apps signed by this certificate (repeat for more;
                           replaces the maintainer's)
    --sign-identity NAME   Sign with this codesigning identity, e.g. your Developer ID
    --aws-profile NAME     The AWS profile s3:// URLs are read with
    --no-open              Do not open the app afterwards
    -h|--help              Show this help message

Options are saved to ${DOCK_USER_CONF:-~/.config/ghostty-dock/update.conf} for later updates.

environment:
    GHOSTTY_DOCK_ZIP_URL   one release zip to install, from anywhere (not saved)
    GHOSTTY_DOCK_INSECURE  1: install that zip even unchecked or unsigned

dependencies: ${DEPENDENCIES[@]}

EOM
    exit 1
}

function say() {
    printf '\033[1;34m==>\033[0m %s\n' "$*"
}

function warn() {
    printf '\033[0;33mWarning:\033[0m %s\n' "$*" >&2
}

function die() {
    printf '\033[0;31mError:\033[0m %s\n' "$*" >&2
    exit 1
}

# A managed config on Linux lives in /etc (the Mac's under /Library).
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

# Writes key = value into the user's update.conf, replacing what was there.
function save_setting() {
    local key="$1" value="$2" file="$DOCK_USER_CONF" tmp
    mkdir -p "$(dirname "$file")" || die "could not create $(dirname "$file")"
    tmp="$file.tmp.$$"
    { [ -f "$file" ] && grep -v -E "^[[:space:]]*$key[[:space:]]*=" "$file"
      [ -n "$value" ] && printf '%s = %s\n' "$key" "$value"; } >"$tmp"
    mv -f "$tmp" "$file" || die "could not write $file"
    [ -n "$(dock_conf_get "$DOCK_MANAGED_CONF" "$key")" ] &&
        warn "$DOCK_MANAGED_CONF sets $key; that wins over what was just saved"
    return 0
}

# File $2 (downloaded as $1) must match the SHA-256 published beside it as $1.sha256.
function verify_checksum() {
    local name="$1" file="$2" want got
    if [ -n "${GHOSTTY_DOCK_ZIP_URL:-}" ]; then
        if ! curl -fsSL --proto '=https' --tlsv1.2 -o "$file.sum" "$GHOSTTY_DOCK_ZIP_URL.sha256"; then
            [ "${GHOSTTY_DOCK_INSECURE:-}" = 1 ] || die "no checksum beside $GHOSTTY_DOCK_ZIP_URL (GHOSTTY_DOCK_INSECURE=1 installs it unchecked)"
            warn "no checksum beside $GHOSTTY_DOCK_ZIP_URL; not verified"
            return 0
        fi
    else
        dock_fetch "$name.sha256" "$file.sum" || die "could not download $name.sha256 from $(dock_update_source_name)"
    fi
    want=$(awk '{print $1; exit}' "$file.sum")
    got=$(shasum -a 256 "$file" | awk '{print $1}')
    [[ "$want" =~ ^[0-9a-f]{64}$ ]] || die "$name.sha256 is not a SHA-256"
    [ "$want" = "$got" ] || die "$name does not match its checksum. Nothing was installed."
    say "Checksum matches ($got)"
}

# The app must be signed by a trusted certificate: the config's signers if
# it names any, else the maintainer's. Never waved through, except a zip
# from GHOSTTY_DOCK_ZIP_URL with no signers configured and GHOSTTY_DOCK_INSECURE=1.
function verify_signer() {
    local app="$1" req="" sha
    local trusted=(${DOCK_UPDATE_SIGNERS[@]+"${DOCK_UPDATE_SIGNERS[@]}"})
    [ ${#trusted[@]} -gt 0 ] || trusted=("${SIGNERS[@]}")
    for sha in "${trusted[@]}"; do
        req+="${req:+ or }certificate leaf = H\"$sha\""
    done
    codesign --verify --deep --strict -R "=$req" "$app" 2>/dev/null && return 0
    if [ -n "${GHOSTTY_DOCK_ZIP_URL:-}" ] && [ ${#DOCK_UPDATE_SIGNERS[@]} -eq 0 ] && [ "${GHOSTTY_DOCK_INSECURE:-}" = 1 ]; then
        warn "$GHOSTTY_DOCK_ZIP_URL is not signed by a known Ghostty Dock certificate (GHOSTTY_DOCK_INSECURE=1)"
        return 0
    fi
    local leaf certs
    certs=$(mktemp -d "${TMPDIR:-/tmp}/ghostty-dock-cert.XXXXXX") &&
        (cd "$certs" && codesign -d --extract-certificates=cert "$app" 2>/dev/null) &&
        leaf=$(shasum -a 1 "$certs/cert0" 2>/dev/null | awk '{print $1}')
    rm -rf "$certs"
    if [ ${#DOCK_UPDATE_SIGNERS[@]} -gt 0 ]; then
        die "the app is signed by certificate ${leaf:-none}, which is not in signers. Nothing was installed."
    fi
    [ -n "$DOCK_UPDATE_URL" ] &&
        die "the app is signed by certificate ${leaf:-none}, not the maintainer's. If your mirror re-signs it, add that certificate: get.sh --signer ${leaf:-<sha1>}. Nothing was installed."
    die "the app is not signed by a known Ghostty Dock certificate. Nothing was installed. If you updated from inside the app, get the newest installer: curl -fsSL https://raw.githubusercontent.com/$REPO/main/get.sh | bash"
}

# The ready-built app: Ghostty-Dock.zip.
function get_app() {
    local tmp="$1"
    if [ -n "${GHOSTTY_DOCK_ZIP_URL:-}" ]; then
        say "Downloading $GHOSTTY_DOCK_ZIP_URL"
        curl -fL --proto '=https' --tlsv1.2 --progress-bar -o "$tmp/Ghostty-Dock.zip" "$GHOSTTY_DOCK_ZIP_URL" ||
            die "could not download $GHOSTTY_DOCK_ZIP_URL"
    else
        say "Downloading Ghostty Dock from $(dock_update_source_name)"
        dock_fetch Ghostty-Dock.zip "$tmp/Ghostty-Dock.zip" ||
            die "could not download Ghostty-Dock.zip from $(dock_update_source_name)"
    fi
    verify_checksum Ghostty-Dock.zip "$tmp/Ghostty-Dock.zip"
    ditto -x -k "$tmp/Ghostty-Dock.zip" "$tmp/unzipped" || die "the download is not a valid zip"
    [ -f "$tmp/unzipped/Ghostty Dock/install.sh" ] && [ -d "$tmp/unzipped/Ghostty Dock/Ghostty Dock.app" ] ||
        die "the download does not hold Ghostty Dock"
    codesign --verify --deep --strict "$tmp/unzipped/Ghostty Dock/Ghostty Dock.app" 2>/dev/null ||
        die "the app's signature is broken: it was changed after it was built. Nothing was installed."
    verify_signer "$tmp/unzipped/Ghostty Dock/Ghostty Dock.app"
}

# The source to build from: Ghostty-Dock-src.tar.gz. A build is signed by
# this Mac, so there is no signature to check; the checksum is what ties it
# to the release.
function get_source() {
    local tmp="$1"
    command -v xcodebuild >/dev/null 2>&1 && xcode-select -p 2>/dev/null | grep -q Xcode ||
        die "building needs Xcode (from the App Store), then: sudo xcode-select -s /Applications/Xcode.app"
    say "Downloading Ghostty Dock's source from $(dock_update_source_name)"
    dock_fetch Ghostty-Dock-src.tar.gz "$tmp/src.tar.gz" ||
        die "could not download Ghostty-Dock-src.tar.gz from $(dock_update_source_name)"
    verify_checksum Ghostty-Dock-src.tar.gz "$tmp/src.tar.gz"
    mkdir -p "$tmp/unzipped" && tar -xzf "$tmp/src.tar.gz" -C "$tmp/unzipped" || die "the source is not a valid tar.gz"
    [ -f "$tmp/unzipped/Ghostty Dock/install.sh" ] && [ -f "$tmp/unzipped/Ghostty Dock/source.env" ] ||
        die "the download does not hold Ghostty Dock's source"
    # Ghostty, Zig and Chromium from the last build: not fetched again.
    [ -d "$DEST/vendor" ] && [ -f "$DEST/source.env" ] && mv "$DEST/vendor" "$tmp/unzipped/Ghostty Dock/vendor"
    return 0
}

# ---- Linux ----
LINUX_SRC_DEST="${XDG_DATA_HOME:-$HOME/.local/share}/ghostty-dock-src"
LINUX_APP_BIN="${XDG_DATA_HOME:-$HOME/.local/share}/ghostty-dock/bin/ghostty"

function linux_usage() {
    cat <<EOM

Installs or updates Ghostty Dock on Linux, built from source.

usage: ${SCRIPT_NAME} [options]

options:
    --url URL              Take releases from this mirror instead of GitHub
                           (https://... or s3://bucket/prefix)
    --github               Take releases from GitHub again
    --git URL              Clone this repository instead of downloading a release
    --branch NAME          With --git: the branch (default linux-gtk)
    --aws-profile NAME     The AWS profile s3:// URLs are read with
    --no-open              Do not open the app afterwards
    -h|--help              Show this help message

Options except --git and --branch are saved to ${DOCK_USER_CONF} for later updates.
There is no ready-built Linux app: every install builds (several minutes the first time).

environment:
    GHOSTTY_DOCK_ZIP_URL   one release archive (.zip or .tar.gz) to install, from anywhere

dependencies: curl tar jq sha256sum (and git with --git), plus the build's:
    sudo apt install jq python3 git curl tar xz-utils pkg-config gettext libxml2-utils build-essential \\
        python3-gi python3-venv gir1.2-gtk-4.0 gir1.2-adw-1 libgtk-4-dev libadwaita-1-dev libwebkitgtk-6.0-dev \\
        libgtk4-layer-shell-dev libfontconfig-dev   (Ubuntu 25.04 or newer: Ghostty 1.4 needs libadwaita 1.7)

EOM
    exit 1
}

# File $2 (downloaded as $1) must match the SHA-256 published beside it.
function linux_verify_checksum() {
    local name="$1" file="$2" want got
    if [ -n "${GHOSTTY_DOCK_ZIP_URL:-}" ]; then
        if ! curl -fsSL --proto '=https' --tlsv1.2 -o "$file.sum" "$GHOSTTY_DOCK_ZIP_URL.sha256"; then
            [ "${GHOSTTY_DOCK_INSECURE:-}" = 1 ] || die "no checksum beside $GHOSTTY_DOCK_ZIP_URL (GHOSTTY_DOCK_INSECURE=1 installs it unchecked)"
            warn "no checksum beside $GHOSTTY_DOCK_ZIP_URL; not verified"
            return 0
        fi
    else
        dock_fetch "$name.sha256" "$file.sum" || die "could not download $name.sha256 from $(dock_update_source_name)"
    fi
    want=$(awk '{print $1; exit}' "$file.sum")
    got=$(sha256sum "$file" | awk '{print $1}')
    [[ "$want" =~ ^[0-9a-f]{64}$ ]] || die "$name.sha256 is not a SHA-256"
    [ "$want" = "$got" ] || die "$name does not match its checksum. Nothing was installed."
    say "Checksum matches ($got)"
}

# Unpacks archive $1 into $2 (.zip or .tar.gz).
function linux_unpack() {
    mkdir -p "$2" || return 1
    if [ "$(head -c 2 "$1")" = PK ]; then
        command -v unzip >/dev/null 2>&1 || die "unzip is needed for a .zip (sudo apt install unzip)"
        unzip -q "$1" -d "$2"
    else
        tar -xzf "$1" -C "$2"
    fi
}

function linux_main() {
    local open=true git_url="" branch=linux-gtk cmd
    while [ $# -gt 0 ]; do
        case "$1" in
        --no-open) open=false ;;
        --url) [ -n "${2:-}" ] || linux_usage; save_setting url "${2%/}"; shift ;;
        --github) save_setting url "" ;;
        --build | --download) save_setting mode build ;;
        --git) [ -n "${2:-}" ] || linux_usage; git_url="$2"; shift ;;
        --branch) [ -n "${2:-}" ] || linux_usage; branch="$2"; shift ;;
        --signer | --sign-identity) [ -n "${2:-}" ] || linux_usage
            warn "$1 is for macOS codesigning; ignored on Linux"; shift ;;
        --aws-profile) [ -n "${2:-}" ] || linux_usage; save_setting aws_profile "$2"; shift ;;
        -h | --help) linux_usage ;;
        *) echo "Unknown option: $1" >&2; linux_usage ;;
        esac
        shift
    done
    case "$(uname -m)" in
    x86_64 | amd64 | aarch64 | arm64) ;;
    *) die "Ghostty Dock builds on x86_64 and arm64 Linux, not $(uname -m)." ;;
    esac
    for cmd in curl tar jq sha256sum; do
        command -v "$cmd" >/dev/null 2>&1 || die "$cmd is required (sudo apt install curl tar jq coreutils)"
    done
    [ -z "$git_url" ] || command -v git >/dev/null 2>&1 || die "git is required for --git (sudo apt install git)"
    dock_update_config
    local err
    err=$(dock_update_config_error)
    [ -z "$err" ] || die "update.conf: $err"

    local tmp
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/ghostty-dock.XXXXXX") || die "could not make a temporary folder"
    trap 'rm -rf "$tmp"' EXIT
    local src="$tmp/unzipped/Ghostty Dock"
    if [ -n "${GHOSTTY_DOCK_ZIP_URL:-}" ]; then
        say "Downloading $GHOSTTY_DOCK_ZIP_URL"
        curl -fL --proto '=https' --tlsv1.2 --progress-bar -o "$tmp/archive" "$GHOSTTY_DOCK_ZIP_URL" ||
            die "could not download $GHOSTTY_DOCK_ZIP_URL"
        linux_verify_checksum "$(basename "$GHOSTTY_DOCK_ZIP_URL")" "$tmp/archive"
        linux_unpack "$tmp/archive" "$tmp/unzipped" || die "the download is not a valid archive"
    elif [ -n "$git_url" ]; then
        say "Cloning $git_url ($branch)"
        mkdir -p "$tmp/unzipped" && git clone -q --branch "$branch" "$git_url" "$src" ||
            die "could not clone $git_url (branch $branch)"
    else
        say "Downloading Ghostty Dock's source from $(dock_update_source_name)"
        dock_fetch Ghostty-Dock-src.tar.gz "$tmp/src.tar.gz" ||
            die "could not download Ghostty-Dock-src.tar.gz from $(dock_update_source_name)"
        linux_verify_checksum Ghostty-Dock-src.tar.gz "$tmp/src.tar.gz"
        linux_unpack "$tmp/src.tar.gz" "$tmp/unzipped" || die "the source is not a valid tar.gz"
    fi
    [ -f "$src/install.sh" ] || die "the download does not hold Ghostty Dock"
    [ -f "$src/scripts/linux/install.sh" ] || [ -x "$src/app/bin/ghostty" ] ||
        die "this Ghostty Dock has no Linux build (scripts/linux); try --git with the linux-gtk branch"

    # Zig, Ghostty and the build cache from the last build: not fetched again.
    [ -d "$LINUX_SRC_DEST/vendor" ] && [ ! -e "$src/vendor" ] && mv "$LINUX_SRC_DEST/vendor" "$src/vendor"
    say "Unpacking into $LINUX_SRC_DEST"
    mkdir -p "$(dirname "$LINUX_SRC_DEST")" || die "could not create $(dirname "$LINUX_SRC_DEST")"
    rm -rf "$LINUX_SRC_DEST.new" && mv "$src" "$LINUX_SRC_DEST.new" || die "could not unpack"
    rm -rf "$LINUX_SRC_DEST" && mv "$LINUX_SRC_DEST.new" "$LINUX_SRC_DEST" || die "could not replace $LINUX_SRC_DEST"

    say "Building and installing (the first build takes several minutes)"
    bash "$LINUX_SRC_DEST/install.sh" || die "install.sh failed (see above)"
    if ! command -v claude >/dev/null 2>&1 && [ ! -x "$HOME/.local/bin/claude" ]; then
        echo
        echo "Ghostty Dock shows Claude Code sessions. Claude Code is not installed yet:"
        echo "  curl -fsSL https://claude.ai/install.sh | bash"
    fi
    if $open && [ -x "$LINUX_APP_BIN" ] && { [ -n "${DISPLAY:-}" ] || [ -n "${WAYLAND_DISPLAY:-}" ]; }; then
        say "Opening Ghostty Dock"
        setsid -f "$LINUX_APP_BIN" --gtk-single-instance=true </dev/null >/dev/null 2>&1 || warn "could not open $LINUX_APP_BIN"
    fi
}
# ---- end Linux ----

function main() {
    if [ "$(uname -s)" = Linux ]; then
        linux_main "$@"
        return
    fi
    local open=true cmd
    for cmd in curl ditto shasum codesign tar; do
        command -v "$cmd" >/dev/null 2>&1 || die "$cmd is required"
    done
    while [ $# -gt 0 ]; do
        case "$1" in
        --no-open) open=false ;;
        --url) [ -n "${2:-}" ] || usage; save_setting url "${2%/}"; shift ;;
        --github) save_setting url "" ;;
        --build) save_setting mode build ;;
        --download) save_setting mode download ;;
        --signer) [ -n "${2:-}" ] || usage
            local have
            have=$(dock_conf_get "$DOCK_USER_CONF" signers)
            save_setting signers "${have:+$have,}$2"; shift ;;
        --sign-identity) [ -n "${2:-}" ] || usage; save_setting sign_identity "$2"; shift ;;
        --aws-profile) [ -n "${2:-}" ] || usage; save_setting aws_profile "$2"; shift ;;
        -h | --help) usage ;;
        *) echo "Unknown option: $1" >&2; usage ;;
        esac
        shift
    done
    [ "$(uname -s)" = Darwin ] || die "Ghostty Dock runs on macOS only."
    [ "$(uname -m)" = arm64 ] || die "Ghostty Dock needs a Mac with Apple silicon (M1 or newer)."
    command -v jq >/dev/null 2>&1 ||
        die "jq is needed (macOS 15 and later include it). On older macOS: brew install jq, then run this again."
    dock_update_config
    local err
    err=$(dock_update_config_error)
    [ -z "$err" ] || die "update.conf: $err"
    if [ -n "$DOCK_SIGN_IDENTITY" ] && ! security find-identity -v -p codesigning 2>/dev/null | grep -qF "\"$DOCK_SIGN_IDENTITY\""; then
        die "sign_identity '$DOCK_SIGN_IDENTITY' is not a valid codesigning identity in this Mac's keychain"
    fi
    export GHOSTTY_DOCK_SIGN_ID="$DOCK_SIGN_IDENTITY"

    local tmp
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/ghostty-dock.XXXXXX") || die "could not make a temporary folder"
    trap 'rm -rf "$tmp"' EXIT

    if [ "$DOCK_UPDATE_MODE" = build ] && [ -z "${GHOSTTY_DOCK_ZIP_URL:-}" ]; then
        get_source "$tmp"
    else
        get_app "$tmp"
    fi

    say "Unpacking into $DEST"
    mkdir -p "$(dirname "$DEST")" || die "could not create $(dirname "$DEST")"
    rm -rf "$DEST.new" && mv "$tmp/unzipped/Ghostty Dock" "$DEST.new" || die "could not unpack"
    rm -rf "$DEST" && mv "$DEST.new" "$DEST" || die "could not replace $DEST"

    if [ "$DOCK_UPDATE_MODE" = build ] && [ -z "${GHOSTTY_DOCK_ZIP_URL:-}" ]; then
        say "Building and installing (the first build takes several minutes)"
    else
        say "Installing"
    fi
    # A release's installer runs from inside the app, where the signature just
    # checked covers it: the zip's loose install.sh has only the checksum
    # published beside it (2026-12-22 review). A build from source has no
    # signed app, and older releases no copy inside.
    local setup="$DEST/Ghostty Dock.app/Contents/Resources/setup/install.sh"
    if [ -f "$setup" ]; then
        DOCK_SOURCE_APP="$DEST/Ghostty Dock.app" bash "$setup" || die "install.sh failed (see above)"
    else
        bash "$DEST/install.sh" || die "install.sh failed (see above)"
    fi

    if ! command -v claude >/dev/null 2>&1 && [ ! -x "$HOME/.local/bin/claude" ]; then
        echo
        echo "Ghostty Dock shows Claude Code sessions. Claude Code is not installed yet:"
        echo "  curl -fsSL https://claude.ai/install.sh | bash"
    fi
    if $open; then
        say "Opening Ghostty Dock"
        open "$APP" || die "could not open $APP"
    fi
}

if [[ "${BASH_SOURCE[0]:-}" == "${0}" ]] || [ -z "${BASH_SOURCE[0]:-}" ]; then
    main "$@"
fi
