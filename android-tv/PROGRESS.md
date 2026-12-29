# Relay Android TV

## M1–M4 complete · waiting for M5 approval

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
4. Completed the TV implementation of library, guide, playback, recording and offline features. README.md documents platform differences.
5. Test API 24 and modern TV, ARMv7 and ARM64 where available. Measure large catalog performance against the desktop 300k case, memory, lifecycle, interruptions and remote use at 720p through 4K.
6. Run Android and desktop regression checks, review changes, document builds and sideloading. Add path-filtered CI and separate TV tags. Verify universal APK and signing when available. Gate publication on explicit approval.

## M4 results and next action

- Debug 0.4.0 (4), local.relay.iptv.tv. Verified the universal APK signature with apksigner for API 24. Manifest minimum 24, target 37. Includes ARMv7 and ARM64. Desktop sources and workflows unchanged.
- Added custom groups, filters, previews, logos, profile transfer, metadata details, guide refresh and playback controls. WorkManager handles background downloads and scheduled recordings. Added local HLS timeshift, instant and series recordings, resumable direct downloads and compatible MP4 remuxing.
- Debug build, 13 JVM tests and desktop parser tests passed. Lint reported 0 errors and 36 warnings. Focused review covered resume validators, stream handling, offline copies during refresh and remote focus.
- API 36 ARM64 emulator with synthetic media. Upgraded 0.3 in place, retained the library, tested group membership, year filter, settings after restart and DVR cache creation. Verified offline recording playback, two series jobs including a future programme, HTTP 206 resume with matching file hash and full decode of converted HLS video and audio. All 18 populated remote checks passed.
- Earlier M4 checks covered 0.2 migration, multiple playlists, XSPF, XMLTV, search, episode order, personal state after refresh, failed refresh rollback, offline MP4 playback and two video tiles.
- TV differences include manual profile transfer, system audio and subtitle tracks, compatible clear HLS capture and external players for some protocols. No iCloud sync, Apple transcription or general transcoder. Android can delay scheduled work. No physical TV or API 24 runtime test yet. Real providers, external handlers, document pickers, long DVR windows, reminder delivery, audible output, PiP and four tiles remain unverified.
- Stop for approval. M5 starts device compatibility and performance testing. No release signing, publication or merge.
