import importlib.util
import pathlib
import unittest

spec=importlib.util.spec_from_file_location('catalog',pathlib.Path(__file__).parents[1]/'helper/catalog.py')
catalog=importlib.util.module_from_spec(spec)
spec.loader.exec_module(catalog)

# The app canonicalises every path before the helper sees it -- QFileInfo::canonicalFilePath
# on the C++ side, Path.resolve() in the helper -- so the tests hand it canonical paths too.
# On macOS the temp directory sits behind the /var -> /private/var symlink.
class CatalogTests(unittest.TestCase):
    def test_lyrics_fallback_matching_and_limits(self):
        from unittest.mock import patch, MagicMock
        import json, tempfile
        from urllib.error import HTTPError
        req=dict(title='Song',artist='Artist',seconds=120)
        data=dict(trackName='Song',artistName='Artist',duration=120,syncedLyrics='[00:01] Hello')
        response=MagicMock();response.__enter__.return_value=response
        with patch('urllib.request.urlopen',return_value=response) as get:
            response.read.return_value=json.dumps(data).encode()
            self.assertEqual(catalog.lyric_fallback(req)['source'],'LRCLIB')
            self.assertEqual(get.call_args.kwargs['timeout'],8)
            for field,value in [('trackName','Song (Live)'),('artistName','Other'),('duration',124)]:
                response.read.return_value=json.dumps({**data,field:value}).encode()
                self.assertIsNone(catalog.lyric_fallback(req))
            response.read.return_value=b'x'*1048577
            self.assertIsNone(catalog.lyric_fallback(req))
        with tempfile.TemporaryDirectory() as cache:
            req['lyricCache']=cache
            with patch('urllib.request.urlopen',side_effect=HTTPError('',429,'limit',{'Retry-After':'600'},None)) as get:
                self.assertIsNone(catalog.lyric_fallback(req))
                self.assertIsNone(catalog.lyric_fallback(req))
                self.assertEqual(get.call_count,1)

    def test_secondary_lyrics_preserve_primary_and_recover_failure(self):
        from unittest.mock import patch, MagicMock
        api=MagicMock();api.get_watch_playlist.return_value={'lyrics':'source'}
        api.get_lyrics.return_value={'lyrics':'Primary plain'}
        req={'op':'lyrics','id':'abcdefghijk','fallback':True}
        with patch.dict('sys.modules',{'ytmusicapi':MagicMock(YTMusic=MagicMock(return_value=api))}):
            with patch.object(catalog,'lyric_fallback',side_effect=OSError('offline')):
                self.assertEqual(catalog.run(req)['lyrics'],'Primary plain')
            api.get_lyrics.return_value={'lyrics':[{'text':'Timed','start_time':1000}]}
            with patch.object(catalog,'lyric_fallback') as fallback:
                self.assertTrue(catalog.run(req)['lines']);fallback.assert_not_called()
            api.get_watch_playlist.side_effect=OSError('primary unavailable')
            with patch.object(catalog,'lyric_fallback',return_value={'source':'LRCLIB','lrc':'[00:01] Fallback'}):
                self.assertEqual(catalog.run(req)['source'],'LRCLIB')

    def test_local_metadata_embedded_art_and_missing_files(self):
        import subprocess, tempfile
        from urllib.parse import urlparse, unquote
        with tempfile.TemporaryDirectory() as directory:
            root=pathlib.Path(directory).resolve();cover=root/'embedded-source.jpg';song=root/'Café #1.flac'
            def ff(*args): subprocess.run(['ffmpeg','-nostdin','-v','error',*args],check=True,capture_output=True,timeout=10)
            ff('-f','lavfi','-i','color=c=blue:s=32x32','-frames:v','1','-threads','1',str(cover))
            ff('-f','lavfi','-i','anullsrc=r=44100:cl=mono','-i',str(cover),'-map','0:a','-map','1:v','-c:a','flac','-c:v','copy','-disposition:v','attached_pic','-t','1','-metadata','title=Tagged title','-metadata','artist=Artist',str(song))
            alias=root/'alias.flac';alias.symlink_to(song)
            result=catalog.local_files({'files':[str(song),str(alias),str(root/'missing.mp3')],'artDirectory':str(root/'art')})
            self.assertEqual(len(result['items']),2)
            self.assertEqual(result['items'][0]['id'],result['items'][1]['id'])
            self.assertEqual(result['items'][0]['title'],'Tagged title')
            self.assertEqual(result['items'][0]['videoId'],'')
            self.assertTrue(pathlib.Path(unquote(urlparse(result['items'][0]['art']).path)).is_file())
            self.assertEqual(result['failed'],['missing.mp3'])

    def test_folder_scan_nested_dedup_and_incremental(self):
        import tempfile
        with tempfile.TemporaryDirectory() as directory:
            root=pathlib.Path(directory).resolve(); nested=root/'Album';nested.mkdir()
            song=nested/'Café.FLAC';song.write_bytes(b'fixture')
            (root/'ignore.txt').write_text('not audio')
            (root/'alias.flac').symlink_to(song)
            (nested/'loop').symlink_to(root, target_is_directory=True)
            result=catalog.scan_music_folders({'folders':[str(root),str(nested)]})
            self.assertEqual(result['files'],[str(song)])
            self.assertFalse(result['limited'])
            st=song.stat();known={str(song):f'{st.st_mtime_ns}:{st.st_size}'}
            self.assertEqual(catalog.scan_music_folders({'folders':[str(root)],'known':known})['files'],[])
            song.write_bytes(b'changed fixture')
            self.assertEqual(catalog.scan_music_folders({'folders':[str(root)],'known':known})['files'],[str(song)])
            self.assertEqual(catalog.scan_music_folders({'folders':[str(root/'absent')]})['failed'],1)

    def test_cleanup_exact_identity_and_missing_files(self):
        import tempfile
        with tempfile.TemporaryDirectory() as directory:
            root=pathlib.Path(directory).resolve();song=root/'Song.flac';song.write_bytes(b'audio')
            alias=root/'Alias.flac';alias.symlink_to(song)
            rows=[dict(id='a',videoId='a',title='Song'),dict(id='b',videoId='b',title='Song'),dict(id='c',videoId='a'),dict(localPath=str(song)),dict(localPath=str(alias)),dict(localPath=str(root/'Gone.mp3'))]
            issues=catalog.playlist_cleanup({'rows':rows})['issues']
            self.assertEqual(issues,[dict(index=2,duplicate=True,missing=False),dict(index=4,duplicate=True,missing=False),dict(index=5,duplicate=False,missing=True)])
            self.assertTrue(song.exists())

    def test_normalization(self):
        t=catalog.normalize({'title':'Song','videoId':'12345678901','artists':[{'name':'Artist','id':'UC1'}], 'album':{'name':'Album','id':'MPRE1'},'duration':'3:04','isExplicit':True},'song')
        self.assertEqual((t['kind'],t['artist'],t['albumId'],t['duration']),('song','Artist','MPRE1','3:04'))
        self.assertTrue(t['explicit'])
    def test_parent_art_and_album(self):
        p={'type':'album','title':'Record','browseId':'MPRE1','artists':[{'name':'A'}],'thumbnails':[{'url':'https://example.com/a.jpg'}]}
        t=catalog.normalize({'videoId':'12345678901'},'song',p)
        self.assertEqual(t['art'],'https://example.com/a.jpg')
        self.assertEqual(t['album'],'Record')
    def test_unavailable_and_empty(self):
        self.assertEqual(catalog.clean([{},None,{'title':'No ID'}]),[])
        self.assertFalse(catalog.normalize({'videoId':'12345678901','isAvailable':False})['available'])
    def test_artist_search_name(self):
        t=catalog.normalize({'artist':'Nujabes','browseId':'UC1','resultType':'artist'},'artist')
        self.assertEqual(t['title'],'Nujabes')
    def test_timed_lyrics(self):
        from dataclasses import make_dataclass
        Line=make_dataclass('Line',[('text',str),('start_time',int),('end_time',int),('id',int)])
        data=catalog.normalize_lyrics({'lyrics':[Line('Second',3000,4000,2),Line('First',1000,2000,1),{'text':'invalid','start_time':-1}]})
        self.assertEqual([l['start'] for l in data['lines']],[1000,3000])
        self.assertEqual(data['lyrics'],'First\nSecond')
        self.assertEqual(catalog.normalize_lyrics({'lyrics':'Plain'})['lines'],[])
        self.assertEqual(catalog.normalize_lyrics(None),{'lyrics':'','lines':[]})
    def test_streaming_quality_formats(self):
        standard=catalog.audio_format('standard')
        saver=catalog.audio_format('saver')
        # Standard takes Opus in WebM first, which is what YouTube serves best.
        self.assertTrue(standard.startswith('bestaudio[ext=webm]/'))
        self.assertNotIn('abr', standard)
        # Data saver caps the bitrate on every choice, and still ends somewhere.
        self.assertTrue(all('[abr<=80]' in c for c in saver.split('/')[:-1]))
        self.assertTrue(saver.endswith('/worstaudio'))
        # A retry asks a different container, not the same stream again.
        self.assertTrue(catalog.audio_format('standard',True).startswith('bestaudio[ext=m4a]/'))
        self.assertTrue(catalog.audio_format('saver',True).startswith('bestaudio[ext=m4a][abr<=80]/'))
        # Anything that is not a quality this build knows streams normally.
        for unknown in ('','lossless',None):
            self.assertEqual(catalog.audio_format(unknown),standard)

    def test_playable_containers_are_never_left(self):
        # macOS's player cannot open WebM, so when the app names what it can
        # play, no choice in the chain may fall outside it -- not the capped
        # one, not the fallback, not the last resort.
        for quality in ('standard','saver'):
            for fallback in (False,True):
                choices=catalog.audio_format(quality,fallback,['m4a']).split('/')
                self.assertTrue(all('[ext=m4a]' in c for c in choices), choices)
        # Data saver still prefers something under the cap first.
        self.assertTrue(catalog.audio_format('saver',False,['m4a']).startswith('bestaudio[ext=m4a][abr<=80]/'))
        # Naming nothing leaves the Linux behaviour exactly as it was.
        for quality in ('standard','saver'):
            for fallback in (False,True):
                self.assertEqual(catalog.audio_format(quality,fallback,None),catalog.audio_format(quality,fallback))
                self.assertEqual(catalog.audio_format(quality,fallback,[]),catalog.audio_format(quality,fallback))

    def test_playable_reaches_ytdlp(self):
        from unittest.mock import patch, MagicMock
        downloader=MagicMock();downloader.__enter__.return_value=downloader
        downloader.extract_info.return_value={'url':'https://example.invalid/a','duration':1}
        with patch.dict('sys.modules',{'yt_dlp':MagicMock(YoutubeDL=MagicMock(return_value=downloader))}) as mods:
            catalog.run({'op':'resolve','id':'abcdefghijk','quality':'standard','playable':['m4a']})
            self.assertEqual(mods['yt_dlp'].YoutubeDL.call_args[0][0]['format'],catalog.audio_format('standard',False,['m4a']))

    def _resolve(self,outcome=None,**request):
        from unittest.mock import patch, MagicMock
        class DownloadError(Exception): pass
        downloader=MagicMock();downloader.__enter__.return_value=downloader;downloader.__exit__.return_value=False
        downloader.extract_info.return_value={'url':'https://example.invalid/a','duration':1,'http_headers':{'User-Agent':'x'}}
        if outcome: downloader.extract_info.side_effect=DownloadError(outcome)
        ytdlp=MagicMock(YoutubeDL=MagicMock(return_value=downloader));ytdlp.utils.DownloadError=DownloadError
        with patch.dict('sys.modules',{'yt_dlp':ytdlp}):
            try: reply=catalog.run({'op':'resolve','id':'abcdefghijk','playable':['m4a'],**request})
            except DownloadError as exc: reply=str(exc)
        opts=ytdlp.YoutubeDL.call_args[0][0]
        return reply,opts['format'],opts['extractor_args'].get('youtube',{}).get('player_client')

    def test_an_app_that_streams_gets_one_address(self):
        reply,chosen,_=self._resolve(stream=True)
        self.assertEqual(reply,{'url':'https://example.invalid/a','headers':{'User-Agent':'x'},'seconds':1})
        # A list of pieces, as some of YouTube's apps are given, cannot be read from the middle.
        self.assertTrue(all(c.endswith('[protocol=https]') and '[ext=m4a]' in c for c in chosen.split('/')),chosen)
        self.assertNotIn('protocol',self._resolve()[1])

    def test_an_app_that_was_refused_asks_as_another_client(self):
        self.assertEqual([self._resolve(stream=True,refusals=n)[2] for n in (0,1,2,9)],[None,['ios_producer'],None,None])
        self.assertIsNone(self._resolve()[2])

    def test_a_song_without_such_an_address_is_no_failure(self):
        missing='ERROR: [youtube] abcdefghijk: Requested format is not available. Use --list-formats'
        self.assertEqual(self._resolve(missing,stream=True)[0]['url'],'')
        self.assertEqual(self._resolve(missing)[0],missing)
        gone='ERROR: [youtube] abcdefghijk: Video unavailable'
        self.assertEqual(self._resolve(gone,stream=True)[0],gone)

    def test_streaming_quality_reaches_ytdlp(self):
        from unittest.mock import patch, MagicMock
        for quality,expected in [('saver',catalog.audio_format('saver')),('standard',catalog.audio_format('standard'))]:
            downloader=MagicMock();downloader.__enter__.return_value=downloader
            downloader.extract_info.return_value={'url':'https://example.invalid/a','duration':1}
            with patch.dict('sys.modules',{'yt_dlp':MagicMock(YoutubeDL=MagicMock(return_value=downloader))}) as mods:
                catalog.run({'op':'resolve','id':'abcdefghijk','quality':quality})
                self.assertEqual(mods['yt_dlp'].YoutubeDL.call_args[0][0]['format'],expected)

    # YouTube's audio is fragmented MP4. macOS's player measures such a file at
    # twice its length and plays on, silent, to the doubled end (a 4:45 song
    # showed 9:30); the same audio rewritten whole is measured correctly. The
    # helper makes sure what it hands the player is whole, whether or not ffmpeg
    # happens to be on PATH, which it is not for an app opened from Finder.
    def _audio(self, folder, fragmented, seconds=4):
        import shutil, subprocess
        if not shutil.which('ffmpeg'): self.skipTest('ffmpeg is needed to make the fixture')
        path=str(pathlib.Path(folder)/('fragmented.m4a' if fragmented else 'whole.m4a'))
        flags=['-movflags','frag_keyframe+empty_moov+default_base_moof'] if fragmented else []
        subprocess.run(['ffmpeg','-nostdin','-v','error','-f','lavfi','-i','sine=frequency=330:sample_rate=44100','-t',str(seconds),
                        '-c:a','aac','-b:a','96k',*flags,'-f','mp4',path],check=True,capture_output=True,timeout=20)
        return path

    def _duration(self, path):
        import subprocess
        return float(subprocess.run(['ffprobe','-v','error','-show_entries','format=duration','-of','csv=p=0',path],
                                    check=True,capture_output=True,text=True,timeout=10).stdout)

    def test_fragmented_audio_is_made_whole(self):
        import shutil, tempfile
        from unittest.mock import patch
        with tempfile.TemporaryDirectory() as folder:
            folder=str(pathlib.Path(folder).resolve())
            path=self._audio(folder,True)
            before=self._duration(path)
            self.assertTrue(catalog.fragmented_mp4(path))
            with patch.object(catalog,'_FFMPEG_DIR',str(pathlib.Path(shutil.which('ffmpeg')).parent)):
                self.assertTrue(catalog.make_whole(path))
            self.assertFalse(catalog.fragmented_mp4(path))
            self.assertAlmostEqual(self._duration(path),before,delta=0.05)
            self.assertEqual(sorted(p.name for p in pathlib.Path(folder).iterdir()),['fragmented.m4a'])

    def test_whole_audio_is_left_alone(self):
        import tempfile
        from unittest.mock import patch
        with tempfile.TemporaryDirectory() as folder:
            path=self._audio(folder,False)
            original=pathlib.Path(path).read_bytes()
            self.assertFalse(catalog.fragmented_mp4(path))
            # Nothing is run for a file that needs nothing: not even a missing ffmpeg matters.
            with patch.object(catalog,'_FFMPEG_DIR','/nonexistent'):
                self.assertTrue(catalog.make_whole(path))
            self.assertEqual(pathlib.Path(path).read_bytes(),original)

    def test_a_failed_repair_leaves_the_file_playable(self):
        import tempfile
        from unittest.mock import patch
        with tempfile.TemporaryDirectory() as folder:
            path=self._audio(folder,True)
            original=pathlib.Path(path).read_bytes()
            with patch.object(catalog,'_FFMPEG_DIR','/nonexistent'):
                self.assertFalse(catalog.make_whole(path))
            self.assertEqual(pathlib.Path(path).read_bytes(),original)
            self.assertEqual(sorted(p.name for p in pathlib.Path(folder).iterdir()),['fragmented.m4a'])

    def test_buffering_leaves_the_repair_to_the_helper(self):
        import tempfile
        from unittest.mock import patch, MagicMock
        # The helper empties the buffer folder first, so the finished download
        # is made somewhere else and named as yt-dlp's would be.
        with tempfile.TemporaryDirectory() as folder, tempfile.TemporaryDirectory() as made:
            folder=str(pathlib.Path(folder).resolve())
            path=self._audio(str(pathlib.Path(made).resolve()),False)
            downloader=MagicMock();downloader.__enter__.return_value=downloader
            downloader.extract_info.return_value={'duration':4}
            downloader.prepare_filename.return_value=path
            with patch.dict('sys.modules',{'yt_dlp':MagicMock(YoutubeDL=MagicMock(return_value=downloader))}) as mods, \
                 patch.object(catalog,'_FFMPEG_DIR','/opt/musix/ffmpeg'):
                result=catalog.run({'op':'buffer','id':'abcdefghijk','directory':folder,'quality':'standard','playable':['m4a']})
                options=mods['yt_dlp'].YoutubeDL.call_args[0][0]
                self.assertEqual(options['max_filesize'],32*1024*1024)
                catalog.run({'op':'buffer','id':'abcdefghijk','directory':folder,'maxBytes':300*1024*1024})
                self.assertEqual(mods['yt_dlp'].YoutubeDL.call_args[0][0]['max_filesize'],300*1024*1024)
            # yt-dlp's own repair needs ffmpeg on PATH and aborts the download
            # when it cannot run; it is off, and ffmpeg is named for anything else.
            self.assertEqual(options['fixup'],'never')
            self.assertEqual(options['ffmpeg_location'],'/opt/musix/ffmpeg')
            self.assertTrue(result['whole'])
            self.assertEqual(result['file'],path)

    def _buffer(self,outcomes):
        import tempfile
        from unittest.mock import patch, MagicMock
        left=list(outcomes);asked=[]
        with tempfile.TemporaryDirectory() as folder:
            path=pathlib.Path(folder).resolve()/'abcdefghijk.m4a'
            def extract(*_,**__):
                # What an earlier try left behind must be gone by the next one.
                self.assertEqual(list(path.parent.iterdir()),[])
                outcome=left.pop(0);path.with_suffix('.part').write_bytes(b'x')
                if outcome: raise RuntimeError(outcome)
                path.write_bytes(b'audio');return {'duration':4}
            downloader=MagicMock();downloader.__enter__.return_value=downloader;downloader.__exit__.return_value=False
            downloader.extract_info.side_effect=extract;downloader.prepare_filename.return_value=str(path)
            def make(opts):
                asked.append(opts.get('extractor_args',{}).get('youtube',{}).get('player_client'));return downloader
            with patch.dict('sys.modules',{'yt_dlp':MagicMock(YoutubeDL=make)}), patch.object(catalog,'make_whole',return_value=True):
                try: return pathlib.Path(catalog.run({'op':'buffer','id':'abcdefghijk','directory':folder})['file']).name,asked
                except RuntimeError as exc: return str(exc),asked

    def test_a_refused_download_is_asked_for_again(self):
        refused='ERROR: unable to download video data: HTTP Error 403: Forbidden'
        other=['ios_producer'];song='abcdefghijk.m4a'
        self.assertEqual(self._buffer([None]),(song,[None]))
        self.assertEqual(self._buffer([refused,None]),(song,[None,other]))
        self.assertEqual(self._buffer([refused,refused,None]),(song,[None,other,None]))
        self.assertEqual(self._buffer([refused]*5),(refused,[None,other,None]))
        # What is wrong with the other client is not what is wrong with the song.
        self.assertEqual(self._buffer([refused,'ERROR: Requested format is not available',None]),(song,[None,other,None]))
        self.assertEqual(self._buffer([refused,'ERROR: Requested format is not available',refused]),(refused,[None,other,None]))

    def test_other_download_failures_are_not_repeated(self):
        for error in ('ERROR: [youtube] abcdefghijk: Video unavailable','ERROR: [youtube] Unable to download API page: HTTP Error 403: Forbidden','ERROR: unable to download video data: HTTP Error 429: Too Many Requests','This track is too large for temporary buffering'):
            self.assertEqual(self._buffer([error]*3),(error,[None]))

    def test_image_size(self):
        self.assertEqual(catalog.artwork({'thumbnails':[{'url':'https://yt3.googleusercontent.com/a=w60-h60-l90-rj'}]}),'https://yt3.googleusercontent.com/a=w544-h544-l90-rj')

if __name__=='__main__':unittest.main()
