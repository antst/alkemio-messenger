# Alkemio Messenger (`amsg`)

Dedicated multiplatform native messenger for Alkemio — combining a shared **Rust core** (`matrix-rust-sdk` + typed Alkemio GraphQL + UniFFI) with **fully native UI shells** (macOS -> iOS/iPadOS -> Android -> Windows/Linux).

## Documentation

- [Architecture](docs/ARCHITECTURE.md) — system topology, Rust crate layout, native shell & LiveKit strategy, data flows.
- [UI/UX Concept](docs/UI-CONCEPT.md) — keeping Telegram clarity across Conversations, multi-level Spaces/Forums hierarchy, Activity log, and Calendar.
- [RFC-0001: MVP & Protocol Verification](docs/RFC-0001-mvp-and-protocols.md) — verified `alkem-io/server-go` Matrix/GraphQL/OIDC/Push surface, MVP scope, milestones.
- [Backend Coordination Checklist](docs/backend-coordination.md) — minimal `server-go` additions (combined OIDC client, multi-topic APNs, call VoIP push, `#232` mentions).

## Workspace Layout

```text
crates/
  amsg-domain/    # Pure Alkemio domain types (zero Matrix/GQL/FFI coupling)
  amsg-auth/      # OAuth 2.0 / OIDC PKCE (RFC 8252) & single-flight token refresh
  amsg-matrix/    # Matrix adapter over matrix-sdk (Simplified Sliding Sync, no E2EE)
  amsg-graphql/   # Typed Alkemio GraphQL client sharing the bearer TokenProvider
  amsg-core/      # Unified application facade merging Matrix + GraphQL
  amsg-ffi/       # UniFFI bindings crate (Swift for macOS/iOS/iPadOS, Kotlin for Android)
clients/
  apple/          # SwiftUI macOS + iOS/iPadOS shell scaffold
```

## Quickstart

```bash
# Check & test the Rust workspace
cargo test

# Generate Swift UniFFI bindings (after building libamsg_ffi)
cargo build -p amsg-ffi
cargo run -p amsg-ffi --bin uniffi-bindgen -- generate \
  --library target/debug/libamsg_ffi.so \
  --language swift \
  --out-dir clients/apple/Generated
```
