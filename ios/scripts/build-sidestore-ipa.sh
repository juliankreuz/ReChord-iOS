#!/usr/bin/env bash
set -euo pipefail

# Builds an unsigned Release .ipa of ReChord iOS compatible with SideStore, AltStore,
# Sideloadly, LiveContainer, and TrollStore (uses only 1 App ID, zero paid-only entitlements).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IOS_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
BUILD_DIR="${IOS_DIR}/build"
DERIVED_DIR="${BUILD_DIR}/DerivedData"
PAYLOAD_DIR="${BUILD_DIR}/Payload"
OUTPUT_IPA="${BUILD_DIR}/ReChord-iOS.ipa"

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

echo "==> Building ReChord (Release, arm64 iphoneos, unsigned for sideloading)..."
rm -rf "${PAYLOAD_DIR}" "${OUTPUT_IPA}"
mkdir -p "${PAYLOAD_DIR}"

xcodebuild   -project "${IOS_DIR}/ReChord.xcodeproj"   -scheme ReChord   -configuration Release   -destination 'generic/platform=iOS'   -derivedDataPath "${DERIVED_DIR}"   CODE_SIGNING_ALLOWED=NO   CODE_SIGNING_REQUIRED=NO   CODE_SIGN_IDENTITY=""   ENABLE_DEBUG_DYLIB=NO   build

APP_PATH="${DERIVED_DIR}/Build/Products/Release-iphoneos/ReChord.app"
if [[ ! -d "${APP_PATH}" ]]; then
  echo "ERROR: Expected app bundle not found at ${APP_PATH}" >&2
  exit 1
fi

cp -R "${APP_PATH}" "${PAYLOAD_DIR}/ReChord.app"

# Strip any stale signature or provisioning artifacts so SideStore/AltStore re-signs cleanly.
rm -rf "${PAYLOAD_DIR}/ReChord.app/_CodeSignature"        "${PAYLOAD_DIR}/ReChord.app/embedded.mobileprovision"

echo "==> Running SideStore compatibility checks..."
PLIST="${PAYLOAD_DIR}/ReChord.app/Info.plist"
plutil -lint "${PLIST}" >/dev/null

if [[ -d "${PAYLOAD_DIR}/ReChord.app/PlugIns" ]]; then
  echo "WARNING: PlugIns directory found; extra App Extensions consume free Apple ID slots." >&2
fi

if otool -L "${PAYLOAD_DIR}/ReChord.app/ReChord" | grep -q "debug.dylib"; then
  echo "ERROR: Debug dylib found in Release executable!" >&2
  exit 1
fi

if ! /usr/libexec/PlistBuddy -c "Print :CFBundleIcons" "${PLIST}" >/dev/null 2>&1; then
  echo "ERROR: CFBundleIcons missing from compiled Info.plist!" >&2
  exit 1
fi

echo "==> Packaging ${OUTPUT_IPA}..."
(cd "${BUILD_DIR}" && zip -qr "ReChord-iOS.ipa" Payload)

SIZE="$(du -h "${OUTPUT_IPA}" | awk '{print $1}')"
echo "==> Done! SideStore-ready IPA: ${OUTPUT_IPA} (${SIZE})"
