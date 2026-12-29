# Relay for Android TV

TV-only navigation preview (0.1.0). Move left and right between sections. Down or OK focuses View playlists. OK opens Playlists. Back restores the action, then the tab, then Live TV. Playlist import and playback are planned for M3.

## Build on macOS

From android-tv/ with JDK 21, Android SDK platform 37.0, build tools 36.0.0 and platform tools installed, run

```sh
export JAVA_HOME=$(/usr/libexec/java_home -v 21)
export ANDROID_HOME="$HOME/Library/Android/sdk"
export PATH="$ANDROID_HOME/platform-tools:$PATH"
./gradlew :app:assembleDebug :app:lintDebug
adb -e install -r app/build/outputs/apk/debug/app-debug.apk
python3 smoke.py
```

The wrapper downloads Gradle on first use. The single APK includes ARMv7 and ARM64. The smoke test requires one running TV emulator and restarts Relay. Launch manually from Apps to check the banner.

For a physical Android 7 TV, enable debugging, authorize this Mac, and identify the device with `adb devices`. Use `adb -s SERIAL shell getprop ro.build.version.sdk` to confirm 24 and `adb -s SERIAL install -r app/build/outputs/apk/debug/app-debug.apk` to install. Repeat the remote sequence above and check Back exits from Live TV. Alternatively copy the APK to USB and open it with a TV file manager that supports package installation. Allow sideloading only as needed.

This APK uses a local debug key. Updates require the same application ID and signing key. No release signing or publication is configured yet.
