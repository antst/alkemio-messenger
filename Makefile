.PHONY: fmt fmt-check clippy test check bindings-swift bindings-swift-check bindings-kotlin bindings-cpp bindings-check design-gen design-check collab-purity collab-conformance ci

fmt:
	cargo fmt --all

fmt-check:
	cargo fmt --all -- --check

clippy:
	cargo clippy --workspace --all-targets -- -D warnings

test:
	cargo test --workspace

check:
	cargo check --workspace --all-targets

bindings-swift:
	cargo build -p alkemio-ffi
	cargo run -p alkemio-ffi --bin uniffi-bindgen -- generate \
		--library target/debug/libalkemio_ffi.so \
		--language swift \
		--out-dir clients/apple/Generated
	mkdir -p clients/apple/AlkemioAppleKit/Sources/AlkemioFFI
	cp clients/apple/Generated/alkemio_ffi.swift clients/apple/AlkemioAppleKit/Sources/AlkemioFFI/alkemio_ffi.swift

bindings-swift-check:
	cargo build -p alkemio-ffi
	cargo run -p alkemio-ffi --bin uniffi-bindgen -- generate \
		--library target/debug/libalkemio_ffi.so \
		--language swift --no-format \
		--out-dir target/uniffi-swift

bindings-kotlin:
	cargo build -p alkemio-ffi
	cargo run -p alkemio-ffi --bin uniffi-bindgen -- generate \
		--library target/debug/libalkemio_ffi.so \
		--language kotlin $(UNIFFI_CHECK_FLAGS) \
		--out-dir target/uniffi-kotlin

UNAME_S := $(shell uname -s)
ifeq ($(UNAME_S),Darwin)
CPP_BRIDGE_LIBS := -framework Security -framework CoreFoundation -framework SystemConfiguration -framework Foundation -framework AVFoundation -framework CoreAudio -framework AudioToolbox -framework AppKit -framework CoreMedia -framework CoreGraphics -framework VideoToolbox -framework CoreVideo -framework OpenGL -framework Metal -framework MetalKit -framework QuartzCore -framework IOKit -framework IOSurface -framework ScreenCaptureKit -lpthread -lm
else
CPP_BRIDGE_XTST := $(shell pkg-config --libs xtst 2>/dev/null || echo -l:libXtst.so.6)
CPP_BRIDGE_LIBS := $(shell pkg-config --libs gio-2.0 gobject-2.0 glib-2.0) $(CPP_BRIDGE_XTST) -lpthread -ldl -lm -lrt
endif

bindings-cpp:
	cargo build -p alkemio-cpp-bridge
	mkdir -p target/cpp-bridge/include/rust
	cp target/cxxbridge/alkemio-cpp-bridge/src/lib.rs.h target/cpp-bridge/include/alkemio_cpp_bridge.h
	cp target/cxxbridge/rust/cxx.h target/cpp-bridge/include/rust/cxx.h
	cp crates/alkemio-cpp-bridge/include/alkemio_cpp_bridge_host.h target/cpp-bridge/include/alkemio_cpp_bridge_host.h
	c++ -std=c++20 -Wall -Wextra -Werror \
		-Itarget/cpp-bridge/include \
		crates/alkemio-cpp-bridge/tests/cpp_smoke.cc \
		target/debug/libalkemio_cpp_bridge.a \
		$(CPP_BRIDGE_LIBS) \
		-o target/cpp-bridge/cpp_smoke
	./target/cpp-bridge/cpp_smoke

bindings-check: UNIFFI_CHECK_FLAGS := --no-format
bindings-check: bindings-swift-check bindings-kotlin bindings-cpp

design-gen:
	python3 scripts/gen-design-assets.py --write

design-check:
	python3 scripts/check-design-catalogues.py
	python3 scripts/gen-design-assets.py --check

collab-conformance:
	npm --prefix tools/collab-fixtures ci --no-audit --no-fund
	mkdir -p target/collab-fixtures
	COLLAB_RUST_FIXTURES="$(CURDIR)/target/collab-fixtures" cargo test -p alkemio-collab --test conformance
	node tools/collab-fixtures/generate.mjs --verify-rust "$(CURDIR)/target/collab-fixtures"

collab-purity:
	cargo check -p alkemio-collab --no-default-features

ci: fmt-check clippy test bindings-check design-check collab-purity
