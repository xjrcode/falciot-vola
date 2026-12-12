#!/bin/sh
# Runs the self-test (`--selftest`) away from the person's data: a temporary home (CFFIXED_USER_HOME), profile and
# data folder, removed at the end.
#   tools/selftest.sh [binary]            against a local echo server (tools/echo_server.py: 127.0.0.1 only, a free
#                                         port the system picks, stopped on exit whatever happens)
#   tools/selftest.sh --offline [binary]  no server: the checks that need one are reported as skipped
# The binary defaults to .build/debug/Vola. Exit status: the self-test's (non-zero on any FAIL), 2 if the server did not start.
set -u
cd "$(dirname "$0")/.."
OFFLINE=0
if [ "${1:-}" = "--offline" ]; then OFFLINE=1; shift; fi
BIN="${1:-.build/debug/Vola}"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/vola-selftest.XXXXXX") || exit 2
SERVER=""

cleanup() {
    if [ -n "$SERVER" ]; then kill "$SERVER" 2>/dev/null; wait "$SERVER" 2>/dev/null; fi
    case "$WORK" in */vola-selftest.*) rm -rf "$WORK" ;; esac
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP
mkdir -p "$WORK/home" "$WORK/profile"

if [ "$OFFLINE" = 1 ]; then
    BASE=offline
else
    /usr/bin/python3 -I tools/echo_server.py "$WORK/port" $$ &
    SERVER=$!
    tries=0
    while [ ! -s "$WORK/port" ]; do
        tries=$((tries + 1))
        if [ "$tries" -gt 100 ] || ! kill -0 "$SERVER" 2>/dev/null; then echo "selftest: the echo server did not start" >&2; exit 2; fi
        sleep 0.1
    done
    BASE="http://127.0.0.1:$(cat "$WORK/port")"
fi

CFFIXED_USER_HOME="$WORK/home" "$BIN" --selftest "$WORK/data" "$BASE" --profile "$WORK/profile"
status=$?
exit "$status"
