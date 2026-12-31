#!/usr/bin/env bash
# CPU and memory of a running Musix, for the resource line every pull request reports (CLAUDE.md). Average CPU comes
# from the process's CPU time over the window (100% = one core); peak CPU and RSS from a sample every second. Reads
# only `ps`, and changes nothing. Helper processes are not counted.
#
#   scripts/measure-resources.sh [seconds] [pid]   (default: 60 seconds, the Musix.app in /Applications)
set -euo pipefail
seconds="${1:-60}"
pid="${2:-$(ps -axo pid=,comm= | awk 'tolower($2) == "/applications/musix.app/contents/macos/musix" { print $1; exit }')}"
[ -n "$pid" ] || { echo "/Applications/Musix.app is not running (or pass a pid)" >&2; exit 1; }

# CPU time in seconds from ps's "[[dd-]hh:]mm:ss.ss".
cpu_seconds() {
  ps -o time= -p "$pid" | awk '{
    n = split($1, a, ":"); s = 0
    for (i = 1; i <= n; i++) { v = a[i]; if (i == 1 && index(v, "-")) { split(v, d, "-"); s = d[1] * 24; v = d[2] }; s = s * 60 + v }
    print s }'
}

samples="$(mktemp)"
trap 'rm -f "$samples"' EXIT
began="$(date +%s)"
cpu="$(cpu_seconds)"
for ((i = 0; i < seconds; i++)); do
  ps -o %cpu=,rss= -p "$pid" >> "$samples" || { echo "pid $pid exited during the measurement" >&2; exit 1; }
  sleep 1
done
awk -v pid="$pid" -v c0="$cpu" -v c1="$(cpu_seconds)" -v wall="$(( $(date +%s) - began ))" '
  { if ($1 > peak) peak = $1; rss += $2; if ($2 > top) top = $2 }
  END { printf "Musix  CPU avg %.1f%%  peak %.1f%%   RSS avg %.1f MB  peak %.1f MB   (%d s, pid %s)\n",
          (c1 - c0) / wall * 100, peak, rss / NR / 1024, top / 1024, wall, pid }' "$samples"
