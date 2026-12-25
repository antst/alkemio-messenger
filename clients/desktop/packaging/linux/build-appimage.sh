#!/usr/bin/env bash
set -euo pipefail

# Build a self-contained Linux AppImage (`Alkemio-<version>-<arch>.AppImage`).
# Prerequisites: Qt 6.8 in CMAKE_PREFIX_PATH, Rust toolchain, `linuxdeploy`, and `linuxdeploy-plugin-qt`.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DESKTOP_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
REPO_ROOT="$(cd "${DESKTOP_DIR}/../.." && pwd)"
BUILD_DIR="${DESKTOP_DIR}/build/linux-release"
APPDIR="${DESKTOP_DIR}/build/AppDir"
OUT_DIR="${DESKTOP_DIR}/build/dist"
ARCH="$(uname -m)"

echo "==> Building Release Rust alkemio-cpp-bridge"
(cd "${REPO_ROOT}" && cargo build --release -p alkemio-cpp-bridge)
mkdir -p "${REPO_ROOT}/target/cpp-bridge/include/rust"
cp "${REPO_ROOT}/target/cxxbridge/alkemio-cpp-bridge/src/lib.rs.h" "${REPO_ROOT}/target/cpp-bridge/include/alkemio_cpp_bridge.h"
cp "${REPO_ROOT}/target/cxxbridge/rust/cxx.h" "${REPO_ROOT}/target/cpp-bridge/include/rust/cxx.h"
cp "${REPO_ROOT}/crates/alkemio-cpp-bridge/include/alkemio_cpp_bridge_host.h" "${REPO_ROOT}/target/cpp-bridge/include/alkemio_cpp_bridge_host.h"

echo "==> Configuring & building Release Qt 6.8 desktop binary"
cmake -S "${DESKTOP_DIR}" -B "${BUILD_DIR}" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DALKEMIO_DESKTOP_BUILD_TESTS=OFF \
  -DALKEMIO_DESKTOP_REQUIRE_CPP_BRIDGE=ON \
  -DALKEMIO_CPP_BRIDGE_LIB="${REPO_ROOT}/target/release/libalkemio_cpp_bridge.a"
cmake --build "${BUILD_DIR}" --parallel

rm -rf "${APPDIR}"
DESTDIR="${APPDIR}" cmake --install "${BUILD_DIR}" --prefix /usr

# When built without Qt6::Pdf, bundle Poppler `pdfinfo`/`pdftoppm` into AppDir AND register them
# with `linuxdeploy --executable` so `libpoppler` shared libraries are bundled cleanly too.
EXTRA_EXECUTABLES=()
if ! grep -Eq "^Qt6Pdf_DIR:PATH=.+" "${BUILD_DIR}/CMakeCache.txt" 2>/dev/null || \
   grep -Eq "^Qt6Pdf_DIR:PATH=.*-NOTFOUND$" "${BUILD_DIR}/CMakeCache.txt" 2>/dev/null; then
  for tool in pdfinfo pdftoppm; do
    if tool_path="$(command -v "${tool}" 2>/dev/null)"; then
      install -Dm755 "${tool_path}" "${APPDIR}/usr/bin/${tool}"
      EXTRA_EXECUTABLES+=(--executable "${APPDIR}/usr/bin/${tool}")
    fi
  done
fi

command -v linuxdeploy >/dev/null 2>&1 || {
  echo "error: linuxdeploy not found in PATH (AppDir staged cleanly at ${APPDIR})" >&2
  exit 1
}

mkdir -p "${OUT_DIR}"
export QML_SOURCES_PATHS="${DESKTOP_DIR}/qml"
export OUTPUT="${OUT_DIR}/Alkemio-${ARCH}.AppImage"
linuxdeploy \
  --appdir "${APPDIR}" \
  --desktop-file "${APPDIR}/usr/share/applications/io.alkem.Messenger.desktop" \
  --icon-file "${APPDIR}/usr/share/icons/hicolor/512x512/apps/io.alkem.Messenger.png" \
  "${EXTRA_EXECUTABLES[@]}" \
  --plugin qt \
  --output appimage

echo "Built AppImage: ${OUTPUT}"
