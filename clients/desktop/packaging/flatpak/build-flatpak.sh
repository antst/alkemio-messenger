#!/usr/bin/env bash
set -euo pipefail

# Build a distributable Alkemio Messenger Flatpak bundle (`Alkemio-<arch>.flatpak`).
# Prerequisites:
#   flatpak install flathub org.kde.Platform//6.8 org.kde.Sdk//6.8 org.freedesktop.Sdk.Extension.rust-stable//24.08
#   sudo apt-get install flatpak-builder

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DESKTOP_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
BUILD_DIR="${DESKTOP_DIR}/build/flatpak-build"
REPO_DIR="${DESKTOP_DIR}/build/flatpak-repo"
OUT_DIR="${DESKTOP_DIR}/build/dist"
ARCH="$(uname -m)"

INSTALL_LOCAL=0
for arg in "$@"; do
  case "${arg}" in
    --install) INSTALL_LOCAL=1 ;;
    *) echo "Unknown option: ${arg}" >&2; exit 2 ;;
  esac
done

command -v flatpak-builder >/dev/null 2>&1 || {
  echo "error: flatpak-builder not found in PATH" >&2
  exit 1
}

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
