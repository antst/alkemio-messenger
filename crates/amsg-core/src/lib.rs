use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::Arc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use amsg_auth::{
    AuthMetadata, AuthorizationRequest, OidcClient, OidcConfig, SecureStore, TokenManager,
    TokenProvider,
};
use amsg_domain::{
    ActorId, AuthSession, ChatFilter, DeviceId, DomainError, DomainResult, Draft, HierarchyNode,
    HierarchyScope, LiveKitJoinCredentials, MatrixIdCodec, MediaAttachment, MediaVariant,
    MessageBody, MessageContent, MessageId, OutboxItem, OutboxPayload, OutboxState, PresenceState,
    PushSubscriptionInfo, PushTransport, RoomId, RoomMember, RoomMemberRole, RoomSummary,
    SendState, SyncStatus, TimelineItem, UserDirectoryEntry, ViewerProfile,
};
use amsg_graphql::AlkemioGraphqlClient;
use amsg_matrix::{MatrixAdapter, SearchResults, SendMediaRequest, TimelinePage};
use amsg_store::LocalStore;
use tokio::sync::{Notify, RwLock, broadcast, watch};
use tracing::{debug, warn};
use url::Url;
use uuid::Uuid;

const DEFAULT_MEDIA_CACHE_BYTES: u64 = 512 * 1024 * 1024; // 512 MiB
const CALL_HEARTBEAT_INTERVAL: Duration = Duration::from_secs(5);

/// Granular reactive events pushed from `MessengerEngine` to native UI shells.
#[derive(Debug, Clone)]
pub enum CoreEvent {
    SessionChanged { authenticated: bool },
    SyncStatusChanged(SyncStatus),
    RoomsUpdated(Vec<RoomSummary>),
    TimelineUpdated { room_id: RoomId },
    OutboxUpdated { room_id: RoomId },
    HierarchyUpdated(Vec<HierarchyNode>),
    CallStateChanged { room_id: RoomId, active: bool },
    Error { message: String },
}

#[derive(Debug, Clone)]
pub struct EnqueueMediaRequest {
    pub room_id: RoomId,
    pub local_path: String,
    pub filename: String,
    pub mime_type: String,
    pub caption: Option<MessageBody>,
    pub is_voice_note: bool,
    pub reply_to: Option<MessageId>,
    pub thread_root: Option<MessageId>,
}

#[derive(Debug, Clone)]
pub struct EngineConfig {
    pub homeserver_url: Url,
    pub graphql_url: Url,
    pub server_name: String,
    pub data_dir: PathBuf,
    pub oidc: OidcConfig,
    pub media_cache_max_bytes: u64,
}

impl EngineConfig {
    pub fn new(
        homeserver_url: Url,
        graphql_url: Url,
        server_name: impl Into<String>,
        data_dir: PathBuf,
        oidc: OidcConfig,
    ) -> Self {
        Self {
            homeserver_url,
            graphql_url,
            server_name: server_name.into(),
            data_dir,
            oidc,
            media_cache_max_bytes: DEFAULT_MEDIA_CACHE_BYTES,
        }
    }
}

struct ActiveRuntime {
    matrix: Arc<MatrixAdapter>,
    graphql: AlkemioGraphqlClient,
    actor_id: ActorId,
}

struct ActiveCall {
    creds: LiveKitJoinCredentials,
    stop_tx: watch::Sender<bool>,
}

/// Platform-independent Alkemio Messenger core ("TDLib in Rust").
/// Owns local SQLite state, optimistic outbox, LRU media cache, Sliding Sync loop,
/// Matrix + GraphQL coordination, LiveKit call heartbeats, and reactive events.
pub struct MessengerEngine {
    config: EngineConfig,
    http: reqwest::Client,
    oidc: OidcClient,
    tokens: Arc<TokenManager>,
    store: Arc<LocalStore>,
    runtime: RwLock<Option<Arc<ActiveRuntime>>>,
    pending_auth: RwLock<Option<(AuthMetadata, AuthorizationRequest)>>,
    sync_stop: RwLock<Option<watch::Sender<bool>>>,
    outbox_notify: Arc<Notify>,
    outbox_stop: RwLock<Option<watch::Sender<bool>>>,
    active_calls: RwLock<HashMap<RoomId, ActiveCall>>,
    push_subscription_id: RwLock<Option<Uuid>>,
    events: broadcast::Sender<CoreEvent>,
}

impl MessengerEngine {
    pub fn new(config: EngineConfig, secure_store: Arc<dyn SecureStore>) -> DomainResult<Self> {
        let store = Arc::new(LocalStore::open(
            &config.data_dir,
            config.media_cache_max_bytes,
        )?);
        let recovered = store.recover_in_flight_outbox()?;
        if recovered > 0 {
            debug!(recovered, "recovered in-flight outbox items on startup");
        }

        let http = reqwest::Client::new();
        let oidc = OidcClient::new(http.clone());
        let tokens = Arc::new(TokenManager::new(
            oidc.clone(),
            config.oidc.clone(),
            secure_store,
        ));
        let (events, _) = broadcast::channel(512);

        Ok(Self {
            config,
            http,
            oidc,
            tokens,
            store,
            runtime: RwLock::new(None),
            pending_auth: RwLock::new(None),
            sync_stop: RwLock::new(None),
            outbox_notify: Arc::new(Notify::new()),
            outbox_stop: RwLock::new(None),
            active_calls: RwLock::new(HashMap::new()),
            push_subscription_id: RwLock::new(None),
            events,
        })
    }

    pub fn subscribe(&self) -> broadcast::Receiver<CoreEvent> {
        self.events.subscribe()
    }

    pub fn store(&self) -> &Arc<LocalStore> {
        &self.store
    }

    // ---- Authentication & Session Lifecycle ----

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

        let now = now_secs();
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
            expires_at_unix_secs: token_resp.expires_in.map(|s| now + s as i64),
        };

        self.activate_session(session.clone()).await?;
        Ok(session)
    }

    /// Directly activates a pre-obtained `AuthSession` (useful for dev prototyping and tests).
    pub async fn login_with_session(&self, session: AuthSession) -> DomainResult<()> {
        self.activate_session(session).await
    }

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
        let token_provider: Arc<dyn TokenProvider> = self.tokens.clone();
        let matrix = Arc::new(
            MatrixAdapter::connect(
                &session,
                &matrix_dir,
                self.http.clone(),
                token_provider.clone(),
            )
            .await?,
        );
        let graphql = AlkemioGraphqlClient::new(
            self.http.clone(),
            self.config.graphql_url.clone(),
            token_provider,
        );

        let rt = Arc::new(ActiveRuntime {
            matrix,
            graphql,
            actor_id: session.actor_id,
        });
        *self.runtime.write().await = Some(rt.clone());
        self.spawn_outbox_worker(rt).await;

        let _ = self.events.send(CoreEvent::SessionChanged {
            authenticated: true,
        });
        Ok(())
    }

    // ---- Background Sliding Sync ----

    pub async fn start_sync(&self) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        if self.sync_stop.read().await.is_some() {
            return Ok(());
        }

        let (stop_tx, stop_rx) = watch::channel(false);
        *self.sync_stop.write().await = Some(stop_tx);

        let matrix = rt.matrix.clone();
        let store = self.store.clone();
        let events = self.events.clone();

        tokio::spawn(async move {
            matrix
                .run_sliding_sync_loop(
                    stop_rx,
                    |status| {
                        let _ = events.send(CoreEvent::SyncStatusChanged(status));
                    },
                    |rooms, changed_rooms| {
                        for room in &rooms {
                            if let Err(err) = store.upsert_room(room) {
                                warn!(error = %err, "failed to persist synced room");
                            }
                        }
                        if let Ok(cached) = store.list_conversations(&ChatFilter::All, false) {
                            let _ = events.send(CoreEvent::RoomsUpdated(cached));
                        }
                        for rid in changed_rooms {
                            let _ = events.send(CoreEvent::TimelineUpdated { room_id: rid });
                        }
                    },
                )
                .await;
        });

        Ok(())
    }

    pub async fn stop_sync(&self) {
        if let Some(tx) = self.sync_stop.write().await.take() {
            let _ = tx.send(true);
        }
    }

    // ---- Instant Local-First Reads (TDLib pattern) ----

    pub fn cached_conversations(
        &self,
        filter: &ChatFilter,
        include_archived: bool,
    ) -> DomainResult<Vec<RoomSummary>> {
        self.store.list_conversations(filter, include_archived)
    }

    pub fn cached_timeline(
        &self,
        room_id: RoomId,
        before_ts_ms: Option<i64>,
        limit: usize,
    ) -> DomainResult<Vec<TimelineItem>> {
        self.store.list_timeline(room_id, before_ts_ms, limit)
    }

    pub fn cached_thread(
        &self,
        room_id: RoomId,
        thread_root_id: MessageId,
        limit: usize,
    ) -> DomainResult<Vec<TimelineItem>> {
        self.store.list_thread(room_id, thread_root_id, limit)
    }

    pub fn load_hierarchy_scope(&self, scope_id: Option<Uuid>) -> DomainResult<HierarchyScope> {
        self.store.load_hierarchy_scope(scope_id)
    }

    pub fn get_draft(&self, room_id: RoomId) -> DomainResult<Option<Draft>> {
        self.store.get_draft(room_id)
    }

    pub fn save_draft(&self, draft: &Draft) -> DomainResult<()> {
        self.store.save_draft(draft)?;
        if let Ok(rooms) = self.store.list_conversations(&ChatFilter::All, false) {
            let _ = self.events.send(CoreEvent::RoomsUpdated(rooms));
        }
        Ok(())
    }

    pub fn clear_draft(&self, room_id: RoomId) -> DomainResult<()> {
        self.store.clear_draft(room_id)?;
        if let Ok(rooms) = self.store.list_conversations(&ChatFilter::All, false) {
            let _ = self.events.send(CoreEvent::RoomsUpdated(rooms));
        }
        Ok(())
    }

    // ---- Optimistic Outbox Send, Edit, React, Redact, Media ----

    /// Enqueues a text/reply/thread message into the persistent outbox and writes an
    /// immediate `LocalEcho` into SQLite so the UI renders it instantaneously.
    pub async fn enqueue_text_message(
        &self,
        room_id: RoomId,
        body: MessageBody,
        reply_to: Option<MessageId>,
        thread_root: Option<MessageId>,
    ) -> DomainResult<OutboxItem> {
        let rt = self.require_runtime().await?;
        let now = now_ms();
        let txn_id = Uuid::new_v4();
        let echo_id = MessageId(Uuid::now_v7());

        let echo = TimelineItem {
            id: echo_id,
            matrix_event_id: format!("${}", echo_id.0),
            room_id,
            sender_id: rt.actor_id,
            sender_name: None,
            sender_avatar_mxc: None,
            timestamp_ms: now,
            content: MessageContent::Text(body.clone()),
            is_edited: false,
            reply_to: reply_to.map(|target| amsg_domain::ReplyPreview {
                target_message_id: target,
                sender_id: rt.actor_id,
                sender_name: None,
                snippet: String::new(),
            }),
            thread_root_id: thread_root,
            thread_summary: None,
            reactions: Vec::new(),
            send_state: SendState::LocalEcho,
        };

        let item = OutboxItem {
            txn_id,
            room_id,
            local_echo_id: echo_id,
            payload: OutboxPayload::Text {
                body,
                reply_to,
                thread_root,
            },
            state: OutboxState::Pending,
            attempts: 0,
            last_error: None,
            created_at_ms: now,
        };

        self.store.upsert_message(&echo)?;
        self.store.enqueue_outbox(&item)?;
        self.store.clear_draft(room_id)?;

        let _ = self.events.send(CoreEvent::TimelineUpdated { room_id });
        let _ = self.events.send(CoreEvent::OutboxUpdated { room_id });
        self.outbox_notify.notify_one();

        Ok(item)
    }

    pub async fn enqueue_media_message(
        &self,
        req: EnqueueMediaRequest,
    ) -> DomainResult<OutboxItem> {
        let _ = self.require_runtime().await?;
        let now = now_ms();
        let txn_id = Uuid::new_v4();
        let echo_id = MessageId(Uuid::now_v7());

        let item = OutboxItem {
            txn_id,
            room_id: req.room_id,
            local_echo_id: echo_id,
            payload: OutboxPayload::Media {
                local_path: req.local_path,
                filename: req.filename,
                mime_type: req.mime_type,
                caption: req.caption,
                is_voice_note: req.is_voice_note,
                reply_to: req.reply_to,
                thread_root: req.thread_root,
            },
            state: OutboxState::Pending,
            attempts: 0,
            last_error: None,
            created_at_ms: now,
        };

        self.store.enqueue_outbox(&item)?;
        let _ = self.events.send(CoreEvent::OutboxUpdated {
            room_id: req.room_id,
        });
        self.outbox_notify.notify_one();
        Ok(item)
    }

    pub async fn retry_outbox_item(&self, txn_id: Uuid) -> DomainResult<()> {
        self.store.retry_outbox_item(txn_id)?;
        self.outbox_notify.notify_one();
        Ok(())
    }

    pub async fn cancel_outbox_item(&self, txn_id: Uuid) -> DomainResult<()> {
        if let Some(removed) = self.store.remove_outbox_item(txn_id)? {
            let _ = self.store.delete_message(removed.local_echo_id);
            let _ = self.events.send(CoreEvent::TimelineUpdated {
                room_id: removed.room_id,
            });
            let _ = self.events.send(CoreEvent::OutboxUpdated {
                room_id: removed.room_id,
            });
        }
        Ok(())
    }

    pub async fn edit_message(
        &self,
        room_id: RoomId,
        target: MessageId,
        new_body: MessageBody,
    ) -> DomainResult<MessageId> {
        let rt = self.require_runtime().await?;
        rt.matrix
            .edit_text_with_txn(room_id, Uuid::new_v4(), target, &new_body)
            .await
    }

    pub async fn send_reaction(
        &self,
        room_id: RoomId,
        target: MessageId,
        key: &str,
    ) -> DomainResult<MessageId> {
        let rt = self.require_runtime().await?;
        rt.matrix
            .send_reaction_with_txn(room_id, Uuid::new_v4(), target, key)
            .await
    }

    pub async fn redact_message(
        &self,
        room_id: RoomId,
        target: MessageId,
        reason: Option<&str>,
    ) -> DomainResult<MessageId> {
        let rt = self.require_runtime().await?;
        rt.matrix
            .redact_with_txn(room_id, Uuid::new_v4(), target, reason)
            .await
    }

    // ---- Timeline, Threads, Ephemeral State & Search ----

    pub async fn fetch_room_history(
        &self,
        room_id: RoomId,
        from_token: Option<&str>,
        limit: u32,
    ) -> DomainResult<TimelinePage> {
        let rt = self.require_runtime().await?;
        let page = rt.matrix.fetch_messages(room_id, from_token, limit).await?;
        for item in &page.items {
            self.store.upsert_message(item)?;
        }
        let _ = self.events.send(CoreEvent::TimelineUpdated { room_id });
        Ok(page)
    }

    pub async fn fetch_room_threads(
        &self,
        room_id: RoomId,
        from_token: Option<&str>,
        limit: u32,
    ) -> DomainResult<TimelinePage> {
        let rt = self.require_runtime().await?;
        rt.matrix.fetch_threads(room_id, from_token, limit).await
    }

    pub async fn fetch_thread_replies(
        &self,
        room_id: RoomId,
        root_id: MessageId,
        from_token: Option<&str>,
        limit: u32,
    ) -> DomainResult<TimelinePage> {
        let rt = self.require_runtime().await?;
        let page = rt
            .matrix
            .fetch_thread_replies(room_id, root_id, from_token, limit)
            .await?;
        for item in &page.items {
            self.store.upsert_message(item)?;
        }
        Ok(page)
    }

    pub async fn set_typing(&self, room_id: RoomId, typing: bool) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        rt.matrix.set_typing(room_id, typing).await
    }

    pub async fn mark_read(
        &self,
        room_id: RoomId,
        event_id: MessageId,
        private: bool,
        thread_root: Option<MessageId>,
    ) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        rt.matrix
            .mark_read(room_id, event_id, private, thread_root)
            .await
    }

    pub async fn set_presence(
        &self,
        presence: PresenceState,
        status_msg: Option<&str>,
    ) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        rt.matrix.set_presence(presence, status_msg).await
    }

    pub async fn search_messages(
        &self,
        term: &str,
        rooms: Option<&[RoomId]>,
        limit: u32,
        next_batch: Option<&str>,
    ) -> DomainResult<SearchResults> {
        let rt = self.require_runtime().await?;
        rt.matrix
            .search_messages(term, rooms, limit, next_batch)
            .await
    }

    // ---- Media Pipeline (LRU Cache + Authenticated Fetch) ----

    pub async fn fetch_media_path(
        &self,
        mxc_uri: &str,
        variant: MediaVariant,
    ) -> DomainResult<PathBuf> {
        if let Some(cached) = self.store.get_cached_media(mxc_uri, variant)? {
            return Ok(cached);
        }
        let rt = self.require_runtime().await?;
        let (bytes, _ct) = rt.matrix.download_media(mxc_uri, variant).await?;
        self.store.put_cached_media(mxc_uri, variant, &bytes)
    }

    // ---- DM & Group Conversation Management ----

    pub async fn search_users(
        &self,
        term: &str,
        limit: u32,
    ) -> DomainResult<Vec<UserDirectoryEntry>> {
        let rt = self.require_runtime().await?;
        rt.matrix.search_users(term, limit).await
    }

    pub async fn create_direct(&self, peer: ActorId) -> DomainResult<RoomId> {
        let rt = self.require_runtime().await?;
        rt.matrix.create_direct(peer).await
    }

    pub async fn create_group(
        &self,
        name: Option<&str>,
        topic: Option<&str>,
        invitees: &[ActorId],
        avatar_mxc: Option<&str>,
    ) -> DomainResult<RoomId> {
        let rt = self.require_runtime().await?;
        rt.matrix
            .create_group(name, topic, invitees, avatar_mxc)
            .await
    }

    pub async fn list_members(&self, room_id: RoomId) -> DomainResult<Vec<RoomMember>> {
        let rt = self.require_runtime().await?;
        rt.matrix.list_members(room_id).await
    }

    pub async fn invite_member(&self, room_id: RoomId, actor_id: ActorId) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        rt.matrix.invite_member(room_id, actor_id).await
    }

    pub async fn kick_member(
        &self,
        room_id: RoomId,
        actor_id: ActorId,
        reason: Option<&str>,
    ) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        rt.matrix.kick_member(room_id, actor_id, reason).await
    }

    pub async fn ban_member(
        &self,
        room_id: RoomId,
        actor_id: ActorId,
        reason: Option<&str>,
    ) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        rt.matrix.ban_member(room_id, actor_id, reason).await
    }

    pub async fn unban_member(&self, room_id: RoomId, actor_id: ActorId) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        rt.matrix.unban_member(room_id, actor_id).await
    }

    pub async fn leave_room(&self, room_id: RoomId) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        rt.matrix.leave_room(room_id).await
    }

    pub async fn set_room_name(&self, room_id: RoomId, name: &str) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        rt.matrix.set_room_name(room_id, name).await
    }

    pub async fn set_room_avatar(&self, room_id: RoomId, mxc_uri: &str) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        rt.matrix.set_room_avatar(room_id, mxc_uri).await
    }

    pub async fn set_member_role(
        &self,
        room_id: RoomId,
        actor_id: ActorId,
        role: RoomMemberRole,
    ) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        rt.matrix.set_member_role(room_id, actor_id, role).await
    }

    pub async fn set_room_pinned(&self, room_id: RoomId, pinned: bool) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        rt.matrix.set_room_pinned(room_id, pinned).await?;
        if let Some(mut room) = self.store.get_room(room_id)? {
            room.is_pinned = pinned;
            self.store.upsert_room(&room)?;
            if let Ok(all) = self.store.list_conversations(&ChatFilter::All, false) {
                let _ = self.events.send(CoreEvent::RoomsUpdated(all));
            }
        }
        Ok(())
    }

    pub async fn set_room_archived(&self, room_id: RoomId, archived: bool) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        rt.matrix.set_room_archived(room_id, archived).await?;
        if let Some(mut room) = self.store.get_room(room_id)? {
            room.is_archived = archived;
            self.store.upsert_room(&room)?;
            if let Ok(all) = self.store.list_conversations(&ChatFilter::All, false) {
                let _ = self.events.send(CoreEvent::RoomsUpdated(all));
            }
        }
        Ok(())
    }

    pub async fn reset_virtual_contributor_conversation(
        &self,
        room_id: RoomId,
    ) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        rt.graphql.reset_conversation(room_id).await
    }

    // ---- Calls (MatrixRTC + LiveKit Heartbeat) ----

    pub async fn join_call(
        &self,
        room_id: RoomId,
        call_id: &str,
    ) -> DomainResult<LiveKitJoinCredentials> {
        let rt = self.require_runtime().await?;
        let creds = rt.matrix.join_call(room_id, call_id).await?;

        let (stop_tx, mut stop_rx) = watch::channel(false);
        if let Some(delay_id) = creds.delayed_leave_id.clone() {
            let matrix = rt.matrix.clone();
            tokio::spawn(async move {
                loop {
                    tokio::select! {
                        _ = tokio::time::sleep(CALL_HEARTBEAT_INTERVAL) => {
                            if let Err(err) = matrix.heartbeat_call(&delay_id).await {
                                warn!(error = %err, delay_id, "MSC4140 call heartbeat failed");
                            }
                        }
                        _ = stop_rx.changed() => {
                            if *stop_rx.borrow() {
                                break;
                            }
                        }
                    }
                }
            });
        }

        if let Some(prev) = self.active_calls.write().await.insert(
            room_id,
            ActiveCall {
                creds: creds.clone(),
                stop_tx,
            },
        ) {
            let _ = prev.stop_tx.send(true);
        }

        let _ = self.events.send(CoreEvent::CallStateChanged {
            room_id,
            active: true,
        });
        Ok(creds)
    }

    pub async fn leave_call(&self, room_id: RoomId) -> DomainResult<()> {
        let active = self.active_calls.write().await.remove(&room_id);
        let Some(call) = active else {
            return Ok(());
        };
        let _ = call.stop_tx.send(true);
        if let Ok(rt) = self.require_runtime().await {
            rt.matrix.leave_call(&call.creds).await?;
        }
        let _ = self.events.send(CoreEvent::CallStateChanged {
            room_id,
            active: false,
        });
        Ok(())
    }

    // ---- Viewer & Native Push ----

    pub async fn viewer(&self) -> DomainResult<ViewerProfile> {
        let rt = self.require_runtime().await?;
        rt.graphql.viewer().await
    }

    pub async fn register_push_token(
        &self,
        transport: PushTransport,
        device_token: &str,
        user_agent: Option<&str>,
    ) -> DomainResult<PushSubscriptionInfo> {
        let rt = self.require_runtime().await?;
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
        let rt = self.require_runtime().await?;
        let _ = rt.graphql.reset_push_badge_count().await?;
        Ok(())
    }

    pub async fn logout(&self) -> DomainResult<()> {
        self.stop_sync().await;
        if let Some(tx) = self.outbox_stop.write().await.take() {
            let _ = tx.send(true);
        }

        // Leave any active calls cleanly.
        let calls: Vec<RoomId> = self.active_calls.read().await.keys().copied().collect();
        for room_id in calls {
            let _ = self.leave_call(room_id).await;
        }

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

    // ---- Internal Outbox Worker ----

    async fn spawn_outbox_worker(&self, rt: Arc<ActiveRuntime>) {
        if let Some(prev) = self.outbox_stop.write().await.take() {
            let _ = prev.send(true);
        }
        let (stop_tx, mut stop_rx) = watch::channel(false);
        *self.outbox_stop.write().await = Some(stop_tx);

        let store = self.store.clone();
        let notify = self.outbox_notify.clone();
        let events = self.events.clone();

        tokio::spawn(async move {
            loop {
                drain_outbox_once(&store, &rt, &events).await;
                tokio::select! {
                    _ = notify.notified() => {}
                    _ = stop_rx.changed() => {
                        if *stop_rx.borrow() {
                            break;
                        }
                    }
                }
            }
        });
    }

    async fn require_runtime(&self) -> DomainResult<Arc<ActiveRuntime>> {
        self.runtime
            .read()
            .await
            .clone()
            .ok_or_else(|| DomainError::Unauthenticated("not signed in".into()))
    }
}

async fn drain_outbox_once(
    store: &LocalStore,
    rt: &ActiveRuntime,
    events: &broadcast::Sender<CoreEvent>,
) {
    let Ok(pending) = store.list_pending_outbox() else {
        return;
    };

    for item in pending {
        if store.mark_outbox_sending(item.txn_id).is_err() {
            continue;
        }

        let result = dispatch_outbox_item(rt, &item).await;
        match result {
            Ok(confirmed_id) => {
                if let OutboxPayload::Text {
                    ref body,
                    reply_to,
                    thread_root,
                } = item.payload
                {
                    let confirmed = TimelineItem {
                        id: confirmed_id,
                        matrix_event_id: rt.matrix.codec().format_event(confirmed_id),
                        room_id: item.room_id,
                        sender_id: rt.actor_id,
                        sender_name: None,
                        sender_avatar_mxc: None,
                        timestamp_ms: now_ms(),
                        content: MessageContent::Text(body.clone()),
                        is_edited: false,
                        reply_to: reply_to.map(|target| amsg_domain::ReplyPreview {
                            target_message_id: target,
                            sender_id: rt.actor_id,
                            sender_name: None,
                            snippet: String::new(),
                        }),
                        thread_root_id: thread_root,
                        thread_summary: None,
                        reactions: Vec::new(),
                        send_state: SendState::Sent,
                    };
                    let _ = store.promote_local_echo(item.local_echo_id, &confirmed);
                }
                let _ = store.remove_outbox_item(item.txn_id);
            }
            Err(err) => {
                warn!(txn_id = %item.txn_id, error = %err, "outbox send failed");
                let _ = store.mark_outbox_failed(item.txn_id, &err.to_string());
                let _ = events.send(CoreEvent::Error {
                    message: format!("Failed to send message: {err}"),
                });
            }
        }

        let _ = events.send(CoreEvent::TimelineUpdated {
            room_id: item.room_id,
        });
        let _ = events.send(CoreEvent::OutboxUpdated {
            room_id: item.room_id,
        });
    }
}

async fn dispatch_outbox_item(rt: &ActiveRuntime, item: &OutboxItem) -> DomainResult<MessageId> {
    match &item.payload {
        OutboxPayload::Text {
            body,
            reply_to,
            thread_root,
        } => {
            rt.matrix
                .send_text_with_txn(item.room_id, item.txn_id, body, *reply_to, *thread_root)
                .await
        }
        OutboxPayload::Edit {
            target_message_id,
            new_body,
        } => {
            rt.matrix
                .edit_text_with_txn(item.room_id, item.txn_id, *target_message_id, new_body)
                .await
        }
        OutboxPayload::Reaction {
            target_message_id,
            key,
        } => {
            rt.matrix
                .send_reaction_with_txn(item.room_id, item.txn_id, *target_message_id, key)
                .await
        }
        OutboxPayload::Redaction {
            target_message_id,
            reason,
        } => {
            rt.matrix
                .redact_with_txn(
                    item.room_id,
                    item.txn_id,
                    *target_message_id,
                    reason.as_deref(),
                )
                .await
        }
        OutboxPayload::Media {
            local_path,
            filename,
            mime_type,
            caption,
            is_voice_note,
            reply_to,
            thread_root,
        } => {
            let bytes = tokio::fs::read(local_path)
                .await
                .map_err(|e| DomainError::Storage(format!("read upload file {local_path}: {e}")))?;
            let size = bytes.len() as u64;
            let mxc_uri = rt.matrix.upload_media(filename, mime_type, bytes).await?;
            let msgtype = if mime_type.starts_with("image/") {
                "m.image"
            } else if mime_type.starts_with("video/") {
                "m.video"
            } else if mime_type.starts_with("audio/") || *is_voice_note {
                "m.audio"
            } else {
                "m.file"
            };
            let attachment = MediaAttachment {
                mxc_uri,
                filename: Some(filename.clone()),
                mime_type: Some(mime_type.clone()),
                size_bytes: Some(size),
                width: None,
                height: None,
                duration_ms: None,
                thumbnail_mxc_uri: None,
            };
            rt.matrix
                .send_media_with_txn(SendMediaRequest {
                    room_id: item.room_id,
                    txn_id: item.txn_id,
                    msgtype,
                    media: &attachment,
                    caption: caption.as_ref(),
                    is_voice_note: *is_voice_note,
                    reply_to: *reply_to,
                    thread_root: *thread_root,
                })
                .await
        }
    }
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

fn now_secs() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}
