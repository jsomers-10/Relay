#!/bin/bash
set -eu
cd "$(dirname "$0")"
target="${1:-../outputs/Relay.app}/Contents"
# Keep the release identity stable. Never silently substitute a different
# certificate or fall back to ad hoc if a pinned certificate is unavailable.
bundle_id=local.relay.iptv
test "$(plutil -extract CFBundleIdentifier raw Info.plist)" = "$bundle_id"
identity="${RELAY_DEVELOPER_ID_SHA1:-}"
if [[ -n "$identity" ]]; then
    if ! [[ "$identity" =~ ^[A-Fa-f0-9]{40}$ ]] ||
        ! security find-identity -v -p codesigning | awk -v id="$identity" '
            toupper($2) == toupper(id) && /"Developer ID Application:/ { found=1 }
            END { exit !found }'; then
        echo 'Configured Developer ID Application signing identity unavailable.' >&2
        exit 1
    fi
fi
mkdir -p "$target/MacOS" "$target/Resources"
cp Info.plist "$target/"
cp index.html Relay.icns "$target/Resources/"
swiftc -swift-version 5 -module-cache-path cache -O main.swift Parser.swift Catalog.swift Search.swift Posters.swift Transfer.swift Downloads.swift Captions.swift History.swift Recordings.swift Descriptions.swift TimeShift.swift Playback.swift SpatialAudio.swift Multiview.swift ChannelPreview.swift TMDB.swift Watchlist.swift Updates.swift -o "$target/MacOS/Relay"
if [[ -n "$identity" ]]; then
    codesign --force --timestamp --sign "$identity" "$target/.."
else
    codesign --force --sign - "$target/.."
fi
codesign --verify --strict --deep "$target/.."
