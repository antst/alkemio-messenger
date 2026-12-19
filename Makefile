.PHONY: fmt fmt-check clippy test check bindings-swift bindings-kotlin bindings-check design-gen design-check ci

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

bindings-kotlin:
	cargo build -p alkemio-ffi
	cargo run -p alkemio-ffi --bin uniffi-bindgen -- generate \
		--library target/debug/libalkemio_ffi.so \
		--language kotlin \
		--out-dir target/uniffi-kotlin

bindings-check: bindings-swift bindings-kotlin

design-gen:
	python3 scripts/gen-design-assets.py --write

design-check:
	python3 scripts/check-design-catalogues.py
	python3 scripts/gen-design-assets.py --check

ci: fmt-check clippy test bindings-check design-check
