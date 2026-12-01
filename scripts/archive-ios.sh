#!/bin/bash
set -euo pipefail
: "${CM_TEAM_ID:?Set CM_TEAM_ID to the Apple Developer team ID.}"
: "${CM_BUNDLE_ID:?Set CM_BUNDLE_ID to the registered iOS bundle identifier.}"
: "${CM_BUILD_NUMBER:?Set CM_BUILD_NUMBER to a new positive integer.}"
: "${CM_SERVER_URL:?Set CM_SERVER_URL to the deployed HTTPS service origin.}"

if [[ ! "$CM_TEAM_ID" =~ ^[A-Z0-9]{10}$ || ! "$CM_BUNDLE_ID" =~ ^[a-zA-Z0-9-]+(\.[a-zA-Z0-9-]+)+$ || "$CM_BUNDLE_ID" == local.contentmanager.inbox ]]; then
    echo "Set the real signing team and registered bundle identifier." >&2
    exit 1
fi
if [[ ! "$CM_BUILD_NUMBER" =~ ^[1-9][0-9]*$ || ! "$CM_SERVER_URL" =~ ^https://[a-zA-Z0-9.-]+(:[0-9]+)?/?$ ]]; then
    echo "Use a positive build number and an HTTPS origin without credentials or paths." >&2
    exit 1
fi

repo_dir="$(cd "$(dirname "$0")/.." && pwd)"
archive_path="${CM_ARCHIVE_PATH:-$repo_dir/build/ios/ContentManager-$CM_BUILD_NUMBER.xcarchive}"
xcodebuild -project "$repo_dir/ios/ContentManager.xcodeproj" \
    -scheme ContentManager -configuration Release -destination 'generic/platform=iOS' \
    -archivePath "$archive_path" \
    -allowProvisioningUpdates \
    "CM_TEAM_ID=$CM_TEAM_ID" "CM_BUNDLE_ID=$CM_BUNDLE_ID" \
    "CM_BUILD_NUMBER=$CM_BUILD_NUMBER" "CM_SERVER_URL=$CM_SERVER_URL" archive
echo "Archive ready: $archive_path"
