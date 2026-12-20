use alkemio_domain::{
    ActorId, DeviceId, DomainError, DomainResult, LiveKitJoinCredentials, MatrixIdCodec, MessageId,
    RoomId,
};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use tracing::warn;
use url::Url;
use uuid::Uuid;

use crate::http::MatrixHttp;
use crate::messaging::encode_seg;

pub const CALL_MEMBER_EVENT: &str = "org.matrix.msc3401.call.member";
pub const RTC_NOTIFICATION_EVENT: &str = "org.matrix.msc4075.rtc.notification";
pub const RTC_DECLINE_EVENT: &str = "org.matrix.msc4310.rtc.decline";
const DEFAULT_DELAYED_LEAVE_MS: i64 = 15_000;
const DEFAULT_RING_LIFETIME_MS: i64 = 60_000;
/// Standard MSC4143 relative expiry window (4 hours) published on `org.matrix.msc3401.call.member`
/// and refreshed before expiry (matching `matrix-js-sdk` `MembershipManager`) so Element Call /
/// Element X / Alkemio Messenger keep long calls alive indefinitely without dropping membership.
pub const DEFAULT_CALL_MEMBER_EXPIRES_MS: i64 = 14_400_000;
/// Refresh interval (half of `DEFAULT_CALL_MEMBER_EXPIRES_MS` = 2 hours) for renewing
/// `org.matrix.msc3401.call.member` with the original `created_ts` and extended `expires`.
pub const CALL_MEMBER_REFRESH_INTERVAL_MS: i64 = DEFAULT_CALL_MEMBER_EXPIRES_MS / 2;

#[derive(Deserialize)]
struct SendEventResp {
    event_id: String,
}

/// Non-mutating LiveKit transport + SFU JWT obtained before touching room call state.
/// Splitting preparation from state publication guarantees that a failed rejoin discovery
/// or token exchange never cancels or disturbs an existing active call's timer.
#[derive(Debug, Clone)]
pub struct PreparedCallJoin {
    pub room_id: RoomId,
    pub matrix_room_id: String,
    /// LiveKit room name passed to `sfu/get` and published in `foci_preferred[0].livekit_alias`.
    /// Reuses the oldest active peer's `livekit_alias` when joining an existing MatrixRTC call,
    /// falling back to `matrix_room_id`.
    pub livekit_room_alias: String,
    pub livekit_service_url: String,
    pub livekit_url: String,
    pub jwt: String,
    /// Millisecond Unix timestamp recorded at preparation and preserved verbatim across
    /// `publish_membership` and subsequent `refresh_membership` renewals.
    pub created_ts: i64,
}

/// Parameters for refreshing an active `org.matrix.msc3401.call.member` state event before expiry.
#[derive(Debug, Clone)]
pub struct CallMembershipRefresh<'a> {
    pub room_id: RoomId,
    pub member_state_key: &'a str,
    pub call_id: &'a str,
    pub livekit_room_alias: &'a str,
    pub livekit_service_url: &'a str,
    pub created_ts: i64,
    pub expires_ms: i64,
}

/// Parsed active `org.matrix.msc3401.call.member` state event including MatrixRTC focus metadata.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ParsedCallMember {
    pub actor_id: ActorId,
    pub call_id: String,
    pub event_id: Option<String>,
    pub origin_server_ts: i64,
    /// Effective creation timestamp (`content.created_ts` if present, else `origin_server_ts`),
    /// matching `matrix-js-sdk`'s `CallMembership` expiry and `oldest_membership` ordering.
    pub created_ts: i64,
    pub expires_at_ms: Option<i64>,
    pub livekit_alias: Option<String>,
    pub livekit_service_url: Option<String>,
}

#[derive(Deserialize)]
struct RtcTransportsResp {
    #[serde(default)]
    rtc_transports: Vec<RtcTransport>,
}

#[derive(Deserialize)]
struct WellKnownClientResp {
    #[serde(rename = "org.matrix.msc4143.rtc_foci", default)]
    rtc_foci: Vec<RtcTransport>,
}

#[derive(Deserialize)]
struct RtcTransport {
    #[serde(rename = "type")]
    kind: String,
    livekit_service_url: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct OpenIdToken {
    access_token: String,
    token_type: String,
    matrix_server_name: String,
    expires_in: u64,
}

#[derive(Deserialize)]
struct LiveKitJwtResp {
    url: String,
    jwt: String,
}

#[derive(Deserialize)]
struct DelayedEventResp {
    delay_id: String,
}

fn annotate_call_error(step: &str, err: DomainError) -> DomainError {
    warn!(step, error = %err, "MatrixRTC call step failed");
    match err {
        DomainError::Network(msg) => DomainError::Network(format!("[{step}] {msg}")),
        DomainError::Protocol(msg) => DomainError::Protocol(format!("[{step}] {msg}")),
        DomainError::Unavailable(msg) => DomainError::Unavailable(format!("[{step}] {msg}")),
        DomainError::Forbidden(msg) => DomainError::Forbidden(format!("[{step}] {msg}")),
        DomainError::NotFound(msg) => DomainError::NotFound(format!("[{step}] {msg}")),
        DomainError::InvalidConfig(msg) => DomainError::InvalidConfig(format!("[{step}] {msg}")),
        DomainError::Unauthenticated(msg) => {
            DomainError::Unauthenticated(format!("[{step}] {msg}"))
        }
        DomainError::RateLimited { retry_after_ms } => DomainError::RateLimited { retry_after_ms },
        other => other,
    }
}

fn same_origin(a: &Url, b: &Url) -> bool {
    a.scheme() == b.scheme()
        && a.host_str() == b.host_str()
        && a.port_or_known_default() == b.port_or_known_default()
}

fn extract_livekit_url(transports: Vec<RtcTransport>) -> Option<String> {
    transports
        .into_iter()
        .find(|t| t.kind == "livekit" && t.livekit_service_url.is_some())
        .and_then(|t| t.livekit_service_url)
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
}

/// MatrixRTC (`MSC4143` + `MSC4140` + LiveKit `lk-jwt-service`) call signaling matching
/// `alkem-io/server-go/internal/adapter/matrixclient/calls.go`.
/// Produces `LiveKitJoinCredentials` handed directly to native LiveKit Swift/Kotlin/Rust SDKs.
pub struct CallOps<'a> {
    pub http: &'a MatrixHttp,
    pub codec: &'a MatrixIdCodec,
    pub my_actor_id: ActorId,
    pub device_id: &'a DeviceId,
}

impl<'a> CallOps<'a> {
    pub async fn discover_livekit_service_url(&self) -> DomainResult<Url> {
        let transports_res: DomainResult<RtcTransportsResp> = self
            .http
            .get_json("/_matrix/client/unstable/org.matrix.msc4143/rtc/transports")
            .await;

        let raw = match transports_res {
            Ok(resp) => match extract_livekit_url(resp.rtc_transports) {
                Some(url) => url,
                None => match self.discover_livekit_from_well_known().await {
                    Ok(url) => url,
                    Err(_) => {
                        return Err(annotate_call_error(
                            "rtc/transports",
                            DomainError::Unavailable("no livekit RTC transport advertised".into()),
                        ));
                    }
                },
            },
            Err(primary_err) => match self.discover_livekit_from_well_known().await {
                Ok(url) => url,
                Err(_) => return Err(annotate_call_error("rtc/transports", primary_err)),
            },
        };

        Url::parse(&raw).map_err(|e| {
            annotate_call_error(
                "rtc/transports",
                DomainError::Protocol(format!("invalid livekit_service_url {raw}: {e}")),
            )
        })
    }

    async fn discover_livekit_from_well_known(&self) -> DomainResult<String> {
        let wk: WellKnownClientResp = self
            .http
            .get_public_json("/.well-known/matrix/client")
            .await?;
        extract_livekit_url(wk.rtc_foci)
            .ok_or_else(|| DomainError::Unavailable("no livekit RTC transport advertised".into()))
    }

    /// Phase 1 (pure / non-mutating): discovers `livekit_service_url`, fetches OpenID token,
    /// and exchanges it at `lk-jwt-service/sfu/get`.
    pub async fn prepare_join(&self, room_id: RoomId) -> DomainResult<PreparedCallJoin> {
        self.prepare_join_with_focus(room_id, None, None).await
    }

    /// Phase 1 (pure / non-mutating) with optional active-call MatrixRTC focus overrides from
    /// the oldest active `org.matrix.msc3401.call.member` event in the room.
    ///
    /// Security & reliability:
    /// - Always prefers the homeserver's own discovered `livekit_service_url` so a peer cannot
    ///   redirect our OpenID token or inject a bogus same-origin path causing a 404.
    /// - Only falls back to a peer-advertised `preferred_service_url` if discovery failed AND
    ///   its origin (`scheme + host + port`) matches the homeserver `base_url`.
    /// - Reuses the oldest active peer's `livekit_alias` so all participants join the same SFU room.
    pub async fn prepare_join_with_focus(
        &self,
        room_id: RoomId,
        preferred_alias: Option<&str>,
        preferred_service_url: Option<&str>,
    ) -> DomainResult<PreparedCallJoin> {
        let lk_service_url = match self.discover_livekit_service_url().await {
            Ok(discovered) => discovered,
            Err(err) => match preferred_service_url
                .and_then(|raw| Url::parse(raw.trim()).ok())
                .filter(|peer_url| same_origin(peer_url, self.http.base_url()))
            {
                Some(peer_url) => peer_url,
                None => return Err(err),
            },
        };

        let openid = self
            .request_openid_token()
            .await
            .map_err(|e| annotate_call_error("openid/request_token", e))?;

        let matrix_room_id = self.codec.format_room(room_id);
        let livekit_room_alias = preferred_alias
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(ToOwned::to_owned)
            .unwrap_or_else(|| matrix_room_id.clone());

        let mut sfu_get_url = lk_service_url.clone();
        sfu_get_url
            .path_segments_mut()
            .map_err(|_| {
                annotate_call_error(
                    "livekit/sfu/get",
                    DomainError::Protocol(format!(
                        "non-hierarchical livekit_service_url: {lk_service_url}"
                    )),
                )
            })?
            .pop_if_empty()
            .push("sfu")
            .push("get");

        let lk: LiveKitJwtResp = self
            .http
            .post_external_json(
                &sfu_get_url,
                &json!({
                    "room": livekit_room_alias,
                    "openid_token": openid,
                    "device_id": self.device_id.as_str(),
                }),
            )
            .await
            .map_err(|e| annotate_call_error("livekit/sfu/get", e))?;

        let created_ts = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_millis() as i64)
            .unwrap_or(0);

        Ok(PreparedCallJoin {
            room_id,
            matrix_room_id,
            livekit_room_alias,
            livekit_service_url: lk_service_url.to_string(),
            livekit_url: lk.url,
            jwt: lk.jwt,
            created_ts,
        })
    }

    /// Phase 2 (mutating): publishes device-owned `org.matrix.msc3401.call.member` state
    /// (with MSC4143 `focus_active`, `foci_preferred`, and `expires` for full Element Call /
    /// Element X / `client-web` interoperability) and schedules the `MSC4140` delayed
    /// empty-state leave (rolling back membership on failure).
    pub async fn publish_membership(
        &self,
        prepared: PreparedCallJoin,
        call_id: &str,
    ) -> DomainResult<LiveKitJoinCredentials> {
        let user_id = self.codec.format_user(self.my_actor_id);
        let state_key = format!("_{}_{}_m.call", user_id, self.device_id.as_str());

        let state_path = format!(
            "/_matrix/client/v3/rooms/{}/state/{}/{}",
            encode_seg(&prepared.matrix_room_id),
            encode_seg(CALL_MEMBER_EVENT),
            encode_seg(&state_key)
        );
        let member_content = self.build_member_content(
            call_id,
            &prepared.livekit_room_alias,
            &prepared.livekit_service_url,
            prepared.created_ts,
            DEFAULT_CALL_MEMBER_EXPIRES_MS,
        );
        let member_resp: Value = self
            .http
            .put_json(&state_path, &member_content)
            .await
            .map_err(|e| annotate_call_error("state/call.member", e))?;
        let member_event_id = member_resp
            .get("event_id")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(ToOwned::to_owned);

        let delay_txn = Uuid::new_v4();
        let delay_path = format!(
            "/_matrix/client/unstable/org.matrix.msc4140/rooms/{}/delayed_event/{}/{}",
            encode_seg(&prepared.matrix_room_id),
            encode_seg(CALL_MEMBER_EVENT),
            delay_txn
        );
        let delay_resp: DelayedEventResp = match self
            .http
            .put_json(
                &delay_path,
                &json!({
                    "delay_ms": DEFAULT_DELAYED_LEAVE_MS,
                    "state_key": state_key,
                    "content": {}
                }),
            )
            .await
        {
            Ok(resp) => resp,
            Err(err) => {
                let _ = self
                    .http
                    .put_json::<_, Value>(&state_path, &json!({}))
                    .await;
                return Err(annotate_call_error("msc4140/delayed_event", err));
            }
        };

        Ok(LiveKitJoinCredentials {
            room_id: prepared.room_id,
            call_id: call_id.to_string(),
            livekit_url: prepared.livekit_url,
            jwt: prepared.jwt,
            delayed_leave_id: Some(delay_resp.delay_id),
            member_state_key: state_key,
            member_event_id,
            join_token: Uuid::new_v4().to_string(),
        })
    }

    fn build_member_content(
        &self,
        call_id: &str,
        livekit_room_alias: &str,
        livekit_service_url: &str,
        created_ts: i64,
        expires_ms: i64,
    ) -> Value {
        json!({
            "application": "m.call",
            "call_id": call_id,
            "scope": "m.room",
            "device_id": self.device_id.as_str(),
            "created_ts": created_ts,
            "expires": expires_ms,
            "focus_active": {
                "type": "livekit",
                "focus_selection": "oldest_membership",
            },
            "foci_preferred": [{
                "type": "livekit",
                "livekit_alias": livekit_room_alias,
                "livekit_service_url": livekit_service_url,
            }]
        })
    }

    /// Re-publishes the active device's `org.matrix.msc3401.call.member` event preserving the
    /// original `created_ts` and extending `expires` (matching `matrix-js-sdk` `MembershipManager`)
    /// so long calls (> 4 hours) never lose active membership.
    pub async fn refresh_membership(&self, req: &CallMembershipRefresh<'_>) -> DomainResult<()> {
        let matrix_room_id = self.codec.format_room(req.room_id);
        let state_path = format!(
            "/_matrix/client/v3/rooms/{}/state/{}/{}",
            encode_seg(&matrix_room_id),
            encode_seg(CALL_MEMBER_EVENT),
            encode_seg(req.member_state_key)
        );
        let content = self.build_member_content(
            req.call_id,
            req.livekit_room_alias,
            req.livekit_service_url,
            req.created_ts,
            req.expires_ms,
        );
        let _: Value = self
            .http
            .put_json(&state_path, &content)
            .await
            .map_err(|e| annotate_call_error("state/call.member", e))?;
        Ok(())
    }

    pub async fn join_call(
        &self,
        room_id: RoomId,
        call_id: &str,
    ) -> DomainResult<LiveKitJoinCredentials> {
        let prepared = self.prepare_join(room_id).await?;
        self.publish_membership(prepared, call_id).await
    }

    pub async fn heartbeat_delayed_leave(&self, delay_id: &str) -> DomainResult<()> {
        let path = format!(
            "/_matrix/client/unstable/org.matrix.msc4140/delayed_events/{}/restart",
            encode_seg(delay_id)
        );
        let _: Value = self.http.post_json(&path, &json!({})).await?;
        Ok(())
    }

    pub async fn cancel_delayed_leave(&self, delay_id: &str) -> DomainResult<()> {
        let path = format!(
            "/_matrix/client/unstable/org.matrix.msc4140/delayed_events/{}/cancel",
            encode_seg(delay_id)
        );
        let _: Value = self.http.post_json(&path, &json!({})).await?;
        Ok(())
    }

    pub async fn leave_call(&self, creds: &LiveKitJoinCredentials) -> DomainResult<()> {
        if let Some(ref delay_id) = creds.delayed_leave_id {
            let path = format!(
                "/_matrix/client/unstable/org.matrix.msc4140/delayed_events/{}/send",
                encode_seg(delay_id)
            );
            if self
                .http
                .post_json::<_, Value>(&path, &json!({}))
                .await
                .is_ok()
            {
                return Ok(());
            }
        }

        let matrix_room_id = self.codec.format_room(creds.room_id);
        let state_path = format!(
            "/_matrix/client/v3/rooms/{}/state/{}/{}",
            encode_seg(&matrix_room_id),
            encode_seg(CALL_MEMBER_EVENT),
            encode_seg(&creds.member_state_key)
        );
        let _: Value = self.http.put_json(&state_path, &json!({})).await?;
        Ok(())
    }

    /// Sends an MSC4075-compliant `org.matrix.msc4075.rtc.notification` ring event (including
    /// `sender_ts`, `notification_type`, `lifetime`, `m.call.intent`, `m.mentions`, and
    /// `m.relates_to` (`m.reference`) pointing to the sender's published `call.member` event ID
    /// when available) so Matrix JS SDK / Element X / Alkemio Messenger associate the ring
    /// with the active MatrixRTC session. Omits `call_id` when empty (room-scoped MatrixRTC call).
    pub async fn send_call_notify(
        &self,
        room_id: RoomId,
        call_id: &str,
        is_video: bool,
        member_event_id: Option<&str>,
    ) -> DomainResult<MessageId> {
        let matrix_room_id = self.codec.format_room(room_id);
        let txn_id = Uuid::new_v4();
        let path = format!(
            "/_matrix/client/v3/rooms/{}/send/{}/{}",
            encode_seg(&matrix_room_id),
            encode_seg(RTC_NOTIFICATION_EVENT),
            txn_id
        );
        let intent = if is_video { "video" } else { "audio" };
        let sender_ts = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_millis() as i64)
            .unwrap_or(0);
        let mut body = json!({
            "notification_type": "ring",
            "sender_ts": sender_ts,
            "m.mentions": { "room": true },
            "m.call.intent": intent,
            "lifetime": DEFAULT_RING_LIFETIME_MS,
        });
        if !call_id.trim().is_empty() {
            body["call_id"] = json!(call_id);
        }
        if let Some(ev_id) = member_event_id.map(str::trim).filter(|s| !s.is_empty()) {
            body["m.relates_to"] = json!({
                "rel_type": "m.reference",
                "event_id": ev_id,
            });
        }
        let resp: SendEventResp = self.http.put_json(&path, &body).await?;
        self.codec.parse_event(&resp.event_id)
    }

    /// Sends an MSC4310-compliant `org.matrix.msc4310.rtc.decline` event referencing the
    /// incoming ring notification event ID via `m.relates_to` (`m.reference`).
    pub async fn decline_call(
        &self,
        room_id: RoomId,
        notification_event_id: MessageId,
        call_id: Option<&str>,
    ) -> DomainResult<MessageId> {
        let matrix_room_id = self.codec.format_room(room_id);
        let txn_id = Uuid::new_v4();
        let path = format!(
            "/_matrix/client/v3/rooms/{}/send/{}/{}",
            encode_seg(&matrix_room_id),
            encode_seg(RTC_DECLINE_EVENT),
            txn_id
        );
        let mut body = json!({
            "m.relates_to": {
                "rel_type": "m.reference",
                "event_id": self.codec.format_event(notification_event_id),
            }
        });
        if let Some(cid) = call_id.map(str::trim).filter(|s| !s.is_empty()) {
            body["call_id"] = json!(cid);
        }
        let resp: SendEventResp = self.http.put_json(&path, &body).await?;
        self.codec.parse_event(&resp.event_id)
    }

    async fn request_openid_token(&self) -> DomainResult<OpenIdToken> {
        let user = self.codec.format_user(self.my_actor_id);
        let path = format!(
            "/_matrix/client/v3/user/{}/openid/request_token",
            encode_seg(&user)
        );
        self.http.post_json(&path, &json!({})).await
    }
}

fn effective_created_ts(entry: &serde_json::Map<String, Value>, origin_server_ts: i64) -> i64 {
    entry
        .get("created_ts")
        .and_then(Value::as_i64)
        .filter(|&ts| ts > 0)
        .unwrap_or(origin_server_ts)
}

fn compute_call_member_expires_at_ms(
    entry: &serde_json::Map<String, Value>,
    created_ts: i64,
) -> Option<i64> {
    if let Some(exp_ts) = entry.get("expires_ts").and_then(Value::as_i64) {
        return Some(exp_ts);
    }
    if created_ts > 0
        && let Some(rel_exp) = entry.get("expires").and_then(Value::as_i64)
        && rel_exp > 0
    {
        return Some(created_ts.saturating_add(rel_exp));
    }
    None
}

fn is_call_member_expired(
    entry: &serde_json::Map<String, Value>,
    created_ts: i64,
    now_ms: i64,
) -> bool {
    compute_call_member_expires_at_ms(entry, created_ts).is_some_and(|exp_at| exp_at <= now_ms)
}

fn extract_livekit_focus(
    entry: &serde_json::Map<String, Value>,
) -> (Option<String>, Option<String>) {
    let Some(foci) = entry.get("foci_preferred").and_then(Value::as_array) else {
        return (None, None);
    };
    for focus in foci {
        if focus.get("type").and_then(Value::as_str) != Some("livekit") {
            continue;
        }
        let alias = focus
            .get("livekit_alias")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(ToOwned::to_owned);
        let service_url = focus
            .get("livekit_service_url")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(ToOwned::to_owned);
        if alias.is_some() || service_url.is_some() {
            return (alias, service_url);
        }
    }
    (None, None)
}

/// Parses an `org.matrix.msc3401.call.member` state event JSON object (supporting both flat
/// MSC4143 per-device content and legacy `memberships: [...]` array content), including
/// `origin_server_ts`, relative `expires` / absolute `expires_ts`, and `foci_preferred`.
pub fn parse_call_member_event(
    codec: &MatrixIdCodec,
    raw_event: &Value,
    now_ms: i64,
) -> Option<ParsedCallMember> {
    let content = raw_event.get("content")?;
    let obj = content.as_object()?;
    if obj.is_empty() {
        return None;
    }

    let event_id = raw_event
        .get("event_id")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(ToOwned::to_owned);
    let origin_server_ts = raw_event
        .get("origin_server_ts")
        .and_then(Value::as_i64)
        .unwrap_or(0);

    let actor_id = raw_event
        .get("sender")
        .and_then(Value::as_str)
        .and_then(|s| codec.parse_user(s).ok())
        .or_else(|| {
            let state_key = raw_event.get("state_key").and_then(Value::as_str)?;
            let trimmed = state_key.strip_prefix('_').unwrap_or(state_key);
            // State key is `@<uuid>:<server>` or `@<uuid>:<server>_<device>_m.call`.
            let user_part = trimmed.split('_').next()?;
            codec.parse_user(user_part).ok()
        })?;

    // Flat MSC4143 format: `{ "application": "m.call", "call_id": "...", ... }`
    if obj.get("application").and_then(Value::as_str) == Some("m.call") {
        let created_ts = effective_created_ts(obj, origin_server_ts);
        if is_call_member_expired(obj, created_ts, now_ms) {
            return None;
        }
        let call_id = obj
            .get("call_id")
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_string();
        let (livekit_alias, livekit_service_url) = extract_livekit_focus(obj);
        let expires_at_ms = compute_call_member_expires_at_ms(obj, created_ts);
        return Some(ParsedCallMember {
            actor_id,
            call_id,
            event_id,
            origin_server_ts,
            created_ts,
            expires_at_ms,
            livekit_alias,
            livekit_service_url,
        });
    }

    // Legacy MSC3401 format: `{ "memberships": [ { "application": "m.call", ... } ] }`
    if let Some(memberships) = obj.get("memberships").and_then(Value::as_array) {
        for entry in memberships {
            let Some(entry_obj) = entry.as_object() else {
                continue;
            };
            if entry_obj.get("application").and_then(Value::as_str) != Some("m.call") {
                continue;
            }
            let created_ts = effective_created_ts(entry_obj, origin_server_ts);
            if is_call_member_expired(entry_obj, created_ts, now_ms) {
                continue;
            }
            let call_id = entry_obj
                .get("call_id")
                .and_then(Value::as_str)
                .unwrap_or_default()
                .to_string();
            let (livekit_alias, livekit_service_url) = extract_livekit_focus(entry_obj);
            let expires_at_ms = compute_call_member_expires_at_ms(entry_obj, created_ts);
            return Some(ParsedCallMember {
                actor_id,
                call_id,
                event_id,
                origin_server_ts,
                created_ts,
                expires_at_ms,
                livekit_alias,
                livekit_service_url,
            });
        }
    }

    None
}

/// Parses an `org.matrix.msc3401.call.member` state event JSON object (supporting both flat
/// MSC4143 per-device content and legacy `memberships: [...]` array content).
/// Returns `Some((actor_id, call_id, event_id))` when the membership is active and non-expired, or
/// `None` when empty (left call) or expired.
pub fn parse_call_member_state(
    codec: &MatrixIdCodec,
    raw_event: &Value,
    now_ms: i64,
) -> Option<(ActorId, String, Option<String>)> {
    parse_call_member_event(codec, raw_event, now_ms).map(|m| (m.actor_id, m.call_id, m.event_id))
}
