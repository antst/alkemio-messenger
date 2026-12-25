#!/usr/bin/env bash
set -euo pipefail

# Packages `AlkemioMac` into a signed macOS `.app` bundle (`clients/apple/dist/Alkemio.app`)
# embedding:
# - `AlkemioMac/Sources/Info.plist` (bundle ID `io.alkem.messenger` + custom OAuth URL scheme)
# - `AlkemioMac/Sources/AlkemioMac.entitlements` with `$(AppIdentifierPrefix)` expanded from the
#   embedded provisioning profile (codesign does NOT expand Xcode build variables itself)
# - `PROVISIONING_PROFILE` -> `Contents/embedded.provisionprofile` (required by macOS for
#   Data Protection Keychain `kSecUseDataProtectionKeychain`)
#
# Usage on macOS:
#   CODESIGN_IDENTITY="Apple Development: Your Name (TEAMID)" \
#   PROVISIONING_PROFILE="/path/to/Alkemio_Mac.provisionprofile" \
#   ./scripts/build-macos-app.sh
#
# Optional: set BUNDLE_ID (defaults to `io.alkem.messenger`) to sign with a personal
# Apple Developer team provisioning profile without claiming `io.alkem.messenger` globally.
# The custom OAuth URL scheme (`io.alkem.messenger:/callback`) stays unchanged.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APPLE_DIR="$ROOT_DIR/clients/apple"
APP_BUNDLE="$APPLE_DIR/dist/Alkemio.app"
ENTITLEMENTS_TEMPLATE="$APPLE_DIR/AlkemioMac/Sources/AlkemioMac.entitlements"
SIGN_IDENTITY="${CODESIGN_IDENTITY:-${SIGN_IDENTITY:-}}"
SIGN_KEYCHAIN="${CODESIGN_KEYCHAIN:-}"
PROFILE_PATH="${PROVISIONING_PROFILE:-}"
BUNDLE_ID="${BUNDLE_ID:-io.alkem.messenger}"
MARKETING_VERSION="${MARKETING_VERSION:-}"
BUILD_NUMBER="${BUILD_NUMBER:-}"
DMG_NAME="${DMG_NAME:-}"
DMG_PATH_OVERRIDE="${DMG_PATH:-${DMG_NAME:+$APPLE_DIR/dist/$DMG_NAME}}"
MACOS_UNIVERSAL="${MACOS_UNIVERSAL:-false}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
NOTARY_APPLE_ID="${NOTARY_APPLE_ID:-}"
NOTARY_TEAM_ID="${NOTARY_TEAM_ID:-}"
NOTARY_APP_PASSWORD="${NOTARY_APP_PASSWORD:-}"
CREATE_DMG=false

for arg in "$@"; do
  case "$arg" in
    --release) ;;
    --dmg) CREATE_DMG=true ;;
    --universal) MACOS_UNIVERSAL=true ;;
    --notarize)
      if [[ -z "$NOTARY_PROFILE" && -z "$NOTARY_APPLE_ID" ]]; then
        NOTARY_PROFILE="alkemio-notary"
      fi
      ;;
    *)
      echo "error: unknown option '$arg' (supported: --release, --universal, --notarize, --dmg)" >&2
      exit 1
      ;;
  esac
done

CODESIGN_EXTRA_ARGS=()
if [[ -n "$SIGN_KEYCHAIN" ]]; then
  CODESIGN_EXTRA_ARGS+=(--keychain "$SIGN_KEYCHAIN")
fi

NOTARY_ARGS=()
if [[ -n "$NOTARY_APPLE_ID" && -n "$NOTARY_TEAM_ID" && -n "$NOTARY_APP_PASSWORD" ]]; then
  NOTARY_ARGS=(--apple-id "$NOTARY_APPLE_ID" --team-id "$NOTARY_TEAM_ID" --password "$NOTARY_APP_PASSWORD")
elif [[ -n "$NOTARY_PROFILE" ]]; then
  NOTARY_ARGS=(--keychain-profile "$NOTARY_PROFILE")
fi

if [[ ! "$BUNDLE_ID" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]]; then
  echo "error: invalid BUNDLE_ID '$BUNDLE_ID' (expected reverse-DNS identifier like io.alkem.messenger)" >&2
  exit 1
fi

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

WORK_TMP="$(mktemp -d)"
trap 'rm -rf "$WORK_TMP"' EXIT

PROFILE_PLIST="$WORK_TMP/profile.plist"
RESOLVED_ENTITLEMENTS="$WORK_TMP/AlkemioMac.resolved.entitlements"

echo "==> Decoding provisioning profile and resolving AppIdentifierPrefix..."
security cms -D -i "$PROFILE_PATH" > "$PROFILE_PLIST"
APP_ID_PREFIX="$(/usr/libexec/PlistBuddy -c "Print :ApplicationIdentifierPrefix:0" "$PROFILE_PLIST")"
if [[ -z "$APP_ID_PREFIX" ]]; then
  echo "error: failed to resolve ApplicationIdentifierPrefix from $PROFILE_PATH" >&2
  exit 1
fi
if [[ "$APP_ID_PREFIX" != *. ]]; then
  APP_ID_PREFIX="${APP_ID_PREFIX}."
fi
EXPECTED_ACCESS_GROUP="${APP_ID_PREFIX}${BUNDLE_ID}"

matches_profile_entitlement() {
  local expected="$1"
  local pattern="$2"
  if [[ "$pattern" == *\* ]]; then
    local prefix="${pattern%\*}"
    [[ "$expected" == "${prefix}"* ]]
  else
    [[ "$expected" == "$pattern" ]]
  fi
}

# Pre-flight validate that the provisioning profile explicitly declares and authorizes
# `BUNDLE_ID` (exact match or Apple wildcard prefix like `${APP_ID_PREFIX}*` /
# `${APP_ID_PREFIX}io.alkem.*`) for both Application Identifier and Keychain Access Groups
# before running `swift build`.
PROFILE_APP_ID="$(/usr/libexec/PlistBuddy -c "Print :Entitlements:com.apple.application-identifier" "$PROFILE_PLIST" 2>/dev/null || true)"
if [[ -z "$PROFILE_APP_ID" ]]; then
  echo "error: provisioning profile $PROFILE_PATH is missing Entitlements:com.apple.application-identifier." >&2
  exit 1
fi
if ! matches_profile_entitlement "$EXPECTED_ACCESS_GROUP" "$PROFILE_APP_ID"; then
  echo "error: provisioning profile com.apple.application-identifier ('$PROFILE_APP_ID') does not authorize BUNDLE_ID='$BUNDLE_ID' (expected '$EXPECTED_ACCESS_GROUP')." >&2
  exit 1
fi
PROFILE_KEYCHAIN_GROUPS="$(/usr/libexec/PlistBuddy -c "Print :Entitlements:keychain-access-groups" "$PROFILE_PLIST" 2>/dev/null || true)"
if [[ -z "$PROFILE_KEYCHAIN_GROUPS" ]]; then
  echo "error: provisioning profile $PROFILE_PATH is missing Entitlements:keychain-access-groups." >&2
  exit 1
fi
KC_AUTHORIZED=false
while IFS= read -r line; do
  entry="$(echo "$line" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
  if [[ -z "$entry" || "$entry" == "Array {" || "$entry" == "}" ]]; then
    continue
  fi
  if matches_profile_entitlement "$EXPECTED_ACCESS_GROUP" "$entry"; then
    KC_AUTHORIZED=true
    break
  fi
done <<<"$PROFILE_KEYCHAIN_GROUPS"
if [[ "$KC_AUTHORIZED" != "true" ]]; then
  echo "error: provisioning profile keychain-access-groups does not authorize '$EXPECTED_ACCESS_GROUP'." >&2
  exit 1
fi

sed \
  -e "s|\$(AppIdentifierPrefix)|${APP_ID_PREFIX}|g" \
  -e "s|io\.alkem\.messenger|${BUNDLE_ID}|g" \
  "$ENTITLEMENTS_TEMPLATE" > "$RESOLVED_ENTITLEMENTS"
if grep -q '\$(' "$RESOLVED_ENTITLEMENTS"; then
  echo "error: unexpanded placeholder remains in resolved entitlements: $RESOLVED_ENTITLEMENTS" >&2
  exit 1
fi
plutil -lint "$RESOLVED_ENTITLEMENTS" >/dev/null

if [[ ! -d "$APPLE_DIR/Frameworks/alkemio_ffiFFI.xcframework" ]]; then
  echo "==> alkemio_ffiFFI.xcframework not found; running build-apple-xcframework.sh first..."
  "$ROOT_DIR/scripts/build-apple-xcframework.sh"
fi

echo "==> Building AlkemioMac release binary..."
cd "$APPLE_DIR"
if [[ "$MACOS_UNIVERSAL" == "true" ]]; then
  echo "==> Universal macOS build enabled (arm64 + x86_64 via separate SwiftPM builds + lipo)..."
  swift build -c release --arch arm64 --product AlkemioMac
  BIN_DIR_ARM64="$(swift build -c release --arch arm64 --show-bin-path)"
  swift build -c release --arch x86_64 --product AlkemioMac
  BIN_DIR_X86_64="$(swift build -c release --arch x86_64 --show-bin-path)"
  BIN_DIR="$BIN_DIR_ARM64"
  BIN_PATH="$WORK_TMP/AlkemioMac-universal"
  lipo -create "$BIN_DIR_ARM64/AlkemioMac" "$BIN_DIR_X86_64/AlkemioMac" -output "$BIN_PATH"
  lipo -info "$BIN_PATH"
else
  swift build -c release --product AlkemioMac
  BIN_DIR="$(swift build -c release --show-bin-path)"
  BIN_PATH="$BIN_DIR/AlkemioMac"
fi
RESOURCE_BUNDLE="$BIN_DIR/AlkemioApple_AlkemioAppleKit.bundle"
if [[ ! -d "$RESOURCE_BUNDLE" ]]; then
  echo "error: SwiftPM resource bundle not found at $RESOURCE_BUNDLE" >&2
  exit 1
fi

BRAND_ICON_SRC="$APPLE_DIR/AlkemioAppleKit/Sources/AlkemioAppleKit/Resources/alkemio-icon-512.png"
if [[ ! -f "$BRAND_ICON_SRC" ]]; then
  echo "error: Alkemio brand icon not found at $BRAND_ICON_SRC" >&2
  exit 1
fi

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources" "$APP_BUNDLE/Contents/Frameworks"
cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/AlkemioMac"
cp -R "$RESOURCE_BUNDLE" "$APP_BUNDLE/Contents/Resources/"
cp "$APPLE_DIR/AlkemioMac/Sources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$APP_BUNDLE/Contents/Info.plist"
if [[ -n "$MARKETING_VERSION" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $MARKETING_VERSION" "$APP_BUNDLE/Contents/Info.plist"
fi
if [[ -n "$BUILD_NUMBER" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP_BUNDLE/Contents/Info.plist"
fi
plutil -lint "$APP_BUNDLE/Contents/Info.plist" >/dev/null
cp "$PROFILE_PATH" "$APP_BUNDLE/Contents/embedded.provisionprofile"
printf 'APPL????' > "$APP_BUNDLE/Contents/PkgInfo"

# Embed any dynamic frameworks produced alongside the SwiftPM release binary
# (e.g., LiveKitWebRTC.framework, RustLiveKitFFI.framework) and add
# `@executable_path/../Frameworks` to the executable's LC_RPATH.
shopt -s nullglob
EMBEDDED_FRAMEWORKS=("$BIN_DIR"/*.framework)
shopt -u nullglob
if [[ "${#EMBEDDED_FRAMEWORKS[@]}" -gt 0 ]]; then
  echo "==> Embedding ${#EMBEDDED_FRAMEWORKS[@]} dynamic framework(s) into Contents/Frameworks..."
  for fw in "${EMBEDDED_FRAMEWORKS[@]}"; do
    cp -R "$fw" "$APP_BUNDLE/Contents/Frameworks/"
  done
  if ! otool -l "$APP_BUNDLE/Contents/MacOS/AlkemioMac" | grep -Fq "@executable_path/../Frameworks"; then
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP_BUNDLE/Contents/MacOS/AlkemioMac"
  fi
fi

# Verify every `@rpath/*.framework` linked by the main binary is embedded in Contents/Frameworks.
while IFS= read -r rpath_dep; do
  fw_name="$(echo "$rpath_dep" | sed -E 's|.*@rpath/([^/]+\.framework)/.*|\1|')"
  if [[ ! -d "$APP_BUNDLE/Contents/Frameworks/$fw_name" ]]; then
    echo "error: linked @rpath framework '$fw_name' is missing from $APP_BUNDLE/Contents/Frameworks" >&2
    exit 1
  fi
done < <(otool -L "$APP_BUNDLE/Contents/MacOS/AlkemioMac" | grep '@rpath/.*\.framework/' || true)

echo "==> Generating AppIcon.icns and compiled Assets.car from official Alkemio icon..."
ICONSET_DIR="$WORK_TMP/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"
for size in 16 32 128 256 512; do
  sips -s format png -z "$size" "$size" "$BRAND_ICON_SRC" --out "$ICONSET_DIR/icon_${size}x${size}.png" >/dev/null
  size2x=$((size * 2))
  sips -s format png -z "$size2x" "$size2x" "$BRAND_ICON_SRC" --out "$ICONSET_DIR/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET_DIR" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

# Compile Assets.car (`CFBundleIconName = AppIcon`) so macOS System Settings -> Notifications
# and Notification Center banners display the real Alkemio icon instead of a generic wireframe.
if xcrun --find actool >/dev/null 2>&1; then
  XCASSETS_DIR="$WORK_TMP/Assets.xcassets"
  APPICONSET_DIR="$XCASSETS_DIR/AppIcon.appiconset"
  mkdir -p "$APPICONSET_DIR"
  cp "$ICONSET_DIR"/*.png "$APPICONSET_DIR/"
  cat > "$XCASSETS_DIR/Contents.json" <<'JSON'
{
  "info": { "author": "xcode", "version": 1 }
}
JSON
  cat > "$APPICONSET_DIR/Contents.json" <<'JSON'
{
  "images": [
    { "filename": "icon_16x16.png", "idiom": "mac", "scale": "1x", "size": "16x16" },
    { "filename": "icon_16x16@2x.png", "idiom": "mac", "scale": "2x", "size": "16x16" },
    { "filename": "icon_32x32.png", "idiom": "mac", "scale": "1x", "size": "32x32" },
    { "filename": "icon_32x32@2x.png", "idiom": "mac", "scale": "2x", "size": "32x32" },
    { "filename": "icon_128x128.png", "idiom": "mac", "scale": "1x", "size": "128x128" },
    { "filename": "icon_128x128@2x.png", "idiom": "mac", "scale": "2x", "size": "128x128" },
    { "filename": "icon_256x256.png", "idiom": "mac", "scale": "1x", "size": "256x256" },
    { "filename": "icon_256x256@2x.png", "idiom": "mac", "scale": "2x", "size": "256x256" },
    { "filename": "icon_512x512.png", "idiom": "mac", "scale": "1x", "size": "512x512" },
    { "filename": "icon_512x512@2x.png", "idiom": "mac", "scale": "2x", "size": "512x512" }
  ],
  "info": { "author": "xcode", "version": 1 }
}
JSON
  xcrun actool \
    --compile "$APP_BUNDLE/Contents/Resources" \
    --platform macosx \
    --minimum-deployment-target 14.0 \
    --app-icon AppIcon \
    --output-partial-info-plist "$WORK_TMP/assetcatalog_info.plist" \
    "$XCASSETS_DIR" >/dev/null
fi

echo "==> Signing embedded frameworks and $APP_BUNDLE (inside-out, without --deep)..."
shopt -s nullglob
for fw in "$APP_BUNDLE/Contents/Frameworks"/*.framework; do
  # Sign embedded frameworks WITHOUT app entitlements so Hardened Runtime / AMFI
  # never rejects dynamic libraries carrying application-only entitlements.
  codesign --force --timestamp --options runtime ${CODESIGN_EXTRA_ARGS[@]+"${CODESIGN_EXTRA_ARGS[@]}"} --sign "$SIGN_IDENTITY" "$fw"
done
shopt -u nullglob
codesign --force --timestamp --options runtime ${CODESIGN_EXTRA_ARGS[@]+"${CODESIGN_EXTRA_ARGS[@]}"} \
  --entitlements "$RESOLVED_ENTITLEMENTS" \
  --sign "$SIGN_IDENTITY" \
  "$APP_BUNDLE"

echo "==> Verifying signed bundle, framework entitlements, and keychain-access-groups..."
codesign --verify --deep --strict "$APP_BUNDLE"
shopt -s nullglob
for fw in "$APP_BUNDLE/Contents/Frameworks"/*.framework; do
  if codesign -d --entitlements :- "$fw" 2>/dev/null | grep -Eq "keychain-access-groups|application-identifier"; then
    echo "error: embedded framework unexpectedly carries app entitlements: $fw" >&2
    exit 1
  fi
done
shopt -u nullglob
if ! codesign -d --entitlements :- "$APP_BUNDLE" 2>/dev/null | grep -Fq "$EXPECTED_ACCESS_GROUP"; then
  echo "error: signed bundle does not contain expected keychain-access-groups entry: $EXPECTED_ACCESS_GROUP" >&2
  exit 1
fi

if [[ "${#NOTARY_ARGS[@]}" -gt 0 ]]; then
  NOTARY_ZIP="$WORK_TMP/Alkemio-notary.zip"
  echo "==> Submitting $APP_BUNDLE to Apple notarization..."
  ditto -c -k --keepParent "$APP_BUNDLE" "$NOTARY_ZIP"
  xcrun notarytool submit "$NOTARY_ZIP" "${NOTARY_ARGS[@]}" --wait
  echo "==> Stapling notarization ticket to $APP_BUNDLE..."
  xcrun stapler staple "$APP_BUNDLE"
  xcrun stapler validate "$APP_BUNDLE"
  spctl -a -vvv -t exec "$APP_BUNDLE"
fi

if [[ "$CREATE_DMG" == "true" ]]; then
  DMG_PATH="${DMG_PATH_OVERRIDE:-$APPLE_DIR/dist/Alkemio.dmg}"
  mkdir -p "$(dirname "$DMG_PATH")"
  DMG_STAGE="$WORK_TMP/dmg-stage"
  mkdir -p "$DMG_STAGE"
  cp -R "$APP_BUNDLE" "$DMG_STAGE/"
  ln -s /Applications "$DMG_STAGE/Applications"
  rm -f "$DMG_PATH"
  echo "==> Creating $DMG_PATH..."
  hdiutil create -volname "Alkemio Messenger" -srcfolder "$DMG_STAGE" -ov -format UDZO "$DMG_PATH" >/dev/null
  codesign --force --timestamp ${CODESIGN_EXTRA_ARGS[@]+"${CODESIGN_EXTRA_ARGS[@]}"} --sign "$SIGN_IDENTITY" "$DMG_PATH"
  if [[ "${#NOTARY_ARGS[@]}" -gt 0 ]]; then
    echo "==> Notarizing and stapling $DMG_PATH..."
    xcrun notarytool submit "$DMG_PATH" "${NOTARY_ARGS[@]}" --wait
    xcrun stapler staple "$DMG_PATH"
    xcrun stapler validate "$DMG_PATH"
  fi
  echo "==> Distributable DMG ready: $DMG_PATH"
fi

echo "==> Packaged and signed! Launch with: open \"$APP_BUNDLE\""
