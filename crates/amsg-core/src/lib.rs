use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::Arc;

use amsg_auth::{
    AuthMetadata, AuthorizationRequest, OidcClient, OidcConfig, SecureStore, TokenManager,
    TokenProvider,
};
use amsg_domain::{
    ActorId, AuthSession, DeviceId, DomainError, DomainResult, HierarchyNode, MatrixIdCodec,
    MessageBody, MessageId, PushSubscriptionInfo, PushTransport, RoomId, RoomSummary, ViewerProfile,
};
use amsg_graphql::AlkemioGraphqlClient;
use amsg_matrix::MatrixAdapter;
use tokio::sync::{RwLock, broadcast};
use url::Url;
use uuid::Uuid;

/// Events emitted by `MessengerEngine` to native UI shells (macOS, iOS, Android, etc.).
#[derive(Debug, Clone)]
pub enum CoreEvent {
    SessionChanged { authenticated: bool },
    RoomsUpdated(Vec<RoomSummary>),
    HierarchyUpdated(Vec<HierarchyNode>),
    SyncStateChanged { connected: bool },
    Error { message: String },
}

#[derive(Debug, Clone)]
pub struct EngineConfig {
    pub homeserver_url: Url,
    pub graphql_url: Url,
    pub server_name: String,
    pub data_dir: PathBuf,
    pub oidc: OidcConfig,
}

struct ActiveRuntime {
    matrix: MatrixAdapter,
    graphql: AlkemioGraphqlClient,
}

/// Platform-independent Alkemio Messenger core.
/// Owns session lifecycle, Matrix + GraphQL coordination, local drafts,
/// conversation & hierarchy snapshots, push registration, and reactive events.
pub struct MessengerEngine {
    config: EngineConfig,
    http: reqwest::Client,
    oidc: OidcClient,
    tokens: Arc<TokenManager>,
    runtime: RwLock<Option<ActiveRuntime>>,
    pending_auth: RwLock<Option<(AuthMetadata, AuthorizationRequest)>>,
    drafts: RwLock<HashMap<RoomId, String>>,
    push_subscription_id: RwLock<Option<Uuid>>,
    events: broadcast::Sender<CoreEvent>,
}

impl MessengerEngine {
    pub fn new(config: EngineConfig, secure_store: Arc<dyn SecureStore>) -> Self {
        let http = reqwest::Client::new();
        let oidc = OidcClient::new(http.clone());
        let tokens = Arc::new(TokenManager::new(
            oidc.clone(),
            config.oidc.clone(),
            secure_store,
        ));
        let (events, _) = broadcast::channel(256);

        Self {
            config,
            http,
            oidc,
            tokens,
            runtime: RwLock::new(None),
            pending_auth: RwLock::new(None),
            drafts: RwLock::new(HashMap::new()),
            push_subscription_id: RwLock::new(None),
            events,
        }
    }

    pub fn subscribe(&self) -> broadcast::Receiver<CoreEvent> {
        self.events.subscribe()
    }

    /// Step 1 of OAuth 2.0 PKCE login: discovers `server-go` OIDC metadata and returns
    /// an authorize URL for the native browser shim (`ASWebAuthenticationSession` / Custom Tabs).
    pub async fn begin_login(&self) -> DomainResult<AuthorizationRequest> {
        let metadata = self.oidc.discover(&self.config.homeserver_url).await?;
        self.tokens.set_metadata(metadata.clone()).await;

        let device_id = DeviceId::generate();
        let req = self
            .oidc
            .build_authorization_request(&metadata, &self.config.oidc, device_id)?;

        *self.pending_auth.write().await = Some((metadata, req.clone()));
        Ok(req)
    }

    /// Step 2 of OAuth 2.0 PKCE login: validates state, exchanges authorization code,
    /// binds the Matrix + GraphQL runtime, and persists the session to `SecureStore`.
    pub async fn complete_login(
        &self,
        code: &str,
        returned_state: &str,
        actor_id: ActorId,
    ) -> DomainResult<AuthSession> {
        let (metadata, pending) = self
            .pending_auth
            .write()
            .await
            .take()
            .ok_or_else(|| DomainError::Unauthenticated("no pending login flow".into()))?;

        if pending.state != returned_state {
            return Err(DomainError::Unauthenticated("OAuth state mismatch".into()));
        }

        let token_resp = self
            .oidc
            .exchange_code(&metadata, &self.config.oidc, code, &pending.pkce_verifier)
            .await?;

        let codec = MatrixIdCodec::new(&self.config.server_name)?;
        let session = AuthSession {
            homeserver_url: self.config.homeserver_url.clone(),
            graphql_url: self.config.graphql_url.clone(),
            server_name: self.config.server_name.clone(),
            actor_id,
            matrix_user_id: codec.format_user(actor_id),
            device_id: pending.device_id,
            access_token: token_resp.access_token,
            refresh_token: token_resp.refresh_token,
            expires_at_unix_secs: token_resp.expires_in.map(|s| s as i64),
        };

        self.activate_session(session.clone()).await?;
        Ok(session)
    }

    /// Restores a previously saved session from platform `SecureStore` on app launch.
    pub async fn restore_session(&self) -> DomainResult<Option<AuthSession>> {
        let Some(session) = self.tokens.restore_session().await? else {
            return Ok(None);
        };
        self.activate_session(session.clone()).await?;
        Ok(Some(session))
    }

    async fn activate_session(&self, session: AuthSession) -> DomainResult<()> {
        self.tokens.set_session(session.clone()).await?;

        let matrix_dir = self.config.data_dir.join("matrix-store");
        let matrix = MatrixAdapter::connect(&session, &matrix_dir).await?;
        let token_provider: Arc<dyn TokenProvider> = self.tokens.clone();
        let graphql = AlkemioGraphqlClient::new(
            self.http.clone(),
            self.config.graphql_url.clone(),
            token_provider,
        );

        *self.runtime.write().await = Some(ActiveRuntime { matrix, graphql });
        let _ = self.events.send(CoreEvent::SessionChanged {
            authenticated: true,
        });
        Ok(())
    }

    pub async fn viewer(&self) -> DomainResult<ViewerProfile> {
        let guard = self.runtime.read().await;
        let rt = guard
            .as_ref()
            .ok_or_else(|| DomainError::Unauthenticated("not signed in".into()))?;
        rt.graphql.viewer().await
    }

    /// Snapshots conversations (DMs & Groups in MVP) enriched with local drafts.
    pub async fn list_conversations(&self) -> DomainResult<Vec<RoomSummary>> {
        let guard = self.runtime.read().await;
        let rt = guard
            .as_ref()
            .ok_or_else(|| DomainError::Unauthenticated("not signed in".into()))?;

        let mut rooms = rt.matrix.snapshot_rooms(false).await;
        let drafts = self.drafts.read().await;
        for room in &mut rooms {
            room.draft_text = drafts.get(&room.id).cloned();
        }
        Ok(rooms)
    }

    pub async fn set_draft(&self, room_id: RoomId, text: Option<String>) {
        let mut drafts = self.drafts.write().await;
        match text.filter(|t| !t.trim().is_empty()) {
            Some(t) => {
                drafts.insert(room_id, t);
            }
            None => {
                drafts.remove(&room_id);
            }
        }
    }

    pub async fn send_text(&self, room_id: RoomId, body: MessageBody) -> DomainResult<MessageId> {
        let guard = self.runtime.read().await;
        let rt = guard
            .as_ref()
            .ok_or_else(|| DomainError::Unauthenticated("not signed in".into()))?;
        let msg_id = rt.matrix.send_text(room_id, body).await?;
        self.set_draft(room_id, None).await;
        Ok(msg_id)
    }

    pub async fn register_push_token(
        &self,
        transport: PushTransport,
        device_token: &str,
        user_agent: Option<&str>,
    ) -> DomainResult<PushSubscriptionInfo> {
        let guard = self.runtime.read().await;
        let rt = guard
            .as_ref()
            .ok_or_else(|| DomainError::Unauthenticated("not signed in".into()))?;
        let info = rt
            .graphql
            .subscribe_push(transport, device_token, user_agent)
            .await?;
        if let Ok(uuid) = Uuid::parse_str(&info.id) {
            *self.push_subscription_id.write().await = Some(uuid);
        }
        Ok(info)
    }

    pub async fn reset_push_badge(&self) -> DomainResult<()> {
        let guard = self.runtime.read().await;
        let rt = guard
            .as_ref()
            .ok_or_else(|| DomainError::Unauthenticated("not signed in".into()))?;
        let _ = rt.graphql.reset_push_badge_count().await?;
        Ok(())
    }

    /// Clean sign-out: unbinds native push token (cross-user-leak control), revokes the
    /// Hydra Matrix device grant, and clears `SecureStore`.
    pub async fn logout(&self) -> DomainResult<()> {
        let active = self.runtime.write().await.take();
        if let Some(rt) = active {
            if let Some(sub_id) = self.push_subscription_id.write().await.take() {
                let _ = rt.graphql.unsubscribe_push(sub_id).await;
            }
            let _ = rt.matrix.logout().await;
        }
        self.tokens.clear_session().await?;
        let _ = self.events.send(CoreEvent::SessionChanged {
            authenticated: false,
        });
        Ok(())
    }
}
