use alkemio_domain::{
    ActorId, DeviceId, DomainError, DomainResult, LiveKitJoinCredentials, MatrixIdCodec, RoomId,
};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use url::Url;
use uuid::Uuid;

use crate::http::MatrixHttp;
use crate::messaging::encode_seg;

const CALL_MEMBER_EVENT: &str = "org.matrix.msc3401.call.member";
const DEFAULT_DELAYED_LEAVE_MS: i64 = 15_000;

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
        let sfu_get_url = lk_service_url
            .join("sfu/get")
            .map_err(|e| DomainError::Protocol(format!("bad sfu/get url: {e}")))?;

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
        let _: Value = self.http.put_json(&state_path, &member_content).await?;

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

    async fn request_openid_token(&self) -> DomainResult<OpenIdToken> {
        let user = self.codec.format_user(self.my_actor_id);
        let path = format!(
            "/_matrix/client/v3/user/{}/openid/request_token",
            encode_seg(&user)
        );
        self.http.post_json(&path, &json!({})).await
    }
}
