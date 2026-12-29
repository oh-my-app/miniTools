#!/bin/bash
# Standalone installer for Apple Silicon macOS. No package manager or developer tools.
set -euo pipefail
original_path=${PATH:-}
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
unset CDPATH UNZIP UNZIPOPT ZIPINFO ZIPINFOOPT
umask 022
releases=https://github.com/oh-my-brew/miniTools/releases
assets=https://release-assets.githubusercontent.com/github-production-release-asset/1304844492/
team='566UG6DQ7E'
bundle=com.omzcj.minitools

fail() { printf 'miniTools: %s\n' "$*" >&2; exit 1; }
present() { [[ -e "$1" || -L "$1" ]]; }
plist() { plutil -extract "$2" raw -o - "$1"; }

# Never follow an unvalidated redirect. Ignore proxy CONNECT and retry headers.
request() {
    local url=$1 output=$2 limit=$3
    shift 3
    curl -q --fail --proto '=https' --globoff --connect-timeout 10 --max-time 120 \
        --retry 2 --max-filesize "$limit" --dump-header "$work/headers" -o "$output" "$@" "$url" || return 1
    awk '
        { sub(/\r$/, "") }
        /^HTTP\// {
            if ($2 !~ /^[0-9][0-9][0-9]$/) exit 1
            status=$2; count=0; location=""
        }
        tolower($1)=="location:" { if (NF!=2) exit 1; location=$2; count++ }
        END {
            if (status==200 && !count) print "ok"
            else if (status==302 && count==1) print location
            else exit 1
        }
    ' "$work/headers"
}

fetch_asset() {
    local name=$1 limit=$2 progress=$3 response path="$work/$1"
    response=$(request "$releases/download/v$version/$name" "$path" "$limit" "$progress")
    if [[ "$response" != ok ]]; then
        [[ "$response" == "$assets"* && ${response#"$assets"} =~ ^[a-f0-9-]+\?[a-zA-Z0-9_%=.+~:\;\&-]+$ ]] || fail 'Unexpected GitHub asset redirect.'
        response=$(request "$response" "$path" "$limit" "$progress")
    fi
    [[ "$response" == ok && -s "$path" && $(wc -c < "$path") -le $limit ]] || fail 'Invalid asset response.'
}

validate_version() {
    [[ "$1" =~ ^[0-9]{6}\.[1-9][0-9]*$ ]] || fail 'Expected a stable miniTools version.'
}

download() {
    local latest manifest name hash
    latest=$(request "$releases/latest" /dev/null 65536 --head --silent --show-error)
    version=${latest#"$releases/tag/v"}
    [[ "$latest" == "$releases/tag/v$version" ]] || fail 'Unexpected Latest release.'
    validate_version "$version"
    name="miniTools-$version.zip"
    manifest="$work/release-manifest.json"
    fetch_asset release-manifest.json 65536 --silent
    fetch_asset "$name.sha256" 1024 --silent
    hash=$(plist "$manifest" sha256)
    [[ $(plist "$manifest" product) == miniTools && $(plist "$manifest" stable_tag) == "v$version" &&
       $(plist "$manifest" version) == "$version" && $(plist "$manifest" asset) == "$name" &&
       "$hash" =~ ^[a-f0-9]{64}$ ]] || fail 'Invalid release manifest.'
    printf '%s  %s\n' "$hash" "$name" | cmp -s - "$work/$name.sha256" || fail 'Unexpected checksum asset.'
    printf 'Downloading miniTools %s…\n' "$version" >&2
    fetch_asset "$name" 134217728 --progress-bar
    archive="$work/$name"
    [[ $(shasum -a 256 "$archive" | awk '{print $1}') == "$hash" ]] || fail 'ZIP checksum mismatch.'
}

# Stream individual entries into a private directory. The ZIP never chooses an
# extraction destination. Recreate only Sparkle's known links, after all files.
unpack() {
    local zip=$1 dest=$2 mode size path target expected framework
    framework=miniTools.app/Contents/Frameworks/Sparkle.framework
    unzip -Z -l "$zip" | awk '
        NR==1 { next }
        NR==2 { count=$NF; if (count !~ /^[0-9]+$/ || count<1 || count>4096) exit 1; next }
        NR==count+3 { next }
        {
            if (NF!=10 || $4 !~ /^[0-9]+$/ || ($1 !~ /^[-dl]/) ||
                $10 !~ /^miniTools[.]app\/(Contents(\/[A-Za-z0-9+_.-]+)*\/?)?$/ ||
                $10 ~ /\/[.][.]?(\/|$)/ || length($10)>512) exit 1
            key=tolower($10); sub(/\/$/, "", key)
            if (seen[key]++ || (total+=$4)>268435456) exit 1
            if (substr($1,1,1)=="d" && ($4!=0 || $10 !~ /\/$/)) exit 1
            print $1, $4, $10
        }
        END { if (NR!=count+3) exit 1 }
    ' > "$dest/list" || fail 'Unsafe or unsupported ZIP layout.'
    : > "$dest/links"
    while read -r mode size path; do
        target="$dest/$path"
        case "$mode" in
            d*) mkdir -p "$target" ;;
            l*)
                case "$path" in
                    "$framework/Versions/Current") expected=B ;;
                    "$framework/"*)
                        case "${path#"$framework/"}" in
                            Headers|PrivateHeaders|Resources|Autoupdate|Updater.app|XPCServices|Modules|Sparkle) expected="Versions/Current/${path##*/}" ;;
                            *) fail 'Unexpected framework link.' ;;
                        esac ;;
                    *) fail 'Unsafe ZIP link.' ;;
                esac
                [[ $size -eq ${#expected} ]] || fail 'Invalid ZIP link length.'
                unzip -p "$zip" "$path" | cmp -s - <(printf %s "$expected") || fail 'Unsafe framework link.'
                printf '%s %s\n' "$expected" "$path" >> "$dest/links" ;;
            -*)
                mkdir -p "${target%/*}"
                (set -C; ulimit -f $((size / 512 + 1)); unzip -p "$zip" "$path" > "$target")
                [[ $(wc -c < "$target") -eq $size ]] || fail 'Unexpected ZIP entry size.'
                if [[ ${mode:3:1} == x ]]; then chmod 755 "$target"; fi ;;
            *) fail 'Unexpected ZIP entry.' ;;
        esac
    done < "$dest/list"
    while read -r expected path; do
        ! present "$dest/$path" || fail 'Conflicting framework link.'
        ln -s "$expected" "$dest/$path"
    done < "$dest/links"
}

verify_identity() {
    local item=$1 identifier=$2
    codesign --verify --strict -R="anchor apple generic and identifier \"$identifier\" and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"$team\"" "$item"
}

verify_app() {
    local app=$1 info="$1/Contents/Info.plist" build verdict image
    [[ -d "$app" && ! -L "$app" && $(plist "$info" CFBundleIdentifier) == "$bundle" ]] || fail 'Unknown application at destination.'
    verify_identity "$app" "$bundle"
    codesign --verify --strict --deep "$app"
    if [[ $# -eq 1 ]]; then return; fi
    build=$(plist "$info" CFBundleVersion)
    [[ $(plist "$info" CFBundleShortVersionString) == "$2.0" && "$build" == "20$2."* && ${build##*.} =~ ^[1-9][0-9]*$ && "$build" == "20$2.${build##*.}" ]] || fail 'Unexpected app version.'
    [[ -x "$app/Contents/Helpers/omcli" ]] || fail 'Latest release does not include the omcli launcher yet. Existing installation preserved.'
    for image in MacOS/MiniTools MacOS/MiniToolsPowerHelper Helpers/omcli; do
        [[ -f "$app/Contents/$image" && ! -L "$app/Contents/$image" && -x "$app/Contents/$image" ]] || fail 'Missing executable.'
        case $(file -b "$app/Contents/$image") in
            'Mach-O 64-bit executable arm64'*|'Mach-O 64-bit arm64 executable'*) ;;
            *) fail 'Expected an arm64 executable.' ;;
        esac
    done
    verify_identity "$app/Contents/MacOS/MiniToolsPowerHelper" "$bundle.power-helper"
    verify_identity "$app/Contents/Helpers/omcli" "$bundle.omcli"
    verdict=$(spctl --assess --type execute --verbose=4 "$app" 2>&1) || fail 'Gatekeeper rejected the application.'
    [[ "$verdict" == *'source=Notarized Developer ID'* ]] || fail 'Missing Apple notarization.'
}

check_link() {
    if present "$link"; then
        [[ -L "$link" && $(readlink "$link") == "$launcher" ]] || fail "Existing $link left untouched. Move it yourself before retrying."
    fi
}

cask_managed() {
    [[ -d /opt/homebrew/Caskroom/minitools || -d /usr/local/Caskroom/minitools ]]
}

install_app() {
    local directory mode previous
    for directory in "$HOME/.local" "$HOME/.local/bin"; do
        if ! present "$directory"; then mkdir -m 755 "$directory"; fi
        [[ -d "$directory" && ! -L "$directory" && -O "$directory" ]] || fail 'Unsafe user command directory.'
        mode=$(stat -f '%Lp' "$directory")
        (( (8#$mode & 022) == 0 )) || fail 'User command directory is writable by others.'
    done
    incoming=
    mkdir "$install_lock" || fail 'Another installation is in progress. Check /Applications before retrying.'
    locked=1
    check_link
    incoming=$(stat -f '%d:%i' "$work/miniTools.app")
    if cask_managed; then
        fail 'Homebrew manages this installation. Migrate the Cask manually before retrying. Nothing was uninstalled.'
    fi
    if present "$app"; then
        previous=$(stat -f '%d:%i' "$app")
        verify_app "$app"
        mkdir "$work/previous"
        mv "$app" "$work/previous/"
        [[ $(stat -f '%d:%i' "$work/previous/miniTools.app") == "$previous" ]] || fail 'Existing installation changed.'
    fi
    # Move into the parent with no-clobber. Never nest inside a destination
    # created by another installer or Sparkle after the preflight.
    mv -n "$work/miniTools.app" "${app%/*}/"
    [[ $(stat -f '%d:%i' "$app") == "$incoming" ]] || fail 'Application changed during installation.'
    if ! present "$link"; then ln -s "$launcher" "${link%/*}/"; fi
    check_link
    [[ -x "$link" ]] || fail 'Launcher link unavailable.'
    committed=1
}

cleanup() {
    local status=$?
    trap - EXIT HUP INT TERM
    set +e
    if [[ $locked == 1 ]]; then
        if [[ $committed == 0 ]]; then
            if [[ -n ${incoming:-} && -d "$app" && ! -L "$app" && $(stat -f '%d:%i' "$app") == "$incoming" ]]; then
                mv "$app" "$work/failed.app"
            fi
            if present "$work/previous/miniTools.app" && ! present "$app"; then
                mv -n "$work/previous/miniTools.app" "${app%/*}/"
            fi
        fi
        rmdir "$install_lock"
    fi
    if [[ $committed == 0 ]] && present "$work/previous/miniTools.app"; then
        printf 'Previous installation preserved at %s/previous/miniTools.app\n' "$work" >&2
        exit 1
    fi
    rm -rf "$work"
    exit "$status"
}

main() {
    [[ $(uname -s) == Darwin && $(uname -m) == arm64 && $(sw_vers -productVersion | cut -d. -f1) -ge 26 ]] || fail 'Requires Apple Silicon and macOS 26 or later.'
    committed=0
    locked=0
    if [[ $# == 3 && $1 == --verify-archive ]]; then
        # Release CI validates the actual notarized ZIP without installing anything.
        work=$(mktemp -d "${TMPDIR:-/tmp}/miniTools-verify.XXXXXXXX")
        trap cleanup EXIT
        validate_version "$3"
        unpack "$2" "$work"
        verify_app "$work/miniTools.app" "$3"
        return
    fi
    [[ $# == 0 && $EUID != 0 && $HOME == /* && -d $HOME && -O $HOME ]] || fail 'Run as your login user without sudo.'
    app=/Applications/miniTools.app
    install_lock=/Applications/.miniTools-install.lock
    launcher="$app/Contents/Helpers/omcli"
    link="$HOME/.local/bin/omcli"
    [[ -d /Applications && ! -L /Applications && -w /Applications ]] || fail 'Write access to /Applications is required.'
    work=$(mktemp -d /Applications/.miniTools-install.XXXXXXXX)
    trap cleanup EXIT
    trap 'exit 1' HUP INT TERM
    download
    unpack "$archive" "$work"
    verify_app "$work/miniTools.app" "$version"
    install_app
    printf 'Installed miniTools %s and linked %s\n' "$version" "$link"
    if [[ $(PATH="$original_path" command -v omcli || true) != "$link" ]]; then
        printf '%s\n' "To prefer this launcher, run: export PATH=\"\$HOME/.local/bin:\$PATH\"" >&2
    fi
}

main "$@"
