#!/usr/bin/env bash
set -euo pipefail

# Builds `amsg-ffi` static libraries for macOS (and optionally iOS), generates Swift
# UniFFI bindings, and packages `clients/apple/Frameworks/amsg_ffiFFI.xcframework`
# (matching the `amsg_ffiFFI` C module declared in `amsg_ffiFFI.modulemap` and imported
# by `amsg_ffi.swift`).
#
# Run on macOS with Xcode command line tools installed:
#   ./scripts/build-apple-xcframework.sh           # macOS arm64 + x86_64
#   ./scripts/build-apple-xcframework.sh --ios     # macOS + iOS device + iOS simulator

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APPLE_DIR="$ROOT_DIR/clients/apple"
GEN_DIR="$APPLE_DIR/Generated"
SWIFT_SRC_DIR="$APPLE_DIR/AmsgAppleKit/Sources/AmsgFFI"
XCFRAMEWORK_OUT="$APPLE_DIR/Frameworks/amsg_ffiFFI.xcframework"
HEADERS_STAGE="$ROOT_DIR/target/apple-headers"
BUILD_IOS=false

for arg in "$@"; do
  case "$arg" in
    --ios) BUILD_IOS=true ;;
    *) echo "Unknown argument: $arg" >&2; exit 1 ;;
  esac
done

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "error: build-apple-xcframework.sh requires macOS (Darwin) with Xcode/lipo/xcodebuild." >&2
  exit 1
fi

cd "$ROOT_DIR"

echo "==> Building amsg-ffi for macOS (aarch64 + x86_64)..."
cargo build --release -p amsg-ffi --target aarch64-apple-darwin
cargo build --release -p amsg-ffi --target x86_64-apple-darwin

mkdir -p "$ROOT_DIR/target/apple-universal-macos"
lipo -create \
  "$ROOT_DIR/target/aarch64-apple-darwin/release/libamsg_ffi.a" \
  "$ROOT_DIR/target/x86_64-apple-darwin/release/libamsg_ffi.a" \
  -output "$ROOT_DIR/target/apple-universal-macos/libamsg_ffi.a"

echo "==> Generating Swift UniFFI bindings..."
mkdir -p "$GEN_DIR" "$SWIFT_SRC_DIR"
cargo run -p amsg-ffi --bin uniffi-bindgen -- generate \
  --library "$ROOT_DIR/target/aarch64-apple-darwin/release/libamsg_ffi.dylib" \
  --language swift \
  --out-dir "$GEN_DIR"

cp "$GEN_DIR/amsg_ffi.swift" "$SWIFT_SRC_DIR/amsg_ffi.swift"

rm -rf "$HEADERS_STAGE"
mkdir -p "$HEADERS_STAGE"
cp "$GEN_DIR/amsg_ffiFFI.h" "$HEADERS_STAGE/amsg_ffiFFI.h"
cp "$GEN_DIR/amsg_ffiFFI.modulemap" "$HEADERS_STAGE/module.modulemap"

XC_ARGS=(
  -library "$ROOT_DIR/target/apple-universal-macos/libamsg_ffi.a"
  -headers "$HEADERS_STAGE"
)

if [[ "$BUILD_IOS" == "true" ]]; then
  echo "==> Building amsg-ffi for iOS device + simulator..."
  cargo build --release -p amsg-ffi --target aarch64-apple-ios
  cargo build --release -p amsg-ffi --target aarch64-apple-ios-sim
  XC_ARGS+=(
    -library "$ROOT_DIR/target/aarch64-apple-ios/release/libamsg_ffi.a"
    -headers "$HEADERS_STAGE"
    -library "$ROOT_DIR/target/aarch64-apple-ios-sim/release/libamsg_ffi.a"
    -headers "$HEADERS_STAGE"
  )
fi

echo "==> Packaging $XCFRAMEWORK_OUT..."
rm -rf "$XCFRAMEWORK_OUT"
mkdir -p "$(dirname "$XCFRAMEWORK_OUT")"
xcodebuild -create-xcframework "${XC_ARGS[@]}" -output "$XCFRAMEWORK_OUT"

echo "==> Done! Next run ./scripts/build-macos-app.sh to package Alkemio Messenger.app"
