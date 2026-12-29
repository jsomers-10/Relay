# Relay Android TV

## M1–M3 complete · awaiting M4 approval

Isolated android-tv worktree from GitHub main c0c32c1 (3.1.1). Leave the separate 3.2 beta checkout and its local edits untouched. Recheck desktop changes before signing off parity.

## Approved design

One Kotlin app module, Gradle wrapper, minSdk 24. Compose for TV with lazy lists, explicit focus restoration and remote input. Use native Views if profiling on low-end TVs shows unacceptable focus latency. Media3 ExoPlayer with HLS and a video surface, one active player for ordinary viewing. No backend. WKWebView and Capacitor would still need a replacement Swift bridge, native playback and TV focus handling.

- Follow index.html → main.swift (importSource, refresh) → Catalog.swift / Parser.swift. Stream imports off the UI thread into a replacement SQLite catalog, swap only on success and page results. Preserve MediaItem and Programme semantics. Port ParserTests.swift cases including relative URLs, header handling and single-entry HLS. Check Posters.swift for Xtream URL rules.
- Adapt the SVG mark, #111419 background, #1b2027 panels and #79baff default accent from index.html. Use TV-sized system type. Review Stations.json and Public TV.m3u before bundling.
- Replace Keychain with Keystore-backed secret storage and desktop file pickers with Android document selection. Start with platform HTTP and XML APIs. Restrict credential forwarding and test redirects, TLS and HTTP-only providers. Keep secrets out of backups.
- Playback.swift uses AVPlayer and FFmpeg. Verify codec coverage before promising equivalent playback or MP4 conversion. Assess recording, timeshift, multiview, PiP and offline downloads against device storage, decoder and background limits. Evaluate local export/import for iCloud, system audio and subtitle tracks for Apple spatial audio and transcription, signed APK updates for the Mac updater. Document gaps explicitly.

## Acceptance checkpoints

2. Completed TV foundation. See README.md, app/build.gradle.kts, MainActivity.kt, app/src/main/res and smoke.py.
3. Completed live MVP. Playlist.kt parses network lists, Catalog.kt encrypts SQLite rows, Library.kt handles entry and paging, Playback.kt runs one foreground Media3 player.
4. Check desktop parity against README.md including XMLTV, search, groups, favorites, watchlist, VOD, history, settings, IPTV-org, TMDB, reminders, captions and advanced playback above. Test persistence and document remaining differences.
5. Test API 24 and modern TV, ARMv7 and ARM64 where available. Measure large catalog performance against the desktop 300k case, memory, lifecycle, interruptions and remote use at 720p through 4K.
6. Run Android and desktop regression checks, review changes, document builds and sideloading. Add path-filtered CI and separate TV tags. Verify universal APK and signing when available. Gate publication on explicit approval.

## M3 results and next action

- Debug 0.2.0 (2), local.relay.iptv.tv. Gradle 9.3.1, AGP 9.1.1, JDK 21, SDK 37, Media3 1.9.3, OkHttp 4.12.0. See README.md for build and sideload. Universal app/build/outputs/apk/debug/app-debug.apk verified with apksigner. API 24 minimum, ARMv7 and ARM64 included.
- Build and six JVM tests passed (PlaylistTest.kt). Lint passed with 14 warnings covering versions, TV artwork, screen orientation and backup. No desktop changes. M1 desktop parser tests and M2 launcher checks previously passed.
- API 36 ARM64 Television_1080p emulator, local synthetic sources only. Verified Xtream request, custom cookie and User-Agent, direct rolling HLS, fullscreen, pause/play, channel switching, retry after 404, Back focus, suspend/resume, cold catalog reload, invalid import rollback and 103 channels across three pages including wraparound. Populated smoke.py passed 15 focus checks.
- Ponytail Full review tightened truncated-input rejection and header scope. Unslop visual pass improved form focus and copy. One catalog, 50-row pages, explicit HTTP opt-in, manual refresh by reimport, default Media3 retries. No provider accounts, audible audio, API 24, ARMv7 hardware or physical TVs tested. No release signing or CI.
- Stop for M4 approval. Next map feature parity starting with XMLTV and playlist management. XSPF, local files, non-HTTP protocols, VOD classification, multiple sources and advanced player controls remain outstanding.
