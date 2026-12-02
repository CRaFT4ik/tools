#!/bin/sh
set -eu

binary=$1
"$binary" --help | grep -q -- '--smooth'

"$binary" --cli --smooth &
pid=$!
trap 'kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true' EXIT
trap 'exit 1' HUP INT TERM

has_assertion() {
    snapshot=$(/usr/bin/pmset -g assertions) || return 2
    printf '%s\n' "$snapshot" |
        grep -E "pid[[:space:]]+$pid\(" |
        grep 'PreventUserIdleDisplaySleep' |
        grep -q 'Mac Unsleep'
}

for second in 1 2 3 4 5; do
    if has_assertion; then
        break
    fi
    if ! kill -0 "$pid" 2>/dev/null; then
        printf '%s\n' 'Mac Unsleep exited before acquiring a power assertion.' >&2
        exit 1
    fi
    sleep 1
done
if ! has_assertion; then
    printf '%s\n' 'Mac Unsleep power assertion was not found.' >&2
    exit 1
fi

kill "$pid"
wait "$pid" 2>/dev/null || true
trap - EXIT

if has_assertion; then
    printf '%s\n' 'Mac Unsleep power assertion is still present after exit.' >&2
    exit 1
else
    status=$?
    if [ "$status" -ne 1 ]; then
        printf '%s\n' 'Could not verify assertion release with pmset.' >&2
        exit "$status"
    fi
fi
printf '%s\n' 'CLI launched, acquired its power assertion and released it on exit.'
