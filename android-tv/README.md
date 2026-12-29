# Relay for Android TV

TV-only live player preview 0.2.0. One encrypted, local catalog. No Relay account or backend.

## Watch a stream

1. Select Live TV, then View playlists. Choose M3U / HLS, Xtream Codes or Direct stream. Enter a network address with the TV keyboard. Xtream takes a server, username and password.
2. Select Import. HTTPS is the default. Enable Allow HTTP only if you accept sending credentials and content unencrypted to a trusted provider. The Android manifest permits HTTP for this option. Do not share screen captures of provider URLs.
3. Choose a channel with the D-pad and OK. For lists over 50 channels use the page controls above the list. Up and Down switch channels in fullscreen. OK toggles playback or retries a failed stream. Back returns to the current channel.
4. Use Playlists above the channel list to replace the catalog. Failed playlist imports roll back. Direct stream saves the address before trying playback. A new successful import replaces all channels. Re-enter source details to refresh.

Supports HTTP(S) UTF-8 M3U, gzip, relative links, EXTINF groups, selected VLC and URL headers, HLS manifests and Media3-compatible direct streams. Other schemes, XSPF and local file picking are pending. Movies, shows and Guide tabs do not yet have separate catalogs. Header credentials only follow requests to the same origin. Device codecs and provider authentication vary.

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
