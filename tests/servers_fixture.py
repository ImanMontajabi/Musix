#!/usr/bin/env python3
"""Starts a Navidrome and a Jellyfin of our own with generated music, and runs a command against them.

    tests/servers_fixture.py --navidrome <binary> --jellyfin <binary> --output <new folder> -- <command>

Either server can be left out. Both listen on 127.0.0.1 only and keep everything in the output folder. The command finds
them in MUSIX_TEST_NAVIDROME and MUSIX_TEST_JELLYFIN, each "address user password". Needs ffmpeg.
"""
import argparse
import json
import os
from pathlib import Path
import secrets
import shutil
import socket
import subprocess
import sys
import time
import urllib.parse
import urllib.request

USER = 'musix-fixture'
# Number, extension, codec, seconds. Vorbis is one macOS cannot decode; the FLAC of half an hour is for streaming.
SONGS = [
    (0, 'flac', ['flac'], 30), (1, 'mp3', ['libmp3lame', '-q:a', '4'], 30), (2, 'm4a', ['aac'], 30),
    (3, 'opus', ['libopus'], 30), (4, 'ogg', ['vorbis', '-strict', '-2', '-ac', '2'], 30), (5, 'flac', ['flac'], 30),
    (6, 'mp3', ['libmp3lame', '-b:a', '128k'], 30), (7, 'flac', ['flac'], 1800), (8, 'flac', ['flac'], 20),
    (9, 'mp3', ['libmp3lame', '-b:a', '192k'], 20), (10, 'm4a', ['alac'], 20), (11, 'flac', ['flac'], 20),
]


def make_music(folder):
    jobs = []
    for number, extension, codec, seconds in SONGS:
        album = folder / f'Album {number // 4}'
        album.mkdir(parents=True, exist_ok=True)
        tags = {
            'title': f'Song {number}', 'artist': f'Artist {number // 8}', 'album': f'Album {number // 4}',
            'album_artist': f'Artist {number // 8}', 'genre': f'Genre {number % 3}', 'track': number % 4 + 1,
            'date': 2020}
        jobs.append(subprocess.Popen(
            ['ffmpeg', '-nostdin', '-v', 'error', '-f', 'lavfi', '-i', f'sine=frequency={220 + number * 20}:sample_rate=48000',
             '-t', str(seconds), '-af', 'volume=0.01', '-c:a', *codec]
            + [part for key, value in tags.items() for part in ('-metadata', f'{key}={value}')]
            + [str(album / f'{number:02}.{extension}')]))
    for number in range(3):
        jobs.append(subprocess.Popen(
            ['ffmpeg', '-nostdin', '-v', 'error', '-f', 'lavfi', '-i', f'color=c=0x{40 + number * 60:02x}5080:s=300x300',
             '-frames:v', '1', str(folder / f'Album {number}' / 'cover.jpg')]))
    if any(job.wait() for job in jobs):
        raise RuntimeError('ffmpeg could not make the test music')


def free_port():
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        return sock.getsockname()[1]


def request(url, body=None, headers={}, method=None):
    data = None if body is None else json.dumps(body).encode()
    asked = urllib.request.Request(
        url, data=data, headers={'Content-Type': 'application/json', **headers}, method=method)
    with urllib.request.urlopen(asked, timeout=15) as reply:
        text = reply.read()
    return json.loads(text) if text else {}


def until(what, body, seconds=120):
    for _ in range(seconds * 4):
        try:
            found = body()
            if found:
                return found
        except (OSError, ValueError, KeyError):
            pass
        time.sleep(.25)
    raise RuntimeError(f'{what} did not get ready')


def navidrome(binary, root, music, password):
    port = free_port()
    log = (root / 'navidrome.log').open('w')
    (root / 'navidrome').mkdir()
    environment = {
        'PATH': os.environ['PATH'], 'HOME': str(root), 'ND_MUSICFOLDER': str(music),
        'ND_DATAFOLDER': str(root / 'navidrome'), 'ND_ADDRESS': '127.0.0.1', 'ND_PORT': str(port),
        'ND_ENABLEINSIGHTSCOLLECTOR': 'false', 'ND_ENABLEEXTERNALSERVICES': 'false', 'ND_BASEURL': '/music',
        'ND_FFMPEGPATH': shutil.which('ffmpeg')}
    server = subprocess.Popen([str(binary)], env=environment, cwd=root, stdout=log, stderr=log)
    base = f'http://127.0.0.1:{port}/music'
    try:
        until('Navidrome', lambda: request(f'{base}/auth/createAdmin', {'username': USER, 'password': password}))
        query = urllib.parse.urlencode({'u': USER, 'p': password, 'v': '1.16.1', 'c': 'fixture', 'f': 'json'})
        request(f'{base}/rest/startScan.view?{query}')
        until('Navidrome’s library', lambda: request(
            f'{base}/rest/getScanStatus.view?{query}')['subsonic-response']['scanStatus']['count'] >= len(SONGS))
    except BaseException:
        server.kill()
        raise
    return server, f'{base} {USER} {password}'


def jellyfin(binary, root, music, password):
    port = free_port()
    log = (root / 'jellyfin.log').open('w')
    folders = {name: root / 'jellyfin' / name for name in ('data', 'config', 'cache', 'logs')}
    for folder in folders.values():
        folder.mkdir(parents=True)
    (folders['config'] / 'network.xml').write_text(
        '<?xml version="1.0"?><NetworkConfiguration><BaseUrl>/jellyfin</BaseUrl>'
        f'<InternalHttpPort>{port}</InternalHttpPort><EnableIPv4>true</EnableIPv4><EnableIPv6>false</EnableIPv6>'
        '<EnableHttps>false</EnableHttps><EnableRemoteAccess>false</EnableRemoteAccess><AutoDiscovery>false</AutoDiscovery>'
        '<LocalNetworkAddresses><string>127.0.0.1</string></LocalNetworkAddresses></NetworkConfiguration>')
    server = subprocess.Popen(
        [str(binary), '--nowebclient', '--datadir', folders['data'], '--configdir', folders['config'],
         '--cachedir', folders['cache'], '--logdir', folders['logs'], '--ffmpeg', shutil.which('ffmpeg')],
        env={'PATH': os.environ['PATH'], 'HOME': str(root)}, cwd=root, stdout=log, stderr=log)
    base = f'http://127.0.0.1:{port}/jellyfin'
    headers = {'Authorization': 'MediaBrowser Client="Fixture", Device="Fixture", DeviceId="fixture", Version="1"'}
    try:
        until('Jellyfin', lambda: request(f'{base}/Startup/Configuration', headers=headers))
        until('Jellyfin’s first user', lambda: request(f'{base}/Startup/User', headers=headers))
        request(f'{base}/Startup/Configuration', {
            'UICulture': 'en-US', 'MetadataCountryCode': 'US', 'PreferredMetadataLanguage': 'en'}, headers)
        request(f'{base}/Startup/User', {'Name': USER, 'Password': password}, headers)
        request(f'{base}/Startup/Complete', {}, headers)
        login = request(f'{base}/Users/AuthenticateByName', {'Username': USER, 'Pw': password}, headers)
        headers = {'Authorization': headers['Authorization'] + f', Token="{login["AccessToken"]}"'}
        query = urllib.parse.urlencode({'name': 'Music', 'collectionType': 'music', 'refreshLibrary': 'true'})
        request(f'{base}/Library/VirtualFolders?{query}', {'LibraryOptions': {
            'PathInfos': [{'Path': str(music)}], 'EnableRealtimeMonitor': False, 'EnableInternetProviders': False,
            'TypeOptions': [
                {'Type': kind, 'MetadataFetchers': [], 'MetadataFetcherOrder': [], 'ImageFetchers': [], 'ImageFetcherOrder': []}
                for kind in ('MusicAlbum', 'MusicArtist', 'Audio')]}}, headers)
        query = urllib.parse.urlencode({
            'userId': login['User']['Id'], 'recursive': 'true', 'includeItemTypes': 'Audio', 'limit': 100})

        def scanned():
            scan = next(task for task in request(f'{base}/ScheduledTasks', headers=headers) if task['Key'] == 'RefreshLibrary')
            if scan['State'] != 'Idle':
                return False
            # The songs are there before their tags are, so only what an ended scan leaves counts. One that began before
            # the library was there finds nothing, and no other follows by itself.
            if len(request(f'{base}/Items?{query}', headers=headers)['Items']) >= len(SONGS):
                return True
            request(f'{base}/Library/Refresh', {}, headers)
            return False
        until('Jellyfin’s library', scanned, 60)
    except BaseException:
        server.kill()
        raise
    return server, f'{base} {USER} {password}'


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--navidrome', type=Path)
    parser.add_argument('--jellyfin', type=Path)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('command', nargs=argparse.REMAINDER)
    options = parser.parse_args()
    command = options.command[1:] if options.command[:1] == ['--'] else options.command
    if not command or not (options.navidrome or options.jellyfin):
        parser.error('a server and a command are needed')
    root = options.output.resolve()
    root.mkdir(parents=True)
    root.chmod(0o700)
    make_music(root / 'music')
    environment, servers = dict(os.environ), []
    try:
        for name, start in (('navidrome', navidrome), ('jellyfin', jellyfin)):
            if binary := getattr(options, name):
                server, words = start(binary.resolve(), root, root / 'music', secrets.token_hex(12))
                servers.append(server)
                environment[f'MUSIX_TEST_{name.upper()}'] = words
        sys.exit(subprocess.run(command, env=environment).returncode)
    finally:
        for server in servers:
            server.terminate()
        for server in servers:
            try:
                server.wait(timeout=10)
            except subprocess.TimeoutExpired:
                server.kill()


if __name__ == '__main__':
    main()
