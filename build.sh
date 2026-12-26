#!/bin/bash
set -eu
cd "$(dirname "$0")"
target="${1:-../outputs/Relay.app}/Contents"
# Keep the release identity stable. Never silently substitute a different
# certificate or fall back to ad hoc if a pinned certificate is unavailable.
bundle_id=local.relay.iptv
test "$(plutil -extract CFBundleIdentifier raw Info.plist)" = "$bundle_id"
config="$HOME/.config/relay-release"
pin="$config/codesign.sha1"
identity="${RELAY_DEVELOPER_ID_SHA1:-}"
local_signer=false
if [[ -e "$pin" ]]; then
    identity=$(cat "$pin")
    local_signer=true
elif [[ -e "$config/signing.key" ]]; then
    echo 'Missing release code signing pin. Restore the existing signing configuration.' >&2
    exit 1
fi
if [[ "$local_signer" == true || -n "$identity" ]]; then
    if ! [[ "$identity" =~ ^[A-Fa-f0-9]{40}$ ]]; then
        echo 'Invalid code signing fingerprint.' >&2
        exit 1
    fi
    if [[ "$local_signer" == false ]] && ! security find-identity -v -p codesigning | awk -v id="$identity" '
            toupper($2) == toupper(id) && /"Developer ID Application:/ { found=1 }
            END { exit !found }'; then
        echo 'Configured Developer ID Application signing identity unavailable.' >&2
        exit 1
    fi
fi
mkdir -p "$target/MacOS" "$target/Resources"
cp Info.plist "$target/"
cp Stations.json index.html Relay.icns "$target/Resources/"
flags=(-swift-version 5 -module-cache-path cache -O)
if [[ "$local_signer" == true ]]; then
    # Keychain can distinguish different code hashes even under the same
    # self-signed certificate. Keep this small, authenticated peer unchanged.
    helper="$config/RelayKeychain"
    manifest="$config/RelayKeychain.sha256"
    helper_rule="identifier \"local.relay.iptv.keychain\" and certificate leaf = H\"$identity\""
    if [[ ! -e "$helper" && ! -e "$manifest" && "${RELAY_INIT_HELPER:-}" == 1 ]]; then
        (
            umask 077
            swiftc "${flags[@]}" -parse-as-library -D RELAY_KEY_HELPER Keychain.swift -o "$helper"
            codesign --force --sign "$identity" --timestamp=none --options runtime \
                --identifier local.relay.iptv.keychain "$helper"
            shasum -a 256 Keychain.swift "$helper" | awk '{print $1}' > "$manifest"
        )
    fi
    if [[ ! -x "$helper" || ! -s "$manifest" ]] ||
       ! shasum -a 256 Keychain.swift "$helper" | awk '{print $1}' | cmp -s "$manifest" -; then
        echo 'Missing or changed RelayKeychain helper or source. Check the pinned release configuration.' >&2
        exit 1
    fi
    codesign --verify --strict -R="$helper_rule" "$helper"
    mkdir -p "$target/Helpers"
    install -m 755 "$helper" "$target/Helpers/RelayKeychain"
    flags+=(-D RELAY_PINNED_KEYCHAIN)
fi
swiftc "${flags[@]}" Keychain.swift main.swift Stations.swift Personal.swift PlaybackStats.swift Parser.swift Catalog.swift Search.swift Posters.swift Transfer.swift Downloads.swift Captions.swift History.swift Recordings.swift Descriptions.swift TimeShift.swift Playback.swift SpatialAudio.swift Multiview.swift ChannelPreview.swift TMDB.swift Watchlist.swift Updates.swift -o "$target/MacOS/Relay"
if [[ "$local_signer" == true ]]; then
    requirement="identifier \"$bundle_id\" and certificate leaf = H\"$identity\""
    codesign --force --sign "$identity" --timestamp=none -r="designated => $requirement" "$target/.."
    codesign --verify --strict -R="$requirement" "$target/.."
elif [[ -n "$identity" ]]; then
    codesign --force --timestamp --sign "$identity" "$target/.."
else
    codesign --force --sign - "$target/.."
fi
codesign --verify --strict --deep "$target/.."
