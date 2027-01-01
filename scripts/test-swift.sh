#!/usr/bin/env bash
# The Swift app's unit tests: every Swift package's, then the app's (scheme Musix). CI, the release workflow and a
# developer all run this one script. The UI tests are only compiled, so that they cannot break unnoticed; running
# them is scripts/test-ui.sh.
#
#   scripts/test-swift.sh [result-bundle.xcresult]
set -euo pipefail
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"
[ -f project.yml ] || { echo "no project.yml: there is no Swift app on this branch" >&2; exit 2; }
derived="${MUSIX_DERIVED_DATA:-$root/.build/test-dd}"
result="${1:-$derived/MusixTests-$(date +%Y%m%d-%H%M%S).xcresult}"

while IFS= read -r manifest; do
  package="$(dirname "$manifest")"
  echo "== swift test: $package"
  swift test --package-path "$package"
done < <(find . -name Package.swift -not -path '*/.build/*' -not -path './build*/*' | sort)

echo "== xcodebuild test: Musix"
xcodegen generate --quiet
mkdir -p "$derived"
log="$derived/test.log"
status=0
xcodebuild -project Musix.xcodeproj -scheme Musix -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$derived" -resultBundlePath "$result" test > "$log" 2>&1 || status=$?
grep -E '(Test Case.*failed|✘|error:|Executed [0-9]+ test|Test run with|\*\* TEST)' "$log" | tail -n 100 || true
if [ "$status" -ne 0 ]; then
  echo "app tests failed (exit $status); the end of $log:" >&2
  tail -n 60 "$log" >&2
fi
[ "$status" -eq 0 ] || exit "$status"

echo "== compile only: MusixUITests"
xcodebuild -project Musix.xcodeproj -scheme MusixUITests -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$derived" build-for-testing > "$log" 2>&1 || status=$?
if [ "$status" -ne 0 ]; then
  echo "the UI tests do not compile:" >&2
  grep -E 'error:' "$log" | sort -u >&2 || tail -n 60 "$log" >&2
fi
exit "$status"
