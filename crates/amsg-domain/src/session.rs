use serde::{Deserialize, Serialize};
use url::Url;

use crate::{ActorId, DeviceId};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AuthSession {
    pub homeserver_url: Url,
    pub graphql_url: Url,
    pub server_name: String,
    pub actor_id: ActorId,
    pub matrix_user_id: String,
    pub device_id: DeviceId,
    pub access_token: String,
    pub refresh_token: Option<String>,
    pub expires_at_unix_secs: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ViewerProfile {
    pub actor_id: ActorId,
    pub matrix_user_id: String,
    pub unread_notifications: u32,
    pub second_factor_required: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum PushTransport {
    Apns,
    Fcm,
    WebPush,
}

impl PushTransport {
    pub fn as_alkemio_wire(self) -> &'static str {
        match self {
            Self::Apns => "apns",
            Self::Fcm => "fcm",
            Self::WebPush => "webpush",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PushSubscriptionInfo {
    pub id: String,
    pub transport: String,
    pub status: String,
    pub user_agent: Option<String>,
}
