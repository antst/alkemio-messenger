use std::path::PathBuf;
use std::sync::Arc;

use amsg_auth::{OidcConfig, SecureStore};
use amsg_core::{EngineConfig, MessengerEngine};
use amsg_domain::{
    ActorId, DomainError, DomainResult, Mentions, MessageBody, PushTransport, RoomId, RoomKind,
    RoomSummary,
};
use url::Url;
use uuid::Uuid;

uniffi::setup_scaffolding!();

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum FfiError {
    #[error("invalid argument: {message}")]
    InvalidArgument { message: String },
    #[error("unauthenticated: {message}")]
    Unauthenticated { message: String },
    #[error("second factor required")]
    SecondFactorRequired,
    #[error("network error: {message}")]
    Network { message: String },
    #[error("storage error: {message}")]
    Storage { message: String },
    #[error("internal error: {message}")]
    Internal { message: String },
}

impl From<DomainError> for FfiError {
    fn from(err: DomainError) -> Self {
        match err {
            DomainError::InvalidId(message) | DomainError::InvalidConfig(message) => {
                Self::InvalidArgument { message }
            }
            DomainError::Unauthenticated(message) => Self::Unauthenticated { message },
            DomainError::SecondFactorRequired => Self::SecondFactorRequired,
            DomainError::Network(message) | DomainError::Unavailable(message) => {
                Self::Network { message }
            }
            DomainError::Storage(message) => Self::Storage { message },
            other => Self::Internal {
                message: other.to_string(),
            },
        }
    }
}

/// Platform-implemented encrypted key-value store (Apple Keychain on macOS/iOS,
/// Android Keystore on Android, Credential Manager on Windows, Secret Service on Linux).
#[uniffi::export(callback_interface)]
pub trait FfiSecureStore: Send + Sync {
    fn get(&self, key: String) -> Result<Option<String>, FfiError>;
    fn set(&self, key: String, value: String) -> Result<(), FfiError>;
    fn delete(&self, key: String) -> Result<(), FfiError>;
}

struct SecureStoreBridge(Box<dyn FfiSecureStore>);

impl SecureStore for SecureStoreBridge {
    fn get(&self, key: &str) -> DomainResult<Option<String>> {
        self.0
            .get(key.to_string())
            .map_err(|e| DomainError::Storage(e.to_string()))
    }

    fn set(&self, key: &str, value: &str) -> DomainResult<()> {
        self.0
            .set(key.to_string(), value.to_string())
            .map_err(|e| DomainError::Storage(e.to_string()))
    }

    fn delete(&self, key: &str) -> DomainResult<()> {
        self.0
            .delete(key.to_string())
            .map_err(|e| DomainError::Storage(e.to_string()))
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiEngineConfig {
    pub homeserver_url: String,
    pub graphql_url: String,
    pub server_name: String,
    pub data_dir: String,
    pub oauth_client_id: String,
    pub oauth_redirect_uri: String,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiLoginRequest {
    pub authorize_url: String,
    pub state: String,
    pub device_id: String,
}

#[derive(Debug, Clone, uniffi::Enum)]
pub enum FfiRoomKind {
    Direct,
    Group,
    Updates,
    Comments,
    Discussion,
}

impl From<RoomKind> for FfiRoomKind {
    fn from(kind: RoomKind) -> Self {
        match kind {
            RoomKind::Direct => Self::Direct,
            RoomKind::Group => Self::Group,
            RoomKind::Updates => Self::Updates,
            RoomKind::Comments => Self::Comments,
            RoomKind::Discussion => Self::Discussion,
        }
    }
}

#[derive(Debug, Clone, uniffi::Enum)]
pub enum FfiPushTransport {
    Apns,
    Fcm,
    WebPush,
}

impl From<FfiPushTransport> for PushTransport {
    fn from(t: FfiPushTransport) -> Self {
        match t {
            FfiPushTransport::Apns => Self::Apns,
            FfiPushTransport::Fcm => Self::Fcm,
            FfiPushTransport::WebPush => Self::WebPush,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiRoomSummary {
    pub id: String,
    pub matrix_room_id: String,
    pub kind: FfiRoomKind,
    pub title: String,
    pub topic: Option<String>,
    pub avatar_mxc: Option<String>,
    pub unread_count: u32,
    pub highlight_count: u32,
    pub last_message_preview: Option<String>,
    pub last_message_ts_ms: Option<i64>,
    pub is_pinned: bool,
    pub is_muted: bool,
    pub is_archived: bool,
    pub draft_text: Option<String>,
}

impl From<RoomSummary> for FfiRoomSummary {
    fn from(r: RoomSummary) -> Self {
        Self {
            id: r.id.0.to_string(),
            matrix_room_id: r.matrix_room_id,
            kind: r.kind.into(),
            title: r.title,
            topic: r.topic,
            avatar_mxc: r.avatar_mxc,
            unread_count: r.unread_count,
            highlight_count: r.highlight_count,
            last_message_preview: r.last_message_preview,
            last_message_ts_ms: r.last_message_ts_ms,
            is_pinned: r.is_pinned,
            is_muted: r.is_muted,
            is_archived: r.is_archived,
            draft_text: r.draft_text,
        }
    }
}

#[derive(uniffi::Object)]
pub struct AmsgClient {
    engine: Arc<MessengerEngine>,
}

#[uniffi::export(async_runtime = "tokio")]
impl AmsgClient {
    #[uniffi::constructor]
    pub fn new(
        config: FfiEngineConfig,
        secure_store: Box<dyn FfiSecureStore>,
    ) -> Result<Arc<Self>, FfiError> {
        let homeserver_url = Url::parse(&config.homeserver_url).map_err(|e| {
            FfiError::InvalidArgument {
                message: format!("invalid homeserver_url: {e}"),
            }
        })?;
        let graphql_url = Url::parse(&config.graphql_url).map_err(|e| {
            FfiError::InvalidArgument {
                message: format!("invalid graphql_url: {e}"),
            }
        })?;
        let redirect_uri = Url::parse(&config.oauth_redirect_uri).map_err(|e| {
            FfiError::InvalidArgument {
                message: format!("invalid oauth_redirect_uri: {e}"),
            }
        })?;

        let engine_config = EngineConfig {
            homeserver_url,
            graphql_url,
            server_name: config.server_name,
            data_dir: PathBuf::from(config.data_dir),
            oidc: OidcConfig {
                client_id: config.oauth_client_id,
                redirect_uri,
                ..OidcConfig::default()
            },
        };

        let store: Arc<dyn SecureStore> = Arc::new(SecureStoreBridge(secure_store));
        Ok(Arc::new(Self {
            engine: Arc::new(MessengerEngine::new(engine_config, store)),
        }))
    }

    pub async fn begin_login(&self) -> Result<FfiLoginRequest, FfiError> {
        let req = self.engine.begin_login().await?;
        Ok(FfiLoginRequest {
            authorize_url: req.authorize_url.to_string(),
            state: req.state,
            device_id: req.device_id.0,
        })
    }

    pub async fn complete_login(
        &self,
        code: String,
        state: String,
        actor_uuid: String,
    ) -> Result<(), FfiError> {
        let uuid = Uuid::parse_str(&actor_uuid).map_err(|e| FfiError::InvalidArgument {
            message: format!("invalid actor_uuid: {e}"),
        })?;
        self.engine
            .complete_login(&code, &state, ActorId(uuid))
            .await?;
        Ok(())
    }

    pub async fn restore_session(&self) -> Result<bool, FfiError> {
        Ok(self.engine.restore_session().await?.is_some())
    }

    pub async fn list_conversations(&self) -> Result<Vec<FfiRoomSummary>, FfiError> {
        let rooms = self.engine.list_conversations().await?;
        Ok(rooms.into_iter().map(Into::into).collect())
    }

    pub async fn set_draft(&self, room_uuid: String, text: Option<String>) -> Result<(), FfiError> {
        let uuid = Uuid::parse_str(&room_uuid).map_err(|e| FfiError::InvalidArgument {
            message: format!("invalid room_uuid: {e}"),
        })?;
        self.engine.set_draft(RoomId(uuid), text).await;
        Ok(())
    }

    pub async fn send_text_message(
        &self,
        room_uuid: String,
        plain: String,
        html: Option<String>,
    ) -> Result<String, FfiError> {
        let uuid = Uuid::parse_str(&room_uuid).map_err(|e| FfiError::InvalidArgument {
            message: format!("invalid room_uuid: {e}"),
        })?;
        let body = MessageBody {
            plain,
            html,
            mentions: Mentions::default(),
        };
        let msg_id = self.engine.send_text(RoomId(uuid), body).await?;
        Ok(msg_id.0.to_string())
    }

    pub async fn register_push_token(
        &self,
        transport: FfiPushTransport,
        device_token: String,
        user_agent: Option<String>,
    ) -> Result<String, FfiError> {
        let info = self
            .engine
            .register_push_token(transport.into(), &device_token, user_agent.as_deref())
            .await?;
        Ok(info.id)
    }

    pub async fn reset_push_badge(&self) -> Result<(), FfiError> {
        self.engine.reset_push_badge().await?;
        Ok(())
    }

    pub async fn logout(&self) -> Result<(), FfiError> {
        self.engine.logout().await?;
        Ok(())
    }
}
