#!/usr/bin/env bash
# Runs a built Musix.app through its own smoke test, started the way Finder starts it: by LaunchServices, which gives
# it a bare environment and makes it the active app. Started straight from a shell it may get neither, and SwiftUI
# opens no window for an app that is not activated.
#
#   scripts/smoke-test.sh <path/to/Musix.app> [profile folder] [more options for Musix]
# MUSIX_IMPORT_FROM, if set, is passed on: a copy of a 0.19.x library to import.
# For example --smoke-search="some words", which makes one real YouTube Music search.
set -euo pipefail
[ $# -ge 1 ] || { echo "usage: $0 <Musix.app> [profile folder] [options]" >&2; exit 2; }
app="$(cd -- "$1" && pwd)"
shift
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
profile="$work/profile"
if [ $# -gt 0 ] && [ "${1#--}" = "$1" ]; then profile="$1"; shift; fi
mkdir -p "$profile"
profile="$(cd -- "$profile" && pwd)"
# -n: never the Musix that is already running. -F: nothing restored. -W: until it has ended, which the smoke test does
# by itself within 90 seconds. `open` does not pass the exit status on, so its last line decides.
status=0
open -n -F -W --env MUSIX_PROFILE="$profile" --env MUSIX_IMPORT_FROM="${MUSIX_IMPORT_FROM:-}" --stdout "$work/out" --stderr "$work/err" "$app" --args --smoke-test "$@" ||
  status=$?
cat "$work/out" 2>/dev/null || true
if [ "$status" -eq 0 ] && grep -q '^smoke test passed' "$work/out"; then exit 0; fi
echo "the smoke test did not pass (open: $status)" >&2
# An exception names its reason first and then fills the rest with addresses.
grep -m 3 -E "reason:|Fatal error" "$work/err" | cut -c1-1200 >&2 || true
tail -n 20 "$work/err" >&2 2>/dev/null || true
exit 1
