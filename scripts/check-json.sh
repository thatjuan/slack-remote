#!/bin/sh
set -eu

if [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; then
    printf 'Usage: %s DEST [QUERY]\n' "$0" >&2
    exit 2
fi

binary=${SLACK_REMOTE_BIN:-slack-remote}
destination=$1
query=${2:-slack-remote test}

check() {
    # Capture the command status separately so a parser cannot mask it.
    output=$("$binary" "$@") || return "$?"
    if ! printf '%s\n' "$output" | jq -es 'length == 1 and .[0].ok == true' >/dev/null; then
        printf 'Invalid success response from %s\n' "$*" >&2
        return 1
    fi
}

check dest list
if ! team=$(printf '%s\n' "$output" | jq -er --arg name "$destination" '.result.destinations[$name].team'); then
    printf 'Unknown destination: %s\n' "$destination" >&2
    exit 1
fi

check doctor
check accounts list
check whoami --team "$team"
check read --dest "$destination" --limit 5
check channels --team "$team" --source member --allow-partial
check channels --team "$team" --source all --allow-partial
check members --dest "$destination" --allow-partial
check people --team "$team" --allow-partial
check search --query "$query" --in "$destination" --allow-partial
check search --query "$query" --type files --in "$destination" --allow-partial
