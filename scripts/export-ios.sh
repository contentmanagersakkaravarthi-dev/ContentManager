#!/bin/bash
set -euo pipefail
if [[ $# -ne 2 || ! -d "$2" || "$2" != *.xcarchive ]]; then
    echo "Usage: $0 <internal-testflight|app-store> <signed.xcarchive>" >&2
    exit 2
fi
repo_dir="$(cd "$(dirname "$0")/.." && pwd)"
case "$1" in
    internal-testflight) options="$repo_dir/ios/release/InternalTestFlight.plist" ;;
    app-store) options="$repo_dir/ios/release/AppStore.plist" ;;
    *) echo "Choose internal-testflight or app-store." >&2; exit 2 ;;
esac
product=$(/usr/libexec/PlistBuddy -c 'Print ApplicationProperties:ApplicationPath' "$2/Info.plist")
bundle_id=$(/usr/libexec/PlistBuddy -c 'Print ApplicationProperties:CFBundleIdentifier' "$2/Info.plist")
if [[ "$product" != "Applications/ContentManager.app" || -z "$bundle_id" || "$bundle_id" == local.contentmanager.inbox ]]; then
    echo "Choose a Content Manager archive built with the registered bundle identifier." >&2
    exit 2
fi
if [[ -n "${CM_BUNDLE_ID:-}" && "$CM_BUNDLE_ID" != "$bundle_id" ]]; then
    echo "CM_BUNDLE_ID differs from the bundle identifier in this archive." >&2
    exit 2
fi
archive_id="$(basename "$2" .xcarchive)"
destination="${CM_EXPORT_PATH:-$repo_dir/build/ios/$archive_id-$1}"
xcodebuild -exportArchive \
    -archivePath "$2" \
    -exportPath "$destination" \
    -exportOptionsPlist "$options" \
    -allowProvisioningUpdates
echo "Local export: $destination"
