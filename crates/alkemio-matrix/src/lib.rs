use std::collections::{HashMap, HashSet};
use std::future::Future;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Duration;

use alkemio_auth::TokenProvider;
use alkemio_domain::{
    ActorId, AuthSession, DeviceId, DomainError, DomainResult, IncomingCall,
    LiveKitJoinCredentials, MATRIX_CHAT_FOLDERS_ACCOUNT_DATA_TYPE, MatrixIdCodec, MediaVariant,
    MessageBody, MessageId, ObservedActorProfile, ObservedPeerRead, ObservedReactionSender,
    PresenceState, RoomCapabilities, RoomId, RoomKind, RoomMember, RoomMemberRole, RoomSummary,
    SearchResults, SyncStatus, TimelineItem, TimelinePage, UserDirectoryEntry,
    compute_avatar_color_index, compute_avatar_monogram, compute_group_avatar_monogram,
};
use futures_util::{StreamExt, pin_mut};
use matrix_sdk::authentication::matrix::MatrixSession;
use matrix_sdk::ruma::events::fully_read::{FullyReadEvent, FullyReadEventContent};
use matrix_sdk::ruma::events::marked_unread::{MarkedUnreadEvent, MarkedUnreadEventContent};
use matrix_sdk::ruma::events::receipt::{ReceiptThread, ReceiptType, SyncReceiptEvent};
use matrix_sdk::ruma::events::typing::SyncTypingEvent;
use matrix_sdk::ruma::events::{AnyGlobalAccountDataEvent, AnySyncTimelineEvent, StateEventType};
use matrix_sdk::ruma::serde::Raw;
use matrix_sdk::ruma::{DeviceId as RumaDeviceId, OwnedUserId};
use matrix_sdk::{Client, Room, RoomDisplayName, RoomState, SessionMeta, SessionTokens};
use serde_json::Value;
use tokio::sync::{Mutex as AsyncMutex, RwLock, watch};
use tracing::{debug, info, warn};
use url::Url;
use uuid::Uuid;

pub mod calls;
pub mod events;
pub mod http;
pub mod media;
pub mod messaging;
pub mod rooms;
pub mod search;

pub use calls::PreparedCallJoin;
pub use events::FetchedEventInfo;
pub use http::{WhoAmI, fetch_whoami};
pub use messaging::{MessagesBackfillPage, RawReactionEvent, SendMediaRequest};
pub use rooms::extract_muted_rooms_from_push_rules;

pub type RoomRelationLink = (RoomId, MessageId, MessageId, bool);
pub type CallDeclineSignal = (RoomId, ActorId, Option<MessageId>, String);

/// Snapshot delivered by each Simplified Sliding Sync tick to `alkemio-core`.
#[derive(Debug, Clone)]
pub struct SyncUpdateBatch {
    pub rooms: Vec<RoomSummary>,
    pub changed_rooms: Vec<RoomId>,
    pub dirty_targets: Vec<(RoomId, MessageId)>,
    pub relation_links: Vec<RoomRelationLink>,
    pub redacted_events: Vec<(RoomId, MessageId)>,
    pub redacted_reactions: Vec<(RoomId, MessageId)>,
    /// Main-timeline `m.read` receipt event IDs from other room members (`user != self`)
    /// observed via Sliding Sync `extensions.receipts`, keyed by `RoomId`.
    pub peer_read_events_by_room: HashMap<RoomId, Vec<MessageId>>,
    /// Per-peer main-timeline `m.read` receipts (`actor_id`, `event_id`, `read_at_ms`) from
    /// other room members (`user != self`) observed via Sliding Sync `extensions.receipts`.
    pub peer_reads_by_room: HashMap<RoomId, Vec<ObservedPeerRead>>,
    /// Actor display names and Matrix `mxc://` avatars observed from Sliding Sync `heroes`
    /// and `m.room.member` events so `alkemio-store` hydrates timeline senders immediately.
    pub observed_profiles: Vec<ObservedActorProfile>,
    /// Live unredacted `m.reaction` events observed in Sliding Sync so `alkemio-store` can
    /// hydrate `ReactionGroup.preview_senders` immediately without an extra `/relations` fetch.
    pub observed_reactions: Vec<ObservedReactionSender>,
    /// Fresh incoming call ring notifications (`org.matrix.msc4075.rtc.notification` /
    /// `m.call.notify`) from other users observed during this sync tick.
    pub incoming_calls: Vec<IncomingCall>,
    /// Call decline signals (`org.matrix.msc4310.rtc.decline`) from any actor (including
    /// another device of the signed-in user so declining on one device silences other devices):
    /// `(room_id, decliner_id, referenced_notification_event_id, call_id)`.
    pub call_declines: Vec<CallDeclineSignal>,
    /// Per-room conversation-reset epochs captured BEFORE this Sliding Sync tick started, so
    /// `alkemio-core` can fence out pre-reset room previews when a reset races with sync.
    pub pre_tick_reset_epochs: HashMap<RoomId, u64>,
    /// Latest global `io.alkemio.chat_folders` user account data content (`server-go#348`)
    /// delivered over Sliding Sync `extensions.account_data` during this tick, if any.
    pub chat_folders_account_data: Option<Value>,
    /// Authoritative set of muted room IDs extracted from global `m.push_rules` account data
    /// delivered over Sliding Sync `extensions.account_data` during this tick, if any.
    pub muted_rooms: Option<HashSet<RoomId>>,
    /// True when the local in-flight mute fence overrode a disagreeing `m.push_rules` update
    /// in this tick (which can occur either on a stale pre-mutation tick OR on a rapid
    /// A->B->A remote toggle whose `PreferencesHash` matched the prior sync cursor). Signals
    /// `alkemio-core` to reconcile once with `GET /_matrix/client/v3/pushrules/`.
    pub reconcile_muted_rooms: bool,
    /// Per-room `m.marked_unread` room account data updates (Matrix v1.12) delivered over
    /// Sliding Sync `extensions.account_data.rooms` during this tick.
    pub marked_unread_updates: HashMap<RoomId, bool>,
    /// Rooms whose `m.marked_unread` update was overridden by the local in-flight fence and
    /// should be reconciled once with `GET .../account_data/m.marked_unread`.
    pub reconcile_marked_unread_rooms: Vec<RoomId>,
}

const ROOM_CONTEXT_STATE_TYPE: &str = "io.alkemio.room_context";
const SLIDING_SYNC_BATCH_SIZE: u32 = 50;
const INCOMING_CALL_DEFAULT_LIFETIME_MS: i64 = 60_000;
const INCOMING_CALL_MAX_LIFETIME_MS: i64 = 300_000;
const INCOMING_CALL_MAX_FUTURE_MS: i64 = 60_000;

#[derive(Debug, Clone)]
struct LatestPreview {
    id: MessageId,
    preview: String,
    ts_ms: i64,
}

type PeerReadReceiptsMap =
    HashMap<RoomId, HashMap<(String, bool), (Option<ActorId>, MessageId, Option<i64>)>>;
type PeerReadDeltaMap = HashMap<RoomId, Vec<(Option<ActorId>, MessageId, Option<i64>)>>;
type PeerReadUpdate = ((String, bool), (Option<ActorId>, MessageId, Option<i64>));

/// Matrix transport adapter combining:
/// 1. `matrix-sdk` (E2EE disabled) for SQLite sync state & Simplified Sliding Sync (`MSC3575`),
///    rebuilt with the latest `TokenProvider` bearer on reconnect so token rotation never stalls sync.
/// 2. `MatrixHttp` sharing `TokenProvider` for strict-JSON `alkem-io/server-go` endpoints
///    (idempotent `txn_id` sends/threads/reactions/edits/redactions, Bearer media, search, LiveKit calls).
pub struct MatrixAdapter {
    homeserver_url: Url,
    store_dir: PathBuf,
    tokens: Arc<dyn TokenProvider>,
    http: http::MatrixHttp,
    codec: MatrixIdCodec,
    my_actor_id: ActorId,
    matrix_user_id: String,
    device_id: DeviceId,
    typing_by_room: Arc<RwLock<HashMap<RoomId, Vec<ActorId>>>>,
    typing_dirty_rooms: Arc<AsyncMutex<HashSet<RoomId>>>,
    /// Latest main-timeline `m.read` event ID per `(peer_user_id, is_main_thread)` per room,
    /// populated by Sliding Sync `extensions.receipts`. Keying by thread category ensures an
    /// unthreaded receipt and a `main`-thread receipt from the same peer in the same batch both
    /// reach `alkemio-store` instead of overwriting each other in arbitrary map order.
    peer_read_by_room: Arc<RwLock<PeerReadReceiptsMap>>,
    pending_peer_read_deltas: Arc<AsyncMutex<PeerReadDeltaMap>>,
    receipt_dirty_rooms: Arc<AsyncMutex<HashSet<RoomId>>>,
    account_data_dirty_rooms: Arc<AsyncMutex<HashSet<RoomId>>>,
    /// Latest message preview observed in Sliding Sync (`timeline_limit: 1`) so chat list
    /// rows render previews immediately on batch 1 without waiting for `/messages` history.
    latest_preview_by_room: Arc<RwLock<HashMap<RoomId, LatestPreview>>>,
    /// Collects `(RoomId, target MessageId)` for edits, reactions, and redactions observed
    /// in Sliding Sync so reconciliation refreshes older cached target events via `/event/{id}`.
    pending_target_refreshes: Arc<AsyncMutex<HashSet<(RoomId, MessageId)>>>,
    /// Collects `(RoomId, relation_event_id, target_event_id)` observed in Sliding Sync
    /// before any future redaction strips the relation event's content to `{}`.
    pending_relation_links: Arc<AsyncMutex<Vec<RoomRelationLink>>>,
    /// Collects `(RoomId, redacted_event_id)` observed in Sliding Sync so persisted room
    /// previews referencing a redacted message are cleared immediately even if reconciliation
    /// is stalled or failing.
    pending_redactions: Arc<AsyncMutex<Vec<(RoomId, MessageId)>>>,
    /// Collects `(RoomId, redacted_reaction_event_id)` for redacted `m.reaction` events
    /// observed in Sliding Sync whose parent link was already stripped by the server.
    pending_redacted_reactions: Arc<AsyncMutex<Vec<(RoomId, MessageId)>>>,
    /// Collects actor profile observations from live `m.room.member` events.
    pending_observed_profiles: Arc<AsyncMutex<Vec<ObservedActorProfile>>>,
    /// Collects live unredacted `m.reaction` sender observations for instant tooltip previews.
    pending_observed_reactions: Arc<AsyncMutex<Vec<ObservedReactionSender>>>,
    /// Collects fresh incoming call notifications from peers.
    pending_incoming_calls: Arc<AsyncMutex<Vec<IncomingCall>>>,
    /// Collects incoming call declines from peers.
    pending_call_declines: Arc<AsyncMutex<Vec<CallDeclineSignal>>>,
    /// Deduplicates incoming call notification event IDs across sync reconnects.
    seen_call_notify_events: Arc<AsyncMutex<HashSet<MessageId>>>,
    /// Monotonic per-room conversation-reset epoch bumped on `mark_room_reset` to fence
    /// in-flight Sliding Sync ticks from writing back deleted pre-reset previews.
    room_reset_epochs: Arc<RwLock<HashMap<RoomId, u64>>>,
    /// Active parsed `org.matrix.msc3401.call.member` entries per room (sorted oldest-first)
    /// observed in Sliding Sync so `prepare_call_join` reuses the oldest active participant's
    /// LiveKit focus (`livekit_alias` / same-origin `livekit_service_url`).
    active_call_focus_by_room: Arc<RwLock<HashMap<RoomId, Vec<calls::ParsedCallMember>>>>,
    /// Latest global `io.alkemio.chat_folders` user account data content delivered via Sliding
    /// Sync `extensions.account_data`, drained once per tick into `SyncUpdateBatch`.
    pending_chat_folders_account_data: Arc<AsyncMutex<Option<Value>>>,
    /// Authoritative muted room set from `m.push_rules` delivered via Sliding Sync
    /// `extensions.account_data`, drained once per tick into `SyncUpdateBatch`.
    pending_muted_rooms_account_data: Arc<AsyncMutex<Option<HashSet<RoomId>>>>,
    /// Most recent effective muted room set so rooms discovered in later growing-list batches
    /// (when `m.push_rules` is not repeated) immediately inherit their authoritative `is_muted` bit.
    latest_muted_rooms: Arc<RwLock<Option<HashSet<RoomId>>>>,
    /// Monotonic sequence bumped whenever a local `set_room_muted` HTTP write succeeds, fencing
    /// pre-mutation in-flight Sliding Sync `m.push_rules` snapshots from reverting a newer toggle.
    mute_mutation_seq: Arc<AtomicU64>,
    recent_confirmed_mutes: Arc<AsyncMutex<HashMap<RoomId, (bool, u64)>>>,
    /// Per-room `m.marked_unread` updates delivered via Sliding Sync `extensions.account_data.rooms`.
    pending_marked_unread_updates: Arc<AsyncMutex<HashMap<RoomId, bool>>>,
    latest_marked_unread_by_room: Arc<RwLock<HashMap<RoomId, bool>>>,
    marked_unread_mutation_seq: Arc<AtomicU64>,
    recent_confirmed_marked_unread: Arc<AsyncMutex<HashMap<RoomId, (bool, u64)>>>,
}

/// Terminal exit reason of [`MatrixAdapter::run_sliding_sync_loop`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SlidingSyncExit {
    /// Sync stopped cleanly via its shutdown watch channel.
    Shutdown,
    /// Access token or refresh token was terminally rejected (`DomainError::Unauthenticated`),
    /// e.g. revoked device or `invalid_grant`; callers must surface re-authentication instead
    /// of silently looping forever in `SyncStatus::Backoff`.
    SessionExpired(String),
}

impl MatrixAdapter {
    /// Validates the session identifiers and opens/verifies the SQLite Matrix store
    /// BEFORE mutating credentials or stopping an existing session's workers.
    /// Returns the validated `MatrixIdCodec` so post-commit `from_validated` is infallible.
    pub async fn validate_store(
        session: &AuthSession,
        store_dir: &Path,
    ) -> DomainResult<MatrixIdCodec> {
        let codec = MatrixIdCodec::new(&session.server_name)?;
        let user_id = OwnedUserId::try_from(session.matrix_user_id.as_str())
            .map_err(|e| DomainError::InvalidId(format!("invalid matrix user_id: {e}")))?;
        let device_id = <&RumaDeviceId>::from(session.device_id.as_str()).to_owned();

        let client = Client::builder()
            .homeserver_url(session.homeserver_url.as_str())
            .sqlite_store(store_dir, None)
            .build()
            .await
            .map_err(|e| DomainError::Protocol(format!("matrix client build failed: {e}")))?;

        client
            .matrix_auth()
            .restore_session(
                MatrixSession {
                    meta: SessionMeta { user_id, device_id },
                    tokens: SessionTokens {
                        access_token: session.access_token.clone(),
                        refresh_token: None,
                    },
                },
                matrix_sdk::store::RoomLoadSettings::default(),
            )
            .await
            .map_err(|e| DomainError::Storage(format!("restore matrix session: {e}")))?;
        Ok(codec)
    }

    /// Infallibly constructs a `MatrixAdapter` after `validate_store` has already succeeded,
    /// ensuring post-commit session activation never fails after credentials are persisted.
    pub fn from_validated(
        session: &AuthSession,
        store_dir: &Path,
        http_client: reqwest::Client,
        tokens: Arc<dyn TokenProvider>,
        codec: MatrixIdCodec,
    ) -> Self {
        let matrix_http =
            http::MatrixHttp::new(http_client, session.homeserver_url.clone(), tokens.clone());

        debug!(
            user = %session.matrix_user_id,
            device = %session.device_id.as_str(),
            "initialized matrix adapter (E2EE disabled)"
        );

        Self {
            homeserver_url: session.homeserver_url.clone(),
            store_dir: store_dir.to_path_buf(),
            tokens,
            http: matrix_http,
            codec,
            my_actor_id: session.actor_id,
            matrix_user_id: session.matrix_user_id.clone(),
            device_id: session.device_id.clone(),
            typing_by_room: Arc::new(RwLock::new(HashMap::new())),
            typing_dirty_rooms: Arc::new(AsyncMutex::new(HashSet::new())),
            peer_read_by_room: Arc::new(RwLock::new(HashMap::new())),
            pending_peer_read_deltas: Arc::new(AsyncMutex::new(HashMap::new())),
            receipt_dirty_rooms: Arc::new(AsyncMutex::new(HashSet::new())),
            account_data_dirty_rooms: Arc::new(AsyncMutex::new(HashSet::new())),
            latest_preview_by_room: Arc::new(RwLock::new(HashMap::new())),
            pending_target_refreshes: Arc::new(AsyncMutex::new(HashSet::new())),
            pending_relation_links: Arc::new(AsyncMutex::new(Vec::new())),
            pending_redactions: Arc::new(AsyncMutex::new(Vec::new())),
            pending_redacted_reactions: Arc::new(AsyncMutex::new(Vec::new())),
            pending_observed_profiles: Arc::new(AsyncMutex::new(Vec::new())),
            pending_observed_reactions: Arc::new(AsyncMutex::new(Vec::new())),
            pending_incoming_calls: Arc::new(AsyncMutex::new(Vec::new())),
            pending_call_declines: Arc::new(AsyncMutex::new(Vec::new())),
            seen_call_notify_events: Arc::new(AsyncMutex::new(HashSet::new())),
            room_reset_epochs: Arc::new(RwLock::new(HashMap::new())),
            active_call_focus_by_room: Arc::new(RwLock::new(HashMap::new())),
            pending_chat_folders_account_data: Arc::new(AsyncMutex::new(None)),
            pending_muted_rooms_account_data: Arc::new(AsyncMutex::new(None)),
            latest_muted_rooms: Arc::new(RwLock::new(None)),
            mute_mutation_seq: Arc::new(AtomicU64::new(0)),
            recent_confirmed_mutes: Arc::new(AsyncMutex::new(HashMap::new())),
            pending_marked_unread_updates: Arc::new(AsyncMutex::new(HashMap::new())),
            latest_marked_unread_by_room: Arc::new(RwLock::new(HashMap::new())),
            marked_unread_mutation_seq: Arc::new(AtomicU64::new(0)),
            recent_confirmed_marked_unread: Arc::new(AsyncMutex::new(HashMap::new())),
        }
    }

    pub async fn connect(
        session: &AuthSession,
        store_dir: &Path,
        http_client: reqwest::Client,
        tokens: Arc<dyn TokenProvider>,
    ) -> DomainResult<Self> {
        let codec = Self::validate_store(session, store_dir).await?;
        Ok(Self::from_validated(
            session,
            store_dir,
            http_client,
            tokens,
            codec,
        ))
    }

    async fn build_sdk_client(&self, access_token: &str) -> DomainResult<Client> {
        let client = Client::builder()
            .homeserver_url(self.homeserver_url.as_str())
            .sqlite_store(&self.store_dir, None)
            .build()
            .await
            .map_err(|e| DomainError::Protocol(format!("matrix client build failed: {e}")))?;

        let user_id = OwnedUserId::try_from(self.matrix_user_id.as_str())
            .map_err(|e| DomainError::InvalidId(format!("invalid matrix user_id: {e}")))?;
        let device_id = <&RumaDeviceId>::from(self.device_id.as_str()).to_owned();

        let matrix_session = MatrixSession {
            meta: SessionMeta { user_id, device_id },
            tokens: SessionTokens {
                access_token: access_token.to_string(),
                refresh_token: None,
            },
        };

        client
            .matrix_auth()
            .restore_session(
                matrix_session,
                matrix_sdk::store::RoomLoadSettings::default(),
            )
            .await
            .map_err(|e| DomainError::Storage(format!("restore matrix session: {e}")))?;

        let typing_map = self.typing_by_room.clone();
        let typing_dirty = self.typing_dirty_rooms.clone();
        let codec = self.codec.clone();
        let my_typing_actor_id = self.my_actor_id;
        client.add_event_handler(move |ev: SyncTypingEvent, room: Room| {
            let typing_map = typing_map.clone();
            let typing_dirty = typing_dirty.clone();
            let codec = codec.clone();
            async move {
                let Ok(room_id) = codec.parse_room(room.room_id().as_str()) else {
                    return;
                };
                let actors: Vec<ActorId> = ev
                    .content
                    .user_ids
                    .iter()
                    .filter_map(|u| codec.parse_user(u.as_str()).ok())
                    .filter(|&actor_id| actor_id != my_typing_actor_id)
                    .collect();
                typing_map.write().await.insert(room_id, actors);
                typing_dirty.lock().await.insert(room_id);
            }
        });

        let peer_reads = self.peer_read_by_room.clone();
        let peer_read_deltas = self.pending_peer_read_deltas.clone();
        let receipt_dirty = self.receipt_dirty_rooms.clone();
        let codec_receipts = self.codec.clone();
        let my_user_id = self.matrix_user_id.clone();
        client.add_event_handler(move |ev: SyncReceiptEvent, room: Room| {
            let peer_reads = peer_reads.clone();
            let peer_read_deltas = peer_read_deltas.clone();
            let receipt_dirty = receipt_dirty.clone();
            let codec = codec_receipts.clone();
            let my_user_id = my_user_id.clone();
            async move {
                let Ok(room_id) = codec.parse_room(room.room_id().as_str()) else {
                    return;
                };
                let mut updates: Vec<PeerReadUpdate> = Vec::new();
                for (event_id, receipts_by_type) in &ev.content.0 {
                    let Ok(msg_id) = codec.parse_event(event_id.as_str()) else {
                        continue;
                    };
                    if let Some(users) = receipts_by_type.get(&ReceiptType::Read) {
                        for (user_id, receipt) in users {
                            if user_id.as_str() == my_user_id {
                                continue;
                            }
                            let is_main = match receipt.thread {
                                ReceiptThread::Unthreaded => Some(false),
                                ReceiptThread::Main => Some(true),
                                _ => None,
                            };
                            if let Some(is_main) = is_main {
                                let actor_id = codec.parse_user(user_id.as_str()).ok();
                                let read_at_ms = receipt.ts.map(|ts| i64::from(ts.0));
                                updates.push((
                                    (user_id.as_str().to_string(), is_main),
                                    (actor_id, msg_id, read_at_ms),
                                ));
                            }
                        }
                    }
                }
                if !updates.is_empty() {
                    let mut changed_deltas: Vec<(Option<ActorId>, MessageId, Option<i64>)> =
                        Vec::new();
                    let mut guard = peer_reads.write().await;
                    let by_user = guard.entry(room_id).or_default();
                    for (key, value) in updates {
                        if by_user.get(&key) != Some(&value) {
                            by_user.insert(key, value);
                            changed_deltas.push(value);
                        }
                    }
                    drop(guard);
                    if !changed_deltas.is_empty() {
                        peer_read_deltas
                            .lock()
                            .await
                            .entry(room_id)
                            .or_default()
                            .extend(changed_deltas);
                        receipt_dirty.lock().await.insert(room_id);
                    }
                }
            }
        });

        let account_data_dirty = self.account_data_dirty_rooms.clone();
        let codec_fr = self.codec.clone();
        client.add_event_handler(move |_ev: FullyReadEvent, room: Room| {
            let account_data_dirty = account_data_dirty.clone();
            let codec = codec_fr.clone();
            async move {
                if let Ok(room_id) = codec.parse_room(room.room_id().as_str()) {
                    account_data_dirty.lock().await.insert(room_id);
                }
            }
        });

        let account_data_dirty_mu = self.account_data_dirty_rooms.clone();
        let pending_marked_unread = self.pending_marked_unread_updates.clone();
        let codec_mu = self.codec.clone();
        client.add_event_handler(move |ev: MarkedUnreadEvent, room: Room| {
            let account_data_dirty = account_data_dirty_mu.clone();
            let pending_marked_unread = pending_marked_unread.clone();
            let codec = codec_mu.clone();
            async move {
                if let Ok(room_id) = codec.parse_room(room.room_id().as_str()) {
                    pending_marked_unread
                        .lock()
                        .await
                        .insert(room_id, ev.content.unread);
                    account_data_dirty.lock().await.insert(room_id);
                }
            }
        });

        let pending_chat_folders = self.pending_chat_folders_account_data.clone();
        let pending_muted_rooms = self.pending_muted_rooms_account_data.clone();
        let codec_global_ad = self.codec.clone();
        client.add_event_handler(move |raw: Raw<AnyGlobalAccountDataEvent>| {
            let pending_chat_folders = pending_chat_folders.clone();
            let pending_muted_rooms = pending_muted_rooms.clone();
            let codec = codec_global_ad.clone();
            async move {
                let Ok(val) = serde_json::from_str::<Value>(raw.json().get()) else {
                    return;
                };
                match val.get("type").and_then(Value::as_str) {
                    Some(MATRIX_CHAT_FOLDERS_ACCOUNT_DATA_TYPE) => {
                        if let Some(content) = val.get("content").cloned() {
                            *pending_chat_folders.lock().await = Some(content);
                        }
                    }
                    Some("m.push_rules") => {
                        if let Some(content) = val.get("content") {
                            let muted = extract_muted_rooms_from_push_rules(&codec, content);
                            *pending_muted_rooms.lock().await = Some(muted);
                        }
                    }
                    _ => {}
                }
            }
        });

        let target_refreshes = self.pending_target_refreshes.clone();
        let relation_links = self.pending_relation_links.clone();
        let pending_redactions = self.pending_redactions.clone();
        let pending_redacted_reactions = self.pending_redacted_reactions.clone();
        let pending_observed_profiles = self.pending_observed_profiles.clone();
        let pending_observed_reactions = self.pending_observed_reactions.clone();
        let pending_incoming_calls = self.pending_incoming_calls.clone();
        let pending_call_declines = self.pending_call_declines.clone();
        let seen_call_notify_events = self.seen_call_notify_events.clone();
        let latest_previews = self.latest_preview_by_room.clone();
        let codec_targets = self.codec.clone();
        let my_actor_id = self.my_actor_id;
        client.add_event_handler(move |raw: Raw<AnySyncTimelineEvent>, room: Room| {
            let target_refreshes = target_refreshes.clone();
            let relation_links = relation_links.clone();
            let pending_redactions = pending_redactions.clone();
            let pending_redacted_reactions = pending_redacted_reactions.clone();
            let pending_observed_profiles = pending_observed_profiles.clone();
            let pending_observed_reactions = pending_observed_reactions.clone();
            let pending_incoming_calls = pending_incoming_calls.clone();
            let pending_call_declines = pending_call_declines.clone();
            let seen_call_notify_events = seen_call_notify_events.clone();
            let latest_previews = latest_previews.clone();
            let codec = codec_targets.clone();
            async move {
                let Ok(room_id) = codec.parse_room(room.room_id().as_str()) else {
                    return;
                };
                let Ok(val) = serde_json::from_str::<Value>(raw.json().get()) else {
                    return;
                };
                if val.get("type").and_then(Value::as_str) == Some("m.room.member")
                    && val
                        .get("unsigned")
                        .and_then(|u| u.get("redacted_because"))
                        .is_none()
                    && let Some(state_key) = val.get("state_key").and_then(Value::as_str)
                    && let Ok(actor_id) = codec.parse_user(state_key)
                    && let Some(content) = val.get("content")
                    && content.get("membership").and_then(Value::as_str) == Some("join")
                {
                    let display_name = content
                        .get("displayname")
                        .and_then(Value::as_str)
                        .map(str::trim)
                        .filter(|s| !s.is_empty())
                        .map(ToOwned::to_owned);
                    let avatar_mxc = content
                        .get("avatar_url")
                        .and_then(Value::as_str)
                        .and_then(sanitize_mxc_uri);
                    if display_name.is_some() || avatar_mxc.is_some() {
                        pending_observed_profiles
                            .lock()
                            .await
                            .push(ObservedActorProfile {
                                actor_id,
                                display_name,
                                avatar_mxc,
                            });
                    }
                }
                if let Some((rel_id, target_id, is_reaction)) =
                    events::extract_relation_link(&codec, &val)
                {
                    relation_links
                        .lock()
                        .await
                        .push((room_id, rel_id, target_id, is_reaction));
                }
                let event_type = val.get("type").and_then(Value::as_str);
                if let Some(ev_type) = event_type
                    && matches!(
                        ev_type,
                        calls::RTC_NOTIFICATION_EVENT
                            | "org.matrix.msc4075.call.notify"
                            | "m.call.notify"
                    )
                    && val
                        .get("unsigned")
                        .and_then(|u| u.get("redacted_because"))
                        .is_none()
                    && let Some(ev_id_str) = val.get("event_id").and_then(Value::as_str)
                    && let Ok(event_id) = codec.parse_event(ev_id_str)
                    && let Some(sender_str) = val.get("sender").and_then(Value::as_str)
                    && let Ok(caller_id) = codec.parse_user(sender_str)
                    && caller_id != my_actor_id
                    && let Some(origin_ts_ms) = val.get("origin_server_ts").and_then(Value::as_i64)
                    && let Some(content) = val.get("content")
                    && let Some(incoming) = parse_incoming_call_ring(
                        room_id,
                        caller_id,
                        event_id,
                        ev_type,
                        origin_ts_ms,
                        content,
                        unix_now_ms(),
                    )
                {
                    let mut seen = seen_call_notify_events.lock().await;
                    if seen.len() > 512 {
                        seen.clear();
                    }
                    if seen.insert(event_id) {
                        drop(seen);
                        pending_incoming_calls.lock().await.push(incoming);
                    }
                }
                if event_type == Some(calls::RTC_DECLINE_EVENT)
                    && val
                        .get("unsigned")
                        .and_then(|u| u.get("redacted_because"))
                        .is_none()
                    && let Some(sender_str) = val.get("sender").and_then(Value::as_str)
                    && let Ok(decliner_id) = codec.parse_user(sender_str)
                {
                    let content = val.get("content");
                    let notification_event_id = content
                        .and_then(|c| c.get("m.relates_to"))
                        .filter(|r| {
                            r.get("rel_type").and_then(Value::as_str) == Some("m.reference")
                        })
                        .and_then(|r| r.get("event_id"))
                        .and_then(Value::as_str)
                        .and_then(|raw| codec.parse_event(raw).ok());
                    let call_id = content
                        .and_then(|c| c.get("call_id"))
                        .and_then(Value::as_str)
                        .unwrap_or_default()
                        .to_string();
                    pending_call_declines.lock().await.push((
                        room_id,
                        decliner_id,
                        notification_event_id,
                        call_id,
                    ));
                }
                if events::is_redacted_reaction_event(&val)
                    && let Some(ev_id) = val
                        .get("event_id")
                        .and_then(Value::as_str)
                        .and_then(|s| codec.parse_event(s).ok())
                {
                    pending_redacted_reactions
                        .lock()
                        .await
                        .push((room_id, ev_id));
                } else if event_type == Some("m.reaction")
                    && let Some(rel) = val.get("content").and_then(|c| c.get("m.relates_to"))
                    && rel.get("rel_type").and_then(Value::as_str) == Some("m.annotation")
                    && let Some(emoji_key) = rel
                        .get("key")
                        .and_then(Value::as_str)
                        .map(str::trim)
                        .filter(|s| !s.is_empty())
                    && let Some(target_event_id) = rel
                        .get("event_id")
                        .and_then(Value::as_str)
                        .and_then(|s| codec.parse_event(s).ok())
                    && let Some(reaction_event_id) = val
                        .get("event_id")
                        .and_then(Value::as_str)
                        .and_then(|s| codec.parse_event(s).ok())
                    && let Some(sender_id) = val
                        .get("sender")
                        .and_then(Value::as_str)
                        .and_then(|s| codec.parse_user(s).ok())
                {
                    let timestamp_ms = val
                        .get("origin_server_ts")
                        .and_then(Value::as_i64)
                        .unwrap_or(0);
                    pending_observed_reactions
                        .lock()
                        .await
                        .push(ObservedReactionSender {
                            room_id,
                            target_event_id,
                            emoji_key: emoji_key.to_string(),
                            reaction_event_id,
                            sender_id,
                            timestamp_ms,
                        });
                }
                if event_type == Some("m.room.message")
                    && (val
                        .get("unsigned")
                        .and_then(|u| u.get("redacted_because"))
                        .is_some()
                        || val
                            .get("content")
                            .and_then(Value::as_object)
                            .is_some_and(|m| m.is_empty()))
                    && let Some(ev_id) = val
                        .get("event_id")
                        .and_then(Value::as_str)
                        .and_then(|s| codec.parse_event(s).ok())
                {
                    pending_redactions.lock().await.push((room_id, ev_id));
                    let mut guard = latest_previews.write().await;
                    if guard.get(&room_id).is_some_and(|cur| cur.id == ev_id) {
                        guard.remove(&room_id);
                    }
                }
                if let Some(target_id) = events::extract_mutated_target_event(&codec, &val) {
                    target_refreshes.lock().await.insert((room_id, target_id));
                    // Keep in-memory latest preview consistent when the latest message is
                    // edited or redacted so subsequent Sliding Sync ticks cannot re-inject stale
                    // pre-edit or redacted text before/after reconciliation.
                    if event_type == Some("m.room.redaction") {
                        pending_redactions.lock().await.push((room_id, target_id));
                        let mut guard = latest_previews.write().await;
                        if guard.get(&room_id).is_some_and(|cur| cur.id == target_id) {
                            guard.remove(&room_id);
                        }
                    } else if event_type == Some("m.room.message")
                        && val
                            .get("content")
                            .and_then(|c| c.get("m.relates_to"))
                            .and_then(|r| r.get("rel_type"))
                            .and_then(Value::as_str)
                            == Some("m.replace")
                    {
                        let mut guard = latest_previews.write().await;
                        if let Some(cur) = guard.get_mut(&room_id)
                            && cur.id == target_id
                        {
                            if let Some(new_content) =
                                val.get("content").and_then(|c| c.get("m.new_content"))
                                && let Some(updated) = extract_preview_from_content(new_content)
                            {
                                cur.preview = updated;
                            } else {
                                guard.remove(&room_id);
                            }
                        }
                    }
                }
                if let Some(preview) = extract_latest_preview(&codec, &val) {
                    let mut guard = latest_previews.write().await;
                    let should_update = guard
                        .get(&room_id)
                        .is_none_or(|cur| preview.ts_ms >= cur.ts_ms);
                    if should_update {
                        guard.insert(room_id, preview);
                    }
                }
            }
        });

        Ok(client)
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

    async fn build_sliding_sync(
        client: &Client,
        id: &str,
    ) -> DomainResult<matrix_sdk::SlidingSync> {
        use matrix_sdk::{
            SlidingSyncList, SlidingSyncMode,
            ruma::{
                api::client::sync::sync_events::v5::request::ListFilters,
                directory::RoomTypeFilter, room::RoomType,
            },
        };

        // Split into priority `direct_messages` (`is_dm: true`) and `group_conversations`
        // (`is_dm: false`), both excluding `m.space` on the wire (ADR-0009), so DMs always
        // arrive on Request #1 without being queued behind non-excluded space content rooms.
        // Non-conversation rooms carrying `io.alkemio.room_context` are additionally filtered
        // out in `snapshot_rooms_incremental` until user opt-in (`server-go#283`).
        let required_state = vec![
            (StateEventType::RoomCreate, "".into()),
            (StateEventType::RoomMember, "$ME".into()),
            (StateEventType::RoomName, "".into()),
            (StateEventType::RoomAvatar, "".into()),
            (StateEventType::RoomTopic, "".into()),
            (StateEventType::RoomPowerLevels, "".into()),
            (StateEventType::RoomEncryption, "".into()),
            (StateEventType::from(ROOM_CONTEXT_STATE_TYPE), "".into()),
            (StateEventType::from(calls::CALL_MEMBER_EVENT), "*".into()),
        ];

        let mut dm_filters = ListFilters::default();
        dm_filters.is_dm = Some(true);
        dm_filters.not_room_types = vec![RoomTypeFilter::from(Some(RoomType::Space))];

        let direct_messages = SlidingSyncList::builder("direct_messages")
            .sync_mode(SlidingSyncMode::new_growing(SLIDING_SYNC_BATCH_SIZE))
            .filters(Some(dm_filters))
            .timeline_limit(1)
            .required_state(required_state.clone());

        let mut group_filters = ListFilters::default();
        group_filters.is_dm = Some(false);
        group_filters.not_room_types = vec![RoomTypeFilter::from(Some(RoomType::Space))];

        let group_conversations = SlidingSyncList::builder("group_conversations")
            .sync_mode(SlidingSyncMode::new_growing(SLIDING_SYNC_BATCH_SIZE))
            .filters(Some(group_filters))
            .timeline_limit(1)
            .required_state(required_state);

        let mut account_data =
            matrix_sdk::ruma::api::client::sync::sync_events::v5::request::AccountData::default();
        account_data.enabled = Some(true);

        let mut receipts =
            matrix_sdk::ruma::api::client::sync::sync_events::v5::request::Receipts::default();
        receipts.enabled = Some(true);

        let mut typing =
            matrix_sdk::ruma::api::client::sync::sync_events::v5::request::Typing::default();
        typing.enabled = Some(true);

        client
            .sliding_sync(id)
            .map_err(|e| DomainError::Protocol(format!("sliding sync init failed: {e}")))?
            .add_list(direct_messages)
            .add_list(group_conversations)
            .with_account_data_extension(account_data)
            .with_receipt_extension(receipts)
            .with_typing_extension(typing)
            .build()
            .await
            .map_err(|e| DomainError::Protocol(format!("sliding sync build failed: {e}")))
    }

    /// Drives Simplified Sliding Sync (`MSC3575`) continuously with `TokenProvider` as the
    /// single renewal authority. On any error/reconnect, acquires the latest (or freshly
    /// rotated) bearer from `TokenProvider` and rebuilds the SDK client so token renewal
    /// never stalls sync.
    pub async fn run_sliding_sync_loop<FStatus, FUpdate, Fut>(
        &self,
        mut shutdown: watch::Receiver<bool>,
        on_status: FStatus,
        on_update: FUpdate,
    ) -> SlidingSyncExit
    where
        FStatus: Fn(SyncStatus) + Send + Sync,
        FUpdate: Fn(SyncUpdateBatch) -> Fut + Send + Sync,
        Fut: Future<Output = ()> + Send,
    {
        let mut backoff_ms: u64 = 1_000;

        loop {
            if *shutdown.borrow() {
                on_status(SyncStatus::Disconnected);
                return SlidingSyncExit::Shutdown;
            }

            on_status(SyncStatus::Connecting);
            let active_token = tokio::select! {
                res = self.tokens.access_token() => match res {
                    Ok(t) => t,
                    Err(DomainError::Unauthenticated(msg)) => {
                        warn!(error = %msg, "sliding sync access token unauthenticated; stopping sync loop");
                        on_status(SyncStatus::Disconnected);
                        return SlidingSyncExit::SessionExpired(msg);
                    }
                    Err(err) => {
                        warn!(error = %err, backoff_ms, "sliding sync token acquisition failed");
                        on_status(SyncStatus::Backoff {
                            retry_in_ms: backoff_ms,
                        });
                        if wait_or_shutdown(&mut shutdown, backoff_ms).await {
                            on_status(SyncStatus::Disconnected);
                            return SlidingSyncExit::Shutdown;
                        }
                        backoff_ms = (backoff_ms * 2).min(30_000);
                        continue;
                    }
                },
                changed = shutdown.changed() => {
                    if changed.is_err() || *shutdown.borrow() {
                        on_status(SyncStatus::Disconnected);
                        return SlidingSyncExit::Shutdown;
                    }
                    continue;
                }
            };

            let client_started = std::time::Instant::now();
            let client = tokio::select! {
                res = self.build_sdk_client(&active_token) => match res {
                    Ok(c) => c,
                    Err(err) => {
                        warn!(error = %err, backoff_ms, "sliding sync client init failed");
                        on_status(SyncStatus::Backoff {
                            retry_in_ms: backoff_ms,
                        });
                        if wait_or_shutdown(&mut shutdown, backoff_ms).await {
                            on_status(SyncStatus::Disconnected);
                            return SlidingSyncExit::Shutdown;
                        }
                        backoff_ms = (backoff_ms * 2).min(30_000);
                        continue;
                    }
                },
                changed = shutdown.changed() => {
                    if changed.is_err() || *shutdown.borrow() {
                        on_status(SyncStatus::Disconnected);
                        return SlidingSyncExit::Shutdown;
                    }
                    continue;
                }
            };
            let client_init_ms = client_started.elapsed().as_millis();

            let sync_build_started = std::time::Instant::now();
            let sync = tokio::select! {
                res = Self::build_sliding_sync(&client, "alkemio-main") => match res {
                    Ok(s) => s,
                    Err(err) => {
                        warn!(error = %err, backoff_ms, "failed to build sliding sync");
                        drop(client);
                        on_status(SyncStatus::Backoff {
                            retry_in_ms: backoff_ms,
                        });
                        if wait_or_shutdown(&mut shutdown, backoff_ms).await {
                            on_status(SyncStatus::Disconnected);
                            return SlidingSyncExit::Shutdown;
                        }
                        backoff_ms = (backoff_ms * 2).min(30_000);
                        continue;
                    }
                },
                changed = shutdown.changed() => {
                    if changed.is_err() || *shutdown.borrow() {
                        drop(client);
                        on_status(SyncStatus::Disconnected);
                        return SlidingSyncExit::Shutdown;
                    }
                    drop(client);
                    continue;
                }
            };
            info!(
                client_init_ms,
                sync_build_ms = sync_build_started.elapsed().as_millis(),
                "sliding sync initialized"
            );

            let mut needs_token_refresh = false;
            {
                let stream = sync.sync();
                pin_mut!(stream);
                // Per-connection incremental projection cache so each sync tick only re-projects
                // newly joined or changed rooms (`O(delta)` instead of re-querying SQLite state
                // for every room on every growing batch or live message).
                let mut projected_cache: HashMap<RoomId, Option<RoomSummary>> = HashMap::new();
                let mut last_evicted_reset_epochs: HashMap<RoomId, u64> = HashMap::new();
                let mut tick_index: u64 = 0;

                loop {
                    let wait_started = std::time::Instant::now();
                    let pre_tick_mute_seq = self.mute_mutation_seq.load(Ordering::Acquire);
                    let pre_tick_marked_unread_seq =
                        self.marked_unread_mutation_seq.load(Ordering::Acquire);
                    let pre_tick_reset_epochs = self.room_reset_epochs.read().await.clone();
                    for (&rid, &cur) in &pre_tick_reset_epochs {
                        if last_evicted_reset_epochs.get(&rid).copied().unwrap_or(0) != cur {
                            projected_cache.remove(&rid);
                            self.latest_preview_by_room.write().await.remove(&rid);
                            last_evicted_reset_epochs.insert(rid, cur);
                        }
                    }
                    tokio::select! {
                        changed = shutdown.changed() => {
                            if changed.is_err() || *shutdown.borrow() {
                                on_status(SyncStatus::Disconnected);
                                return SlidingSyncExit::Shutdown;
                            }
                        }
                        next = stream.next() => {
                            match next {
                                Some(Ok(summary)) => {
                                    tick_index += 1;
                                    let sync_wait_ms = wait_started.elapsed().as_millis();
                                    backoff_ms = 1_000;
                                    on_status(SyncStatus::Syncing);
                                    let snap_started = std::time::Instant::now();
                                    let mut dirty_projection: HashSet<RoomId> = summary
                                        .rooms
                                        .iter()
                                        .filter_map(|r| self.codec.parse_room(r.as_str()).ok())
                                        .collect();
                                    {
                                        let mut typing_dirty = self.typing_dirty_rooms.lock().await;
                                        dirty_projection.extend(typing_dirty.drain());
                                    }
                                    {
                                        let mut account_dirty =
                                            self.account_data_dirty_rooms.lock().await;
                                        dirty_projection.extend(account_dirty.drain());
                                    }
                                    let receipt_dirty: Vec<RoomId> = {
                                        let mut guard = self.receipt_dirty_rooms.lock().await;
                                        guard.drain().collect()
                                    };
                                    dirty_projection.extend(receipt_dirty.iter().copied());
                                    let mut reconcile_muted_rooms = false;
                                    let muted_rooms = {
                                        let incoming = self
                                            .pending_muted_rooms_account_data
                                            .lock()
                                            .await
                                            .take();
                                        if let Some(mut effective) = incoming {
                                            {
                                                let mut recent =
                                                    self.recent_confirmed_mutes.lock().await;
                                                recent.retain(|_, (_, seq)| *seq > pre_tick_mute_seq);
                                                for (&rid, &(is_muted, _)) in recent.iter() {
                                                    if effective.contains(&rid) != is_muted {
                                                        reconcile_muted_rooms = true;
                                                    }
                                                    if is_muted {
                                                        effective.insert(rid);
                                                    } else {
                                                        effective.remove(&rid);
                                                    }
                                                }
                                            }
                                            for (&rid, cached_opt) in &projected_cache {
                                                if let Some(summary) = cached_opt
                                                    && summary.is_muted != effective.contains(&rid)
                                                {
                                                    dirty_projection.insert(rid);
                                                }
                                            }
                                            *self.latest_muted_rooms.write().await =
                                                Some(effective.clone());
                                            Some(effective)
                                        } else {
                                            None
                                        }
                                    };
                                    let mut reconcile_marked_unread_rooms = Vec::new();
                                    let marked_unread_updates = {
                                        let mut incoming: HashMap<RoomId, bool> = {
                                            let mut guard =
                                                self.pending_marked_unread_updates.lock().await;
                                            std::mem::take(&mut *guard)
                                        };
                                        if !incoming.is_empty() {
                                            {
                                                let mut recent =
                                                    self.recent_confirmed_marked_unread.lock().await;
                                                for (rid, unread) in incoming.iter_mut() {
                                                    if let Some(&(confirmed, seq)) = recent.get(rid)
                                                    {
                                                        if seq > pre_tick_marked_unread_seq {
                                                            if *unread != confirmed {
                                                                reconcile_marked_unread_rooms
                                                                    .push(*rid);
                                                            }
                                                            *unread = confirmed;
                                                        } else {
                                                            recent.remove(rid);
                                                        }
                                                    }
                                                }
                                            }
                                            let mut latest =
                                                self.latest_marked_unread_by_room.write().await;
                                            for (&rid, &unread) in &incoming {
                                                latest.insert(rid, unread);
                                                if let Some(Some(summary)) =
                                                    projected_cache.get(&rid)
                                                    && summary.is_marked_unread != unread
                                                {
                                                    dirty_projection.insert(rid);
                                                }
                                            }
                                        }
                                        incoming
                                    };
                                    // If a room was reset while `stream.next()` was in flight,
                                    // the SDK timeline handler for that pre-reset response may
                                    // have reseeded `latest_preview_by_room`. Clear BOTH
                                    // `latest_preview_by_room` and `projected_cache` BEFORE
                                    // projecting so no deleted preview can leak into this tick
                                    // or the next empty tick.
                                    {
                                        let cur_epochs = self.room_reset_epochs.read().await;
                                        let mut previews =
                                            self.latest_preview_by_room.write().await;
                                        for (&rid, &cur) in cur_epochs.iter() {
                                            if pre_tick_reset_epochs.get(&rid).copied().unwrap_or(0)
                                                != cur
                                            {
                                                previews.remove(&rid);
                                                projected_cache.remove(&rid);
                                                dirty_projection.insert(rid);
                                                last_evicted_reset_epochs.insert(rid, cur);
                                            }
                                        }
                                    }
                                    let (rooms, sdk_rooms_count, mut observed_profiles) = self
                                        .snapshot_rooms_incremental(
                                            &client,
                                            &mut projected_cache,
                                            &dirty_projection,
                                            false,
                                        )
                                        .await;
                                    {
                                        let mut guard = self.pending_observed_profiles.lock().await;
                                        observed_profiles.extend(guard.drain(..));
                                    }
                                    let snapshot_ms = snap_started.elapsed().as_millis();
                                    let joined_set: HashSet<RoomId> =
                                        rooms.iter().map(|r| r.id).collect();
                                    let (peer_read_events_by_room, peer_reads_by_room): (
                                        HashMap<RoomId, Vec<MessageId>>,
                                        HashMap<RoomId, Vec<ObservedPeerRead>>,
                                    ) = {
                                        let mut deltas = self.pending_peer_read_deltas.lock().await;
                                        let mut event_map = HashMap::new();
                                        let mut detail_map = HashMap::new();
                                        for (rid, entries) in deltas.drain() {
                                            if !joined_set.contains(&rid) || entries.is_empty() {
                                                continue;
                                            }
                                            let mut ids: Vec<MessageId> = entries
                                                .iter()
                                                .map(|(_, msg_id, _)| *msg_id)
                                                .collect();
                                            ids.sort_by_key(|m| m.0);
                                            ids.dedup();
                                            event_map.insert(rid, ids);

                                            let mut details: Vec<ObservedPeerRead> = entries
                                                .into_iter()
                                                .filter_map(|(actor_opt, event_id, read_at_ms)| {
                                                    actor_opt.map(|actor_id| ObservedPeerRead {
                                                        actor_id,
                                                        event_id,
                                                        read_at_ms,
                                                    })
                                                })
                                                .collect();
                                            if !details.is_empty() {
                                                details.sort_by_key(|r| (r.actor_id.0, r.event_id.0));
                                                details.dedup();
                                                detail_map.insert(rid, details);
                                            }
                                        }
                                        (event_map, detail_map)
                                    };
                                    // Filter changed rooms to joined conversations so leaves/kicks
                                    // and content rooms never enqueue unnecessary reconciliation.
                                    let changed_ids: Vec<RoomId> = summary
                                        .rooms
                                        .iter()
                                        .filter_map(|r| self.codec.parse_room(r.as_str()).ok())
                                        .filter(|rid| joined_set.contains(rid))
                                        .collect();
                                    let dirty_targets: Vec<(RoomId, MessageId)> = {
                                        let mut guard = self.pending_target_refreshes.lock().await;
                                        guard
                                            .drain()
                                            .filter(|(rid, _)| joined_set.contains(rid))
                                            .collect()
                                    };
                                    let relation_links: Vec<RoomRelationLink> = {
                                        let mut guard = self.pending_relation_links.lock().await;
                                        guard
                                            .drain(..)
                                            .filter(|(rid, _, _, _)| joined_set.contains(rid))
                                            .collect()
                                    };
                                    let redacted_events: Vec<(RoomId, MessageId)> = {
                                        let mut guard = self.pending_redactions.lock().await;
                                        guard
                                            .drain(..)
                                            .filter(|(rid, _)| joined_set.contains(rid))
                                            .collect()
                                    };
                                    let redacted_reactions: Vec<(RoomId, MessageId)> = {
                                        let mut guard =
                                            self.pending_redacted_reactions.lock().await;
                                        guard
                                            .drain(..)
                                            .filter(|(rid, _)| joined_set.contains(rid))
                                            .collect()
                                    };
                                    let observed_reactions: Vec<ObservedReactionSender> = {
                                        let mut guard =
                                            self.pending_observed_reactions.lock().await;
                                        guard
                                            .drain(..)
                                            .filter(|obs| joined_set.contains(&obs.room_id))
                                            .collect()
                                    };
                                    let incoming_calls: Vec<IncomingCall> = {
                                        let mut guard = self.pending_incoming_calls.lock().await;
                                        guard
                                            .drain(..)
                                            .filter(|c| joined_set.contains(&c.room_id))
                                            .collect()
                                    };
                                    let call_declines: Vec<CallDeclineSignal> = {
                                        let mut guard = self.pending_call_declines.lock().await;
                                        guard
                                            .drain(..)
                                            .filter(|(rid, _, _, _)| joined_set.contains(rid))
                                            .collect()
                                    };
                                    // Evict any room whose reset epoch advanced during projection
                                    // from both `projected_cache` and `latest_preview_by_room`.
                                    {
                                        let cur_epochs = self.room_reset_epochs.read().await;
                                        let mut previews =
                                            self.latest_preview_by_room.write().await;
                                        for (&rid, &cur) in cur_epochs.iter() {
                                            if last_evicted_reset_epochs
                                                .get(&rid)
                                                .copied()
                                                .unwrap_or(0)
                                                != cur
                                            {
                                                previews.remove(&rid);
                                                projected_cache.remove(&rid);
                                                last_evicted_reset_epochs.insert(rid, cur);
                                            }
                                        }
                                    }
                                    info!(
                                        tick = tick_index,
                                        sync_wait_ms,
                                        snapshot_ms,
                                        sdk_rooms = sdk_rooms_count,
                                        summary_rooms = summary.rooms.len(),
                                        conversations = rooms.len(),
                                        changed_conversations = changed_ids.len(),
                                        "sliding sync tick processed"
                                    );
                                    let chat_folders_account_data = {
                                        self.pending_chat_folders_account_data.lock().await.take()
                                    };
                                    on_update(SyncUpdateBatch {
                                        rooms,
                                        changed_rooms: changed_ids,
                                        dirty_targets,
                                        relation_links,
                                        redacted_events,
                                        redacted_reactions,
                                        peer_read_events_by_room,
                                        peer_reads_by_room,
                                        observed_profiles,
                                        observed_reactions,
                                        incoming_calls,
                                        call_declines,
                                        pre_tick_reset_epochs,
                                        chat_folders_account_data,
                                        muted_rooms,
                                        reconcile_muted_rooms,
                                        marked_unread_updates,
                                        reconcile_marked_unread_rooms,
                                    })
                                    .await;
                                    if *shutdown.borrow() {
                                        on_status(SyncStatus::Disconnected);
                                        return SlidingSyncExit::Shutdown;
                                    }
                                }
                                Some(Err(err)) => {
                                    let msg = err.to_string();
                                    warn!(error = %msg, backoff_ms, "sliding sync error; reconnecting");
                                    if msg.contains("M_UNKNOWN_TOKEN") || msg.contains("401") {
                                        needs_token_refresh = true;
                                    }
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
            drop(sync);
            drop(client);

            if needs_token_refresh {
                tokio::select! {
                    res = self.tokens.refresh_rejected(&active_token) => match res {
                        Ok(_) => {
                            backoff_ms = 1_000;
                            continue;
                        }
                        Err(DomainError::Unauthenticated(msg)) => {
                            warn!(error = %msg, "sliding sync token refresh unauthenticated; stopping sync loop");
                            on_status(SyncStatus::Disconnected);
                            return SlidingSyncExit::SessionExpired(msg);
                        }
                        Err(err) => {
                            warn!(error = %err, "sliding sync token refresh failed");
                        }
                    },
                    changed = shutdown.changed() => {
                        if changed.is_err() || *shutdown.borrow() {
                            on_status(SyncStatus::Disconnected);
                            return SlidingSyncExit::Shutdown;
                        }
                    }
                }
            }

            on_status(SyncStatus::Backoff {
                retry_in_ms: backoff_ms,
            });
            if wait_or_shutdown(&mut shutdown, backoff_ms).await {
                on_status(SyncStatus::Disconnected);
                return SlidingSyncExit::Shutdown;
            }
            backoff_ms = (backoff_ms * 2).min(30_000);
        }
    }

    async fn snapshot_rooms_incremental(
        &self,
        client: &Client,
        cache: &mut HashMap<RoomId, Option<RoomSummary>>,
        dirty_rooms: &HashSet<RoomId>,
        include_non_conversations: bool,
    ) -> (Vec<RoomSummary>, usize, Vec<ObservedActorProfile>) {
        let all_sdk_rooms = client.rooms();
        let sdk_count = all_sdk_rooms.len();
        let mut live_joined = HashSet::with_capacity(sdk_count);
        let mut observed_profiles = Vec::new();

        for room in all_sdk_rooms {
            if room.state() != RoomState::Joined || room.is_space() {
                continue;
            }
            let Ok(id) = self.codec.parse_room(room.room_id().as_str()) else {
                continue;
            };
            live_joined.insert(id);
            if !cache.contains_key(&id) || dirty_rooms.contains(&id) {
                match self.project_room(&room).await {
                    Some((projected, profiles)) => {
                        observed_profiles.extend(profiles);
                        cache.insert(id, Some(projected));
                    }
                    None => {
                        cache.insert(id, None);
                    }
                }
            }
        }
        cache.retain(|rid, _| live_joined.contains(rid));

        let mut out: Vec<RoomSummary> = cache
            .values()
            .filter_map(|opt| opt.as_ref())
            .filter(|summary| include_non_conversations || summary.kind.is_conversation())
            .cloned()
            .collect();
        out.sort_by(|a, b| {
            b.is_pinned
                .cmp(&a.is_pinned)
                .then_with(|| b.last_message_ts_ms.cmp(&a.last_message_ts_ms))
        });
        (out, sdk_count, observed_profiles)
    }

    async fn project_room(&self, room: &Room) -> Option<(RoomSummary, Vec<ObservedActorProfile>)> {
        let raw_id = room.room_id().as_str();
        let id = self.codec.parse_room(raw_id).ok()?;

        // Content rooms whose owning Space is readable carry `io.alkemio.room_context`;
        // classify them out of Direct/Group so they stay out of MVP Chats. (A strict
        // conversations-only guarantee even when the owning Space is hidden requires
        // server-side conversations-only list scoping tracked in `alkem-io/server-go#283`.)
        let has_room_context = room
            .get_state_event(StateEventType::from(ROOM_CONTEXT_STATE_TYPE), "")
            .await
            .ok()
            .flatten()
            .is_some();

        let kind = if has_room_context {
            RoomKind::Comments
        } else if room.is_direct().await.unwrap_or(false) {
            RoomKind::Direct
        } else {
            RoomKind::Group
        };

        let display_name = room.display_name().await.ok();
        let title = display_name
            .as_ref()
            .map(ToString::to_string)
            .unwrap_or_else(|| raw_id.to_string());

        let heroes = room.heroes();
        let mut observed_profiles = Vec::with_capacity(heroes.len());
        for hero in &heroes {
            if let Ok(actor_id) = self.codec.parse_user(hero.user_id.as_str()) {
                let display_name = hero
                    .display_name
                    .as_deref()
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .map(ToOwned::to_owned);
                let avatar_mxc = hero
                    .avatar_url
                    .as_ref()
                    .and_then(|u| sanitize_mxc_uri(u.as_str()));
                if display_name.is_some() || avatar_mxc.is_some() {
                    observed_profiles.push(ObservedActorProfile {
                        actor_id,
                        display_name,
                        avatar_mxc,
                    });
                }
            }
        }

        // For direct conversations, `alkem-io/server-go` has no `m.room.avatar` state event;
        // instead Sliding Sync populates `heroes[].avatar_url` with the peer's Matrix profile
        // avatar. Fall back to the peer hero's avatar so DMs show real photos on launch.
        let mut avatar_mxc = room.avatar_url().and_then(|u| sanitize_mxc_uri(u.as_str()));
        if avatar_mxc.is_none() && kind == RoomKind::Direct {
            avatar_mxc = heroes
                .iter()
                .filter_map(|h| {
                    let uri = h
                        .avatar_url
                        .as_ref()
                        .and_then(|u| sanitize_mxc_uri(u.as_str()))?;
                    Some((h.user_id.as_str() != self.matrix_user_id, uri))
                })
                .find(|(is_peer, _)| *is_peer)
                .map(|(_, uri)| uri)
                .or_else(|| {
                    heroes.iter().find_map(|h| {
                        h.avatar_url
                            .as_ref()
                            .and_then(|u| sanitize_mxc_uri(u.as_str()))
                    })
                });
        }

        // Unnamed dynamic groups compute their monogram from the first letter of each hero's
        // first name (up to 3 letters, e.g. "EP" / "ASB"); DMs and named groups use standard
        // 1–2 letter initials.
        let is_calculated_group =
            kind == RoomKind::Group && matches!(display_name, Some(RoomDisplayName::Calculated(_)));
        let avatar_monogram = if is_calculated_group {
            let hero_names: Vec<&str> = heroes
                .iter()
                .filter(|h| h.user_id.as_str() != self.matrix_user_id)
                .map(|h| {
                    h.display_name
                        .as_deref()
                        .filter(|s| !s.trim().is_empty())
                        .unwrap_or_else(|| h.user_id.localpart())
                })
                .collect();
            compute_group_avatar_monogram(&hero_names, &title)
        } else {
            compute_avatar_monogram(&title)
        };
        let avatar_color_index = compute_avatar_color_index(&id.0.to_string());

        let unread = room.unread_notification_counts();
        let preview = self.latest_preview_by_room.read().await.get(&id).cloned();
        let sdk_ts_ms = room
            .latest_event_timestamp()
            .map(|ts| i64::from(ts.0))
            .or_else(|| room.recency_stamp().map(|s| u64::from(s) as i64));
        let last_message_ts_ms = match (sdk_ts_ms, preview.as_ref().map(|p| p.ts_ms)) {
            (Some(a), Some(b)) => Some(a.max(b)),
            (Some(a), None) => Some(a),
            (None, Some(b)) => Some(b),
            (None, None) => None,
        };

        let typing_actors = self
            .typing_by_room
            .read()
            .await
            .get(&id)
            .cloned()
            .unwrap_or_default();

        let fully_read_event_id = room
            .account_data_static::<FullyReadEventContent>()
            .await
            .ok()
            .flatten()
            .and_then(|raw| raw.deserialize().ok())
            .and_then(|ev| self.codec.parse_event(ev.content.event_id.as_str()).ok());

        let direct_peer_id = if kind == RoomKind::Direct {
            heroes
                .iter()
                .find(|h| h.user_id.as_str() != self.matrix_user_id)
                .and_then(|h| self.codec.parse_user(h.user_id.as_str()).ok())
        } else {
            None
        };

        let capabilities = self.compute_room_capabilities(room, kind).await;
        let (active_call_id, active_call_participants, active_call_memberships) =
            self.extract_active_call_state(id, room).await;

        let mut folder_ids: Vec<alkemio_domain::ChatFolderId> = room
            .tags()
            .await
            .ok()
            .flatten()
            .map(|tags| {
                tags.keys()
                    .filter_map(|tag| alkemio_domain::folder_id_from_tag(tag.as_ref()))
                    .collect()
            })
            .unwrap_or_default();
        folder_ids.sort();
        folder_ids.dedup();

        let is_muted = self
            .latest_muted_rooms
            .read()
            .await
            .as_ref()
            .is_some_and(|set| set.contains(&id));

        let is_marked_unread =
            if let Some(&v) = self.latest_marked_unread_by_room.read().await.get(&id) {
                v
            } else {
                room.account_data_static::<MarkedUnreadEventContent>()
                    .await
                    .ok()
                    .flatten()
                    .and_then(|raw| raw.deserialize().ok())
                    .is_some_and(|ev| ev.content.unread)
            };

        Some((
            RoomSummary {
                id,
                matrix_room_id: raw_id.to_string(),
                kind,
                title,
                topic: room.topic(),
                avatar_mxc,
                avatar_monogram,
                avatar_color_index,
                unread_count: unread.notification_count as u32,
                highlight_count: unread.highlight_count as u32,
                last_message_id: preview.as_ref().map(|p| p.id),
                last_message_preview: preview.map(|p| p.preview),
                last_message_ts_ms,
                typing_actors,
                typing_names: Vec::new(),
                is_pinned: room.is_favourite(),
                is_muted,
                is_archived: room.is_low_priority(),
                is_marked_unread,
                draft_text: None,
                peer_presence: None,
                fully_read_event_id,
                fully_read_up_to_ts_ms: None,
                peer_read_event_id: None,
                peer_read_up_to_ts_ms: None,
                direct_peer_id,
                is_virtual_contributor: false,
                active_call_id,
                active_call_participants,
                active_call_memberships,
                folder_ids,
                context: None,
                capabilities,
            },
            observed_profiles,
        ))
    }

    async fn compute_room_capabilities(&self, room: &Room, kind: RoomKind) -> RoomCapabilities {
        let raw_pl = room
            .get_state_event(StateEventType::RoomPowerLevels, "")
            .await
            .ok()
            .flatten()
            .and_then(|raw| raw_state_value(&raw));
        let Some(content) = raw_pl.as_ref().and_then(|v| v.get("content")) else {
            return RoomCapabilities {
                can_send_message: true,
                can_react: true,
                ..RoomCapabilities::default()
            };
        };
        let users_default = content
            .get("users_default")
            .and_then(Value::as_i64)
            .unwrap_or(0);
        let my_pl = content
            .get("users")
            .and_then(Value::as_object)
            .and_then(|u| u.get(&self.matrix_user_id))
            .and_then(Value::as_i64)
            .unwrap_or(users_default);
        let events_default = content
            .get("events_default")
            .and_then(Value::as_i64)
            .unwrap_or(0);
        let state_default = content
            .get("state_default")
            .and_then(Value::as_i64)
            .unwrap_or(50);
        let invite_pl = content.get("invite").and_then(Value::as_i64).unwrap_or(50);
        let kick_pl = content.get("kick").and_then(Value::as_i64).unwrap_or(50);
        let ban_pl = content.get("ban").and_then(Value::as_i64).unwrap_or(50);
        let redact_pl = content.get("redact").and_then(Value::as_i64).unwrap_or(50);
        let events_map = content.get("events").and_then(Value::as_object);
        let name_pl = events_map
            .and_then(|e| e.get("m.room.name"))
            .and_then(Value::as_i64)
            .unwrap_or(state_default);
        let power_levels_pl = events_map
            .and_then(|e| e.get("m.room.power_levels"))
            .and_then(Value::as_i64)
            .unwrap_or(state_default);

        // Per `alkem-io/server-go/internal/adapter/postgres/conversation_moderation.go`:
        // Direct conversations have fixed equal peers and forbid rename/avatar/kick/ban/roles.
        let is_group = kind == RoomKind::Group;
        RoomCapabilities {
            can_send_message: my_pl >= events_default,
            can_react: my_pl >= events_default,
            can_delete_any: my_pl >= redact_pl,
            can_invite: is_group && my_pl >= invite_pl,
            can_kick_ban: is_group && my_pl >= kick_pl && my_pl >= ban_pl,
            can_edit_info: is_group && my_pl >= name_pl,
            can_manage_roles: is_group && my_pl >= power_levels_pl,
            can_reset_conversation: false,
        }
    }

    async fn extract_active_call_state(
        &self,
        room_id: RoomId,
        room: &Room,
    ) -> (
        Option<String>,
        Vec<ActorId>,
        Vec<alkemio_domain::ActiveCallMembership>,
    ) {
        let Ok(raw_events) = room
            .get_state_events(StateEventType::from(calls::CALL_MEMBER_EVENT))
            .await
        else {
            return (None, Vec::new(), Vec::new());
        };
        let now_ms = unix_now_ms();
        let mut participants: Vec<ActorId> = Vec::new();
        let mut seen: HashSet<ActorId> = HashSet::new();
        let mut memberships: Vec<alkemio_domain::ActiveCallMembership> = Vec::new();
        let mut active_call_id: Option<String> = None;
        let mut parsed_members: Vec<calls::ParsedCallMember> = Vec::new();
        for raw in raw_events {
            let Some(val) = raw_state_value(&raw) else {
                continue;
            };
            if let Some(member) = calls::parse_call_member_event(&self.codec, &val, now_ms) {
                parsed_members.push(member);
            }
        }
        parsed_members.sort_by(|a, b| {
            (
                a.created_ts,
                a.origin_server_ts,
                a.event_id.as_deref(),
                a.actor_id.0,
                a.call_id.as_str(),
            )
                .cmp(&(
                    b.created_ts,
                    b.origin_server_ts,
                    b.event_id.as_deref(),
                    b.actor_id.0,
                    b.call_id.as_str(),
                ))
        });
        {
            let mut focus_map = self.active_call_focus_by_room.write().await;
            if parsed_members.is_empty() {
                focus_map.remove(&room_id);
            } else {
                focus_map.insert(room_id, parsed_members.clone());
            }
        }
        for member in parsed_members {
            if active_call_id.is_none() {
                active_call_id = Some(member.call_id.clone());
            }
            if seen.insert(member.actor_id) {
                participants.push(member.actor_id);
            }
            let entry = alkemio_domain::ActiveCallMembership {
                actor_id: member.actor_id,
                event_id: member.event_id,
                call_id: member.call_id,
            };
            if !memberships.contains(&entry) {
                memberships.push(entry);
            }
        }
        participants.sort_by_key(|a| a.0);
        memberships.sort_by(|a, b| {
            (a.actor_id.0, a.event_id.as_deref(), a.call_id.as_str()).cmp(&(
                b.actor_id.0,
                b.event_id.as_deref(),
                b.call_id.as_str(),
            ))
        });
        if participants.is_empty() {
            (None, Vec::new(), Vec::new())
        } else {
            (active_call_id, participants, memberships)
        }
    }

    // Convenience forwarding helpers used by `alkemio-core`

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

    pub async fn fetch_event(
        &self,
        room_id: RoomId,
        event_id: MessageId,
    ) -> DomainResult<Option<TimelineItem>> {
        self.messaging().fetch_event(room_id, event_id).await
    }

    pub async fn fetch_event_info(
        &self,
        room_id: RoomId,
        event_id: MessageId,
    ) -> DomainResult<FetchedEventInfo> {
        self.messaging().fetch_event_info(room_id, event_id).await
    }

    pub async fn fetch_event_authoritative(
        &self,
        room_id: RoomId,
        event_id: MessageId,
    ) -> DomainResult<FetchedEventInfo> {
        self.messaging()
            .fetch_event_authoritative(room_id, event_id)
            .await
    }

    pub async fn fetch_latest_replacement(
        &self,
        room_id: RoomId,
        target_id: MessageId,
        expected_sender: ActorId,
    ) -> DomainResult<Option<(MessageId, alkemio_domain::MessageContent)>> {
        self.messaging()
            .fetch_latest_replacement(room_id, target_id, expected_sender)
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

    pub async fn fetch_messages_with_targets(
        &self,
        room_id: RoomId,
        from: Option<&str>,
        limit: u32,
    ) -> DomainResult<MessagesBackfillPage> {
        self.messaging()
            .fetch_messages_with_targets(room_id, from, limit)
            .await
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

    pub async fn fetch_reaction_events(
        &self,
        room_id: RoomId,
        target_id: MessageId,
    ) -> DomainResult<Vec<messaging::RawReactionEvent>> {
        self.messaging()
            .fetch_reaction_events(room_id, target_id)
            .await
    }

    pub async fn fetch_my_reaction_events(
        &self,
        room_id: RoomId,
        target_id: MessageId,
    ) -> DomainResult<Vec<(String, MessageId)>> {
        self.messaging()
            .fetch_my_reaction_events(room_id, target_id)
            .await
    }

    pub async fn set_typing(&self, room_id: RoomId, typing: bool) -> DomainResult<()> {
        self.messaging().set_typing(room_id, typing, 15_000).await
    }

    pub async fn send_read_receipt(
        &self,
        room_id: RoomId,
        event_id: MessageId,
        private: bool,
        thread_root: Option<MessageId>,
    ) -> DomainResult<()> {
        self.messaging()
            .send_read_receipt(room_id, event_id, private, thread_root)
            .await
    }

    pub async fn set_read_markers(
        &self,
        room_id: RoomId,
        fully_read: MessageId,
        read_receipt: Option<MessageId>,
    ) -> DomainResult<()> {
        self.messaging()
            .set_read_markers(room_id, fully_read, read_receipt)
            .await
    }

    pub async fn mark_read(
        &self,
        room_id: RoomId,
        event_id: MessageId,
        private: bool,
        thread_root: Option<MessageId>,
    ) -> DomainResult<()> {
        self.send_read_receipt(room_id, event_id, private, thread_root)
            .await?;
        if thread_root.is_none() {
            self.set_read_markers(room_id, event_id, (!private).then_some(event_id))
                .await?;
        }
        Ok(())
    }

    /// Posts room-wide `m.fully_read` and unthreaded `m.read` (or `m.read.private` when
    /// `private == true`) markers via `/read_markers`. Per `server-go` (`send_state.go:121-132`,
    /// `matrix_read_marks.sql:19`, `native_sync.sql:275`), `/read_markers` accepts all three
    /// keys and records an `"unthreaded"` receipt that advances unread counters across the room.
    pub async fn mark_room_read_unthreaded(
        &self,
        room_id: RoomId,
        event_id: MessageId,
        private: bool,
    ) -> DomainResult<()> {
        self.messaging()
            .set_read_markers_with_privacy(room_id, event_id, Some(event_id), private)
            .await
    }

    pub async fn fetch_fully_read(&self, room_id: RoomId) -> DomainResult<Option<MessageId>> {
        self.messaging().fetch_fully_read(room_id).await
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

    pub async fn get_profile(
        &self,
        actor_id: ActorId,
    ) -> DomainResult<(Option<String>, Option<String>)> {
        self.rooms().get_profile(actor_id).await
    }

    pub async fn create_direct(&self, peer: ActorId) -> DomainResult<RoomId> {
        self.rooms().create_direct(peer).await
    }

    pub async fn get_direct_rooms(&self) -> DomainResult<HashMap<ActorId, Vec<RoomId>>> {
        self.rooms().get_direct_rooms().await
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

    pub async fn set_room_avatar(
        &self,
        room_id: RoomId,
        mxc_uri: Option<&str>,
    ) -> DomainResult<()> {
        self.rooms().set_room_avatar(room_id, mxc_uri).await
    }

    pub async fn list_banned_members(
        &self,
        room_id: RoomId,
    ) -> DomainResult<Vec<UserDirectoryEntry>> {
        self.rooms().list_banned_members(room_id).await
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

    pub async fn set_room_muted(&self, room_id: RoomId, muted: bool) -> DomainResult<()> {
        self.rooms().set_room_muted(room_id, muted).await
    }

    /// Records a server-confirmed local mute toggle so an in-flight Sliding Sync `m.push_rules`
    /// snapshot captured before the write completed cannot transiently revert it, and newly
    /// projected rooms inherit the confirmed mute state immediately.
    pub async fn record_confirmed_room_mute(&self, room_id: RoomId, muted: bool) {
        let seq = self.mute_mutation_seq.fetch_add(1, Ordering::AcqRel) + 1;
        {
            let mut recent = self.recent_confirmed_mutes.lock().await;
            recent.insert(room_id, (muted, seq));
        }
        let mut latest = self.latest_muted_rooms.write().await;
        if let Some(ref mut set) = *latest {
            if muted {
                set.insert(room_id);
            } else {
                set.remove(&room_id);
            }
        }
    }

    pub async fn fetch_muted_rooms(&self) -> DomainResult<HashSet<RoomId>> {
        self.rooms().fetch_muted_rooms().await
    }

    pub fn mute_mutation_seq(&self) -> u64 {
        self.mute_mutation_seq.load(Ordering::Acquire)
    }

    /// Commits a server-authoritative `GET /v3/pushrules/` reconciliation iff no newer local
    /// mute toggle raced while the fetch was in flight.
    pub async fn apply_reconciled_muted_rooms(
        &self,
        seq_before: u64,
        muted_rooms: &HashSet<RoomId>,
    ) -> bool {
        let mut recent = self.recent_confirmed_mutes.lock().await;
        if self.mute_mutation_seq.load(Ordering::Acquire) != seq_before {
            return false;
        }
        recent.retain(|_, (_, seq)| *seq > seq_before);
        *self.latest_muted_rooms.write().await = Some(muted_rooms.clone());
        true
    }

    pub fn marked_unread_mutation_seq(&self) -> u64 {
        self.marked_unread_mutation_seq.load(Ordering::Acquire)
    }

    /// Commits a server-authoritative `GET .../account_data/m.marked_unread` reconciliation iff
    /// no newer local `marked_unread` write raced while the fetch was in flight.
    pub async fn apply_reconciled_marked_unread(
        &self,
        room_id: RoomId,
        seq_before: u64,
        unread: bool,
    ) -> bool {
        let mut recent = self.recent_confirmed_marked_unread.lock().await;
        if self.marked_unread_mutation_seq.load(Ordering::Acquire) != seq_before {
            return false;
        }
        if recent
            .get(&room_id)
            .is_some_and(|(_, seq)| *seq <= seq_before)
        {
            recent.remove(&room_id);
        }
        self.latest_marked_unread_by_room
            .write()
            .await
            .insert(room_id, unread);
        true
    }

    pub async fn set_room_marked_unread(
        &self,
        room_id: RoomId,
        unread: bool,
    ) -> DomainResult<bool> {
        self.rooms().set_room_marked_unread(room_id, unread).await
    }

    /// Records a server-confirmed local `m.marked_unread` toggle so an in-flight Sliding Sync
    /// snapshot captured before the write completed cannot transiently revert it.
    pub async fn record_confirmed_room_marked_unread(&self, room_id: RoomId, unread: bool) {
        let seq = self
            .marked_unread_mutation_seq
            .fetch_add(1, Ordering::AcqRel)
            + 1;
        {
            let mut recent = self.recent_confirmed_marked_unread.lock().await;
            recent.insert(room_id, (unread, seq));
        }
        self.latest_marked_unread_by_room
            .write()
            .await
            .insert(room_id, unread);
    }

    pub async fn get_room_marked_unread(&self, room_id: RoomId) -> DomainResult<Option<bool>> {
        self.rooms().get_room_marked_unread(room_id).await
    }

    pub async fn set_room_folder_tag(
        &self,
        room_id: RoomId,
        folder_id: &alkemio_domain::ChatFolderId,
        is_member: bool,
    ) -> DomainResult<()> {
        let tag = alkemio_domain::folder_tag_for_id(folder_id).ok_or_else(|| {
            DomainError::InvalidId(format!("invalid custom folder id: {}", folder_id.0))
        })?;
        if is_member {
            self.rooms().set_room_tag(room_id, &tag, Some(0.5)).await
        } else {
            self.rooms().delete_room_tag(room_id, &tag).await
        }
    }

    pub async fn get_user_account_data(
        &self,
        event_type: &str,
    ) -> DomainResult<Option<serde_json::Value>> {
        self.rooms().get_user_account_data(event_type).await
    }

    pub async fn put_user_account_data(
        &self,
        event_type: &str,
        content: &serde_json::Value,
    ) -> DomainResult<()> {
        self.rooms()
            .put_user_account_data(event_type, content)
            .await
    }

    pub async fn upload_media(
        &self,
        filename: &str,
        content_type: &str,
        bytes: Vec<u8>,
    ) -> DomainResult<String> {
        self.media().upload(filename, content_type, bytes).await
    }

    pub async fn upload_media_with_progress(
        &self,
        filename: &str,
        content_type: &str,
        bytes: Vec<u8>,
        on_progress: std::sync::Arc<dyn Fn(u64, u64) + Send + Sync>,
    ) -> DomainResult<String> {
        self.media()
            .upload_with_progress(filename, content_type, bytes, on_progress)
            .await
    }

    pub async fn download_media(
        &self,
        mxc_uri: &str,
        variant: MediaVariant,
    ) -> DomainResult<(Vec<u8>, Option<String>)> {
        self.media().download(mxc_uri, variant).await
    }

    pub async fn download_media_with_progress(
        &self,
        mxc_uri: &str,
        variant: MediaVariant,
        on_progress: impl FnMut(u64, Option<u64>) + Send,
    ) -> DomainResult<(Vec<u8>, Option<String>)> {
        self.media()
            .download_with_progress(mxc_uri, variant, on_progress)
            .await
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

    async fn resolve_active_call_focus(
        &self,
        room_id: RoomId,
        call_id: &str,
    ) -> (Option<String>, Option<String>) {
        let now_ms = unix_now_ms();
        let guard = self.active_call_focus_by_room.read().await;
        let Some(members) = guard.get(&room_id) else {
            return (None, None);
        };
        select_active_call_focus(members, call_id, now_ms)
    }

    pub async fn refresh_call_membership(
        &self,
        req: &calls::CallMembershipRefresh<'_>,
    ) -> DomainResult<()> {
        self.calls().refresh_membership(req).await
    }

    pub async fn prepare_call_join(
        &self,
        room_id: RoomId,
        call_id: &str,
    ) -> DomainResult<PreparedCallJoin> {
        let (preferred_alias, preferred_service_url) =
            self.resolve_active_call_focus(room_id, call_id).await;
        self.calls()
            .prepare_join_with_focus(
                room_id,
                preferred_alias.as_deref(),
                preferred_service_url.as_deref(),
            )
            .await
    }

    pub async fn publish_call_membership(
        &self,
        prepared: PreparedCallJoin,
        call_id: &str,
    ) -> DomainResult<LiveKitJoinCredentials> {
        self.calls().publish_membership(prepared, call_id).await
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

    pub async fn cancel_call_leave(&self, delay_id: &str) -> DomainResult<()> {
        self.calls().cancel_delayed_leave(delay_id).await
    }

    pub async fn leave_call(&self, creds: &LiveKitJoinCredentials) -> DomainResult<()> {
        self.calls().leave_call(creds).await
    }

    pub async fn send_call_notify(
        &self,
        room_id: RoomId,
        call_id: &str,
        is_video: bool,
        member_event_id: Option<&str>,
    ) -> DomainResult<MessageId> {
        self.calls()
            .send_call_notify(room_id, call_id, is_video, member_event_id)
            .await
    }

    pub async fn decline_call(
        &self,
        room_id: RoomId,
        notification_event_id: MessageId,
        call_id: Option<&str>,
    ) -> DomainResult<MessageId> {
        self.calls()
            .decline_call(room_id, notification_event_id, call_id)
            .await
    }

    pub async fn clear_room_in_memory_cache(&self, room_id: RoomId) {
        self.latest_preview_by_room.write().await.remove(&room_id);
        self.typing_by_room.write().await.remove(&room_id);
        self.peer_read_by_room.write().await.remove(&room_id);
        self.pending_peer_read_deltas.lock().await.remove(&room_id);
        self.active_call_focus_by_room
            .write()
            .await
            .remove(&room_id);
    }

    /// Bumps the room's reset epoch and clears in-memory previews so any Sliding Sync tick
    /// already in flight before a VC conversation reset is deterministically fenced out.
    pub async fn mark_room_reset(&self, room_id: RoomId) {
        {
            let mut epochs = self.room_reset_epochs.write().await;
            let entry = epochs.entry(room_id).or_insert(0);
            *entry = entry.saturating_add(1);
        }
        self.clear_room_in_memory_cache(room_id).await;
    }

    /// Returns the set of rooms whose reset epoch advanced since `pre_tick`.
    pub async fn reset_fenced_rooms_since(
        &self,
        pre_tick: &HashMap<RoomId, u64>,
    ) -> HashSet<RoomId> {
        let current = self.room_reset_epochs.read().await;
        current
            .iter()
            .filter_map(|(&rid, &cur)| {
                (pre_tick.get(&rid).copied().unwrap_or(0) != cur).then_some(rid)
            })
            .collect()
    }

    pub async fn logout(&self) -> DomainResult<()> {
        let _: serde_json::Value = self
            .http
            .post_json("/_matrix/client/v3/logout", &serde_json::json!({}))
            .await?;
        Ok(())
    }
}

fn extract_preview_from_content(content: &Value) -> Option<String> {
    let msgtype = content.get("msgtype").and_then(Value::as_str).unwrap_or("");
    let body = content
        .get("body")
        .and_then(Value::as_str)
        .unwrap_or("")
        .trim();
    let formatted_body = (content.get("format").and_then(Value::as_str)
        == Some("org.matrix.custom.html"))
    .then(|| content.get("formatted_body").and_then(Value::as_str))
    .flatten();
    let preview_body = alkemio_domain::format_preview_text(body, formatted_body);
    match msgtype {
        "m.image" => Some(match preview_body {
            Some(text) => format!("Photo: {text}"),
            None => "Photo".to_string(),
        }),
        "m.video" => Some("Video".to_string()),
        "m.audio" => Some("Audio".to_string()),
        "m.file" => Some(match preview_body {
            Some(text) => format!("File: {text}"),
            None => "File".to_string(),
        }),
        _ => preview_body,
    }
}

fn extract_latest_preview(codec: &MatrixIdCodec, raw: &Value) -> Option<LatestPreview> {
    if raw.get("type").and_then(Value::as_str) != Some("m.room.message") {
        return None;
    }
    let unsigned = raw.get("unsigned");
    if unsigned.and_then(|u| u.get("redacted_because")).is_some() {
        return None;
    }
    let content = raw.get("content")?;
    // Ignore edit-replacement events here; their target refresh updates the edited message.
    if content
        .get("m.relates_to")
        .and_then(|r| r.get("rel_type"))
        .and_then(Value::as_str)
        == Some("m.replace")
    {
        return None;
    }
    let effective_content = unsigned
        .and_then(|u| u.get("m.relations"))
        .and_then(|r| r.get("m.replace"))
        .and_then(|rep| rep.get("content"))
        .and_then(|c| c.get("m.new_content"))
        .unwrap_or(content);
    let event_id_str = raw.get("event_id").and_then(Value::as_str)?;
    let id = codec.parse_event(event_id_str).ok()?;
    let ts_ms = raw.get("origin_server_ts").and_then(Value::as_i64)?;
    let preview = extract_preview_from_content(effective_content)?;
    Some(LatestPreview { id, preview, ts_ms })
}

fn raw_state_value(
    raw: &matrix_sdk::deserialized_responses::RawAnySyncOrStrippedState,
) -> Option<Value> {
    let json_str = match raw {
        matrix_sdk::deserialized_responses::RawAnySyncOrStrippedState::Sync(ev) => ev.json().get(),
        matrix_sdk::deserialized_responses::RawAnySyncOrStrippedState::Stripped(ev) => {
            ev.json().get()
        }
    };
    serde_json::from_str(json_str).ok()
}

/// Parses and validates an incoming MSC4075 / legacy call notification against ring type
/// and advertised `lifetime` expiry. Returns `None` for non-ring notifications (such as
/// `"notification"`), non-positive lifetimes, future-skewed timestamps, or expired rings.
pub fn parse_incoming_call_ring(
    room_id: RoomId,
    caller_id: ActorId,
    event_id: MessageId,
    event_type: &str,
    origin_server_ts: i64,
    content: &Value,
    now_ms: i64,
) -> Option<IncomingCall> {
    let is_ring = match event_type {
        calls::RTC_NOTIFICATION_EVENT => {
            content.get("notification_type").and_then(Value::as_str) == Some("ring")
        }
        _ => {
            content.get("notify_type").and_then(Value::as_str) == Some("ring")
                || content.get("notification_type").and_then(Value::as_str) == Some("ring")
        }
    };
    if !is_ring {
        return None;
    }
    let lifetime_ms = match content.get("lifetime") {
        Some(v) => {
            let ms = v.as_i64()?;
            if ms <= 0 {
                return None;
            }
            ms.min(INCOMING_CALL_MAX_LIFETIME_MS)
        }
        None => INCOMING_CALL_DEFAULT_LIFETIME_MS,
    };
    let base_ts = content
        .get("sender_ts")
        .and_then(Value::as_i64)
        .unwrap_or(origin_server_ts);
    if base_ts > now_ms.saturating_add(INCOMING_CALL_MAX_FUTURE_MS) {
        return None;
    }
    let expires_at_ms = base_ts.saturating_add(lifetime_ms);
    if now_ms >= expires_at_ms {
        return None;
    }
    let call_id = content
        .get("call_id")
        .and_then(Value::as_str)
        .unwrap_or_default()
        .to_string();
    let intent = content
        .get("m.call.intent")
        .and_then(Value::as_str)
        .unwrap_or("audio");
    let is_video = intent.eq_ignore_ascii_case("video");
    let member_event_id = content
        .get("m.relates_to")
        .and_then(Value::as_object)
        .filter(|rel| rel.get("rel_type").and_then(Value::as_str) == Some("m.reference"))
        .and_then(|rel| rel.get("event_id").and_then(Value::as_str))
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(ToOwned::to_owned);
    Some(IncomingCall {
        room_id,
        caller_id,
        caller_name: None,
        call_id,
        is_video,
        event_id,
        timestamp_ms: base_ts,
        expires_at_ms,
        member_event_id,
    })
}

/// Selects the oldest non-expired member matching `call_id` (exact match so calls with
/// distinct IDs never mix media rooms) that carries LiveKit focus metadata.
pub fn select_active_call_focus(
    members: &[calls::ParsedCallMember],
    call_id: &str,
    now_ms: i64,
) -> (Option<String>, Option<String>) {
    let selected = members
        .iter()
        .filter(|m| {
            m.call_id == call_id
                && m.expires_at_ms.is_none_or(|exp| exp > now_ms)
                && (m.livekit_alias.is_some() || m.livekit_service_url.is_some())
        })
        .min_by(|a, b| {
            (
                a.created_ts,
                a.origin_server_ts,
                a.event_id.as_deref(),
                a.actor_id.0,
            )
                .cmp(&(
                    b.created_ts,
                    b.origin_server_ts,
                    b.event_id.as_deref(),
                    b.actor_id.0,
                ))
        });
    match selected {
        Some(m) => (m.livekit_alias.clone(), m.livekit_service_url.clone()),
        None => (None, None),
    }
}

fn unix_now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

async fn wait_or_shutdown(shutdown: &mut watch::Receiver<bool>, delay_ms: u64) -> bool {
    tokio::select! {
        _ = tokio::time::sleep(Duration::from_millis(delay_ms)) => false,
        changed = shutdown.changed() => changed.is_err() || *shutdown.borrow(),
    }
}

/// Validates and normalizes an untrusted Matrix avatar/media URI so only genuine `mxc://`
/// locators cross the protocol boundary into SQLite or UI shells (preventing tracking pixels
/// or unauthenticated `http(s)://`/`file://` fetches).
pub(crate) fn sanitize_mxc_uri(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    let rest = trimmed.strip_prefix("mxc://")?;
    if rest.is_empty() || !rest.contains('/') || trimmed.chars().any(char::is_whitespace) {
        return None;
    }
    let (server, media_id) = rest.split_once('/')?;
    if server.is_empty() || media_id.is_empty() {
        return None;
    }
    Some(trimmed.to_owned())
}

#[cfg(test)]
mod mxc_tests {
    use super::sanitize_mxc_uri;

    #[test]
    fn sanitize_mxc_uri_accepts_only_valid_mxc_locators() {
        assert_eq!(
            sanitize_mxc_uri(" mxc://alkem.io/abc-123 "),
            Some("mxc://alkem.io/abc-123".to_owned())
        );
        assert_eq!(sanitize_mxc_uri("https://attacker.example/pixel.png"), None);
        assert_eq!(sanitize_mxc_uri("http://127.0.0.1/avatar.png"), None);
        assert_eq!(sanitize_mxc_uri("file:///etc/passwd"), None);
        assert_eq!(sanitize_mxc_uri("mxc://alkem.io/"), None);
        assert_eq!(sanitize_mxc_uri("mxc:///abc"), None);
        assert_eq!(sanitize_mxc_uri("mxc://alkem.io/bad id"), None);
        assert_eq!(sanitize_mxc_uri(""), None);
    }
}
