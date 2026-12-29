# Relay Android TV

## M1–M3 complete · M4 TV parity build ready for review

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
4. Core library, guide and playback flows implemented. Review outstanding desktop differences in README.md before calling parity complete.
5. Test API 24 and modern TV, ARMv7 and ARM64 where available. Measure large catalog performance against the desktop 300k case, memory, lifecycle, interruptions and remote use at 720p through 4K.
6. Run Android and desktop regression checks, review changes, document builds and sideloading. Add path-filtered CI and separate TV tags. Verify universal APK and signing when available. Gate publication on explicit approval.

## M4 results and next action

- Debug 0.3.0 (3), local.relay.iptv.tv. Gradle wrapper 9.3.1, AGP 9.1.1, JDK 21, SDK 37, Media3 1.9.3. Universal app/build/outputs/apk/debug/app-debug.apk verified with apksigner. API 24 minimum, ARMv7 and ARM64 included.
- Catalog.kt migrates 0.2, stores encrypted source and stream details, indexes titles, manages refresh, guide and personal state. Metadata.kt and Xml.kt parse VOD, episodes, XMLTV and XSPF. Browser.kt, Screens.kt and Library.kt handle remote flows. Playback.kt, Downloads.kt, Extras.kt and Multiview.kt handle player options, offline MP4, integrations, reminders and concurrent video.
- Build, 9 JVM tests, desktop parser regression and diff checks passed. Lint 0 errors, 22 warnings, including dependencies, resource densities, TV orientation, PiP and storage guidance. Deprecated notification and external subtitle APIs remain. Desktop files unchanged.
- API 36 ARM64 emulator and synthetic fixtures. Verified 0.2 upgrade, second playlist, XSPF, XMLTV now/upcoming, search, episode ordering, favorites and watchlist retained after refresh, MP4 offline playback and Resume action, failed refresh rollback, two video tiles and 18 remote focus checks during M4. Final build rechecked search, launch and signature.
- No real credentials used. Settings cold-restart retest blocked by automatic approval usage limit. No physical/API 24 test, real TMDB login, reminder delivery, audible audio verification, PiP, four-tile test or external file picker check.
- Ponytail review tightened refresh protection for offline copies and header reuse. Unslop screen review caught misleading programme result labels. No repository-wide audit. Deliberate limits include on-demand metadata, foreground MP4 and provider DVR only. README.md lists remaining gaps including recordings, advanced catalog controls and Apple integrations.
- Stop here. Review M4 differences with the user before M5. No release signing, publication or merge.
