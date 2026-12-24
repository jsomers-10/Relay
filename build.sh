#!/bin/bash
set -eu
cd "$(dirname "$0")"
target="${1:-../outputs/Relay.app}/Contents"
mkdir -p "$target/MacOS" "$target/Resources"
cp Info.plist "$target/"
cp index.html Relay.icns "$target/Resources/"
swiftc -swift-version 5 -module-cache-path cache -O main.swift Parser.swift Catalog.swift Search.swift Posters.swift Transfer.swift Downloads.swift Captions.swift History.swift Recordings.swift Descriptions.swift TimeShift.swift Playback.swift SpatialAudio.swift Multiview.swift ChannelPreview.swift TMDB.swift Watchlist.swift Updates.swift -o "$target/MacOS/Relay"
codesign --force --sign - "$target/.."
