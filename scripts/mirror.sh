#!/usr/bin/env bash

# Copies a Ghostty Dock release from GitHub into an organisation's own mirror
# (an S3 bucket, or a folder to serve over HTTPS), optionally re-signed with
# the organisation's own identity, so its Macs never fetch from GitHub.
#
# Run it on one trusted Mac, after reviewing the release. It downloads the
# release, checks its checksums and that the maintainer signed it, re-signs
# and notarizes it if asked, and writes what get.sh and the app's Update
# button read:
#
#   Ghostty-Dock.zip (+ .sha256)          the ready-built app, for mode = download
#   Ghostty-Dock-src.tar.gz (+ .sha256)   its source, for mode = build
#   get.sh                                the installer, to bootstrap Macs from the mirror
#   latest.json                           the newest version, written last
#   update.conf                           a ready config for these Macs (e.g. deploy by MDM)
#
# Each file is also kept under its version (Ghostty-Dock-1.0.316.zip ...).

SCRIPT_NAME=$(basename "$0")
ROOT=$(cd "$(dirname "$0")/.." && pwd)
DEPENDENCIES=(curl ditto shasum codesign jq tar)
REPO="andrewbakercloudscale/ghossty-dock"

function usage() {
    cat <<EOM

Copies a Ghostty Dock release from GitHub into your own mirror.

usage: ${SCRIPT_NAME} (--to s3://bucket/prefix | --out DIR) [options]

options:
    --to S3URL             Upload to this S3 location (needs the aws CLI)
    --out DIR              Write the files to DIR instead, to serve or upload yourself
    --url URL              The address Macs read the mirror from, for update.conf
                           (default: the --to location)
    --version VERSION      The release to copy, e.g. 1.0.316 (default: the latest)
    --sign IDENTITY        Re-sign the app with this identity, e.g.
                           "Developer ID Application: Example Ltd (AB12CD34EF)"
    --notary-profile NAME  Notarize the re-signed app with this notarytool profile
                           (xcrun notarytool store-credentials)
    --aws-profile NAME     The AWS profile to upload with
    -h|--help              Show this help message

dependencies: ${DEPENDENCIES[@]} (aws for --to)

EOM
    exit 1
}

function say() {
    printf '\033[1;34m==>\033[0m %s\n' "$*"
}

function die() {
    printf '\033[0;31mError:\033[0m %s\n' "$*" >&2
    exit 1
}

# Release asset $1 of tag $2 to file $3; false when it is not there.
function asset() {
    curl -fsSL --proto '=https' --tlsv1.2 -o "$3" "https://github.com/$REPO/releases/download/$2/$1"
}

# File $1 must match the SHA-256 in $1.sha256.
function check_sum() {
    local want got
    want=$(awk '{print $1; exit}' "$1.sha256")
    got=$(shasum -a 256 "$1" | awk '{print $1}')
    [[ "$want" =~ ^[0-9a-f]{64}$ ]] && [ "$want" = "$got" ] || die "$(basename "$1") does not match its checksum"
}

# The SHA-1 of the certificate that signed app $1.
function leaf_of() {
    local certs leaf
    certs=$(mktemp -d) || return 1
    (cd "$certs" && codesign -d --extract-certificates=cert "$1" 2>/dev/null) &&
        leaf=$(shasum -a 1 "$certs/cert0" | awk '{print $1}')
    rm -rf "$certs"
    echo "$leaf"
}

function main() {
    local to="" out="" url="" version="" identity="" notary="" aws_profile=""
    while [ $# -gt 0 ]; do
        case "$1" in
        --to) to="${2%/}"; shift ;;
        --out) out="$2"; shift ;;
        --url) url="${2%/}"; shift ;;
        --version) version="${2#v}"; shift ;;
        --sign) identity="$2"; shift ;;
        --notary-profile) notary="$2"; shift ;;
        --aws-profile) aws_profile="$2"; shift ;;
        -h | --help) usage ;;
        *) echo "Unknown option: $1" >&2; usage ;;
        esac
        shift
    done
    [ -n "$to" ] || [ -n "$out" ] || usage
    [ -z "$to" ] || [[ "$to" == s3://* ]] || die "--to takes an s3:// location"
    [ -z "$notary" ] || [ -n "$identity" ] || die "--notary-profile needs --sign"
    local cmd
    for cmd in "${DEPENDENCIES[@]}"; do
        command -v "$cmd" >/dev/null 2>&1 || die "$cmd is required"
    done
    [ -z "$to" ] || command -v aws >/dev/null 2>&1 || die "the aws CLI is required for --to"
    if [ -n "$identity" ] && ! security find-identity -v -p codesigning | grep -qF "\"$identity\""; then
        die "'$identity' is not a valid codesigning identity in this Mac's keychain"
    fi

    local tmp
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/ghostty-dock-mirror.XXXXXX") || die "could not make a temporary folder"
    trap 'rm -rf "$tmp"' EXIT
    local stage="$tmp/out"
    mkdir -p "$stage" || exit 1

    # The release.
    local tag
    if [ -n "$version" ]; then
        tag="v$version"
    else
        tag=$(curl -fsSL --proto '=https' "https://api.github.com/repos/$REPO/releases/latest" | jq -r '.tag_name // empty') ||
            die "could not ask GitHub for its latest release"
        [ -n "$tag" ] || die "GitHub has no release"
        version="${tag#v}"
    fi
    say "Copying Ghostty Dock $version"
    asset Ghostty-Dock.zip "$tag" "$tmp/Ghostty-Dock.zip" && asset Ghostty-Dock.zip.sha256 "$tag" "$tmp/Ghostty-Dock.zip.sha256" ||
        die "release $tag has no Ghostty-Dock.zip"
    check_sum "$tmp/Ghostty-Dock.zip"
    local has_src=false
    if asset Ghostty-Dock-src.tar.gz "$tag" "$tmp/Ghostty-Dock-src.tar.gz" &&
        asset Ghostty-Dock-src.tar.gz.sha256 "$tag" "$tmp/Ghostty-Dock-src.tar.gz.sha256"; then
        check_sum "$tmp/Ghostty-Dock-src.tar.gz"
        has_src=true
    else
        printf '\033[0;33mWarning:\033[0m release %s has no source bundle (older than 1.0.317): Macs set to build cannot use it\n' "$tag" >&2
    fi

    # The maintainer's signature, checked against this clone's get.sh.
    ditto -x -k "$tmp/Ghostty-Dock.zip" "$tmp/unzipped" || die "the zip is not valid"
    local app="$tmp/unzipped/Ghostty Dock/Ghostty Dock.app"
    [ -d "$app" ] || die "the zip does not hold Ghostty Dock"
    codesign --verify --deep --strict "$app" 2>/dev/null || die "the app's signature is broken"
    local maintainers req="" sha
    maintainers=$(sed -n '/^SIGNERS=(/,/^)/p' "$ROOT/get.sh" | grep -oE '[0-9a-f]{40}')
    [ -n "$maintainers" ] || die "no SIGNERS in $ROOT/get.sh"
    for sha in $maintainers; do req+="${req:+ or }certificate leaf = H\"$sha\""; done
    codesign --verify --deep --strict -R "=$req" "$app" 2>/dev/null ||
        die "the app is not signed by the maintainer's certificate ($(leaf_of "$app")); not mirrored"
    say "Signed by the maintainer ($(leaf_of "$app"))"

    if [ -n "$identity" ]; then
        say "Signing with $identity"
        GHOSTTY_DOCK_SIGN_ID="$identity" DOCK_MANAGED_CONF=/nonexistent DOCK_USER_CONF=/nonexistent \
            bash "$ROOT/scripts/sign-local.sh" "$app" || die "re-signing failed"
        if [ -n "$notary" ]; then
            say "Notarizing (a few minutes)"
            (cd "$tmp/unzipped" && ditto -c -k --keepParent "Ghostty Dock/Ghostty Dock.app" "$tmp/notarize.zip") || exit 1
            xcrun notarytool submit "$tmp/notarize.zip" --keychain-profile "$notary" --wait || die "notarization failed"
            xcrun stapler staple "$app" || die "stapling failed"
        fi
    fi
    local leaf
    leaf=$(leaf_of "$app")
    [ -n "$leaf" ] || die "could not read the app's certificate"

    # What the mirror serves.
    (cd "$tmp/unzipped" && COPYFILE_DISABLE=1 ditto -c -k --keepParent "Ghostty Dock" "$stage/Ghostty-Dock.zip") || exit 1
    cp "$tmp/unzipped/Ghostty Dock/get.sh" "$stage/get.sh" || exit 1
    if $has_src; then
        cp "$tmp/Ghostty-Dock-src.tar.gz" "$stage/Ghostty-Dock-src.tar.gz" || exit 1
    fi
    local f
    for f in Ghostty-Dock.zip Ghostty-Dock-src.tar.gz; do
        [ -f "$stage/$f" ] || continue
        cp "$stage/$f" "$stage/${f/Ghostty-Dock/Ghostty-Dock-$version}" || exit 1
        (cd "$stage" && shasum -a 256 "$f" >"$f.sha256" &&
            shasum -a 256 "${f/Ghostty-Dock/Ghostty-Dock-$version}" >"${f/Ghostty-Dock/Ghostty-Dock-$version}.sha256") || exit 1
    done
    local commit changes='[]'
    commit=$(/usr/libexec/PlistBuddy -c "Print :GhosttyDockCommit" "$app/Contents/Info.plist" 2>/dev/null)
    asset latest.json "$tag" "$tmp/latest.json" 2>/dev/null && changes=$(jq -c '.changes // []' "$tmp/latest.json" 2>/dev/null || echo '[]')
    jq -n --arg v "$version" --arg c "$commit" --arg d "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" --argjson ch "$changes" \
        '{version: $v, commit: $c, published: $d, changes: $ch}' >"$stage/latest.json" || exit 1
    local readers="${url:-$to}"
    {
        echo "# Ghostty Dock updates from this mirror. Install as"
        echo "#   /Library/Application Support/Ghostty Dock/update.conf  (managed: users cannot change it)"
        echo "# or ~/.config/ghostty-dock/update.conf (one user)."
        echo "url = ${readers:-https://<where this folder is served>}"
        echo "mode = download"
        echo "signers = $leaf"
        [ -n "$identity" ] && echo "sign_identity = $identity"
        echo "# mode = build compiles on each Mac (needs Xcode) and signs there with sign_identity."
    } >"$stage/update.conf"

    if [ -n "$out" ]; then
        mkdir -p "$out" || exit 1
        # latest.json last: a reader never sees a version whose files are not there yet.
        for f in "$stage"/*; do [ "$(basename "$f")" = latest.json ] || cp "$f" "$out/" || exit 1; done
        cp "$stage/latest.json" "$out/" || exit 1
        say "Written to $out"
    fi
    if [ -n "$to" ]; then
        local aws=(aws)
        [ -n "$aws_profile" ] && aws=(env AWS_PROFILE="$aws_profile" aws)
        for f in "$stage"/*; do
            [ "$(basename "$f")" = latest.json ] && continue
            "${aws[@]}" s3 cp --only-show-errors "$f" "$to/$(basename "$f")" || die "could not upload $(basename "$f")"
        done
        "${aws[@]}" s3 cp --only-show-errors --cache-control no-cache "$stage/latest.json" "$to/latest.json" ||
            die "could not upload latest.json"
        say "Uploaded to $to"
    fi
    echo
    echo "Macs install from the mirror with:"
    echo "  bash get.sh --url ${readers:-<url>} --signer $leaf${identity:+ --sign-identity \"$identity\"}"
    echo "or with the update.conf written beside it."
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
