#!/usr/bin/env bash
set -euo pipefail

# Build a distributable Alkemio Messenger Flatpak bundle (`Alkemio-<arch>.flatpak`).
# Prerequisites:
#   flatpak install flathub org.kde.Platform//6.8 org.kde.Sdk//6.8 org.freedesktop.Sdk.Extension.rust-stable//24.08
#   sudo apt-get install flatpak-builder
#
# Offline Flatpak sandbox notes:
#   Pass `--vendor` to vendor Rust crates into `.cargo/config.toml` + `vendor/` prior to running
#   `flatpak-builder`. For LiveKit WebRTC in offline sandboxes, stage a checksummed libwebrtc tree
#   under `clients/desktop/packaging/flatpak/webrtc/` (or pass `--webrtc-dir /path/to/lk-webrtc`)
#   so `io.alkem.Messenger.yml` exports `LK_CUSTOM_WEBRTC` automatically.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DESKTOP_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
REPO_ROOT="$(cd "${DESKTOP_DIR}/../.." && pwd)"
BUILD_DIR="${DESKTOP_DIR}/build/flatpak-build"
REPO_DIR="${DESKTOP_DIR}/build/flatpak-repo"
OUT_DIR="${DESKTOP_DIR}/build/dist"
ARCH="$(uname -m)"

INSTALL_LOCAL=0
VENDOR_CARGO=0
WEBRTC_DIR=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --install) INSTALL_LOCAL=1; shift ;;
    --vendor) VENDOR_CARGO=1; shift ;;
    --webrtc-dir) WEBRTC_DIR="$2"; shift 2 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

command -v flatpak-builder >/dev/null 2>&1 || {
  echo "error: flatpak-builder not found in PATH" >&2
  exit 1
}

if [[ "${VENDOR_CARGO}" -eq 1 ]]; then
  echo "==> Vendoring Rust crates for offline Flatpak sandbox"
  mkdir -p "${REPO_ROOT}/.cargo"
  (cd "${REPO_ROOT}" && cargo vendor --locked vendor > .cargo/config.toml)
fi

if [[ -n "${WEBRTC_DIR}" ]]; then
  echo "==> Staging pinned LK_CUSTOM_WEBRTC from ${WEBRTC_DIR}"
  rm -rf "${SCRIPT_DIR}/webrtc"
  cp -a "${WEBRTC_DIR}" "${SCRIPT_DIR}/webrtc"
fi

mkdir -p "${OUT_DIR}"
flatpak-builder --force-clean --repo="${REPO_DIR}" \
  "${BUILD_DIR}" \
  "${SCRIPT_DIR}/io.alkem.Messenger.yml"

BUNDLE_PATH="${OUT_DIR}/Alkemio-${ARCH}.flatpak"
flatpak build-bundle "${REPO_DIR}" "${BUNDLE_PATH}" io.alkem.Messenger
echo "Built Flatpak bundle: ${BUNDLE_PATH}"

if [[ "${INSTALL_LOCAL}" -eq 1 ]]; then
  flatpak install --user --reinstall -y "${BUNDLE_PATH}"
fi
