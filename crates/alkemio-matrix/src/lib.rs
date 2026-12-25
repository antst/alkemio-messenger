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
    PresenceState, RoomCapabilities, RoomId, RoomKind, RoomMember, RoomMemberRole,
    RoomMessageContextPage, RoomSummary, SearchResults, SyncStatus, TimelineItem, TimelinePage,
    UserDirectoryEntry, compute_avatar_color_index, compute_avatar_monogram,
    compute_group_avatar_monogram,
};
use matrix_sdk::authentication::matrix::MatrixSession;
use matrix_sdk::ruma::api::{IncomingResponse, MatrixVersion};
use matrix_sdk::ruma::events::AnySyncEphemeralRoomEvent;
use matrix_sdk::ruma::events::StateEventType;
use matrix_sdk::ruma::events::fully_read::FullyReadEventContent;
use matrix_sdk::ruma::events::marked_unread::MarkedUnreadEventContent;
use matrix_sdk::ruma::events::receipt::{ReceiptThread, ReceiptType};
use matrix_sdk::ruma::{DeviceId as RumaDeviceId, OwnedUserId};
use matrix_sdk::{
    Client, Room, RoomDisplayName, RoomState, SessionMeta, SessionTokens, SqliteEventCacheStore,
    SqliteMediaStore, SqliteStateStore, SqliteStoreConfig, ThreadingSupport,
};
use matrix_sdk_base::cross_process_lock::CrossProcessLockConfig;
use matrix_sdk_base::sync::SyncResponse;
use matrix_sdk_base::{BaseClient, DmRoomDefinition, RequestedRequiredStates};
use serde_json::{Value, json};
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
pub use messaging::{
    MessagesBackfillPage, RawReactionEvent, SendMediaRequest, parse_presence_wire,
};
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
    /// Live actor presence updates observed from MSC4559 Sliding Sync presence extension
    /// (`alkem-io/server-go#362`).
    pub presence_updates: Vec<(ActorId, PresenceState)>,
    /// True on the initial sync tick of a connection when MSC4559 presence is active, so
    /// `alkemio-store` can reconcile stale cached `Online`/`Unavailable` actors to `Offline`.
    pub initial_presence_snapshot: bool,
}

const ROOM_CONTEXT_STATE_TYPE: &str = "io.alkemio.room_context";
const SLIDING_SYNC_BATCH_SIZE: u32 = 50;
const SLIDING_SYNC_POLL_TIMEOUT_MS: u64 = 30_000;
const SLIDING_SYNC_NETWORK_TIMEOUT_MS: u64 = 30_000;
const SLIDING_SYNC_PATH: &str = "/_matrix/client/unstable/org.matrix.simplified_msc3575/sync";
const MSC4559_UNSTABLE_FEATURE: &str = "org.continuwuity.presence_v2.msc4559";
const MSC4559_UNSTABLE_EXTENSION: &str = "org.continuwuity.presence_v2.msc4559.presence";
const MSC4559_STABLE_EXTENSION: &str = "presence";
const INCOMING_CALL_DEFAULT_LIFETIME_MS: i64 = 60_000;
const INCOMING_CALL_MAX_LIFETIME_MS: i64 = 300_000;
const INCOMING_CALL_MAX_FUTURE_MS: i64 = 60_000;

/// Extracts `(extension_present, updates)` from a raw Sliding Sync JSON response carrying the
/// MSC4559 presence extension (`alkem-io/server-go#362` unstable key or future stable `presence`).
pub fn extract_msc4559_presence_updates(
    codec: &MatrixIdCodec,
    raw_response: &Value,
) -> (bool, Vec<(ActorId, PresenceState)>) {
    let Some(ext) = raw_response.get("extensions").and_then(Value::as_object) else {
        return (false, Vec::new());
    };
    let presence_obj = ext
        .get(MSC4559_UNSTABLE_EXTENSION)
        .or_else(|| ext.get(MSC4559_STABLE_EXTENSION))
        .and_then(Value::as_object);
    let Some(presence_obj) = presence_obj else {
        return (false, Vec::new());
    };
    let Some(user_ids) = presence_obj.get("user_ids").and_then(Value::as_object) else {
        return (true, Vec::new());
    };
    let mut updates = Vec::with_capacity(user_ids.len());
    for (raw_user_id, entry) in user_ids {
        let Ok(actor_id) = codec.parse_user(raw_user_id) else {
            continue;
        };
        let state = parse_presence_wire(entry.get("presence").and_then(Value::as_str));
        updates.push((actor_id, state));
    }
    (true, updates)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct SlidingSyncTickCounts {
    list_ops: usize,
    rooms: usize,
    timeline_events: usize,
    state_events: usize,
    notif_rooms: usize,
    receipts_rooms: usize,
    typing_rooms: usize,
    acct_global: usize,
    acct_rooms: usize,
    presence_users: usize,
    empty_delta: bool,
}

/// Computes strictly counts-only per-section metrics from a raw Simplified Sliding Sync
/// response JSON object (zero message content, actor names, or room/event IDs).
fn summarize_sliding_sync_tick_counts(
    raw_json: &Value,
    presence_users: usize,
) -> SlidingSyncTickCounts {
    let list_ops = raw_json
        .get("lists")
        .and_then(Value::as_object)
        .map(|lists| {
            lists
                .values()
                .filter_map(|l| l.get("ops").and_then(Value::as_array))
                .map(Vec::len)
                .sum()
        })
        .unwrap_or(0);
    let (rooms, timeline_events, state_events, notif_rooms) = raw_json
        .get("rooms")
        .and_then(Value::as_object)
        .map(|rooms_map| {
            let mut tl = 0usize;
            let mut st = 0usize;
            let mut notif = 0usize;
            for room in rooms_map.values() {
                tl += room
                    .get("timeline")
                    .and_then(Value::as_array)
                    .map_or(0, Vec::len);
                st += room
                    .get("required_state")
                    .and_then(Value::as_array)
                    .map_or(0, Vec::len);
                if room.get("notification_count").is_some_and(|v| !v.is_null())
                    || room.get("highlight_count").is_some_and(|v| !v.is_null())
                {
                    notif += 1;
                }
            }
            (rooms_map.len(), tl, st, notif)
        })
        .unwrap_or((0, 0, 0, 0));
    let ext = raw_json.get("extensions").and_then(Value::as_object);
    let receipts_rooms = ext
        .and_then(|e| e.get("receipts"))
        .and_then(|r| r.get("rooms"))
        .and_then(Value::as_object)
        .map_or(0, serde_json::Map::len);
    let typing_rooms = ext
        .and_then(|e| e.get("typing"))
        .and_then(|t| t.get("rooms"))
        .and_then(Value::as_object)
        .map_or(0, serde_json::Map::len);
    let acct_obj = ext.and_then(|e| e.get("account_data"));
    let acct_global = acct_obj
        .and_then(|a| a.get("global"))
        .and_then(Value::as_array)
        .map_or(0, Vec::len);
    let acct_rooms = acct_obj
        .and_then(|a| a.get("rooms"))
        .and_then(Value::as_object)
        .map_or(0, serde_json::Map::len);
    let empty_delta = list_ops == 0
        && rooms == 0
        && receipts_rooms == 0
        && typing_rooms == 0
        && acct_global == 0
        && acct_rooms == 0
        && presence_users == 0;
    SlidingSyncTickCounts {
        list_ops,
        rooms,
        timeline_events,
        state_events,
        notif_rooms,
        receipts_rooms,
        typing_rooms,
        acct_global,
        acct_rooms,
        presence_users,
        empty_delta,
    }
}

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
    /// Desired presence mode for subsequent Sliding Sync polls so an explicit
    /// `set_presence(Unavailable | Offline)` is not silently overwritten back to `online`
    /// on the next poll (per `server-go` `syncPresenceMode` default `"online"`).
    desired_presence: Arc<RwLock<PresenceState>>,
    /// Cached result of the `GET /_matrix/client/versions` MSC4559 probe once an HTTP 200
    /// response has been observed, avoiding an extra round trip on every reconnect while
    /// retrying automatically if an earlier probe hit a transient network failure.
    cached_presence_ext_key: Arc<RwLock<Option<Option<&'static str>>>>,
    /// Ref-counted temporary `RoomInterest` subscriptions for visibly open Space rooms
    /// (`Updates` / `Comments` / `Discussion`), carrying their authoritative GraphQL `RoomKind`
    /// so they never leak into People or Group Chats (`ADR-0018`). Stored in a `std::sync::RwLock`
    /// so acquire/release transitions are synchronous and cancellation-safe across FFI futures.
    room_interests: Arc<std::sync::RwLock<HashMap<RoomId, (RoomKind, usize)>>>,
    /// Rooms whose `RoomInterest` kind changed and must be re-projected on the next snapshot even
    /// if no new Matrix timeline/state event arrived for that room.
    room_interest_dirty: Arc<std::sync::Mutex<HashSet<RoomId>>>,
    /// Wakes an active Sliding Sync long-poll immediately (`notify_waiters`, never storing a
    /// stale permit when the loop is not in a long-poll) when a new `RoomInterest` is acquired.
    sync_wake: Arc<tokio::sync::Notify>,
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
            desired_presence: Arc::new(RwLock::new(PresenceState::Online)),
            cached_presence_ext_key: Arc::new(RwLock::new(None)),
            room_interests: Arc::new(std::sync::RwLock::new(HashMap::new())),
            room_interest_dirty: Arc::new(std::sync::Mutex::new(HashSet::new())),
            sync_wake: Arc::new(tokio::sync::Notify::new()),
        }
    }

    /// Acquires a ref-counted temporary Sliding Sync `room_subscriptions` interest for a Space
    /// room (`Updates`, `Comments`, or `Discussion`). Wakes an active long-poll immediately on
    /// the `0 -> 1` transition without storing stale permits when idle, and marks the room for
    /// immediate re-projection so its authoritative `RoomKind` applies right away.
    pub fn acquire_room_interest(&self, room_id: RoomId, kind: RoomKind) {
        let woke = {
            let mut guard = self
                .room_interests
                .write()
                .unwrap_or_else(|e| e.into_inner());
            match guard.get_mut(&room_id) {
                Some((existing_kind, count)) => {
                    *existing_kind = kind;
                    *count = count.saturating_add(1);
                    false
                }
                None => {
                    guard.insert(room_id, (kind, 1));
                    true
                }
            }
        };
        self.room_interest_dirty
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .insert(room_id);
        if woke {
            // `notify_waiters` wakes any in-flight long-poll immediately and never stores a
            // permit that would prematurely cancel the *next* long-poll if the loop was busy.
            self.sync_wake.notify_waiters();
        }
    }

    /// Releases one ref-counted `RoomInterest`. When the count reaches 0, the room is dropped
    /// from `room_subscriptions` on the next Sliding Sync tick with zero wake churn.
    pub fn release_room_interest(&self, room_id: RoomId) {
        let mut guard = self
            .room_interests
            .write()
            .unwrap_or_else(|e| e.into_inner());
        if let Some((_, count)) = guard.get_mut(&room_id) {
            if *count <= 1 {
                guard.remove(&room_id);
            } else {
                *count -= 1;
            }
        }
    }

    /// Returns the currently active temporary `RoomInterest` subscriptions.
    pub fn subscribed_room_interests(&self) -> Vec<(RoomId, RoomKind)> {
        let guard = self
            .room_interests
            .read()
            .unwrap_or_else(|e| e.into_inner());
        guard
            .iter()
            .filter_map(|(rid, (kind, count))| (*count > 0).then_some((*rid, *kind)))
            .collect()
    }

    /// Fetches surrounding timeline context around `event_id` via Matrix `/context/{eventId}`.
    pub async fn fetch_room_context(
        &self,
        room_id: RoomId,
        event_id: MessageId,
        limit: u32,
    ) -> DomainResult<RoomMessageContextPage> {
        self.messaging()
            .fetch_room_context(room_id, event_id, limit)
            .await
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

    async fn build_sdk_client(&self, access_token: &str) -> DomainResult<(Client, BaseClient)> {
        let sqlite_cfg = SqliteStoreConfig::new(&self.store_dir);
        let state_store = SqliteStateStore::open_with_config(&sqlite_cfg)
            .await
            .map_err(|e| DomainError::Storage(format!("open matrix state store: {e}")))?;
        let event_cache_store = SqliteEventCacheStore::open_with_config(&sqlite_cfg)
            .await
            .map_err(|e| DomainError::Storage(format!("open matrix event cache store: {e}")))?;
        let media_store = SqliteMediaStore::open_with_config(&sqlite_cfg)
            .await
            .map_err(|e| DomainError::Storage(format!("open matrix media store: {e}")))?;

        let store_config =
            matrix_sdk::config::StoreConfig::new(CrossProcessLockConfig::SingleProcess)
                .state_store(state_store)
                .event_cache_store(event_cache_store)
                .media_store(media_store);
        let base_client = BaseClient::new(
            store_config,
            ThreadingSupport::Disabled,
            DmRoomDefinition::default(),
        );

        let client = Client::builder()
            .homeserver_url(self.homeserver_url.as_str())
            .server_versions([MatrixVersion::V1_11])
            .base_client(base_client.clone())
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

        Ok((client, base_client))
    }

    async fn detect_msc4559_presence_extension(&self) -> Option<&'static str> {
        if let Some(cached) = *self.cached_presence_ext_key.read().await {
            return cached;
        }
        let Ok(url) = self.homeserver_url.join("/_matrix/client/versions") else {
            return None;
        };
        let Ok(resp) = self
            .http
            .client()
            .get(url)
            .timeout(Duration::from_secs(10))
            .send()
            .await
        else {
            return None;
        };
        if !resp.status().is_success() {
            return None;
        }
        let Ok(body) = resp.json::<Value>().await else {
            return None;
        };
        let unstable = body.get("unstable_features").and_then(Value::as_object);
        let detected = if unstable
            .and_then(|u| u.get(MSC4559_UNSTABLE_FEATURE))
            .and_then(Value::as_bool)
            == Some(true)
        {
            Some(MSC4559_UNSTABLE_EXTENSION)
        } else if unstable
            .and_then(|u| u.get("org.matrix.msc4559"))
            .and_then(Value::as_bool)
            == Some(true)
        {
            Some(MSC4559_STABLE_EXTENSION)
        } else {
            None
        };
        *self.cached_presence_ext_key.write().await = Some(detected);
        detected
    }

    async fn ingest_receipt_event(
        &self,
        room_id: RoomId,
        ev: &matrix_sdk::ruma::events::receipt::SyncReceiptEvent,
    ) {
        let mut updates: Vec<PeerReadUpdate> = Vec::new();
        for (event_id, receipts_by_type) in &ev.content.0 {
            let Ok(msg_id) = self.codec.parse_event(event_id.as_str()) else {
                continue;
            };
            if let Some(users) = receipts_by_type.get(&ReceiptType::Read) {
                for (user_id, receipt) in users {
                    if user_id.as_str() == self.matrix_user_id {
                        continue;
                    }
                    let is_main = match receipt.thread {
                        ReceiptThread::Unthreaded => Some(false),
                        ReceiptThread::Main => Some(true),
                        _ => None,
                    };
                    if let Some(is_main) = is_main {
                        let actor_id = self.codec.parse_user(user_id.as_str()).ok();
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
            let mut changed_deltas: Vec<(Option<ActorId>, MessageId, Option<i64>)> = Vec::new();
            let mut guard = self.peer_read_by_room.write().await;
            let by_user = guard.entry(room_id).or_default();
            for (key, value) in updates {
                if by_user.get(&key) != Some(&value) {
                    by_user.insert(key, value);
                    changed_deltas.push(value);
                }
            }
            drop(guard);
            if !changed_deltas.is_empty() {
                self.pending_peer_read_deltas
                    .lock()
                    .await
                    .entry(room_id)
                    .or_default()
                    .extend(changed_deltas);
                self.receipt_dirty_rooms.lock().await.insert(room_id);
            }
        }
    }

    async fn ingest_sync_response(
        &self,
        sync_response: &SyncResponse,
        receipts_ext: &matrix_sdk::ruma::api::client::sync::sync_events::v5::response::Receipts,
    ) {
        for (raw_room_id, raw_receipt) in &receipts_ext.rooms {
            let Ok(room_id) = self.codec.parse_room(raw_room_id.as_str()) else {
                continue;
            };
            if let Ok(ev) = raw_receipt.deserialize() {
                self.ingest_receipt_event(room_id, &ev).await;
            }
        }

        for raw in &sync_response.account_data {
            let Ok(val) = serde_json::from_str::<Value>(raw.json().get()) else {
                continue;
            };
            match val.get("type").and_then(Value::as_str) {
                Some(MATRIX_CHAT_FOLDERS_ACCOUNT_DATA_TYPE) => {
                    if let Some(content) = val.get("content").cloned() {
                        *self.pending_chat_folders_account_data.lock().await = Some(content);
                    }
                }
                Some("m.push_rules") => {
                    if let Some(content) = val.get("content") {
                        let muted = extract_muted_rooms_from_push_rules(&self.codec, content);
                        *self.pending_muted_rooms_account_data.lock().await = Some(muted);
                    }
                }
                _ => {}
            }
        }

        for (raw_room_id, joined) in &sync_response.rooms.joined {
            let Ok(room_id) = self.codec.parse_room(raw_room_id.as_str()) else {
                continue;
            };

            for raw_ephemeral in &joined.ephemeral {
                let Ok(ev) = raw_ephemeral.deserialize() else {
                    continue;
                };
                match ev {
                    AnySyncEphemeralRoomEvent::Typing(ev) => {
                        let actors: Vec<ActorId> = ev
                            .content
                            .user_ids
                            .iter()
                            .filter_map(|u| self.codec.parse_user(u.as_str()).ok())
                            .filter(|&actor_id| actor_id != self.my_actor_id)
                            .collect();
                        self.typing_by_room.write().await.insert(room_id, actors);
                        self.typing_dirty_rooms.lock().await.insert(room_id);
                    }
                    AnySyncEphemeralRoomEvent::Receipt(ev) => {
                        self.ingest_receipt_event(room_id, &ev).await;
                    }
                    _ => {}
                }
            }

            for raw_ad in &joined.account_data {
                let Ok(val) = serde_json::from_str::<Value>(raw_ad.json().get()) else {
                    continue;
                };
                match val.get("type").and_then(Value::as_str) {
                    Some("m.fully_read") => {
                        self.account_data_dirty_rooms.lock().await.insert(room_id);
                    }
                    Some("m.marked_unread") => {
                        if let Some(unread) = val
                            .get("content")
                            .and_then(|c| c.get("unread"))
                            .and_then(Value::as_bool)
                        {
                            self.pending_marked_unread_updates
                                .lock()
                                .await
                                .insert(room_id, unread);
                            self.account_data_dirty_rooms.lock().await.insert(room_id);
                        }
                    }
                    _ => {}
                }
            }

            for tl_ev in &joined.timeline.events {
                let Ok(val) = serde_json::from_str::<Value>(tl_ev.raw().json().get()) else {
                    continue;
                };
                self.ingest_timeline_value(room_id, &val).await;
            }
        }
    }

    async fn ingest_timeline_value(&self, room_id: RoomId, val: &Value) {
        if val.get("type").and_then(Value::as_str) == Some("m.room.member")
            && val
                .get("unsigned")
                .and_then(|u| u.get("redacted_because"))
                .is_none()
            && let Some(state_key) = val.get("state_key").and_then(Value::as_str)
            && let Ok(actor_id) = self.codec.parse_user(state_key)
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
                self.pending_observed_profiles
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
            events::extract_relation_link(&self.codec, val)
        {
            self.pending_relation_links.lock().await.push((
                room_id,
                rel_id,
                target_id,
                is_reaction,
            ));
        }
        let event_type = val.get("type").and_then(Value::as_str);
        if let Some(ev_type) = event_type
            && matches!(
                ev_type,
                calls::RTC_NOTIFICATION_EVENT | "org.matrix.msc4075.call.notify" | "m.call.notify"
            )
            && val
                .get("unsigned")
                .and_then(|u| u.get("redacted_because"))
                .is_none()
            && let Some(ev_id_str) = val.get("event_id").and_then(Value::as_str)
            && let Ok(event_id) = self.codec.parse_event(ev_id_str)
            && let Some(sender_str) = val.get("sender").and_then(Value::as_str)
            && let Ok(caller_id) = self.codec.parse_user(sender_str)
            && caller_id != self.my_actor_id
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
            let mut seen = self.seen_call_notify_events.lock().await;
            if seen.len() > 512 {
                seen.clear();
            }
            if seen.insert(event_id) {
                drop(seen);
                self.pending_incoming_calls.lock().await.push(incoming);
            }
        }
        if event_type == Some(calls::RTC_DECLINE_EVENT)
            && val
                .get("unsigned")
                .and_then(|u| u.get("redacted_because"))
                .is_none()
            && let Some(sender_str) = val.get("sender").and_then(Value::as_str)
            && let Ok(decliner_id) = self.codec.parse_user(sender_str)
        {
            let content = val.get("content");
            let notification_event_id = content
                .and_then(|c| c.get("m.relates_to"))
                .filter(|r| r.get("rel_type").and_then(Value::as_str) == Some("m.reference"))
                .and_then(|r| r.get("event_id"))
                .and_then(Value::as_str)
                .and_then(|raw| self.codec.parse_event(raw).ok());
            let call_id = content
                .and_then(|c| c.get("call_id"))
                .and_then(Value::as_str)
                .unwrap_or_default()
                .to_string();
            self.pending_call_declines.lock().await.push((
                room_id,
                decliner_id,
                notification_event_id,
                call_id,
            ));
        }
        if events::is_redacted_reaction_event(val)
            && let Some(ev_id) = val
                .get("event_id")
                .and_then(Value::as_str)
                .and_then(|s| self.codec.parse_event(s).ok())
        {
            self.pending_redacted_reactions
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
                .and_then(|s| self.codec.parse_event(s).ok())
            && let Some(reaction_event_id) = val
                .get("event_id")
                .and_then(Value::as_str)
                .and_then(|s| self.codec.parse_event(s).ok())
            && let Some(sender_id) = val
                .get("sender")
                .and_then(Value::as_str)
                .and_then(|s| self.codec.parse_user(s).ok())
        {
            let timestamp_ms = val
                .get("origin_server_ts")
                .and_then(Value::as_i64)
                .unwrap_or(0);
            self.pending_observed_reactions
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
                .and_then(|s| self.codec.parse_event(s).ok())
        {
            self.pending_redactions.lock().await.push((room_id, ev_id));
            let mut guard = self.latest_preview_by_room.write().await;
            if guard.get(&room_id).is_some_and(|cur| cur.id == ev_id) {
                guard.remove(&room_id);
            }
        }
        if let Some(target_id) = events::extract_mutated_target_event(&self.codec, val) {
            self.pending_target_refreshes
                .lock()
                .await
                .insert((room_id, target_id));
            if event_type == Some("m.room.redaction") {
                self.pending_redactions
                    .lock()
                    .await
                    .push((room_id, target_id));
                let mut guard = self.latest_preview_by_room.write().await;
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
                let mut guard = self.latest_preview_by_room.write().await;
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
        if let Some(preview) = extract_latest_preview(&self.codec, val) {
            let mut guard = self.latest_preview_by_room.write().await;
            let should_update = guard
                .get(&room_id)
                .is_none_or(|cur| preview.ts_ms >= cur.ts_ms);
            if should_update {
                guard.insert(room_id, preview);
            }
        }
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

    fn sliding_sync_required_state() -> Vec<(StateEventType, String)> {
        vec![
            (StateEventType::RoomCreate, String::new()),
            (StateEventType::RoomMember, "$ME".to_string()),
            (StateEventType::RoomName, String::new()),
            (StateEventType::RoomAvatar, String::new()),
            (StateEventType::RoomTopic, String::new()),
            (StateEventType::RoomPowerLevels, String::new()),
            (StateEventType::RoomEncryption, String::new()),
            (StateEventType::from(ROOM_CONTEXT_STATE_TYPE), String::new()),
            (
                StateEventType::from(calls::CALL_MEMBER_EVENT),
                "*".to_string(),
            ),
        ]
    }

    fn build_sliding_sync_body(
        conn_id: &str,
        dm_end: u32,
        group_end: u32,
        presence_ext_key: Option<&str>,
        desired_presence: PresenceState,
        subscribed_rooms: &[String],
    ) -> Value {
        let required_state = json!([
            ["m.room.create", ""],
            ["m.room.member", "$ME"],
            ["m.room.name", ""],
            ["m.room.avatar", ""],
            ["m.room.topic", ""],
            ["m.room.power_levels", ""],
            ["m.room.encryption", ""],
            [ROOM_CONTEXT_STATE_TYPE, ""],
            [calls::CALL_MEMBER_EVENT, "*"],
        ]);
        let mut extensions = serde_json::Map::new();
        extensions.insert("account_data".into(), json!({ "enabled": true }));
        extensions.insert("receipts".into(), json!({ "enabled": true }));
        extensions.insert("typing".into(), json!({ "enabled": true }));
        if let Some(key) = presence_ext_key {
            extensions.insert(key.into(), json!({ "enabled": true }));
        }
        let mut body = json!({
            "conn_id": conn_id,
            "lists": {
                "direct_messages": {
                    "ranges": [[0, dm_end]],
                    "filters": {
                        "is_dm": true,
                        "not_room_types": ["m.space"]
                    },
                    "timeline_limit": 1,
                    "required_state": required_state
                },
                "group_conversations": {
                    "ranges": [[0, group_end]],
                    "filters": {
                        "is_dm": false,
                        "not_room_types": ["m.space"]
                    },
                    "timeline_limit": 1,
                    "required_state": required_state
                }
            },
            "extensions": Value::Object(extensions)
        });
        if !subscribed_rooms.is_empty()
            && let Some(obj) = body.as_object_mut()
        {
            let mut subs = serde_json::Map::new();
            for wire_room_id in subscribed_rooms {
                subs.insert(
                    wire_room_id.clone(),
                    json!({
                        "timeline_limit": 20,
                        "required_state": required_state
                    }),
                );
            }
            obj.insert("room_subscriptions".into(), Value::Object(subs));
        }
        if let Some(obj) = body.as_object_mut() {
            match desired_presence {
                PresenceState::Online => {}
                PresenceState::Unavailable => {
                    obj.insert("set_presence".into(), Value::String("unavailable".into()));
                }
                PresenceState::Offline => {
                    obj.insert("set_presence".into(), Value::String("offline".into()));
                }
            }
        }
        body
    }

    /// Drives Simplified Sliding Sync (`MSC3575` + `MSC4559` presence when advertised) over a
    /// single HTTP long-poll connection with `TokenProvider` as the single renewal authority.
    /// On any error/reconnect, acquires the latest (or freshly rotated) bearer from
    /// `TokenProvider` and rebuilds the SDK state client so token renewal never stalls sync.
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
        let requested_required_states =
            RequestedRequiredStates::new(Self::sliding_sync_required_state(), HashMap::new());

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
            let (client, base_client) = tokio::select! {
                res = self.build_sdk_client(&active_token) => match res {
                    Ok(pair) => pair,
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

            let presence_ext_key = tokio::select! {
                key = self.detect_msc4559_presence_extension() => key,
                changed = shutdown.changed() => {
                    if changed.is_err() || *shutdown.borrow() {
                        drop(client);
                        on_status(SyncStatus::Disconnected);
                        return SlidingSyncExit::Shutdown;
                    }
                    None
                }
            };
            info!(
                client_init_ms,
                presence_ext = ?presence_ext_key,
                "sliding sync initialized"
            );

            let mut needs_token_refresh = false;
            {
                let mut pos: Option<String> = None;
                let mut pos_reset_next = false;
                let mut dm_end: u32 = SLIDING_SYNC_BATCH_SIZE - 1;
                let mut group_end: u32 = SLIDING_SYNC_BATCH_SIZE - 1;
                let mut dm_needs_grow = false;
                let mut group_needs_grow = false;
                // Per-connection incremental projection cache so each sync tick only re-projects
                // newly joined or changed rooms (`O(delta)` instead of re-querying SQLite state
                // for every room on every growing batch or live message).
                let mut projected_cache: HashMap<RoomId, Option<RoomSummary>> = HashMap::new();
                let mut last_evicted_reset_epochs: HashMap<RoomId, u64> = HashMap::new();
                let mut tick_index: u64 = 0;
                let mut interest_wake_immediate = false;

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

                    let was_initial_pos = pos.is_none();
                    let timeout_ms = if was_initial_pos
                        || dm_needs_grow
                        || group_needs_grow
                        || interest_wake_immediate
                    {
                        0
                    } else {
                        SLIDING_SYNC_POLL_TIMEOUT_MS
                    };
                    interest_wake_immediate = false;
                    let Ok(mut sync_url) = self.homeserver_url.join(SLIDING_SYNC_PATH) else {
                        warn!("invalid sliding sync URL");
                        break;
                    };
                    {
                        let mut qp = sync_url.query_pairs_mut();
                        qp.append_pair("timeout", &timeout_ms.to_string());
                        if let Some(ref cur_pos) = pos {
                            qp.append_pair("pos", cur_pos);
                        }
                    }
                    let desired_presence = *self.desired_presence.read().await;
                    // Register the wake listener BEFORE snapshotting `room_interests` so a
                    // `notify_waiters()` call arriving between reading `room_interests` and
                    // entering `tokio::select!` is never lost.
                    let interest_wake = self.sync_wake.notified();
                    tokio::pin!(interest_wake);
                    interest_wake.as_mut().enable();
                    let subscribed_rooms: Vec<String> = {
                        let guard = self
                            .room_interests
                            .read()
                            .unwrap_or_else(|e| e.into_inner());
                        let mut ids: Vec<String> = guard
                            .keys()
                            .map(|rid| self.codec.format_room(*rid))
                            .collect();
                        ids.sort();
                        ids
                    };
                    let req_body = Self::build_sliding_sync_body(
                        "alkemio-main",
                        dm_end,
                        group_end,
                        presence_ext_key,
                        desired_presence,
                        &subscribed_rooms,
                    );
                    let req_fut = self
                        .http
                        .client()
                        .post(sync_url)
                        .bearer_auth(&active_token)
                        .timeout(Duration::from_millis(
                            timeout_ms + SLIDING_SYNC_NETWORK_TIMEOUT_MS,
                        ))
                        .json(&req_body)
                        .send();

                    let http_resp = tokio::select! {
                        changed = shutdown.changed() => {
                            if changed.is_err() || *shutdown.borrow() {
                                on_status(SyncStatus::Disconnected);
                                return SlidingSyncExit::Shutdown;
                            }
                            continue;
                        }
                        _ = &mut interest_wake, if timeout_ms > 0 => {
                            interest_wake_immediate = true;
                            continue;
                        }
                        res = req_fut => match res {
                            Ok(r) => r,
                            Err(err) => {
                                warn!(error = %err, backoff_ms, "sliding sync network error; reconnecting");
                                break;
                            }
                        }
                    };

                    let status = http_resp.status();
                    let body_bytes = tokio::select! {
                        changed = shutdown.changed() => {
                            if changed.is_err() || *shutdown.borrow() {
                                on_status(SyncStatus::Disconnected);
                                return SlidingSyncExit::Shutdown;
                            }
                            continue;
                        }
                        res = http_resp.bytes() => match res {
                            Ok(b) => b,
                            Err(err) => {
                                warn!(error = %err, backoff_ms, "sliding sync body read error; reconnecting");
                                break;
                            }
                        }
                    };

                    if status == reqwest::StatusCode::UNAUTHORIZED {
                        warn!("sliding sync returned 401; refreshing token");
                        needs_token_refresh = true;
                        break;
                    }
                    if !status.is_success() {
                        let body_text = String::from_utf8_lossy(&body_bytes);
                        if status == reqwest::StatusCode::BAD_REQUEST
                            && body_text.contains("M_UNKNOWN_POS")
                        {
                            warn!("sliding sync returned M_UNKNOWN_POS; resetting position");
                            pos = None;
                            pos_reset_next = true;
                            dm_end = SLIDING_SYNC_BATCH_SIZE - 1;
                            group_end = SLIDING_SYNC_BATCH_SIZE - 1;
                            dm_needs_grow = false;
                            group_needs_grow = false;
                            continue;
                        }
                        warn!(
                            status = %status,
                            body = %body_text,
                            backoff_ms,
                            "sliding sync HTTP error; reconnecting"
                        );
                        break;
                    }

                    let raw_json: Value = match serde_json::from_slice(&body_bytes) {
                        Ok(v) => v,
                        Err(err) => {
                            warn!(error = %err, "sliding sync JSON parse failed; reconnecting");
                            break;
                        }
                    };
                    let http_res = match ::http::Response::builder()
                        .status(200)
                        .header(::http::header::CONTENT_TYPE, "application/json")
                        .body(body_bytes.to_vec())
                    {
                        Ok(r) => r,
                        Err(err) => {
                            warn!(error = %err, "sliding sync response wrapper failed");
                            break;
                        }
                    };
                    let v5_response = match matrix_sdk::ruma::api::client::sync::sync_events::v5::Response::try_from_http_response(http_res) {
                        Ok(r) => r,
                        Err(err) => {
                            warn!(error = %err, "sliding sync v5 decode failed; reconnecting");
                            break;
                        }
                    };

                    let (_presence_ext_seen, presence_updates) =
                        extract_msc4559_presence_updates(&self.codec, &raw_json);
                    let tick_counts = tracing::enabled!(tracing::Level::DEBUG).then(|| {
                        summarize_sliding_sync_tick_counts(&raw_json, presence_updates.len())
                    });
                    let pos_reset = std::mem::take(&mut pos_reset_next);
                    let initial_presence_snapshot = was_initial_pos && presence_ext_key.is_some();

                    let sync_response = {
                        let state_store_guard = base_client.state_store_lock().lock().await;
                        match base_client
                            .process_sliding_sync(
                                &v5_response,
                                &requested_required_states,
                                &state_store_guard,
                            )
                            .await
                        {
                            Ok(sr) => sr,
                            Err(err) => {
                                warn!(error = %err, "base_client process_sliding_sync failed; reconnecting");
                                break;
                            }
                        }
                    };
                    self.ingest_sync_response(&sync_response, &v5_response.extensions.receipts)
                        .await;

                    pos = Some(v5_response.pos.clone());
                    let dm_count = v5_response
                        .lists
                        .get("direct_messages")
                        .map(|l| u32::try_from(u64::from(l.count)).unwrap_or(u32::MAX))
                        .unwrap_or(0);
                    let group_count = v5_response
                        .lists
                        .get("group_conversations")
                        .map(|l| u32::try_from(u64::from(l.count)).unwrap_or(u32::MAX))
                        .unwrap_or(0);
                    if dm_count > dm_end + 1 {
                        dm_end = dm_end
                            .saturating_add(SLIDING_SYNC_BATCH_SIZE)
                            .min(dm_count - 1);
                        dm_needs_grow = true;
                    } else {
                        dm_needs_grow = false;
                    }
                    if group_count > group_end + 1 {
                        group_end = group_end
                            .saturating_add(SLIDING_SYNC_BATCH_SIZE)
                            .min(group_count - 1);
                        group_needs_grow = true;
                    } else {
                        group_needs_grow = false;
                    }

                    tick_index += 1;
                    let sync_wait_ms = wait_started.elapsed().as_millis();
                    backoff_ms = 1_000;
                    on_status(SyncStatus::Syncing);
                    let snap_started = std::time::Instant::now();
                    let summary_room_ids: Vec<RoomId> = v5_response
                        .rooms
                        .keys()
                        .filter_map(|r| self.codec.parse_room(r.as_str()).ok())
                        .collect();
                    let mut dirty_projection: HashSet<RoomId> =
                        summary_room_ids.iter().copied().collect();
                    {
                        let mut typing_dirty = self.typing_dirty_rooms.lock().await;
                        dirty_projection.extend(typing_dirty.drain());
                    }
                    {
                        let mut account_dirty = self.account_data_dirty_rooms.lock().await;
                        dirty_projection.extend(account_dirty.drain());
                    }
                    let receipt_dirty: Vec<RoomId> = {
                        let mut guard = self.receipt_dirty_rooms.lock().await;
                        guard.drain().collect()
                    };
                    dirty_projection.extend(receipt_dirty.iter().copied());
                    let mut reconcile_muted_rooms = false;
                    let muted_rooms = {
                        let incoming = self.pending_muted_rooms_account_data.lock().await.take();
                        if let Some(mut effective) = incoming {
                            {
                                let mut recent = self.recent_confirmed_mutes.lock().await;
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
                            *self.latest_muted_rooms.write().await = Some(effective.clone());
                            Some(effective)
                        } else {
                            None
                        }
                    };
                    let mut reconcile_marked_unread_rooms = Vec::new();
                    let marked_unread_updates = {
                        let mut incoming: HashMap<RoomId, bool> = {
                            let mut guard = self.pending_marked_unread_updates.lock().await;
                            std::mem::take(&mut *guard)
                        };
                        if !incoming.is_empty() {
                            {
                                let mut recent = self.recent_confirmed_marked_unread.lock().await;
                                for (rid, unread) in incoming.iter_mut() {
                                    if let Some(&(confirmed, seq)) = recent.get(rid) {
                                        if seq > pre_tick_marked_unread_seq {
                                            if *unread != confirmed {
                                                reconcile_marked_unread_rooms.push(*rid);
                                            }
                                            *unread = confirmed;
                                        } else {
                                            recent.remove(rid);
                                        }
                                    }
                                }
                            }
                            let mut latest = self.latest_marked_unread_by_room.write().await;
                            for (&rid, &unread) in &incoming {
                                latest.insert(rid, unread);
                                if let Some(Some(summary)) = projected_cache.get(&rid)
                                    && summary.is_marked_unread != unread
                                {
                                    dirty_projection.insert(rid);
                                }
                            }
                        }
                        incoming
                    };
                    // If a room was reset while the Sliding Sync poll was in flight,
                    // clear BOTH `latest_preview_by_room` and `projected_cache` BEFORE
                    // projecting so no deleted preview can leak into this tick or the next.
                    {
                        let cur_epochs = self.room_reset_epochs.read().await;
                        let mut previews = self.latest_preview_by_room.write().await;
                        for (&rid, &cur) in cur_epochs.iter() {
                            if pre_tick_reset_epochs.get(&rid).copied().unwrap_or(0) != cur {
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
                    let joined_set: HashSet<RoomId> = rooms.iter().map(|r| r.id).collect();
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
                            let mut ids: Vec<MessageId> =
                                entries.iter().map(|(_, msg_id, _)| *msg_id).collect();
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
                    let changed_ids: Vec<RoomId> = summary_room_ids
                        .iter()
                        .copied()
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
                        let mut guard = self.pending_redacted_reactions.lock().await;
                        guard
                            .drain(..)
                            .filter(|(rid, _)| joined_set.contains(rid))
                            .collect()
                    };
                    let observed_reactions: Vec<ObservedReactionSender> = {
                        let mut guard = self.pending_observed_reactions.lock().await;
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
                        let mut previews = self.latest_preview_by_room.write().await;
                        for (&rid, &cur) in cur_epochs.iter() {
                            if last_evicted_reset_epochs.get(&rid).copied().unwrap_or(0) != cur {
                                previews.remove(&rid);
                                projected_cache.remove(&rid);
                                last_evicted_reset_epochs.insert(rid, cur);
                            }
                        }
                    }
                    if let Some(tick_counts) = tick_counts {
                        debug!(
                            tick = tick_index,
                            requested_timeout_ms = timeout_ms,
                            pos_reset,
                            sync_wait_ms,
                            snapshot_ms,
                            list_ops = tick_counts.list_ops,
                            rooms = tick_counts.rooms,
                            timeline_events = tick_counts.timeline_events,
                            state_events = tick_counts.state_events,
                            notif_rooms = tick_counts.notif_rooms,
                            receipts_rooms = tick_counts.receipts_rooms,
                            typing_rooms = tick_counts.typing_rooms,
                            acct_global = tick_counts.acct_global,
                            acct_rooms = tick_counts.acct_rooms,
                            presence_users = tick_counts.presence_users,
                            empty_delta = tick_counts.empty_delta,
                            sdk_rooms = sdk_rooms_count,
                            summary_rooms = summary_room_ids.len(),
                            conversations = rooms.len(),
                            changed_conversations = changed_ids.len(),
                            "sliding sync tick processed"
                        );
                    }
                    let chat_folders_account_data =
                        { self.pending_chat_folders_account_data.lock().await.take() };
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
                        presence_updates,
                        initial_presence_snapshot,
                    })
                    .await;
                    if *shutdown.borrow() {
                        on_status(SyncStatus::Disconnected);
                        return SlidingSyncExit::Shutdown;
                    }
                }
            }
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

        let interest_dirty: HashSet<RoomId> = {
            let mut guard = self
                .room_interest_dirty
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            std::mem::take(&mut *guard)
        };

        for room in all_sdk_rooms {
            if room.state() != RoomState::Joined || room.is_space() {
                continue;
            }
            let Ok(id) = self.codec.parse_room(room.room_id().as_str()) else {
                continue;
            };
            live_joined.insert(id);
            if !cache.contains_key(&id) || dirty_rooms.contains(&id) || interest_dirty.contains(&id)
            {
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

        let active_interests: HashSet<RoomId> = {
            let guard = self
                .room_interests
                .read()
                .unwrap_or_else(|e| e.into_inner());
            guard.keys().copied().collect()
        };

        let mut out: Vec<RoomSummary> = cache
            .values()
            .filter_map(|opt| opt.as_ref())
            .filter(|summary| {
                include_non_conversations
                    || summary.kind.is_conversation()
                    || active_interests.contains(&summary.id)
            })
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

        let interested_kind = self
            .room_interests
            .read()
            .unwrap_or_else(|e| e.into_inner())
            .get(&id)
            .map(|(kind, _)| *kind);

        let kind = if let Some(kind) = interested_kind {
            kind
        } else if has_room_context {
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
        include_read_receipt: bool,
    ) -> DomainResult<()> {
        self.messaging()
            .set_read_markers_with_privacy(
                room_id,
                event_id,
                include_read_receipt.then_some(event_id),
                private,
            )
            .await
    }

    pub async fn fetch_fully_read(&self, room_id: RoomId) -> DomainResult<Option<MessageId>> {
        self.messaging().fetch_fully_read(room_id).await
    }

    pub async fn get_presence(&self, actor_id: ActorId) -> DomainResult<Option<PresenceState>> {
        self.messaging().get_presence(actor_id).await
    }

    pub async fn set_presence(
        &self,
        presence: PresenceState,
        status_msg: Option<&str>,
    ) -> DomainResult<()> {
        self.messaging().set_presence(presence, status_msg).await?;
        *self.desired_presence.write().await = presence;
        Ok(())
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

    /// Returns the room's current VC conversation reset epoch.
    pub async fn room_reset_epoch(&self, room_id: RoomId) -> u64 {
        self.room_reset_epochs
            .read()
            .await
            .get(&room_id)
            .copied()
            .unwrap_or(0)
    }

    /// Synchronizes the in-memory Sliding Sync preview cache with a server-confirmed
    /// reconciled/history latest message so subsequent metadata-only ticks (such as
    /// cross-device `m.fully_read` / receipt projections) never re-emit an older preview.
    /// Fenced by `expected_reset_epoch` so a concurrent VC reset can never be undone.
    ///
    /// Lock order MUST stay `room_reset_epochs` -> `latest_preview_by_room` to match the
    /// Sliding Sync eviction blocks and prevent any lock-order inversion with `mark_room_reset`.
    pub async fn sync_reconciled_preview(
        &self,
        room_id: RoomId,
        expected_reset_epoch: u64,
        id: MessageId,
        preview: Option<String>,
        ts_ms: i64,
    ) {
        let epochs = self.room_reset_epochs.read().await;
        if epochs.get(&room_id).copied().unwrap_or(0) != expected_reset_epoch {
            return;
        }
        let mut guard = self.latest_preview_by_room.write().await;
        apply_reconciled_preview(&mut guard, room_id, id, preview, ts_ms);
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

fn apply_reconciled_preview(
    previews: &mut HashMap<RoomId, LatestPreview>,
    room_id: RoomId,
    id: MessageId,
    preview: Option<String>,
    ts_ms: i64,
) {
    let should_update = previews.get(&room_id).is_none_or(|cur| {
        ts_ms > cur.ts_ms || (ts_ms == cur.ts_ms && id.0 >= cur.id.0) || cur.id == id
    });
    if !should_update {
        return;
    }
    match preview {
        Some(text) => {
            previews.insert(
                room_id,
                LatestPreview {
                    id,
                    preview: text,
                    ts_ms,
                },
            );
        }
        None => {
            previews.remove(&room_id);
        }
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
    use super::{
        MSC4559_UNSTABLE_EXTENSION, MatrixAdapter, SlidingSyncTickCounts, sanitize_mxc_uri,
        summarize_sliding_sync_tick_counts,
    };
    use alkemio_domain::PresenceState;

    #[test]
    fn summarize_sliding_sync_tick_counts_reports_empty_and_populated_deltas() {
        let empty = serde_json::json!({
            "pos": "p1",
            "lists": { "direct_messages": { "count": 2, "ops": [] } },
            "rooms": {},
            "extensions": {}
        });
        assert_eq!(
            summarize_sliding_sync_tick_counts(&empty, 0),
            SlidingSyncTickCounts {
                list_ops: 0,
                rooms: 0,
                timeline_events: 0,
                state_events: 0,
                notif_rooms: 0,
                receipts_rooms: 0,
                typing_rooms: 0,
                acct_global: 0,
                acct_rooms: 0,
                presence_users: 0,
                empty_delta: true,
            }
        );

        let populated = serde_json::json!({
            "pos": "p2",
            "lists": {
                "direct_messages": { "count": 2, "ops": [{ "op": "SYNC", "range": [0, 1], "room_ids": ["!a:x"] }] },
                "group_conversations": { "count": 1, "ops": [] }
            },
            "rooms": {
                "!a:x": {
                    "timeline": [{ "type": "m.room.message" }, { "type": "m.room.message" }],
                    "required_state": [{ "type": "m.room.name" }],
                    "notification_count": 1
                },
                "!b:x": {
                    "timeline": [],
                    "required_state": []
                }
            },
            "extensions": {
                "receipts": { "rooms": { "!a:x": {} } },
                "typing": { "rooms": { "!a:x": {}, "!b:x": {} } },
                "account_data": {
                    "global": [{ "type": "m.push_rules" }],
                    "rooms": { "!a:x": [{ "type": "m.fully_read" }] }
                }
            }
        });
        assert_eq!(
            summarize_sliding_sync_tick_counts(&populated, 3),
            SlidingSyncTickCounts {
                list_ops: 1,
                rooms: 2,
                timeline_events: 2,
                state_events: 1,
                notif_rooms: 1,
                receipts_rooms: 1,
                typing_rooms: 2,
                acct_global: 1,
                acct_rooms: 1,
                presence_users: 3,
                empty_delta: false,
            }
        );
    }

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

    #[test]
    fn build_sliding_sync_body_encodes_sticky_set_presence_and_msc4559_extension() {
        let online = MatrixAdapter::build_sliding_sync_body(
            "alkemio-main",
            19,
            19,
            Some(MSC4559_UNSTABLE_EXTENSION),
            PresenceState::Online,
            &[],
        );
        assert!(online.get("set_presence").is_none());
        assert!(online.get("room_subscriptions").is_none());
        assert_eq!(
            online["extensions"][MSC4559_UNSTABLE_EXTENSION]["enabled"],
            serde_json::json!(true)
        );

        let away = MatrixAdapter::build_sliding_sync_body(
            "alkemio-main",
            19,
            19,
            None,
            PresenceState::Unavailable,
            &["!00000000-0000-0000-0000-000000000001:alkem.io".to_string()],
        );
        assert_eq!(away["set_presence"], serde_json::json!("unavailable"));
        assert!(away["extensions"].get(MSC4559_UNSTABLE_EXTENSION).is_none());
        assert_eq!(
            away["room_subscriptions"]["!00000000-0000-0000-0000-000000000001:alkem.io"]["timeline_limit"],
            serde_json::json!(20)
        );

        let offline = MatrixAdapter::build_sliding_sync_body(
            "alkemio-main",
            19,
            19,
            Some(MSC4559_UNSTABLE_EXTENSION),
            PresenceState::Offline,
            &[],
        );
        assert_eq!(offline["set_presence"], serde_json::json!("offline"));
    }

    #[test]
    fn apply_reconciled_preview_advances_monotonically_and_clears_redacted_latest() {
        let mut previews = std::collections::HashMap::new();
        let room_id = super::RoomId(uuid::Uuid::new_v4());
        let m1 = super::MessageId(uuid::Uuid::new_v4());
        let m2 = super::MessageId(uuid::Uuid::new_v4());

        super::apply_reconciled_preview(&mut previews, room_id, m1, Some("Old M1".into()), 1_000);
        assert_eq!(previews[&room_id].id, m1);

        // Newer reconciled message M2 replaces M1.
        super::apply_reconciled_preview(&mut previews, room_id, m2, Some("New M2".into()), 2_000);
        assert_eq!(previews[&room_id].id, m2);
        assert_eq!(previews[&room_id].preview, "New M2");

        // Older M1 cannot regress M2.
        super::apply_reconciled_preview(&mut previews, room_id, m1, Some("Stale M1".into()), 1_000);
        assert_eq!(previews[&room_id].id, m2);

        // Redacted M2 (`preview = None`) evicts the stale cached preview cleanly.
        super::apply_reconciled_preview(&mut previews, room_id, m2, None, 2_000);
        assert!(!previews.contains_key(&room_id));
    }
}
