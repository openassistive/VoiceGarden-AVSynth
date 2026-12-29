#!/usr/bin/env bash
# Takes the iOS app from the sources to TestFlight.
#
# It signs the release build with the App Store profiles, which carry the app
# group, and exports it for App Store Connect.
#
# It needs:
#   - an "Apple Distribution" certificate in the keychain. Xcode → Settings →
#     Accounts → Manage Certificates → + → Apple Distribution makes one.
#   - the App Store Connect app record for org.voicegarden.ios.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

app=${1:-}
group=${2:-}
if [[ -z "$app" ]]; then
    echo "Usage: $0 <app-id> [testflight-group]" >&2
    exit 2
fi

# The runtime archive has to be there before the app is archived.
if [[ ! -f "$root/.native/ios/device/lib/libvoicegarden_native.a" ]]; then
    echo "The iOS runtime is missing. Run ./scripts/build-native-ios.sh device release" >&2
    exit 1
fi

# The signing certificate, and the profiles that go with it.
certificate=$(asc certificates list --certificate-type IOS_DISTRIBUTION --output json \
    | python3 -c "
import json, sys
data = json.load(sys.stdin)
items = data.get('data', data) if isinstance(data, dict) else data
items = sorted(items, key=lambda c: c.get('attributes', {}).get('expirationDate') or '', reverse=True)
print(items[0]['id'] if items else '')
")
if [[ -z "$certificate" ]]; then
    echo "No iOS distribution certificate. Create one in Xcode → Settings → Accounts → Manage Certificates." >&2
    exit 1
fi

profiles=$(mktemp -d "${TMPDIR:-/tmp}/voicegarden-profiles.XXXXXX")
trap 'rm -rf "$profiles"' EXIT
for entry in "VoiceGarden iOS:537Q77HVJ6" "VoiceGarden iOS Speech Provider:WDUC5W3P5K"; do
    name=${entry%%:*}
    bundle=${entry##*:}
    id=$(asc profiles create --name "$name" --profile-type IOS_APP_STORE --bundle "$bundle" \
        --certificate "$certificate" --output json | python3 -c "
import json, sys
print(json.load(sys.stdin)['data']['id'])")
    asc profiles download --id "$id" --output "$profiles/$name.mobileprovision" > /dev/null
    asc profiles local install --path "$profiles/$name.mobileprovision" > /dev/null
    echo "Signed with $name."
done

work=$(mktemp -d "${TMPDIR:-/tmp}/voicegarden-ios.XXXXXX")
trap 'rm -rf "$profiles" "$work"' EXIT

xcodegen generate --spec project-ios.yml

echo "Archiving..."
xcodebuild -project VoiceGarden-iOS.xcodeproj -scheme VoiceGarden-iOS \
    -sdk iphoneos -configuration Release -destination 'generic/platform=iOS' \
    -archivePath "$work/VoiceGarden.xcarchive" archive

echo "Exporting..."
xcodebuild -exportArchive -archivePath "$work/VoiceGarden.xcarchive" \
    -exportPath "$work/export" -exportOptionsPlist scripts/ExportOptions-iOS.plist

echo "Uploading to TestFlight..."
if [[ -n "$group" ]]; then
    asc publish testflight --app "$app" --ipa "$work/export/VoiceGarden.ipa" --group "$group" --wait
else
    asc publish testflight --app "$app" --ipa "$work/export/VoiceGarden.ipa" --wait
fi
