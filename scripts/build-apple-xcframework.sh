#!/usr/bin/env bash
set -euo pipefail

# Builds `alkemio-ffi` static libraries for macOS (and optionally iOS), generates Swift
# UniFFI bindings, and packages `clients/apple/Frameworks/alkemio_ffiFFI.xcframework`
# (matching the `alkemio_ffiFFI` C module declared in `alkemio_ffiFFI.modulemap` and imported
# by `alkemio_ffi.swift`).
#
# Run on macOS with Xcode command line tools installed:
#   ./scripts/build-apple-xcframework.sh                  # macOS arm64 + x86_64 (universal)
#   ./scripts/build-apple-xcframework.sh --macos-only     # same as default (macOS arm64 + x86_64)
#   ./scripts/build-apple-xcframework.sh --universal-macos # same as default (macOS arm64 + x86_64)
#   ./scripts/build-apple-xcframework.sh --ios-sim-only   # fast CI: macOS arm64 + iOS Simulator arm64
#   ./scripts/build-apple-xcframework.sh --ios            # macOS universal + iOS device + iOS simulator

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APPLE_DIR="$ROOT_DIR/clients/apple"
GEN_DIR="$APPLE_DIR/Generated"
SWIFT_SRC_DIR="$APPLE_DIR/AlkemioAppleKit/Sources/AlkemioFFI"
XCFRAMEWORK_OUT="$APPLE_DIR/Frameworks/alkemio_ffiFFI.xcframework"
HEADERS_STAGE="$ROOT_DIR/target/apple-headers"
BUILD_MACOS_X86_64=true
BUILD_IOS_DEVICE=false
BUILD_IOS_SIM=false

# Match SwiftPM platform minimums in `clients/apple/Package.swift` so Rust/C staticlibs
# link cleanly without macOS/iOS deployment-target mismatch warnings.
export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-14.0}"
export IPHONEOS_DEPLOYMENT_TARGET="${IPHONEOS_DEPLOYMENT_TARGET:-17.0}"

for arg in "$@"; do
  case "$arg" in
    --macos-only|--universal-macos)
      BUILD_MACOS_X86_64=true
      BUILD_IOS_DEVICE=false
      BUILD_IOS_SIM=false
      ;;
    --ios-sim-only)
      BUILD_MACOS_X86_64=false
      BUILD_IOS_DEVICE=false
      BUILD_IOS_SIM=true
      ;;
    --ios)
      BUILD_MACOS_X86_64=true
      BUILD_IOS_DEVICE=true
      BUILD_IOS_SIM=true
      ;;
    *) echo "Unknown argument: $arg" >&2; exit 1 ;;
  esac
done

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "error: build-apple-xcframework.sh requires macOS (Darwin) with Xcode/lipo/xcodebuild." >&2
  exit 1
fi

cd "$ROOT_DIR"

if [[ "$BUILD_MACOS_X86_64" == "true" ]]; then
  echo "==> Building alkemio-ffi for macOS (aarch64 + x86_64, MACOSX_DEPLOYMENT_TARGET=$MACOSX_DEPLOYMENT_TARGET)..."
  cargo build --release -p alkemio-ffi --target aarch64-apple-darwin
  cargo build --release -p alkemio-ffi --target x86_64-apple-darwin

  mkdir -p "$ROOT_DIR/target/apple-universal-macos"
  lipo -create \
    "$ROOT_DIR/target/aarch64-apple-darwin/release/libalkemio_ffi.a" \
    "$ROOT_DIR/target/x86_64-apple-darwin/release/libalkemio_ffi.a" \
    -output "$ROOT_DIR/target/apple-universal-macos/libalkemio_ffi.a"
  MACOS_STATIC_LIB="$ROOT_DIR/target/apple-universal-macos/libalkemio_ffi.a"
else
  echo "==> Building alkemio-ffi for macOS (aarch64 only, MACOSX_DEPLOYMENT_TARGET=$MACOSX_DEPLOYMENT_TARGET)..."
  cargo build --release -p alkemio-ffi --target aarch64-apple-darwin
  MACOS_STATIC_LIB="$ROOT_DIR/target/aarch64-apple-darwin/release/libalkemio_ffi.a"
fi

echo "==> Generating Swift UniFFI bindings..."
mkdir -p "$GEN_DIR" "$SWIFT_SRC_DIR"
cargo run -p alkemio-ffi --bin uniffi-bindgen -- generate \
  --library "$ROOT_DIR/target/aarch64-apple-darwin/release/libalkemio_ffi.dylib" \
  --language swift \
  --out-dir "$GEN_DIR"

cp "$GEN_DIR/alkemio_ffi.swift" "$SWIFT_SRC_DIR/alkemio_ffi.swift"

rm -rf "$HEADERS_STAGE"
mkdir -p "$HEADERS_STAGE"
cp "$GEN_DIR/alkemio_ffiFFI.h" "$HEADERS_STAGE/alkemio_ffiFFI.h"
cp "$GEN_DIR/alkemio_ffiFFI.modulemap" "$HEADERS_STAGE/module.modulemap"

XC_ARGS=(
  -library "$MACOS_STATIC_LIB"
  -headers "$HEADERS_STAGE"
)

if [[ "$BUILD_IOS_DEVICE" == "true" ]]; then
  echo "==> Building alkemio-ffi for iOS device (IPHONEOS_DEPLOYMENT_TARGET=$IPHONEOS_DEPLOYMENT_TARGET)..."
  cargo build --release -p alkemio-ffi --target aarch64-apple-ios
  XC_ARGS+=(
    -library "$ROOT_DIR/target/aarch64-apple-ios/release/libalkemio_ffi.a"
    -headers "$HEADERS_STAGE"
  )
fi

if [[ "$BUILD_IOS_SIM" == "true" ]]; then
  echo "==> Building alkemio-ffi for iOS simulator (IPHONEOS_DEPLOYMENT_TARGET=$IPHONEOS_DEPLOYMENT_TARGET)..."
  cargo build --release -p alkemio-ffi --target aarch64-apple-ios-sim
  XC_ARGS+=(
    -library "$ROOT_DIR/target/aarch64-apple-ios-sim/release/libalkemio_ffi.a"
    -headers "$HEADERS_STAGE"
  )
fi

echo "==> Packaging $XCFRAMEWORK_OUT..."
rm -rf "$XCFRAMEWORK_OUT"
mkdir -p "$(dirname "$XCFRAMEWORK_OUT")"
xcodebuild -create-xcframework "${XC_ARGS[@]}" -output "$XCFRAMEWORK_OUT"

echo "==> Done! Next run ./scripts/build-macos-app.sh to package Alkemio.app"
