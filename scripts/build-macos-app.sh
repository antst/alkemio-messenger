#!/usr/bin/env bash
set -euo pipefail

# Packages `AmsgMac` into a proper macOS `.app` bundle (`clients/apple/dist/Alkemio Messenger.app`)
# embedding `AmsgMac/Sources/Info.plist` (bundle ID `io.alkem.messenger` and custom OAuth URL
# scheme `io.alkem.messenger:/callback`) and signing it so macOS Launch Services,
# `ASWebAuthenticationSession`, and the Data Protection Keychain work as designed.
#
# Usage (on macOS after `./scripts/build-apple-xcframework.sh`):
#   ./scripts/build-macos-app.sh
#   CODESIGN_IDENTITY="Apple Development: ..." ./scripts/build-macos-app.sh

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APPLE_DIR="$ROOT_DIR/clients/apple"
APP_BUNDLE="$APPLE_DIR/dist/Alkemio Messenger.app"
SIGN_IDENTITY="${CODESIGN_IDENTITY:--}"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "error: build-macos-app.sh requires macOS (Darwin)." >&2
  exit 1
fi

if [[ ! -d "$APPLE_DIR/Frameworks/amsg_ffiFFI.xcframework" ]]; then
  echo "==> amsg_ffiFFI.xcframework not found; running build-apple-xcframework.sh first..."
  "$ROOT_DIR/scripts/build-apple-xcframework.sh"
fi

echo "==> Building AmsgMac release binary..."
cd "$APPLE_DIR"
swift build -c release --product AmsgMac
BIN_PATH="$(swift build -c release --show-bin-path)/AmsgMac"

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/AmsgMac"
cp "$APPLE_DIR/AmsgMac/Sources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
printf 'APPL????' > "$APP_BUNDLE/Contents/PkgInfo"

echo "==> Signing $APP_BUNDLE (identity: $SIGN_IDENTITY)..."
codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_BUNDLE"

echo "==> Packaged! Launch with: open \"$APP_BUNDLE\""
