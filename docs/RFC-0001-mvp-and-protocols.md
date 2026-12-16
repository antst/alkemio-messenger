# RFC-0001: Alkemio Messenger (`amsg`) MVP Specification & Protocol Verification

- **Status:** Draft (Initial Architecture & Backend Audit)
- **Date:** 2026-12-15
- **Target Backend:** `alkem-io/server-go` (`develop`)
- **Reference Web Client:** `alkem-io/client-web` (`develop`)
- **Platform Order:** macOS Desktop -> iOS / iPadOS -> Android -> Windows / Linux

---

## 1. Executive Summary

`amsg` will deliver a dedicated native Alkemio messenger with a shared Rust core (`matrix-rust-sdk` + typed Alkemio GraphQL + UniFFI) and fully native platform shells.

For MVP, `amsg` focuses on **complete Direct Message (DM) and Group Chat functionality** (threads, replies, reactions, edits, redactions, typing, receipts, presence, room management, media, server-side search, LiveKit voice/video calls, and native push notifications), deliberately deferring the Spaces hierarchy and waiting on `alkem-io/server-go#232` for the unified mention format.

This RFC documents the **verified protocol surface** of `alkem-io/server-go` and `alkem-io/client-web` as of 2026-12-15, answers the key backend-coordination questions (combined Matrix + GraphQL bearer access and push reuse), and defines the MVP milestones.

---

## 2. Verified `alkem-io/server-go` Protocol Audit

### 2.1 Matrix Client-Server Subset (`/_matrix/client`)
`server-go` serves a native Matrix Client-Server translation layer directly from PostgreSQL + Redis (no separate Synapse homeserver):

| Capability | Status in `server-go` | Notes for `amsg` |
|---|---|---|
| Discovery & Versions | `GET /.well-known/matrix/client`, `GET /versions` (`v1.1`–`v1.11`), `GET /v1/auth_metadata` | Advertises `io.element.e2ee.force_disable`. |
| Simplified Sliding Sync | `POST /unstable/org.matrix.simplified_msc3575/sync` | Native PostgreSQL `pg_current_snapshot()` + `LISTEN native_stream` + Redis typing wake. Works directly with `matrix-sdk-ui::SyncService` / `RoomListService`. |
| Classic Sync | `GET /v3/sync` | Also supported, but `amsg` standardizes on Simplified Sliding Sync (`MSC3575`). |
| Timeline & Pagination | `GET /v3/rooms/{roomId}/messages`, `…/event/{id}`, `…/context/{id}`, `GET /v1/rooms/{roomId}/relations/{id}`, `GET /v1/rooms/{roomId}/threads` | HMAC-signed opaque pagination tokens; up to 1,000 events/page; relations up to 3 levels deep. |
| Sending, Edits, Reactions, Redactions | `PUT /v3/rooms/{roomId}/send/{eventType}/{txnId}`, `PUT /v3/rooms/{roomId}/redact/{eventId}/{txnId}` | Idempotent via `txnId` (`dedupe_key` + `request_hash`). Max rendered event size 65,536 bytes. Edits only on sender's own `text` messages. |
| Typing, Receipts, Read Markers, Presence | `PUT …/typing/{userId}`, `POST …/receipt/{type}/{eventId}`, `POST …/read_markers`, `PUT /v3/presence/{userId}/status` | Receipts are monotone; supports per-room, main-timeline, and per-thread receipts. |
| Conversations & Moderation | `POST /v3/createRoom`, `leave`, `invite`, `kick`, `ban`, `unban`, `PUT …/state/m.room.name`, `m.room.avatar`, `m.room.power_levels` | DMs: unique per pair (`pair_key`), both admin. Groups: creator + 1..99 invitees (max 100), name 3–128 chars. Strict JSON decoding (rejects unknown fields!). |
| Account Data & Tags | `GET`/`PUT /v3/user/{userId}/account_data/{type}`, `m.fully_read`, `rooms/{roomId}/tags[/{tag}]` | `m.direct` maintained by server; room tags (`m.favourite`, `m.lowpriority`, custom tags) usable for Telegram-style pins/folders. |
| Media | `POST /_matrix/media/v3/upload`, `GET /v1/media/download/{server}/{id}`, `…/thumbnail/{server}/{id}`, `GET /v1/media/config` | **Important:** Media requests MUST send `Authorization: Bearer <token>` header; `?access_token=` query param is explicitly refused! Only local `mxc://<server>/<uuid>` accepted. |
| Search | `POST /v3/search` | Backed by Elasticsearch, re-authorized against PostgreSQL; supports `room_events`, `rooms`/`not_rooms`, `limit` (max 100), `event_context`. Strict request schema (only `content.body`, `order_by: recent`). |
| Calls (MatrixRTC / LiveKit) | `GET /unstable/org.matrix.msc4143/rtc/transports`, `GET /v3/voip/turnServer`, `POST /v3/user/{userId}/openid/request_token`, `m.call.member` state + `MSC4140` delayed events | Fully wired in `internal/adapter/matrixclient/calls.go` and `deploy/dev/compose.yml` (`livekit` + `lk-jwt-service`). |
| Profiles & Directory | `GET /v3/profile/{userId}`, `POST /v3/user_directory/search` | Used for finding people to start DMs/groups. |
| Matrix Pushers | `GET /v3/pushers` returns `{"pushers":[]}`; no `POST /v3/pushers/set` | Native push uses Alkemio GraphQL instead (see §3.2). |
| E2EE | Disabled (`io.element.e2ee.force_disable`, `m.room.encryption` refused) | Compile `matrix-sdk` without E2EE. |

### 2.2 Matrix ID Codec & Strictness Gotchas
- Every Matrix ID encodes a canonical lowercase dashed UUID: `@<uuid>:<server>`, `!<uuid>:<server>`, `$<uuid>`, `mxc://<server>/<uuid>`.
- **`server-go` rejects unknown JSON fields** on Matrix write routes (`DecodeStrictJSON`). `alkemio-matrix` integration tests must validate request payloads against `server-go` directly (and watch for any unstable extra fields emitted by newer `matrix-sdk` versions).

### 2.3 Alkemio GraphQL Surface Relevant to MVP
- `viewer { id actor { ... } matrix { userId sessionBaseUrl expiresAt } unread { notifications byCategory { category count } } pushSubscriptions { id transport status userAgent } secondFactorRequirement { covered deadline satisfied secondWayNeeded } }`
- `subscribePush(transport: String!, endpoint: String!, keys: JSON, userAgent: String): PushSubscription!`
- `unsubscribePush(id: UUID!): Boolean!`
- `resetPushBadgeCount: Boolean!`
- `resetConversation(id: UUID!): Room!` (for direct conversations with virtual contributors)
- `Room` (`kind`, `messageCount`, `lastMessageAt`, `can { createMessage react deleteAny }`)
- `mentionCandidates(room: UUID!, prefix: String!, first: Int!, after: String)` *(deferred until `server-go#232` lands)*

---

## 3. Answers to Key Backend Coordination Questions

### 3.1 Authentication & Combined Matrix + GraphQL Bearer Access

**Question:** Does `client-web` already have combined Matrix + GraphQL bearer access that `amsg` can reuse?

**Verified Answer: No — `client-web` uses an HTTP-only session cookie, not a bearer token, and current Matrix OAuth clients cannot call GraphQL.**

Exact mechanism verified in `server-go`:
1. **`client-web` (`alkemio-web-go`)** uses a Core BFF session cookie (`alkemio_session`) for both `/api/private/graphql` and `/_matrix/client` (with `X-Alkemio-Client: web`, `X-Alkemio-Client-Instance: <uuid>`, and `Origin == platform origin`). Even its mobile Capacitor shell uses `/api/auth/oidc/app-handoff` to establish a session cookie inside a WebView. Its OAuth consent rule (`oidc.consent/alkemio-web-go`) has scopes `openid profile email offline_access alkemio`, audience `["alkemio-web"]`, claims `["alkemio_actor_id", "email", "email_verified"]`, and **no** `urn:matrix:client:device:*` prefix.
2. **Stock Matrix OAuth clients** (`element-web`, `element-x-android`, etc. in `db/seed/attributes/attribute_type.tsv`) have `consent_ref: "matrix-device"`, `audience: ["urn:alkemio:matrix"]`, and **`claims: []`** (no `alkemio_actor_id` claim).
3. **GraphQL Bearer verification (`internal/adapter/http/middleware/bearer.go`)** checks:
   - Hydra JWKS signature, issuer, expiry
   - At least one `aud` in `BEARER_AUD_ALLOW_LIST`
   - Presence of the `alkemio_actor_id` claim in the JWT!
4. **Matrix Bearer verification (`internal/adapter/matrixclient/middleware.go` + `internal/app/oidc_matrix_auth.go`)** checks:
   - Live Hydra introspection (`active == true`, `token_use == "access_token"`)
   - Client is a declared `oidc.client` row with a `device_prefix` consent rule (`urn:matrix:client:device:<id>`)
   - Live `matrix_device_grant` row in PostgreSQL matching `(client_id, consent_request_id, device_id)`.

**Recommended Minimal `server-go` Addition (1 seed row — zero Go code changes expected!):**
Add a single declared `oidc.client` row `alkemio-messenger` in `db/seed/attributes/attribute_type.tsv` that satisfies **both** admission paths with **one** OAuth 2.0 PKCE token:
- `consent_ref`: `"matrix-device"` (provides `urn:matrix:client:api:*`, `urn:matrix:client:device:<device_id>`, `offline_access`, `urn:alkemio:act-as:*`)
- `claims`: `["alkemio_actor_id", "email", "email_verified"]` (already supported by `OIDCProvider.Hook` and `refreshGrant`!)
- `client.audience`: `["urn:alkemio:matrix", "alkemio-web"]` (or deployment-configured GraphQL bearer audience in `BEARER_AUD_ALLOW_LIST`)
- `client.redirect_uris`: `["io.alkem.messenger:/callback", "http://127.0.0.1/callback"]` (RFC 8252 native custom scheme + loopback for desktop)
- `token_endpoint_auth_method`: `"none"` (public native client with PKCE)
- `admission`: `"provisioned"` (or `"broker"` if using RFC 7591 registration)

*(Note: verify in `oidc_provider.go` whether `consent_ref: matrix-device` stamps `alkemio_actor_id` + `alkemio_authenticated_at` + `acr` on initial consent as well as refresh; see [`backend-coordination.md`](./backend-coordination.md) for the exact check list.)*

**Zero-backend-change dev fallback:** While prototyping before `alkemio-messenger` is seeded in `server-go`, `alkemio-auth` supports a dev mode that can authenticate Matrix against an existing Matrix client row (`element-x-android` / `element-web` redirect) or accept injected dev bearer tokens.

### 3.2 Push Notifications Reuse (`APNs` & `FCM`)

**Question:** How much of `server-go`'s existing iOS/Android push mechanism can we reuse?

**Verified Answer: Almost all of it! `server-go` already implements native APNs and FCM push delivery + GraphQL registration + conversation message triggers.**

What already works in `server-go` today:
- **Adapters**: `internal/adapter/push/apns.go` (APNs HTTP/2 JWT ES256, `apns-id` idempotency, badge count, automatic `410 Gone` / `BadDeviceToken` suppression) and `internal/adapter/push/fcm.go` (FCM HTTP v1 API via Google Service Account).
- **Seeded transports**: `push/transport.apns` (`class: native, adapter: apns`) and `push/transport.fcm` (`class: native, adapter: fcm`).
- **GraphQL API**: `subscribePush(transport: "apns" | "fcm", endpoint: "<deviceToken>", userAgent: "...")`, `unsubscribePush(id)`, `resetPushBadgeCount`, `viewer.pushSubscriptions`.
- **Chat triggers**: `core.user_conversation_message_direct` (`push: true`, digest quiet `5s`, max `60s`) and `core.user_conversation_message_group` (`push: true`, digest quiet `5s`, max `120s`) are already wired to `chat.message.changed.v1`.
- **Matrix pushers**: `/_matrix/client/v3/pushers` is intentionally unimplemented (`[]`), so using Alkemio's native GraphQL push path avoids running Sygnal altogether.

**Small `server-go` additions needed as `amsg` reaches iOS/macOS/Android push + calls:**
1. **Separate APNs topic (bundle ID) for `amsg`**: `push.APNs` currently has a single `APNS_TOPIC` (the main Alkemio mobile app bundle ID). Because `amsg` is a dedicated app with its own Apple bundle ID (`io.alkem.messenger`), `server-go` needs an additional APNs transport (e.g. `apns_amsg` / `apns_macos` or per-app topic map) so APNs accepts pushes for `amsg` devices without breaking the main Alkemio app.
2. **Structured room/event metadata in push payload**: Current APNs/FCM payloads carry `{title, body, url, badge}`. Adding `room_id` and `event_id` (or parsing a canonical deep-link `url` format) enables `amsg` to jump directly into the conversation and trigger background sync on tap.
3. **Incoming call push (VoIP / high-priority data)**:
   - iOS requires **PushKit VoIP push** (`apns-push-type: voip`, `apns-topic: <bundle-id>.voip`) to wake CallKit reliably.
   - Android requires a **high-priority FCM data-only message** (`android.priority: "high"`) to ring `TelecomManager`.
   - `server-go` already records `call_notify` (`m.call.notify`) events — wiring `call_notify` into an immediate (non-digested) high-priority push / VoIP push delivery is a clean, bounded backend task.
4. **Per-room mute consistency**: Verify whether Matrix room mute rules (`m.push_rules` / per-device notification settings) suppress `user_conversation_message_*` pushes; if not, add that check so muting a chat in `amsg` silences push notifications.

### 3.3 Mentions (`alkem-io/server-go#232`)
Per issue `#232`, `server-go` and `client-web` are converging on standard Matrix mentions (`m.mentions.user_ids` + `formatted_body` `https://matrix.to/#/@<uuid>:<server>` pill + readable plain `body`).
- **MVP plan**: Do not implement legacy `[@Name](/user/slug)` parsing or autocomplete yet.
- **Forward-compatible core**: `alkemio-domain::MessageBody` includes `plain: String`, `html: Option<String>`, and `mentions: Mentions { user_ids: Vec<ActorId>, room: bool }`. Once `#232` lands, `amsg` wires `mentionCandidates` GraphQL autocomplete and renders/emits standard Matrix pills with zero domain refactoring.

---

## 4. MVP Functional Scope (DMs & Group Chats — Complete)

### Must-Have for MVP
1. **Account & Session**: OIDC PKCE sign-in via system browser, 2FA/passkey/social handled by Kratos, token refresh, session restore on relaunch, multi-device list (`GET /v3/devices`), clean sign-out (revokes device grant + unsubscribes push).
2. **Chat List (Telegram-grade)**:
   - Unified DM & Group list ordered by latest activity, instant render from local cache.
   - Unread counts, mention badges, draft indicator, last message preview, typing indicator in list row, online/presence dot.
   - Pinning / Favorites (`m.favourite`), Mute, Archive/Low-priority (`m.lowpriority`), local/synced filter tabs (All, Unread, Direct, Groups).
3. **Conversation Timeline**:
   - Text & formatted (Markdown -> HTML) messages, link previews (local metadata), optimistic send + retry/cancel on failure.
   - **Replies** (`m.in_reply_to`) with quoted preview & jump-to-original.
   - **Threads** (`m.thread`): thread badge/counter on root messages, dedicated thread panel (desktop) / thread view (mobile), per-thread read receipts & unread counts.
   - **Reactions** (`m.annotation`): grouped emoji pills, quick picker, toggle add/remove (redaction).
   - **Edits** (`m.replace`) with "edited" indicator, **Redactions** (delete own message, or delete any if `power_level >= 50`).
   - **Read Receipts & Read Markers** (`m.read`, `m.read.private`, `m.fully_read`), "unread messages" divider, jump-to-bottom FAB with unread count.
   - **Typing Indicators** & **Presence** (`online`, `unavailable`, `offline`, `last_active_ago`).
4. **Media & Attachments**:
   - Upload & send images, files, audio/voice notes, video (`POST /_matrix/media/v3/upload` + `m.image`/`m.file`/`m.audio`/`m.video`).
   - Authenticated download & thumbnail caching (`Authorization: Bearer` header, disk LRU cache).
   - Inline image lightbox, video/audio playback, drag-and-drop & clipboard paste (macOS), media gallery in room inspector.
5. **Conversation Management**:
   - Start DM (directory search via `POST /v3/user_directory/search`, opens existing DM if pair exists).
   - Create Group (name 3–128 chars, topic, avatar, 1–99 invitees).
   - Group Info & Moderation: edit name/avatar, view roster & roles, invite/kick/ban/unban, promote/demote (`m.room.power_levels`), leave conversation.
   - Virtual contributor DM support: `resetConversation` action via GraphQL when chatting with a VC actor.
6. **Search**:
   - Local instant filter for chat list & cached messages.
   - Global & in-room server-side full-text message search via `POST /_matrix/client/v3/search` with surrounding context & jump-to-message.
7. **Voice & Video Calls**:
   - 1:1 and group calls via MatrixRTC (`MSC4143` + `MSC4140` delayed leave + OpenID token -> `lk-jwt-service` -> native LiveKit SDK).
   - Active-call banner in room, mute/camera/screen-share (macOS), participant grid, CallKit (iOS) / TelecomManager (Android).
8. **Push Notifications**:
   - Native APNs (macOS + iOS) & FCM (Android) via `subscribePush` / `unsubscribePush` / `resetPushBadgeCount`.

### Explicitly Out of Scope for MVP (Architected, Not Yet Exposed in UI)
- **Spaces & Forums hierarchy UI** (`Space -> Subspace -> Forum / Forum Category -> Updates / Comments` rooms): filtered out of the MVP UI, **but** both `alkemio-domain` (`HierarchyNode`, `SpaceNode`, `ForumNode`, `RoomContext`, multi-level parent chains) and the native shell navigation architecture (left rail + tree-capable sidebar + room breadcrumbs) are built from Day 1 to support multi-level Space/Forum hierarchies without refactoring.
- **Mentions composer & legacy `[@Name](/user/slug)` rewriting** — waiting for `alkem-io/server-go#232`.
- **End-to-end encryption** — disabled on server.
- **Calendar, Tasks, Whiteboards, Memos** — post-MVP modules plugging into `alkemio-core` + `alkemio-graphql` and the navigation rail/tab bar.

---

## 5. Implementation Milestones

| Milestone | Deliverable | Exit Criteria |
|---|---|---|
| **M0: Foundation & Prototype** *(current)* | Architecture/RFC docs, Rust workspace (`amsg-*`), `matrix-sdk` + `alkemio-graphql` + `alkemio-ffi` UniFFI prototype compiling & tested. | `cargo test` passes; Swift bindings generate cleanly via `uniffi-bindgen`. |
| **M1: Auth + Live Sync + Core Engine** | Working OIDC PKCE login against dev `server-go`, Simplified Sliding Sync (`MSC3575`), DM/group room list, timeline read/send/edit/react/redact/reply/thread, media upload/download, search. | End-to-end CLI/integration test against local `server-go` dev stack passes. |
| **M2: macOS Native Shell (MVP Alpha)** | SwiftUI macOS app over `alkemio-ffi` XCFramework: Telegram-style 3-column UI, Keychain, `ASWebAuthenticationSession`, media cache/upload, threads, search, desktop notifications. | Daily-drivable macOS messenger for DMs & groups against Alkemio dev/staging. |
| **M3: Calls + Push + Polish** | MatrixRTC + LiveKit Swift SDK calls, APNs push integration (with minimal `server-go` APNs topic/call-push PR), room moderation, virtual contributor reset. | Audio/video calls work between `amsg` macOS and `client-web`/Element; pushes deliver reliably. |
| **M4: iOS / iPadOS Shell** | Reuse `AlkemioAppleKit` + `alkemio-ffi` XCFramework; add iOS navigation, PushKit/CallKit, Notification Service Extension. | TestFlight build running on iPhone & iPad. |
| **M5: Android Shell** | Jetpack Compose app over `alkemio-ffi` Kotlin bindings; Custom Tabs OAuth, FCM push, LiveKit Android + TelecomManager. | Internal Android build with parity to iOS/macOS MVP. |
| **M6: Post-MVP Evolution** | Mentions (post `#232`), Spaces hierarchy & content rooms, Windows/Linux native shells, Calendar/Teams-style workspace modules. | Incremental feature flags in `alkemio-core`. |
