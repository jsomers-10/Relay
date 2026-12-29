# Relay Android TV

## M1 and M2 complete · awaiting M3 approval

Isolated android-tv worktree from GitHub main c0c32c1 (3.1.1). Leave the separate 3.2 beta checkout and its local edits untouched. Recheck desktop changes before signing off parity.

## Approved design

One Kotlin app module, Gradle wrapper, minSdk 24. Compose for TV with lazy lists, explicit focus restoration and remote input. Use native Views if profiling on low-end TVs shows unacceptable focus latency. Media3 ExoPlayer with HLS and a video surface, one active player for ordinary viewing. No backend. WKWebView and Capacitor would still need a replacement Swift bridge, native playback and TV focus handling.

- Follow index.html → main.swift (importSource, refresh) → Catalog.swift / Parser.swift. Stream imports off the UI thread into a replacement SQLite catalog, swap only on success and page results. Preserve MediaItem and Programme semantics. Port ParserTests.swift cases including relative URLs, header handling and single-entry HLS. Check Posters.swift for Xtream URL rules.
- Adapt the SVG mark, #111419 background, #1b2027 panels and #79baff default accent from index.html. Use TV-sized system type. Review Stations.json and Public TV.m3u before bundling.
- Replace Keychain with Keystore-backed secret storage and desktop file pickers with Android document selection. Start with platform HTTP and XML APIs. Restrict credential forwarding and test redirects, TLS and HTTP-only providers. Keep secrets out of backups.
- Playback.swift uses AVPlayer and FFmpeg. Verify codec coverage before promising equivalent playback or MP4 conversion. Assess recording, timeshift, multiview, PiP and offline downloads against device storage, decoder and background limits. Evaluate local export/import for iCloud, system audio and subtitle tracks for Apple spatial audio and transcription, signed APK updates for the Mac updater. Document gaps explicitly.

## Acceptance checkpoints

2. Completed TV foundation. See README.md, app/build.gradle.kts, MainActivity.kt, app/src/main/res and smoke.py.
3. Import M3U/M3U8, Xtream and direct streams. Track gzip and XSPF coverage. Test invalid input, authenticated playback, fullscreen, media keys, channel changes and recovery with authorized sources.
4. Check desktop parity against README.md including XMLTV, search, groups, favorites, watchlist, VOD, history, settings, IPTV-org, TMDB, reminders, captions and advanced playback above. Test persistence and document remaining differences.
5. Test API 24 and modern TV, ARMv7 and ARM64 where available. Measure large catalog performance against the desktop 300k case, memory, lifecycle, interruptions and remote use at 720p through 4K.
6. Run Android and desktop regression checks, review changes, document builds and sideloading. Add path-filtered CI and separate TV tags. Verify universal APK and signing when available. Gate publication on explicit approval.

## M2 results and next action

- Kotlin / Compose for TV single app, local.relay.iptv.tv 0.1.0 (1). JDK 21, Gradle 9.3.1, AGP 9.1.1, platform 37.0, build tools 36.0.0. Set JAVA_HOME and ANDROID_HOME as in README.md. Default Mac Java is 26.
- assembleDebug passed. app/build/outputs/apk/debug/app-debug.apk verified with apksigner (debug v2). aapt confirms API 24–target 37, Leanback, ARMv7, ARM64, x86 and x86_64. Lint passed with 10 warnings about dependency updates, vector size, banner densities, orientation and backups. SDK metadata version warning, no build failure.
- Television_1080p API 36 ARM64 read-only emulator passed installation, launcher tile and remote launch, 12 smoke.py focus checks and Back to launcher. No JVM unit tests yet. API 24 AVD absent, physical devices and other resolutions untested. M1 desktop parser tests passed, desktop unchanged.
- Ponytail Full review found no blocking issues in the four-section shell. Unslop visual check informed copy and illustration spacing. Static empty states only. No playlist import, player, signing for release or CI yet.
- Stop for M3 approval. Next verify Media3 dependencies against minSdk 24 and port parser fixtures before implementing imports and playback.
