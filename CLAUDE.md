# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

Musix is a native Material 3 music player built with C++20/Qt 6 (Quick/QML) that plays YouTube Music, local files, and Subsonic/Navidrome or Jellyfin servers. It is a macOS app (Apple Silicon, macOS 14 and later); the source, binary and several paths still say `sung`, which is deliberate.

**Musix is its own project, not a fork that tracks Sung.** Upstream Sung (the `upstream` remote, yappologistic/Sung, fetch-only) is read for ideas and nothing more: do not plan or propose merges from it, and do not keep code shaped for future merges. When an upstream idea is worth having, build it the Musix way.

**Musix is macOS-only from 0.14.0 on.** New features do not need Linux support and are not tested there. The Linux code already in the tree (MPRIS, D-Bus notifications, `windowchrome.cpp`, the XDG paths) stays until it gets in the way, but nothing new has to keep it working.

## The Swift rewrite

Musix is being rewritten in Swift and SwiftUI on the `swift` branch, starting at version 1.0.0. `main` holds the C++/Qt app (0.19.x), which gets fixes only until the rewrite replaces it. The approved architecture, phases and features are in `docs/swift-rewrite-plan.md`: read it before starting a phase, and change it only with the user's OK. Phase 1.2's helper bridge must leave its network-settings hook and Phase 1.4's signal chain all its slots, as described there. Everything below about Qt, QML, CMake and `Backend` describes that app: on `swift` it is the reference for behaviour, not the code to extend. The three sections that follow come from ImanMontajabi/Rat and apply to every change on `swift`; the rules in "Working on this machine" apply to both apps and win where they are stricter.

## Mandatory Proven Verification & Non-Regression Policy

These rules apply to every change. A change that does not meet them is not done, whatever its tests say.

- **Never present a feature, bug fix or optimization as done without proven verification.** Every change needs all three, reported in the PR's checklist with the commands and their results:
  1. **Automated tests:** unit or integration tests for the new behaviour (`scripts/test-swift.sh`; `python3 -I -m unittest discover -s scripts -p 'test_*.py'` for scripts).
  2. **UI tests** when a change touches views or the state they show: `scripts/test-ui.sh` passes, with new accessibility identifiers and UI tests for new controls. It takes over the keyboard and mouse, so ask the user before each run.
  3. **Live verification** in the installed Release build (`scripts/build-release.sh`), with the behaviour observed for real: a song that plays to its end, the real server or account, the packaged app under Finder's bare environment (see Releasing, step 3). Use `MUSIX_PROFILE` or, when the real profile is needed, a backup first. If a live check could not be done, the PR says so and the change is not called done.
- **Zero regression tolerance.** Every bug fix and optimization runs the full existing suites and the PR reports their counts. A failing or newly skipped test blocks the PR until it is fixed, not re-recorded or disabled to pass. A feature of 0.19.0 that the rewrite drops is dropped by a decision the PR names, never by omission.
- **Resource discipline.** Every PR measures Musix with `scripts/measure-resources.sh 60` (CPU average and peak in %, RSS average and peak in MB) on the installed build before and after the change, under the same conditions (the same song playing, the same window), and reports both. A rise needs a reason in the PR.

## Workflow (mandatory)

GitHub rulesets protect `main`, `swift` and `release`: changes come through a pull request, with no force pushes and no deletion. Administrators can bypass them, and so can anything using the maintainer's sign-in, Claude included: never use that to push directly or to merge past a red check.

- **Branches:** `swift` is integration for the rewrite, `main` is the C++/Qt app, `release` is the stable line. Work on `feat/<name>`, `fix/<name>`, `ci/<name>`, `test/<name>` or `docs/<name>`, branched from an up-to-date `swift`; one logical change per branch. A fix for the C++/Qt app branches from `main` and goes back there.
- **Changelog fragment:** every branch adds `changelog.d/<slug>.<type>.md` (see `changelog.d/README.md`). `scripts/changelog.py new <type> <slug> "…"` creates one; `scripts/changelog.py check --base origin/swift` is what CI runs. Only a PR that changes nothing for anyone may use the `skip-changelog` label instead.
- **Version:** the root `Version` file (`X.Y.Z`) is the Swift app's single source of truth and holds the version being developed. `scripts/version.sh set X.Y.Z` writes it and `project.yml`'s `MARKETING_VERSION`; `scripts/version.sh check` fails when they differ.
- **Pull request:** push the branch and open it with `gh pr create --base swift`, filling in `.github/pull_request_template.md`. Merge only when CI is green.
- **Releases:** a merge into `swift` publishes a public nightly pre-release while the repository variable `PUBLISH_NIGHTLIES` is `true`, which it has been since the user approved Checkpoint 1. A stable release is a PR into `release`, merged with a merge commit: the release workflow publishes `v<Version>` when `Version` is higher than the last stable tag, then opens a PR into `main` that compiles the fragments into `CHANGELOG.md` and bumps `Version`. Merging into `release` publishes a release: only the user does it.

### Required checks

**Protect swift** and **Protect release** require `Build and test` and `Release build and DMG` (`ci.yml`) and `Changelog and version` (`changelog.yml`), from GitHub Actions. Renaming one of those jobs blocks every merge until the rulesets name it too. Never require `UI tests (informational)`, or `Security audit`: it only runs for some paths, and a required check that does not run blocks the merge for good.

### When the rewrite is ready to replace the C++/Qt app

Merge `swift` into `main` with a merge commit, and in the same change point `nightly.yml` at `main` (its trigger and its gate) and this file at `main` as the integration branch. Give **Protect main** the same required checks, and retire `swift`. From then on the branches are Rat's: `main` integrates, `release` is stable.

## Phase-by-Phase Autonomous Execution Policy (`swift` Rewrite)

Set by the user on 1 January 2027. "Working on this machine" still applies in full, and so does asking the user before each local run of `scripts/test-ui.sh`, which takes over the keyboard and mouse.

Work autonomously across all sub-steps within the active phase on `swift`, stopping only at the five human checkpoints below or when a Hard Stop condition is triggered.

### 1. Autonomous Scope (Execute Without Asking)

Within the currently approved phase, proceed end-to-end without waiting for intermediate confirmation:

- Create short-lived feature branches (`feat/...`, `fix/...`, `ci/...`, `test/...`) off `swift`.
- Implement all sub-steps of the phase in sequence, run builds, unit tests (`Swift Testing`), and `check_glass.py --target 27.0` (here: `scripts/check-glass.py`).
- Open PRs into `swift`, wait for all CI checks to pass, and merge them into `swift` once green (never merge a red check).
- After **Phase 1.1** passes real Swift CI and merges into `swift`, immediately enable required status checks (`Build and test`, `Release build and DMG`, `Changelog and version`) on `Protect swift` and `Protect release` before starting Phase 1.2.
- Measure and record idle/playback CPU and RSS memory before and after each phase.
- Keep `nightly.yml` gated (no automatic public pre-releases) until **Checkpoint 1** is approved.

### 2. Hard Stop Conditions (Pause Immediately and Ask)

Stop and report to the user immediately if ANY of the following occurs:

- **Protected branches or public releases:** Never merge into `main` or `release`, create a version tag, or publish a public GitHub Release without explicit sign-off.
- **macOS / System prompts:** Any Keychain dialog, Accessibility/TCC permission prompt, or local UI test requiring human keyboard-layout verification (never alter system settings or keyboard layouts).
- **CI or environment outage:** GitHub `xcode-27` runner outage, unresolvable SDK mismatch, or a test failure that persists after 2 disciplined fix attempts (never weaken assertions or skip failing tests to force green).
- **External account / secret dependency:** Missing GitHub secrets (e.g., Telegram API ID/hash) or any action requiring user login/2FA.
- **Architecture deviation:** Any discovery that requires dropping an approved feature, changing the `0600` secret model, or modifying the user's live `0.19.x` library directory (must remain read-only during import).

### 3. Network, IP & Machine Safety Guardrails

- **No high-volume live YouTube loops:** Never run repeated live YouTube download loops or stress tests against the user's IP (risk of bot-check blocks). Use local fixtures/mocks for retry, 403-handling, and stress tests; limit live YouTube verification to at most 3–5 real requests per checkpoint gate.
- **Isolated test data:** Always run tests against scratch profiles and copies of the library; never write to the user's production `0.19.x` data directory.
- **Stay with long-running tasks:** Never end a turn while a build, gate, or monitor is still running unless explicitly handing off to the user.

### 4. The 5 Human Checkpoints

Complete all automated checks for the phase, build a runnable `.app`/`.dmg` from the tip of `swift`, and stop with a concise Checkpoint Report for hands-on review:

1. **Checkpoint 1 — End of Phase 1 (1.1–1.5): Foundation & Core Playback**
   - Verify: Real macOS 27 Liquid Glass appearance (light/dark, glass intensity slider, Reduce Transparency), read-only import of `0.19.x` library, `AVAudioEngine` playback of local files and a full YouTube track from the Finder-style DMG, media keys, and headphone disconnect handling.
   - Unlock upon approval: Re-enable automated `nightly.yml` builds and start Phase 2.
2. **Checkpoint 2 — End of Phase 2: Online Sources**
   - Verify: Live Telegram sign-in, source selection, incremental refresh/full resync, lazy covers, progressive streaming, Keep Offline, plus Subsonic and Jellyfin playback.
3. **Checkpoint 3 — End of Phase 3: Full `0.19.1` Parity**
   - Verify: Mini Player, Pin on top (`⌘⇧T`) across Spaces and fullscreen apps, Control Center, ListenBrainz retry queue, gapless/crossfade, lyrics, playlists, undo, and type-to-jump.
4. **Checkpoint 4 — End of Phase 4: Selected Sung Features**
   - Verify: Real-ear listening of 10-band per-output EQ, Rooms, Crossfeed, speed/pitch presets, and LUFS loudness/limiter; visual feel of Flow backdrop, 4 Mini Player shapes, word-level lyrics, Menu Bar controller, proxy forwarding to Python helpers, smart playlists/stars, Discover, and App Intents.
5. **Checkpoint 5 — End of Phase 5: `v1.0.0` Release Gate**
   - Verify: Final performance/CPU/RSS delta, accessibility audit, warm/cold DMG match, and release notes before merging into `release`, retiring `swift` into `main`, and publishing `v1.0.0`.

### 5. Mandatory Checkpoint Report Format

Every checkpoint handoff must contain:

1. **Completed scope & merged PRs** (commit SHAs on `swift`).
2. **Automated verification summary** (unit tests, `check_glass.py`, CI status, CPU/RSS delta).
3. **Exact launch command** to test the built app in an isolated profile without touching `0.19.x`.
4. **Short hands-on checklist** (3–6 specific things to see/hear on real hardware).
5. **Known gaps or unverified hardware paths** (explicitly stated—never implied as tested).

## Swift conventions the pipeline relies on

- `project.yml` (XcodeGen) generates `Musix.xcodeproj`, which is never committed. Adding `project.yml` is what switches CI, nightlies and releases on.
- Sources: `App/`, `AppTests/`, `UITests/` and the Swift package `MusixKit/`. Any other top-level path needs a line in `.gitignore`, which lists what may be committed.
- Scheme `Musix` builds the app and runs `MusixTests`. Scheme `MusixUITests` runs the UI tests in configuration `UITest`, a debug build with bundle id `com.imanmontajabi.MusixPlayer.uitest`, so the user's Musix is never quit and its settings are separate.
- The app's bundle id is `com.imanmontajabi.MusixPlayer` and its folders are `Musix` in Application Support and Caches. `com.imanmontajabi.Musix` belongs to 0.19.x (and to the sandbox container of an older prototype): never use it here, and never run `defaults` on it.
- `Musix --smoke-test` goes through the running app and exits 0 only if everything worked; it refuses to run without `MUSIX_PROFILE`. Run it with `scripts/smoke-test.sh <Musix.app>`, which CI does on the packaged app: it starts the app through LaunchServices, as Finder does. Started straight from a shell while another app is active, SwiftUI opens no window. Extend it with every feature that can be exercised without input.
- `--smoke-search=<words>` adds one real YouTube Music search to it; CI never passes it. `--smoke-play` then plays the first song found, muted, to its end and into the next: two downloads, and as long as the song. One over 20 minutes is played from its middle instead. It reports how much had arrived when the song started. Write options as one argument: AppKit takes a loose word for a file to open and then opens no window.
- `--page=<home|search|songs|albums|artists|playlists|servers|album|playlist|server-playlist|servers-<section>|settings-<tab>>`, `--queue`, `--appearance=<light|dark>`, `--window=<width>x<height>` and `--play` start the app in a given state, to capture its window or measure it (`scripts/measure-resources.sh`) without a click and without touching a system setting.
- **Helpers:** `HelperBridge` is the only way to `helper/*.py`, and `HelperEnvironment` the only place that builds their environment: it inherits nothing, and carries `NetworkSettings` (the proxy hook). `ChildProcess` runs each in a session of its own and kills the whole group on cancel or timeout. `PythonRuntime` copies the bundled runtime to `<data>/runtime`, and builds every update beside it, swapping it in only once it works and no helper is running.
- **Payload:** `scripts/fetch-payload.sh` makes the Python runtime and ffmpeg in `.build/payload` (about a minute from nothing; only that script writes there) and `scripts/bundle-payload.sh` puts them, the helpers and the license texts into the app. An app built by Xcode alone has none of it, and search says so.
- **Library:** `Library` is the whole of it, kept by `LibraryFile` in `<data>/library.json` (0600, replaced whole). A file that cannot be read, or that a newer version wrote, is an error and is never written over. Raise `Library.currentVersion` only when an older Musix could no longer read the file; a new field must decode when it is missing.
- **Playback:** `Player` (App) owns the queue and decides what plays; `AudioEngine` (an actor) makes the sound and knows only the current song and the next. Files go in through `SongFiles`, the one place that turns a `Track` into a file or a stream, so a new source is a new case there. `SignalChain` has every effect's slot, bypassed. Speed, pitch and gain are applied while decoding, never by a node in the graph (`Tempo.swift` says why). The engine's tests render into memory and compare samples. A test that renders right after scheduling can overtake the player's buffers on a busy machine, so a failure only CI shows is tried here with every core busy.
- **Streaming** (`MusixKit/Streaming`) is one pipeline for every source. A source gives `SongStream.open` an address that answers to `Range`, a way to get a fresh one, and the length if the format cannot tell it. `SongDownload` fetches into a `PartialFile`, first where the reader is and then the rest. `SongDecoder` decodes on a thread of its own, which may wait for the network; the engine never does: it reports `.waiting`, and time stands still. A stream lives as long as somebody holds it, and takes its download with it. Tests use `SongServer` on this Mac, which can be slow, refuse, hang up or hold back; never the network. Reading a stream blocks its thread, so never do it in async code or a test directly (`Listener` in the tests): on CI's few threads that hangs for good. `LIBDISPATCH_COOPERATIVE_POOL_STRICT=1 swift test --package-path MusixKit` shows it here.
- **YouTube songs** come through `SongStore`: from `<cache>/youtube` if they are there (the last 40 within 1 GiB), otherwise as a stream that moves there once it is whole, and as a whole download only if nothing streamable is offered. They are m4a with an index at the front, so the length is exact at once and a seek fetches only its own part; `FragmentedMP4` reads them, because Apple's readers want the whole file. A refused address (403) is asked for again as another client, in the order of `CLIENTS` in `helper/catalog.py`.
- **Telegram:** `Telegram` (MusixKit, what the screens see) drives `TelegramLink`, which keeps one `helper/telegram.py` running (`LineChild`, one JSON object per line) while a dialog is open, work is under way or a song plays from it. `TelegramSongs` streams from the helper's loopback server into the pipeline above and owns Keep Offline; `TelegramArt` fetches covers as rows scroll into view. Its files in `<data>/telegram` are read in `start()`, after the import, which may just have brought them. The tests drive the real protocol with a scripted helper, never Telegram.
- **Music servers** (`MusixKit/Servers`): `MusicServer` is the one protocol, `Subsonic` and `Jellyfin` speak it, `Servers` is what the screens see. What lets this Mac in is in `<data>/servers/accounts.json` (0600), never the password; it is a `Secret`, which prints as dots. `ServerConnection` follows no redirect and has no cache, because either would hand the secret on or write it down; so covers are `sungcover:` references that only `Servers.cover` resolves, never `AsyncImage` directly. Ids are those of 0.19.x, so an imported library finds its server again. A song without a known size (converted by the server) or that macOS cannot decode (Ogg Vorbis, WMA) comes down whole. `ListeningTracker` (App) turns the player's state into reports; ListenBrainz is to use it too.
- `tests/servers_fixture.py --navidrome <binary> --jellyfin <binary> --output <new folder> -- swift test --package-path MusixKit --filter ServerLiveTests` runs every server operation against the real ones, on 127.0.0.1 with generated music. Run it after any change in `Servers/`; CI has only the mock servers.
- **Window:** the player bar is attached to each page (`WithPlayerBar`), because a page opened from another covers what is around the stack. A list takes the space bar for itself: give every new one `.spacePlays()`. The view that shows the position changes every second, so nothing around it may measure itself again each time (`ViewThatFits` did, and was most of the CPU while playing). What a view leaves out when it is narrow must not change the width it asks for: the split view then never settles, and AppKit ends the app. CI's screen of 1024 points showed that, and this Mac never did.
- **Import:** `LegacyImport` runs once, when a profile has no `library.json`, and only reads 0.19.x's folders. It names what it copies, because they also hold secrets (the Telegram session, the ListenBrainz token), which are asked for again instead. The old `library.json` and settings are kept as they were in `<data>/imported/`: a later phase takes from there what has no place yet (sessions, pins, playlist versions, found releases, most settings). An isolated run imports only with `MUSIX_IMPORT_FROM`: a folder with `data`, `cache` and `settings.plist`, or `0.19` for the real library, read-only.
- `scripts/test-helpers.sh` runs the helpers' Python tests on the Python and ffmpeg that ship. `scripts/test.sh` uses whatever the Mac has, which hid that 0.19.x's ffmpeg cannot read PNG covers.
- An isolated run still keeps window and sidebar sizes in the bundle id's own preferences, which AppKit writes; everything else goes under `MUSIX_PROFILE`.
- The Swift app honours `MUSIX_PROFILE` as the C++/Qt app does, and a test build without it refuses to start. UI tests get it in their environment from `scripts/test-ui.sh` and pass it to the app they launch, with `-ApplePersistenceIgnoreState YES`.
- Snapshot goldens (`AppTests/SnapshotTests.swift`) depend on the display and Xcode: they are skipped when `MUSIX_SKIP_GOLDENS=1`, which CI sets, and compared locally by `scripts/test-ui.sh`.
- `scripts/test-ui.sh` never changes the keyboard layout. With a non-Latin one it stops, and the user switches.

**CI (`.github/workflows/`):** `ci.yml` runs on every PR (unit tests; a Release build packed into a DMG attached to the run). `changelog.yml` checks the fragment and `Version`; it is separate because a run whose jobs are skipped counts as passed for a required check, so nothing that a label or title edit triggers may contain the build jobs. `ui-tests.yml` is informational. `nightly.yml`, `release.yml` and `security-audit.yml` (Mondays, and PRs that change dependencies or workflows; a PR fails only for what it brings in) do what their headers say. Mac jobs run on GitHub's `xcode-27` image, the only one with the macOS 27 SDK, and use the Xcode pinned in `.github/actions/setup-macos` (27.3, the local one; raise both together). No other hosted image can build a macOS 27 app, so while that image is down its jobs wait: `MACOS_RUNNER` is for a later image that has the SDK, not a way around an outage. Nightlies publish only when the repository variable `PUBLISH_NIGHTLIES` is `true` (set since Checkpoint 1). Nightly and release builds get Telegram's app id and hash from the secrets `MUSIX_TELEGRAM_API_ID` and `MUSIX_TELEGRAM_API_HASH`; a pull request's build does not, and says it has no Telegram. Release notes keep "Requires macOS X or later." on a line of its own, because 0.19.1 and later read it to decide whether to offer the release. CI also runs `scripts/check-glass.py --target 27.0 --strict`; it does not see `.glass` buttons on a glass bar or `.secondary` text on glass, so review looks for those. Actions are pinned to commit SHAs with a `# vX.Y.Z` comment. Run `actionlint` and `shellcheck` before pushing a change to workflows or scripts.

## Build, run, test (the C++/Qt app)

```bash
./scripts/setup.sh   # creates ./runtime venv, installs helper/requirements.txt (yt-dlp, ytmusicapi)
./scripts/build.sh   # configures ./build (Release, Ninja, BUILD_TESTING=OFF) and builds
./scripts/run.sh     # runs ./build/sung with SUNG_HELPER/SUNG_PYTHON pointed at the checkout
```

On macOS, `./scripts/package-dmg.sh` builds the distributable `Musix-<version>-arm64.dmg`: a Release build against The Qt Company's official Qt binaries (fetched by `scripts/fetch-qt.sh`, not Homebrew's), `macdeployqt`, then a relocatable Python carrying the resolver and an LGPL ffmpeg from `./scripts/build-ffmpeg.sh`, ad-hoc signed. The payloads are downloaded and built once into the ignored `build-packaging/` and reused after that. Dev builds (`build.sh`, `test.sh`) still use Homebrew's Qt.

The bundle's minimum macOS is `CMAKE_OSX_DEPLOYMENT_TARGET` in `CMakeLists.txt` (14.0), and it is a promise only because every binary keeps it: Homebrew bottles carry the macOS they were built on as their minimum, which is why the DMG does not use them, and `package-dmg.sh` fails if any Mach-O in the bundle needs more. Third-party notices for the code compiled into Qt come from `scripts/qt-licenses.py`, which reads Qt's own `qt_attribution.json` files and names a reason for everything it leaves out; the build checks each of those premises.

Pass extra CMake args through `build.sh`, e.g. `./scripts/build.sh -DSUNG_DIAGNOSTICS=ON`. `SUNG_BUILD_JOBS` controls parallelism (default 4).

```bash
./scripts/test.sh          # configures ./build-tests (BUILD_TESTING=ON), builds, runs ctest + Python unittest
./scripts/verify.sh --offline   # full verification suite (tests/verify.py); omit --offline for live network/audio checks
```

`verify.py` gives every stage its own `MUSIX_PROFILE` and exits before running
a stage whose profile is, lies inside or holds the real library, cache or
Preferences folder. On macOS it reports MPRIS and the `/proc`-based performance
stages as skipped, and runs the fixture catalogue on the project's runtime
Python, since the system one is too old for the helper.

- `test.sh` runs both C++ (ctest, Qt Test based) and Python (`unittest discover -s tests -p 'test_*.py'`) suites. To run a single ctest target: `ctest --test-dir build-tests -R <name> --output-on-failure` (targets: `crossfade`, `m3color`, `subsonic-protocol`, `backend`, `notifications`; some, e.g. `sung-jellyfin-tests`, `sung-artwork-tests`, are built but not registered as ctest targets — run the binary in `build-tests/` directly).
- Single Python test: `python3 -m unittest tests.test_catalog -v` (run from repo root) or `python3 tests/test_online_artwork.py`.
- `tests/immersive_regression.py --binary /path/to/diagnostics/sung --output verification/<name>` runs the offscreen immersive/high-DPI/layout-persistence checks against a `-DSUNG_DIAGNOSTICS=ON` build; use a fresh output dir each run.
- Server integration tests spin up a disposable Navidrome/Jellyfin instance and generated audio fixtures — see `tests/navidrome_integration.py` and `tests/jellyfin_integration.py` (`--test-binary build-tests/sung-subsonic-tests`, optional `--ui-binary`/`--native-ui` for rendered checks). Skip unless you have those server binaries available.
- Reports/screenshots land in the git-ignored `verification/` directory.
- A `-DSUNG_DIAGNOSTICS=ON` build also compiles the interactive UI harness in `tests/uitest.cpp` and friends into the `sung` binary itself; each `--foo-test` CLI flag in `src/main.cpp` runs one of these Qt-Test-based UI suites headlessly (offscreen QPA) instead of the normal app. On macOS, give them `MUSIX_PROFILE` (see below) and a `SUNG_TEST_OUTPUT` directory for fixtures and captures. AVFoundation reports back on the main dispatch queue, which the offscreen platform's event loop never drains; a diagnostics build running offscreen on macOS therefore turns the main Core Foundation run loop from a timer (`main.cpp`), which is what lets these suites play audio headlessly. The ctest media targets, which are not diagnostics builds, still run on cocoa.
- **Launching the app without touching the real profile:** set `MUSIX_PROFILE=<dir>` and pass `--isolated`. The library, caches, runtime copy, settings (an INI file instead of the plist) and QML cache all go under that directory, and the run neither hands off to nor takes the single-instance socket of a Musix that is already running. This is the way to launch the GUI for testing; a second macOS user account does not work, because its processes cannot put windows on this session's screen.
- `--smoke-test` (in every build, not only diagnostics ones) exercises the running app and exits 0 only if everything worked: the window, a local import through the helper, playback and a seek, the mini player opened three times while playing, the themes and Settings; any QML error from the app's own files fails it. It refuses to run without `MUSIX_PROFILE`. `package-dmg.sh` runs it on the signed bundle and makes no DMG if it fails, so it puts a window on screen for a few seconds during every packaging build.

## Architecture (the C++/Qt app)

**Two-language split:** the C++/QML app never talks to YouTube directly. `Backend::request()` (src/backend.cpp) spawns `helper/catalog.py` as a one-shot subprocess per call (`python3 helper/catalog.py`, JSON args on stdin, JSON result on stdout, own process group so it can be killed cleanly), using `yt-dlp`/`ytmusicapi` under the hood. `helper/online_artwork.py` similarly resolves Apple Music/MusicBrainz cover art. There is no long-lived server or daemon — one process per request, killed on cancel/timeout (45s normal, 75s for `play`/`prepare`).

**`Backend` (src/backend.h/.cpp, ~3500 lines across backend.cpp/backendserver.cpp/productfeatures.cpp/presentationfeatures.cpp) is the app's single QML-facing god object**, exposed to QML as the `app` context property in `main.cpp`. It owns: the current catalog view/navigation stack (`page`/`viewKey`/`sections`/`results`), the playback queue and `QMediaPlayer`, library/local-file import, settings (`QSettings`), server plumbing, and drives most `Q_PROPERTY`/`NOTIFY` signals QML binds to. Its implementation is split across files by concern but it's one class:
  - `backend.cpp` — core state, navigation, catalog/queue mutation
  - `backendserver.cpp` — wiring to `MusicServer` (playback reporting, cover fetch on track change)
  - `productfeatures.cpp` — library-facing features (albums, smart playlists, folders, listening sessions, etc.)
  - `presentationfeatures.cpp` — home layout / density / start-page presentation settings

**`MusicServer` (src/musicserver.h) is a compile-time facade over `Subsonic` and `Jellyfin`**, dispatching every call (`browse`, `cover`, `lyrics`, `star`, `rate`, `scrobble`, `editPlaylist`, ...) to whichever backend is the active `m_provider`. `Subsonic`/`Jellyfin` (src/subsonic.*, src/jellyfin.*) each own their own HTTP/auth/protocol details independently; `MusicServer` is the only place `Backend` needs to know about.

**QML is the entire UI layer** (`qml/`, ~80 files, registered as the `SungUi` QML module in CMakeLists.txt). `Main.qml` (~2200 lines) is the application shell: window chrome, navigation state (`destination`, `libraryTab`, immersive mode, mini player), and wires most top-level behavior. Reusable Material 3 components are the `M*.qml` files (MButton, MCard, MDialog, MNavigationBar, MFabMenu, etc.) — check there before adding a new UI primitive. `Theme.qml` is a QML singleton (colors, type scale, motion tokens) computed from Material 3 dynamic color; `m3color.cpp`/`m3shape.cpp` implement the actual HCT/tonal-palette math and Material shape library in C++, exposed for QML to consume.

**Native QML types registered under `Sung.Native`** (see `main.cpp`): `RowSelection` (multi-select state for a model, tied to the displayed model rather than recycled delegates), `RoundedArt` (a `QQuickPaintedItem` that paints artwork — local, server, or YouTube video-frame — with rounding/shape masking and animated-cover support via `MotionArtwork`), and `MotionArtwork` itself (the single shared GIF/video decoder for whichever cover is currently playing, exposed as an uncreatable singleton-like instance so all now-playing surfaces share one decoder).

**Other native singletons wired into the QML context in `main.cpp`**: `windowResources` (releases GPU/scene resources after a window is hidden 30s, keeps app state alive), `motionArtwork`, `desktopTheme` (reads the desktop's color scheme / Noctalia palette via a `QFileSystemWatcher`), plus a custom `symbols` `QQuickImageProvider` that tints/caches Material Symbol SVGs at the requested optical size.

**Single-instance behavior**: `main.cpp` uses a `QLocalServer`/`QLocalSocket` pair keyed on uid so a second launch (unless `--isolated`) hands its argv (a YouTube link, or a raise/`--mini` request) to the already-running instance and exits.

**Telegram is a source of its own, not a `MusicServer` provider** (approved as an exception to the rule below, because it has no Subsonic-shaped features and can be signed in alongside a music server). `Telegram` (`src/telegram.cpp`) supervises `helper/telegram.py`, the one helper that is long-lived: it holds a Telethon session and speaks one JSON object per line on stdin/stdout, because the login code belongs to the connection that asked for it. The dialog is `qml/TelegramConnection.qml`, opened from Settings → Connections; the helper runs while it is open, while work is running, and briefly after a song was downloaded. The session is a 0600 file in `<data>/telegram/`. The app's API id and hash are not in the repository: put them in an untracked `telegram-api.local.cmake` (`set(MUSIX_TELEGRAM_API_ID …)` and `set(MUSIX_TELEGRAM_API_HASH "…")`), pass `-DMUSIX_TELEGRAM_API_ID/HASH`, or export them when configuring; a build without them shows a dialog saying so. A checkout can override them at run time with the same environment variables. Sources (Saved Messages, joined chats, forum topics, public channels by @name or link) are chosen in `qml/TelegramSources.qml`; `Telegram` keeps the choice in `<data>/telegram/sources.json`, the helper pages each source's audio messages (`sync`, with FLOOD_WAIT waited out up to 3 minutes and reported), and `Backend::telegramSongs` keeps each source's songs as a playlist with the fixed id `telegram:<key>` (rows have `source: "telegram"`, `remoteId: "chatId:messageId"`; a full sync replaces them). A Telegram song is played while it is downloaded: `Backend::resolveCurrent` asks `Telegram::fetch` with a stream callback, the helper re-finds the message from `remoteId` (refusing files over 200 MB) and brings the file down in 512 KB blocks (`Transfer`: wherever the player reads, and front to back from there, into `<cache>/telegram-audio/<id>.part`, which becomes the song only when whole), and a `stream` request for that job answers with a URL on the helper's own loopback HTTP server (`StreamServer`: 127.0.0.1, a random port, a random token in the path, Range supported) that the player opens at once; the helper is kept up (`Telegram::releaseStream`) for as long as the player may be reading from it. When the file is whole the fetch finishes as any other (tags via mutagen, `done` with the file) and later plays use the file like a local one (so gapless and crossfade work; `readySource` hands the spare deck a cached Telegram song; the next song is prefetched whole and never streamed). A song the helper cannot stream (no known size) is downloaded whole before it plays. Lyrics, radio and autoplay never see a Telegram id: they go by title and artist or are skipped. The cache keeps the 12 most recently used songs within 1 GiB, never evicting the song playing or the one next; skipping away cancels a download in progress, and the next song is fetched a minute before it is needed. A refresh is incremental: after a sync that ran to its end the source keeps `lastMessageId` (the newest message seen) and `syncVersion` in `sources.json`, the next refresh sends `minId` and the helper's search returns only newer messages, which `Backend::telegramSongs` merges in (the signal says `incremental`; a deleted playlist asks for a full sync instead). A cancelled or capped run stores nothing, a source from an older `Telegram::syncVersion` is synced in full once, and "Full resync" (`refresh(key, true)`) is the only way to notice messages deleted in Telegram. It is in Settings → Connections → Telegram and, with Refresh, in the header of a Telegram playlist (`Main.qml` finds the source from the `telegram:<key>` playlist id and shows its sync status under the title). What a file's tags taught (length, artist, a title that was a file name) is kept in `<data>/telegram/tags.json` and survives a refresh. Titles and artists are cleaned of channel marketing in `src/telegramtext.h` (`@handles`, `t.me/…` and other links with the brackets and pipes that wrapped them, "Join @…", an audio file extension; brackets that belong to the music, like `(feat. …)` or `(TMC & BLH Remix)`, stay), and with no performer (or "Telegram Audio") an `Artist - Title` title is split in two: `Telegram::songRow` applies it to everything a row learned, and `learn()` to the file's tags, so the library, lyrics lookups and scrobbles all see the clean values; a Telegram song scrobbles under that artist and title and never with its chat as the release, and one with no artist is not scrobbled at all (`Scrobbler::listenFor`); a row whose title was the file's name carries `titleFromName`. The helper stays up 90 s after a download so the next song does not wait for a cold start. **Keep offline** (the song menu, and `Keep offline` in a Telegram playlist's header) pins songs: `Telegram::keepOffline` stores them in `<data>/telegram/offline.json` and brings them down one at a time through the same fetch as playing (a `Fetch` with `offline` set, so the player can start one that is still coming down, and skipping away does not stop it) into `<data>/telegram-offline/`, which the cache's 12-song / 1 GiB trimming and Settings' Clear cache never touch; `cached()` finds them there, so a kept song plays with no help from Telegram, even once its message is deleted (a full refresh keeps a kept song that vanished from the chat, `Backend::telegramSongs`). A song the player already has in the cache is copied rather than fetched again. A new download is refused, with a message, when less than 500 MB of disk would be left (`MinFreeBytes`); one whose message is gone (`gone` in the helper's reply) is reported and unpinned; any other failure leaves it pinned as `failed` until `retryOffline()` (called after a sync, and by asking again). Removing a chat's last source and signing out delete what was kept. Cover art: the helper's `art` command fetches a song's picture as its row scrolls into view (`TrackList.qml` → `Telegram::wantArt`, one at a time, rows that scrolled away are dropped): the message thumbnail, else the cover in the first 512 KB of the file (as much of it as the tag's own length asks for), and a song with neither is remembered in `<data>/telegram/noart.json`; a sync asks only for a chat's profile photo (Saved Messages gets a drawn bookmark); `fetch` also extracts the picture inside a downloaded file with mutagen. Pictures live in `<cache>/telegram-art/c<chatId>/` (one folder per chat, 0700, files 0600, at most 2000 files / 64 MB, a chat's `cover.*` exempt), the song's `art` is the file URL, and the chat photo becomes the playlist's `customCover` (flagged `telegramCover` so a cover the person chose is never replaced). Removing a chat's last source, signing out and Clear cache delete the pictures, and `Backend::telegramArtCleared` makes rows forget them.

**Desktop integration** lives in dedicated small classes: `mpris.cpp/h` (MPRIS2 D-Bus media-key/metadata interface), `playbacknotifier.cpp/h` (desktop notifications), `scrobbler.cpp/h` (ListenBrainz-compatible scrobbling, independent of any music server); on macOS, which has no Secret Service, its token is a 0600 file in `<data>/scrobbler/` (`Scrobbler::fileSecret`, the same lookup/store/clear the `secret-tool` path answers), and Settings → Connections → Listening history (`qml/ListeningHistory.qml`) signs in. The D-Bus pieces are gated on `SUNG_DBUS`, which is off on macOS. `windowchrome.h` follows the same split: CMake compiles `windowchrome.mm` on macOS and `windowchrome.cpp` elsewhere, never both. On macOS the counterpart of MPRIS is `macmedia.mm` (`MacMedia`): it fills `MPNowPlayingInfoCenter` (title, artist, album, duration, elapsed time and rate, cover) and answers `MPRemoteCommandCenter`'s commands (play, pause, toggle, next, previous, scrubbing), whose handlers only call `MacMedia::perform()` (they are blocks that outlive the constructor, so what they capture is by value: a reference to the `QPointer` once crashed the app on the first key press; `MacMedia::deliver()` runs the registered handler in-process for the test, and `QT_LOGGING_RULES="musix.media.info=true"` logs each command that arrives); `macmedia_test.cpp` reads the system's state back in-process and never sends a key event. `scripts/nowplaying-probe.sh` asks macOS itself who the Now Playing client is and what it was told (MediaRemote through `/usr/bin/perl`, read-only): a bare binary, a bundle and the dev build all register, so a missing `CFBundleIdentifier` is not a cause; the test's `MACMEDIA_HOLD_MS` keeps a song playing for it. A run with `--isolated` does not register it, so tests never take Control Center. "Pause when audio output disconnects" is `QMediaDevices::audioOutputsChanged` everywhere, plus `pactl subscribe` on Linux and `OutputPortWatcher` (`outputlatency.cpp`, Core Audio default-output, device-list and data-source listeners) on macOS: the built-in jack stays one device and ends in `Backend::noteOutputPort`, while a followed default (or chosen) device that stops existing (AirPods, USB, a display) ends in `Backend::noteWatchedOutput`, which is keyed on the "System default" setting rather than on `m_outputId`, the default as of the last device change. The setting is off by default (Settings → Playback). When the output goes away the player can fault too (AVFoundation names a device, not "the default"): a player error during a route change, or with the active `QAudioOutput`'s device gone from Core Audio, is not reported as a song failure; `Backend::recoverFromOutputFault` points both outputs at the new default, drops the source and keeps the place, so Play (or, if it was playing, an immediate reload) continues from there; a "System default" follow also rebinds when the followed device changes. `QT_LOGGING_RULES="musix.output.info=true"` logs what the output was, became, and why a pause did or did not follow. The interface font is chosen once in `uifont.h` (Google Sans Flex if installed, else the system font on macOS, else Noto Sans) and reaches QML as `uiFontFamily`, which `Theme.fontFamily` uses.

**The macOS title bar is the window's own surface.** `Main.qml` sets `Qt::ExpandedClientAreaHint | Qt::NoTitleBarBackgroundHint` on macOS only, so the app's background runs the full height and the traffic lights sit on it. Qt Quick Controls already insets `contentItem` by the safe area, so nothing needs its own top padding — but the ambient wash is the window's `background` item rather than a child of the content, because a child would stop at that inset and put the seam back. `windowchrome.mm` hides the title text without clearing the title, and keeps the chrome's appearance matched to `window.color`. **Always on top** is one preference (`Backend::alwaysOnTop`) that the full player's top-bar pin button, the mini player's, ⌘⇧T (`Keymap.alwaysOnTop`; ⌘⇧P is the command palette) and the palette all flip, and each window applies it when it is shown and when it changes through `WindowChrome::setAlwaysOnTop`: on macOS that sets the live `NSWindow`'s level (floating or normal), never `Qt::WindowStaysOnTopHint`, which would recreate the native window and drop the chrome above; the frameless mini player also gets CanJoinAllSpaces and FullScreenAuxiliary (a fullscreen-capable main window must not), and where there is no native window (Linux, the offscreen platform) the flag is used. `windowchrome_test.mm` reads the level back from AppKit on a window that is created but never shown. Linux is untouched: none of those flags exist there and `SafeArea` stays zero.

**Data locations at runtime**: on Linux, library data in `~/.local/share/Sung/sung/`, settings in `~/.config/Sung/`, cache in `~/.cache/Sung/sung/` (XDG overrides respected); on macOS, `~/Library/Application Support/Sung/sung/` and a `com.sung.sung` plist.

**Where the helper, Python and ffmpeg come from** is answered in one place, `src/runtimeenv.cpp`: a checkout uses what `run.sh` exports, a bundle uses its own `Contents/Resources`. Because the bundle is signed and must not be written to, the packaged runtime is copied once into the writable data directory and the app updates `yt-dlp`/`ytmusicapi` inside that copy — at most daily, immediately after a playback failure, and immediately after a re-seed. A resolver that will not import is rolled back, and failing that re-seeded from the bundle.

## Conventions to notice before editing

- Comments in this codebase explain *why*, not *what* — they're notably terse and only appear where a design decision is non-obvious (see `src/scrobbler.h`, `src/artworkurl.h`, `src/windowresources.h` for the house style). Match that style rather than adding narrative comments.
- Many files pack multiple statements per line intentionally (dense style throughout `backend.h`/`backend.cpp`); don't reflow files wholesale as a side effect of a small change.
- `Backend`, `Subsonic`, and `Jellyfin` are each single large classes by design (facade + one god object), not an oversight — new server providers should follow the `Subsonic`/`Jellyfin` shape and be added to `MusicServer`'s dispatch, not layered on top of `Backend` directly.
- QML files: new reusable widgets go in `qml/M*.qml` following the existing Material naming; new files must also be added to the `QML_FILES` list in `CMakeLists.txt`'s `qt_add_qml_module` call (and to the relevant test executable's source list in CMakeLists.txt if C++ sources are added).

## Working on this machine

These are hard rules, not preferences. Each one is here because breaking it
already cost something.

- **Never change a system-wide setting** — appearance, sound, displays, input,
  anything in System Settings — without asking first. Testing that the app
  follows the desktop's light/dark setting is not a reason to flip it; ask.
- **Screenshot the target window only**, with `screencapture -l <windowID>`.
  Never `-R` (a region) and never the whole screen: both capture whatever
  happens to be in front, which has already pulled a private messaging window
  into a transcript. Get the id from a helper that reads
  `CGWindowListCopyWindowInfo` and filters by pid.
- **Test and diagnostics runs cannot reach the real profile.** A diagnostics
  build, and any build given a test flag (`--*-test`, the smoke tests,
  `--audit`, `--benchmark`, `--screenshot`, `--tour`), exits with status 2
  unless `MUSIX_PROFILE` points outside the real library, cache and
  Preferences folders (`Profile::unsafeReason()`). Do not work around it. A
  run of the Linux-minded `verify.py` once wrote every suite's fixtures into
  the real library and cost the user their liked songs, queue and settings.
- **Backups are automatic.** `scripts/backup-profile.py <reason>` copies the
  library folder (without the runtime copy) and the settings, as the
  preferences service holds them, into `~/MusixBackups/auto/`, checks the copy
  and keeps the newest five. `test.sh`, `package-dmg.sh`, `verify.py` and
  `run.sh` (when it runs on the real profile) call it first; call it yourself
  before anything else that could touch the profile.
- **Never launch the GUI on the real profile without a backup.** Use
  `MUSIX_PROFILE=<scratch dir> … --isolated` instead, which keeps every write
  under that directory; `--isolated` alone does not isolate data, and `$HOME`
  does not reach `NSHomeDirectory()`. When the real profile genuinely has to
  be used (checking an upgrade over the user's own library), copy
  `~/Library/Application Support/Sung` and
  `~/Library/Preferences/com.sung.sung.plist` first, restore both afterwards
  (settings through the preferences service: `defaults import com.sung.sung
  <file>`, which merges, then `defaults delete` for each key the copy lacks;
  do not restart `cfprefsd`), and confirm with
  `shasum -a 256` that they match the backup. The backup goes in a dated
  folder under `~/MusixBackups/`, never in the session's scratchpad: the
  scratchpad is cleared when a session ends, and a backup lost that way once
  left the user's profile with nothing to fall back on.
- **Never install anything into `build-packaging/` or the bundled runtime** by
  hand; only the build scripts write there (`build-packaging/tools/` holds the
  build's own tools, such as the Qt downloader, and is never bundled). Those
  caches are what ships. A `pip install` into `build-packaging/
  python-runtime` for a one-off analysis put Pillow in the DMG, unlisted in
  `helper/requirements.txt` and unmentioned in `NOTICE`. Make a throwaway venv
  in the scratchpad instead. The build now refuses a runtime whose packages
  have drifted, which is a backstop, not a licence to install.
- **Never run two packaging builds at once.** `package-dmg.sh` takes a lock and
  will refuse, but the lock is the last line of defence, not permission to
  try: two runs sharing `build-packaging/dmg` once produced a bundle with the
  runtime nested inside itself and silently voided a day of results.
- **Verify macOS window behaviour, do not reason about it.** AppKit semantics
  that are true of a plain `NSWindow` are not necessarily true of what Qt
  builds. Window dragging was reported working on exactly that reasoning and
  was in fact broken.

## Releasing

The Swift app is released by `release.yml` (see Workflow). The steps below are the C++/Qt app's; step 3, running the packaged app as Finder does and playing a song to its end, applies to both.

Three releases in a row (V0.12.0, V0.13.0 and the first 0.13.1 build) went out
with a tag that did not match the build. The steps, in order:

1. Bump `project(Musix VERSION …)` in `CMakeLists.txt`, commit, and make sure
   the tree is clean: `package-dmg.sh` prints the commit it built from.
   Then run `./scripts/release-checks.sh` on that commit. It runs ctest, the
   Python tests and every UI and live suite (headless, each on its own
   profile) against the Qt the DMG ships, not Homebrew's, and any failing
   suite stops the release. 0.14.1 and 0.15.0
   shipped with UI suites failing because nothing in the release ran them.
   Do not loosen a check to get it through: a check that fails because the
   app changed on purpose is updated only with the commit that changed it
   named, and anything else is treated as a regression. Check the status of
   every upstream report in `docs/known-issues.md`, and carry each one that is
   still open into the release notes' known issues.
2. Build warm, then cold (delete `build-packaging/{python-runtime,python.tar.gz,
   qt,ffmpeg-out}` and `make distclean` in `build-packaging/ffmpeg-7.1`), and
   compare a manifest of every file's SHA-256 in `build-packaging/dmg/Musix.app`
   between the two. They must be identical. Signature, Gatekeeper, the
   minimum-macOS guard, the licence audit and the smoke test run inside the
   build; a failure in any of them stops it.
3. **Run the DMG the way a user's Mac does, and play a YouTube song.** The
   build's smoke test and a launch from a terminal both inherit Homebrew's
   `PATH`; an app opened from Finder has `/usr/bin:/bin:/usr/sbin:/sbin` only.
   0.14.1 through 0.15.1 shipped every YouTube song at twice its length because
   of that, and nothing in the release looked. So launch the final DMG's app as
   `env -i HOME=$HOME PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR=$TMPDIR
   MUSIX_PROFILE=<scratch> …/Musix.app/Contents/MacOS/musix --isolated`, search
   a song, play it, and compare the length it shows with the real one; then let
   it play to its end and see the next song start. The gate runs the same
   check headless (`ui-playback`, which `release-checks.sh` refuses to pass
   without), but a person looks at the packaged app too. Then install it with
   the user, who downloads it with Safari and drags it to Applications; the
   user clicks any Gatekeeper prompt.
   `package-dmg.sh` already refuses to make a DMG whose ffmpeg and ffprobe are
   not byte-identical to the ones the gate's live checks used
   (`scripts/check-dmg-ffmpeg.sh`); `./scripts/release-checks.sh --dmg-only`
   makes the same comparison again later, on the DMG as it now stands.
4. **Tag the exact commit the DMG build printed, never `HEAD`** or the latest
   commit. Tags are lowercase: `v<version>`. Push `main`, then the tag.
5. `gh release create v<version>` with the DMG, the FFmpeg source tarball and
   `SHA256SUMS.txt`, marked as the latest release.
6. **Verify the upload**: download every asset again and check its SHA-256
   against the local file and against `SHA256SUMS.txt`.
7. The user decides when to publish: draft the notes and wait for their OK.

