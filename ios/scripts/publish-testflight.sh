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
#   ./ios/scripts/publish-testflight.sh AB12CD34EF com.music.rechord 2

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <APPLE_TEAM_ID> [BUNDLE_ID] [BUILD_NUMBER]" >&2
  echo "Find your 10-character Team ID at https://developer.apple.com/account -> Membership details." >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IOS_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

DEFAULT_BUILD_NUMBER="$(
  sed -n 's/^[[:space:]]*CURRENT_PROJECT_VERSION = \([0-9][0-9]*\);/\1/p' \
    "${IOS_DIR}/ReChord.xcodeproj/project.pbxproj" | head -n 1
)"
DEFAULT_BUILD_NUMBER="${DEFAULT_BUILD_NUMBER:-2}"

TEAM_ID="$1"
BUNDLE_ID="${2:-com.music.rechord}"
EXPLICIT_BUILD_NUMBER=0
if [[ $# -ge 3 && -n "${3}" ]]; then
  BUILD_NUMBER="$3"
  EXPLICIT_BUILD_NUMBER=1
else
  BUILD_NUMBER="${DEFAULT_BUILD_NUMBER}"
fi

if [[ ! "${TEAM_ID}" =~ ^[A-Z0-9]{10}$ ]]; then
  echo "Error: TEAM_ID must be a 10-character uppercase alphanumeric Apple Team ID (got '${TEAM_ID}')." >&2
  exit 1
fi
if [[ ! "${BUNDLE_ID}" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]]; then
  echo "Error: BUNDLE_ID must be a valid reverse-DNS bundle identifier (got '${BUNDLE_ID}')." >&2
  exit 1
fi
if [[ ! "${BUILD_NUMBER}" =~ ^[0-9]+$ ]]; then
  echo "Error: BUILD_NUMBER must be a positive integer (got '${BUILD_NUMBER}')." >&2
  exit 1
fi

MANAGE_BUILD_NUMBER_XML="<true/>"
if [[ "${EXPLICIT_BUILD_NUMBER}" -eq 1 ]]; then
  MANAGE_BUILD_NUMBER_XML="<false/>"
fi

BUILD_DIR="${IOS_DIR}/build/testflight"
ARCHIVE_PATH="${BUILD_DIR}/ReChord.xcarchive"
EXPORT_PLIST="${BUILD_DIR}/ExportOptions.plist"

if [[ -z "${DEVELOPER_DIR:-}" ]]; then
  SELECTED_DEV_DIR="$(xcode-select -p 2>/dev/null || true)"
  if [[ -n "${SELECTED_DEV_DIR}" && "${SELECTED_DEV_DIR}" == *.app/Contents/Developer && -d "${SELECTED_DEV_DIR}" ]]; then
    export DEVELOPER_DIR="${SELECTED_DEV_DIR}"
  else
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
  fi
fi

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
	${MANAGE_BUILD_NUMBER_XML}
	<key>uploadSymbols</key>
	<true/>
	<key>testFlightInternalTestingOnly</key>
	<true/>
</dict>
</plist>
PLIST

echo "==> Archiving ReChord (${BUNDLE_ID}, build ${BUILD_NUMBER}) for Team ${TEAM_ID}..."
xcodebuild \
  -project "${IOS_DIR}/ReChord.xcodeproj" \
  -scheme ReChord \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath "${ARCHIVE_PATH}" \
  -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="${TEAM_ID}" \
  PRODUCT_BUNDLE_IDENTIFIER="${BUNDLE_ID}" \
  CURRENT_PROJECT_VERSION="${BUILD_NUMBER}" \
  CODE_SIGN_STYLE=Automatic \
  ENABLE_DEBUG_DYLIB=NO \
  archive

echo "==> Uploading archive to TestFlight (App Store Connect)..."
xcodebuild \
  -exportArchive \
  -archivePath "${ARCHIVE_PATH}" \
  -exportOptionsPlist "${EXPORT_PLIST}" \
  -allowProvisioningUpdates

echo "==> Upload complete! Check App Store Connect -> TestFlight in ~5-10 minutes."
