#!/usr/bin/env bash
set -euo pipefail

# Builds release native Rust FFI libraries + Android release APK and Play App Bundle (.aab).
# Release signing uses ALKEMIO_RELEASE_STORE_FILE / ALKEMIO_RELEASE_STORE_PASSWORD /
# ALKEMIO_RELEASE_KEY_ALIAS / ALKEMIO_RELEASE_KEY_PASSWORD when set, or produces an unsigned
# release APK/AAB cleanly for CI verification.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ANDROID_DIR="$ROOT_DIR/clients/android"

SKIP_RUST=0
for arg in "$@"; do
  case "$arg" in
    --skip-rust) SKIP_RUST=1 ;;
    -h|--help)
      echo "Usage: $0 [--skip-rust]"
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 2
      ;;
  esac
done

if [[ "$SKIP_RUST" -eq 0 ]]; then
  "$ROOT_DIR/scripts/build-android-ffi.sh" --release
fi

cd "$ANDROID_DIR"
./gradlew assembleRelease bundleRelease --warning-mode all --no-daemon

echo "Release artifacts:"
ls -lh app/build/outputs/apk/release/ app/build/outputs/bundle/release/
