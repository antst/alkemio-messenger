use std::path::Path;
use std::sync::Arc;
use std::time::Duration;

use amsg_auth::TokenProvider;
use amsg_domain::{
    ActorId, AuthSession, DeviceId, DomainError, DomainResult, LiveKitJoinCredentials,
    MatrixIdCodec, MediaVariant, MessageBody, MessageId, PresenceState, RoomCapabilities, RoomId,
    RoomKind, RoomMember, RoomMemberRole, RoomSummary, SyncStatus, UserDirectoryEntry,
};
use futures_util::{StreamExt, pin_mut};
use matrix_sdk::authentication::matrix::MatrixSession;
use matrix_sdk::ruma::{DeviceId as RumaDeviceId, OwnedUserId};
use matrix_sdk::{Client, Room, RoomState, SessionMeta, SessionTokens};
use tokio::sync::watch;
use tracing::{debug, warn};
use uuid::Uuid;

pub mod calls;
pub mod events;
pub mod http;
pub mod media;
pub mod messaging;
pub mod rooms;
pub mod search;

pub use messaging::{SendMediaRequest, TimelinePage};
pub use search::SearchResults;

/// Matrix transport adapter combining:
/// 1. `matrix-sdk` (E2EE disabled) for SQLite sync state & Simplified Sliding Sync (`MSC3575`)
/// 2. `MatrixHttp` sharing `TokenProvider` for strict-JSON `alkem-io/server-go` endpoints
///    (idempotent `txn_id` sends/threads/reactions/edits/redactions, Bearer media, search, LiveKit calls).
pub struct MatrixAdapter {
    client: Client,
    http: http::MatrixHttp,
    codec: MatrixIdCodec,
    my_actor_id: ActorId,
    device_id: DeviceId,
}

impl MatrixAdapter {
    pub async fn connect(
        session: &AuthSession,
        store_dir: &Path,
        http_client: reqwest::Client,
        tokens: Arc<dyn TokenProvider>,
    ) -> DomainResult<Self> {
        let codec = MatrixIdCodec::new(&session.server_name)?;

        let client = Client::builder()
            .homeserver_url(session.homeserver_url.as_str())
            .sqlite_store(store_dir, None)
            .build()
            .await
            .map_err(|e| DomainError::Protocol(format!("matrix client build failed: {e}")))?;

        let user_id = OwnedUserId::try_from(session.matrix_user_id.as_str())
            .map_err(|e| DomainError::InvalidId(format!("invalid matrix user_id: {e}")))?;
        let device_id = <&RumaDeviceId>::from(session.device_id.as_str()).to_owned();

        let matrix_session = MatrixSession {
            meta: SessionMeta { user_id, device_id },
            tokens: SessionTokens {
                access_token: session.access_token.clone(),
                refresh_token: session.refresh_token.clone(),
            },
        };

        client
            .matrix_auth()
            .restore_session(
                matrix_session,
                matrix_sdk::store::RoomLoadSettings::default(),
            )
            .await
            .map_err(|e| DomainError::Unauthenticated(format!("restore matrix session: {e}")))?;

        let matrix_http =
            http::MatrixHttp::new(http_client, session.homeserver_url.clone(), tokens);

        debug!(
            user = %session.matrix_user_id,
            device = %session.device_id.as_str(),
            "restored matrix-sdk session (E2EE disabled)"
        );

        Ok(Self {
            client,
            http: matrix_http,
            codec,
            my_actor_id: session.actor_id,
            device_id: session.device_id.clone(),
        })
    }

    pub fn codec(&self) -> &MatrixIdCodec {
        &self.codec
    }

    pub fn my_actor_id(&self) -> ActorId {
        self.my_actor_id
    }

    pub fn messaging(&self) -> messaging::MessagingOps<'_> {
        messaging::MessagingOps {
            http: &self.http,
            codec: &self.codec,
            my_actor_id: self.my_actor_id,
        }
    }

    pub fn rooms(&self) -> rooms::RoomOps<'_> {
        rooms::RoomOps {
            http: &self.http,
            codec: &self.codec,
            my_actor_id: self.my_actor_id,
        }
    }

    pub fn media(&self) -> media::MediaOps<'_> {
        media::MediaOps {
            http: &self.http,
            codec: &self.codec,
        }
    }

    pub fn search(&self) -> search::SearchOps<'_> {
        search::SearchOps {
            http: &self.http,
            codec: &self.codec,
            my_actor_id: self.my_actor_id,
        }
    }

    pub fn calls(&self) -> calls::CallOps<'_> {
        calls::CallOps {
            http: &self.http,
            codec: &self.codec,
            my_actor_id: self.my_actor_id,
            device_id: &self.device_id,
        }
    }

    /// Builds a Simplified Sliding Sync (`MSC3575`) instance against `server-go`.
    pub async fn build_sliding_sync(&self, id: &str) -> DomainResult<matrix_sdk::SlidingSync> {
        use matrix_sdk::{SlidingSyncList, SlidingSyncMode};

        let all_rooms = SlidingSyncList::builder("all_conversations")
            .sync_mode(SlidingSyncMode::new_selective().add_range(0..=99))
            .timeline_limit(1)
            .required_state(vec![
                (
                    matrix_sdk::ruma::events::StateEventType::RoomCreate,
                    "".into(),
                ),
                (
                    matrix_sdk::ruma::events::StateEventType::RoomName,
                    "".into(),
                ),
                (
                    matrix_sdk::ruma::events::StateEventType::RoomAvatar,
                    "".into(),
                ),
                (
                    matrix_sdk::ruma::events::StateEventType::RoomTopic,
                    "".into(),
                ),
                (
                    matrix_sdk::ruma::events::StateEventType::RoomPowerLevels,
                    "".into(),
                ),
                (
                    matrix_sdk::ruma::events::StateEventType::RoomEncryption,
                    "".into(),
                ),
            ]);

        let mut account_data =
            matrix_sdk::ruma::api::client::sync::sync_events::v5::request::AccountData::default();
        account_data.enabled = Some(true);

        let mut receipts =
            matrix_sdk::ruma::api::client::sync::sync_events::v5::request::Receipts::default();
        receipts.enabled = Some(true);

        let mut typing =
            matrix_sdk::ruma::api::client::sync::sync_events::v5::request::Typing::default();
        typing.enabled = Some(true);

        self.client
            .sliding_sync(id)
            .map_err(|e| DomainError::Protocol(format!("sliding sync init failed: {e}")))?
            .add_list(all_rooms)
            .with_account_data_extension(account_data)
            .with_receipt_extension(receipts)
            .with_typing_extension(typing)
            .build()
            .await
            .map_err(|e| DomainError::Protocol(format!("sliding sync build failed: {e}")))
    }

    /// Drives Simplified Sliding Sync (`MSC3575`) continuously with exponential backoff,
    /// calling `on_update` on every batch until `shutdown` signals `true`.
    pub async fn run_sliding_sync_loop<FStatus, FUpdate>(
        &self,
        mut shutdown: watch::Receiver<bool>,
        on_status: FStatus,
        on_update: FUpdate,
    ) where
        FStatus: Fn(SyncStatus) + Send + Sync,
        FUpdate: Fn(Vec<RoomSummary>, Vec<RoomId>) + Send + Sync,
    {
        let mut backoff_ms: u64 = 1_000;

        loop {
            if *shutdown.borrow() {
                on_status(SyncStatus::Disconnected);
                return;
            }

            on_status(SyncStatus::Connecting);
            let sync = match self.build_sliding_sync("amsg-main").await {
                Ok(s) => s,
                Err(err) => {
                    warn!(error = %err, backoff_ms, "failed to initialize sliding sync");
                    on_status(SyncStatus::Backoff {
                        retry_in_ms: backoff_ms,
                    });
                    tokio::select! {
                        _ = tokio::time::sleep(Duration::from_millis(backoff_ms)) => {}
                        _ = shutdown.changed() => {
                            if *shutdown.borrow() {
                                on_status(SyncStatus::Disconnected);
                                return;
                            }
                        }
                    }
                    backoff_ms = (backoff_ms * 2).min(30_000);
                    continue;
                }
            };

            let stream = sync.sync();
            pin_mut!(stream);

            loop {
                tokio::select! {
                    _ = shutdown.changed() => {
                        if *shutdown.borrow() {
                            on_status(SyncStatus::Disconnected);
                            return;
                        }
                    }
                    next = stream.next() => {
                        match next {
                            Some(Ok(summary)) => {
                                backoff_ms = 1_000;
                                on_status(SyncStatus::Syncing);
                                let rooms = self.snapshot_rooms(false).await;
                                let changed_ids: Vec<RoomId> = summary
                                    .rooms
                                    .iter()
                                    .filter_map(|r| self.codec.parse_room(r.as_str()).ok())
                                    .collect();
                                on_update(rooms, changed_ids);
                            }
                            Some(Err(err)) => {
                                warn!(error = %err, backoff_ms, "sliding sync error; retrying");
                                on_status(SyncStatus::Backoff { retry_in_ms: backoff_ms });
                                tokio::time::sleep(Duration::from_millis(backoff_ms)).await;
                                backoff_ms = (backoff_ms * 2).min(30_000);
                                break;
                            }
                            None => {
                                break;
                            }
                        }
                    }
                }
            }
        }
    }

    pub async fn snapshot_rooms(&self, include_non_conversations: bool) -> Vec<RoomSummary> {
        let mut out = Vec::new();
        for room in self.client.rooms() {
            if room.state() != RoomState::Joined || room.is_space() {
                continue;
            }
            let Some(summary) = self.project_room(&room).await else {
                continue;
            };
            if !include_non_conversations && !summary.kind.is_conversation() {
                continue;
            }
            out.push(summary);
        }
        out.sort_by(|a, b| {
            b.is_pinned
                .cmp(&a.is_pinned)
                .then_with(|| b.last_message_ts_ms.cmp(&a.last_message_ts_ms))
        });
        out
    }

    async fn project_room(&self, room: &Room) -> Option<RoomSummary> {
        let raw_id = room.room_id().as_str();
        let id = self.codec.parse_room(raw_id).ok()?;

        let is_direct = room.is_direct().await.unwrap_or(false);
        let kind = if is_direct {
            RoomKind::Direct
        } else {
            RoomKind::Group
        };

        let title = room
            .display_name()
            .await
            .map(|n| n.to_string())
            .unwrap_or_else(|_| raw_id.to_string());

        let unread = room.unread_notification_counts();

        Some(RoomSummary {
            id,
            matrix_room_id: raw_id.to_string(),
            kind,
            title,
            topic: room.topic(),
            avatar_mxc: room.avatar_url().map(|u| u.to_string()),
            unread_count: unread.notification_count as u32,
            highlight_count: unread.highlight_count as u32,
            last_message_id: None,
            last_message_preview: None,
            last_message_ts_ms: None,
            typing_actors: Vec::new(),
            is_pinned: room.is_favourite(),
            is_muted: false,
            is_archived: room.is_low_priority(),
            draft_text: None,
            peer_presence: None,
            context: None,
            capabilities: RoomCapabilities {
                can_send_message: true,
                can_react: true,
                ..RoomCapabilities::default()
            },
        })
    }

    // Convenience forwarding helpers used by `amsg-core`

    pub async fn send_text_with_txn(
        &self,
        room_id: RoomId,
        txn_id: Uuid,
        body: &MessageBody,
        reply_to: Option<MessageId>,
        thread_root: Option<MessageId>,
    ) -> DomainResult<MessageId> {
        self.messaging()
            .send_text(room_id, txn_id, body, reply_to, thread_root)
            .await
    }

    pub async fn send_media_with_txn(
        &self,
        req: messaging::SendMediaRequest<'_>,
    ) -> DomainResult<MessageId> {
        self.messaging().send_media(req).await
    }

    pub async fn edit_text_with_txn(
        &self,
        room_id: RoomId,
        txn_id: Uuid,
        target: MessageId,
        new_body: &MessageBody,
    ) -> DomainResult<MessageId> {
        self.messaging()
            .edit_text(room_id, txn_id, target, new_body)
            .await
    }

    pub async fn send_reaction_with_txn(
        &self,
        room_id: RoomId,
        txn_id: Uuid,
        target: MessageId,
        key: &str,
    ) -> DomainResult<MessageId> {
        self.messaging()
            .send_reaction(room_id, txn_id, target, key)
            .await
    }

    pub async fn redact_with_txn(
        &self,
        room_id: RoomId,
        txn_id: Uuid,
        target: MessageId,
        reason: Option<&str>,
    ) -> DomainResult<MessageId> {
        self.messaging()
            .redact(room_id, txn_id, target, reason)
            .await
    }

    pub async fn fetch_messages(
        &self,
        room_id: RoomId,
        from: Option<&str>,
        limit: u32,
    ) -> DomainResult<TimelinePage> {
        self.messaging().fetch_messages(room_id, from, limit).await
    }

    pub async fn fetch_threads(
        &self,
        room_id: RoomId,
        from: Option<&str>,
        limit: u32,
    ) -> DomainResult<TimelinePage> {
        self.messaging().fetch_threads(room_id, from, limit).await
    }

    pub async fn fetch_thread_replies(
        &self,
        room_id: RoomId,
        root_id: MessageId,
        from: Option<&str>,
        limit: u32,
    ) -> DomainResult<TimelinePage> {
        self.messaging()
            .fetch_thread_replies(room_id, root_id, from, limit)
            .await
    }

    pub async fn set_typing(&self, room_id: RoomId, typing: bool) -> DomainResult<()> {
        self.messaging().set_typing(room_id, typing, 15_000).await
    }

    pub async fn mark_read(
        &self,
        room_id: RoomId,
        event_id: MessageId,
        private: bool,
        thread_root: Option<MessageId>,
    ) -> DomainResult<()> {
        self.messaging()
            .send_read_receipt(room_id, event_id, private, thread_root)
            .await?;
        if thread_root.is_none() {
            self.messaging()
                .set_read_markers(room_id, event_id, (!private).then_some(event_id))
                .await?;
        }
        Ok(())
    }

    pub async fn set_presence(
        &self,
        presence: PresenceState,
        status_msg: Option<&str>,
    ) -> DomainResult<()> {
        self.messaging().set_presence(presence, status_msg).await
    }

    pub async fn search_users(
        &self,
        term: &str,
        limit: u32,
    ) -> DomainResult<Vec<UserDirectoryEntry>> {
        self.rooms().search_user_directory(term, limit).await
    }

    pub async fn create_direct(&self, peer: ActorId) -> DomainResult<RoomId> {
        self.rooms().create_direct(peer).await
    }

    pub async fn create_group(
        &self,
        name: Option<&str>,
        topic: Option<&str>,
        invitees: &[ActorId],
        avatar_mxc: Option<&str>,
    ) -> DomainResult<RoomId> {
        self.rooms()
            .create_group(name, topic, invitees, avatar_mxc)
            .await
    }

    pub async fn list_members(&self, room_id: RoomId) -> DomainResult<Vec<RoomMember>> {
        self.rooms().list_members(room_id).await
    }

    pub async fn invite_member(&self, room_id: RoomId, actor_id: ActorId) -> DomainResult<()> {
        self.rooms().invite(room_id, actor_id).await
    }

    pub async fn kick_member(
        &self,
        room_id: RoomId,
        actor_id: ActorId,
        reason: Option<&str>,
    ) -> DomainResult<()> {
        self.rooms().kick(room_id, actor_id, reason).await
    }

    pub async fn ban_member(
        &self,
        room_id: RoomId,
        actor_id: ActorId,
        reason: Option<&str>,
    ) -> DomainResult<()> {
        self.rooms().ban(room_id, actor_id, reason).await
    }

    pub async fn unban_member(&self, room_id: RoomId, actor_id: ActorId) -> DomainResult<()> {
        self.rooms().unban(room_id, actor_id).await
    }

    pub async fn leave_room(&self, room_id: RoomId) -> DomainResult<()> {
        self.rooms().leave(room_id).await
    }

    pub async fn set_room_name(&self, room_id: RoomId, name: &str) -> DomainResult<()> {
        self.rooms().set_room_name(room_id, name).await
    }

    pub async fn set_room_avatar(&self, room_id: RoomId, mxc: &str) -> DomainResult<()> {
        self.rooms().set_room_avatar(room_id, mxc).await
    }

    pub async fn set_member_role(
        &self,
        room_id: RoomId,
        actor_id: ActorId,
        role: RoomMemberRole,
    ) -> DomainResult<()> {
        self.rooms().set_member_role(room_id, actor_id, role).await
    }

    pub async fn set_room_pinned(&self, room_id: RoomId, pinned: bool) -> DomainResult<()> {
        if pinned {
            self.rooms()
                .set_room_tag(room_id, "m.favourite", Some(0.5))
                .await
        } else {
            self.rooms().delete_room_tag(room_id, "m.favourite").await
        }
    }

    pub async fn set_room_archived(&self, room_id: RoomId, archived: bool) -> DomainResult<()> {
        if archived {
            self.rooms()
                .set_room_tag(room_id, "m.lowpriority", Some(0.5))
                .await
        } else {
            self.rooms().delete_room_tag(room_id, "m.lowpriority").await
        }
    }

    pub async fn upload_media(
        &self,
        filename: &str,
        content_type: &str,
        bytes: Vec<u8>,
    ) -> DomainResult<String> {
        self.media().upload(filename, content_type, bytes).await
    }

    pub async fn download_media(
        &self,
        mxc_uri: &str,
        variant: MediaVariant,
    ) -> DomainResult<(Vec<u8>, Option<String>)> {
        self.media().download(mxc_uri, variant).await
    }

    pub async fn search_messages(
        &self,
        term: &str,
        rooms: Option<&[RoomId]>,
        limit: u32,
        next_batch: Option<&str>,
    ) -> DomainResult<SearchResults> {
        self.search()
            .search_messages(term, rooms, limit, next_batch)
            .await
    }

    pub async fn join_call(
        &self,
        room_id: RoomId,
        call_id: &str,
    ) -> DomainResult<LiveKitJoinCredentials> {
        self.calls().join_call(room_id, call_id).await
    }

    pub async fn heartbeat_call(&self, delay_id: &str) -> DomainResult<()> {
        self.calls().heartbeat_delayed_leave(delay_id).await
    }

    pub async fn leave_call(&self, creds: &LiveKitJoinCredentials) -> DomainResult<()> {
        self.calls().leave_call(creds).await
    }

    pub async fn logout(&self) -> DomainResult<()> {
        let _: serde_json::Value = self
            .http
            .post_json("/_matrix/client/v3/logout", &serde_json::json!({}))
            .await?;
        Ok(())
    }
}
