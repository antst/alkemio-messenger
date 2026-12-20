#!/usr/bin/env bash
set -euo pipefail

# Build a distributable single-file Alkemio Messenger Flatpak bundle:
#   clients/desktop/build/dist/Alkemio-Messenger-v<version>-linux-<arch>.flatpak
#
# Build modes:
#   - CI prebuilt Rust bridge (recommended for GitHub Actions — zero SDK rustc mismatch):
#       ./build-flatpak.sh --version 0.0.1 --prebuilt clients/desktop/packaging/flatpak/prebuilt
#   - Offline Flathub-compliant sandbox build:
#       ./build-flatpak.sh --version 0.0.1 --vendor --webrtc-dir /path/to/lk-webrtc
#   - Online local/CI build inside Flatpak sandbox:
#       ./build-flatpak.sh --version 0.0.1 --allow-network

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DESKTOP_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
REPO_ROOT="$(cd "${DESKTOP_DIR}/../.." && pwd)"
BUILD_DIR="${DESKTOP_DIR}/build/flatpak-build"
REPO_DIR="${DESKTOP_DIR}/build/flatpak-repo"
OUT_DIR="${DESKTOP_DIR}/build/dist"
ARCH="$(uname -m)"

VERSION="0.0.1"
INSTALL_LOCAL=0
VENDOR_CARGO=0
ALLOW_NETWORK=0
SETUP_RUNTIME=0
WEBRTC_DIR=""
PREBUILT_DIR=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --version) VERSION="${2#v}"; shift 2 ;;
    --arch) ARCH="$2"; shift 2 ;;
    --prebuilt) PREBUILT_DIR="$2"; shift 2 ;;
    --install) INSTALL_LOCAL=1; shift ;;
    --vendor) VENDOR_CARGO=1; shift ;;
    --allow-network) ALLOW_NETWORK=1; shift ;;
    --setup-runtime) SETUP_RUNTIME=1; shift ;;
    --webrtc-dir) WEBRTC_DIR="$2"; shift 2 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

if [[ ! "${VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+ ]]; then
  echo "error: --version must start with MAJOR.MINOR.PATCH (got '${VERSION}')" >&2
  exit 2
fi

command -v flatpak >/dev/null 2>&1 || {
  echo "error: flatpak not found in PATH" >&2
  exit 1
}
command -v flatpak-builder >/dev/null 2>&1 || {
  echo "error: flatpak-builder not found in PATH" >&2
  exit 1
}

USE_PREBUILT=0
if [[ -n "${PREBUILT_DIR}" ]]; then
  if [[ ! -f "${PREBUILT_DIR}/libalkemio_cpp_bridge.a" || ! -f "${PREBUILT_DIR}/include/alkemio_cpp_bridge.h" ]]; then
    echo "error: --prebuilt dir must contain libalkemio_cpp_bridge.a and include/alkemio_cpp_bridge.h (got '${PREBUILT_DIR}')" >&2
    exit 1
  fi
  USE_PREBUILT=1
  TARGET_PREBUILT="${SCRIPT_DIR}/prebuilt"
  SRC_REAL="$(realpath "${PREBUILT_DIR}")"
  mkdir -p "${TARGET_PREBUILT}"
  DST_REAL="$(realpath "${TARGET_PREBUILT}")"
  if [[ "${SRC_REAL}" != "${DST_REAL}" ]]; then
    echo "==> Staging prebuilt alkemio-cpp-bridge from ${SRC_REAL}"
    rm -rf "${TARGET_PREBUILT}"
    cp -a "${SRC_REAL}" "${TARGET_PREBUILT}"
  fi
fi

if [[ "${SETUP_RUNTIME}" -eq 1 ]]; then
  echo "==> Ensuring Flathub KDE 6.8 runtimes are installed"
  flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
  if [[ "${USE_PREBUILT}" -eq 1 ]]; then
    flatpak install --user -y flathub org.kde.Platform//6.8 org.kde.Sdk//6.8
  else
    flatpak install --user -y flathub \
      org.kde.Platform//6.8 \
      org.kde.Sdk//6.8 \
      org.freedesktop.Sdk.Extension.rust-stable//24.08
  fi
fi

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

mkdir -p "${DESKTOP_DIR}/build" "${OUT_DIR}"

# Generate a build manifest with exact ALKEMIO_VERSION (and optional prebuilt/network flags)
# without mutating the tracked Flathub-compliant io.alkem.Messenger.yml.
GEN_MANIFEST="${DESKTOP_DIR}/build/io.alkem.Messenger.generated.yml"
python3 - "${SCRIPT_DIR}/io.alkem.Messenger.yml" "${GEN_MANIFEST}" "${REPO_ROOT}" "${VERSION}" "${ALLOW_NETWORK}" "${USE_PREBUILT}" <<'PY'
import sys

src, dst, repo_root, version, allow_net, use_prebuilt = sys.argv[1:7]
with open(src, "r", encoding="utf-8") as fh:
    text = fh.read()

# Point dir sources directly at repo_root so the generated manifest can live in build/.
text = text.replace("path: ../../../..", f"path: {repo_root}")

# Inject -DALKEMIO_VERSION=<version> into alkemio-desktop config-opts.
marker = "      - -DCMAKE_BUILD_TYPE=Release\n"
assert marker in text, "Expected CMAKE_BUILD_TYPE marker in io.alkem.Messenger.yml"
text = text.replace(marker, f"{marker}      - -DALKEMIO_VERSION={version}\n", 1)

# When using a CI-prebuilt Rust static library, omit sdk-extensions so runners don't need
# org.freedesktop.Sdk.Extension.rust-stable installed.
if use_prebuilt == "1":
    ext_block = "sdk-extensions:\n  - org.freedesktop.Sdk.Extension.rust-stable\n"
    assert ext_block in text, "Expected sdk-extensions block in io.alkem.Messenger.yml"
    text = text.replace(ext_block, "", 1)
elif allow_net == "1":
    net_marker = "  - name: alkemio-cpp-bridge\n    buildsystem: simple\n"
    assert net_marker in text, "Expected alkemio-cpp-bridge module marker in io.alkem.Messenger.yml"
    text = text.replace(
        net_marker,
        f"{net_marker}    build-options:\n      build-args:\n        - --share=network\n",
        1,
    )

with open(dst, "w", encoding="utf-8") as fh:
    fh.write(text)
PY

echo "==> Building Flatpak io.alkem.Messenger v${VERSION} (${ARCH}, prebuilt=${USE_PREBUILT})"
flatpak-builder --user --force-clean --repo="${REPO_DIR}" \
  "${BUILD_DIR}" \
  "${GEN_MANIFEST}"

BUNDLE_PATH="${OUT_DIR}/Alkemio-Messenger-v${VERSION}-linux-${ARCH}.flatpak"
flatpak build-bundle "${REPO_DIR}" "${BUNDLE_PATH}" io.alkem.Messenger --arch="${ARCH}"
echo "Built Flatpak bundle: ${BUNDLE_PATH}"

if [[ "${INSTALL_LOCAL}" -eq 1 ]]; then
  flatpak install --user --reinstall -y "${BUNDLE_PATH}"
fi
