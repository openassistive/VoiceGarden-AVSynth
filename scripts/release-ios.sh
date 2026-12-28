#!/usr/bin/env bash
# Archives the iOS app, exports it for App Store Connect and uploads it to
# TestFlight.
#
# The release build is signed manually: the App Store profiles carry the app
# group, and the distribution certificate comes from the keychain. The
# certificate has to be an "Apple Distribution" one — Xcode → Settings →
# Accounts → Manage Certificates → + → Apple Distribution creates one with the
# right keychain permissions.
#
# The App Store Connect app record has to exist first, with the bundle id
# org.voicegarden.ios.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

version=${1:-}
app=${2:-}
group=${3:-}
if [[ -z "$version" || -z "$app" ]]; then
    echo "Usage: $0 <version> <app-id> [testflight-group]" >&2
    echo "  version   the build version, for example 1.0.0" >&2
    echo "  app-id    the App Store Connect app id" >&2
    echo "  group     the TestFlight group, internal by default" >&2
    exit 2
fi

build=$(cat "$root/VoiceGardenIOSApp/Info.plist" 2>/dev/null | plutil -extract CFBundleShortVersionString raw - 2>/dev/null || echo "")
echo "The app is version $build. The argument should match it."

# The runtime archive has to be there before the app is archived.
if [[ ! -f "$root/.native/ios/device/lib/libvoicegarden_native.a" ]]; then
    echo "The iOS runtime is missing. Run ./scripts/build-native-ios.sh device release" >&2
    exit 1
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/voicegarden-ios.XXXXXX")
trap 'rm -rf "$work"' EXIT

xcodegen generate --spec project-ios.yml

echo "Archiving..."
xcodebuild -project VoiceGarden-iOS.xcodeproj -scheme VoiceGarden-iOS \
    -sdk iphoneos -configuration Release -destination 'generic/platform=iOS' \
    -archivePath "$work/VoiceGarden.xcarchive" \
    -allowProvisioningUpdates archive

echo "Exporting..."
xcodebuild -exportArchive -archivePath "$work/VoiceGarden.xcarchive" \
    -exportPath "$work/export" -exportOptionsPlist scripts/ExportOptions-iOS.plist

echo "Uploading to TestFlight..."
if [[ -n "$group" ]]; then
    asc publish testflight --app "$app" --ipa "$work/export/VoiceGarden.ipa" --group "$group"
else
    asc publish testflight --app "$app" --ipa "$work/export/VoiceGarden.ipa"
fi
