# Security Policy

Musix signs in to music servers, Telegram and ListenBrainz and runs a bundled resolver on data from the Internet, so
security reports are handled privately.

## Supported versions

| Version | Supported |
|---|---|
| The latest stable release | ✅ |
| Nightly pre-releases | ✅ (fixes land here first) |
| Older releases | ❌ (update to the latest release) |

## Reporting a vulnerability

**Please do not open a public issue, pull request or discussion for a vulnerability.**

Report it privately through GitHub: open the repository's **Security** tab and choose
**[Report a vulnerability](https://github.com/ImanMontajabi/Musix/security/advisories/new)**. Only the maintainer can
see the report.

Please include:

- the Musix version (Finder › Get Info on `Musix.app`) and the macOS version;
- the source involved (YouTube Music, local files, Subsonic/Navidrome, Jellyfin, Telegram);
- the steps to reproduce, what you expected and what happened;
- the impact as you understand it. Never include passwords, tokens or a Telegram session.

Once a fixed release is published, the advisory is made public and you are credited, unless you prefer not to be.

## Scope

In scope:

- credentials and sessions Musix stores: server passwords and tokens, the Telegram session, the ListenBrainz token;
- parsing of untrusted input: audio files and their tags, artwork, lyrics, playlists, and replies from servers;
- the helper processes, the local streaming server used for Telegram songs, and the resolver's in-app updates;
- the release pipeline: workflows, pinned Actions and the published DMG.

Out of scope: vulnerabilities in macOS, or in a music server or service itself, unless Musix makes them reachable.

## Supply chain

GitHub Actions are pinned to full commit SHAs. `scripts/security-audit.py` checks them, and the packages in
`helper/requirements.txt` and any lockfile, against the GitHub Advisory Database and OSV every week and on every pull
request that changes dependencies or workflows.
