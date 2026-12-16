#!/usr/bin/env bash
set -euo pipefail

# Packages `AmsgMac` into a signed macOS `.app` bundle (`clients/apple/dist/Alkemio Messenger.app`)
# embedding:
# - `AmsgMac/Sources/Info.plist` (bundle ID `io.alkem.messenger` + custom OAuth URL scheme)
# - `AmsgMac/Sources/AmsgMac.entitlements` (`keychain-access-groups` for Data Protection Keychain)
# - `PROVISIONING_PROFILE` -> `Contents/embedded.provisionprofile` (required by macOS for
#   Data Protection Keychain `kSecUseDataProtectionKeychain`)
#
# Usage on macOS:
#   CODESIGN_IDENTITY="Apple Development: Your Name (TEAMID)" \
#   PROVISIONING_PROFILE="/path/to/Alkemio_Messenger_Mac.provisionprofile" \
#   ./scripts/build-macos-app.sh

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APPLE_DIR="$ROOT_DIR/clients/apple"
APP_BUNDLE="$APPLE_DIR/dist/Alkemio Messenger.app"
ENTITLEMENTS_PLIST="$APPLE_DIR/AmsgMac/Sources/AmsgMac.entitlements"
SIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
PROFILE_PATH="${PROVISIONING_PROFILE:-}"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "error: build-macos-app.sh requires macOS (Darwin)." >&2
  exit 1
fi

if [[ -z "$SIGN_IDENTITY" || "$SIGN_IDENTITY" == "-" || -z "$PROFILE_PATH" ]]; then
  echo "error: macOS Data Protection Keychain requires a real signing identity and provisioning profile." >&2
  echo "Set CODESIGN_IDENTITY (e.g. 'Apple Development: ...') and PROVISIONING_PROFILE=/path/to/profile.provisionprofile." >&2
  exit 1
fi

if [[ ! -f "$PROFILE_PATH" ]]; then
  echo "error: provisioning profile not found: $PROFILE_PATH" >&2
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
cp "$PROFILE_PATH" "$APP_BUNDLE/Contents/embedded.provisionprofile"
printf 'APPL????' > "$APP_BUNDLE/Contents/PkgInfo"

echo "==> Signing $APP_BUNDLE with entitlements (identity: $SIGN_IDENTITY)..."
codesign --force --deep --options runtime \
  --entitlements "$ENTITLEMENTS_PLIST" \
  --sign "$SIGN_IDENTITY" \
  "$APP_BUNDLE"

echo "==> Packaged and signed! Launch with: open \"$APP_BUNDLE\""
