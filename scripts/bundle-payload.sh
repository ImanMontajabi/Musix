#!/usr/bin/env bash
# Puts the helpers, their Python, ffmpeg and everybody's license texts into the Swift app. Breaks its signature, so
# sign afterwards (scripts/build-release.sh does).
#
#   scripts/bundle-payload.sh <path/to/Musix.app>
set -euo pipefail
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
[ $# -eq 1 ] || { echo "usage: $0 <Musix.app>" >&2; exit 2; }
payload="$("$root/scripts/fetch-payload.sh")"
resources="$1/Contents/Resources"
rm -rf "$resources"/{helper,runtime,ffmpeg,licenses}
mkdir -p "$resources"/{helper,ffmpeg,licenses/python}

cp "$root"/helper/{catalog,online_artwork,telegram}.py "$resources/helper/"
cp "$payload/ffmpeg-out/bin/ffmpeg" "$payload/ffmpeg-out/bin/ffprobe" "$resources/ffmpeg/"
cp -a "$payload/python-runtime" "$resources/runtime"

# Nobody has any use for these here. Bytecode is rebuilt, so that what ships does not depend on what had been run:
# unchecked-hash keeps file times out of it, and -s this machine's folder names out of every traceback.
library="$resources/runtime/lib/python3.11"
rm -rf "$library"/{idlelib,pydoc_data,test,tkinter}
find "$resources/runtime" "$resources/helper" -name __pycache__ -type d -prune -exec rm -rf {} +
"$resources/runtime/bin/python3" -m compileall -q -f --invalidation-mode unchecked-hash -s "$resources" \
  "$library" "$resources/helper" > /dev/null

licenses="$resources/licenses"
cp "$root/LICENSE" "$licenses/Musix.txt"
cp "$payload"/ffmpeg-*/COPYING.LGPLv2.1 "$licenses/FFmpeg-LGPL-2.1.txt"
cp "$library/LICENSE.txt" "$licenses/Python.txt"
# Every package, not a list kept by hand. One that ships no text has to be dealt with by name.
"$resources/runtime/bin/python3" - "$library/site-packages" "$licenses/python" <<'LICENSES'
import pathlib, shutil, sys
site, out = map(pathlib.Path, sys.argv[1:])
missing = []
for info in sorted(site.glob('*.dist-info')):
    name = info.name.removesuffix('.dist-info')
    texts = [f for f in info.rglob('*') if f.is_file() and f.name.upper().startswith(('LICEN', 'COPYING', 'NOTICE', 'AUTHORS'))]
    for text in texts:
        shutil.copyfile(text, out / f'{name}-{text.name.removesuffix(".txt")}.txt')
    if not texts:
        missing.append(name)
if missing:
    sys.exit('no license text for: ' + ', '.join(missing))
print(f'{len(list(out.iterdir()))} license texts from the Python packages')
LICENSES

# Nothing may need a newer macOS than the app does, or a library that only this Mac has.
"$resources/runtime/bin/python3" - "$1" "$(plutil -extract LSMinimumSystemVersion raw "$1/Contents/Info.plist")" <<'BINARIES'
import pathlib, re, subprocess, sys
app, limit = pathlib.Path(sys.argv[1]), tuple(map(int, sys.argv[2].split('.')))
magic = {b'\xcf\xfa\xed\xfe', b'\xca\xfe\xba\xbe'}
checked, problems = 0, []
for file in app.rglob('*'):
    if file.is_symlink() or not file.is_file() or file.open('rb').read(4) not in magic:
        continue
    load = subprocess.run(['otool', '-arch', 'arm64', '-l', file], capture_output=True, text=True).stdout
    needs = re.search(r'minos (\S+)|LC_VERSION_MIN_MACOSX\n.*\n +version (\S+)', load)
    if not needs:
        continue
    checked += 1
    version = tuple(map(int, (needs[1] or needs[2]).split('.')))
    if version > limit:
        problems.append(f'{file} needs macOS {needs[1] or needs[2]}')
    for library in re.findall(r'cmd LC_(?:LOAD|LOAD_WEAK|REEXPORT)_DYLIB\n.*\n +name (\S+)', load):
        if not library.startswith(('/usr/lib/', '/System/', '@')):
            problems.append(f'{file} loads {library}')
if problems or checked < 10:
    sys.exit('\n'.join(problems) or f'only {checked} binaries found: the check itself is broken')
print(f'{checked} binaries run on macOS {sys.argv[2]}')
BINARIES
