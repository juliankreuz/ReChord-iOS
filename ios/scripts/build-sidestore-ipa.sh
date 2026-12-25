#!/usr/bin/env bash
set -euo pipefail

# Builds an unsigned Release .ipa of ReChord iOS compatible with SideStore, AltStore,
# Sideloadly, LiveContainer, and TrollStore (uses only 1 App ID, zero paid-only entitlements).
#
# Usage:
#   ./ios/scripts/build-sidestore-ipa.sh [--channel prod|preview] [--build-number <N>] [--output <path>]
#
# Examples:
#   ./ios/scripts/build-sidestore-ipa.sh
#   ./ios/scripts/build-sidestore-ipa.sh --channel preview --build-number 42

CHANNEL="prod"
BUILD_NUMBER=""
CUSTOM_OUTPUT=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --channel)
      [[ $# -ge 2 ]] || { echo "ERROR: --channel requires an argument (prod|preview)" >&2; exit 1; }
      CHANNEL="$2"
      shift 2
      ;;
    --build-number)
      [[ $# -ge 2 ]] || { echo "ERROR: --build-number requires a positive integer" >&2; exit 1; }
      BUILD_NUMBER="$2"
      shift 2
      ;;
    --output)
      [[ $# -ge 2 ]] || { echo "ERROR: --output requires a file path" >&2; exit 1; }
      CUSTOM_OUTPUT="$2"
      shift 2
      ;;
    -h|--help)
      echo "Usage: $0 [--channel prod|preview] [--build-number <N>] [--output <path>]"
      exit 0
      ;;
    *)
      echo "ERROR: Unknown argument '$1'" >&2
      exit 1
      ;;
  esac
done

case "${CHANNEL}" in
  prod)
    BUNDLE_ID="com.music.rechord"
    INFO_PLIST_REL="App/Info.plist"
    APP_ICON_NAME="AppIcon"
    EXPECTED_DISPLAY_NAME="ReChord"
    DEFAULT_IPA_NAME="ReChord-iOS.ipa"
    EXTRA_SWIFT_CONDITIONS=""
    ;;
  preview)
    BUNDLE_ID="com.rechord.preview"
    INFO_PLIST_REL="App/Info-Preview.plist"
    APP_ICON_NAME="AppIconPreview"
    EXPECTED_DISPLAY_NAME="ReChord Preview"
    DEFAULT_IPA_NAME="ReChord-Preview-iOS.ipa"
    EXTRA_SWIFT_CONDITIONS="RECHORD_PREVIEW"
    ;;
  *)
    echo "ERROR: Unsupported --channel '${CHANNEL}'. Expected 'prod' or 'preview'." >&2
    exit 1
    ;;
esac

if [[ -n "${BUILD_NUMBER}" && ! "${BUILD_NUMBER}" =~ ^[0-9]+$ ]]; then
  echo "ERROR: --build-number must be a positive integer (got '${BUILD_NUMBER}')." >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IOS_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
BUILD_DIR="${IOS_DIR}/build"
DERIVED_DIR="${BUILD_DIR}/DerivedData-${CHANNEL}"
STAGE_DIR="${BUILD_DIR}/stage-${CHANNEL}"
PAYLOAD_DIR="${STAGE_DIR}/Payload"

RAW_OUTPUT="${CUSTOM_OUTPUT:-${BUILD_DIR}/${DEFAULT_IPA_NAME}}"
mkdir -p "$(dirname "${RAW_OUTPUT}")"
OUTPUT_IPA="$(cd "$(dirname "${RAW_OUTPUT}")" && pwd)/$(basename "${RAW_OUTPUT}")"

if [[ -z "${DEVELOPER_DIR:-}" ]]; then
  SELECTED_DEV_DIR="$(xcode-select -p 2>/dev/null || true)"
  if [[ -n "${SELECTED_DEV_DIR}" && "${SELECTED_DEV_DIR}" == *.app/Contents/Developer && -d "${SELECTED_DEV_DIR}" ]]; then
    export DEVELOPER_DIR="${SELECTED_DEV_DIR}"
  else
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
  fi
fi

echo "==> Building ReChord [channel=${CHANNEL}, bundleId=${BUNDLE_ID}] (Release, arm64 iphoneos, unsigned for sideloading)..."
rm -rf "${STAGE_DIR}" "${OUTPUT_IPA}"
mkdir -p "${PAYLOAD_DIR}"

XCODEBUILD_ARGS=(
  -project "${IOS_DIR}/ReChord.xcodeproj"
  -scheme ReChord
  -configuration Release
  -destination 'generic/platform=iOS'
  -derivedDataPath "${DERIVED_DIR}"
  CODE_SIGNING_ALLOWED=NO
  CODE_SIGNING_REQUIRED=NO
  CODE_SIGN_IDENTITY=""
  ENABLE_DEBUG_DYLIB=NO
  PRODUCT_BUNDLE_IDENTIFIER="${BUNDLE_ID}"
  INFOPLIST_FILE="${INFO_PLIST_REL}"
  ASSETCATALOG_COMPILER_APPICON_NAME="${APP_ICON_NAME}"
)

if [[ -n "${BUILD_NUMBER}" ]]; then
  XCODEBUILD_ARGS+=(CURRENT_PROJECT_VERSION="${BUILD_NUMBER}")
fi
if [[ -n "${EXTRA_SWIFT_CONDITIONS}" ]]; then
  XCODEBUILD_ARGS+=(SWIFT_ACTIVE_COMPILATION_CONDITIONS="${EXTRA_SWIFT_CONDITIONS}")
fi

xcodebuild "${XCODEBUILD_ARGS[@]}" build

APP_PATH="${DERIVED_DIR}/Build/Products/Release-iphoneos/ReChord.app"
if [[ ! -d "${APP_PATH}" ]]; then
  echo "ERROR: Expected app bundle not found at ${APP_PATH}" >&2
  exit 1
fi

cp -R "${APP_PATH}" "${PAYLOAD_DIR}/ReChord.app"

# Strip any stale signature or provisioning artifacts so SideStore/AltStore re-signs cleanly.
rm -rf "${PAYLOAD_DIR}/ReChord.app/_CodeSignature" \
       "${PAYLOAD_DIR}/ReChord.app/embedded.mobileprovision"

echo "==> Running SideStore compatibility & channel checks..."
PLIST="${PAYLOAD_DIR}/ReChord.app/Info.plist"
plutil -lint "${PLIST}" >/dev/null

ACTUAL_BUNDLE_ID="$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "${PLIST}")"
ACTUAL_DISPLAY_NAME="$(/usr/libexec/PlistBuddy -c "Print :CFBundleDisplayName" "${PLIST}")"
ACTUAL_CHANNEL="$(/usr/libexec/PlistBuddy -c "Print :RECHORD_BUILD_CHANNEL" "${PLIST}")"

if [[ "${ACTUAL_BUNDLE_ID}" != "${BUNDLE_ID}" ]]; then
  echo "ERROR: Expected CFBundleIdentifier '${BUNDLE_ID}', got '${ACTUAL_BUNDLE_ID}'" >&2
  exit 1
fi
if [[ "${ACTUAL_DISPLAY_NAME}" != "${EXPECTED_DISPLAY_NAME}" ]]; then
  echo "ERROR: Expected CFBundleDisplayName '${EXPECTED_DISPLAY_NAME}', got '${ACTUAL_DISPLAY_NAME}'" >&2
  exit 1
fi
if [[ "${ACTUAL_CHANNEL}" != "${CHANNEL}" ]]; then
  echo "ERROR: Expected RECHORD_BUILD_CHANNEL '${CHANNEL}', got '${ACTUAL_CHANNEL}'" >&2
  exit 1
fi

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
(cd "${STAGE_DIR}" && zip -qr "${OUTPUT_IPA}" Payload)

SIZE="$(du -h "${OUTPUT_IPA}" | awk '{print $1}')"
echo "==> Done! SideStore-ready IPA (${CHANNEL}): ${OUTPUT_IPA} (${SIZE})"
