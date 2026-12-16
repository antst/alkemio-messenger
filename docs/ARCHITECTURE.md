# Alkemio Messenger (`amsg`) — Architecture

`amsg` is a dedicated, multiplatform native messenger for Alkemio designed to combine **Telegram-grade UI/UX responsiveness** with **Alkemio's broader collaboration surface** (conversations, threads, calls, notifications, and over time spaces, content rooms, virtual contributors, calendar, and workflows).

## 1. Design Principles

1. **Alkemio-first domain model, NOT "Element X with a Telegram skin".**
   Element X's Rust crates (`matrix-sdk`, `matrix-sdk-ui`) are intentionally incomplete and assume large platform-specific Swift/Kotlin layers. We reuse them selectively where they provide high leverage (Ruma wire types, Simplified Sliding Sync, Matrix HTTP/session primitives, optional timeline utilities), while **building our own platform-independent Rust crates** (`alkemio-core`, `alkemio-graphql`, `alkemio-auth`, local state/drafts/media cache/call coordinator/navigation state) so the Rust layer is genuinely complete and native shells stay thin. Matrix is one transport alongside Alkemio GraphQL (and future modules like Calendar, Tasks, Virtual Contributors). Neither raw Matrix event types nor raw GraphQL response shapes cross the FFI boundary.
2. **Maximum shared logic in Rust, fully native UI shells over UniFFI.**
   Business logic, sync orchestration, local persistence, optimistic send queue, media caching, auth/token lifecycle, search, and call signaling live in a Rust workspace (`crates/*`). Each platform implements a thin, idiomatic native UI shell and OS shims over a single UniFFI contract (`alkemio-ffi`).
3. **Offline-first, instant-paint UX (Telegram model).**
   The UI reads from an observable local store (SQLite-backed state + in-memory reactive projections). Opening a chat list or room renders cached state immediately; network sync and GraphQL refreshes reconcile asynchronously.
4. **No E2EE overhead unless platform requirements change.**
   `alkem-io/server-go` explicitly disables room E2EE (`io.element.e2ee.force_disable`, refuses `m.room.encryption`) because conversations are native PostgreSQL rows also readable by platform web clients, server-side search (Elasticsearch), and virtual contributors. `amsg` compiles `matrix-sdk` without E2EE/Olm/Megolm ceremony—yielding faster startup, smaller binary size, instant server-side search, and simpler multi-device UX.
5. **Hierarchy-ready from Day 1 (Spaces, Subspaces & Forums).**
   MVP focuses on shipping **DMs and group chats** first, without exposing the Spaces tree in the initial release. However, both the Rust domain/navigation model AND the native UI layout are explicitly designed from Day 1 to support **multi-level Alkemio hierarchies** (`Space -> Subspace -> Forum / Forum Category -> Updates / Discussion / Comment rooms`) alongside DMs & groups, as well as future top-level modules (Calendar, Activity/Inbox). Adding Spaces/Forums post-MVP must be a feature activation inside existing navigation primitives, never a UI or FFI rewrite.

---

## 2. System Topology

```
┌─────────────────────────────────────────────────────────────────────────┐
│                        Native Platform Shells                           │
│                                                                         │
│  Phase 1: macOS (SwiftUI + AppKit shims)                                │
│  Phase 2: iOS / iPadOS (SwiftUI + UIKit/CallKit/PushKit — shared Apple) │
│  Phase 3: Android (Jetpack Compose + FCM + TelecomManager)              │
│  Phase 4: Windows (WinUI 3) & Linux (GTK4/libadwaita or Qt6)            │
│                                                                         │
│  Platform Shims injected into Rust via UniFFI callback interfaces:      │
│  • SecureStore (Keychain / Keystore / Credential Manager / SecretSvc)   │
│  • OAuthBrowserLauncher (ASWebAuthenticationSession / Custom Tabs)      │
│  • PushRegistrar (APNs / PushKit VoIP / FCM)                            │
│  • MediaIO & LiveKit Native Audio/Video Engine (LiveKit Swift/Kotlin)   │
└───────────────────────────────────┬─────────────────────────────────────┘
                                    │ UniFFI (Swift / Kotlin / C# / C++)
┌───────────────────────────────────▼─────────────────────────────────────┐
│                          alkemio-ffi (Rust)                                │
│  Thin, stable UniFFI surface: commands, async calls, stream observers,  │
│  immutable view snapshots & incremental diffs                           │
└───────────────────────────────────┬─────────────────────────────────────┘
                                    │
┌───────────────────────────────────▼─────────────────────────────────────┐
│                         alkemio-core (Rust)                                │
│  • Session & Lifecycle Coordinator (online/offline, backoff, logout)    │
│  • Unified Conversation Store (Room list, Telegram-style folders/pins,  │
│    timelines, threads, drafts, optimistic outbox, read state)           │
│  • Media Pipeline (authenticated mxc:// fetch, thumbnail cache, upload) │
│  • Call Coordinator (MatrixRTC MSC4143 + MSC4140 delayed leaves ->      │
│    LiveKit room join credentials handed to native LiveKit SDK)          │
│  • Search Aggregator (Matrix /v3/search + future GQL entity search)     │
│  • Future Modules: Spaces, Calendar, Tasks, Virtual Contributors        │
└───────────┬───────────────────────┬────────────────────────┬────────────┘
            │                       │                        │
┌───────────▼──────────┐ ┌──────────▼───────────┐ ┌──────────▼────────────┐
│ alkemio-matrix          │ │ alkemio-graphql         │ │ alkemio-auth             │
│ • matrix-sdk         │ │ • Typed GQL HTTP     │ │ • OIDC discovery      │
│ • matrix-sdk-ui      │ │   client (reqwest)   │ │   (/_matrix/client/   │
│ • Simplified Sliding │ │ • Shared Bearer      │ │    v1/auth_metadata)  │
│   Sync (MSC3575)     │ │   TokenProvider      │ │ • OAuth 2.0 + PKCE    │
│ • Timeline/Threads   │ │ • Viewer, Room.can,  │ │   (RFC 8252)          │
│ • Media & Search     │ │   Push mutations,    │ │ • Device grant        │
│ • Calls signaling    │ │   resetConversation  │ │   lifecycle & refresh │
└───────────┬──────────┘ └──────────┬───────────┘ └──────────┬────────────┘
            │                       │                        │
            └───────────────────────┴────────────────────────┘
                                    │ HTTPS
                                    ▼
                 alkem-io/server-go (Traefik -> Core / File / Hydra / LiveKit)
```

---

## 3. Rust Workspace Crate Layout

| Crate | Responsibility | Key Dependencies |
|---|---|---|
| `alkemio-domain` | Pure Alkemio domain types: `ActorId`, `RoomId`, `MessageId`, `RoomSummary`, `TimelineItem`, `MessageContent`, `ReactionGroup`, `ThreadSummary`, `CallSession`, `SearchHit`, `AuthSession`, `DomainError`. Zero Matrix/GQL/FFI coupling. | `serde`, `uuid`, `thiserror`, `time` |
| `alkemio-auth` | OAuth 2.0 / OIDC PKCE (RFC 8252) against Alkemio's Ory Hydra via `GET /_matrix/client/v1/auth_metadata`. Manages device ID generation, `TokenProvider` trait, token refresh locking (preventing concurrent refresh storms against Hydra's single-use refresh token rotation), and logout revocation. | `alkemio-domain`, `reqwest`, `oauth2` / custom PKCE, `tokio` |
| `alkemio-matrix` | Adapter over `matrix-sdk` + `matrix-sdk-ui` (with E2EE disabled). Drives Simplified Sliding Sync (`MSC3575`), room list filtering (excluding spaces/content rooms for MVP), timelines, thread roots/replies, typing, read receipts/markers, presence, room creation/moderation, media upload/download/thumbnail, `POST /v3/search`, and MatrixRTC (`MSC4143` + `MSC4140`) call signaling. | `alkemio-domain`, `alkemio-auth`, `matrix-sdk`, `matrix-sdk-ui` |
| `alkemio-graphql` | Typed GraphQL client targeting `/graphql` (or `/api/private/graphql`) using the shared `TokenProvider`. Handles `viewer`, `Room.can`, `subscribePush` / `unsubscribePush` / `resetPushBadgeCount`, `resetConversation` (virtual contributors), and future Alkemio modules (calendar, spaces, mentions post-#232). | `alkemio-domain`, `alkemio-auth`, `reqwest`, `serde_json` |
| `alkemio-core` | High-level application engine. Owns the SQLite local cache (drafts, UI preferences, cached metadata), merges Matrix sync updates with GraphQL enrichment, exposes reactive streams/listeners to UI shells, and coordinates push registration and call lifecycle. | `alkemio-domain`, `alkemio-auth`, `alkemio-matrix`, `alkemio-graphql`, `tokio` |
| `alkemio-ffi` | UniFFI proc-macro wrapper (`uniffi::export`, `uniffi::Record`, `uniffi::Enum`, `uniffi::Object`, callback interfaces) generating Swift (macOS/iOS/iPadOS) and Kotlin (Android) bindings. Includes `uniffi-bindgen` CLI target. | `alkemio-core`, `alkemio-domain`, `uniffi` |

---

## 4. Native Shell & Platform Shim Strategy

### Apple First: Shared SwiftUI Core for macOS + iOS/iPadOS
Starting with **macOS** and moving immediately to **iOS/iPadOS** gives maximum leverage:
- **Shared Swift Package (`AlkemioAppleKit`)** wraps the generated `alkemio_ffi` XCFramework (`macos-arm64_x86_64`, `ios-arm64`, `ios-arm64_x86_64-simulator`):
  - `ObservableObject` / `@Observable` stores bridging UniFFI listener callbacks onto `@MainActor`.
  - Shared design tokens, message bubble components, markdown/rich-text rendering, attachment previews, voice-note player, and LiveKit Swift SDK integration.
- **macOS Shell (`AlkemioMac`)**: Hierarchy-ready Telegram + Teams layout from Day 1:
  - **Far-left Navigation Rail**: switches between **Conversations** (All / Unread / Direct / Groups / Custom Folders), **Spaces & Forums** (multi-level `Space -> Subspace -> Forum / Category` hierarchy), **Activity** (separate Alkemio activity log), and future **Calendar** modules.
  - **Sidebar**: flat chat list in Chats mode, or collapsible **multi-level tree** (`Space -> Subspace -> Forum / Category -> Room/Discussion`) in Space mode—backed by a unified `NavigationNode` model in `alkemio-core`.
  - **Main Pane**: timeline + pinned header + composer (with breadcrumb header when inside a nested Space/Forum room).
  - **Collapsible Right Inspector**: Thread panel / Room Info / Roster / Shared Media.
  - Keyboard-first navigation (`Cmd+K` quick switcher across chats, spaces, forums), menu bar status item, drag-and-drop uploads, `ASWebAuthenticationSession` + Keychain + `UNUserNotificationCenter`.
- **iOS/iPadOS Shell (`AmsgIOS`)**: Split view on iPadOS (matching the rail + sidebar tree + main pane), NavigationStack + tab bar on iOS (Chats tab now; Spaces/Forums drill-down tree & Calendar tabs plug cleanly into the same tab bar), Notification Service Extension, **PushKit + CallKit** for native incoming calls, share extension.

### Android (Phase 3)
- **Kotlin + Jetpack Compose** over the same `alkemio_ffi` UniFFI Kotlin bindings (`jniLibs` for `arm64-v8a`, `armeabi-v7a`, `x86_64`).
- Chrome Custom Tabs (OAuth PKCE), Android Keystore / EncryptedSharedPreferences, Firebase Cloud Messaging (`FirebaseMessagingService`), Android `TelecomManager` / `ConnectionService` + LiveKit Android SDK for calls.

### Windows & Linux (Phase 4)
- Reuse `alkemio-core` directly (Rust) or via UniFFI / C-ABI with native WinUI 3 and GTK4/libadwaita shells.

### LiveKit Media Strategy (Calls)
- **Signaling** (`m.call.member` state events, `MSC4140` delayed leave heartbeats, `MSC4143` RTC transport discovery, OpenID token exchange with `lk-jwt-service`) lives **100% in Rust (`alkemio-matrix` / `alkemio-core`)**.
- **Audio/Video capture, hardware codecs, echo cancellation, CallKit/TelecomManager audio routing** use the **native LiveKit SDKs** (`livekit/client-sdk-swift` on Apple, `livekit/client-sdk-android` on Android) initialized with the `(url, jwt)` returned by `alkemio-core`. This avoids fighting WebRTC hardware acceleration and OS audio-session quirks inside Rust FFI while keeping 100% of call state machine logic shared.

---

## 5. Key Data Flows

### 5.1 Authentication & Token Lifecycle
1. User enters server URL (default Alkemio instance) -> `alkemio-auth` fetches `/.well-known/matrix/client` and `GET /_matrix/client/v1/auth_metadata`.
2. `alkemio-auth` generates a stable per-install `device_id` and PKCE `(verifier, challenge)`, builds the Hydra authorization URL with:
   - Matrix scopes: `urn:matrix:client:api:*`, `urn:matrix:client:device:<device_id>`, `offline_access`
   - Combined GraphQL claim/audience (see [RFC-0001](./RFC-0001-mvp-and-protocols.md#31-authentication--combined-bearer-access))
3. Platform shim opens `ASWebAuthenticationSession` (macOS/iOS) or Custom Tabs (Android); Kratos handles password/passkey/social login + 2FA (`aal2`).
4. Callback returns auth code to `alkemio-auth` -> exchanges code at Hydra token endpoint -> stores refresh token & session metadata in platform `SecureStore`.
5. **Single-flight refresh**: Hydra rotates refresh tokens on use (`10m` access token, `336h` refresh token). `alkemio-auth::TokenManager` serializes concurrent refreshes behind a single `tokio::sync::Mutex` so Matrix sliding sync, media fetches, and GraphQL requests never race on token rotation.

### 5.2 Sync & Timeline
1. `alkemio-matrix` starts `matrix-sdk-ui::SyncService` against `POST /_matrix/client/unstable/org.matrix.simplified_msc3575/sync`.
2. MVP room list filter focuses on `direct` and `group` conversations (excluding `m.space` containers and content rooms until Spaces phase).
3. Room state + timeline events are translated into `alkemio-domain` models:
   - Bundled edits (`m.replace`), aggregated reactions (`m.annotation`), replies (`m.in_reply_to`), and thread summaries (`m.thread`) are normalized once in Rust.
   - Sender profiles, room heroes (for DM naming/avatars), read receipts, typing indicators, and presence flow through typed observer streams to the UI.
4. Sending uses client-generated `txn_id` (matching `server-go`'s `dedupe_key` + `request_hash` idempotency) with immediate local echo in the timeline.

### 5.3 Push Notifications
- On login / APNs or FCM token refresh, platform shim hands the raw device token to `alkemio-core`.
- `alkemio-core` registers it via Alkemio GraphQL `subscribePush(transport: "apns" | "fcm", endpoint: "<token>", userAgent: "...")` — reusing `server-go`'s native APNs/FCM delivery pipeline directly, with zero extra push-gateway infrastructure.
- On sign-out, `alkemio-core` calls `unsubscribePush(id)` (cross-user-leak prevention) and `POST /_matrix/client/v3/logout` (revoking the Hydra device grant family).
- When foregrounded / messages read, `alkemio-core` calls `resetPushBadgeCount`.

---

## 6. Extensibility Beyond MVP

| Future Feature | How it fits without refactoring `alkemio-core` |
|---|---|
| **Spaces & Content Rooms** | Remove MVP room-kind filter in `alkemio-matrix`; read `m.space.child`/`m.space.parent` + `io.alkemio.room_context`; enrich space metadata via `alkemio-graphql`. |
| **Mentions (post `server-go#232`)** | `alkemio-domain::MessageBody` already separates plain text, structured `mentions: Vec<Mention>`, and formatted HTML. Wire `mentionCandidates` GQL query + `m.mentions` + `matrix.to` pills once `#232` lands. |
| **Virtual Contributors (AI Agents)** | Already appear as `@<uuid>:<server>` actors in DMs/groups; `alkemio-graphql` exposes `resetConversation(id)` for resetting agent context. |
| **Calendar / Tasks / Inbox** | Add `amsg-calendar` / `amsg-activity` domain modules inside `alkemio-core` backed by `alkemio-graphql` + NATS/GQL subscriptions, exposed as additional top-level tabs in the native shells. |
