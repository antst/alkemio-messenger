#!/usr/bin/env bash
set -euo pipefail

# Archives `AlkemioIOS` and/or `AlkemioMac` and uploads directly to App Store Connect / TestFlight.
#
# Usage:
#   BUNDLE_ID="io.alkem.messenger" \
#   DEVELOPMENT_TEAM="YOUR_TEAM_ID" \
#   MARKETING_VERSION="0.0.1" \
#   BUILD_NUMBER="1" \
#   ./scripts/upload-testflight.sh [--ios | --macos | --all]

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IOS_DIR="$ROOT_DIR/clients/apple/AlkemioIOS"
MAC_DIR="$ROOT_DIR/clients/apple/AlkemioMac"
XCFRAMEWORK="$ROOT_DIR/clients/apple/Frameworks/alkemio_ffiFFI.xcframework"
BUNDLE_ID="${BUNDLE_ID:-io.alkem.messenger}"
DEVELOPMENT_TEAM="${DEVELOPMENT_TEAM:-}"
MARKETING_VERSION="${MARKETING_VERSION:-0.0.1}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
UPLOAD_IOS=false
UPLOAD_MACOS=false

for arg in "$@"; do
  case "$arg" in
    --ios) UPLOAD_IOS=true ;;
    --macos) UPLOAD_MACOS=true ;;
    --all) UPLOAD_IOS=true; UPLOAD_MACOS=true ;;
    *)
      echo "error: unknown option '$arg' (supported: --ios, --macos, --all)" >&2
      exit 1
      ;;
  esac
done

if [[ "$UPLOAD_IOS" == "false" && "$UPLOAD_MACOS" == "false" ]]; then
  UPLOAD_IOS=true
fi

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "error: upload-testflight.sh requires macOS (Darwin)." >&2
  exit 1
fi

if [[ -z "$DEVELOPMENT_TEAM" ]]; then
  echo "error: DEVELOPMENT_TEAM is required (e.g. DEVELOPMENT_TEAM=YOUR_TEAM_ID ./scripts/upload-testflight.sh --ios)." >&2
  exit 1
fi

if [[ "$UPLOAD_IOS" == "true" && ! -d "$XCFRAMEWORK/ios-arm64" ]]; then
  echo "==> ios-arm64 slice missing from alkemio_ffiFFI.xcframework; building universal XCFramework..."
  PATH="$HOME/.cargo/bin:$PATH" "$ROOT_DIR/scripts/build-apple-xcframework.sh" --ios
elif [[ "$UPLOAD_MACOS" == "true" && ! -d "$XCFRAMEWORK/macos-arm64_x86_64" ]]; then
  echo "==> macos-arm64_x86_64 slice missing from alkemio_ffiFFI.xcframework; building macOS XCFramework..."
  PATH="$HOME/.cargo/bin:$PATH" "$ROOT_DIR/scripts/build-apple-xcframework.sh" --universal-macos
fi

WORK_TMP="$(mktemp -d)"
trap 'rm -rf "$WORK_TMP"' EXIT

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

archive_and_upload() {
  local platform_label="$1"
  local proj_dir="$2"
  local proj_name="$3"
  local scheme="$4"
  local destination="$5"
  local archive_path="$WORK_TMP/${scheme}.xcarchive"
  local export_dir="$WORK_TMP/export-${scheme}"

  echo "==> [$platform_label] Regenerating ${proj_name}.xcodeproj via XcodeGen..."
  (cd "$proj_dir" && xcodegen generate)

  echo "==> [$platform_label] Archiving ${scheme} ($BUNDLE_ID v${MARKETING_VERSION} build ${BUILD_NUMBER})..."
  xcodebuild \
    -project "$proj_dir/${proj_name}.xcodeproj" \
    -scheme "$scheme" \
    -configuration Release \
    -destination "$destination" \
    -archivePath "$archive_path" \
    DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" \
    PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" \
    MARKETING_VERSION="$MARKETING_VERSION" \
    CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
    CODE_SIGN_STYLE=Automatic \
    -allowProvisioningUpdates \
    archive

  echo "==> [$platform_label] Uploading archive to App Store Connect / TestFlight..."
  xcodebuild \
    -exportArchive \
    -archivePath "$archive_path" \
    -exportPath "$export_dir" \
    -exportOptionsPlist "$EXPORT_OPTIONS" \
    -allowProvisioningUpdates

  echo "==> [$platform_label] Uploaded $BUNDLE_ID v${MARKETING_VERSION} (${BUILD_NUMBER}) to TestFlight!"
}

if [[ "$UPLOAD_IOS" == "true" ]]; then
  archive_and_upload "iOS" "$IOS_DIR" "AlkemioIOS" "AlkemioIOS" "generic/platform=iOS"
fi

if [[ "$UPLOAD_MACOS" == "true" ]]; then
  archive_and_upload "macOS" "$MAC_DIR" "AlkemioMac" "AlkemioMac" "generic/platform=macOS"
fi
