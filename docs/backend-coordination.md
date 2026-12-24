# Backend Coordination Checklist (`alkem-io/server-go`)

`amsg` is designed to work against `alkem-io/server-go` with **minimal, surgical backend additions**. Below is the exact list of verified gaps discovered during our `server-go` audit, ordered by when `amsg` needs them.

## 1. Combined Matrix + GraphQL OAuth Client (Needed for M1/M2)

- **Tracking Issue:** https://github.com/alkem-io/server-go/issues/263 (**Merged** on `alkem-io/server-go develop` via PR `#271`, commit `4298429`; live e2e verified with `alkemio-cli`)
- **Approved Contract (via `seed@yolo5` & `seed/messenger-login@yolo5`):**
  - Provisioned public PKCE client `alkemio-messenger` carrying Matrix (`urn:alkemio:matrix`) + GraphQL (`alkemio-web`) audiences and identity claims (`alkemio_actor_id`, `email`, `email_verified`).
  - Authorize request sends **only** `scope="urn:matrix:client:api:* urn:matrix:client:device:<fresh-uuid>"` (no `offline_access`, `openid`, `profile`, `email`, or `act-as`; the server grants `offline_access` and both audiences automatically; requesting `offline_access` fails consent with `access_denied`).
  - Redirect URIs: custom scheme `io.alkem.messenger:/callback` + desktop loopback (`http://127.0.0.1/callback`, RFC 8252 any port); shows the sign-in consent screen (`Continue to Alkemio Messenger?`) on every sign-in until verified HTTPS Universal/App Links exist.
  - Access token lifetime 10 min; refresh token 14 days, rotating. Per prerequisite `alkem-io/server-go#267` (which supersedes the older public `develop` consent-time activation), the Matrix device becomes live at the token endpoint code exchange rather than at authorize/consent; as measured by `seed/messenger-login@yolo5` on the `#263` Hydra/Kratos prototype stack, a superseded code exchange (or revoked device / reused refresh token) returns HTTP `400` `error=invalid_grant`, which `alkemio-auth` maps immediately to `DomainError::Unauthenticated` without retrying that token request (note: the Sliding Sync loop currently retries token acquisition after backoff until stopped/re-authenticated).
  - Logout (`POST /_matrix/client/v3/logout`) revokes the Matrix device grant immediately; the GraphQL access token expires naturally (10 min).
- **Acceptance Sign-In Matrix Gate (approved via `seed@yolo5`):**
  - Always use the system browser (`ASWebAuthenticationSession` on macOS/iOS, Custom Tabs on Android, default browser + loopback on desktop) — **never** an embedded WebView.
  - Once running against acceptance, test **Microsoft, LinkedIn, GitHub, and Cleverbase** on real iOS and Android devices, specifically checking providers that hand off to native apps so the return callback does not strand in the default browser; report each Provider × Platform as PASS or exact failure point.
- **Status:** Shipped on `server-go develop` (`4298429`); verified end-to-end with `alkemio-cli e2e-headless` (authorize, code exchange, `whoami`, Matrix Classic + MSC4186 Sliding Sync, GraphQL `viewer` + push subscribe/unsubscribe, single-use refresh rotation, logout + `400 invalid_grant` revocation).

## 2. Multi-App APNs Topic & Rich Push Payload (Needed for M3/M4)

- **Tracking Issue:** https://github.com/alkem-io/server-go/issues/264
- **Why:** `internal/adapter/push/apns.go` currently sends with one static `APNS_TOPIC` (the main Alkemio mobile app bundle ID), and push payloads contain only `{title, body, url, badge}`.
- **Minimal change:**
  1. Support an `amsg` APNs transport (e.g., `transport.apns_amsg` or an app-scoped topic config) bound to `amsg`'s Apple bundle ID (`io.alkem.messenger`) so both the main Alkemio app and `amsg` can receive APNs pushes concurrently.
  2. Include structured `room_id` and `event_id` fields in APNs/FCM push data payloads for conversation notifications so tapping a push opens the exact room/message without parsing web URLs.
  3. Confirm Matrix room mute rules (`m.push_rules` / per-room notification settings) suppress `user_conversation_message_direct` / `user_conversation_message_group` push deliveries.
- **Behavior in `alkemio`:** Per-room mute syncs cross-device with `client-web` and Element via standard Matrix override push rules (`PUT`/`DELETE /_matrix/client/v3/pushrules/global/override/{roomId}` + `m.push_rules` global account data delivered in Sliding Sync, supported on `server-go` `push_rules.go`). `#264` remains open specifically for multi-app APNs topics, structured push payloads, and remote APNs/FCM mute suppression.

## 3. Incoming Call Push (`VoIP` APNs + High-Priority FCM) (Needed for M3/M4/M5)

- **Tracking Issue:** https://github.com/alkem-io/server-go/issues/265
- **Why:** Native CallKit (iOS) requires PushKit VoIP pushes (`apns-push-type: voip`, `apns-topic: <bundle-id>.voip`), and Android `TelecomManager` requires high-priority FCM data messages to ring when the app is backgrounded/terminated.
- **Minimal change:**
  1. Wire `call_notify` (`m.call.notify`) outbox/notification handling to an **immediate** (non-digested) push delivery carrying `{type: "call", room_id, call_id, caller_id, caller_name}`.
  2. Support `transport.apns_voip_amsg` (`apns-push-type: voip`, `apns-topic: <bundle-id>.voip`) for iOS PushKit tokens and `android.priority: "high"` data messages for FCM.

## 4. Matrix Voice-Note Marker & Formatted Media Captions (Needed for Voice Notes)

- **Tracking Issue:** https://github.com/alkem-io/server-go/issues/266
- **Why:** `internal/adapter/matrixclient/send_content.go` currently rejects `org.matrix.msc3245.voice` and `format`/`formatted_body` on media messages (`DecodeStrictJSON`).
- **Behavior in `amsg` until merged:** `alkemio-matrix` strictly omits those fields on media sends so every upload/send succeeds against pinned `server-go`.

## 5. Unified Mentions (`alkem-io/server-go#232`)

- **Status:** Shipped on `alkem-io/server-go develop` (verified against `internal/adapter/matrixclient/send_content.go` `1b8768b` — accepts `m.mentions` with strict JSON fields `user_ids` and `room` on `sendText`, `sendMedia`, and `editText` `m.new_content`, rejecting unknown fields, `null`s, non-UUIDs, and duplicate `user_ids`).
- **Behavior in `alkemio`:** `alkemio-matrix` deduplicates `user_ids`, omits `"user_ids"` when empty and `"room"` when `false`, and omits `"m.mentions"` completely when empty so older production servers without `#232` remain 100% compatible; incoming `"m.mentions"` is decoded into `MessageBody.mentions` and exposed on `FfiTimelineItem`. No legacy `[@Name](/user/slug)` compatibility code is built into `amsg`.

## 6. Push Subscription Atomic Logout Cleanup (`alkem-io/server-go#270`) (Needed for M3/M4 — Native Push Release Gate)

- **Tracking Issue:** https://github.com/alkem-io/server-go/issues/270
- **Milestone Dependency:** Required backend release gate for **WP-M3** (and **WP-M4** / **WP-M5**) before native push registration is enabled for MVP sign-out acceptance (`RFC-0001` §4.1: clean sign-out unsubscribes push without leaving a signed-out endpoint subscribed or deleting another active instance's renewed binding).
- **Why:** Verified against `internal/adapter/postgres/queries/push.sql:16,46` and `internal/app/notification_device.go:73`:
  1. `subscribePush` has no server-side Matrix-device revocation fence or idempotency check, so after a proxy drops the HTTP response while `server-go` is still committing, a client cannot distinguish a pre-commit failure from a late commit via `viewer.pushSubscriptions`.
  2. `UpsertPushSubscription` preserves `push_subscription.id` on `ON CONFLICT(endpoint)` while `DeletePushSubscription` (`unsubscribePush(id: UUID!)`) checks only `(id, user_id)` with no compare-and-swap predicate (`expectedUserAgent` / `device_id`), so a concurrent re-registration of the same endpoint by another client instance for the same user can be deleted by an older session's `unsubscribePush(id)`.
- **Behavior in `alkemio` until merged (ADR-0006):** `alkemio-core` embeds a unique `[alkemio-reg:<uuid>]` marker in `subscribePush.userAgent`, uses read-only `viewer.pushSubscriptions` matching + `unsubscribePush(id)` for ambiguous lost-response registrations (never replaying `subscribePush`, avoiding `TrimPush` evictions and cross-account endpoint overwrites), and clears the pending verification when no matching row is present so genuine pre-commit network errors never permanently wedge `logout()`.

## 7. Client-Controlled Content Room Sync & Conversations-Only Lists (Needed for Post-MVP Spaces/Content Opt-In)

- **Tracking Issue:** https://github.com/alkem-io/server-go/issues/283 (**Built** for 2026-12-21 release via `seed/sync-scope-283@yolo5`)
- **Priority:** Not urgent for MVP (Spaces UI is post-MVP / future Space browsing).
- **Finalized Contract (`seed/sync-scope-283@yolo5`):**
  - Unified rule for every Matrix session (Bearer & web alike): sync room set = **DMs + Group chats** PLUS explicitly named rooms (`io.alkemio.rooms`). Absent/empty = chats only; server-side `matrix_excluded_content_room_categories` is removed.
  - Classic `/sync`: repeat query param `io.alkemio.rooms=<room id>` (malformed -> `400 M_INVALID_PARAM`).
  - MSC4186 Sliding Sync: top-level JSON field `"io.alkemio.rooms": ["!id:server", ...]` for persistent opt-in across subscribe/unsubscribe (`room_subscriptions` also adds rooms per-request for Space browsing; per `server-go#349` follow-up, dropping a subscription is NOT a leave — the room simply stops updating until re-subscribed, and a leave is sent only if read access is lost). Changing `io.alkemio.rooms` drops `pos` and restarts initial sync. `/v3/joined_rooms` returns chats only; room-by-id reads (`/messages`, `/context`, `/state`, `/hierarchy`, `/search`) remain unchanged.
- **Why:** Verified against `internal/adapter/postgres/native_projection_repo.go:31-34` and `internal/adapter/matrixclient/sync_sliding.go`:
  1. `server-go` currently applies deployment-wide `matrix_excluded_content_room_categories` (intended for stock Element clients) to **every** Bearer Matrix session, which includes `alkemio-messenger`.
  2. Native Alkemio Messenger follows the same local-control model as `client-web`: default to **Conversations only (DMs & Groups)**, and let users locally opt into additional content rooms (Space Updates, Forums, Callouts, Posts, Calendar Events) — discovered via GraphQL — globally or per Space.
  3. On MSC4186 Simplified Sliding Sync, stock Element clients MUST continue receiving `matrix_excluded_content_room_categories` (Element cannot pick rooms locally), while native Alkemio Bearer clients (Messenger & future native apps) need the Bearer equivalent of `client-web`'s model: default to **Conversations only (DMs & Groups)** plus **explicitly opted-in content room IDs** (`room_subscriptions` / explicit scope) without Element's exclusion list hiding those opted-in rooms.
- **Behavior in `alkemio` today (ADR-0009, until `#283` lands):**
  - On the wire, `alkemio-matrix` sends `not_room_types: ["m.space"]` on the `all_conversations` Sliding Sync list so `m.space` rooms are not synced.
  - Non-space content rooms that the deployment does not exclude via `matrix_excluded_content_room_categories` can still arrive on Sliding Sync; `snapshot_rooms_from(..., include_non_conversations: false)` filters out any room carrying `io.alkemio.room_context` before persisting to `alkemio-store` (`list_conversations` enforces `WHERE r.kind IN ('direct', 'group')`).
  - **Known limitation until `#283`:** If a deployment allows a content category AND the user is in a content room whose owning Space is hidden (so `server-go` omits `io.alkemio.room_context`), that room cannot be distinguished purely client-side and requires `#283`'s conversations-only Sliding Sync scope for a strict server-enforced guarantee.

## 8. Room-Scoped `m.marked_unread` Account Data & Cross-Room Media Reuse (WP-M3b Notes)

- **Room-scoped `m.marked_unread` (Matrix v1.12 / MSC2867):**
  - **Tracking PR:** https://github.com/alkem-io/server-go/pull/385 (`R3`, scheduled after `#379`). Until merged, `internal/adapter/matrixclient/send_account_data.go:89` returns HTTP `404` for room account data.
  - **Behavior in `alkemio`:** `set_room_marked_unread` issues `PUT /_matrix/client/v3/user/{userId}/rooms/{roomId}/account_data/m.marked_unread` (`{"unread": true|false}`) and Sliding Sync ingests `m.marked_unread` room account data (`extensions.account_data.rooms`) across devices; HTTP `404` falls back cleanly to local SQLite persistence (`rooms.is_marked_unread`) so `amsg` works seamlessly on both current prod and upcoming R3 servers. Reading a manually marked-unread room also clears `m.marked_unread` (`{"unread": false}`).
- **Cross-room media forwarding (`forward_message`):**
  - **Verified against `server-go`:** `internal/adapter/postgres/matrix_media.go:40-85` (`MatrixMediaForSend`) enforces uploader/room media access checks on send rather than allowing arbitrary cross-room `mxc://` references.
  - **Behavior in `alkemio` today:** `forward_message` for media resolves the attachment from the local LRU `media_cache` (or downloads via authenticated Matrix media fetch if uncached) and stages it through the standard `enqueue_media_message` outbox pipeline (re-uploading cleanly for the target room with full optimistic echo, progress, cancellation, and offline retry).

## 9. Cross-Device Custom Chat Folders (`alkem-io/server-go#348`) & Profile/Privacy Verification (Alkemio Clarity Notes)

- **Custom chat folder definitions (`alkem-io/server-go#348`):**
  - **Tracking issue:** `https://github.com/alkem-io/server-go/issues/348` (**Built** in `alkem-io/server-go` PR `#333`, scheduled to ship 2026-12-21)
  - **Why needed:** `server-go` already stores and syncs private per-user Matrix custom room tags (`PUT`/`DELETE /_matrix/client/v3/user/{userId}/rooms/{roomId}/tags/u.<tag>`), which handles per-chat folder membership. Declaring Matrix global user `account_data` type `io.alkemio.chat_folders` (with strict schema validation, delivered live over Sliding Sync and classic `/sync`) enables full cross-device sync of folder display names with instant 1-request rename, icons, tab order, hidden built-ins (`Unread`/`People`/`Groups`), empty folders, optional filter rules, and deletion tombstones without GraphQL polling.
  - **Finalized contract (via `seed@yolo5`):**
    1. Strict shape (`additionalProperties: false` everywhere, required `version: 1` & `folders`, `kind` enum `"all" | "unread" | "people" | "groups" | "custom"`, `id` pattern `^[A-Za-z0-9_-]+$`, `title` required for `kind == "custom"`, `icon` optional string, `deleted_ids` optional array), with **no artificial length or number caps** (`title`, `icon`, `position`, `id` length).
    2. Folder IDs are not checked for uniqueness server-side; clients keep `folders` and `deleted_ids` unique.
    3. Schema refusals answer `400 M_INVALID_PARAM` (`M_BAD_JSON` is only for malformed JSON); clients treat any `400` as rejected.
    4. Delivered live over Sliding Sync `extensions.account_data` and classic `/sync`, plus `GET`/`PUT` and cross-user `403`.
- **Idempotent 1-on-1 chat open (`createRoom`):**
  - **Verified against `server-go`:** `createRoom` returns `403 M_FORBIDDEN` with message `"direct conversation already exists"` when a 1-on-1 chat already exists for the pair, while other refusals return `403 M_FORBIDDEN` with distinct messages. `alkemio-core::open_or_create_direct` resolves locally cached rooms first (including archived ones) and falls back to `GET /_matrix/client/v3/user/{userId}/account_data/m.direct` on `"direct conversation already exists"`.
- **Profile avatar & account privacy settings (Slice 5 preconditions):**
  - **Verified against `server-go`:** Own avatar upload/remove uses GraphQL `Mutation.requestUpload(action: "CREATE_AND_ATTACH", destination: "avatar", ...)` (single `PUT` with signed upload token) and `Mutation.detachFile(owner, file, destination: "avatar")`.
  - **Verified caveat (`core.user_contact`):** `Mutation.setSettings(id, namespace: "core", name, value)` exposes `core.user_contact` (`"any_registered" | "nobody"`), `core.email_contact` (`boolean`), and `core.notification_prefs`. `core.user_contact` currently governs Alkemio's contact-message query (`contact_message.sql`) rather than Matrix `createRoom`; verify exact enforcement on `dev` before labeling the privacy toggle in Slice 5.

## 10. Native collaboration

WP-COLLAB-1a targets `server-go` at `d455e66ee` and the Memo extensions and wire provider in `client-web` at `fed85e3fe`. The client uses `Authorization: Bearer` for `/collab/{id}?type=memo` and `GET /api/private/rest/document/{id}/pdf`. The serving collaboration deployment must support wire type 4 before enabling native Memo editing. Durability requires a correlated reply, and a room-wide `saved` frame cannot confirm a native edit.

- **B1 · Phone Whiteboard viewer admission.** Tracked with `seed@yolo5`. The planned `?mode=view` admission parameter keeps the writer slot available when a read-only phone opens a board in a single-editor space. [Review finding D11](WORKPACKS.md#wp-collab-1a-review-follow-ups).
- **Document links.** The client classifies public Whiteboard IDs and same-origin Memo, Whiteboard and callout document paths. It uses `node(id: UUID!)` for IDs and `resolve(url: String!)` for paths, including document content on a resolved post. The live resolver coverage for all three path families remains to be verified.
- **Memo schema.** The web Memo stack at the audited revision excludes TipTap TaskList and TaskItem. Enabling native task-list authoring requires a compatible web schema and corresponding conformance fixtures.
- **Remaining live checks.** Confirm relative `/api/files/{id}` image references render in Memo PDF, validate viewer and single-editor behavior on the target deployment, and verify PDF export against a saved native edit.

## 11. Live Presence (`alkem-io/server-go#362` — MSC4559 Sliding Sync & Status Read)

- **Tracking PR:** https://github.com/alkem-io/server-go/pull/362 (**Merged** on `alkem-io/server-go develop`, resolving `#361`).
- **Contract:**
  - `/_matrix/client/versions` advertises `unstable_features["org.continuwuity.presence_v2.msc4559"] = true`.
  - Simplified Sliding Sync (`POST /_matrix/client/unstable/org.matrix.simplified_msc3575/sync`) enables `"org.continuwuity.presence_v2.msc4559.presence": { "enabled": true }` inside the existing sync connection (zero extra connections or wake load) and parses `user_ids` (`online`, `unavailable`, or omitted/`offline`, plus MSC4532 aliases and future stable `presence` extension key).
  - `GET /_matrix/client/v3/presence/{userId}/status` returns presence for self or any actor sharing a direct/group room, answering `403 M_FORBIDDEN` otherwise (`404` on pre-`#362` servers; both map cleanly to `Ok(None)`).
- **Behavior in `alkemio`:**
  - `alkemio-matrix` auto-detects MSC4559 from `/_matrix/client/versions` (cached once probed), reconciles stale cached presence on the initial snapshot of each connection, preserves `set_presence` across polls, and persists live deltas into `alkemio-store` (`actor_presence`).
  - `alkemio-core` resolves unknown actor kinds in bulk via GraphQL `node(id: UUID!)` aliases (`resolve_actor_kinds`) and serves authoritative presence exclusively for known human actors, suppressing presence dots for AI virtual contributors, agents, and unresolved actors across DMs, group member lists, and group timelines.
  - Older servers without `#362` simply omit the extension and stay cleanly compatible.

## 12. Native Spaces Lens & Actionable Activity (`WP-M7`) — Avoiding GraphQL N+1

Audited against `alkem-io/server-go` `develop` (`8e8182878`) and reviewed with `seed@yolo5`. Core Spaces reads (`spaces(filter: { membership: true, includeChildren: true })` + `viewer.recentSpaces`, `node(id:)` + `subtree(root:, maxDepth: 1, types: ["room"], kinds: ["updates"])` in one request, `spacePosts` with inline `Post.content` / `Post.responseCount` / `Post.room { id kind messageCount lastMessageAt }`, `vote`, and Collabora `openDocument`) are already single-query and N+1-free. Two additive GraphQL enhancements are tracked (non-blocking for `WP-M7` Phase 1):

- **Batched `Notification` inline hydration (beyond `readMeta`):** https://github.com/alkem-io/server-go/issues/419
  - For inbox names/avatars, `readMeta(ids: [UUID!]!)` (`V2InboxFaces`) + on-click `node(id:)` (`V2InboxDestination`) already avoids N+1 (`client-web` pattern). `#419` tracks the remaining gap for inline actionable cards (e.g. inline `PollContent` options/`myVotes` and native document `docType` badges on `Needs you` cards) via optional server-batched `actor`/`subject`/`space` on `Notification` (mirroring `Activity`, `ReadSubtreePage` + `loadPageFaces`).
- **Space-scoped notifications, per-Space unread counts & `Space.lastActivityAt`:** https://github.com/alkem-io/server-go/issues/420
  - Adds `notifications(space: UUID, states: [NotificationState!], ...)`, `UnreadCounts.bySpace: [SpaceUnreadCount!]!`, and `Space.lastActivityAt: DateTime` so Space Lens `"Needs you"` tabs, switcher badges, and recency ordering work without paging global notifications or running per-Space `spaceActivity(first: 1)` queries.
- **Updates room discovery (no issue needed):** per `seed@yolo5`, `alkemio-graphql::get_space_detail` sends `node(id:)` and `subtree(root:, maxDepth: 1, types: ["room"], kinds: ["updates"])` as two root fields of a single GraphQL request (1 round trip).
