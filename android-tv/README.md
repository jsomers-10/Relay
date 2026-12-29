# Relay for Android TV

Version 0.4.0 is a TV-only debug build. Install over 0.2.0 or 0.3.0 with the same signing key. First launch migrates the existing catalog. Do not downgrade the database. Refresh existing playlists to populate additional filters. A 0.2.0 source needs Replace once because that version did not retain its source address.

## Watch and organize

- Choose Live TV, Movies, TV shows or Guide. OK opens details and Right plays. Use Search for titles, groups and programmes across playlists. My library holds favorites, watchlist, recent, continue, downloads and hidden titles.
- Open Groups to filter by provider category, year, genre, language, minimum rating or resolution. Select values and Apply filters. Filters depend on playlist metadata. Use Manage groups in details to create a personal group, toggle membership or reorder a title while inside its group. Removing a group leaves the playlist intact.
- OK toggles playback or retries. Up and Down switch live channels. Left or Right opens live options. Movies and episodes use Left and Right to seek ten seconds and Up or Down for options. Back returns to the list. Playback options include audio, subtitles, SRT/WebVTT, speed, sleep timer, aspect, statistics and picture in picture where supported.
- Add two to four live channels to multiview in the same browser session. Choose Watch, move focus and press OK for audio. Each tile uses a connection and decoder. Enable muted previews in Settings only when the provider permits additional connections.

## Playlists and guide

Use View playlists on first launch. Playlists manages multiple sources, replacement, refresh, renaming and removal. Import HTTP(S) M3U, M3U8, XSPF, Xtream Codes or a direct stream. Local documents need a TV picker and absolute network stream links. Gzip is recognized automatically. Direct streams are saved before playback validation.

Media3 handles HLS, DASH, RTSP and UDP subject to device and transport compatibility. Enable insecure streams only for trusted sources. HTTP can expose credentials. For RTMP, RTMPS, RTP, RTSPS and SRT, details offers a confirmed handoff to a compatible external player. The recipient gets the full address including any credentials. These protocols require an installed handler.

Choose a playlist and Load guide. Leave the field empty for the first declared XMLTV guide or Xtream endpoint, or enter an override. Matching uses tvg-id. Optional 12-hour refresh uses Android background work. Expand upcoming programmes for approximate reminder alarms. Notifications need permission, and alarms do not survive reboot.

## Time-shifting and recording

Use only sources you have permission to record. In Settings select a local HLS window from 5 to 120 minutes or Off. Playback options offer rewind and Go live for seekable streams. The local window uses app cache and is discarded on exit. Unsupported formats fall back to ordinary playback when detected before buffering.

Record now from live details or playback uses an additional connection and runs for up to two hours. In a guide entry choose Record programme or Record series. Series rules match the same source, channel ID and exact title, including reruns. Loading new guide data schedules further matches. Home → Recordings lists rules, pending jobs, saved files and errors. Stop, cancel, play, export MP4 or confirm deletion there. Cancel pending recordings before removing their provider. Jobs retain encrypted source snapshots.

Android can delay or interrupt jobs due to power policy, foreground service limits, network loss, app force-stop or storage pressure. Keep the TV awake. Capture supports clear combined MPEG-TS HLS segments or direct HTTP MPEG-TS. Rolling local buffering requires compatible HLS. Encrypted, separate-audio, byte-range and fragmented MP4 HLS are outside the capture path. Recording starts from the available feed, not a reconstructed earlier programme.

## Downloads and transfers

- Direct MP4 background downloads require a known length. Pause and resume uses a strong ETag and matching HTTP range. Otherwise transfer restarts safely. Completed HLS VOD with compatible MPEG-TS segments can be remuxed to MP4. This uses extra temporary disk space and restarts after cancellation. Android MediaExtractor and MediaMuxer copy compatible tracks without FFmpeg transcoding.
- Offline media is app-private and unencrypted. Refresh preserves exact URL matches and stops if it would orphan offline titles. Remove copies or partial downloads before removing the source.
- Settings exports a JSON profile through the Android document picker. It includes viewing history, preferences, personal groups and saved flags, excluding source addresses, stream headers, keys, recordings and videos. On another Relay TV installation import playlists with matching names first, then merge the profile. Protect this personal file. The format is for TV-to-TV transfer. iCloud continuous sync and macOS profile interchange are unavailable.
- Android Keystore protects encrypted source and stream details, HTTP headers and TMDB credentials. Searchable labels, guide and personal flags are private SQLite data. Avoid placing secrets in playlist names and keep provider-entry screenshots private.

## Artwork and platform differences

The bundled IPTV-org directory matches IDs or a unique exact name locally. Choose a channel logo or set a folder containing files named by title or channel ID. Explicit remote artwork lookups contact the image host. Settings accepts an optional TMDB read token or v3 key. A lookup sends the title and requests an overview, rating, cast, poster and trailer when available. This product uses the TMDB API but is not endorsed or certified by TMDB.

Use system audio processing and supplied captions in place of Apple spatial audio and transcription. Android uses its own players, storage, background scheduling and signed app updates. The desktop remains available for FFmpeg-only formats, unrestricted local DVR layouts and Apple services. Device tests and unverified integrations are tracked in PROGRESS.md.

## Build on macOS

From android-tv/ with JDK 21, Android SDK platform 37.0, build tools 36.0.0 and platform tools installed, run

```sh
export JAVA_HOME=$(/usr/libexec/java_home -v 21)
export ANDROID_HOME="$HOME/Library/Android/sdk"
export PATH="$ANDROID_HOME/platform-tools:$PATH"
./gradlew :app:assembleDebug :app:lintDebug :app:testDebugUnitTest
adb -e install -r app/build/outputs/apk/debug/app-debug.apk
python3 smoke.py  # fresh install, use --populated after importing a test playlist
```

The wrapper downloads Gradle on first use. The single APK includes ARMv7 and ARM64. The smoke test requires one running TV emulator and restarts Relay. Launch manually from Apps to check the banner.

For a physical Android 7 TV, enable debugging, authorize this Mac, and identify the device with `adb devices`. Use `adb -s SERIAL shell getprop ro.build.version.sdk` to confirm 24 and `adb -s SERIAL install -r app/build/outputs/apk/debug/app-debug.apk` to install. Repeat the remote sequence above and check Back exits from Live TV. Alternatively copy the APK to USB and open it with a TV file manager that supports package installation. Allow sideloading only as needed.

This APK uses a local debug key. Updates require the same application ID and signing key. No release signing or publication is configured yet.
