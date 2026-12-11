#!/bin/sh
set -eu

usage() {
    printf 'Usage: %s [--universal] [--sign IDENTITY] [--output DIR] [--profile PATH]\n' "$0" >&2
    exit 2
}

identity=-
output=
universal=false
profile=
while [ "$#" -gt 0 ]; do
    case "$1" in
        --universal)
            universal=true
            shift
            ;;
        --sign)
            [ "$#" -ge 2 ] && [ -n "$2" ] || usage
            identity=$2
            shift 2
            ;;
        --output)
            [ "$#" -ge 2 ] && [ -n "$2" ] || usage
            output=$2
            shift 2
            ;;
        --profile)
            [ "$#" -ge 2 ] && [ -n "$2" ] || usage
            profile=$2
            shift 2
            ;;
        *) usage ;;
    esac
done
if [ -n "$profile" ]; then
    case "$profile" in
        /*) ;;
        *) profile="$PWD/$profile" ;;
    esac
fi
case "$output" in
    ''|/*) ;;
    *) output="$PWD/$output" ;;
esac

if [ -n "$profile" ]; then
    if [ "$identity" = - ]; then
        printf '%s\n' "A provisioning profile requires --sign with a Developer ID identity." >&2
        exit 2
    fi
    if [ ! -f "$profile" ]; then
        printf 'Provisioning profile not found: %s\n' "$profile" >&2
        exit 2
    fi
    decoded=$(/usr/bin/mktemp)
    trap '/bin/rm -f "$decoded"' EXIT
    if ! /usr/bin/security cms -D -i "$profile" > "$decoded" 2>/dev/null; then
        printf 'Could not read provisioning profile: %s\n' "$profile" >&2
        exit 2
    fi
    team=$(/usr/bin/plutil -extract TeamIdentifier.0 raw -o - "$decoded" 2>/dev/null || true)
    appid=$(/usr/bin/plutil -extract Entitlements.application-identifier raw -o - "$decoded" 2>/dev/null || true)
    if [ -z "$appid" ]; then
        appid=$(/usr/bin/plutil -extract Entitlements.com\\.apple\\.application-identifier raw -o - "$decoded" 2>/dev/null || true)
    fi
    exp=$(/usr/bin/plutil -extract ExpirationDate raw -o - "$decoded" 2>/dev/null || true)
    /bin/rm -f "$decoded"
    trap - EXIT
    if [ "$team" != "D6X5HPDXAG" ] || [ "$appid" != "D6X5HPDXAG.com.thatjuan.slack-remote.helper" ]; then
        printf '%s\n' "Provisioning profile must be for team D6X5HPDXAG and application identifier D6X5HPDXAG.com.thatjuan.slack-remote.helper." >&2
        exit 2
    fi
    case "$exp" in
        *.*) exp="${exp%%.*}Z" ;;
    esac
    exp_epoch=$(/bin/date -u -j -f "%Y-%m-%dT%H:%M:%SZ" "$exp" +%s 2>/dev/null || true)
    now_epoch=$(/bin/date -u +%s)
    if [ -z "$exp_epoch" ] || [ "$exp_epoch" -le "$now_epoch" ]; then
        printf 'Provisioning profile has expired: %s\n' "$profile" >&2
        exit 2
    fi
fi

cd "$(/usr/bin/dirname "$0")/.."
output=${output:-"$PWD/dist"}
if "$universal"; then
    set -- --arch arm64 --arch x86_64 -Xlinker -adhoc_codesign
fi
/usr/bin/swift build -c release "$@" >&2
build_dir=$(/usr/bin/swift build -c release "$@" --show-bin-path)
if "$universal"; then
    for binary in "$build_dir/slack-remote" "$build_dir/SlackRemoteHelper"; do
        case "$(/usr/bin/lipo -archs "$binary")" in
            'arm64 x86_64'|'x86_64 arm64') ;;
            *) printf 'Expected arm64 and x86_64 slices in %s\n' "$binary" >&2; exit 1 ;;
        esac
    done
fi
version=$("$build_dir/slack-remote" --version)

/bin/mkdir -p "$output"
staging=$(/usr/bin/mktemp -d "$output/.build-app.XXXXXXXX")
trap '/bin/rm -rf "$staging"' EXIT
trap 'exit 1' HUP INT TERM
app="$staging/SlackRemote.app"
/bin/mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers"
/bin/cp scripts/app/Info.plist "$app/Contents/Info.plist"
/usr/bin/plutil -insert CFBundleShortVersionString -string "$version" "$app/Contents/Info.plist"
/usr/bin/install -m 755 "$build_dir/SlackRemoteHelper" "$app/Contents/MacOS/SlackRemote"
# The installer and release package copy the bundled CLI. The helper no longer runs it.
/usr/bin/install -m 755 "$build_dir/slack-remote" "$app/Contents/Helpers/slack-remote"

timestamp=--timestamp
if [ "$identity" = - ]; then
    timestamp=--timestamp=none
fi
/usr/bin/codesign --force --options runtime "$timestamp" --sign "$identity" \
    --identifier slack-remote "$app/Contents/Helpers/slack-remote"
if [ -n "$profile" ]; then
    /bin/cp "$profile" "$app/Contents/embedded.provisionprofile"
    /usr/bin/codesign --force --options runtime "$timestamp" --sign "$identity" \
        --entitlements "$PWD/scripts/app/SlackRemote.entitlements" \
        --identifier com.thatjuan.slack-remote.helper "$app"
else
    /usr/bin/codesign --force --options runtime "$timestamp" --sign "$identity" \
        --identifier com.thatjuan.slack-remote.helper "$app"
fi
/usr/bin/codesign --verify --strict --deep "$app"

/bin/rm -rf "$output/SlackRemote.app"
/bin/mv "$app" "$output/SlackRemote.app"
printf '%s\n' "$output/SlackRemote.app"
