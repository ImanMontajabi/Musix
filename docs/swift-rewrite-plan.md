# The Swift rewrite: architecture and plan

Approved on 1 January 2027. Musix 1.0.0 is a new native app in Swift 6 and SwiftUI for macOS 27 and later, built on
the `swift` branch. 0.19.x, the C++/Qt app on `main`, stays usable beside it.

## Architecture

- **Target:** macOS 27.0 only. No fallback layers and no `#available` branches.
- **App:** SwiftUI with `@Observable` and structured concurrency; AppKit for window level, Spaces and chrome.
- **`MusixKit` package:** models, engine, helpers, storage and sources, testable without the app.
- **Audio:** `AVAudioEngine` for every source. Core Audio's decoders read the common formats; the bundled ffmpeg
  decodes WebM and WMA, and what Telegram and the music servers stream.
- **Python helpers:** kept in Phase 1 behind one Swift actor that speaks their existing JSON messages.
- **Secrets:** 0600 files. With an ad-hoc signature the Keychain would ask again after every update.
- **Data:** a new bundle ID (`com.imanmontajabi.MusixPlayer`) and data folder (`Musix`). The 0.19.x library is read, copied and never written to.
- **Dropped on purpose:** Material colour variants, motion schemes and shape styles. Accent colour, artwork colour
  and both visualizers (pixel rain, snake) stay.

## Two hooks that later features depend on

Both are built in Phase 1 with nothing behind them, so that Phase 4 fills them in without a refactor.

### Phase 1.2: network settings in the helper bridge (for proxy support)

- The bridge takes one `NetworkSettings` value and hands it to **every** helper process it starts: `catalog.py`,
  `online_artwork.py` and `telegram.py`. No call site builds an environment of its own. Phase 1 passes "no proxy".
- It travels in the process environment or on stdin, never in the arguments, which any process on the Mac can read.
  A proxy password is a secret like any other: a 0600 file, and never in a log or an error message.
- The helpers need different things. yt-dlp, `requests` (ytmusicapi) and `urllib` read `HTTP_PROXY`, `HTTPS_PROXY`
  and `NO_PROXY`. **Telethon does not**: `telegram.py` has to pass `proxy=` to `TelegramClient`, and that needs
  `python-socks`, which is not in the bundled runtime. SOCKS for `requests` needs PySocks, and `urllib` has no SOCKS.
- `NO_PROXY` always holds `127.0.0.1` and `localhost`: a Telegram song streams from the helper's own loopback server.
- `telegram.py` is long-lived, so changing the setting has to restart it. The bridge owns that restart.
- Swift's own requests (Subsonic, Jellyfin, ListenBrainz, covers, the update check) come from one `URLSession`
  factory that reads the same value.

### Phase 1.4: the signal chain (for EQ, rooms, crossfeed, speed and loudness)

```
file → decode → speed/pitch (5) → per-song gain → deck A: player → fade ┐
                                                                        ├ mix → EQ (1) → room (2) → crossfeed (3) → loudness, limiter (7) → output
file → decode → speed/pitch (5) → per-song gain → deck B: player → fade ┘
```

- One type owns the graph, and every slot exists from the first version, bypassed. Turning an effect on changes a
  node's parameters or its bypass; it never rewires a running engine, which can click or drop audio.
- Speed, pitch and the song's gain are applied while decoding (`SongReader`, `TempoStage`), not by a node in the graph.
  `AVAudioUnitTimePitch` reads thousands of frames ahead even when bypassed: in the graph it made a pause play on, a
  seek start with silence, and the player's clock run ahead of the song. Each song has its own, so in a crossfade the
  two can differ. Position, lyrics, scrobbling and the crossfade point count the song's time, not the clock's.
- The limiter is last, so nothing an earlier slot adds can clip. Visualizers tap the signal after it.
- EQ is kept per output device, and crossfeed is for headphones, so the chain is told which output it plays to by
  the same watcher that handles disconnects. A device change rebuilds the graph for the new format and restores the
  slots' settings.
- Rooms and crossfeed have no ready-made Apple node that is known to sound right here: each gets a listening test
  before it is built (a reverb unit or convolution; a small custom Audio Unit).
- The chain renders offline in tests (`enableManualRenderingMode`): with every slot bypassed the output matches the
  input, and each slot is checked on its own.

## Phases

How they are carried out, and the five checkpoints with the user, is in CLAUDE.md, "Phase-by-Phase Autonomous Execution
Policy".

| | What | Done when |
|---|---|---|
| 0 | 0.19.1, `main` merged into `swift`, CI adjustments | both branches are green |
| 1.1 | `project.yml`, app shell, first tests | CI builds and tests it on macOS 27; then the three required checks go on, before 1.2 opens |
| 1.2 | Helper bridge; Python and ffmpeg in the bundle | a catalogue search works from the DMG, and the bridge has its network hook |
| 1.3 | Import of the 0.19.x library | the original's checksums are unchanged |
| 1.4 | Engine, media keys, output disconnects | gapless and crossfade work, and the chain has every slot above |
| 1.5 | Main window, floating player bar, local files, YouTube | a YouTube song plays to its end from the DMG under Finder's environment; nightlies are on since Checkpoint 1 |
| 2 | Telegram, Subsonic, Jellyfin | each source does what it does in 0.19.x |
| 3 | Everything else in 0.19.x, lyrics from music servers included | the parity list is empty |
| 4 | The features below | each one ships with tests |
| 5 | Performance, accessibility, 1.0.0 | `swift` replaces `main` |

## Carried over from 0.19.x

Telegram (sign-in, sources, incremental refresh and full resync, title cleaning, lazy covers, streaming, Keep
offline), Control Center and media keys, pause and recovery when an output disconnects, Pin on top across Spaces and
fullscreen, ListenBrainz with its retry queue, gapless and crossfade, per-song gain, resume for long recordings,
listening sessions, sleep fade, playlist versions, follows, listening stats, M3U, undo, type-to-jump, quick actions,
the resolver's self-repair and the update check.

## Phase 4: features taken from Sung

The numbers are from the comparison with upstream Sung that the choice was made on.

- **Audio:** EQ per output (1), rooms: hall, wide, next door, old radio (2), headphone crossfeed (3), slowed and
  sped-up presets (5), loudness target and limiter (7), sleep timer at a clock time (51)
- **Now Playing:** Flow stage (9), four mini player shapes (17)
- **Lyrics:** word and letter timing (20), choosing a version (21), smaller second voices (23), copying lines (24)
- **Library:** sortable table (26), smart playlist rules (28), playlist folders (29), stars on any song (30),
  "Not for me" (31), offline YouTube and server songs (34)
- **Discover:** charts (35), moods (36), new albums and videos (37), search suggestions (39)
- **System:** menu bar and background playback (42), keep awake (43), less animation on battery (44), App Intents
  (47), proxy (48)

Everything else in Sung is skipped for now.
