#!/usr/bin/env bash
set -euo pipefail

# Generates `clients/apple/AlkemioIOS/AlkemioIOS.xcodeproj` via XcodeGen and builds
# `AlkemioIOS` for iOS Simulator (default) or a physical iOS/iPadOS device (`--device`).
#
# Usage:
#   ./scripts/build-ios-app.sh               # iOS Simulator build (default)
#   ./scripts/build-ios-app.sh --device      # Signed iOS/iPadOS device archive/build

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IOS_DIR="$ROOT_DIR/clients/apple/AlkemioIOS"
XCFRAMEWORK="$ROOT_DIR/clients/apple/Frameworks/alkemio_ffiFFI.xcframework"
DESTINATION="generic/platform=iOS Simulator"
CODE_SIGN_FLAGS=(CODE_SIGNING_ALLOWED=NO)

for arg in "$@"; do
  case "$arg" in
    --simulator)
      DESTINATION="generic/platform=iOS Simulator"
      CODE_SIGN_FLAGS=(CODE_SIGNING_ALLOWED=NO)
      ;;
    --device)
      DESTINATION="generic/platform=iOS"
      CODE_SIGN_FLAGS=()
      ;;
    *)
      echo "error: unknown option '$arg' (supported: --simulator, --device)" >&2
      exit 1
      ;;
  esac
done

if [[ ! -d "$XCFRAMEWORK/ios-arm64-simulator" ]]; then
  echo "==> iOS slices missing from alkemio_ffiFFI.xcframework; building universal XCFramework..."
  PATH="$HOME/.cargo/bin:$PATH" "$ROOT_DIR/scripts/build-apple-xcframework.sh" --ios
fi

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "error: xcodegen is required (install via 'brew install xcodegen')." >&2
  exit 1
fi

echo "==> Generating AlkemioIOS.xcodeproj via XcodeGen..."
(cd "$IOS_DIR" && xcodegen generate)

echo "==> Building AlkemioIOS for $DESTINATION..."
xcodebuild \
  -project "$IOS_DIR/AlkemioIOS.xcodeproj" \
  -scheme AlkemioIOS \
  -destination "$DESTINATION" \
  ARCHS=arm64 \
  ONLY_ACTIVE_ARCH=YES \
  "${CODE_SIGN_FLAGS[@]}" \
  build

echo "==> AlkemioIOS build succeeded!"
