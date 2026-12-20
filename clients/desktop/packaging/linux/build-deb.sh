#!/usr/bin/env bash
set -euo pipefail

# Build a Debian / Ubuntu `.deb` package via CPack (`Alkemio-<version>-Linux.deb`).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DESKTOP_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"
REPO_ROOT="$(cd "${DESKTOP_DIR}/../.." && pwd)"
BUILD_DIR="${DESKTOP_DIR}/build/linux-release"
OUT_DIR="${DESKTOP_DIR}/build/dist"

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

mkdir -p "${OUT_DIR}"
(cd "${BUILD_DIR}" && cpack -G DEB -B "${OUT_DIR}")
ls -lh "${OUT_DIR}"/*.deb
