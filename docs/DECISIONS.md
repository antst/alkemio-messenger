# Architecture Decision Records (`DECISIONS.md`)

## ADR-0001: Native UI Shells over Shared Rust Core via UniFFI
- **Date:** 2026-12-15
- **Status:** Accepted
- **Decision:** Build a complete platform-independent Rust core ("TDLib in Rust") exposed over UniFFI (`alkemio-ffi`) to fully native platform UI shells: macOS (SwiftUI) -> iOS/iPadOS (SwiftUI, sharing `AlkemioAppleKit`) -> Android (Jetpack Compose) -> Windows/Linux.
- **Rationale:** Delivers Telegram-grade snappiness, OS integration (Keychain, PushKit/CallKit, TelecomManager, LiveKit native audio/video), and avoids maintaining business logic in 5 UI languages.

## ADR-0002: Selective Reuse of `matrix-sdk` (E2EE Disabled) + Custom Rust Core Crates
- **Date:** 2026-12-15
- **Status:** Accepted
- **Decision:** Compile `matrix-sdk` with `default-features = false` (no E2EE/Olm/Megolm, matching `server-go`'s `io.element.e2ee.force_disable`). Use `matrix-sdk` selectively for Simplified Sliding Sync (`MSC3575`) and Ruma/state primitives, while building our own `alkemio-store`, `alkemio-auth`, `alkemio-matrix` strict-JSON ops, `alkemio-graphql`, and `alkemio-core` crates.
- **Rationale:** Element X crates assume thick Swift/Kotlin app layers and do not cover Alkemio GraphQL, Alkemio's strict JSON/Bearer media rules, or future Calendar/Activity/Spaces modules.

## ADR-0003: Single Combined OAuth 2.0 PKCE Bearer Token for Matrix + GraphQL
- **Date:** 2026-12-15
- **Status:** Accepted (tracked in `alkem-io/server-go#263`)
- **Decision:** Authenticate `amsg` via RFC 8252 OAuth 2.0 + PKCE against Ory Hydra using a single `alkemio-messenger` OIDC client carrying `matrix-device` consent + `alkemio_actor_id` claim + GraphQL bearer audience, serialized behind `alkemio-auth::TokenManager`'s single-flight refresh lock.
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

## ADR-0006: Read-Only Push Verification on Lost `subscribePush` Responses (Pending `server-go#270`)
- **Date:** 2026-12-16
- **Status:** Accepted (server-side closure tracked in `alkem-io/server-go#270`)
- **Decision:** On `subscribePush`, `alkemio-core` embeds a globally unique `[alkemio-reg:<uuid>]` tag in `userAgent`. If the HTTP response is lost before the subscription UUID is observed, logout/switch cleanup performs **read-only** `viewer.pushSubscriptions` lookup (never replaying `subscribePush`), deletes any matching non-active row via `unsubscribePush(id)`, and clears the pending record when no matching row exists.
- **Rationale:**
  - Replaying `subscribePush` during cleanup is unsafe against `server-go`'s `push.sql:16` / `notification_device.go:85` because `ON CONFLICT(endpoint)` can overwrite another account's binding and `TrimPush` can evict unrelated devices.
  - Keeping an empty `viewer.pushSubscriptions` lookup unresolved would permanently break `logout()` after any genuine pre-commit transport/5xx failure of `register_push_token`.
  - Two residual distributed races — (a) a proxy dropping the response while `server-go` commits after `viewer.pushSubscriptions` ran, and (b) another client instance of the same user re-registering the same endpoint between lookup and `unsubscribePush(id)` — cannot be closed purely client-side without server-side Matrix-device binding or CAS deletion on `unsubscribePush`, which is tracked explicitly in `alkem-io/server-go#270`.

## ADR-0007: Native Alkemio GraphQL for Rich Actor Profiles & Own-Profile Editing
- **Date:** 2026-12-16
- **Status:** Accepted
- **Decision:** Keep Matrix Sliding Sync (`m.room.member` / `/_matrix/client/v3/profile`) strictly as the lightweight `{displayName, avatarMxc}` projection for fast chat list rows and timeline bubbles. Route rich actor profile viewing (Users, Virtual Contributors / AI Agents, Organizations via `node(id)` / `viewer`) and own-profile editing (`updateActor`, `upsertLink`, `deleteLink`, `setLabels`) through native Alkemio GraphQL (`alkemio-graphql` -> `alkemio-core` -> `alkemio-ffi`).
- **Rationale:** Verified against `alkem-io/server-go` (`internal/adapter/graphql/schema/actors.graphql` vs `internal/adapter/matrixclient/profile_test.go`): `server-go`'s Matrix profile route is read-only (`displayname` + `avatar_url`), whereas Alkemio GraphQL already exposes full profile metadata, `can.update` / PII authz gating, Agent `modelCard`/`kind`, and `updateActor` mutations over the same combined `#263` bearer token.

## ADR-0008: 2-Mutex WAL `TokenManager`, UUID-Keyed Staged Publication & Explicit Quit Bounds
- **Date:** 2026-12-16
- **Status:** Accepted
- **Decision:**
  - `alkemio-auth::TokenManager` uses a strict 2-mutex hierarchy (`admission -> state`, detached refresh tasks acquire `state` only), enforces single-writer store ownership (`StoreWriterLease` keyed by `SecureStore::writer_scope_id()` / pointer, paired with OS `flock` locks in `MessengerEngine`, `alkemio-cli::ProfileLock`, and `KeychainSecureStore`), and persists self-contained `StoredSessionRecord` (`session` + `oauth_client_id`) in unique per-publication keys (`amsg.auth.session.slot.<uuid>`) selected by one authoritative selector (`amsg.auth.session.head`), with transparent read/upgrade compatibility for both legacy `v1` and fixed-slot `.a`/`.b` profiles.
  - **Staged publication boundary (`PublishGate` CAS)**: logins and account switches stage incoming credentials into a fresh unreferenced UUID slot, atomically claim publication (`Open -> Publishing`), and then write `head`. Lock-free `force_shutdown()` ("Quit Anyway") advances `Open -> Closed` or `Publishing -> ClosingAfterPublish`: any uncommitted login stopped before publication claim stays invisible to restore, whereas a login already admitted to publication completes its irrevocable commit boundary (and is never revoked).
  - **SQLite retirement boundary (`LocalStore::retire_lock_free` + `sqlite3_commit_hook`)**: every `LocalStore` installs a native `sqlite3_commit_hook` checking `retired: Arc<AtomicBool>`. Every retirement path (account switch, sign-out, graceful shutdown synchronously before spawning teardown, and `force_shutdown()`) sets `retired = true` and calls `sqlite3_interrupt()` without blocking on SQLite or WAL checkpoints. Any uncommitted transaction reaching `sqlite3_commit_hook` after `retire_lock_free()` is atomically converted by SQLite into `ROLLBACK` (`SQLITE_CONSTRAINT_COMMITHOOK`), whereas a transaction that already passed `sqlite3_commit_hook` into SQLite's OS WAL commit write completes its irrevocable commit boundary without blocking `force_shutdown()` (identical to `PublishGate` for Keychain writes; per-account SQLite files remain isolated under `accounts/<server>/<actor>/`).
  - **Selector rollback & deferred revocation**: uncertain `head` writes preserve exact rollback targets (`HeadTarget::Absent` vs `HeadTarget::Present(Head)`) so rollback never masks a valid legacy `v1` credential, and active-slot refresh WAL/commit operations never erase a pending `RestoreHead` state. If immediate rollback fails, `alkemio-core` retains the rejected login grant handle until `TokenManager` confirms `RestoreHead` succeeded on disk, then promotes it into `pending_login_revocations` so neither a restorable credential is revoked nor a rolled-back live grant is leaked.
  - **In-place refresh WAL**: refresh write-ahead invalidation (`refresh_token: None`) and successful rotation update the active `amsg.auth.session.slot.<uuid>` in place (keeping its slot ID and `head` untouched). Restore reads ONLY the selected slot (never scanning unreferenced slots or falling back to legacy keys once `head` exists).
  - Synchronous `SecureStore` I/O runs inside `spawn_blocking` while holding `OwnedMutexGuard<TokenState>` so Tokio shutdown timers stay responsive even if OS Keychain blocks. `FileSecureStore` is a pure atomic KV store with zero implicit profile-binding side-effects, while honoring legacy `amsg.cli.profile_binding.v1` bindings before migrating legacy `v1` CLI profiles.
  - `OidcClient::hardened()` disables redirects (`redirect::Policy::none()`), disables automatic retries (`retry::never()`), applies short-lived OAuth RPC timeouts (`10s` connect / `30s` total), and classifies ONLY HTTP `400` with parsed JSON `error == "invalid_grant"` as `TokenEndpointError::InvalidGrant`.
  - Graceful `MessengerEngine::shutdown_with_timeout(timeout)` drains in-flight `complete_login()` exchanges, flushes recoverable dirty Keychain state (including `RestoreHead`) first, promotes reconciled rejected login grants and retries pending aborted-login `/v3/logout` revocations via shared detached `InFlightSlot` execution, surfaces sticky unconfirmable warnings until acknowledged by explicit `force_shutdown()`, and bounds final worker teardown within the same deadline. macOS `applicationShouldTerminate` passes a `5s` graceful timeout and presents a native `NSAlert` (`Retry` / `Cancel` / `Quit Anyway`), where `Quit Anyway` invokes strictly non-blocking `force_shutdown()`.
- **Rationale:** Ory Hydra treats any reuse of a rotating refresh token as theft and revokes the entire device grant, while an in-flight synchronous OS Keychain syscall cannot be cancelled mid-write. UUID-keyed staged publication with an explicit CAS publication boundary, rollback-aware deferred revocation, typed `invalid_grant` classification, detached single-flight revocation, and sticky terminal warnings eliminate silent token replay, ghost logins, concurrent Keychain slot collisions, and macOS quit hangs with minimal state.

## ADR-0009: GraphQL-Driven Content Discovery & Client-Controlled Matrix Room Subscriptions (Conversations-Only Default)
- **Date:** 2026-12-16
- **Status:** Accepted (target wire scoping & strict guarantee pending `alkem-io/server-go#283`)
- **Decision:**
  - **Target default sync scope (pending `server-go#283`) is strictly Conversations only (DMs & Group chats).** Non-conversation rooms (Spaces, Space Updates, Forums, Callouts, Posts, Calendar Events) are NOT synced over the wire or shown unless the user explicitly enables them in local client settings.
  - **GraphQL owns Alkemio domain structure & discovery** (Spaces, Subspaces, Updates, Forums, Callouts, Posts, Calendar Events, titles, permissions, and each item's Matrix `Room.id`) rather than duplicating Alkemio's content taxonomy into Matrix state events.
  - **Matrix owns real-time messaging & sync** for Conversations plus only the specific content `Room.id`s resolved via GraphQL from the user's local preferences (via MSC4186 `room_subscriptions` once `server-go#283` lands).
  - **Target local granular control (post-MVP, 2-tier settings):** Global toggles per content category (Updates, Forums, Callouts, Posts, Calendar Events — all off by default) plus optional per-Space overrides (Off / Follow Global / Custom categories). Enabled content rooms appear under the dedicated `Spaces` / `Calendar` rail sections, keeping `Chats` strictly Telegram-clean (DMs & Groups).
  - **Current MVP behavior (until `server-go#283` lands):** `alkemio-matrix` excludes `m.space` on the wire (`not_room_types: ["m.space"]`) and filters out non-conversation content rooms carrying `io.alkemio.room_context` during `snapshot_rooms_from(..., false)` before storing into `alkemio-store` (`WHERE r.kind IN ('direct', 'group')`). Note: other content rooms that the deployment does not exclude via `matrix_excluded_content_room_categories` can still arrive on Sliding Sync, and a content room whose owning Space is hidden (so `server-go` omits `io.alkemio.room_context`) cannot be distinguished purely client-side until `server-go#283` adds server-side conversations-only list scoping.
- **Rationale:** Matches `client-web`'s model (keeps `matrix_excluded_content_room_categories` for stock Element clients while letting Alkemio's own native client control content opt-in locally), leverages GraphQL for rich hierarchy/taxonomy without inventing Matrix extensions, and keeps daily messaging fast and noise-free by default.

## ADR-0010: Markdown Inline Precedence — CommonMark Section 6.1 Code Spans Before Spoilers & Emphasis
- **Date:** 2026-12-16
- **Status:** Accepted
- **Decision:** In `alkemio-domain::formatting`, Markdown inline parsing follows **CommonMark Section 6.1** strictly: matched backtick code spans (`` `...` ``, ```` ``...`` ````, etc.) are tokenized first and have higher precedence than **all** other inline delimiters (`**`, `*`, `~~`, `<u>`, `[label](url)`, and `||...||` spoilers). `||...||` spoiler pairing runs strictly on `||` delimiters outside code spans, wrapping cleanly across interleaved `[Text, Code, Text]` tokens so valid code inside a spoiler (e.g. `` ||secret `token_123` here|| ``, `` ||prefix `a || b` suffix|| ``) stays masked while `||` inside a code span (e.g. `` `a || b || c` ``) stays literal code. Messages originating as Matrix HTML (`org.matrix.custom.html`) continue to honor explicit `<span data-mx-spoiler>` boundaries regardless of nested `<code>` or `<pre>` tags.
- **Rationale:** Matches CommonMark, Discord, and Element; guarantees a single unambiguous, zero-heuristic, strict-O(N) 2-stage inline parser (`split_inline_code` -> `pair_spoilers_across_tokens`); and eliminates the mathematically impossible ambiguity of trying to make unmatched literal backticks inside `||...||` override CommonMark code-span pairing when a later code span appears on the same line.

## ADR-0011: Rust-Owned Avatars/Monograms, Actor Profile Cache, and Bounded Idempotent Outbox Retries
- **Date:** 2026-12-17
- **Status:** Accepted
- **Decision:**
  - **Rust core owns all avatar resolution & fallback presentation (`alkemio-domain::avatar`, `alkemio-matrix`, `alkemio-store`, `alkemio-ffi`)**:
    - For `RoomKind::Direct`, `alkemio-matrix::project_room` falls back to Sliding Sync `heroes[].avatar_url` when `m.room.avatar` is absent (matching `alkem-io/server-go`), persisting the peer avatar in SQLite `rooms` so DMs render real photos immediately on cold launch across every native shell.
    - Deterministic `avatar_monogram` (1–2 uppercase initials for DMs/users/named rooms; up to 3 hero first-name letters for `RoomDisplayName::Calculated` unnamed dynamic groups) and `avatar_color_index` (64-bit FNV-1a modulo `AVATAR_PALETTE_SIZE = 8`) are computed in `alkemio-domain` and exposed on `RoomSummary`, `TimelineItem`, `RoomMember`, `UserDirectoryEntry`, `ActorProfile`, and `ReactionSender`.
    - Lightweight actor profiles (`actor_profiles` table in `alkemio-store`) are populated from Sliding Sync `heroes` + live `m.room.member` (`join`/`invite`), `list_members`, `search_users`, `get_profile`, and GraphQL profile display names (without clobbering cached Matrix `avatar_mxc`), hydrating `TimelineItem` (`sender_name`, `sender_avatar_mxc`, `sender_avatar_monogram`, `sender_avatar_color_index`) and `ReplyPreview.sender_name` across all reads so UI shells remain thin.
  - **Bounded automatic outbox retries on transient server windows (`alkemio-core`, `alkemio-matrix`)**:
    - `alkemio-core`'s shared `reqwest::Client` sets `User-Agent: AlkemioMessenger/<version> (+https://alkem.io)` and `connect_timeout(10s)`.
    - `alkemio-matrix::http` and `alkemio-graphql` summarize HTML error pages (including Traefik `503` `data-alkemio-maintenance` fallbacks) and map `502`/`503`/`504` to `DomainError::Unavailable`, parsing integer-second `Retry-After` headers (capped at `60s`).
    - `drain_outbox_once` schedules non-blocking SQLite-backed retries (`state = 'pending'`, `retry_count`, `next_retry_at_ms`) **strictly for idempotent `PUT .../{txn_id}` send phases** (never auto-retrying non-idempotent `POST /_matrix/media/v3/upload`, while reusing persisted `uploaded_mxc` once upload succeeds) on `Unavailable`, `Network`, and `RateLimited` errors over `[500ms, 1500ms, 3000ms, 6000ms]` (4 retries / ~11s total window, honouring `Retry-After` up to `30s` per attempt) so unrelated rooms drain immediately without head-of-line blocking and users can cancel waiting sends during backoff.
- **Rationale:** Keeps macOS, iOS, Android, Linux, and Windows shells thin and visually identical; hides brief single-replica Core readiness drops / rolling restarts (diagnosed with `seed@yolo5`) identically to `matrix-rust-sdk`'s send queue while still surfacing real prolonged outages cleanly within ~11s without leaking raw HTML.

## ADR-0012: Native Timeline Container (`NSTableView` on macOS, `UICollectionView` on iOS) Replacing SwiftUI `ScrollView`/`LazyVStack`
- **Date:** 2026-12-19
- **Status:** Accepted
- **Decision:**
  - Replace SwiftUI's `ScrollView` + `LazyVStack` + `ScrollViewProxy` timeline container in `AlkemioAppleKit` with a dedicated native container (`NativeTimelineListView.swift`): **`NSScrollView` + `NSTableView`** (hosting SwiftUI `MessageRowView` cells via `NSHostingController`) on macOS, and **`UICollectionView` + `UICollectionViewDiffableDataSource` + `UIHostingConfiguration`** on iOS/iPadOS, sharing pure viewport/anchoring math in `TimelineViewportPlanner`.
  - **Synchronous top-edge anchor restoration (`0.0pt` exact):** Before applying any timeline diff (older-history prepend, live edit, reaction, link-preview expansion, or upload confirmation), the coordinator captures visible top-edge anchors (`VisibleTimelineAnchor { messageId, offsetFromViewportTop }`) synchronously inside the same layout transaction and restores the surviving anchor's exact vertical offset (`newRowMinY - offsetFromViewportTop`) without animation.
  - **Single viewport-verified owner of automatic read receipts:** `NativeTimelineListView` is the sole emitter of automatic bottom-reached read receipts (`onReachedBottom`), gated by active foreground/visible window state (`NSApp.isActive` + visible unoccluded key/main window on macOS; `foregroundActive` + visible window on iOS), non-interacting scroll state (`!isUserLiveScrolling` on macOS; `!(isDragging || isDecelerating)` on iOS), and completed programmatic scroll settlement (presentation-layer synced on invalidation).
  - **Monotonic nonce-fenced explicit message jumps:** Reply quotes and search hits drive `scrollToMessageNonce: UInt64` with explicit coordinator settlement (`onDidScrollToMessage` -> starts highlight fade timer only after jump settles) and cancellation (`onCancelScrollToMessage` -> immediately clears highlight and tail-animation suppression), while preserving unloaded jumps during trackpad or mouse-wheel pagination.
- **Rationale:** SwiftUI `ScrollView`/`LazyVStack`/`ScrollViewProxy` cannot synchronously inspect visible top-edge row geometry inside the same layout pass as a prepend or prevent `.defaultScrollAnchor(.bottom)` from racing with programmatic anchor restoration on tall rows and variable-height async media/previews. Moving to native `NSTableView` / `UICollectionView` (matching Telegram macOS/iOS and Element X) eliminates scroll-jump bugs at the root while keeping SwiftUI `MessageRowView` for message rendering.
