# Alkemio

Dedicated multiplatform native client for Alkemio — combining a shared **Rust core** (`matrix-rust-sdk` + typed Alkemio GraphQL + UniFFI) with **fully native UI shells** (macOS -> iOS/iPadOS -> Android -> Windows/Linux).

## Documentation

- [Architecture](docs/ARCHITECTURE.md) — system topology, Rust crate layout, native shell & LiveKit strategy, data flows.
- [UI/UX Concept](docs/UI-CONCEPT.md) — keeping Telegram clarity across Conversations, multi-level Spaces/Forums hierarchy, Activity log, and Calendar.
- [RFC-0001: MVP & Protocol Verification](docs/RFC-0001-mvp-and-protocols.md) — verified `alkem-io/server-go` Matrix/GraphQL/OIDC/Push surface, MVP scope, milestones.
- [Backend Coordination Checklist](docs/backend-coordination.md) — minimal `server-go` additions (combined OIDC client, multi-topic APNs, call VoIP push, `#232` mentions).

## Workspace Layout

```text
crates/
  alkemio-domain/   # Pure Alkemio domain types (zero Matrix/GQL/FFI coupling)
  alkemio-store/    # Account-scoped SQLite state, outbox, drafts, hierarchy & LRU media cache
  alkemio-auth/     # OAuth 2.0 / OIDC PKCE (RFC 8252) & single-flight token refresh
  alkemio-matrix/   # Matrix adapter over matrix-sdk (Simplified Sliding Sync, no E2EE)
  alkemio-graphql/  # Typed Alkemio GraphQL client sharing the bearer TokenProvider
  alkemio-core/     # Unified application facade merging Matrix + GraphQL
  alkemio-ffi/      # UniFFI bindings crate (Swift for macOS/iOS/iPadOS, Kotlin for Android)
  alkemio-cli/      # Interactive CLI & live server-go E2E harness (`alkemio`)
clients/
  apple/            # SwiftUI macOS + iOS/iPadOS shell (`AlkemioAppleKit`, `AlkemioMac`)
```

## Quickstart

```bash
# Run full CI verification (fmt, clippy, workspace tests, Swift + Kotlin UniFFI bindings)
make ci

# Or run tests directly
cargo test --workspace
```
