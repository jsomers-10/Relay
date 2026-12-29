# Relay Android TV

## M1 analysis complete · awaiting architecture approval

Isolated android-tv worktree from GitHub main c0c32c1 (3.1.1). Leave the separate 3.2 beta checkout and its local edits untouched. Recheck desktop changes before signing off parity.

## Proposed design

One Kotlin app module, Gradle wrapper, minSdk 24. Compose for TV with lazy lists, explicit focus restoration and remote input. Use native Views if profiling on low-end TVs shows unacceptable focus latency. Media3 ExoPlayer with HLS and a video surface, one active player for ordinary viewing. No backend. WKWebView and Capacitor would still need a replacement Swift bridge, native playback and TV focus handling.

- Follow index.html → main.swift (importSource, refresh) → Catalog.swift / Parser.swift. Stream imports off the UI thread into a replacement SQLite catalog, swap only on success and page results. Preserve MediaItem and Programme semantics. Port ParserTests.swift cases including relative URLs, header handling and single-entry HLS. Check Posters.swift for Xtream URL rules.
- Adapt the SVG mark, #111419 background, #1b2027 panels and #79baff default accent from index.html. Use TV-sized system type. Review Stations.json and Public TV.m3u before bundling.
- Replace Keychain with Keystore-backed secret storage and desktop file pickers with Android document selection. Start with platform HTTP and XML APIs. Restrict credential forwarding and test redirects, TLS and HTTP-only providers. Keep secrets out of backups.
- Playback.swift uses AVPlayer and FFmpeg. Verify codec coverage before promising equivalent playback or MP4 conversion. Assess recording, timeshift, multiview, PiP and offline downloads against device storage, decoder and background limits. Evaluate local export/import for iCloud, system audio and subtitle tracks for Apple spatial audio and transcription, signed APK updates for the Mac updater. Document gaps explicitly.

## Acceptance checkpoints

2. Verify wrapper, SDK and dependency versions. Build and lint a universal debug APK. Install on TV, verify launcher, branding, D-pad, focus return and Back.
3. Import M3U/M3U8, Xtream and direct streams. Track gzip and XSPF coverage. Test invalid input, authenticated playback, fullscreen, media keys, channel changes and recovery with authorized sources.
4. Check desktop parity against README.md including XMLTV, search, groups, favorites, watchlist, VOD, history, settings, IPTV-org, TMDB, reminders, captions and advanced playback above. Test persistence and document remaining differences.
5. Test API 24 and modern TV, ARMv7 and ARM64 where available. Measure large catalog performance against the desktop 300k case, memory, lifecycle, interruptions and remote use at 720p through 4K.
6. Run Android and desktop regression checks, review changes, document builds and sideloading. Add path-filtered CI and separate TV tags. Verify universal APK and signing when available. Gate publication on explicit approval.

## Evidence and next action

- Apple silicon, macOS 27.3. Android Studio, SDK platform 37.0, build tools 36.0.0, adb 37.0.3, Television_1080p API 36 ARM64 present. Use installed JDK 21 pending Gradle compatibility check. Default Java 26. SDK under ~/Library/Android/sdk, tools off PATH, no sdkmanager found. No installs.
- Desktop swiftc Parser.swift ParserTests.swift passed M3U, HLS, VLC and XMLTV tests. No app build, APK, device run or full regression yet. No API 24 AVD installed. Verify resolved dependencies, merged manifest, lint and real Android 7 playback. If no suitable image, use a physical API 24 TV box.
- Ponytail 5.4.0 Full applied to scope. Documentation only, no implementation or UI for separate code or Unslop review. No runtime shortcuts taken.
- Next obtain architecture and M2 approval. Ask before any missing SDK package installation.
