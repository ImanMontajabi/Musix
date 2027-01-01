#!/usr/bin/env python3
"""One request per process. No server, browser, telemetry, or idle worker."""
import json
import os
import re
import struct
import subprocess
import sys
from urllib.parse import urlparse, parse_qs

# What this client tells a public API it is. MusicBrainz and LRCLIB both ask
# for something that identifies the client and can be contacted; the contact
# has to be this project, not the upstream one it is derived from. The version
# comes from the app so it cannot drift -- the LRCLIB agent still said 0.11.0.
USER_AGENT = 'Musix/%s ( https://github.com/ImanMontajabi/Musix )' % (
    os.environ.get('MUSIX_VERSION') or 'dev')

# A packaged app ships its own ffmpeg; nothing put it on PATH. Bare names
# stay the fallback so a checkout keeps working.
_FFMPEG_DIR = os.environ.get('SUNG_FFMPEG_DIR', '')


def _tool(name):
    return os.path.join(_FFMPEG_DIR, name) if _FFMPEG_DIR else name


def fragmented_mp4(path):
    """True if an MP4 is in fragments (a moof box after the header).

    YouTube serves its audio this way. It plays, but macOS's player measures
    such a file at twice its length and plays on, silent, to the doubled end;
    the same file rewritten whole is measured correctly. Only the box headers
    are read.
    """
    try:
        with open(path, 'rb') as f:
            size = os.fstat(f.fileno()).st_size
            at = 0
            while at + 8 <= size:
                f.seek(at)
                head = f.read(16)
                length, kind = struct.unpack('>I4s', head[:8])
                if kind == b'moof':
                    return True
                if length == 1 and len(head) == 16:
                    length = struct.unpack('>Q', head[8:16])[0]
                elif length == 0:
                    break
                if length < 8:
                    break
                at += length
    except OSError:
        pass
    return False


def make_whole(path):
    """Rewrite a fragmented MP4 as an ordinary one, in place, without re-encoding.

    yt-dlp does this itself when it is told where ffmpeg is; this is for when
    it was not able to, so what reaches the player is a whole file either way.
    Returns True if the file is whole afterwards.
    """
    path = str(path)
    if not fragmented_mp4(path):
        return True
    whole = path + '.whole.m4a'
    try:
        subprocess.run([_tool('ffmpeg'), '-nostdin', '-v', 'error', '-y', '-i', path, '-c', 'copy', '-map', '0', '-dn',
                        '-f', 'mp4', whole], check=True, timeout=60, capture_output=True)
        if os.path.getsize(whole) > 0 and not fragmented_mp4(whole):
            os.replace(whole, path)
            return True
    except (OSError, subprocess.SubprocessError):
        pass
    try:
        os.unlink(whole)
    except OSError:
        pass
    return False


def artwork(item):
    thumbs = item.get('thumbnails') or []
    if not thumbs:
        return ''
    src = thumbs[-1].get('url', '')
    # Google returns tiny search thumbnails; ask the same image service for 544px.
    if 'googleusercontent.com/' in src or 'ggpht.com/' in src:
        src = re.sub(r'=w\d+-h\d+[^?]*$', '=w544-h544-l90-rj', src)
    return src


def normalize(item, kind='', parent=None):
    parent = parent or {}
    video = item.get('videoId') or ''
    browse = item.get('browseId') or item.get('playlistId') or ''
    kind = item.get('resultType') or kind or ('song' if video else 'playlist' if item.get('playlistId') else 'album')
    artists = item.get('artists') or parent.get('artists') or []
    if isinstance(artists, str):
        artists = [{'name': artists}]
    album = item.get('album') or {}
    if isinstance(album, str):
        album = {'name': album}
    if parent.get('type') == 'album':
        album = {'name': parent.get('title', ''), 'id': parent.get('browseId', '')}
    author = item.get('author') or {}
    artist_name = ', '.join(x.get('name', '') for x in artists)
    if not artist_name and isinstance(author, dict):
        artist_name = author.get('name', '')
    return {'id': video or browse, 'videoId': video, 'browseId': browse,
            'kind': kind, 'title': item.get('title') or item.get('name') or (item.get('artist') if isinstance(item.get('artist'), str) else '') or 'Untitled',
            'artist': artist_name,
            'artistId': next((a.get('id') for a in artists if a.get('id')), browse if kind == 'artist' else ''),
            'album': album.get('name', ''), 'albumId': album.get('id', ''),
            'art': artwork(item) or artwork(parent), 'duration': item.get('duration') or item.get('length') or '',
            'seconds': item.get('duration_seconds') or 0,
            'discNumber': item.get('discNumber') or item.get('disc_number') or 1,
            'explicit': bool(item.get('isExplicit')), 'available': item.get('isAvailable', True)}


def clean(items, kind='', parent=None):
    return [t for i in items if isinstance(i, dict) and (t := normalize(i, kind, parent))['id']]


def normalize_lyrics(data):
    from dataclasses import asdict, is_dataclass
    if is_dataclass(data): data=asdict(data)
    data=data or {}
    raw=data.get('lyrics') or ''
    if isinstance(raw,str):return {'lyrics':raw,'lines':[]}
    lines=[]
    for line in raw:
        if is_dataclass(line):line=asdict(line)
        if not isinstance(line,dict):continue
        start=line.get('start_time');end=line.get('end_time');text=line.get('text','')
        if not isinstance(start,(int,float)) or start<0 or not isinstance(text,str):continue
        lines.append({'start':int(start),'end':int(end) if isinstance(end,(int,float)) and end>=start else 0,'text':text})
    lines.sort(key=lambda line:line['start'])
    return {'lyrics':'\n'.join(line['text'] for line in lines),'lines':lines}


def lyric_fallback(req):
    """Conservative exact lookup; never guess a live/remix version from its title."""
    import unicodedata
    from urllib.parse import urlencode
    from urllib.request import Request, urlopen
    from urllib.error import HTTPError
    from pathlib import Path
    import time
    duration = float(req.get('seconds') or 0)
    title, artist = req.get('title', ''), req.get('artist', '')
    if not title or not artist or not 1 <= duration <= 3600:
        return None
    cache = Path(req['lyricCache']) if req.get('lyricCache') else None
    blocked = cache / 'retry-after' if cache else None
    if blocked and blocked.exists():
        try:
            if float(blocked.read_text()) > time.time(): return None
        except (ValueError, OSError): pass
    def normal(value):
        return ' '.join(unicodedata.normalize('NFKC', str(value)).casefold().split())
    params = dict(track_name=title, artist_name=artist, duration=duration)
    if req.get('album'): params['album_name'] = req['album']
    request = Request('https://lrclib.net/api/get?' + urlencode(params), headers={'User-Agent': USER_AGENT, 'Accept': 'application/json'})
    try:
        with urlopen(request, timeout=8) as response:
            raw = response.read(1048577)
            if len(raw) > 1048576: return None
            data = json.loads(raw)
    except HTTPError as exc:
        if exc.code == 429 and blocked:
            from email.utils import parsedate_to_datetime
            retry = exc.headers.get('Retry-After', '600')
            try: delay = float(retry)
            except ValueError:
                try: delay = parsedate_to_datetime(retry).timestamp() - time.time()
                except (ValueError, TypeError): delay = 600
            cache.mkdir(parents=True, exist_ok=True)
            blocked.write_text(str(time.time()+max(1, delay)))
        return None
    if not isinstance(data, dict): return None
    if normal(data.get('trackName')) != normal(title) or normal(data.get('artistName')) != normal(artist): return None
    if abs(float(data.get('duration', 0))-duration) > 2: return None
    if data.get('syncedLyrics') and len(data['syncedLyrics']) <= 262144:
        return {'lrc': data['syncedLyrics'], 'lyrics': data.get('plainLyrics') or '', 'source': 'LRCLIB'}
    return None


# Bits per sample, which ffprobe reports directly for lossless formats and only
# through the decoder's sample format for the rest. A lossy codec has no
# meaningful depth of its own, so it reports none.
def sample_depth(stream):
    raw = stream.get('bits_per_raw_sample')
    try:
        if raw and 0 < int(raw) <= 64: return int(raw)
    except (TypeError, ValueError): pass
    if str(stream.get('codec_name') or '').lower() not in ('flac','alac','wavpack','pcm_s16le','pcm_s24le','pcm_s32le','tta','ape'): return 0
    depths = {'s16':16,'s16p':16,'s32':32,'s32p':32,'fltp':32,'flt':32,'u8':8,'u8p':8}
    return depths.get(str(stream.get('sample_fmt') or '').lower(), 0)


# ReplayGain and R128 loudness tags, mapped to the names the player reads.
GAIN_TAGS = {'replaygain_track_gain':'replaygainTrackGain','replaygain_album_gain':'replaygainAlbumGain','r128_track_gain':'r128TrackGain'}
AUDIO_EXTENSIONS = {'.mp3','.flac','.ogg','.opus','.m4a','.aac','.wav','.aiff','.aif','.wma'}


ART_EXTENSIONS = ('.gif', '.webp', '.mp4', '.webm', '.jpg', '.jpeg', '.png')

def local_cover(path, directories):
    """Track-specific sidecars precede shared album covers; names ignore case."""
    import os
    if path.parent not in directories:
        try:
            matches = {}
            with os.scandir(path.parent) as entries:
                for entry in entries:
                    if not entry.name.lower().endswith(ART_EXTENSIONS) or not entry.is_file(): continue
                    key = entry.name.casefold()
                    if key not in matches or entry.name < matches[key].name:
                        matches[key] = path.parent / entry.name
            directories[path.parent] = matches
        except OSError:
            directories[path.parent] = {}
    names = directories[path.parent]
    for stem in (path.stem, 'cover', 'folder', 'front', 'artwork'):
        for extension in ART_EXTENSIONS:
            candidate = names.get((stem + extension).casefold())
            if candidate: return candidate
    return None

def tag_number(value):
    try: return max(1, min(9999, int(str(value or '1').split('/')[0])))
    except (ValueError, TypeError): return 1


def local_stamp(path, cover):
    st = path.stat()
    stamp = f'{st.st_mtime_ns}:{st.st_size}'
    if cover:
        try:
            st = cover.stat()
            stamp += f'|{cover.name}:{st.st_mtime_ns}:{st.st_size}'
        except OSError: pass
    return stamp

def cover_poster(cover, directory):
    """Cache a bounded poster. Failure must never reject the audio import."""
    import hashlib, os, subprocess
    from pathlib import Path
    try:
        st = cover.stat()
        if st.st_size > 128*1024*1024: return '', ''
        probe = subprocess.run([_tool('ffprobe'),'-v','error','-protocol_whitelist','file,crypto,data',
                                '-select_streams','v:0','-show_entries','stream=width,height',
                                '-of','json',str(cover)], capture_output=True, timeout=5)
        streams = json.loads(probe.stdout).get('streams', []) if not probe.returncode and len(probe.stdout)<16384 else []
        if not streams or not (0 < streams[0].get('width',0) <= 4096 and 0 < streams[0].get('height',0) <= 4096): return '', ''
        directory = Path(directory); directory.mkdir(parents=True, exist_ok=True)
        identity = hashlib.sha256(os.fsencode(str(cover))).hexdigest()
        target = directory / ('cover_' + identity + '.jpg')
        stamp = f'{st.st_mtime_ns}:{st.st_size}'
        marker = target.with_suffix('.stamp')
        if not target.is_file() or not marker.is_file() or marker.read_text()!=stamp:
            if sum(f.stat().st_size for f in directory.glob('*.jpg')) >= 48*1024*1024 and not target.exists(): return '', ''
            temporary = target.with_suffix('.tmp.jpg')
            try:
                result = subprocess.run([_tool('ffmpeg'),'-nostdin','-v','error','-threads','1',
                    '-protocol_whitelist','file,crypto,data','-i',str(cover),'-map','0:v:0',
                    '-frames:v','1','-vf','scale=512:512:force_original_aspect_ratio=decrease',
                    '-threads','1','-q:v','4','-y',str(temporary)],capture_output=True,timeout=5)
                if result.returncode or not temporary.is_file() or temporary.stat().st_size>262144: return '', ''
                temporary.replace(target); marker.write_text(stamp)
            finally:
                temporary.unlink(missing_ok=True)
        motion = cover.as_uri()+'?v='+stamp if cover.suffix.lower() in ART_EXTENSIONS[:4] else ''
        return target.as_uri()+'?v='+stamp, motion
    except (OSError, ValueError, subprocess.TimeoutExpired):
        return '', ''

def scan_music_folders(req):
    import os
    from pathlib import Path
    known = req.get('known', {})
    files, failed, seen, visited = [], 0, set(), set()
    count, payload, limited = 0, 0, False
    directories = {}
    def scan(directory, depth=0):
        nonlocal count, payload, limited, failed
        if limited: return
        if depth > 64:
            limited = True
            return
        try:
            canonical = str(Path(directory).resolve())
            if canonical in visited: return
            visited.add(canonical)
            with os.scandir(directory) as entries:
                for entry in entries:
                    count += 1
                    if count > 100000:
                        limited = True
                        return
                    if entry.is_dir(follow_symlinks=False):
                        scan(entry.path, depth+1)
                    elif Path(entry.name).suffix.lower() in AUDIO_EXTENSIONS and entry.is_file():
                        path = Path(entry.path).resolve()
                        if str(path) in seen: continue
                        seen.add(str(path))
                        stamp = local_stamp(path, local_cover(path, directories))
                        if known.get(str(path)) == stamp: continue
                        size = len(str(path).encode('utf-8'))
                        if len(files) >= 10000 or payload+size > 1048576:
                            limited = True
                            return
                        files.append(str(path)); payload += size
                    if limited: return
        except OSError:
            failed += 1
    for directory in req.get('folders', [])[:64]: scan(directory)
    roots = [str(Path(p).resolve()) for p in req.get('folders', [])[:64]]
    missing = [p for p in known if any(p.startswith(r+os.sep) for r in roots) and p not in seen] if not failed and not limited else []
    watches = sorted(visited)[:4096] + sorted(seen)[:10000]
    for root in roots:
        if not Path(root).is_dir():
            ancestor = Path(root).parent
            while not ancestor.exists() and ancestor != ancestor.parent:
                ancestor = ancestor.parent
            watches.append(str(ancestor))
    return {'files': files, 'failed': failed, 'limited': limited, 'missing': missing, 'watchPaths': watches}

def playlist_cleanup(req):
    from pathlib import Path
    import stat
    seen, issues = set(), []
    for index, row in enumerate(req.get('rows', [])):
        path = row.get('localPath', '')
        missing = False
        if path:
            try:
                canonical = str(Path(path).resolve())
                missing = not stat.S_ISREG(Path(path).stat().st_mode)
            except FileNotFoundError:
                canonical = path
                missing = True
            except OSError:
                canonical = path
            key = 'file:' + canonical
        else:
            key = 'youtube:' + (row.get('videoId') or row.get('id') or str(index))
        duplicate = key in seen
        seen.add(key)
        if missing or duplicate: issues.append({'index':index, 'duplicate':duplicate, 'missing':missing})
    return {'issues':issues}


def local_files(req):
    import subprocess, hashlib, math, os
    from pathlib import Path
    allowed = AUDIO_EXTENSIONS
    items, errors = [], []
    directories = {}
    for name in req.get('files', [])[:4]:
        path = Path(name).resolve()
        try:
            if path.suffix.lower() not in allowed or not path.is_file(): raise ValueError('Missing or unsupported audio file')
            probe = subprocess.run([_tool('ffprobe'),'-v','error','-protocol_whitelist','file,crypto,data','-show_entries','format=duration:format_tags=title,artist,album,album_artist,albumartist,track,disc,date,year,genre,composer,replaygain_track_gain,replaygain_album_gain,r128_track_gain:stream=codec_type,codec_name,sample_rate,bit_rate,channels,bits_per_raw_sample,sample_fmt:stream_tags=genre,composer,replaygain_track_gain,replaygain_album_gain,r128_track_gain:stream_disposition=attached_pic','-of','json',str(path)],capture_output=True,timeout=5)
            if probe.returncode or len(probe.stdout)>262144: raise ValueError('Could not read audio metadata')
            data = json.loads(probe.stdout)
            if not any(stream.get('codec_type')=='audio' for stream in data.get('streams',[])): raise ValueError('No audio stream')
            audio = next(stream for stream in data['streams'] if stream.get('codec_type') == 'audio')
            info = data.get('format',{}); tags = {k.lower():v for k,v in info.get('tags',{}).items()}
            # Vorbis comments live on the audio stream; ID3 lives on the container.
            tags = {**{k.lower():v for k,v in audio.get('tags',{}).items()}, **tags}
            # FLAC and Opus keep loudness tags on the audio stream, MP3 on the container.
            gain = {**{k:str(tags[k])[:32] for k in GAIN_TAGS if tags.get(k)},
                    **{k.lower():str(v)[:32] for k,v in audio.get('tags',{}).items() if k.lower() in GAIN_TAGS and v}}
            seconds = float(info.get('duration') or 0)
            if not math.isfinite(seconds) or seconds<0 or seconds>604800: seconds=0
            identity = 'local_' + hashlib.sha256(os.fsencode(str(path))).hexdigest()
            cover = local_cover(path, directories)
            art, motion = cover_poster(cover, req['artDirectory']) if cover and req.get('artDirectory') else ('', '')
            if not art and req.get('artDirectory') and any(v.get('disposition',{}).get('attached_pic') for v in data.get('streams',[])):
                directory=Path(req['artDirectory']);directory.mkdir(parents=True,exist_ok=True)
                target=directory/(identity+'.jpg')
                if target.exists() or sum(f.stat().st_size for f in directory.glob('*.jpg'))<48*1024*1024:
                    try:
                        extraction=subprocess.run([_tool('ffmpeg'),'-nostdin','-v','error','-threads','1','-protocol_whitelist','file,crypto,data','-i',str(path),'-map','0:v:0','-frames:v','1','-vf',"scale=512:512:force_original_aspect_ratio=decrease",'-threads','1','-q:v','4','-y',str(target)],capture_output=True,timeout=5)
                        if extraction.returncode==0 and target.is_file() and target.stat().st_size<=262144: art=target.as_uri()+"?v="+str(path.stat().st_mtime_ns)
                        elif target.exists(): target.unlink()
                    except (OSError, subprocess.TimeoutExpired):
                        if target.exists(): target.unlink()
            items.append(dict(**{GAIN_TAGS[k]:v for k,v in gain.items()},id=identity,kind='song',videoId='',localPath=str(path),localStamp=local_stamp(path, cover),title=str(tags.get('title') or path.stem)[:512],artist=str(tags.get('artist') or '')[:512],album=str(tags.get('album') or '')[:512],albumArtist=str(tags.get('album_artist') or tags.get('albumartist') or '')[:512],trackNumber=tag_number(tags.get('track')),discNumber=tag_number(tags.get('disc')),year=str(tags.get('date') or tags.get('year') or '')[:4],seconds=round(seconds),duration=f'{int(seconds)//60}:{int(seconds)%60:02d}' if seconds else '',art=art,motionArt=motion,codec=str(audio.get('codec_name') or '').upper(),sampleRate=int(audio.get('sample_rate') or 0),bitrate=int(audio.get('bit_rate') or 0),channels=int(audio.get('channels') or 0),bitDepth=sample_depth(audio),genre=str(tags.get('genre') or '')[:120],composer=str(tags.get('composer') or '')[:512],available=True))
        except (OSError, ValueError, subprocess.TimeoutExpired):
            errors.append(path.name)
    return {'items':items,'failed':errors}


# What each streaming quality asks YouTube for.
#
# Standard prefers Opus in WebM, which YouTube serves at about 130 kbps: the
# same bytes as the AAC this used to ask for, at better quality per bit. Data
# saver caps the bitrate instead, and YouTube's next Opus rung down is about
# 67 kbps, a little over half the download. A retry after a failed stream
# swaps the container, so it genuinely tries something else.
def audio_format(quality, fallback=False, playable=None, stream=False):
    cap = '[abr<=80]' if quality == 'saver' else ''
    if playable:
        # The app named the only containers its player can open. macOS's player
        # cannot open WebM at all, so every choice has to stay inside what was
        # named, or the download is wasted and the track fails to start.
        containers = tuple(playable)
        choices = ['bestaudio[ext=%s]%s' % (c, cap) for c in containers]
        if cap:
            choices += ['worstaudio[ext=%s]' % c for c in containers]
        choices += ['bestaudio[ext=%s]' % c for c in containers]
        if stream:
            # One address that answers to byte ranges, not a list of pieces.
            choices = [c + '[protocol=https]' for c in choices]
        return '/'.join(choices)
    containers = ('m4a', 'webm') if fallback else ('webm', 'm4a')
    choices = ['bestaudio[ext=%s]%s' % (c, cap) for c in containers]
    choices.append('bestaudio' + cap)
    if cap:
        # Nothing under the cap means a recording YouTube only offers above it.
        choices.append('worstaudio')
    return '/'.join(choices)


# Which of YouTube's apps to ask as, after how many refusals. None is yt-dlp's own choice.
CLIENTS = (None, 'ios_producer', None)


def client_args(client):
    return {'youtube': {'player_client': [client]}} if client else {}


CHANNEL_ID = re.compile(r'UC[A-Za-z0-9_-]{22}')


def channel_uploads(channel, limit=30):
    """A YouTube channel's latest uploads, newest first, as playable videos.

    YouTube Music has no page for a channel that is not an artist, so its
    uploads come from YouTube itself. The flat listing carries no dates; the
    order is what says which is newest."""
    if not CHANNEL_ID.fullmatch(channel or ''):
        raise ValueError('Invalid YouTube channel ID')
    import yt_dlp
    opts = {'quiet': True, 'no_warnings': True, 'skip_download': True, 'cachedir': False,
            'extract_flat': 'in_playlist', 'playlistend': max(1, min(int(limit), 60)), 'socket_timeout': 18}
    with yt_dlp.YoutubeDL(opts) as dl:
        info = dl.extract_info('https://www.youtube.com/channel/%s/videos' % channel, download=False) or {}
    name = info.get('channel') or info.get('uploader') or re.sub(r' - Videos$', '', info.get('title') or '')
    items = []
    for entry in info.get('entries') or []:
        video = entry.get('id') or ''
        if not re.fullmatch(r'[A-Za-z0-9_-]{11}', video):
            continue
        seconds = int(entry.get('duration') or 0)
        thumbs = sorted(entry.get('thumbnails') or [], key=lambda t: (t.get('width') or 0) * (t.get('height') or 0))
        items.append({'id': video, 'videoId': video, 'browseId': '', 'kind': 'video',
                      'title': entry.get('title') or 'Untitled', 'artist': name, 'artistId': channel,
                      'album': '', 'albumId': '', 'art': thumbs[-1]['url'] if thumbs else '',
                      'duration': f'{seconds//60}:{seconds%60:02d}' if seconds else '', 'seconds': seconds,
                      'discNumber': 1, 'explicit': False, 'available': True})
    avatar = sorted(info.get('thumbnails') or [], key=lambda t: (t.get('width') or 0) * (t.get('height') or 0))
    return name, (avatar[-1]['url'] if avatar else ''), items


def channel_page(channel):
    name, art, items = channel_uploads(channel)
    return {'kind': 'channel', 'title': name, 'art': art,
            'sections': [{'title': 'Videos', 'items': items}] if items else []}


def release_candidates(api, target, kind):
    """What a followed artist or channel has out now, newest first.

    For an artist that is its albums and singles, which YouTube Music lists by
    release with a year: its songs and videos are ordered by popularity, so a
    track climbing that list would look new when it is not. A channel has only
    its uploads."""
    if kind == 'artist':
        try:
            data = api.get_artist(target)
        except Exception:
            if not CHANNEL_ID.fullmatch(target or ''):
                raise
            kind = 'channel'
        else:
            found = []
            for key in ('singles', 'albums'):
                section = data.get(key) or {}
                for item in (section.get('results', []) if isinstance(section, dict) else section):
                    if not isinstance(item, dict):
                        continue
                    release = normalize(item, 'album')
                    if release['id']:
                        release.update(year=str(item.get('year') or '')[:4], releaseType=item.get('type') or ('Album' if key == 'albums' else 'Single'),
                                       artist=release['artist'] or data.get('name', ''), artistId=target)
                        found.append(release)
            # Singles and albums interleaved newest first; the year is the only
            # date there is, so within a year the listing's own order stands.
            found.sort(key=lambda r: -(int(r['year']) if r['year'].isdigit() else 0))
            return 'artist', data.get('name', ''), artwork(data), found
    name, art, items = channel_uploads(target, 15)
    return 'channel', name, art, items


def detect_releases(candidates, known, baseline, this_year):
    """Which of what is out now is new since the last look.

    The first look after following only records what is already there, so
    following someone never floods the list with their whole catalogue. After
    that, anything not seen before is new -- except a dated release more than
    a year old, which is a reissue or a catalogue reshuffle rather than news.
    Returns the new ones, newest first, and everything now seen."""
    seen = list(dict.fromkeys(str(k) for k in known if k))
    fresh = []
    for item in candidates:
        rid = item.get('id')
        if not rid or rid in seen:
            continue
        seen.append(rid)
        year = str(item.get('year') or '')
        if baseline or (year.isdigit() and int(year) < this_year - 1):
            continue
        fresh.append(item)
    # Bounded so a long-followed channel does not grow without end; the newest
    # ids are the ones a check will meet again.
    return fresh, seen[-600:]


def run(req):
    op = req.get('op', '')
    if op == 'choose-artwork':
        from pathlib import Path
        cover = Path(req.get('path',''))
        if not cover.is_absolute() or not cover.is_file() or cover.suffix.lower() not in ART_EXTENSIONS[:4]:
            return {'motionArt': ''}
        _, motion = cover_poster(cover, req['artDirectory'])
        return {'motionArt': motion}
    if op == 'online-artwork':
        from online_artwork import lookup
        return lookup(req)
    if op == 'local-files': return local_files(req)
    if op == 'scan-folders': return scan_music_folders(req)
    if op == 'playlist-cleanup': return playlist_cleanup(req)
    if op == 'local-lyrics':
        if req.get('fallback'):
            try: return lyric_fallback(req) or {'lyrics':'','lines':[]}
            except Exception: pass
        return {'lyrics':'','lines':[]}
    if op in ('resolve','buffer'):
        import yt_dlp
        vid = req['id']
        if not re.fullmatch(r'[A-Za-z0-9_-]{11}', vid):
            raise ValueError('Invalid YouTube video ID')
        opts = {'quiet': True, 'noprogress': True, 'no_warnings': True, 'noplaylist': True,
                'format': audio_format(req.get('quality', 'standard'), req.get('fallback'), req.get('playable'), req.get('stream')), 'socket_timeout': 18,
                'retries': 2, 'extractor_retries': 2, 'cachedir': False,
                'js_runtimes': {'node': {}}, 'skip_download': True}
        if req.get('cookies'):
            opts['cookiefile'] = req['cookies']
        if op == 'buffer':
            from pathlib import Path
            directory=Path(req['directory']).resolve(strict=True)
            # An app that keeps songs on disk rather than in a temporary buffer may allow more.
            most=min(int(req.get('maxBytes') or 32*1024*1024),512*1024*1024)
            # This path is a C++-created private temporary directory, never a library download.
            def empty():
                for child in directory.iterdir():
                    if child.is_file(): child.unlink()
            def bound_size(progress):
                if progress.get('downloaded_bytes',0)>most:
                    raise RuntimeError('This track is too large for temporary buffering')
            opts.update(skip_download=False, max_filesize=most,
                        outtmpl=str(directory/(vid+'.%(ext)s')),progress_hooks=[bound_size])
            # yt-dlp's own repair of YouTube's fragmented audio needs ffmpeg on
            # PATH, which a Finder launch does not have, and a repair that fails
            # aborts the download. So it is switched off and make_whole does the
            # same work afterwards, where a failure leaves a playable file.
            opts['fixup'] = 'never'
            if _FFMPEG_DIR:
                opts['ffmpeg_location'] = _FFMPEG_DIR
            # At times YouTube answers a download with a 403 at random, in spells,
            # and yt-dlp leaves trying again to its caller (yt-dlp#18323): its
            # own retries reuse the refused address. So ask for a fresh one,
            # first as another of YouTube's own apps, which a spell may spare. A
            # yt-dlp without that client uses its usual one.
            for turn,client in enumerate(CLIENTS):
                empty()
                opts['extractor_args']=client_args(client)
                try:
                    with yt_dlp.YoutubeDL(opts) as dl:
                        info=dl.extract_info('https://music.youtube.com/watch?v='+vid,download=True)
                        path=Path(dl.prepare_filename(info))
                    break
                except Exception as exc:
                    # Only a refusal is worth asking about again. The other
                    # client may fail in its own way, which says nothing about
                    # the song.
                    if turn==2 or (turn==0 and 'unable to download video data: HTTP Error 403' not in str(exc)): raise
            if not path.is_file():
                if (info.get('filesize') or info.get('filesize_approx') or 0)>most:
                    return {'url':info['url'],'headers':info.get('http_headers',{}),'seconds':info.get('duration',0)}
                raise RuntimeError('Could not buffer this track')
            return {'file':str(path),'seconds':info.get('duration',0),'whole':make_whole(path)}
        # An app that downloads by itself meets those refusals itself, and says how
        # many addresses in a row were refused before this one.
        opts['extractor_args'] = client_args(CLIENTS[min(max(int(req.get('refusals') or 0), 0), len(CLIENTS)-1)])
        try:
            with yt_dlp.YoutubeDL(opts) as dl:
                info = dl.extract_info('https://music.youtube.com/watch?v=' + vid, download=False)
        except yt_dlp.utils.DownloadError as exc:
            if req.get('stream') and 'Requested format is not available' in str(exc):
                return {'url': '', 'headers': {}, 'seconds': 0}
            raise
        if not info or not info.get('url'):
            raise RuntimeError('No playable audio stream returned')
        return {'url': info['url'], 'headers': info.get('http_headers', {}), 'seconds': info.get('duration', 0)}
    from ytmusicapi import YTMusic
    api = YTMusic(requests_session=True)
    # Bound network calls; outer C++ watchdog also terminates stalled operations.
    api._session.request = _timeout_request(api._session.request, 8 if op == 'lyrics' else 20)
    if op == 'home':
        return {'sections': [{'title': s.get('title', ''), 'items': clean(s.get('contents', []))}
                             for s in api.get_home(limit=5) if s.get('contents')]}
    if op == 'search':
        limit = min(max(int(req.get('limit', 30)), 1), 200)
        return {'items': clean(api.search(req['query'], filter=req.get('filter') or None, limit=limit))}
    if op == 'album':
        data = api.get_album(req['id'])
        data.update(type='album', browseId=req['id'])
        return {'title': data.get('title', ''), 'artist': ', '.join(a.get('name','') for a in data.get('artists',[]) if isinstance(a,dict)), 'year': data.get('year',''), 'art': artwork(data), 'items': clean(data.get('tracks', []), 'song', data)}
    if op == 'playlist':
        data = api.get_playlist(req['id'], limit=min(int(req.get('limit', 100)), 5000))
        return {'title': data.get('title', ''), 'art': artwork(data), 'items': clean(data.get('tracks', []), 'song', data), 'total': data.get('trackCount', 0)}
    if op == 'artist':
        try:
            data = api.get_artist(req['id'])
        except Exception:
            # A plain YouTube channel has no artist page; show its uploads.
            if CHANNEL_ID.fullmatch(req.get('id') or ''):
                return channel_page(req['id'])
            raise
        sections = []
        for key, title, kind in [('songs','Songs','song'),('albums','Albums','album'),('singles','Singles','album'),('videos','Videos','video'),('related','Related artists','artist')]:
            section = data.get(key) or {}
            items = section.get('results', []) if isinstance(section, dict) else section
            if items:
                sections.append({'title':title,'items':clean(items,kind)})
        return {'kind':'artist', 'title':data.get('name',''), 'art':artwork(data), 'sections':sections}
    if op == 'releases':
        kind, name, art, candidates = release_candidates(api, req['id'], req.get('kind', 'artist'))
        fresh, seen = detect_releases(candidates, req.get('known') or [], bool(req.get('baseline')), int(req.get('year') or 0))
        return {'kind': kind, 'title': name, 'art': art, 'items': fresh, 'known': seen}
    if op == 'radio':
        data = api.get_watch_playlist(videoId=req['id'], radio=True, limit=30)
        return {'items': clean(data.get('tracks', []), 'song')}
    if op == 'lyrics':
        result = {'lyrics': '', 'lines': [], 'source': 'YouTube'}
        failure = None
        try:
            data = api.get_watch_playlist(videoId=req['id'], limit=1)
            if data.get('lyrics'):
                try: lyrics = api.get_lyrics(data['lyrics'], timestamps=True)
                except Exception: lyrics = api.get_lyrics(data['lyrics'])
                result.update(normalize_lyrics(lyrics))
        except Exception as exc:
            failure = exc
        if not result.get('lines') and req.get('fallback', True):
            try:
                fallback = lyric_fallback(req)
                if fallback: return fallback
            except Exception:
                pass  # Keep usable YouTube lyrics if the secondary service fails.
        if failure and not result['lyrics']: raise failure
        return result
    if op == 'link':
        parsed = urlparse(req['url'])
        if parsed.hostname not in ('youtube.com','www.youtube.com','music.youtube.com','m.youtube.com','youtu.be'):
            raise ValueError('Paste a YouTube or YouTube Music link')
        query = parse_qs(parsed.query)
        video = (query.get('v') or [''])[0]
        if parsed.hostname == 'youtu.be':
            video = parsed.path.strip('/')
        if video:
            data = api.get_song(video).get('videoDetails', {})
            if not data:
                raise ValueError('This song is unavailable')
            t = normalize({'videoId':video,'title':data.get('title'), 'artists':[{'name':data.get('author',''),'id':data.get('channelId','')}], 'thumbnails':data.get('thumbnail',{}).get('thumbnails',[]), 'duration_seconds':int(data.get('lengthSeconds') or 0)}, 'song')
            return {'title':t['title'],'items':[t]}
        playlist = (query.get('list') or [''])[0]
        if playlist:
            return run({'op':'playlist','id':playlist,'limit':100})
        raise ValueError('This link has no song or playlist')
    raise ValueError('Unknown request')


def _timeout_request(original, timeout=20):
    def request(*args, **kwargs):
        kwargs.setdefault('timeout', timeout)
        return original(*args, **kwargs)
    return request


if __name__ == '__main__':
    try:
        payload = sys.stdin.read(16*1024*1024+1)
        if len(payload)>16*1024*1024: raise ValueError('Request is too large')
        data = run(json.loads(payload))
        print(json.dumps({'ok': True, **data}, ensure_ascii=False))
    except Exception as exc:
        print(json.dumps({'ok': False, 'error': str(exc)[-1800:]}))
        sys.exit(1)
