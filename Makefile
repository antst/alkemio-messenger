.PHONY: fmt fmt-check clippy test check bindings-swift bindings-kotlin bindings-check ci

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
	cargo build -p amsg-ffi
	cargo run -p amsg-ffi --bin uniffi-bindgen -- generate \
		--library target/debug/libamsg_ffi.so \
		--language swift \
		--out-dir clients/apple/Generated
	mkdir -p clients/apple/AmsgAppleKit/Sources/AmsgFFI
	cp clients/apple/Generated/amsg_ffi.swift clients/apple/AmsgAppleKit/Sources/AmsgFFI/amsg_ffi.swift

bindings-kotlin:
	cargo build -p amsg-ffi
	cargo run -p amsg-ffi --bin uniffi-bindgen -- generate \
		--library target/debug/libamsg_ffi.so \
		--language kotlin \
		--out-dir target/uniffi-kotlin

bindings-check: bindings-swift bindings-kotlin

ci: fmt-check clippy test bindings-check
