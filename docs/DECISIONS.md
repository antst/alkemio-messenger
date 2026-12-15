# Architecture Decision Records (`DECISIONS.md`)

## ADR-0001: Native UI Shells over Shared Rust Core via UniFFI
- **Date:** 2026-12-15
- **Status:** Accepted
- **Decision:** Build a complete platform-independent Rust core ("TDLib in Rust") exposed over UniFFI (`amsg-ffi`) to fully native platform UI shells: macOS (SwiftUI) -> iOS/iPadOS (SwiftUI, sharing `AmsgAppleKit`) -> Android (Jetpack Compose) -> Windows/Linux.
- **Rationale:** Delivers Telegram-grade snappiness, OS integration (Keychain, PushKit/CallKit, TelecomManager, LiveKit native audio/video), and avoids maintaining business logic in 5 UI languages.

## ADR-0002: Selective Reuse of `matrix-sdk` (E2EE Disabled) + Custom Rust Core Crates
- **Date:** 2026-12-15
- **Status:** Accepted
- **Decision:** Compile `matrix-sdk` with `default-features = false` (no E2EE/Olm/Megolm, matching `server-go`'s `io.element.e2ee.force_disable`). Use `matrix-sdk` selectively for Simplified Sliding Sync (`MSC3575`) and Ruma/state primitives, while building our own `amsg-store`, `amsg-auth`, `amsg-matrix` strict-JSON ops, `amsg-graphql`, and `amsg-core` crates.
- **Rationale:** Element X crates assume thick Swift/Kotlin app layers and do not cover Alkemio GraphQL, Alkemio's strict JSON/Bearer media rules, or future Calendar/Activity/Spaces modules.

## ADR-0003: Single Combined OAuth 2.0 PKCE Bearer Token for Matrix + GraphQL
- **Date:** 2026-12-15
- **Status:** Accepted (tracked in `alkem-io/server-go#263`)
- **Decision:** Authenticate `amsg` via RFC 8252 OAuth 2.0 + PKCE against Ory Hydra using a single `alkemio-messenger` OIDC client carrying `matrix-device` consent + `alkemio_actor_id` claim + GraphQL bearer audience, serialized behind `amsg-auth::TokenManager`'s single-flight refresh lock.
- **Rationale:** `client-web` relies on an HTTP-only BFF cookie; native shells need clean Bearer auth shared across `/_matrix/client` and `/graphql`.

## ADR-0004: Reuse `server-go` Native APNs/FCM Push via GraphQL (No Sygnal Gateway)
- **Date:** 2026-12-15
- **Status:** Accepted (tracked in `alkem-io/server-go#264` and `alkem-io/server-go#265`)
- **Decision:** Register device tokens through Alkemio GraphQL `subscribePush` / `unsubscribePush` / `resetPushBadgeCount` rather than running an external Matrix Sygnal push gateway.
- **Rationale:** `server-go` already ships APNs + FCM delivery and intentionally stubs `/_matrix/client/v3/pushers` as empty.

## ADR-0005: Scoped Drill-Down UI Ready for Multi-Level Spaces, Forums, Activity & Calendar
- **Date:** 2026-12-15
- **Status:** Accepted
- **Decision:** Separate Conversations (flat Telegram list), Spaces & Forums (scoped drill-down + breadcrumbs + category chips), Activity log, and Calendar via a calm Left Mode Rail (desktop) / 4-tab bar (mobile) + collapsible Right Inspector for Threads/Info.
- **Rationale:** Preserves Telegram calm for daily chat while cleanly supporting 2–4+ levels of Alkemio Space/Subspace/Forum hierarchy without deep indented tree clutter.
