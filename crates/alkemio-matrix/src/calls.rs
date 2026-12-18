use alkemio_domain::{
    ActorId, DeviceId, DomainError, DomainResult, LiveKitJoinCredentials, MatrixIdCodec, MessageId,
    RoomId,
};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use url::Url;
use uuid::Uuid;

use crate::http::MatrixHttp;
use crate::messaging::encode_seg;

pub const CALL_MEMBER_EVENT: &str = "org.matrix.msc3401.call.member";
pub const RTC_NOTIFICATION_EVENT: &str = "org.matrix.msc4075.rtc.notification";
pub const RTC_DECLINE_EVENT: &str = "org.matrix.msc4310.rtc.decline";
const DEFAULT_DELAYED_LEAVE_MS: i64 = 15_000;
const DEFAULT_RING_LIFETIME_MS: i64 = 60_000;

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
    pub livekit_service_url: String,
    pub livekit_url: String,
    pub jwt: String,
}

#[derive(Deserialize)]
struct RtcTransportsResp {
    #[serde(default)]
    rtc_transports: Vec<RtcTransport>,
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

/// MatrixRTC (`MSC4143` + `MSC4140` + LiveKit `lk-jwt-service`) call signaling matching
/// `alkem-io/server-go/internal/adapter/matrixclient/calls.go`.
/// Produces `LiveKitJoinCredentials` handed directly to native LiveKit Swift/Kotlin SDKs.
pub struct CallOps<'a> {
    pub http: &'a MatrixHttp,
    pub codec: &'a MatrixIdCodec,
    pub my_actor_id: ActorId,
    pub device_id: &'a DeviceId,
}

impl<'a> CallOps<'a> {
    pub async fn discover_livekit_service_url(&self) -> DomainResult<Url> {
        let resp: RtcTransportsResp = self
            .http
            .get_json("/_matrix/client/unstable/org.matrix.msc4143/rtc/transports")
            .await?;

        let raw = resp
            .rtc_transports
            .into_iter()
            .find(|t| t.kind == "livekit" && t.livekit_service_url.is_some())
            .and_then(|t| t.livekit_service_url)
            .ok_or_else(|| {
                DomainError::Unavailable("no livekit RTC transport advertised".into())
            })?;

        Url::parse(&raw)
            .map_err(|e| DomainError::Protocol(format!("invalid livekit_service_url {raw}: {e}")))
    }

    /// Phase 1 (pure / non-mutating): discovers `livekit_service_url`, fetches OpenID token,
    /// and exchanges it at `lk-jwt-service/sfu/get`.
    pub async fn prepare_join(&self, room_id: RoomId) -> DomainResult<PreparedCallJoin> {
        let lk_service_url = self.discover_livekit_service_url().await?;
        let openid = self.request_openid_token().await?;

        let matrix_room_id = self.codec.format_room(room_id);
        let mut sfu_get_url = lk_service_url.clone();
        sfu_get_url
            .path_segments_mut()
            .map_err(|_| {
                DomainError::Protocol(format!(
                    "non-hierarchical livekit_service_url: {lk_service_url}"
                ))
            })?
            .pop_if_empty()
            .push("sfu")
            .push("get");

        let lk: LiveKitJwtResp = self
            .http
            .post_external_json(
                &sfu_get_url,
                &json!({
                    "room": matrix_room_id,
                    "openid_token": openid,
                    "device_id": self.device_id.as_str(),
                }),
            )
            .await?;

        Ok(PreparedCallJoin {
            room_id,
            matrix_room_id,
            livekit_service_url: lk_service_url.to_string(),
            livekit_url: lk.url,
            jwt: lk.jwt,
        })
    }

    /// Phase 2 (mutating): publishes device-owned `org.matrix.msc3401.call.member` state
    /// and schedules the `MSC4140` delayed empty-state leave (rolling back membership on failure).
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
        let member_content = json!({
            "application": "m.call",
            "call_id": call_id,
            "scope": "m.room",
            "device_id": self.device_id.as_str(),
            "foci_preferred": [{
                "type": "livekit",
                "livekit_alias": prepared.matrix_room_id,
                "livekit_service_url": prepared.livekit_service_url,
            }]
        });
        let member_resp: Value = self.http.put_json(&state_path, &member_content).await?;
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
                return Err(err);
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
    /// with the active MatrixRTC session.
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
            "call_id": call_id,
            "lifetime": DEFAULT_RING_LIFETIME_MS,
        });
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

/// Parses an `org.matrix.msc3401.call.member` state event JSON object (supporting both flat
/// MSC4143 per-device content and legacy `memberships: [...]` array content).
/// Returns `Some((actor_id, call_id, event_id))` when the membership is active and non-expired, or
/// `None` when empty (left call) or expired.
pub fn parse_call_member_state(
    codec: &MatrixIdCodec,
    raw_event: &Value,
    now_ms: i64,
) -> Option<(ActorId, String, Option<String>)> {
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
        if let Some(exp) = obj.get("expires_ts").and_then(Value::as_i64)
            && exp <= now_ms
        {
            return None;
        }
        let call_id = obj
            .get("call_id")
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_string();
        return Some((actor_id, call_id, event_id));
    }

    // Legacy MSC3401 format: `{ "memberships": [ { "application": "m.call", ... } ] }`
    if let Some(memberships) = obj.get("memberships").and_then(Value::as_array) {
        for entry in memberships {
            if entry.get("application").and_then(Value::as_str) != Some("m.call") {
                continue;
            }
            if let Some(exp) = entry.get("expires_ts").and_then(Value::as_i64)
                && exp <= now_ms
            {
                continue;
            }
            let call_id = entry
                .get("call_id")
                .and_then(Value::as_str)
                .unwrap_or_default()
                .to_string();
            return Some((actor_id, call_id, event_id));
        }
    }

    None
}
