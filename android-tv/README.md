# Relay for Android TV

Version 0.3.0 is a TV-only debug preview. Install over 0.2.0 with the same key. First launch migrates the original catalog in a transaction. The older version did not retain the import address, so use Replace once to reconnect its refresh source. Do not downgrade the database.

## Remote controls

- Pick Live TV, Movies, TV shows or Guide. Choose a row with OK for details, favorites, watchlist, hiding and playback. Right plays immediately. Groups filters the current list. Search includes upcoming programme titles. My library spans playlists.
- In fullscreen, OK toggles playback or retries. Up and Down switch live channels. Left or Right opens live options. In a movie or episode Left and Right seek ten seconds and Up or Down opens options. Back returns to the list.
- To use multiview, open live channel details and choose Add to multiview. Repeat for two to four channels in the same browser session. Choose Watch, move focus and press OK for audio. Each tile uses a connection and a decoder.
- Settings controls resume, autoplay, captions, statistics, history and accent color. Playback options include track selection, aspect, SRT/WebVTT and picture in picture where supported.

## Sources and privacy

Use View playlists on first launch. After import, use Playlists to add, rename, browse, refresh, replace or remove a source. Use M3U, M3U8, network XSPF, Xtream Codes or a direct HTTP(S) URL. The TV document picker can open local M3U and XSPF with absolute network stream links. Gzip is detected automatically. Direct streams are saved before playback verification.

Use only authorized providers. HTTP is opt-in and exposes traffic including credentials. Use HTTPS where possible. Source addresses, stream URLs, request headers and TMDB credentials are encrypted using an Android Keystore protection key. Searchable labels, schedule and personal flags are in private SQLite storage. Offline media is app-private and unencrypted. Avoid including credentials in labels or sharing source entry screenshots.

Choose a playlist and Load guide. Leave the field empty for the first declared guide or an Xtream endpoint, or enter an XMLTV URL. Matching uses tvg-id. Refresh manually. Expand upcoming programmes to request reminders. They require notifications, use approximate alarms and do not survive reboot.

Channel information uses the shared desktop IPTV-org directory by station ID. Settings accepts an optional TMDB read token or v3 key. Explicit lookups send the selected title to TMDB. Artwork requests contact the image host. This product uses the TMDB API but is not endorsed or certified by TMDB.

## Parity limits

- MP4 downloads need a direct .mp4 URL, known length and free space. Keep details open until complete. Downloaded titles play locally and appear in My library. Refresh preserves exact URL matches and stops if offline copies would become orphaned. Remove copies before removing a source.
- Use provider-supported rewind and Go live. Local rolling DVR, scheduled/series recording, FFmpeg conversion, resumable background transfers and protocol bridges for non-HTTP streams are outstanding. Use desktop Relay for those jobs pending a tested TV storage and background execution design.
- Use device audio processing and supplied subtitle tracks in place of Apple spatial audio and transcription. iCloud sync is unavailable. Settings and viewing state stay local.
- TV shows are ordered by show, season and episode. Full desktop filters, custom ordered groups, folder logo overrides, automatic directory matching, extended TMDB credits/trailers and cross-device transfers remain open. Use provider group and logo metadata or edit the source on desktop.
- API 24, physical TVs, third-party accounts, notification delivery, PiP, document picking and device decoder limits need further testing.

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
