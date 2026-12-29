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

# The signing certificate: an iOS distribution one whose private key is in the
# keychain. The portal holds certificates whose keys live on other machines.
local=$(security find-identity -v -p codesigning | grep -oE "[A-F0-9]{40}")
certificate=$(asc certificates list --certificate-type IOS_DISTRIBUTION --output json \
    | LOCAL="$local" python3 -c "
import base64, hashlib, json, os, subprocess, sys
local = set(os.environ['LOCAL'].split())
for item in json.load(sys.stdin).get('data', []):
    content = item.get('attributes', {}).get('certificateContent')
    if not content:
        continue
    der = base64.b64decode(content)
    digest = hashlib.sha1(der).hexdigest().upper()
    if digest in local:
        print(item['id'])
        break
")
if [[ -z "$certificate" ]]; then
    echo "No iOS distribution certificate in the keychain." >&2
    echo "Create one in Xcode → Settings → Accounts → Manage Certificates → + → Apple Distribution." >&2
    exit 1
fi

profiles=$(mktemp -d "${TMPDIR:-/tmp}/voicegarden-profiles.XXXXXX")
trap 'rm -rf "$profiles"' EXIT
for entry in "VoiceGarden iOS:537Q77HVJ6" "VoiceGarden iOS Speech Provider:WDUC5W3P5K"; do
    name=${entry%%:*}
    bundle=${entry##*:}
    # Reuse the profile if it is already there, so repeated runs do not pile up
    # copies in the portal. The list does not carry the relationships, so the
    # app group in the downloaded profile is what decides.
    id=$(asc profiles list --paginate --output json | python3 -c "
import json, sys
items = json.load(sys.stdin).get('data', [])
match = [p for p in items
         if p.get('attributes', {}).get('name') == '$name'
         and p.get('attributes', {}).get('profileType') == 'IOS_APP_STORE'
         and p.get('attributes', {}).get('profileState') == 'ACTIVE']
print(match[0]['id'] if match else '')
")
    if [[ -n "$id" ]]; then
        asc profiles download --id "$id" --output "$profiles/$name.mobileprovision" > /dev/null
    fi
    if [[ ! -f "$profiles/$name.mobileprovision" ]] ||
       ! security cms -D -i "$profiles/$name.mobileprovision" 2>/dev/null | plutil -p - 2>/dev/null \
            | grep -q "group.org.voicegarden.ios"; then
        id=$(asc profiles create --name "$name $certificate" --profile-type IOS_APP_STORE --bundle "$bundle" \
            --certificate "$certificate" --output json | python3 -c "
import json, sys
print(json.load(sys.stdin)['data']['id'])")
        asc profiles download --id "$id" --output "$profiles/$name.mobileprovision" > /dev/null
    fi
    # The profile may already be installed from an earlier run.
    asc profiles local install --path "$profiles/$name.mobileprovision" > /dev/null 2>&1 || true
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

# Apple checks the package the same way before it accepts the upload, and it
# explains what is wrong. Running it here saves a round trip.
metadata=$(security find-generic-password -a "asc:credential:WillWade" -g 2>&1 || true)
# The metadata names the key twice, so only the first match is the key.
key=$(sed -n 's/.*"key_id":"\([^"]*\)".*/\1/p' <<< "$metadata" | head -1)
issuer=$(sed -n 's/.*"issuer_id":"\([^"]*\)".*/\1/p' <<< "$metadata" | head -1)
if [[ -n "$key" && -n "$issuer" ]]; then
    echo "Validating the package..."
    xcrun altool --validate-app -f "$work/export/VoiceGarden.ipa" -t ios \
        --apiKey "$key" --apiIssuer "$issuer"
else
    echo "No App Store Connect key in the keychain, skipping the package check."
fi

echo "Uploading to TestFlight..."
if [[ -n "$group" ]]; then
    asc publish testflight --app "$app" --ipa "$work/export/VoiceGarden.ipa" --group "$group" --wait
else
    asc publish testflight --app "$app" --ipa "$work/export/VoiceGarden.ipa" --wait
fi
