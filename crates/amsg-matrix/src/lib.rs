use std::path::Path;

use amsg_domain::{
    AuthSession, DomainError, DomainResult, MatrixIdCodec, MessageBody, MessageId, RoomCapabilities,
    RoomId, RoomKind, RoomSummary,
};
use matrix_sdk::authentication::matrix::MatrixSession;
use matrix_sdk::ruma::events::room::message::RoomMessageEventContent;
use matrix_sdk::ruma::{DeviceId as RumaDeviceId, OwnedRoomId, OwnedUserId, RoomId as RumaRoomId};
use matrix_sdk::{Client, Room, RoomState, SessionMeta, SessionTokens};
use tracing::debug;

/// Matrix transport adapter wrapping `matrix-sdk` (compiled without E2EE to match
/// `alkem-io/server-go`'s `io.element.e2ee.force_disable` contract).
///
/// We reuse `matrix-sdk` selectively for Matrix protocol primitives, Ruma types,
/// SQLite state store, and Simplified Sliding Sync (`MSC3575`), while translating
/// everything into Alkemio-native `amsg-domain` models before leaving this crate.
pub struct MatrixAdapter {
    client: Client,
    codec: MatrixIdCodec,
}

impl MatrixAdapter {
    /// Builds a Matrix client backed by an on-disk SQLite state store and restores
    /// the authenticated Alkemio bearer session.
    pub async fn connect(session: &AuthSession, store_dir: &Path) -> DomainResult<Self> {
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
            .restore_session(matrix_session, matrix_sdk::store::RoomLoadSettings::default())
            .await
            .map_err(|e| DomainError::Unauthenticated(format!("restore matrix session: {e}")))?;

        debug!(
            user = %session.matrix_user_id,
            device = %session.device_id.as_str(),
            "restored matrix-sdk session (E2EE disabled)"
        );

        Ok(Self { client, codec })
    }

    pub fn codec(&self) -> &MatrixIdCodec {
        &self.codec
    }

    pub fn raw_client(&self) -> &Client {
        &self.client
    }

    /// Runs a single Simplified Sliding Sync (`MSC3575`) builder check against `server-go`'s
    /// `/_matrix/client/unstable/org.matrix.simplified_msc3575/sync` endpoint.
    pub async fn build_sliding_sync(&self, id: &str) -> DomainResult<matrix_sdk::SlidingSync> {
        use matrix_sdk::{SlidingSyncList, SlidingSyncMode};

        let all_rooms = SlidingSyncList::builder("all_conversations")
            .sync_mode(SlidingSyncMode::new_selective().add_range(0..=49))
            .timeline_limit(1)
            .required_state(vec![
                (matrix_sdk::ruma::events::StateEventType::RoomCreate, "".into()),
                (matrix_sdk::ruma::events::StateEventType::RoomName, "".into()),
                (matrix_sdk::ruma::events::StateEventType::RoomAvatar, "".into()),
                (matrix_sdk::ruma::events::StateEventType::RoomTopic, "".into()),
                (matrix_sdk::ruma::events::StateEventType::RoomPowerLevels, "".into()),
                (matrix_sdk::ruma::events::StateEventType::RoomEncryption, "".into()),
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

    /// Snapshots joined conversations from the local `matrix-sdk` store into `amsg-domain`
    /// models. By default filters out Matrix Spaces (`m.space`) for MVP while preserving
    /// `include_spaces` for when the Spaces & Forums hierarchy UI is enabled.
    pub async fn snapshot_rooms(&self, include_non_conversations: bool) -> Vec<RoomSummary> {
        let mut out = Vec::new();
        for room in self.client.rooms() {
            if room.state() != RoomState::Joined {
                continue;
            }
            if room.is_space() {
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
        out.sort_by(|a, b| b.last_message_ts_ms.cmp(&a.last_message_ts_ms));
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

    pub async fn send_text(&self, room_id: RoomId, body: MessageBody) -> DomainResult<MessageId> {
        let matrix_room_id = self.codec.format_room(room_id);
        let parsed: OwnedRoomId = RumaRoomId::parse(&matrix_room_id)
            .map_err(|e| DomainError::InvalidId(e.to_string()))?;

        let room = self
            .client
            .get_room(&parsed)
            .ok_or_else(|| DomainError::NotFound(format!("room {matrix_room_id} not joined")))?;

        let content = match body.html {
            Some(html) => RoomMessageEventContent::text_html(body.plain, html),
            None => RoomMessageEventContent::text_plain(body.plain),
        };

        let response = room
            .send(content)
            .await
            .map_err(|e| DomainError::Network(format!("send message failed: {e}")))?;

        self.codec.parse_event(response.response.event_id.as_str())
    }

    pub async fn logout(&self) -> DomainResult<()> {
        self.client
            .matrix_auth()
            .logout()
            .await
            .map_err(|e| DomainError::Network(format!("matrix logout failed: {e}")))?;
        Ok(())
    }
}
