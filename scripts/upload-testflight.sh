#!/usr/bin/env bash
set -euo pipefail

# Archives `AlkemioIOS` and uploads it directly to App Store Connect / TestFlight.
#
# Usage:
#   BUNDLE_ID="io.alkem.messenger" \
#   DEVELOPMENT_TEAM="YOUR_TEAM_ID" \
#   MARKETING_VERSION="0.0.1" \
#   BUILD_NUMBER="1" \
#   ./scripts/upload-testflight.sh

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IOS_DIR="$ROOT_DIR/clients/apple/AlkemioIOS"
XCFRAMEWORK="$ROOT_DIR/clients/apple/Frameworks/alkemio_ffiFFI.xcframework"
BUNDLE_ID="${BUNDLE_ID:-io.alkem.messenger}"
DEVELOPMENT_TEAM="${DEVELOPMENT_TEAM:-}"
MARKETING_VERSION="${MARKETING_VERSION:-0.0.1}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"

if [[ -z "$DEVELOPMENT_TEAM" ]]; then
  echo "error: DEVELOPMENT_TEAM is required (e.g. DEVELOPMENT_TEAM=YOUR_TEAM_ID ./scripts/upload-testflight.sh)." >&2
  exit 1
fi

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "error: upload-testflight.sh requires macOS (Darwin)." >&2
  exit 1
fi

if [[ ! -d "$XCFRAMEWORK/ios-arm64" ]]; then
  echo "==> ios-arm64 slice missing from alkemio_ffiFFI.xcframework; building universal XCFramework..."
  PATH="$HOME/.cargo/bin:$PATH" "$ROOT_DIR/scripts/build-apple-xcframework.sh" --ios
fi

WORK_TMP="$(mktemp -d)"
trap 'rm -rf "$WORK_TMP"' EXIT

ARCHIVE_PATH="$WORK_TMP/AlkemioIOS.xcarchive"
EXPORT_DIR="$WORK_TMP/export"
EXPORT_OPTIONS="$WORK_TMP/ExportOptions.plist"

cat > "$EXPORT_OPTIONS" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>app-store-connect</string>
    <key>destination</key>
    <string>upload</string>
    <key>signingStyle</key>
    <string>automatic</string>
    <key>teamID</key>
    <string>${DEVELOPMENT_TEAM}</string>
    <key>uploadSymbols</key>
    <true/>
    <key>manageAppVersionAndBuildNumber</key>
    <false/>
</dict>
</plist>
EOF

echo "==> Regenerating AlkemioIOS.xcodeproj via XcodeGen..."
cd "$IOS_DIR"
xcodegen generate

echo "==> Archiving AlkemioIOS ($BUNDLE_ID v${MARKETING_VERSION} build ${BUILD_NUMBER})..."
xcodebuild \
  -project AlkemioIOS.xcodeproj \
  -scheme AlkemioIOS \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -archivePath "$ARCHIVE_PATH" \
  DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" \
  PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" \
  MARKETING_VERSION="$MARKETING_VERSION" \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  CODE_SIGN_STYLE=Automatic \
  -allowProvisioningUpdates \
  archive

echo "==> Uploading archive to App Store Connect / TestFlight..."
xcodebuild \
  -exportArchive \
  -archivePath "$ARCHIVE_PATH" \
  -exportPath "$EXPORT_DIR" \
  -exportOptionsPlist "$EXPORT_OPTIONS" \
  -allowProvisioningUpdates

echo "==> Uploaded $BUNDLE_ID v${MARKETING_VERSION} (${BUILD_NUMBER}) to App Store Connect / TestFlight!"
