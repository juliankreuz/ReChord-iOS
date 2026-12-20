#!/usr/bin/env bash
set -euo pipefail

# Archives ReChord iOS and uploads directly to App Store Connect / TestFlight.
# Prerequisites:
#   1. Signed into your paid Apple Developer Program account in Xcode -> Settings -> Accounts.
#   2. An app record created in App Store Connect matching BUNDLE_ID.
#
# Usage:
#   ./ios/scripts/publish-testflight.sh <TEAM_ID> [BUNDLE_ID] [BUILD_NUMBER]
# Example:
#   ./ios/scripts/publish-testflight.sh AB12CD34EF com.juliankreuz.rechord 1

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <APPLE_TEAM_ID> [BUNDLE_ID] [BUILD_NUMBER]" >&2
  echo "Find your 10-character Team ID at https://developer.apple.com/account -> Membership details." >&2
  exit 1
fi

TEAM_ID="$1"
BUNDLE_ID="${2:-com.juliankreuz.rechord}"
BUILD_NUMBER="${3:-1}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IOS_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
BUILD_DIR="${IOS_DIR}/build/testflight"
ARCHIVE_PATH="${BUILD_DIR}/ReChord.xcarchive"
EXPORT_PLIST="${BUILD_DIR}/ExportOptions.plist"

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

rm -rf "${BUILD_DIR}"
mkdir -p "${BUILD_DIR}"

cat > "${EXPORT_PLIST}" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>destination</key>
	<string>upload</string>
	<key>method</key>
	<string>app-store-connect</string>
	<key>signingStyle</key>
	<string>automatic</string>
	<key>teamID</key>
	<string>${TEAM_ID}</string>
	<key>manageAppVersionAndBuildNumber</key>
	<true/>
	<key>uploadSymbols</key>
	<true/>
	<key>testFlightInternalTestingOnly</key>
	<true/>
</dict>
</plist>
PLIST

echo "==> Archiving ReChord (${BUNDLE_ID}, build ${BUILD_NUMBER}) for Team ${TEAM_ID}..."
xcodebuild   -project "${IOS_DIR}/ReChord.xcodeproj"   -scheme ReChord   -configuration Release   -destination 'generic/platform=iOS'   -archivePath "${ARCHIVE_PATH}"   -allowProvisioningUpdates   DEVELOPMENT_TEAM="${TEAM_ID}"   PRODUCT_BUNDLE_IDENTIFIER="${BUNDLE_ID}"   CURRENT_PROJECT_VERSION="${BUILD_NUMBER}"   CODE_SIGN_STYLE=Automatic   ENABLE_DEBUG_DYLIB=NO   archive

echo "==> Uploading archive to TestFlight (App Store Connect)..."
xcodebuild   -exportArchive   -archivePath "${ARCHIVE_PATH}"   -exportOptionsPlist "${EXPORT_PLIST}"   -allowProvisioningUpdates

echo "==> Upload complete! Check App Store Connect -> TestFlight in ~5-10 minutes."
