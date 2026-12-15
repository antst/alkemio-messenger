# Backend Coordination Checklist (`alkem-io/server-go`)

`amsg` is designed to work against `alkem-io/server-go` with **minimal, surgical backend additions**. Below is the exact list of verified gaps discovered during our `server-go` audit, ordered by when `amsg` needs them.

## 1. Combined Matrix + GraphQL OAuth Client (Needed for M1/M2)

- **Tracking Issue:** https://github.com/alkem-io/server-go/issues/263
- **Why:** Today, `alkemio-web-go` uses an HTTP-only session cookie (not a Matrix device grant), while Matrix OAuth clients (`element-web`, `element-x-android`) carry `audience: ["urn:alkemio:matrix"]` and `claims: []` (missing `alkemio_actor_id` and GraphQL's `BEARER_AUD_ALLOW_LIST` audience).
- **Minimal change:**
  1. Add one `oidc.client` seed row (`alkemio-messenger`) in `db/seed/attributes/attribute_type.tsv`:
     - `consent_ref`: `matrix-device`
     - `claims`: `["alkemio_actor_id", "email", "email_verified"]`
     - `client.audience`: `["urn:alkemio:matrix", "alkemio-web"]` (or deployment-configured bearer audience in `BEARER_AUD_ALLOW_LIST`)
     - `client.redirect_uris`: `["io.alkem.amsg:/callback", "http://127.0.0.1/callback"]`
     - `token_endpoint_auth_method`: `"none"` (PKCE public native client)
  2. Verify in `internal/app/oidc_provider.go` that initial consent for a `matrix-device` client with `claims: ["alkemio_actor_id", ...]` emits `alkemio_actor_id`, `alkemio_authenticated_at`, and `ext.acr` (matching `internal/adapter/http/middleware/bearer.go` expectations for GraphQL + 2FA `aal2`).
- **Workaround until merged:** Dev/local prototyping can test Matrix flows using an existing Matrix OAuth client or a Hydra-managed dev client.

## 2. Multi-App APNs Topic & Rich Push Payload (Needed for M3/M4)

- **Tracking Issue:** https://github.com/alkem-io/server-go/issues/264
- **Why:** `internal/adapter/push/apns.go` currently sends with one static `APNS_TOPIC` (the main Alkemio mobile app bundle ID), and push payloads contain only `{title, body, url, badge}`.
- **Minimal change:**
  1. Support an `amsg` APNs transport (e.g., `transport.apns_amsg` or an app-scoped topic config) bound to `amsg`'s Apple bundle ID (`io.alkem.amsg`) so both the main Alkemio app and `amsg` can receive APNs pushes concurrently.
  2. Include structured `room_id` and `event_id` fields in APNs/FCM push data payloads for conversation notifications so tapping a push opens the exact room/message without parsing web URLs.
  3. Confirm Matrix room mute rules (`m.push_rules` / per-room notification settings) suppress `user_conversation_message_direct` / `user_conversation_message_group` push deliveries.

## 3. Incoming Call Push (`VoIP` APNs + High-Priority FCM) (Needed for M3/M4/M5)

- **Tracking Issue:** https://github.com/alkem-io/server-go/issues/265
- **Why:** Native CallKit (iOS) requires PushKit VoIP pushes (`apns-push-type: voip`, `apns-topic: <bundle-id>.voip`), and Android `TelecomManager` requires high-priority FCM data messages to ring when the app is backgrounded/terminated.
- **Minimal change:**
  1. Wire `call_notify` (`m.call.notify`) outbox/notification handling to an **immediate** (non-digested) push delivery carrying `{type: "call", room_id, call_id, caller_id, caller_name}`.
  2. Support `transport.apns_voip_amsg` (`apns-push-type: voip`, `apns-topic: <bundle-id>.voip`) for iOS PushKit tokens and `android.priority: "high"` data messages for FCM.

## 4. Unified Mentions (`alkem-io/server-go#232`) (Waiting on Alkemio)

- **Status:** Tracked at `https://github.com/alkem-io/server-go/issues/232`.
- **Plan:** `amsg` waits for `#232` to standardize on `m.mentions.user_ids` + `https://matrix.to/#/@<uuid>:<server>` pills; no legacy `[@Name](/user/slug)` compatibility code will be built into `amsg`.
