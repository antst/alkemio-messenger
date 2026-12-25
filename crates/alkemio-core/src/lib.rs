mod board;
mod board_image_id;
pub use board::WhiteboardSession;
mod collab;
mod spaces;
pub use collab::MemoSession;

use std::collections::{HashMap, HashSet, VecDeque};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex as StdMutex, RwLock as StdRwLock};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use sha2::{Digest, Sha256};

use alkemio_auth::{
    AuthMetadata, AuthorizationRequest, LogoutTokenProvider, OidcClient, OidcConfig,
    ReplaceSessionError, SecureStore, StaticTokenProvider, TokenEndpointError, TokenManager,
    TokenProvider,
};
use alkemio_domain::{
    AccountPrivacySettings, ActorId, ActorKind, ActorProfile, AgentKind, AlkemioNotificationItem,
    AlkemioNotificationsPage, AppPreferences, AuthSession, BadgeSummary, ChatFilter, ChatFolder,
    ChatFolderId, ChatFolderSummary, DeviceId, DomainError, DomainResult, Draft, HierarchyNode,
    HierarchyScope, IncomingCall, LiveKitJoinCredentials, MATRIX_CHAT_FOLDERS_ACCOUNT_DATA_TYPE,
    MatrixIdCodec, MediaAttachment, MediaVariant, MentionRangeTarget, MentionSpan, Mentions,
    MessageBody, MessageContent, MessageId, MessageReader, NotificationDocumentTarget,
    ObservedActorProfile, ObservedReactionSender, OutboxItem, OutboxPayload, OutboxState,
    PresenceState, PreservedLinkSpan, PushSubscriptionInfo, PushTransport, QuickSwitcherItem,
    ReactionSender, RoomId, RoomKind, RoomMember, RoomMemberRole, RoomSummary, SearchResults,
    SendState, SharedContentCounts, SharedContentItem, SharedContentKind, SyncStatus, TimelineItem,
    TimelinePage, UpdateActorProfileInput, UrlPreview, UserDirectoryEntry, ViewerProfile,
    compute_avatar_color_index, compute_avatar_monogram, compute_effective_badge_count,
    format_message_markdown, format_message_markdown_with_mention_ranges,
    rank_quick_switcher_items,
};

mod url_preview;
use alkemio_graphql::AlkemioGraphqlClient;
use alkemio_matrix::{MatrixAdapter, SendMediaRequest, fetch_whoami};
use alkemio_store::{
    EditRefreshCommitOutcome, FullyReadRecheckCommitOutcome, LocalEditOutcome, LocalStore,
    OutboxDraftClear, PendingEditRefresh, ReceiptTargetLookup, ReconcileCommitOutcome,
    StoredFolderDefinition,
};
use futures_util::stream::{self, StreamExt};
use tokio::sync::{Mutex, Notify, OwnedMutexGuard, RwLock, broadcast, oneshot, watch};
use tokio::task::{JoinHandle, JoinSet};
use tracing::{debug, info, warn};
use url::Url;
use uuid::Uuid;

const DEFAULT_MEDIA_CACHE_BYTES: u64 = 512 * 1024 * 1024; // 512 MiB
const CALL_HEARTBEAT_INTERVAL: Duration = Duration::from_secs(5);
const RECONCILE_PAGE_LIMIT: u32 = 50;
const CONCURRENT_RECONCILE_ROOMS: usize = 4;
/// Bounded transient retry schedule for idempotent (`txn_id`) outbox sends (~11s total window),
/// covering brief Core readiness drops / rolling restarts (ADR-0011) without hanging indefinitely.
const DEFAULT_OUTBOX_RETRY_BACKOFFS_MS: &[u64] = &[500, 1_500, 3_000, 6_000];
const ALKEMIO_USER_AGENT: &str = concat!(
    "AlkemioMessenger/",
    env!("CARGO_PKG_VERSION"),
    " (+https://alkem.io)"
);

/// Granular reactive events pushed from `MessengerEngine` to native UI shells.
#[derive(Debug, Clone)]
pub enum CoreEvent {
    SessionChanged {
        authenticated: bool,
    },
    SyncStatusChanged(SyncStatus),
    RoomsUpdated(Vec<RoomSummary>),
    ChatFoldersChanged,
    PresenceUpdated,
    DocumentChanged {
        session_id: Uuid,
    },
    AppPreferencesChanged(AppPreferences),
    TimelineUpdated {
        room_id: RoomId,
    },
    PeerReadsUpdated {
        room_id: RoomId,
    },
    OutboxUpdated {
        room_id: RoomId,
    },
    HierarchyUpdated(Vec<HierarchyNode>),
    CallStateChanged {
        room_id: RoomId,
        active: bool,
    },
    IncomingCall(IncomingCall),
    CallDeclined {
        room_id: RoomId,
        decliner_id: ActorId,
        notification_event_id: Option<MessageId>,
        call_id: String,
    },
    MediaTransferProgress {
        transfer_id: String,
        room_id: Option<RoomId>,
        mxc_uri: Option<String>,
        is_upload: bool,
        bytes_transferred: u64,
        total_bytes: Option<u64>,
        done: bool,
    },
    SpaceLiveUpdate(Box<alkemio_domain::SpaceLiveEvent>),
    Error {
        message: String,
    },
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
    /// When set (`rev >= 1`), atomically deletes ONLY that exact persisted `draft_rev` from
    /// `drafts` or `thread_drafts` inside the same SQLite transaction as the outbox/echo insert,
    /// preserving any newer concurrent draft edit (even with identical text) and leaving
    /// forwarding destinations untouched when `None`.
    pub clear_draft_rev: Option<u64>,
    /// Optional caller-captured `rooms.membership_gen` (from [`MessengerEngine::room_membership_gen`])
    /// to fence an entire multi-file batch against a room reset/departure between files. When
    /// `None`, `enqueue_media_message` captures the room's current generation at admission.
    pub expected_membership_gen: Option<i64>,
}

enum MediaStageSource {
    Path(String),
    OpenedFile(std::fs::File),
    Bytes(Vec<u8>),
}

#[derive(Debug, Clone)]
pub struct EngineConfig {
    pub homeserver_url: Url,
    pub graphql_url: Url,
    pub server_name: String,
    pub data_dir: PathBuf,
    pub oidc: OidcConfig,
    pub media_cache_max_bytes: u64,
    pub call_heartbeat_interval: Duration,
    /// Backoff delays (ms) for automatic idempotent `txn_id` outbox retries on transient
    /// `Unavailable` (502/503/504), `Network`, or `RateLimited` (429) responses.
    pub outbox_retry_backoffs_ms: Vec<u64>,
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
            call_heartbeat_interval: CALL_HEARTBEAT_INTERVAL,
            outbox_retry_backoffs_ms: DEFAULT_OUTBOX_RETRY_BACKOFFS_MS.to_vec(),
        }
    }
}

fn build_core_http_client() -> DomainResult<reqwest::Client> {
    reqwest::Client::builder()
        .user_agent(ALKEMIO_USER_AGENT)
        .connect_timeout(Duration::from_secs(10))
        .build()
        .map_err(|e| DomainError::InvalidConfig(format!("build http client: {e}")))
}

fn canonical_actor_kind(profile: &ActorProfile) -> &str {
    match (&profile.kind, profile.agent_kind) {
        (ActorKind::Agent, Some(AgentKind::Vc)) => "virtual_contributor",
        (ActorKind::Agent, _) => "agent",
        (ActorKind::User, _) => "user",
        (ActorKind::Organization, _) => "organization",
        (ActorKind::Generic(raw), _) if raw.eq_ignore_ascii_case("virtual_contributor") => {
            "virtual_contributor"
        }
        (ActorKind::Generic(raw), _) => raw.as_str(),
    }
}

/// Resolves unknown GraphQL `actor_kind` values in the background (deduplicated per session
/// and cancelable by session switch or shutdown) so DM rooms, group member lists, and group
/// timelines learn which actors are human vs. AI virtual contributors without blocking sync
/// or flashing premature offline dots on cold start.
fn spawn_actor_kind_resolution(
    rt: Arc<ActiveRuntime>,
    events: CoreEventBus,
    mut shutdown_rx: watch::Receiver<bool>,
    actor_ids: Vec<ActorId>,
    affected_rooms: Vec<RoomId>,
) {
    if actor_ids.is_empty() || *rt.cancel_tx.borrow() || *shutdown_rx.borrow() {
        return;
    }
    let mut unique = Vec::with_capacity(actor_ids.len());
    let mut seen = HashSet::with_capacity(actor_ids.len());
    for id in actor_ids {
        if seen.insert(id) {
            unique.push(id);
        }
    }
    let known = rt.store.get_actor_kinds(&unique).unwrap_or_default();
    let missing: Vec<ActorId> = {
        let unresolvable = rt
            .unresolvable_actor_kinds
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        let mut inflight = rt
            .in_flight_actor_kinds
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        let mut out = Vec::new();
        for id in unique {
            if !known.contains_key(&id) && !unresolvable.contains(&id) && inflight.insert(id) {
                out.push(id);
            }
        }
        out
    };
    if missing.is_empty() {
        return;
    }

    tokio::spawn(async move {
        let mut rt_cancel = rt.cancel_tx.subscribe();
        let res = tokio::select! {
            res = rt.graphql.resolve_actor_kinds(&missing) => Some(res),
            _ = rt_cancel.wait_for(|&c| c) => None,
            _ = shutdown_rx.wait_for(|&c| c) => None,
        };
        {
            let mut inflight = rt
                .in_flight_actor_kinds
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            for id in &missing {
                inflight.remove(id);
            }
        }
        let Some(Ok(resolved)) = res else {
            return;
        };
        if !*rt_cancel.borrow() && !*shutdown_rx.borrow() {
            let mut unresolvable = rt
                .unresolvable_actor_kinds
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            for &id in &missing {
                if !resolved.contains_key(&id) {
                    unresolvable.insert(id);
                }
            }
        }
        if resolved.is_empty() || *rt_cancel.borrow() || *shutdown_rx.borrow() {
            return;
        }
        if rt.store.upsert_actor_kinds(&resolved).unwrap_or(false)
            && !*rt_cancel.borrow()
            && !*shutdown_rx.borrow()
        {
            if let Ok((reset_epoch, cached)) =
                rt.store.list_conversations_fenced(&ChatFilter::All, false)
            {
                let _ =
                    events.send_rooms_snapshot(rt.session_epoch, &rt.store, reset_epoch, cached);
            }
            let _ = events.send_for_session(rt.session_epoch, CoreEvent::PresenceUpdated);
            for room_id in affected_rooms {
                let _ = events
                    .send_for_session(rt.session_epoch, CoreEvent::TimelineUpdated { room_id });
            }
        }
    });
}

/// Canonical deployment identity key (`homeserver_url\0graphql_url\0server_name`)
/// binding account storage and automatic legacy migration to the exact target deployment.
pub fn deployment_key(homeserver_url: &Url, graphql_url: &Url, server_name: &str) -> String {
    format!(
        "{}\0{}\0{}",
        homeserver_url.as_str(),
        graphql_url.as_str(),
        server_name
    )
}

/// Computes the server- and actor-namespaced local storage directory so two deployments
/// (e.g. staging vs production or a cloned server) that share an `ActorId` UUID never share
/// SQLite cache, outbox, staged attachments, or Matrix sync state.
pub fn account_storage_dir(
    data_dir: &Path,
    homeserver_url: &Url,
    graphql_url: &Url,
    server_name: &str,
    actor_id: ActorId,
) -> PathBuf {
    let key = deployment_key(homeserver_url, graphql_url, server_name);
    let mut hasher = Sha256::new();
    hasher.update(key.as_bytes());
    let digest = hasher.finalize();
    let mut server_key = String::with_capacity(32);
    for b in &digest[..16] {
        use std::fmt::Write as _;
        let _ = write!(&mut server_key, "{b:02x}");
    }
    data_dir
        .join("accounts")
        .join(server_key)
        .join(actor_id.0.to_string())
}

type UrlPreviewWatchRx = watch::Receiver<Option<Option<UrlPreview>>>;
type InflightUrlPreviews = Arc<StdMutex<HashMap<String, UrlPreviewWatchRx>>>;
type ActiveTransfers = Arc<StdMutex<HashMap<String, Vec<(u64, watch::Sender<bool>)>>>>;

struct TransferCancelGuard {
    map: ActiveTransfers,
    keys: Vec<String>,
    attempt: u64,
    tx: watch::Sender<bool>,
}

impl TransferCancelGuard {
    /// Atomically verifies under `self.map`'s mutex that no cancellation was signalled AND removes
    /// all keys from `self.map` before releasing the lock. Returns `true` iff this transfer
    /// cleanly entered the irreversible phase (so any concurrent or subsequent
    /// `cancel_media_transfer` sees no registration and returns `Ok(false)`), or `false` if a
    /// cancellation already won the lock and returned `Ok(true)`.
    fn try_commit_irreversible(&mut self) -> bool {
        let mut guard = self.map.lock().unwrap_or_else(|e| e.into_inner());
        let was_cancelled = *self.tx.borrow();
        for key in &self.keys {
            if let Some(entries) = guard.get_mut(key) {
                entries.retain(|(att, _)| *att != self.attempt);
                if entries.is_empty() {
                    guard.remove(key);
                }
            }
        }
        self.keys.clear();
        !was_cancelled
    }
}

impl Drop for TransferCancelGuard {
    fn drop(&mut self) {
        if self.keys.is_empty() {
            return;
        }
        if let Ok(mut guard) = self.map.lock() {
            for key in &self.keys {
                if let Some(entries) = guard.get_mut(key) {
                    entries.retain(|(att, _)| *att != self.attempt);
                    if entries.is_empty() {
                        guard.remove(key);
                    }
                }
            }
        }
    }
}

fn register_media_transfer(
    rt: &ActiveRuntime,
    keys: Vec<String>,
) -> (watch::Receiver<bool>, TransferCancelGuard) {
    let attempt = rt.next_transfer_attempt.fetch_add(1, Ordering::Relaxed);
    let (tx, rx) = watch::channel(false);
    let mut guard = rt
        .active_transfers
        .lock()
        .unwrap_or_else(|e| e.into_inner());
    for key in &keys {
        guard
            .entry(key.clone())
            .or_default()
            .push((attempt, tx.clone()));
    }
    (
        rx,
        TransferCancelGuard {
            map: rt.active_transfers.clone(),
            keys,
            attempt,
            tx,
        },
    )
}

struct ProgressDoneGuard {
    events: CoreEventBus,
    session_epoch: u64,
    transfer_id: String,
    room_id: Option<RoomId>,
    mxc_uri: Option<String>,
    is_upload: bool,
    last_bytes: Arc<AtomicU64>,
    last_total: Arc<AtomicU64>,
    armed: bool,
}

impl ProgressDoneGuard {
    fn new(
        events: CoreEventBus,
        session_epoch: u64,
        transfer_id: String,
        room_id: Option<RoomId>,
        mxc_uri: Option<String>,
        is_upload: bool,
        total_bytes: Option<u64>,
    ) -> Self {
        Self {
            events,
            session_epoch,
            transfer_id,
            room_id,
            mxc_uri,
            is_upload,
            last_bytes: Arc::new(AtomicU64::new(0)),
            last_total: Arc::new(AtomicU64::new(total_bytes.unwrap_or(u64::MAX))),
            armed: true,
        }
    }

    fn finish(mut self, bytes_transferred: u64, total_bytes: Option<u64>) {
        self.armed = false;
        let _ = self.events.send_for_session(
            self.session_epoch,
            CoreEvent::MediaTransferProgress {
                transfer_id: self.transfer_id.clone(),
                room_id: self.room_id,
                mxc_uri: self.mxc_uri.clone(),
                is_upload: self.is_upload,
                bytes_transferred,
                total_bytes,
                done: true,
            },
        );
    }
}

impl Drop for ProgressDoneGuard {
    fn drop(&mut self) {
        if self.armed {
            let total_raw = self.last_total.load(Ordering::Relaxed);
            let total_bytes = (total_raw != u64::MAX).then_some(total_raw);
            let _ = self.events.send_for_session(
                self.session_epoch,
                CoreEvent::MediaTransferProgress {
                    transfer_id: self.transfer_id.clone(),
                    room_id: self.room_id,
                    mxc_uri: self.mxc_uri.clone(),
                    is_upload: self.is_upload,
                    bytes_transferred: self.last_bytes.load(Ordering::Relaxed),
                    total_bytes,
                    done: true,
                },
            );
        }
    }
}

#[derive(Debug, Default)]
struct RoomResetCounters {
    active_count: AtomicUsize,
    seq: AtomicU64,
}

#[derive(Clone, Debug)]
struct RoomResetFence {
    counters: Arc<RoomResetCounters>,
    expected_seq: u64,
    require_idle: bool,
}

#[derive(Clone, Debug)]
struct EventFence {
    lifecycle_seq: Option<u64>,
    session_epoch: Option<u64>,
    store_reset_epoch: Option<(Arc<AtomicU64>, u64)>,
    room_reset: Option<RoomResetFence>,
    allow_after_shutdown: bool,
}

impl EventFence {
    fn is_valid(
        &self,
        shut_down: &AtomicBool,
        active_session_epoch: &AtomicU64,
        current_lifecycle_seq: &AtomicU64,
    ) -> bool {
        if !self.allow_after_shutdown && shut_down.load(Ordering::SeqCst) {
            return false;
        }
        if let Some(expected_lc) = self.lifecycle_seq
            && current_lifecycle_seq.load(Ordering::SeqCst) != expected_lc
        {
            return false;
        }
        if let Some(expected_epoch) = self.session_epoch
            && active_session_epoch.load(Ordering::SeqCst) != expected_epoch
        {
            return false;
        }
        if let Some((ref store_epoch, expected_store_epoch)) = self.store_reset_epoch
            && store_epoch.load(Ordering::SeqCst) != expected_store_epoch
        {
            return false;
        }
        if let Some(ref rf) = self.room_reset {
            let seq1 = rf.counters.seq.load(Ordering::SeqCst);
            if seq1 != rf.expected_seq {
                return false;
            }
            if rf.require_idle && rf.counters.active_count.load(Ordering::SeqCst) != 0 {
                return false;
            }
            if rf.counters.seq.load(Ordering::SeqCst) != rf.expected_seq {
                return false;
            }
        }
        true
    }
}

#[derive(Clone, Debug)]
struct StampedCoreEvent {
    event: CoreEvent,
    fence: EventFence,
}

struct BroadcastSlot {
    seq: u64,
    event: StampedCoreEvent,
}

#[derive(Default)]
struct SubscriberWakeState {
    waker: Option<std::task::Waker>,
    pending: bool,
    dropped: bool,
    registered: bool,
}

struct SubscriberSlot {
    state: StdMutex<SubscriberWakeState>,
    cvar: std::sync::Condvar,
}

impl SubscriberSlot {
    /// Creates a subscriber slot backed by its own dedicated 1:1 OS wake thread.
    ///
    /// Every admitted async subscriber owns an independent OS wake thread so a slow or stalled
    /// `Waker::wake()` callback can NEVER stall a publisher, Tokio's blocking pool, Tokio runtime
    /// teardown, or any other subscriber. If the OS refuses to create the thread, subscription
    /// fails explicitly instead of falling back to a publisher thread or shared wake queue.
    fn try_spawn(#[cfg(test)] fail_spawn: bool) -> DomainResult<Arc<Self>> {
        #[cfg(test)]
        if fail_spawn {
            return Err(DomainError::Storage(
                "spawn event subscriber wake thread: simulated OS thread limit".into(),
            ));
        }
        let slot = Arc::new(Self {
            state: StdMutex::new(SubscriberWakeState::default()),
            cvar: std::sync::Condvar::new(),
        });
        let slot_bg = Arc::clone(&slot);
        std::thread::Builder::new()
            .name("alkemio-ev-wake".into())
            .stack_size(256 * 1024)
            .spawn(move || {
                loop {
                    let waker = {
                        let mut state = slot_bg.state.lock().unwrap_or_else(|e| e.into_inner());
                        while !state.dropped && (!state.pending || state.waker.is_none()) {
                            state = slot_bg.cvar.wait(state).unwrap_or_else(|e| e.into_inner());
                        }
                        if state.dropped {
                            return;
                        }
                        state.pending = false;
                        state.waker.take()
                    };
                    if let Some(w) = waker {
                        w.wake();
                    }
                }
            })
            .map_err(|e| {
                DomainError::Storage(format!("spawn event subscriber wake thread: {e}"))
            })?;
        Ok(slot)
    }
}

/// Notifies every registered subscriber slot independently after `BusInner` is unlocked:
/// signals each subscriber's own dedicated 1:1 OS wake thread via `Condvar::notify_one()`, so
/// `Waker::wake()` NEVER executes on a publisher thread, NEVER touches Tokio's blocking pool,
/// NEVER blocks other subscribers, and NEVER delays Tokio runtime drop after `force_shutdown`.
fn notify_subscribers(subscribers: Vec<Arc<SubscriberSlot>>) {
    for slot in subscribers {
        let mut state = slot.state.lock().unwrap_or_else(|e| e.into_inner());
        if state.dropped || state.waker.is_none() {
            continue;
        }
        state.pending = true;
        slot.cvar.notify_one();
    }
}

struct BusInner {
    capacity: usize,
    next_seq: u64,
    ring: VecDeque<BroadcastSlot>,
    subscribers: Vec<std::sync::Weak<SubscriberSlot>>,
    closed: bool,
}

struct BusSendersGuard {
    inner: Arc<StdMutex<BusInner>>,
}

impl Drop for BusSendersGuard {
    fn drop(&mut self) {
        let subscribers = {
            let mut inner = self.inner.lock().unwrap_or_else(|e| e.into_inner());
            inner.closed = true;
            inner
                .subscribers
                .iter()
                .filter_map(std::sync::Weak::upgrade)
                .collect::<Vec<_>>()
        };
        notify_subscribers(subscribers);
    }
}

/// Lock-free-wake fenced event bus backing [`MessengerEngine::try_subscribe`] / [`MessengerEngine::subscribe`].
///
/// Producers NEVER hold `lifecycle_lock`, `runtime`, `room_reset_state`, or the bus mutex while
/// waking subscribers, and `Waker::wake()` NEVER runs on a publisher thread or shared dispatcher
/// (every admitted subscriber owns its own dedicated 1:1 OS wake thread). [`CoreEventReceiver`]
/// enforces atomic lifecycle, session, cross-room store-reset, per-room reset, and shutdown
/// fences on delivery so stale snapshots are never observed.
#[derive(Clone)]
struct CoreEventBus {
    inner: Arc<StdMutex<BusInner>>,
    _senders_guard: Arc<BusSendersGuard>,
    shut_down: Arc<AtomicBool>,
    active_session_epoch: Arc<AtomicU64>,
    lifecycle_seq: Arc<AtomicU64>,
    #[cfg(test)]
    fail_spawn: Arc<AtomicBool>,
}

impl CoreEventBus {
    fn new(
        capacity: usize,
        shut_down: Arc<AtomicBool>,
        active_session_epoch: Arc<AtomicU64>,
        lifecycle_seq: Arc<AtomicU64>,
    ) -> Self {
        let inner = Arc::new(StdMutex::new(BusInner {
            capacity: capacity.max(1),
            next_seq: 0,
            ring: VecDeque::with_capacity(capacity.max(1)),
            subscribers: Vec::new(),
            closed: false,
        }));
        let senders_guard = Arc::new(BusSendersGuard {
            inner: inner.clone(),
        });
        Self {
            inner,
            _senders_guard: senders_guard,
            shut_down,
            active_session_epoch,
            lifecycle_seq,
            #[cfg(test)]
            fail_spawn: Arc::new(AtomicBool::new(false)),
        }
    }

    fn send_lifecycle_event(
        &self,
        lifecycle_seq: u64,
        session_epoch: u64,
        event: CoreEvent,
    ) -> usize {
        self.send_fenced(
            event,
            EventFence {
                lifecycle_seq: Some(lifecycle_seq),
                session_epoch: Some(session_epoch),
                store_reset_epoch: None,
                room_reset: None,
                allow_after_shutdown: false,
            },
        )
    }

    fn send_for_session(&self, session_epoch: u64, event: CoreEvent) -> usize {
        self.send_fenced(
            event,
            EventFence {
                lifecycle_seq: None,
                session_epoch: Some(session_epoch),
                store_reset_epoch: None,
                room_reset: None,
                allow_after_shutdown: false,
            },
        )
    }

    fn send_rooms_snapshot(
        &self,
        session_epoch: u64,
        store: &LocalStore,
        reset_epoch: u64,
        rooms: Vec<RoomSummary>,
    ) -> usize {
        self.send_fenced(
            CoreEvent::RoomsUpdated(rooms),
            EventFence {
                lifecycle_seq: None,
                session_epoch: Some(session_epoch),
                store_reset_epoch: Some((store.room_reset_epoch_handle(), reset_epoch)),
                room_reset: None,
                allow_after_shutdown: false,
            },
        )
    }

    fn send_rooms_snapshot_with_room_reset(
        &self,
        session_epoch: u64,
        store: &LocalStore,
        reset_epoch: u64,
        room_reset: RoomResetFence,
        rooms: Vec<RoomSummary>,
    ) -> usize {
        self.send_fenced(
            CoreEvent::RoomsUpdated(rooms),
            EventFence {
                lifecycle_seq: None,
                session_epoch: Some(session_epoch),
                store_reset_epoch: Some((store.room_reset_epoch_handle(), reset_epoch)),
                room_reset: Some(room_reset),
                allow_after_shutdown: false,
            },
        )
    }

    fn send_room_reset_fenced(
        &self,
        session_epoch: u64,
        room_reset: RoomResetFence,
        event: CoreEvent,
    ) -> usize {
        self.send_fenced(
            event,
            EventFence {
                lifecycle_seq: None,
                session_epoch: Some(session_epoch),
                store_reset_epoch: None,
                room_reset: Some(room_reset),
                allow_after_shutdown: false,
            },
        )
    }

    fn send_fenced(&self, event: CoreEvent, fence: EventFence) -> usize {
        if !fence.is_valid(
            &self.shut_down,
            &self.active_session_epoch,
            &self.lifecycle_seq,
        ) {
            return 0;
        }
        let subscribers = {
            let mut inner = self.inner.lock().unwrap_or_else(|e| e.into_inner());
            let seq = inner.next_seq;
            inner.next_seq += 1;
            if inner.ring.len() >= inner.capacity {
                inner.ring.pop_front();
            }
            inner.ring.push_back(BroadcastSlot {
                seq,
                event: StampedCoreEvent { event, fence },
            });
            let mut live = Vec::with_capacity(inner.subscribers.len());
            inner.subscribers.retain(|weak| {
                if let Some(slot) = weak.upgrade() {
                    live.push(slot);
                    true
                } else {
                    false
                }
            });
            live
        };
        let count = subscribers.len();
        notify_subscribers(subscribers);
        count
    }

    fn try_subscribe(&self) -> DomainResult<CoreEventReceiver> {
        #[cfg(test)]
        let slot = SubscriberSlot::try_spawn(self.fail_spawn.load(Ordering::Acquire))?;
        #[cfg(not(test))]
        let slot = SubscriberSlot::try_spawn()?;
        let next_seq = self
            .inner
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .next_seq;
        Ok(CoreEventReceiver {
            inner: self.inner.clone(),
            slot: Some(slot),
            next_seq,
            shut_down: self.shut_down.clone(),
            active_session_epoch: self.active_session_epoch.clone(),
            lifecycle_seq: self.lifecycle_seq.clone(),
            #[cfg(test)]
            fail_spawn: self.fail_spawn.clone(),
        })
    }

    fn subscribe(&self) -> CoreEventReceiver {
        match self.try_subscribe() {
            Ok(rx) => rx,
            Err(err) => {
                tracing::error!(
                    error = %err,
                    "event subscriber wake thread failed to spawn; returning closed receiver"
                );
                CoreEventReceiver {
                    inner: self.inner.clone(),
                    slot: None,
                    next_seq: 0,
                    shut_down: self.shut_down.clone(),
                    active_session_epoch: self.active_session_epoch.clone(),
                    lifecycle_seq: self.lifecycle_seq.clone(),
                    #[cfg(test)]
                    fail_spawn: self.fail_spawn.clone(),
                }
            }
        }
    }
}

/// Reactive event subscription returned by [`MessengerEngine::try_subscribe`] / [`MessengerEngine::subscribe`].
///
/// Drops any stamped event whose lifecycle, session epoch, cross-room reset epoch, per-room
/// reset sequence, or shutdown fence was invalidated before delivery.
pub struct CoreEventReceiver {
    inner: Arc<StdMutex<BusInner>>,
    slot: Option<Arc<SubscriberSlot>>,
    next_seq: u64,
    shut_down: Arc<AtomicBool>,
    active_session_epoch: Arc<AtomicU64>,
    lifecycle_seq: Arc<AtomicU64>,
    #[cfg(test)]
    fail_spawn: Arc<AtomicBool>,
}

impl Drop for CoreEventReceiver {
    fn drop(&mut self) {
        let Some(slot) = self.slot.as_ref() else {
            return;
        };
        let prev_waker = {
            let mut state = slot.state.lock().unwrap_or_else(|e| e.into_inner());
            state.dropped = true;
            let prev = state.waker.take();
            slot.cvar.notify_one();
            prev
        };
        // Drop stored waker strictly OUTSIDE `slot.state` lock so a reentrant or slow
        // waker destructor can never stall or deadlock a concurrent publisher.
        drop(prev_waker);
    }
}

impl CoreEventReceiver {
    pub async fn recv(&mut self) -> Result<CoreEvent, broadcast::error::RecvError> {
        enum PollStep {
            Event(Box<StampedCoreEvent>),
            NeedWakerClone,
            Parked(Option<std::task::Waker>),
            Lagged(u64),
            Closed,
        }

        let Some(slot) = self.slot.as_ref().cloned() else {
            return Err(broadcast::error::RecvError::Closed);
        };
        std::future::poll_fn(|cx| {
            let mut cloned_waker: Option<std::task::Waker> = None;
            loop {
                let step = {
                    let mut inner = self.inner.lock().unwrap_or_else(|e| e.into_inner());
                    let oldest_seq = inner.ring.front().map(|s| s.seq).unwrap_or(inner.next_seq);
                    if self.next_seq < oldest_seq {
                        let skipped = oldest_seq - self.next_seq;
                        self.next_seq = oldest_seq;
                        PollStep::Lagged(skipped)
                    } else if self.next_seq >= inner.next_seq {
                        if inner.closed {
                            PollStep::Closed
                        } else if let Some(waker) = cloned_waker.take() {
                            // Strict lock order `BusInner -> slot.state`: install pre-cloned waker
                            // atomically while still holding `BusInner`, and return any replaced
                            // waker to be dropped strictly AFTER both mutexes are released!
                            let mut state = slot.state.lock().unwrap_or_else(|e| e.into_inner());
                            let prev = state.waker.replace(waker);
                            state.pending = false;
                            if !state.registered {
                                state.registered = true;
                                inner.subscribers.push(Arc::downgrade(&slot));
                            }
                            PollStep::Parked(prev)
                        } else {
                            PollStep::NeedWakerClone
                        }
                    } else {
                        let idx = (self.next_seq - oldest_seq) as usize;
                        self.next_seq += 1;
                        PollStep::Event(Box::new(inner.ring[idx].event.clone()))
                    }
                };
                match step {
                    PollStep::NeedWakerClone => {
                        // Clone outside ALL locks, then loop to re-check `ring` so no concurrent
                        // event published during `Waker::clone()` is missed.
                        cloned_waker = Some(cx.waker().clone());
                    }
                    PollStep::Parked(prev_waker) => {
                        drop(prev_waker);
                        return std::task::Poll::Pending;
                    }
                    PollStep::Lagged(skipped) => {
                        drop(cloned_waker.take());
                        return std::task::Poll::Ready(Err(broadcast::error::RecvError::Lagged(
                            skipped,
                        )));
                    }
                    PollStep::Closed => {
                        drop(cloned_waker.take());
                        return std::task::Poll::Ready(Err(broadcast::error::RecvError::Closed));
                    }
                    PollStep::Event(stamped) => {
                        drop(cloned_waker.take());
                        if stamped.fence.is_valid(
                            &self.shut_down,
                            &self.active_session_epoch,
                            &self.lifecycle_seq,
                        ) {
                            return std::task::Poll::Ready(Ok(stamped.event));
                        }
                    }
                }
            }
        })
        .await
    }

    pub fn try_recv(&mut self) -> Result<CoreEvent, broadcast::error::TryRecvError> {
        if self.slot.is_none() {
            return Err(broadcast::error::TryRecvError::Closed);
        }
        loop {
            let stamped = {
                let inner = self.inner.lock().unwrap_or_else(|e| e.into_inner());
                let oldest_seq = inner.ring.front().map(|s| s.seq).unwrap_or(inner.next_seq);
                if self.next_seq < oldest_seq {
                    let skipped = oldest_seq - self.next_seq;
                    self.next_seq = oldest_seq;
                    return Err(broadcast::error::TryRecvError::Lagged(skipped));
                }
                if self.next_seq >= inner.next_seq {
                    return if inner.closed {
                        Err(broadcast::error::TryRecvError::Closed)
                    } else {
                        Err(broadcast::error::TryRecvError::Empty)
                    };
                }
                let idx = (self.next_seq - oldest_seq) as usize;
                self.next_seq += 1;
                inner.ring[idx].event.clone()
            };
            if stamped.fence.is_valid(
                &self.shut_down,
                &self.active_session_epoch,
                &self.lifecycle_seq,
            ) {
                return Ok(stamped.event);
            }
        }
    }

    pub fn try_resubscribe(&self) -> DomainResult<Self> {
        #[cfg(test)]
        let slot = SubscriberSlot::try_spawn(self.fail_spawn.load(Ordering::Acquire))?;
        #[cfg(not(test))]
        let slot = SubscriberSlot::try_spawn()?;
        let next_seq = self
            .inner
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .next_seq;
        Ok(Self {
            inner: self.inner.clone(),
            slot: Some(slot),
            next_seq,
            shut_down: self.shut_down.clone(),
            active_session_epoch: self.active_session_epoch.clone(),
            lifecycle_seq: self.lifecycle_seq.clone(),
            #[cfg(test)]
            fail_spawn: self.fail_spawn.clone(),
        })
    }

    pub fn resubscribe(&self) -> Self {
        match self.try_resubscribe() {
            Ok(rx) => rx,
            Err(err) => {
                tracing::error!(
                    error = %err,
                    "event subscriber wake thread failed to spawn on resubscribe; returning closed receiver"
                );
                Self {
                    inner: self.inner.clone(),
                    slot: None,
                    next_seq: 0,
                    shut_down: self.shut_down.clone(),
                    active_session_epoch: self.active_session_epoch.clone(),
                    lifecycle_seq: self.lifecycle_seq.clone(),
                    #[cfg(test)]
                    fail_spawn: self.fail_spawn.clone(),
                }
            }
        }
    }
}

struct RoomResetEntry {
    active_count: usize,
    seq: u64,
    counters: Arc<RoomResetCounters>,
    tx: watch::Sender<u64>,
}

struct RoomResetGuard {
    state: Arc<StdMutex<HashMap<RoomId, RoomResetEntry>>>,
    room_id: RoomId,
    seq: u64,
    counters: Arc<RoomResetCounters>,
}

impl Drop for RoomResetGuard {
    fn drop(&mut self) {
        if let Ok(mut map) = self.state.lock()
            && let Some(entry) = map.get_mut(&self.room_id)
        {
            entry.active_count = entry.active_count.saturating_sub(1);
            entry
                .counters
                .active_count
                .store(entry.active_count, Ordering::SeqCst);
        }
    }
}

struct ActiveRuntime {
    session_id: Uuid,
    session_epoch: u64,
    token_generation: u64,
    matrix: Arc<MatrixAdapter>,
    graphql: AlkemioGraphqlClient,
    collab_tokens: Arc<dyn TokenProvider>,
    documents: StdMutex<HashMap<alkemio_domain::DocumentId, collab::RegisteredDocument>>,
    collab_journal_changed: Arc<Notify>,
    store: Arc<LocalStore>,
    actor_id: ActorId,
    /// Signalled (`true`) whenever this runtime is displaced by account switch, `logout()`,
    /// or terminal shutdown so detached non-critical requests (e.g. `actor_avatar_mxc`) abort
    /// immediately and release their engine reference + data-dir lock.
    cancel_tx: watch::Sender<bool>,
    /// Single-flight deduplication for concurrent `fetch_url_preview` calls on the same URL.
    inflight_url_previews: InflightUrlPreviews,
    /// Serializes `reset_virtual_contributor_conversation`'s epoch bump + cache clear against
    /// Sliding Sync `sync_rooms_fenced` commits so a pre-reset preview can never slip back in.
    room_reset_lock: Arc<Mutex<()>>,
    /// Per-room reset coordination tracked from the start of `reset_virtual_contributor_conversation`
    /// (before GraphQL `resetConversation` runs) through local cache reset completion so
    /// `mark_room_as_read` aborts and refuses to post receipts across an in-flight reset.
    room_reset_state: Arc<StdMutex<HashMap<RoomId, RoomResetEntry>>>,
    /// Active cancellable media uploads & downloads keyed by transfer ID.
    active_transfers: ActiveTransfers,
    next_transfer_attempt: Arc<AtomicU64>,
    /// Per-room lock serializing `set_room_archived`, `leave_room`, and
    /// `open_or_create_direct`'s best-effort unarchive so Matrix `PUT`/`DELETE .../tags/m.lowpriority`
    /// and `POST .../leave` requests for the same room never race on the server.
    archive_op_locks: Arc<StdMutex<HashMap<RoomId, Arc<Mutex<()>>>>>,
    /// Per-room lock serializing `set_room_muted` `PUT`/`DELETE /pushrules/global/override/{roomId}`
    /// requests so rapid toggles on the same room cannot reorder on the server.
    mute_op_locks: Arc<StdMutex<HashMap<RoomId, Arc<Mutex<()>>>>>,
    /// Per-room lock serializing `set_room_marked_unread` `PUT .../account_data/m.marked_unread`
    /// requests so rapid toggles on the same room cannot reorder on the server.
    marked_unread_op_locks: Arc<StdMutex<HashMap<RoomId, Arc<Mutex<()>>>>>,
    /// Monotonic counter bumped whenever Sliding Sync ingests a presence snapshot or delta,
    /// fencing `refresh_actor_presence` so an older `GET /v3/presence` response never
    /// overwrites a newer Sliding Sync update.
    presence_sync_epoch: Arc<AtomicU64>,
    /// Actors whose GraphQL `actor_kind` lookup is currently in flight for this session,
    /// preventing duplicate concurrent `resolve_actor_kinds` batches.
    in_flight_actor_kinds: Arc<StdMutex<HashSet<ActorId>>>,
    /// Actors whose GraphQL `node(id)` returned null/unresolvable during this session,
    /// avoiding repeated GraphQL queries on every sync tick for deleted/hidden actors.
    unresolvable_actor_kinds: Arc<StdMutex<HashSet<ActorId>>>,
    /// Active opaque `RoomInterest` leases owned by UI screens viewing Space Updates/Comments rooms.
    room_interest_leases: Arc<StdMutex<HashMap<u64, RoomId>>>,
    /// Named `RoomInterest` lease slots (`slot_key -> (room_id, lease_id)`) so UI surfaces
    /// (`main`, `wopi:<docId>`, `memo:<docId>`, etc.) atomically replace/release leases without leaks.
    room_interest_slots: Arc<StdMutex<HashMap<String, (RoomId, u64)>>>,
    /// Single-flight guard preventing concurrent duplicate publishes of the same local post draft.
    publishing_draft_ids: Arc<StdMutex<HashSet<Uuid>>>,
    /// Tombstones of draft IDs already confirmed published in this session so a late autosave
    /// arriving after `publish_post_draft` completes can NEVER resurrect the draft and duplicate it.
    published_draft_ids: Arc<StdMutex<HashSet<Uuid>>>,
    /// Live visible-context channel driving targeted `graphql-transport-ws` subscriptions.
    live_context_tx: watch::Sender<alkemio_domain::SpaceLiveContext>,
    /// Ensures one-shot startup `io.alkemio.chat_folders` sync + backfill runs at most once per
    /// session rather than repeating on every sync reconnect.
    startup_chat_folders_synced: AtomicBool,
    #[cfg(test)]
    archive_lock_wait_notify: Arc<StdMutex<Option<Arc<tokio::sync::Notify>>>>,
}

impl ActiveRuntime {
    fn archive_op_lock(&self, room_id: RoomId) -> Arc<Mutex<()>> {
        let mut map = self
            .archive_op_locks
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        map.entry(room_id)
            .or_insert_with(|| Arc::new(Mutex::new(())))
            .clone()
    }

    fn mute_op_lock(&self, room_id: RoomId) -> Arc<Mutex<()>> {
        let mut map = self.mute_op_locks.lock().unwrap_or_else(|e| e.into_inner());
        map.entry(room_id)
            .or_insert_with(|| Arc::new(Mutex::new(())))
            .clone()
    }

    fn marked_unread_op_lock(&self, room_id: RoomId) -> Arc<Mutex<()>> {
        let mut map = self
            .marked_unread_op_locks
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        map.entry(room_id)
            .or_insert_with(|| Arc::new(Mutex::new(())))
            .clone()
    }

    fn begin_room_reset(&self, room_id: RoomId) -> RoomResetGuard {
        begin_room_reset_in(&self.room_reset_state, room_id)
    }

    fn capture_room_reset_token(
        &self,
        room_id: RoomId,
    ) -> Option<(u64, Arc<RoomResetCounters>, watch::Receiver<u64>)> {
        let mut map = self
            .room_reset_state
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        let entry = map.entry(room_id).or_insert_with(|| RoomResetEntry {
            active_count: 0,
            seq: 0,
            counters: Arc::new(RoomResetCounters::default()),
            tx: watch::channel(0).0,
        });
        if entry.active_count > 0 {
            return None;
        }
        Some((entry.seq, entry.counters.clone(), entry.tx.subscribe()))
    }

    fn is_room_reset_unchanged(&self, room_id: RoomId, expected_seq: u64) -> bool {
        let map = self
            .room_reset_state
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        map.get(&room_id)
            .is_none_or(|e| e.active_count == 0 && e.seq == expected_seq)
    }
}

fn begin_room_reset_in(
    room_reset_state: &Arc<StdMutex<HashMap<RoomId, RoomResetEntry>>>,
    room_id: RoomId,
) -> RoomResetGuard {
    let mut map = room_reset_state.lock().unwrap_or_else(|e| e.into_inner());
    let entry = map.entry(room_id).or_insert_with(|| RoomResetEntry {
        active_count: 0,
        seq: 0,
        counters: Arc::new(RoomResetCounters::default()),
        tx: watch::channel(0).0,
    });
    entry.active_count = entry.active_count.saturating_add(1);
    entry.seq = entry.seq.saturating_add(1);
    entry
        .counters
        .active_count
        .store(entry.active_count, Ordering::SeqCst);
    entry.counters.seq.store(entry.seq, Ordering::SeqCst);
    let _ = entry.tx.send_replace(entry.seq);
    RoomResetGuard {
        state: room_reset_state.clone(),
        room_id,
        seq: entry.seq,
        counters: entry.counters.clone(),
    }
}

/// Reconciles synced rooms into SQLite while guaranteeing that EVERY departing room holds an
/// active `RoomResetGuard` (and has already fired `room_reset_rx`) *before* SQLite commits any
/// deletion — maintaining strict `room_reset_state -> store` lock ordering and zero unguarded
/// departure gap even if a concurrent `upsert_room` races between scan and commit.
fn reconcile_synced_rooms_with_lifecycle_guards(
    store: &LocalStore,
    room_reset_state: &Arc<StdMutex<HashMap<RoomId, RoomResetEntry>>>,
    joined_rooms: &[RoomSummary],
    reset_fenced_rooms: &HashSet<RoomId>,
) -> DomainResult<Vec<RoomId>> {
    reconcile_synced_rooms_with_lifecycle_guards_hooked(
        store,
        room_reset_state,
        joined_rooms,
        reset_fenced_rooms,
        |_| {},
    )
}

fn reconcile_synced_rooms_with_lifecycle_guards_hooked(
    store: &LocalStore,
    room_reset_state: &Arc<StdMutex<HashMap<RoomId, RoomResetEntry>>>,
    joined_rooms: &[RoomSummary],
    reset_fenced_rooms: &HashSet<RoomId>,
    mut before_attempt: impl FnMut(usize),
) -> DomainResult<Vec<RoomId>> {
    let mut guarded_ids = HashSet::new();
    let mut guards = Vec::new();
    for id in store.list_departing_room_ids(joined_rooms)? {
        if guarded_ids.insert(id) {
            guards.push(begin_room_reset_in(room_reset_state, id));
        }
    }
    let mut attempt = 0usize;
    loop {
        before_attempt(attempt);
        attempt += 1;
        match store.try_sync_rooms_fenced_with_guarded_departures(
            joined_rooms,
            reset_fenced_rooms,
            &guarded_ids,
        )? {
            alkemio_store::GuardedRoomSyncOutcome::Committed(departed) => return Ok(departed),
            alkemio_store::GuardedRoomSyncOutcome::NeedsGuards(missing) => {
                for id in missing {
                    if guarded_ids.insert(id) {
                        guards.push(begin_room_reset_in(room_reset_state, id));
                    }
                }
            }
        }
    }
}

struct LoginCommitContext {
    attempt_seq: u64,
    metadata: AuthMetadata,
    revoke_guard: RevokeTokenGuard,
}

/// RAII guard tracking an in-flight `complete_login()` exchange and any post-exchange
/// `/v3/logout` revocation so graceful `shutdown()` never exits while a newly activated
/// Matrix device could still be orphaned.
///
/// While `in_exchange` is `true`, dropping this guard (e.g. cancelling `complete_login()`
/// mid-`exchange_code`, or an ambiguous transport/5xx error from `exchange_code`) atomically
/// sets `ambiguous_login_activation = true` BEFORE decrementing `active_login_exchanges` so
/// graceful `shutdown()` always observes the ambiguous outcome.
struct LoginExchangeGuard {
    tx: Arc<watch::Sender<usize>>,
    ambiguous_flag: Arc<AtomicBool>,
    in_exchange: bool,
}

impl LoginExchangeGuard {
    fn new(tx: Arc<watch::Sender<usize>>, ambiguous_flag: Arc<AtomicBool>) -> Self {
        tx.send_modify(|n| *n += 1);
        Self {
            tx,
            ambiguous_flag,
            in_exchange: true,
        }
    }

    fn mark_exchange_resolved(&mut self) {
        self.in_exchange = false;
    }
}

impl Drop for LoginExchangeGuard {
    fn drop(&mut self) {
        if self.in_exchange {
            self.ambiguous_flag.store(true, Ordering::Release);
        }
        self.tx.send_modify(|n| *n = n.saturating_sub(1));
    }
}

struct LoginGrantState {
    access_token: String,
    refresh_token: Option<String>,
    metadata: AuthMetadata,
}

#[derive(Clone)]
struct PendingLoginRevocation {
    id: Uuid,
    state: Arc<Mutex<LoginGrantState>>,
    in_flight: Arc<InFlightSlot>,
}

enum RevokeGrantOutcome {
    ConfirmedRevoked,
    Retryable(DomainError),
    Unconfirmable(DomainError),
}

/// Reversible guard marking graceful shutdown in progress while draining in-flight login
/// exchanges; decrements on drop if graceful shutdown fails, times out, or is cancelled.
struct ClosingLoginsGuard {
    counter: Arc<AtomicUsize>,
    armed: bool,
}

impl ClosingLoginsGuard {
    fn new(counter: Arc<AtomicUsize>) -> Self {
        counter.fetch_add(1, Ordering::AcqRel);
        Self {
            counter,
            armed: true,
        }
    }

    fn disarm(&mut self) {
        self.armed = false;
    }
}

impl Drop for ClosingLoginsGuard {
    fn drop(&mut self) {
        if self.armed {
            self.counter.fetch_sub(1, Ordering::AcqRel);
        }
    }
}

struct ArmedLoginRevocation {
    http: reqwest::Client,
    oidc: OidcClient,
    oidc_config: OidcConfig,
    homeserver_url: Url,
    state: Arc<Mutex<LoginGrantState>>,
    login_guard: LoginExchangeGuard,
    pending_revocations: Arc<Mutex<Vec<PendingLoginRevocation>>>,
    ambiguous_flag: Arc<AtomicBool>,
}

/// Cancel-safe guard revoking a freshly exchanged Matrix grant via
/// `POST /_matrix/client/v3/logout` (with detached single-flight `InFlightSlot` execution
/// shared with `drain_pending_login_revocations()`). Registers the grant in
/// `pending_revocations` BEFORE spawning revocation so timeouts or overlapping shutdowns
/// coalesce onto the same detached attempt without losing a rotated refresh token.
struct RevokeTokenGuard {
    armed: Option<ArmedLoginRevocation>,
}

impl RevokeTokenGuard {
    #[allow(clippy::too_many_arguments)]
    fn new(
        http: reqwest::Client,
        oidc: OidcClient,
        oidc_config: OidcConfig,
        homeserver_url: Url,
        state: Arc<Mutex<LoginGrantState>>,
        login_guard: LoginExchangeGuard,
        pending_revocations: Arc<Mutex<Vec<PendingLoginRevocation>>>,
        ambiguous_flag: Arc<AtomicBool>,
    ) -> Self {
        Self {
            armed: Some(ArmedLoginRevocation {
                http,
                oidc,
                oidc_config,
                homeserver_url,
                state,
                login_guard,
                pending_revocations,
                ambiguous_flag,
            }),
        }
    }

    fn disarm(&mut self) {
        self.armed = None;
    }

    /// Transfers both the grant state and the active `LoginExchangeGuard` out of this guard
    /// so callers can keep `active_login_exchanges > 0` until the deferred entry is inserted
    /// into `deferred_uncertain_login_revocations` (preventing shutdown from racing past it).
    fn take_for_deferred_registration(
        &mut self,
    ) -> Option<(Arc<Mutex<LoginGrantState>>, LoginExchangeGuard)> {
        self.armed.take().map(|a| (a.state, a.login_guard))
    }

    async fn revoke_now(&mut self) {
        if let Some(armed) = self.armed.take() {
            let _ = tokio::spawn(run_armed_login_revocation(armed)).await;
        }
    }
}

impl Drop for RevokeTokenGuard {
    fn drop(&mut self) {
        if let Some(armed) = self.armed.take()
            && let Ok(handle) = tokio::runtime::Handle::try_current()
        {
            handle.spawn(run_armed_login_revocation(armed));
        }
    }
}

async fn run_armed_login_revocation(armed: ArmedLoginRevocation) {
    let entry = PendingLoginRevocation {
        id: Uuid::new_v4(),
        state: armed.state,
        in_flight: InFlightSlot::new(),
    };
    // Register BEFORE spawning/awaiting so overlapping `shutdown()` coalesces onto this entry.
    armed.pending_revocations.lock().await.push(entry.clone());
    let _ = execute_pending_login_revocation(
        entry,
        armed.http,
        armed.oidc,
        armed.oidc_config,
        armed.homeserver_url,
        armed.pending_revocations,
        armed.ambiguous_flag,
    )
    .await;
    drop(armed.login_guard);
}

/// Shared single-flight execution path for both initial aborted-login revocation and
/// `shutdown()` retries. Spawns a detached task for the slot winner so cancelling/timing out
/// a caller never loses a Hydra refresh rotation or lets overlapping callers race.
async fn execute_pending_login_revocation(
    entry: PendingLoginRevocation,
    http: reqwest::Client,
    oidc: OidcClient,
    oidc_config: OidcConfig,
    homeserver_url: Url,
    pending_revocations: Arc<Mutex<Vec<PendingLoginRevocation>>>,
    ambiguous_flag: Arc<AtomicBool>,
) -> DomainResult<()> {
    loop {
        match entry.in_flight.try_claim() {
            ClaimOutcome::Claimed(slot_guard) => {
                let rx_slot = entry.in_flight.clone();
                let http_bg = http.clone();
                let oidc_bg = oidc.clone();
                let oidc_cfg_bg = oidc_config.clone();
                let homeserver_bg = homeserver_url.clone();
                let state_bg = entry.state.clone();
                let entry_id = entry.id;
                let pending_bg = pending_revocations.clone();
                let ambiguous_bg = ambiguous_flag.clone();
                // Synchronously spawn detached task BEFORE any `.await` so cancelling this
                // caller cannot abort an in-flight Hydra refresh rotation or `/v3/logout`!
                tokio::spawn(async move {
                    let outcome = revoke_matrix_grant(
                        &http_bg,
                        &oidc_bg,
                        &oidc_cfg_bg,
                        &homeserver_bg,
                        &state_bg,
                    )
                    .await;
                    match outcome {
                        RevokeGrantOutcome::ConfirmedRevoked => {
                            pending_bg.lock().await.retain(|e| e.id != entry_id);
                            slot_guard.finish(&Ok(()), true);
                        }
                        RevokeGrantOutcome::Retryable(err) => {
                            warn!(error = %err, "aborted login revocation failed; retaining grant for retry");
                            slot_guard.finish(&Err(err), false);
                        }
                        RevokeGrantOutcome::Unconfirmable(err) => {
                            // Set sticky warning BEFORE removing the entry so neither an
                            // earlier retryable error nor a later timeout can ever mask it.
                            warn!(error = %err, "aborted login revocation unconfirmable; retaining sticky quit warning");
                            ambiguous_bg.store(true, Ordering::Release);
                            pending_bg.lock().await.retain(|e| e.id != entry_id);
                            slot_guard.finish(&Err(err), true);
                        }
                    }
                });
                // Now await the same slot outcome (if we time out here, the detached task continues).
                match rx_slot.try_claim() {
                    ClaimOutcome::Running(rx) => {
                        if let Some(res) = wait_inflight_result(rx).await {
                            return res;
                        }
                        continue;
                    }
                    ClaimOutcome::Done(res) => return res,
                    ClaimOutcome::Claimed(g) => {
                        drop(g);
                        let still_pending = pending_revocations
                            .lock()
                            .await
                            .iter()
                            .any(|e| e.id == entry.id);
                        if !still_pending {
                            return Ok(());
                        }
                        return Err(DomainError::Unavailable(
                            "aborted login revocation failed; retry required".into(),
                        ));
                    }
                }
            }
            ClaimOutcome::Running(rx) => {
                if let Some(res) = wait_inflight_result(rx).await {
                    return res;
                }
            }
            ClaimOutcome::Done(res) => return res,
        }
    }
}

#[derive(Default)]
struct DeferredRevocationQueue {
    /// Rejected login grants waiting for `TokenManager` to confirm `RestoreHead` rolled back
    /// their selector on disk.
    entries: Vec<(Uuid, Arc<Mutex<LoginGrantState>>)>,
    /// Rollback notifications consumed by `logout()` / `shutdown()` / session switch before
    /// `commit_task` registered the matching `(slot_id, grant_state)` — preserved so no
    /// notification is ever lost to interleaving.
    reconciled_unmatched: HashSet<Uuid>,
}

/// Registers a rejected uncertain login grant handle; if its `slot_id` was ALREADY reconciled
/// and consumed by an interleaved `logout()` or `shutdown()`, immediately promotes it into
/// `pending` and returns the ready entry so the caller can spawn detached revocation.
async fn register_deferred_uncertain_login_revocation(
    slot_id: Uuid,
    grant_state: Arc<Mutex<LoginGrantState>>,
    deferred: &Mutex<DeferredRevocationQueue>,
    pending: &Mutex<Vec<PendingLoginRevocation>>,
) -> Option<PendingLoginRevocation> {
    let mut def = deferred.lock().await;
    let mut pend = pending.lock().await;
    if def.reconciled_unmatched.remove(&slot_id) {
        let entry = PendingLoginRevocation {
            id: Uuid::new_v4(),
            state: grant_state,
            in_flight: InFlightSlot::new(),
        };
        pend.push(entry.clone());
        return Some(entry);
    }
    def.entries.push((slot_id, grant_state));
    None
}

/// Moves any deferred uncertain login grants whose `RestoreHead` rollback has now been
/// confirmed on disk by `TokenManager` into `pending_login_revocations` so they can be
/// revoked through the unified detached `InFlightSlot` path.
///
/// Strictly cancellation-safe: acquires `deferred` and `pending` locks BEFORE calling
/// `tokens.take_reconciled_rejected_slots().await` as the final `.await`, then transfers
/// matching grants synchronously with zero `.await` points (and retains any not-yet-registered
/// slot IDs in `reconciled_unmatched`) so neither a timeout nor an interleaved `logout()` can
/// ever drop a rollback notification or deferred grant.
async fn promote_reconciled_login_revocations_into(
    tokens: &TokenManager,
    deferred: &Mutex<DeferredRevocationQueue>,
    pending: &Mutex<Vec<PendingLoginRevocation>>,
) -> Vec<PendingLoginRevocation> {
    let mut def = deferred.lock().await;
    let mut pend = pending.lock().await;
    let reconciled = tokens.take_reconciled_rejected_slots().await;
    def.reconciled_unmatched.extend(reconciled);
    if def.reconciled_unmatched.is_empty() || def.entries.is_empty() {
        return Vec::new();
    }
    let mut promoted = Vec::new();
    let mut remaining = Vec::with_capacity(def.entries.len());
    let entries = std::mem::take(&mut def.entries);
    for (slot_id, state) in entries {
        if def.reconciled_unmatched.remove(&slot_id) {
            let entry = PendingLoginRevocation {
                id: Uuid::new_v4(),
                state,
                in_flight: InFlightSlot::new(),
            };
            pend.push(entry.clone());
            promoted.push(entry);
        } else {
            remaining.push((slot_id, state));
        }
    }
    def.entries = remaining;
    promoted
}

/// Revokes a Matrix device grant via `POST /_matrix/client/v3/logout`, strictly distinguishing:
/// - `ConfirmedRevoked`: `/v3/logout` returned `2xx`, OR `/v3/logout` returned `401` and
///   Hydra explicitly rejected the refresh token with HTTP 400 `error == "invalid_grant"`
///   ([`TokenEndpointError::InvalidGrant`]).
/// - `Retryable`: `/v3/logout` returned `5xx`/network (including after a successful refresh);
///   keeps the entry and latest credentials queued for Retry.
/// - `Unconfirmable`: `/v3/logout` returned `401` with no usable refresh token, OR refreshing
///   returned anything other than `400 invalid_grant` (`invalid_client`, 401/403, 5xx,
///   transport); sets the sticky quit warning rather than falsely claiming confirmation.
async fn revoke_matrix_grant(
    http: &reqwest::Client,
    oidc: &OidcClient,
    oidc_config: &OidcConfig,
    homeserver_url: &Url,
    state_lock: &Mutex<LoginGrantState>,
) -> RevokeGrantOutcome {
    let url = match homeserver_url.join("/_matrix/client/v3/logout") {
        Ok(u) => u,
        Err(e) => {
            return RevokeGrantOutcome::Unconfirmable(DomainError::InvalidConfig(format!(
                "logout url: {e}"
            )));
        }
    };
    let send_logout = |bearer: &str| {
        http.post(url.clone())
            .bearer_auth(bearer)
            .header(reqwest::header::CONTENT_TYPE, "application/json")
            .body("{}")
            .send()
    };

    let current_access = state_lock.lock().await.access_token.clone();
    let resp = match send_logout(&current_access).await {
        Ok(r) => r,
        Err(e) => {
            return RevokeGrantOutcome::Retryable(DomainError::Network(format!(
                "login revocation request failed: {e}"
            )));
        }
    };
    let status = resp.status();
    if status.is_success() {
        return RevokeGrantOutcome::ConfirmedRevoked;
    }
    if status != reqwest::StatusCode::UNAUTHORIZED {
        return RevokeGrantOutcome::Retryable(DomainError::Unavailable(format!(
            "login revocation returned HTTP {status}"
        )));
    }

    // 401 on `/v3/logout`: access token may have expired while the 14-day refresh grant lives!
    // Only the detached slot winner runs this function, so taking `refresh_token` is exclusive.
    let (rt_opt, metadata) = {
        let mut guard = state_lock.lock().await;
        (guard.refresh_token.take(), guard.metadata.clone())
    };
    let Some(rt) = rt_opt else {
        return RevokeGrantOutcome::Unconfirmable(DomainError::Network(
            "login revocation could not be confirmed: access token rejected (401) and no refresh token available".into(),
        ));
    };

    let rotated = match oidc.refresh_typed(&metadata, oidc_config, &rt).await {
        Ok(r) => r,
        Err(TokenEndpointError::InvalidGrant) => {
            // Hydra explicitly returned HTTP 400 `error == "invalid_grant"`.
            return RevokeGrantOutcome::ConfirmedRevoked;
        }
        Err(TokenEndpointError::PreDispatchNetwork(msg)) => {
            // Connection failed before any bytes reached Hydra; `rt` is guaranteed unspent,
            // so restore it onto `state_lock` for the next retry.
            let mut guard = state_lock.lock().await;
            guard.refresh_token = Some(rt);
            return RevokeGrantOutcome::Retryable(DomainError::Network(msg));
        }
        Err(TokenEndpointError::Other(err)) => {
            // Any non-`invalid_grant` rejection (`invalid_client`, 401/403, 5xx, transport)
            // does NOT confirm device revocation; surface sticky warning without replaying `rt`.
            return RevokeGrantOutcome::Unconfirmable(err);
        }
    };

    let next_access = rotated.access_token;
    let next_refresh = rotated
        .refresh_token
        .filter(|n| !n.is_empty() && n.as_str() != rt.as_str());
    {
        let mut guard = state_lock.lock().await;
        guard.access_token = next_access.clone();
        guard.refresh_token = next_refresh;
    }

    match send_logout(&next_access).await {
        Ok(r) if r.status().is_success() => RevokeGrantOutcome::ConfirmedRevoked,
        Ok(r) => RevokeGrantOutcome::Retryable(DomainError::Unavailable(format!(
            "login revocation retry returned HTTP {}",
            r.status()
        ))),
        Err(e) => RevokeGrantOutcome::Retryable(DomainError::Network(format!(
            "login revocation retry failed: {e}"
        ))),
    }
}

struct WorkerHandle {
    stop_tx: watch::Sender<bool>,
    join: JoinHandle<()>,
}

type PushSubKey = (ActorId, Uuid);
type PushEndpointKey = (ActorId, String);
type PushLocks = StdRwLock<HashMap<PushEndpointKey, Arc<PushEndpointLockState>>>;
type PushEndpointLocks = StdRwLock<HashMap<String, Arc<Mutex<()>>>>;
type ActivePushSubscriptions = HashMap<PushSubKey, String>;
type ActivePushRegistrations = StdMutex<Vec<(ActorId, Uuid, watch::Receiver<bool>)>>;
type InFlightResultRx = watch::Receiver<Option<DomainResult<()>>>;

/// Per-`(ActorId, endpoint)` lock tracking the owning `session_id` of any active
/// `register_push_token` call so a targeted logout retry (`target_session_id = Some(sid)`) can
/// decide race-free AT LOCK ACQUISITION whether to run synchronously or hand off to a background
/// task when a newer session owns the lock.
struct PushEndpointLockState {
    lock: Arc<Mutex<()>>,
    owner_session: StdMutex<Option<Uuid>>,
    owner_changed: Notify,
}

struct PushLockOwnerGuard {
    state: Arc<PushEndpointLockState>,
    _lock_guard: OwnedMutexGuard<()>,
}

impl PushEndpointLockState {
    fn new() -> Self {
        Self {
            lock: Arc::new(Mutex::new(())),
            owner_session: StdMutex::new(None),
            owner_changed: Notify::new(),
        }
    }

    async fn lock_for_registration(self: &Arc<Self>, session_id: Uuid) -> PushLockOwnerGuard {
        let lock_guard = self.lock.clone().lock_owned().await;
        *self.owner_session.lock().unwrap_or_else(|e| e.into_inner()) = Some(session_id);
        self.owner_changed.notify_waiters();
        PushLockOwnerGuard {
            state: self.clone(),
            _lock_guard: lock_guard,
        }
    }

    fn is_owned_by_other_session(&self, sid: Uuid) -> bool {
        self.owner_session
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .is_some_and(|owner| owner != sid)
    }

    /// Acquires the `(actor, endpoint)` lock for cleanup. When `defer_for_session` is `Some(sid)`
    /// and another session currently holds this lock for a push registration, returns `None`
    /// immediately (race-free via `owner_changed` notification) so the caller can hand off the
    /// cleanup to a background task without blocking on the newer session's registration.
    async fn try_lock_for_cleanup(
        self: &Arc<Self>,
        defer_for_session: Option<Uuid>,
    ) -> Option<OwnedMutexGuard<()>> {
        loop {
            if let Ok(guard) = self.lock.clone().try_lock_owned() {
                return Some(guard);
            }
            let Some(sid) = defer_for_session else {
                return Some(self.lock.clone().lock_owned().await);
            };
            let notified = self.owner_changed.notified();
            if self.is_owned_by_other_session(sid) {
                return None;
            }
            tokio::select! {
                guard = self.lock.clone().lock_owned() => return Some(guard),
                _ = notified => continue,
            }
        }
    }
}

impl Drop for PushLockOwnerGuard {
    fn drop(&mut self) {
        *self
            .state
            .owner_session
            .lock()
            .unwrap_or_else(|e| e.into_inner()) = None;
        self.state.owner_changed.notify_waiters();
    }
}

fn push_lock_for(
    locks: &PushLocks,
    actor_id: ActorId,
    endpoint: &str,
) -> Arc<PushEndpointLockState> {
    let key = (actor_id, endpoint.to_string());
    if let Ok(guard) = locks.read()
        && let Some(lock) = guard.get(&key)
    {
        return lock.clone();
    }
    let mut guard = locks.write().unwrap_or_else(|e| e.into_inner());
    guard
        .entry(key)
        .or_insert_with(|| Arc::new(PushEndpointLockState::new()))
        .clone()
}

fn push_endpoint_lock_for(locks: &PushEndpointLocks, endpoint: &str) -> Arc<Mutex<()>> {
    if let Ok(guard) = locks.read()
        && let Some(lock) = guard.get(endpoint)
    {
        return lock.clone();
    }
    let mut guard = locks.write().unwrap_or_else(|e| e.into_inner());
    guard
        .entry(endpoint.to_string())
        .or_insert_with(|| Arc::new(Mutex::new(())))
        .clone()
}

struct RegDoneGuard {
    tx: watch::Sender<bool>,
    registry: Arc<ActivePushRegistrations>,
}

impl Drop for RegDoneGuard {
    fn drop(&mut self) {
        let _ = self.tx.send(true);
        let mut reg = self.registry.lock().unwrap_or_else(|e| e.into_inner());
        reg.retain(|(_, _, rx)| !*rx.borrow());
    }
}

fn is_ambiguous_push_commit_error(err: &DomainError) -> bool {
    matches!(
        err,
        DomainError::Network(_) | DomainError::Unavailable(_) | DomainError::Protocol(_)
    )
}

enum SlotState {
    Idle,
    Running(InFlightResultRx),
    /// Permanently stores a terminal outcome (`Ok(())` or non-retryable `Err(Unauthenticated)`
    /// that removed the entry from its queue) so any overlapping follower that snapshotted the
    /// entry before removal still receives the exact terminal result instead of `Ok(())`.
    Done(DomainResult<()>),
}

enum ClaimOutcome {
    Claimed(InFlightCompletionGuard),
    Running(InFlightResultRx),
    Done(DomainResult<()>),
}

struct InFlightSlot {
    state: StdMutex<SlotState>,
}

impl InFlightSlot {
    fn new() -> Arc<Self> {
        Arc::new(Self {
            state: StdMutex::new(SlotState::Idle),
        })
    }

    fn new_claimed() -> (Arc<Self>, InFlightCompletionGuard) {
        let (tx, rx) = watch::channel(None);
        let slot = Arc::new(Self {
            state: StdMutex::new(SlotState::Running(rx)),
        });
        let guard = InFlightCompletionGuard {
            slot: slot.clone(),
            tx: Some(tx),
        };
        (slot, guard)
    }

    /// Attempts to claim execution of this entry; returns `Running(rx)` if another task is
    /// actively executing it, or `Done(res)` if a prior runner already reached a terminal result.
    fn try_claim(self: &Arc<Self>) -> ClaimOutcome {
        let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
        match &*guard {
            SlotState::Idle => {
                let (tx, rx) = watch::channel(None);
                *guard = SlotState::Running(rx);
                ClaimOutcome::Claimed(InFlightCompletionGuard {
                    slot: self.clone(),
                    tx: Some(tx),
                })
            }
            SlotState::Running(rx) => ClaimOutcome::Running(rx.clone()),
            SlotState::Done(res) => ClaimOutcome::Done(res.clone()),
        }
    }
}

struct InFlightCompletionGuard {
    slot: Arc<InFlightSlot>,
    tx: Option<watch::Sender<Option<DomainResult<()>>>>,
}

impl InFlightCompletionGuard {
    /// Finishes the run. Pass `terminal = true` whenever the entry was removed from its queue
    /// (`Ok(())` or non-retryable `Err(Unauthenticated)`) so followers never miss the outcome.
    fn finish(mut self, res: &DomainResult<()>, terminal: bool) {
        {
            let mut guard = self.slot.state.lock().unwrap_or_else(|e| e.into_inner());
            *guard = if terminal {
                SlotState::Done(res.clone())
            } else {
                SlotState::Idle
            };
        }
        if let Some(tx) = self.tx.take() {
            let _ = tx.send(Some(res.clone()));
        }
    }
}

impl Drop for InFlightCompletionGuard {
    fn drop(&mut self) {
        if self.tx.is_some() {
            let mut guard = self.slot.state.lock().unwrap_or_else(|e| e.into_inner());
            *guard = SlotState::Idle;
            let _ = self.tx.take();
        }
    }
}

async fn wait_inflight_result(mut rx: InFlightResultRx) -> Option<DomainResult<()>> {
    loop {
        if let Some(res) = rx.borrow().clone() {
            return Some(res);
        }
        if rx.changed().await.is_err() {
            return rx.borrow().clone();
        }
    }
}

#[derive(Clone)]
enum PushCleanupTokens {
    Logout(Arc<LogoutTokenProvider>),
    Static(String),
}

struct PendingPushUnsubscribe {
    seq: u64,
    session_id: Uuid,
    endpoint: String,
    tokens: PushCleanupTokens,
    in_flight: Arc<InFlightSlot>,
}

type PendingPushUnsubscribes = HashMap<PushSubKey, PendingPushUnsubscribe>;

#[derive(Clone)]
struct UnconfirmedPushSpec {
    endpoint: String,
    /// Globally unique tag `[alkemio-reg:<uuid>]` embedded in `subscribePush`'s `userAgent`.
    /// Read-only `viewer.pushSubscriptions` matches this exact tag to verify whether THIS
    /// specific registration attempt committed and is still owned by this actor — NEVER
    /// replaying `subscribePush`, NEVER evicting another device at `max_subscriptions_per_user`,
    /// and NEVER overwriting another account's registration.
    reg_tag: String,
}

type PushUnconfirmedKey = (ActorId, Uuid);

struct PendingUnconfirmedPushCleanup {
    seq: u64,
    session_id: Uuid,
    spec: UnconfirmedPushSpec,
    tokens: PushCleanupTokens,
    in_flight: Arc<InFlightSlot>,
}

type PendingUnconfirmedPushCleanups = HashMap<PushUnconfirmedKey, PendingUnconfirmedPushCleanup>;

#[derive(Clone)]
struct PendingMatrixLogout {
    seq: u64,
    session: AuthSession,
    provider: Arc<LogoutTokenProvider>,
    call_creds: Vec<LiveKitJoinCredentials>,
    queued_pushes: Vec<(PushSubKey, u64)>,
    queued_unconfirmed: Vec<(PushUnconfirmedKey, u64)>,
    in_flight: Arc<InFlightSlot>,
    /// Written ONLY when `cleanup_matrix.logout()` confirms `Ok(())` (never on `Unauthenticated`
    /// or transient failures), bound strictly to this logout entry.
    confirmed_session: Arc<StdMutex<Option<AuthSession>>>,
}

/// Handle representing a single sign-out operation started by [`MessengerEngine::begin_logout`].
///
/// Binds retries strictly to this specific logout entry's `matrix_seq` / `actor_id` and preserves
/// its confirmed revoked [`AuthSession`] across transient retries (e.g. if Matrix `/logout`
/// succeeded on attempt 1 while a late orphan push unsubscribe failed and is retried on attempt 2,
/// or if another session signs in and queues a logout concurrently).
#[derive(Clone)]
pub struct LogoutHandle {
    engine_id: Uuid,
    actor_id: Option<ActorId>,
    session_id: Option<Uuid>,
    matrix_seq: Option<u64>,
    confirmed_session: Option<Arc<StdMutex<Option<AuthSession>>>>,
}

struct ActiveCall {
    creds: LiveKitJoinCredentials,
    heartbeat: Option<WorkerHandle>,
    /// Signalled (`true`) on hangup, rejoin, room leave, logout, or shutdown to abort any
    /// in-flight `send_call_notify` immediately without holding `call_lock`.
    cancel_tx: watch::Sender<bool>,
}

impl Drop for ActiveCall {
    fn drop(&mut self) {
        let _ = self.cancel_tx.send(true);
    }
}

/// Platform-independent Alkemio core ("TDLib in Rust").
/// Owns account-scoped local SQLite state, crash-safe optimistic outbox, LRU media cache,
/// Sliding Sync loop with gap-free timeline reconciliation, Matrix + GraphQL coordination,
/// LiveKit call heartbeats, and reactive events.
struct PendingAuthFlow {
    metadata: AuthMetadata,
    request: AuthorizationRequest,
    oidc_config: OidcConfig,
    attempt_seq: u64,
}

pub struct MessengerEngine {
    engine_id: Uuid,
    config: EngineConfig,
    http: reqwest::Client,
    oidc: OidcClient,
    tokens: Arc<TokenManager>,
    /// Serializes session activation, sync start/stop, and logout so workers and credentials
    /// always transition atomically with no race conditions.
    lifecycle_lock: Arc<Mutex<()>>,
    /// Serializes call join/rejoin/leave operations so concurrent joins cannot arm
    /// duplicate MSC4140 timers for the same device state key.
    call_lock: Mutex<()>,
    /// Per-endpoint locks serializing `register_push_token` (`subscribePush` + immediate orphan
    /// cleanup) AND unconfirmed-endpoint recovery for the SAME device endpoint (`push.sql:16`
    /// upserts by endpoint), so a stalled registration or orphan cleanup for endpoint A NEVER
    /// blocks another account registering endpoint B.
    push_endpoint_locks: Arc<PushEndpointLocks>,
    /// Tracks active detached `register_push_token` tasks so a logged-out retry `logout()`
    /// waits for in-flight registrations to install or queue orphan cleanup before returning.
    active_push_registrations: Arc<ActivePushRegistrations>,
    /// Per-actor push locks serializing `subscribePush` with delayed logout / displaced
    /// `unsubscribePush` for the SAME actor, so a stalled GraphQL unsubscribe for an old
    /// account can NEVER block a newer account's `register_push_token()` or `logout()`.
    push_locks: Arc<PushLocks>,
    /// Account-scoped store mirror for synchronous <16ms cached UI reads, paired with its
    /// owning monotonic `session_epoch`. Populated only after authenticated session activation
    /// and cleared on logout / shutdown.
    active_store: ActiveStoreSlot,
    /// Currently active session epoch (`0` when signed out or shut down). Checked lock-free by
    /// [`CoreEventBus`] / [`CoreEventReceiver`] so stale session events are never observed.
    active_session_epoch: Arc<AtomicU64>,
    next_session_epoch: Arc<AtomicU64>,
    /// Monotonic lifecycle sequence bumped under `lifecycle_lock` on every session activation,
    /// sign-out, and forced shutdown so `SessionChanged` can be broadcast AFTER releasing
    /// `lifecycle_lock` without stale transitions ever overtaking newer ones.
    lifecycle_seq: Arc<AtomicU64>,
    runtime: Arc<RwLock<Option<Arc<ActiveRuntime>>>>,
    pending_auth: Arc<RwLock<Option<PendingAuthFlow>>>,
    /// Monotonic counter incremented by `begin_login()`, `logout()`, and terminal `shutdown()`
    /// (atomically with `pending_auth`) so a stalled discovery or in-flight code exchange can
    /// never overwrite a newer flow or commit credentials after sign-out or shutdown.
    auth_seq: Arc<AtomicU64>,
    /// Set atomically once terminal `shutdown()` / `force_shutdown()` commits.
    shut_down: Arc<AtomicBool>,
    /// Broadcast signal set to `true` on terminal shutdown / `force_shutdown()` so in-flight
    /// background lookups (e.g. `actor_avatar_mxc`) abort immediately without holding engine refs.
    shutdown_tx: Arc<watch::Sender<bool>>,
    /// Non-zero while graceful `shutdown()` is draining in-flight `complete_login()` exchanges;
    /// reverts to 0 if graceful shutdown fails, times out, or is cancelled.
    closing_login_waiters: Arc<AtomicUsize>,
    /// Count of active `complete_login()` code exchanges / post-exchange revocations so graceful
    /// `shutdown()` never exits while a newly activated Matrix device is unrevoked.
    active_login_exchanges: Arc<watch::Sender<usize>>,
    /// Aborted-login grants whose `POST /_matrix/client/v3/logout` failed transiently (5xx /
    /// transport); retried on graceful `shutdown()` (including refresh fallback if the access
    /// token expired) without removing entries until revocation succeeds.
    pending_login_revocations: Arc<Mutex<Vec<PendingLoginRevocation>>>,
    /// Rejected login grants whose `SESSION_HEAD_KEY` write failed uncertainly AND whose
    /// immediate rollback failed; retained until `TokenManager` confirms `RestoreHead` rolled
    /// back the selector (at which point they promote into `pending_login_revocations`), so
    /// we NEVER revoke a restorable credential AND NEVER leak a rolled-back live grant.
    deferred_uncertain_login_revocations: Arc<Mutex<DeferredRevocationQueue>>,
    /// Set if an in-flight `exchange_code` failed with an ambiguous transport/5xx error (never
    /// returning a bearer to revoke) so graceful `shutdown()` surfaces the risk to the quit prompt.
    ambiguous_login_activation: Arc<AtomicBool>,
    sync_worker: Arc<RwLock<Option<WorkerHandle>>>,
    outbox_notify: Arc<Notify>,
    outbox_worker: Arc<RwLock<Option<WorkerHandle>>>,
    active_calls: Arc<RwLock<HashMap<RoomId, ActiveCall>>>,
    /// All active push subscriptions registered by the current session, keyed by `(ActorId, Uuid)`
    /// -> endpoint string so registering a second endpoint NEVER drops cleanup ownership of the first.
    active_push_subscriptions: Arc<RwLock<ActivePushSubscriptions>>,
    /// Ambiguous `subscribePush` attempts (possibly committed on `server-go` before the HTTP
    /// response was lost) during the active session, keyed by `(ActorId, reg_id)` for read-only
    /// verification via `viewer.pushSubscriptions`.
    active_unconfirmed_endpoints: Arc<RwLock<HashMap<PushUnconfirmedKey, UnconfirmedPushSpec>>>,
    /// Monotonic sequence counter tagging queued push unsubscribes so an earlier logout or
    /// background switch cleanup can never delete or downgrade a newer logout's entry.
    push_seq: Arc<AtomicU64>,
    /// Subscriptions whose `unsubscribePush` is pending or failed (e.g. 503 / cancellation)
    /// during logout, orphan registration cleanup, or direct cross-account switch, keyed by
    /// `(ActorId, Uuid)` so an owner change on the same subscription UUID never suppresses the
    /// new owner's cleanup.
    pending_push_unsubscribes: Arc<Mutex<PendingPushUnsubscribes>>,
    /// Unconfirmed registrations whose `subscribePush` response was lost and must be verified via
    /// read-only `viewer.pushSubscriptions` (matching `[alkemio-reg:<uuid>]` in `userAgent`) and
    /// unsubscribed on logout / switch when not actively owned. See ADR-0006 and
    /// `alkem-io/server-go#270` for the documented server-side protocol boundary.
    pending_unconfirmed_push_cleanups: Arc<Mutex<PendingUnconfirmedPushCleanups>>,
    /// Matrix device logouts (plus any drained call leaves) persisted before releasing
    /// `lifecycle_lock` so cancelling `logout()` mid-flight never strands a live Matrix grant.
    pending_matrix_logouts: Arc<Mutex<Vec<PendingMatrixLogout>>>,
    /// Subscriptions already deleted by an in-flight `register_push_token`'s orphan cleanup
    /// while `logout()` was waiting on `push_lock`, keyed by `(ActorId, Uuid)`.
    completed_orphan_unsubscribes: Arc<Mutex<HashSet<PushSubKey>>>,
    /// Engine-lifetime lock serializing all timeline reconciliation passes (background sync
    /// worker + manual `reconcile_pending_rooms()`) even across sign-out / re-sign-in as the
    /// same actor on the same account SQLite database.
    reconcile_lock: Arc<Mutex<()>>,
    /// Independent engine-lifetime lock serializing authoritative `GET .../account_data/m.fully_read`
    /// recheck probes so a stalled probe NEVER holds `reconcile_lock` or delays timeline batches.
    recheck_lock: Arc<Mutex<()>>,
    /// Independent engine-lifetime lock serializing out-of-lock `/relations/.../m.replace`
    /// authoritative edit refreshes so a 503 or stalled edit lookup NEVER blocks already-fetched
    /// timeline commits or holds `reconcile_lock` across rooms.
    edit_refresh_lock: Arc<Mutex<()>>,
    /// Engine-lifetime notifier waking the background edit-refresh worker from reconciliation or
    /// tombstone rejections on foreground history/thread/reaction reads.
    reconcile_notify: Arc<Notify>,
    edit_refresh_notify: Arc<Notify>,
    /// Per-(room, target) weak lock table serializing concurrent `toggle_reaction` calls on the
    /// same message across `/relations` read, `/send` or `/redact` write, and `/event` parent
    /// refresh so neither rapid double-clicks nor different-emoji clicks can race or overwrite
    /// newer parent-event aggregates in SQLite.
    reaction_toggle_locks: ReactionToggleLocks,
    /// Engine-lifetime monotonic counter for `RoomInterest` lease IDs so a stale view from an
    /// earlier session can never collide with or release a lease acquired after re-login.
    next_room_interest_lease: Arc<AtomicU64>,
    events: CoreEventBus,
    /// Exclusive in-process + cross-process lock on `<data_dir>/.amsg-engine.lock` enforcing
    /// single-writer ownership across both processes and builds sharing the same data directory.
    /// single active `MessengerEngine` ownership per data directory.
    _dir_lock: EngineDirLock,
    #[cfg(test)]
    before_shutdown_lifecycle_lock: TestBarrier,
    #[cfg(test)]
    before_media_stage_blocking: TestBarrier,
    #[cfg(test)]
    before_mark_room_read_commit: TestBarrier,
    #[cfg(test)]
    before_mark_room_read_broadcast: TestBarrier,
}

type ActiveStoreSlot = Arc<StdRwLock<Option<(u64, Arc<LocalStore>)>>>;
type ReactionToggleLocks = Arc<StdMutex<HashMap<(RoomId, MessageId), std::sync::Weak<Mutex<()>>>>>;

#[cfg(test)]
type TestBarrier = Arc<StdMutex<Option<(oneshot::Sender<()>, oneshot::Receiver<()>)>>>;

struct EngineDirLock {
    key: PathBuf,
    _file: std::fs::File,
}

fn active_engine_dirs() -> &'static StdMutex<HashSet<PathBuf>> {
    static ACTIVE_DIRS: std::sync::OnceLock<StdMutex<HashSet<PathBuf>>> =
        std::sync::OnceLock::new();
    ACTIVE_DIRS.get_or_init(|| StdMutex::new(HashSet::new()))
}

impl EngineDirLock {
    fn acquire(data_dir: &std::path::Path) -> DomainResult<Self> {
        std::fs::create_dir_all(data_dir).map_err(|e| {
            DomainError::Storage(format!(
                "create engine data dir {}: {e}",
                data_dir.display()
            ))
        })?;
        let canonical = std::fs::canonicalize(data_dir).unwrap_or_else(|_| data_dir.to_path_buf());
        // Preserve the original lock filename across the `amsg` -> `alkemio` rename so old and
        // new builds pointed at the same data directory contend on the exact same OS lock.
        let lock_path = canonical.join(".amsg-engine.lock");
        let file = std::fs::OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .truncate(false)
            .open(&lock_path)
            .map_err(|e| {
                DomainError::Storage(format!("open engine lock {}: {e}", lock_path.display()))
            })?;
        match file.try_lock() {
            Ok(()) => {}
            Err(std::fs::TryLockError::WouldBlock) => {
                return Err(DomainError::Unavailable(format!(
                    "data directory {} is already in use by another Alkemio instance",
                    canonical.display()
                )));
            }
            Err(std::fs::TryLockError::Error(e)) => {
                return Err(DomainError::Storage(format!(
                    "lock engine dir {}: {e}",
                    lock_path.display()
                )));
            }
        }
        let mut guard = active_engine_dirs()
            .lock()
            .map_err(|_| DomainError::Storage("engine dir lock registry poisoned".into()))?;
        if !guard.insert(canonical.clone()) {
            return Err(DomainError::Unavailable(format!(
                "data directory {} is already in use by another Alkemio instance",
                canonical.display()
            )));
        }
        Ok(Self {
            key: canonical,
            _file: file,
        })
    }
}

impl Drop for EngineDirLock {
    fn drop(&mut self) {
        if let Ok(mut guard) = active_engine_dirs().lock() {
            guard.remove(&self.key);
        }
    }
}

impl MessengerEngine {
    pub fn new(config: EngineConfig, secure_store: Arc<dyn SecureStore>) -> DomainResult<Self> {
        let dir_lock = EngineDirLock::acquire(&config.data_dir)?;
        let http = build_core_http_client()?;
        let oidc = OidcClient::hardened()?;
        let tokens = Arc::new(TokenManager::new(
            oidc.clone(),
            config.oidc.clone(),
            secure_store,
        )?);
        let shut_down = Arc::new(AtomicBool::new(false));
        let active_session_epoch = Arc::new(AtomicU64::new(0));
        let lifecycle_seq = Arc::new(AtomicU64::new(0));
        let events = CoreEventBus::new(
            512,
            shut_down.clone(),
            active_session_epoch.clone(),
            lifecycle_seq.clone(),
        );

        Ok(Self {
            engine_id: Uuid::new_v4(),
            config,
            http,
            oidc,
            tokens,
            lifecycle_lock: Arc::new(Mutex::new(())),
            call_lock: Mutex::new(()),
            push_endpoint_locks: Arc::new(StdRwLock::new(HashMap::new())),
            active_push_registrations: Arc::new(StdMutex::new(Vec::new())),
            push_locks: Arc::new(StdRwLock::new(HashMap::new())),
            active_store: Arc::new(StdRwLock::new(None)),
            active_session_epoch,
            next_session_epoch: Arc::new(AtomicU64::new(1)),
            lifecycle_seq,
            runtime: Arc::new(RwLock::new(None)),
            pending_auth: Arc::new(RwLock::new(None)),
            auth_seq: Arc::new(AtomicU64::new(0)),
            shut_down,
            shutdown_tx: Arc::new(watch::channel(false).0),
            closing_login_waiters: Arc::new(AtomicUsize::new(0)),
            active_login_exchanges: Arc::new(watch::channel(0).0),
            pending_login_revocations: Arc::new(Mutex::new(Vec::new())),
            deferred_uncertain_login_revocations: Arc::new(Mutex::new(
                DeferredRevocationQueue::default(),
            )),
            ambiguous_login_activation: Arc::new(AtomicBool::new(false)),
            sync_worker: Arc::new(RwLock::new(None)),
            outbox_notify: Arc::new(Notify::new()),
            outbox_worker: Arc::new(RwLock::new(None)),
            active_calls: Arc::new(RwLock::new(HashMap::new())),
            active_push_subscriptions: Arc::new(RwLock::new(HashMap::new())),
            active_unconfirmed_endpoints: Arc::new(RwLock::new(HashMap::new())),
            push_seq: Arc::new(AtomicU64::new(0)),
            pending_push_unsubscribes: Arc::new(Mutex::new(HashMap::new())),
            pending_unconfirmed_push_cleanups: Arc::new(Mutex::new(HashMap::new())),
            pending_matrix_logouts: Arc::new(Mutex::new(Vec::new())),
            completed_orphan_unsubscribes: Arc::new(Mutex::new(HashSet::new())),
            reconcile_lock: Arc::new(Mutex::new(())),
            recheck_lock: Arc::new(Mutex::new(())),
            edit_refresh_lock: Arc::new(Mutex::new(())),
            reconcile_notify: Arc::new(Notify::new()),
            edit_refresh_notify: Arc::new(Notify::new()),
            reaction_toggle_locks: Arc::new(StdMutex::new(HashMap::new())),
            next_room_interest_lease: Arc::new(AtomicU64::new(1)),
            events,
            _dir_lock: dir_lock,
            #[cfg(test)]
            before_shutdown_lifecycle_lock: Arc::new(StdMutex::new(None)),
            #[cfg(test)]
            before_media_stage_blocking: Arc::new(StdMutex::new(None)),
            #[cfg(test)]
            before_mark_room_read_commit: Arc::new(StdMutex::new(None)),
            #[cfg(test)]
            before_mark_room_read_broadcast: Arc::new(StdMutex::new(None)),
        })
    }

    pub fn try_subscribe(&self) -> DomainResult<CoreEventReceiver> {
        self.events.try_subscribe()
    }

    pub fn subscribe(&self) -> CoreEventReceiver {
        self.events.subscribe()
    }

    // ---- Authentication & Session Lifecycle ----

    pub fn is_closing_or_shut_down(&self) -> bool {
        self.shut_down.load(Ordering::Acquire)
            || self.closing_login_waiters.load(Ordering::Acquire) > 0
    }

    pub async fn begin_login(&self) -> DomainResult<AuthorizationRequest> {
        self.begin_login_with_oidc(self.config.oidc.clone()).await
    }

    /// Starts an OAuth 2.0 PKCE login flow using an explicit per-attempt `redirect_uri`
    /// (e.g., an ephemeral RFC 8252 loopback listener `http://127.0.0.1:<port>/callback`
    /// on Linux/Windows desktop) without recreating the engine.
    pub async fn begin_login_with_redirect(
        &self,
        redirect_uri: Url,
    ) -> DomainResult<AuthorizationRequest> {
        let mut oidc = self.config.oidc.clone();
        oidc.redirect_uri = redirect_uri;
        self.begin_login_with_oidc(oidc).await
    }

    /// Cancels any pending OAuth login flow and advances `auth_seq` so an in-flight
    /// discovery or stale callback cannot publish or exchange an authorization code.
    pub async fn cancel_login(&self) {
        let mut guard = self.pending_auth.write().await;
        *guard = None;
        self.auth_seq.fetch_add(1, Ordering::AcqRel);
    }

    async fn begin_login_with_oidc(&self, oidc: OidcConfig) -> DomainResult<AuthorizationRequest> {
        let attempt_seq = {
            let mut guard = self.pending_auth.write().await;
            if self.is_closing_or_shut_down() {
                return Err(DomainError::Unavailable("engine is shutting down".into()));
            }
            // Atomically clear any previous pending flow when advancing `auth_seq` so a
            // callback for the older attempt cannot exchange a code while discovery runs.
            *guard = None;
            self.auth_seq.fetch_add(1, Ordering::AcqRel) + 1
        };
        let metadata = self.oidc.discover(&self.config.homeserver_url).await?;
        let device_id = DeviceId::generate();
        let req = self
            .oidc
            .build_authorization_request(&metadata, &oidc, device_id)?;

        // Check-and-publish under `pending_auth`'s write lock so a stalled discovery can never
        // overwrite a newer `begin_login()`, `cancel_login()`, `logout()`, or terminal `shutdown()`.
        let mut guard = self.pending_auth.write().await;
        if self.is_closing_or_shut_down() {
            return Err(DomainError::Unavailable("engine is shutting down".into()));
        }
        if self.auth_seq.load(Ordering::Acquire) != attempt_seq {
            return Err(DomainError::Unauthenticated(
                "login flow superseded by logout or newer login".into(),
            ));
        }
        *guard = Some(PendingAuthFlow {
            metadata,
            request: req.clone(),
            oidc_config: oidc,
            attempt_seq,
        });
        Ok(req)
    }

    /// Completes OAuth 2.0 PKCE sign-in and verifies the authenticated Matrix user & device
    /// via `GET /_matrix/client/v3/account/whoami` (requiring `device_id` to match) before
    /// activating the session.
    pub async fn complete_login(
        &self,
        code: &str,
        returned_state: &str,
    ) -> DomainResult<AuthSession> {
        // Validate shutdown, sequence, and `returned_state` BEFORE removing `pending_auth`
        // or calling `exchange_code` (which activates a live Matrix device on `server-go`),
        // and arm `LoginExchangeGuard` under `pending_auth.write()` so graceful `shutdown()`
        // always observes and drains this exchange.
        let (pending, mut login_guard) = {
            let mut guard = self.pending_auth.write().await;
            if self.is_closing_or_shut_down() {
                return Err(DomainError::Unavailable("engine is shutting down".into()));
            }
            match guard.as_ref() {
                None => {
                    return Err(DomainError::Unauthenticated("no pending login flow".into()));
                }
                Some(flow) if flow.attempt_seq != self.auth_seq.load(Ordering::Acquire) => {
                    *guard = None;
                    return Err(DomainError::Unauthenticated(
                        "login flow superseded by logout or newer login".into(),
                    ));
                }
                Some(flow) if flow.request.state != returned_state => {
                    return Err(DomainError::Unauthenticated("OAuth state mismatch".into()));
                }
                Some(_) => {
                    let flow = guard.take().expect("checked Some above");
                    let login_guard = LoginExchangeGuard::new(
                        self.active_login_exchanges.clone(),
                        self.ambiguous_login_activation.clone(),
                    );
                    (flow, login_guard)
                }
            }
        };

        let PendingAuthFlow {
            metadata,
            request: pending,
            oidc_config,
            attempt_seq,
        } = pending;

        let token_resp = match self
            .oidc
            .exchange_code_typed(&metadata, &oidc_config, code, &pending.pkce_verifier)
            .await
        {
            Ok(resp) => {
                login_guard.mark_exchange_resolved();
                resp
            }
            Err(TokenEndpointError::InvalidGrant) => {
                // Only HTTP 400 `error == "invalid_grant"` confirms Hydra rejected the code
                // without activating a device; any other error or future drop leaves
                // `login_guard.in_exchange == true`, setting the sticky quit warning in `Drop`.
                login_guard.mark_exchange_resolved();
                return Err(TokenEndpointError::InvalidGrant.into_domain_error());
            }
            Err(TokenEndpointError::PreDispatchNetwork(msg)) => {
                // Connection failed before any HTTP request bytes reached Hydra, so no
                // device grant could have been activated.
                login_guard.mark_exchange_resolved();
                return Err(DomainError::Network(msg));
            }
            Err(TokenEndpointError::Other(err)) => {
                return Err(err);
            }
        };

        let grant_state = Arc::new(Mutex::new(LoginGrantState {
            access_token: token_resp.access_token.clone(),
            refresh_token: token_resp.refresh_token.clone(),
            metadata: metadata.clone(),
        }));

        // Arm a cancel-safe revocation guard immediately after `exchange_code`: any error or
        // future drop before credential commit revokes this Matrix grant on `/v3/logout`
        // (refreshing if needed) while keeping `login_guard` alive until revocation finishes.
        let mut revoke_guard = RevokeTokenGuard::new(
            self.http.clone(),
            self.oidc.clone(),
            oidc_config,
            self.config.homeserver_url.clone(),
            grant_state,
            login_guard,
            self.pending_login_revocations.clone(),
            self.ambiguous_login_activation.clone(),
        );

        if self.is_closing_or_shut_down() {
            revoke_guard.revoke_now().await;
            return Err(DomainError::Unavailable("engine is shutting down".into()));
        }
        if self.auth_seq.load(Ordering::Acquire) != attempt_seq {
            revoke_guard.revoke_now().await;
            return Err(DomainError::Unauthenticated(
                "login flow superseded by logout or newer login".into(),
            ));
        }

        let codec = match MatrixIdCodec::new(&self.config.server_name) {
            Ok(c) => c,
            Err(err) => {
                revoke_guard.revoke_now().await;
                return Err(err);
            }
        };
        let whoami = match fetch_whoami(
            &self.http,
            &self.config.homeserver_url,
            &codec,
            &token_resp.access_token,
        )
        .await
        {
            Ok(w) => w,
            Err(err) => {
                revoke_guard.revoke_now().await;
                return Err(err);
            }
        };

        if whoami.device_id != pending.device_id {
            revoke_guard.revoke_now().await;
            return Err(DomainError::Unauthenticated(format!(
                "whoami device mismatch: expected {}, got {}",
                pending.device_id.as_str(),
                whoami.device_id.as_str()
            )));
        }

        let now = now_secs();
        let session = AuthSession {
            homeserver_url: self.config.homeserver_url.clone(),
            graphql_url: self.config.graphql_url.clone(),
            server_name: self.config.server_name.clone(),
            actor_id: whoami.actor_id,
            matrix_user_id: whoami.matrix_user_id,
            device_id: whoami.device_id,
            access_token: token_resp.access_token,
            refresh_token: token_resp.refresh_token,
            expires_at_unix_secs: token_resp.expires_in.map(|s| now + s as i64),
        };

        let lifecycle_guard = self.lifecycle_lock.clone().lock_owned().await;
        let _ = self
            .activate_session_locked(
                lifecycle_guard,
                session.clone(),
                true,
                Some(LoginCommitContext {
                    attempt_seq,
                    metadata,
                    revoke_guard,
                }),
            )
            .await?;
        Ok(session)
    }

    /// Directly activates a pre-obtained `AuthSession` (useful for dev prototyping and tests).
    pub async fn login_with_session(&self, session: AuthSession) -> DomainResult<()> {
        self.activate_session(session).await
    }

    pub async fn restore_session(&self) -> DomainResult<Option<AuthSession>> {
        let lifecycle_guard = self.lifecycle_lock.clone().lock_owned().await;
        if self.shut_down.load(Ordering::Acquire) {
            return Err(DomainError::Unavailable("engine is shut down".into()));
        }
        // If a session is already active in memory, return it directly without re-reading
        // an older SecureStore snapshot or bumping generation (preserving any in-flight
        // Hydra refresh-token rotation).
        if self.runtime.read().await.is_some()
            && let Some(active) = self.tokens.current_session().await
        {
            return Ok(Some(active));
        }
        let tokens_for_read = self.tokens.clone();
        let Some(session) =
            tokio::task::spawn_blocking(move || tokens_for_read.read_stored_session())
                .await
                .map_err(|e| DomainError::Storage(format!("restore read task panicked: {e}")))??
        else {
            return Ok(None);
        };
        let activated = self
            .activate_session_locked(lifecycle_guard, session, false, None)
            .await?;
        Ok(Some(activated))
    }

    /// Forces an OAuth refresh on the currently active session without reinstalling any
    /// previous credential snapshot (used by live verification harnesses).
    pub async fn force_refresh(&self) -> DomainResult<AuthSession> {
        self.tokens.force_refresh_current().await
    }

    async fn activate_session(&self, session: AuthSession) -> DomainResult<()> {
        let lifecycle_guard = self.lifecycle_lock.clone().lock_owned().await;
        let _ = self
            .activate_session_locked(lifecycle_guard, session, true, None)
            .await?;
        Ok(())
    }

    async fn activate_session_locked(
        &self,
        lifecycle_guard: OwnedMutexGuard<()>,
        session: AuthSession,
        persist_to_store: bool,
        mut login_ctx: Option<LoginCommitContext>,
    ) -> DomainResult<AuthSession> {
        // 1. Perform ALL fallible setup BEFORE mutating credentials or stopping the active
        //    session's workers: reject terminal shutdown, enforce exact deployment match against
        //    `EngineConfig`, open the deployment+actor-scoped account store, and validate Matrix.
        let prep: DomainResult<(Arc<LocalStore>, PathBuf, MatrixIdCodec)> = async {
            if self.shut_down.load(Ordering::Acquire)
                || (login_ctx.is_some() && self.is_closing_or_shut_down())
            {
                return Err(DomainError::Unavailable("engine is shutting down".into()));
            }
            if session.homeserver_url != self.config.homeserver_url
                || session.graphql_url != self.config.graphql_url
                || session.server_name != self.config.server_name
            {
                return Err(DomainError::InvalidConfig(format!(
                    "session belongs to homeserver={} graphql={} server_name={}, which does not match configured homeserver={} graphql={} server_name={}",
                    session.homeserver_url,
                    session.graphql_url,
                    session.server_name,
                    self.config.homeserver_url,
                    self.config.graphql_url,
                    self.config.server_name
                )));
            }
            let account_dir = account_storage_dir(
                &self.config.data_dir,
                &session.homeserver_url,
                &session.graphql_url,
                &session.server_name,
                session.actor_id,
            );
            let store = Arc::new(LocalStore::open_with_shutdown_flag(
                &account_dir,
                self.config.media_cache_max_bytes,
                self.shut_down.clone(),
            )?);
            let matrix_dir = account_dir.join("matrix-store");
            let codec = MatrixAdapter::validate_store(&session, &matrix_dir).await?;
            Ok((store, matrix_dir, codec))
        }
        .await;
        let (store, matrix_dir, codec) = match prep {
            Ok(ok) => ok,
            Err(err) => {
                // Release `lifecycle_lock` BEFORE remote revocation so a stalled `/v3/logout`
                // can never block subsequent `logout()` or session activation.
                drop(lifecycle_guard);
                if let Some(ref mut ctx) = login_ctx {
                    ctx.revoke_guard.revoke_now().await;
                }
                return Err(err);
            }
        };

        // 2+3. Execute the commit (`set_session` or `restore_session`) AND the entire
        //      post-commit switchover inside a detached task that owns `lifecycle_guard`.
        //      Even if the caller drops/cancels the `activate_session` future while old
        //      workers are draining, the switchover runs to completion under `lifecycle_lock`
        //      so the engine can NEVER strand an old runtime paired with invalidated credentials.
        let tokens = self.tokens.clone();
        let pending_auth = self.pending_auth.clone();
        let auth_seq = self.auth_seq.clone();
        let shut_down = self.shut_down.clone();
        let ambiguous_login_activation = self.ambiguous_login_activation.clone();
        let sync_worker = self.sync_worker.clone();
        let outbox_worker = self.outbox_worker.clone();
        let outbox_notify = self.outbox_notify.clone();
        let runtime = self.runtime.clone();
        let active_store = self.active_store.clone();
        let active_session_epoch = self.active_session_epoch.clone();
        let next_session_epoch = self.next_session_epoch.clone();
        let next_room_interest_lease = self.next_room_interest_lease.clone();
        let lifecycle_seq = self.lifecycle_seq.clone();
        let active_calls = self.active_calls.clone();
        let active_push_subscriptions = self.active_push_subscriptions.clone();
        let active_unconfirmed_endpoints = self.active_unconfirmed_endpoints.clone();
        let push_seq = self.push_seq.clone();
        let push_locks = self.push_locks.clone();
        let pending_login_revocations = self.pending_login_revocations.clone();
        let deferred_uncertain_login_revocations =
            self.deferred_uncertain_login_revocations.clone();
        let oidc = self.oidc.clone();
        let oidc_config = self.config.oidc.clone();
        let homeserver_url = self.config.homeserver_url.clone();
        let pending_push_unsubscribes = self.pending_push_unsubscribes.clone();
        let pending_unconfirmed_push_cleanups = self.pending_unconfirmed_push_cleanups.clone();
        let completed_orphan_unsubscribes = self.completed_orphan_unsubscribes.clone();
        let events = self.events.clone();
        let http = self.http.clone();
        let graphql_url = self.config.graphql_url.clone();
        let outbox_retry_backoffs_ms = self.config.outbox_retry_backoffs_ms.clone();

        let commit_task = tokio::spawn(async move {
            let _lifecycle = lifecycle_guard;

            // Fence `shut_down`, `auth_seq` check, and atomic `(session, metadata)` commit under
            // `pending_auth.write()` so a concurrent `begin_login()`, `logout()`, or terminal
            // `shutdown()` cannot interleave between checks and credential commit.
            let (committed_session, generation, displaced_auth) = if let Some(mut ctx) = login_ctx {
                let commit_res: Result<_, ReplaceSessionError> = {
                    let _auth_guard = pending_auth.write().await;
                    if shut_down.load(Ordering::Acquire) {
                        Err(DomainError::Unavailable("engine is shut down".into()).into())
                    } else if auth_seq.load(Ordering::Acquire) != ctx.attempt_seq {
                        Err(DomainError::Unauthenticated(
                            "login cancelled by concurrent logout or newer login".into(),
                        )
                        .into())
                    } else {
                        tokens
                            .replace_session_with_metadata_checked(
                                session.clone(),
                                Some(ctx.metadata),
                            )
                            .await
                    }
                };
                match commit_res {
                    Ok((g, displaced)) => {
                        ctx.revoke_guard.disarm();
                        (session, g, displaced)
                    }
                    Err(err) => {
                        if let Some(slot_id) = err.uncertain_slot_id {
                            // Never revoke a credential that may have already become the
                            // selected restorable session on disk; register `(slot_id, grant_state)`
                            // BEFORE releasing `_lifecycle` and `login_guard` (and handle any
                            // already-consumed rollback notification via `reconciled_unmatched`)
                            // so neither `logout()` nor `shutdown()` can miss the handle.
                            let ready_now = if let Some((grant_state, login_guard)) =
                                ctx.revoke_guard.take_for_deferred_registration()
                            {
                                let ready = register_deferred_uncertain_login_revocation(
                                    slot_id,
                                    grant_state,
                                    &deferred_uncertain_login_revocations,
                                    &pending_login_revocations,
                                )
                                .await;
                                drop(login_guard);
                                ready
                            } else {
                                ambiguous_login_activation.store(true, Ordering::Release);
                                None
                            };
                            drop(_lifecycle);
                            if let Some(entry) = ready_now {
                                let http_bg = http.clone();
                                let oidc_bg = oidc.clone();
                                let oidc_cfg_bg = oidc_config.clone();
                                let hs_bg = homeserver_url.clone();
                                let pending_bg = pending_login_revocations.clone();
                                let amb_bg = ambiguous_login_activation.clone();
                                tokio::spawn(async move {
                                    let _ = execute_pending_login_revocation(
                                        entry,
                                        http_bg,
                                        oidc_bg,
                                        oidc_cfg_bg,
                                        hs_bg,
                                        pending_bg,
                                        amb_bg,
                                    )
                                    .await;
                                });
                            }
                        } else {
                            drop(_lifecycle);
                            ctx.revoke_guard.revoke_now().await;
                        }
                        return Err(err.error);
                    }
                }
            } else if persist_to_store {
                let (g, displaced) = tokens.replace_session(session.clone()).await?;
                (session, g, displaced)
            } else {
                let (s, g) = tokens.restore_matching_session(&session).await?;
                (s, g, None)
            };
            // If this displacement/restore reconciled an earlier `RestoreHead`, immediately
            // promote and spawn detached revocation for those now-non-restorable login grants.
            let promoted = promote_reconciled_login_revocations_into(
                &tokens,
                &deferred_uncertain_login_revocations,
                &pending_login_revocations,
            )
            .await;
            for entry in promoted {
                let http_bg = http.clone();
                let oidc_bg = oidc.clone();
                let oidc_cfg_bg = oidc_config.clone();
                let hs_bg = homeserver_url.clone();
                let pending_bg = pending_login_revocations.clone();
                let amb_bg = ambiguous_login_activation.clone();
                tokio::spawn(async move {
                    let _ = execute_pending_login_revocation(
                        entry,
                        http_bg,
                        oidc_bg,
                        oidc_cfg_bg,
                        hs_bg,
                        pending_bg,
                        amb_bg,
                    )
                    .await;
                });
            }
            let scoped_tokens = tokens.scoped_provider(generation);

            // Infallible post-commit switchover (zero `?` returns after credential commit):
            stop_workers(&sync_worker, &outbox_worker, &outbox_notify).await;

            match store.recover_in_flight_outbox() {
                Ok(recovered) if recovered > 0 => {
                    debug!(
                        actor = %committed_session.actor_id.0,
                        recovered,
                        "recovered in-flight outbox items on session activation"
                    );
                }
                Ok(_) => {}
                Err(err) => {
                    warn!(
                        actor = %committed_session.actor_id.0,
                        error = %err,
                        "best-effort in-flight outbox recovery failed"
                    );
                }
            }

            {
                let store_for_sweep = store.clone();
                let _ = tokio::task::spawn_blocking(move || match store_for_sweep.lock_outbox_media() {
                    Ok(_lock) => {
                        store_for_sweep.reclaim_orphaned_outbox_media();
                    }
                    Err(err) => {
                        warn!(error = %err, "skipped startup outbox media reclamation: lock failed");
                    }
                })
                .await;
            }

            let matrix = Arc::new(MatrixAdapter::from_validated(
                &committed_session,
                &matrix_dir,
                http.clone(),
                scoped_tokens.clone(),
                codec,
            ));
            let graphql =
                AlkemioGraphqlClient::new(http.clone(), graphql_url.clone(), scoped_tokens.clone());

            let session_epoch = next_session_epoch.fetch_add(1, Ordering::SeqCst);
            let rt = Arc::new(ActiveRuntime {
                session_id: Uuid::new_v4(),
                session_epoch,
                token_generation: generation,
                matrix,
                graphql,
                collab_tokens: scoped_tokens,
                documents: StdMutex::new(HashMap::new()),
                collab_journal_changed: Arc::new(Notify::new()),
                store: store.clone(),
                actor_id: committed_session.actor_id,
                cancel_tx: watch::channel(false).0,
                inflight_url_previews: Arc::new(StdMutex::new(HashMap::new())),
                room_reset_lock: Arc::new(Mutex::new(())),
                room_reset_state: Arc::new(StdMutex::new(HashMap::new())),
                active_transfers: Arc::new(StdMutex::new(HashMap::new())),
                next_transfer_attempt: Arc::new(AtomicU64::new(1)),
                archive_op_locks: Arc::new(StdMutex::new(HashMap::new())),
                mute_op_locks: Arc::new(StdMutex::new(HashMap::new())),
                marked_unread_op_locks: Arc::new(StdMutex::new(HashMap::new())),
                presence_sync_epoch: Arc::new(AtomicU64::new(0)),
                in_flight_actor_kinds: Arc::new(StdMutex::new(HashSet::new())),
                unresolvable_actor_kinds: Arc::new(StdMutex::new(HashSet::new())),
                room_interest_leases: Arc::new(StdMutex::new(HashMap::new())),
                room_interest_slots: Arc::new(StdMutex::new(HashMap::new())),
                publishing_draft_ids: Arc::new(StdMutex::new(HashSet::new())),
                published_draft_ids: Arc::new(StdMutex::new(HashSet::new())),
                live_context_tx: watch::channel(alkemio_domain::SpaceLiveContext::default()).0,
                startup_chat_folders_synced: AtomicBool::new(false),
                #[cfg(test)]
                archive_lock_wait_notify: Arc::new(StdMutex::new(None)),
            });

            // Atomically replace `runtime` + `active_store`, drain any previous session's
            // `active_calls`, and capture+queue ALL cross-account `active_push_subscriptions` and
            // `active_unconfirmed_endpoints` for cleanup under strict lock ordering.
            // Check `shut_down` both before and after installing `active_store` (and `store`
            // shares `self.shut_down` directly inside `sqlite3_commit_hook` / `is_retired()`), so
            // even a concurrent `force_shutdown()` whose `active_store.try_read()` hits this
            // writer atomically retires `store` before `force_shutdown()` returns!
            let (drained_calls, displaced_pushes, displaced_unconfirmed, lc_seq) = {
                let mut rt_guard = runtime.write().await;
                if shut_down.load(Ordering::SeqCst) {
                    store.retire_lock_free();
                    return Err(DomainError::Unavailable("engine is shut down".into()));
                }
                let prev = rt_guard.replace(rt.clone());
                if let Some(ref prev_rt) = prev {
                    prev_rt.store.retire_lock_free();
                    let _ = prev_rt.cancel_tx.send_replace(true);
                }
                active_session_epoch.store(rt.session_epoch, Ordering::SeqCst);
                let lc_seq = lifecycle_seq.fetch_add(1, Ordering::SeqCst) + 1;
                if let Ok(mut guard) = active_store.write() {
                    *guard = Some((rt.session_epoch, store.clone()));
                }
                if shut_down.load(Ordering::SeqCst) {
                    if let Ok(mut guard) = active_store.write() {
                        *guard = None;
                    }
                    *rt_guard = None;
                    active_session_epoch.store(0, Ordering::SeqCst);
                    lifecycle_seq.fetch_add(1, Ordering::SeqCst);
                    store.retire_lock_free();
                    let _ = rt.cancel_tx.send_replace(true);
                    return Err(DomainError::Unavailable("engine is shut down".into()));
                }
                let calls = if prev.is_some() {
                    active_calls.write().await.drain().map(|(_, c)| c).collect()
                } else {
                    Vec::new()
                };
                let mut old_pushes = Vec::new();
                let mut old_unconfirmed = Vec::new();
                if let Some(prev_rt) = prev
                    .as_ref()
                    .filter(|p| p.actor_id != committed_session.actor_id)
                {
                    let displaced_session_id = prev_rt.session_id;
                    let mut push_guard = active_push_subscriptions.write().await;
                    let drained_subs: Vec<(PushSubKey, String)> = push_guard.drain().collect();
                    let mut pending = pending_push_unsubscribes.lock().await;
                    let mut completed = completed_orphan_unsubscribes.lock().await;
                    for ((old_actor, old_id), endpoint) in drained_subs {
                        if let Some((_, old_provider)) = displaced_auth
                            .as_ref()
                            .filter(|(s, _)| s.actor_id == old_actor)
                        {
                            let sub_key = (old_actor, old_id);
                            let entry_seq = push_seq.fetch_add(1, Ordering::SeqCst) + 1;
                            let (in_flight, in_flight_guard) = InFlightSlot::new_claimed();
                            let tokens = PushCleanupTokens::Logout(old_provider.clone());
                            pending.insert(
                                sub_key,
                                PendingPushUnsubscribe {
                                    seq: entry_seq,
                                    session_id: displaced_session_id,
                                    endpoint: endpoint.clone(),
                                    tokens: tokens.clone(),
                                    in_flight,
                                },
                            );
                            completed.remove(&sub_key);
                            old_pushes.push((
                                sub_key,
                                entry_seq,
                                endpoint,
                                tokens,
                                in_flight_guard,
                            ));
                        }
                    }
                    drop(completed);
                    drop(pending);
                    drop(push_guard);

                    let mut unconf_guard = active_unconfirmed_endpoints.write().await;
                    let drained_unconf: Vec<(PushUnconfirmedKey, UnconfirmedPushSpec)> =
                        unconf_guard.drain().collect();
                    let mut pending_unconf = pending_unconfirmed_push_cleanups.lock().await;
                    for (key, spec) in drained_unconf {
                        if let Some((_, old_provider)) =
                            displaced_auth.as_ref().filter(|(s, _)| s.actor_id == key.0)
                        {
                            let entry_seq = push_seq.fetch_add(1, Ordering::SeqCst) + 1;
                            let (in_flight, in_flight_guard) = InFlightSlot::new_claimed();
                            let tokens = PushCleanupTokens::Logout(old_provider.clone());
                            pending_unconf.insert(
                                key,
                                PendingUnconfirmedPushCleanup {
                                    seq: entry_seq,
                                    session_id: displaced_session_id,
                                    spec: spec.clone(),
                                    tokens: tokens.clone(),
                                    in_flight,
                                },
                            );
                            old_unconfirmed.push((key, entry_seq, spec, tokens, in_flight_guard));
                        }
                    }
                }
                (calls, old_pushes, old_unconfirmed, lc_seq)
            };
            for (sub_key, entry_seq, endpoint_bg, tokens_bg, in_flight_guard) in displaced_pushes {
                let push_locks_bg = push_locks.clone();
                let push_subs_bg = active_push_subscriptions.clone();
                let active_unconf_bg = active_unconfirmed_endpoints.clone();
                let pending_bg = pending_push_unsubscribes.clone();
                let completed_bg = completed_orphan_unsubscribes.clone();
                let http_bg = http.clone();
                let gql_bg = graphql_url.clone();
                tokio::spawn(async move {
                    let res = execute_pending_push_unsubscribe(
                        sub_key,
                        entry_seq,
                        &endpoint_bg,
                        &tokens_bg,
                        &http_bg,
                        &gql_bg,
                        &push_locks_bg,
                        &push_subs_bg,
                        &active_unconf_bg,
                        &pending_bg,
                        &completed_bg,
                    )
                    .await;
                    in_flight_guard.finish(&res, res.is_ok());
                    if let Err(err) = res {
                        warn!(
                            actor = %sub_key.0.0,
                            sub_id = %sub_key.1,
                            error = %err,
                            "displaced push unsubscribe failed; retained for retry"
                        );
                    }
                });
            }
            for (key, entry_seq, spec_bg, tokens_bg, in_flight_guard) in displaced_unconfirmed {
                let push_locks_bg = push_locks.clone();
                let push_subs_bg = active_push_subscriptions.clone();
                let pending_bg = pending_unconfirmed_push_cleanups.clone();
                let http_bg = http.clone();
                let gql_bg = graphql_url.clone();
                tokio::spawn(async move {
                    let res = execute_pending_unconfirmed_push_cleanup(
                        key,
                        entry_seq,
                        &spec_bg,
                        &tokens_bg,
                        &http_bg,
                        &gql_bg,
                        &push_locks_bg,
                        &push_subs_bg,
                        &pending_bg,
                    )
                    .await;
                    in_flight_guard.finish(&res, res.is_ok());
                    if let Err(err) = res {
                        warn!(
                            actor = %key.0.0,
                            error = %err,
                            "displaced unconfirmed push cleanup failed; retained for retry"
                        );
                    }
                });
            }
            for mut call in drained_calls {
                if let Some(hb) = call.heartbeat.take() {
                    let _ = hb.stop_tx.send(true);
                    let _ = hb.join.await;
                }
            }
            collab::start_journal_drain(&rt, graphql_url.clone(), events.clone());
            spaces::restore_local_space_state(&rt, &next_room_interest_lease);
            if !spawn_outbox_worker(
                &outbox_worker,
                &outbox_notify,
                &events,
                rt,
                &shut_down,
                outbox_retry_backoffs_ms,
            )
            .await
            {
                return Err(DomainError::Unavailable("engine is shut down".into()));
            }

            // Release `lifecycle_lock` before publishing `SessionChanged` (which also wakes
            // subscribers detached off-thread via `wake_waiters_detached`).
            drop(_lifecycle);
            let _ = events.send_lifecycle_event(
                lc_seq,
                session_epoch,
                CoreEvent::SessionChanged {
                    authenticated: true,
                },
            );
            Ok(committed_session)
        });

        commit_task
            .await
            .map_err(|e| DomainError::Protocol(format!("session activation task failed: {e}")))?
    }

    // ---- Background Sliding Sync ----

    pub async fn start_sync(&self) -> DomainResult<()> {
        let _lifecycle = self.lifecycle_lock.lock().await;
        if self.shut_down.load(Ordering::Acquire) {
            return Err(DomainError::Unavailable("engine is shut down".into()));
        }
        let rt = self.require_runtime().await?;
        if self.sync_worker.read().await.is_some() {
            return Ok(());
        }

        let (stop_tx, stop_rx) = watch::channel(false);
        let (start_tx, start_rx) = oneshot::channel::<()>();
        let matrix = rt.matrix.clone();
        let store = rt.store.clone();
        let room_reset_lock = rt.room_reset_lock.clone();
        let room_reset_state = rt.room_reset_state.clone();
        let rt_sync = rt.clone();
        let shutdown_rx_sync = self.shutdown_tx.subscribe();
        let session_epoch = rt.session_epoch;
        let token_generation = rt.token_generation;
        let reconcile_lock = self.reconcile_lock.clone();
        let recheck_lock = self.recheck_lock.clone();
        let edit_refresh_lock = self.edit_refresh_lock.clone();
        let reconcile_notify = self.reconcile_notify.clone();
        let edit_refresh_notify = self.edit_refresh_notify.clone();
        let events = self.events.clone();
        let shut_down_sync = self.shut_down.clone();
        let lifecycle_lock_exp = self.lifecycle_lock.clone();
        let active_session_epoch_exp = self.active_session_epoch.clone();
        let lifecycle_seq_exp = self.lifecycle_seq.clone();
        let runtime_exp = self.runtime.clone();
        let active_store_exp = self.active_store.clone();
        let active_calls_exp = self.active_calls.clone();
        let sync_worker_exp = self.sync_worker.clone();
        let outbox_worker_exp = self.outbox_worker.clone();
        let outbox_notify_exp = self.outbox_notify.clone();
        let tokens_exp = self.tokens.clone();

        let mut sync_slot = self.sync_worker.write().await;
        if self.shut_down.load(Ordering::Acquire) {
            return Err(DomainError::Unavailable("engine is shut down".into()));
        }
        if sync_slot.is_some() {
            return Ok(());
        }

        let join = tokio::spawn(async move {
            if start_rx.await.is_err() || shut_down_sync.load(Ordering::Acquire) {
                return;
            }
            // Run room reconciliation in a dedicated child worker woken by `Notify` so
            // Sliding Sync ticks NEVER block waiting on `/messages` or `/event` HTTP calls.
            let (child_stop_tx, child_stop_rx) = watch::channel(false);
            spaces::start_live_subscriptions(&rt_sync, child_stop_tx.subscribe(), events.clone());
            // One-shot per-session startup `io.alkemio.chat_folders` sync + safe backfill of
            // pre-existing locally-named custom folders so ALL ports (macOS, iOS, Android, Qt)
            // stay in sync automatically from Rust core without port-specific startup calls.
            if !rt_sync
                .startup_chat_folders_synced
                .swap(true, Ordering::AcqRel)
            {
                let rt_folders = rt_sync.clone();
                let events_folders = events.clone();
                let mut folder_stop_rx = child_stop_tx.subscribe();
                tokio::spawn(async move {
                    tokio::select! {
                        biased;
                        _ = wait_for_shutdown(&mut folder_stop_rx) => {}
                        _ = sync_chat_folders_from_server_for_runtime(&rt_folders, &events_folders) => {}
                    }
                });
            }
            let recheck_notify = Arc::new(Notify::new());
            let reconcile_notify_bg = reconcile_notify.clone();
            let recheck_notify_from_rec = recheck_notify.clone();
            let edit_notify_from_rec = edit_refresh_notify.clone();
            let matrix_rec = matrix.clone();
            let store_rec = store.clone();
            let reconcile_lock_rec = reconcile_lock.clone();
            let events_rec = events.clone();
            let mut stop_rx_rec = child_stop_rx.clone();
            let reconciler_handle = tokio::spawn(async move {
                const RECONCILE_RETRY_MIN_MS: u64 = 250;
                const RECONCILE_RETRY_MAX_MS: u64 = 10_000;
                let mut retry_delay_ms: Option<u64> = None;

                loop {
                    if *stop_rx_rec.borrow() {
                        break;
                    }
                    let woken = match retry_delay_ms {
                        Some(delay_ms) => tokio::select! {
                            biased;
                            _ = wait_for_shutdown(&mut stop_rx_rec) => false,
                            _ = reconcile_notify_bg.notified() => true,
                            _ = tokio::time::sleep(Duration::from_millis(delay_ms)) => true,
                        },
                        None => tokio::select! {
                            biased;
                            _ = wait_for_shutdown(&mut stop_rx_rec) => false,
                            _ = reconcile_notify_bg.notified() => true,
                        },
                    };
                    if !woken || *stop_rx_rec.borrow() {
                        break;
                    }
                    let outcome = tokio::select! {
                        outcome = async {
                            let _guard = reconcile_lock_rec.lock().await;
                            reconcile_dirty_rooms(
                                &matrix_rec,
                                &store_rec,
                                &events_rec,
                                session_epoch,
                                &edit_notify_from_rec,
                            )
                            .await
                        } => outcome,
                        _ = wait_for_shutdown(&mut stop_rx_rec) => {
                            debug!("aborting in-flight room reconciliation on sync shutdown; dirty markers preserved");
                            break;
                        }
                    };
                    if outcome.queued_cross_worker {
                        recheck_notify_from_rec.notify_one();
                    }
                    if outcome.queued_edit_refresh {
                        edit_notify_from_rec.notify_one();
                    }
                    if !outcome.remaining_dirty {
                        retry_delay_ms = None;
                    } else if !outcome.had_failures && outcome.any_completed {
                        // A newer sync tick bumped `dirty_rev` while an older reconcile was in
                        // flight; drain the newer revision immediately without backoff.
                        retry_delay_ms = None;
                        reconcile_notify_bg.notify_one();
                    } else {
                        retry_delay_ms = Some(
                            retry_delay_ms
                                .map(|ms| (ms * 2).min(RECONCILE_RETRY_MAX_MS))
                                .unwrap_or(RECONCILE_RETRY_MIN_MS),
                        );
                    }
                }
            });

            // Independent worker for authoritative `GET .../account_data/m.fully_read` probes:
            // runs completely outside `reconcile_lock` so a slow or stalled probe can NEVER block
            // subsequent timeline reconciliation passes for this room or any other room.
            let recheck_notify_bg = recheck_notify.clone();
            let reconcile_notify_from_chk = reconcile_notify.clone();
            let matrix_chk = matrix.clone();
            let store_chk = store.clone();
            let recheck_lock_chk = recheck_lock.clone();
            let events_chk = events.clone();
            let mut stop_rx_chk = child_stop_rx.clone();
            let recheck_handle = tokio::spawn(async move {
                const RECHECK_RETRY_MIN_MS: u64 = 250;
                const RECHECK_RETRY_MAX_MS: u64 = 10_000;
                let mut retry_delay_ms: Option<u64> = None;

                loop {
                    if *stop_rx_chk.borrow() {
                        break;
                    }
                    let woken = match retry_delay_ms {
                        Some(delay_ms) => tokio::select! {
                            biased;
                            _ = wait_for_shutdown(&mut stop_rx_chk) => false,
                            _ = recheck_notify_bg.notified() => true,
                            _ = tokio::time::sleep(Duration::from_millis(delay_ms)) => true,
                        },
                        None => tokio::select! {
                            biased;
                            _ = wait_for_shutdown(&mut stop_rx_chk) => false,
                            _ = recheck_notify_bg.notified() => true,
                        },
                    };
                    if !woken || *stop_rx_chk.borrow() {
                        break;
                    }
                    let outcome = tokio::select! {
                        outcome = async {
                            let _guard = recheck_lock_chk.lock().await;
                            recheck_fully_read_rooms(
                                &matrix_chk,
                                &store_chk,
                                &events_chk,
                                session_epoch,
                            )
                            .await
                        } => outcome,
                        _ = wait_for_shutdown(&mut stop_rx_chk) => {
                            debug!("aborting in-flight m.fully_read recheck on sync shutdown; pending flags preserved");
                            break;
                        }
                    };
                    if outcome.queued_cross_worker {
                        reconcile_notify_from_chk.notify_one();
                    }
                    if !outcome.remaining_dirty {
                        retry_delay_ms = None;
                    } else if !outcome.had_failures && outcome.any_completed {
                        retry_delay_ms = None;
                        recheck_notify_bg.notify_one();
                    } else {
                        retry_delay_ms = Some(
                            retry_delay_ms
                                .map(|ms| (ms * 2).min(RECHECK_RETRY_MAX_MS))
                                .unwrap_or(RECHECK_RETRY_MIN_MS),
                        );
                    }
                }
            });
            // Independent worker for authoritative `/relations/{id}/m.replace` edit refreshes:
            // runs completely outside `reconcile_lock` so a 503 or stalled edit lookup NEVER
            // blocks already-fetched timeline commits or delays reconciliation in other rooms.
            let edit_notify_bg = edit_refresh_notify.clone();
            let matrix_edit = matrix.clone();
            let store_edit = store.clone();
            let edit_lock_bg = edit_refresh_lock.clone();
            let events_edit = events.clone();
            let mut stop_rx_edit = child_stop_rx;
            let edit_refresh_handle = tokio::spawn(async move {
                const EDIT_RETRY_MIN_MS: u64 = 250;
                const EDIT_RETRY_MAX_MS: u64 = 10_000;
                let mut retry_delay_ms: Option<u64> = None;

                loop {
                    if *stop_rx_edit.borrow() {
                        break;
                    }
                    let woken = match retry_delay_ms {
                        Some(delay_ms) => tokio::select! {
                            biased;
                            _ = wait_for_shutdown(&mut stop_rx_edit) => false,
                            _ = edit_notify_bg.notified() => true,
                            _ = tokio::time::sleep(Duration::from_millis(delay_ms)) => true,
                        },
                        None => tokio::select! {
                            biased;
                            _ = wait_for_shutdown(&mut stop_rx_edit) => false,
                            _ = edit_notify_bg.notified() => true,
                        },
                    };
                    if !woken || *stop_rx_edit.borrow() {
                        break;
                    }
                    let outcome = tokio::select! {
                        outcome = async {
                            let _guard = edit_lock_bg.lock().await;
                            refresh_pending_edits(
                                &matrix_edit,
                                &store_edit,
                                &events_edit,
                                session_epoch,
                            )
                            .await
                        } => outcome,
                        _ = wait_for_shutdown(&mut stop_rx_edit) => {
                            debug!("aborting in-flight edit refresh on sync shutdown; pending markers preserved");
                            break;
                        }
                    };
                    if !outcome.remaining_dirty {
                        retry_delay_ms = None;
                    } else if !outcome.had_failures && outcome.any_completed {
                        retry_delay_ms = None;
                        edit_notify_bg.notify_one();
                    } else {
                        retry_delay_ms = Some(
                            retry_delay_ms
                                .map(|ms| (ms * 2).min(EDIT_RETRY_MAX_MS))
                                .unwrap_or(EDIT_RETRY_MIN_MS),
                        );
                    }
                }
            });

            // Resume any dirty rooms, pending m.fully_read probes, or pending edit refreshes
            // persisted before a prior shutdown.
            reconcile_notify.notify_one();
            recheck_notify.notify_one();
            edit_refresh_notify.notify_one();

            let events_status = events.clone();
            let events_exp = events.clone();
            let reconcile_notify_cb = reconcile_notify.clone();
            let recheck_notify_cb = recheck_notify.clone();
            let edit_notify_cb = edit_refresh_notify.clone();
            let matrix_cb = matrix.clone();
            let room_reset_lock_cb = room_reset_lock.clone();
            let room_reset_state_cb = room_reset_state.clone();
            let rt_cb = rt_sync.clone();
            let shutdown_rx_cb = shutdown_rx_sync.clone();
            let sync_exit = matrix
                .run_sliding_sync_loop(
                    stop_rx,
                    move |status| {
                        let _ = events_status
                            .send_for_session(session_epoch, CoreEvent::SyncStatusChanged(status));
                    },
                    move |batch| {
                        let store_inner = store.clone();
                        let events_inner = events.clone();
                        let notify_inner = reconcile_notify_cb.clone();
                        let recheck_notify_inner = recheck_notify_cb.clone();
                        let edit_notify_inner = edit_notify_cb.clone();
                        let matrix_inner = matrix_cb.clone();
                        let room_reset_lock_inner = room_reset_lock_cb.clone();
                        let room_reset_state_inner = room_reset_state_cb.clone();
                        let rt_inner = rt_cb.clone();
                        let shutdown_rx_inner = shutdown_rx_cb.clone();
                        async move {
                            let chat_folders_changed = if let Some(ref doc) =
                                batch.chat_folders_account_data
                            {
                                match apply_wire_chat_folders_document(&store_inner, doc) {
                                    Ok(changed) => changed,
                                    Err(err) => {
                                        warn!(
                                            error = %err,
                                            "failed to import io.alkemio.chat_folders from Sliding Sync"
                                        );
                                        false
                                    }
                                }
                            } else {
                                false
                            };
                            // Persist room state, relation links, and dirty markers synchronously
                            // FIRST so aborting reconciliation on shutdown preserves all pending work,
                            // then return immediately so Sliding Sync never stalls behind `/messages`.
                            {
                                let _reset_guard = room_reset_lock_inner.lock().await;
                                let fenced = matrix_inner
                                    .reset_fenced_rooms_since(&batch.pre_tick_reset_epochs)
                                    .await;
                                if let Err(err) = reconcile_synced_rooms_with_lifecycle_guards(
                                    &store_inner,
                                    &room_reset_state_inner,
                                    &batch.rooms,
                                    &fenced,
                                ) {
                                    warn!(error = %err, "failed to reconcile synced rooms");
                                }
                            }
                            if let Some(ref muted_rooms) = batch.muted_rooms {
                                let mut effective_muted = muted_rooms.clone();
                                if !store_inner.is_push_rules_mute_migrated().unwrap_or(true) {
                                    let local_muted =
                                        store_inner.list_muted_room_ids().unwrap_or_default();
                                    let missing_on_server: Vec<RoomId> = local_muted
                                        .into_iter()
                                        .filter(|rid| !effective_muted.contains(rid))
                                        .collect();
                                    let mut all_migrated = true;
                                    for rid in missing_on_server {
                                        match matrix_inner.set_room_muted(rid, true).await {
                                            Ok(()) => {
                                                matrix_inner
                                                    .record_confirmed_room_mute(rid, true)
                                                    .await;
                                                effective_muted.insert(rid);
                                            }
                                            Err(
                                                DomainError::Forbidden(_)
                                                | DomainError::NotFound(_),
                                            ) => {
                                                // Room is no longer accessible on the server; do not
                                                // block one-time migration completion on a stale room.
                                            }
                                            Err(err) => {
                                                effective_muted.insert(rid);
                                                all_migrated = false;
                                                warn!(
                                                    error = %err,
                                                    room = %rid.0,
                                                    "failed to migrate pre-upgrade local room mute to push rule; will retry"
                                                );
                                            }
                                        }
                                    }
                                    if all_migrated
                                        && let Err(err) =
                                            store_inner.mark_push_rules_mute_migrated()
                                    {
                                        warn!(
                                            error = %err,
                                            "failed to record push_rules_mute_migrated flag"
                                        );
                                    }
                                }
                                if let Err(err) =
                                    store_inner.apply_muted_rooms_from_push_rules(&effective_muted)
                                {
                                    warn!(
                                        error = %err,
                                        "failed to apply m.push_rules muted rooms from Sliding Sync"
                                    );
                                }
                            }
                            if batch.reconcile_muted_rooms {
                                let seq_before = matrix_inner.mute_mutation_seq();
                                match matrix_inner.fetch_muted_rooms().await {
                                    Ok(server_muted) => {
                                        if matrix_inner
                                            .apply_reconciled_muted_rooms(seq_before, &server_muted)
                                            .await
                                            && let Err(err) = store_inner
                                                .apply_muted_rooms_from_push_rules(&server_muted)
                                        {
                                            warn!(
                                                error = %err,
                                                "failed to apply reconciled muted rooms from /v3/pushrules/"
                                            );
                                        }
                                    }
                                    Err(err) => {
                                        warn!(
                                            error = %err,
                                            "failed to reconcile muted rooms after in-flight fence conflict"
                                        );
                                    }
                                }
                            }
                            if !batch.marked_unread_updates.is_empty()
                                && let Err(err) = store_inner
                                    .apply_marked_unread_from_sync(&batch.marked_unread_updates)
                            {
                                warn!(
                                    error = %err,
                                    "failed to apply m.marked_unread updates from Sliding Sync"
                                );
                            }
                            for room_id in &batch.reconcile_marked_unread_rooms {
                                let seq_before = matrix_inner.marked_unread_mutation_seq();
                                match matrix_inner.get_room_marked_unread(*room_id).await {
                                    Ok(Some(server_unread)) => {
                                        if matrix_inner
                                            .apply_reconciled_marked_unread(
                                                *room_id,
                                                seq_before,
                                                server_unread,
                                            )
                                            .await
                                        {
                                            let update =
                                                HashMap::from([(*room_id, server_unread)]);
                                            if let Err(err) =
                                                store_inner.apply_marked_unread_from_sync(&update)
                                            {
                                                warn!(
                                                    error = %err,
                                                    room = %room_id.0,
                                                    "failed to apply reconciled m.marked_unread"
                                                );
                                            }
                                        }
                                    }
                                    Ok(None) => {}
                                    Err(err) => {
                                        warn!(
                                            error = %err,
                                            room = %room_id.0,
                                            "failed to reconcile m.marked_unread after in-flight fence conflict"
                                        );
                                    }
                                }
                            }
                            let presence_changed = if batch.initial_presence_snapshot {
                                rt_inner
                                    .presence_sync_epoch
                                    .fetch_add(1, Ordering::Release);
                                match store_inner
                                    .reconcile_initial_actor_presence(&batch.presence_updates)
                                {
                                    Ok(changed) => changed,
                                    Err(err) => {
                                        warn!(
                                            error = %err,
                                            "failed to reconcile initial MSC4559 presence snapshot"
                                        );
                                        false
                                    }
                                }
                            } else if !batch.presence_updates.is_empty() {
                                rt_inner
                                    .presence_sync_epoch
                                    .fetch_add(1, Ordering::Release);
                                match store_inner.upsert_actor_presence(&batch.presence_updates) {
                                    Ok(changed) => changed,
                                    Err(err) => {
                                        warn!(
                                            error = %err,
                                            "failed to upsert MSC4559 presence updates"
                                        );
                                        false
                                    }
                                }
                            } else {
                                false
                            };
                            let mut kind_candidates: Vec<ActorId> = batch
                                .rooms
                                .iter()
                                .filter_map(|r| r.direct_peer_id)
                                .collect();
                            kind_candidates.push(rt_inner.actor_id);
                            spawn_actor_kind_resolution(
                                rt_inner.clone(),
                                events_inner.clone(),
                                shutdown_rx_inner.clone(),
                                kind_candidates,
                                Vec::new(),
                            );
                            if let Err(err) =
                                store_inner.upsert_actor_profiles(&batch.observed_profiles)
                            {
                                warn!(error = %err, "failed to cache observed actor profiles");
                            }
                            for (room_id, peer_events) in &batch.peer_read_events_by_room {
                                if let Some(peer_reads) = batch.peer_reads_by_room.get(room_id) {
                                    match store_inner.record_peer_reads(*room_id, peer_reads) {
                                        Ok((_summary_opt, reads_changed)) => {
                                            if reads_changed {
                                                let _ = events_inner.send_for_session(
                                                    session_epoch,
                                                    CoreEvent::PeerReadsUpdated {
                                                        room_id: *room_id,
                                                    },
                                                );
                                            }
                                        }
                                        Err(err) => {
                                            warn!(
                                                error = %err,
                                                room = %room_id.0,
                                                "failed to record peer read receipts"
                                            );
                                        }
                                    }
                                    // Preserve room-wide watermark for any non-UUID/bridged peers.
                                    let actor_event_set: HashSet<MessageId> =
                                        peer_reads.iter().map(|r| r.event_id).collect();
                                    let extra_events: Vec<MessageId> = peer_events
                                        .iter()
                                        .copied()
                                        .filter(|id| !actor_event_set.contains(id))
                                        .collect();
                                    if !extra_events.is_empty()
                                        && let Err(err) = store_inner
                                            .record_peer_read_receipts(*room_id, &extra_events)
                                    {
                                        warn!(
                                            error = %err,
                                            room = %room_id.0,
                                            "failed to record fallback peer read receipts"
                                        );
                                    }
                                } else if let Err(err) =
                                    store_inner.record_peer_read_receipts(*room_id, peer_events)
                                {
                                    warn!(
                                        error = %err,
                                        room = %room_id.0,
                                        "failed to record peer read receipts"
                                    );
                                }
                            }
                            if let Err(err) =
                                store_inner.record_relation_targets(&batch.relation_links)
                            {
                                warn!(error = %err, "failed to record relation target links");
                            }
                            if let Err(err) =
                                store_inner.record_observed_reactions(&batch.observed_reactions)
                            {
                                warn!(error = %err, "failed to record observed reaction senders");
                            }
                            match store_inner.record_redacted_reactions(&batch.redacted_reactions) {
                                Ok(mutated_rooms) => {
                                    for room_id in mutated_rooms {
                                        let _ = events_inner.send_for_session(
                                            session_epoch,
                                            CoreEvent::TimelineUpdated { room_id },
                                        );
                                    }
                                }
                                Err(err) => {
                                    warn!(error = %err, "failed to record redacted reactions");
                                }
                            }
                            match store_inner.record_redactions(&batch.redacted_events) {
                                Ok(mutated_rooms) => {
                                    for room_id in mutated_rooms {
                                        let _ = events_inner.send_for_session(
                                            session_epoch,
                                            CoreEvent::TimelineUpdated { room_id },
                                        );
                                    }
                                }
                                Err(err) => {
                                    warn!(error = %err, "failed to record Sliding Sync redactions");
                                }
                            }
                            if let Ok((reset_epoch, cached)) =
                                store_inner.list_conversations_fenced(&ChatFilter::All, false)
                            {
                                let _ = events_inner.send_rooms_snapshot(
                                    session_epoch,
                                    &store_inner,
                                    reset_epoch,
                                    cached,
                                );
                            }
                            if chat_folders_changed {
                                let _ = events_inner.send_for_session(
                                    session_epoch,
                                    CoreEvent::ChatFoldersChanged,
                                );
                            }
                            if presence_changed {
                                let _ = events_inner.send_for_session(
                                    session_epoch,
                                    CoreEvent::PresenceUpdated,
                                );
                            }
                            for mut call in batch.incoming_calls {
                                // Only emit an incoming ring when the caller still holds an
                                // active `org.matrix.msc3401.call.member` entry matching THIS
                                // ring's membership/call session in this same sync batch; if the
                                // caller hung up (or already started a replacement call), drop
                                // the stale ring.
                                let caller_still_active = batch
                                    .rooms
                                    .iter()
                                    .find(|r| r.id == call.room_id)
                                    .is_some_and(|r| is_incoming_call_active_in_room(&call, r));
                                if !caller_still_active {
                                    continue;
                                }
                                if call.caller_name.is_none()
                                    && let Ok(profiles) =
                                        store_inner.get_actor_profiles(&[call.caller_id])
                                    && let Some(profile) = profiles.get(&call.caller_id)
                                {
                                    call.caller_name = profile.display_name.clone();
                                }
                                let _ = events_inner
                                    .send_for_session(session_epoch, CoreEvent::IncomingCall(call));
                            }
                            for (room_id, decliner_id, notification_event_id, call_id) in
                                batch.call_declines
                            {
                                let _ = events_inner.send_for_session(
                                    session_epoch,
                                    CoreEvent::CallDeclined {
                                        room_id,
                                        decliner_id,
                                        notification_event_id,
                                        call_id,
                                    },
                                );
                            }
                            // Always preserve `batch.changed_rooms` (even for reset-fenced rooms):
                            // if a long poll started before reset and returned with a fresh
                            // post-reset message, the post-reset reconciler must fetch `/messages`
                            // to establish the authoritative post-reset timeline.
                            if let Err(err) = store_inner.mark_rooms_dirty(&batch.changed_rooms) {
                                warn!(error = %err, "failed to mark changed rooms dirty");
                            }
                            if let Err(err) = store_inner.mark_dirty_targets(&batch.dirty_targets) {
                                warn!(error = %err, "failed to mark mutated target events dirty");
                            }
                            if !batch.changed_rooms.is_empty()
                                || !batch.dirty_targets.is_empty()
                                || store_inner.has_dirty_rooms().unwrap_or(false)
                            {
                                notify_inner.notify_one();
                            }
                            if store_inner.has_fully_read_recheck_rooms().unwrap_or(false) {
                                recheck_notify_inner.notify_one();
                            }
                            if store_inner.has_pending_edit_refreshes().unwrap_or(false) {
                                edit_notify_inner.notify_one();
                            }
                        }
                    },
                )
                .await;

            let _ = child_stop_tx.send(true);
            reconcile_notify.notify_waiters();
            recheck_notify.notify_waiters();
            edit_refresh_notify.notify_waiters();
            let _ = reconciler_handle.await;
            let _ = recheck_handle.await;
            let _ = edit_refresh_handle.await;

            if let alkemio_matrix::SlidingSyncExit::SessionExpired(reason) = sync_exit {
                warn!(
                    session_epoch,
                    reason = %reason,
                    "sliding sync session expired; tearing down active session and notifying UI"
                );
                // Run expiry teardown in a detached task so this sync worker returns immediately
                // and cannot deadlock against `stop_workers` or a concurrent `logout()`/`shutdown()`.
                tokio::spawn(async move {
                    let lifecycle_guard = lifecycle_lock_exp.lock().await;
                    if shut_down_sync.load(Ordering::Acquire)
                        || active_session_epoch_exp.load(Ordering::SeqCst) != session_epoch
                    {
                        return;
                    }
                    if let Err(err) = tokens_exp
                        .clear_session_if_generation(token_generation)
                        .await
                    {
                        warn!(
                            error = %err,
                            "best-effort Keychain clear on expired session failed"
                        );
                    }
                    let (drained_calls, lc_seq) = {
                        let mut rt_guard = runtime_exp.write().await;
                        if active_session_epoch_exp.load(Ordering::SeqCst) != session_epoch {
                            return;
                        }
                        active_session_epoch_exp.store(0, Ordering::SeqCst);
                        let lc_seq = lifecycle_seq_exp.fetch_add(1, Ordering::SeqCst) + 1;
                        if let Some(prev_rt) = rt_guard.take() {
                            prev_rt.store.retire_lock_free();
                            let _ = prev_rt.cancel_tx.send_replace(true);
                        }
                        let calls = active_calls_exp
                            .write()
                            .await
                            .drain()
                            .map(|(_, c)| c)
                            .collect::<Vec<_>>();
                        (calls, lc_seq)
                    };
                    if let Ok(mut guard) = active_store_exp.write() {
                        *guard = None;
                    }
                    stop_workers(&sync_worker_exp, &outbox_worker_exp, &outbox_notify_exp).await;
                    for mut call in drained_calls {
                        if let Some(hb) = call.heartbeat.take() {
                            let _ = hb.stop_tx.send(true);
                            let _ = hb.join.await;
                        }
                    }
                    drop(lifecycle_guard);
                    let _ = events_exp.send_lifecycle_event(
                        lc_seq,
                        0,
                        CoreEvent::SessionChanged {
                            authenticated: false,
                        },
                    );
                });
            }
        });

        *sync_slot = Some(WorkerHandle { stop_tx, join });
        let _ = start_tx.send(());
        Ok(())
    }

    pub async fn stop_sync(&self) {
        let _lifecycle = self.lifecycle_lock.lock().await;
        self.stop_sync_locked().await;
    }

    /// Reversible admission-fenced shutdown:
    /// 1. Fences new logins and waits for any in-flight `complete_login()` exchange (including
    ///    post-exchange `/v3/logout` revocation) so graceful quit never orphans a newly activated
    ///    Matrix device.
    /// 2. Acquires `lifecycle_lock` and closes `TokenManager` refresh admission, draining any
    ///    in-flight rotation and retrying dirty `SecureStore` persistence BEFORE stopping
    ///    workers. If persistence fails, times out, or this future is cancelled before commit,
    ///    workers remain running and the engine stays fully usable.
    /// 3. Once `TokenManager` commits terminal closure, runs the irreversible worker/call/auth
    ///    teardown in a cancel-safe detached task owning `lifecycle_lock`.
    pub async fn shutdown(&self) -> DomainResult<()> {
        self.shutdown_with_timeout(None).await
    }

    /// Bounded variant of [`Self::shutdown`] used by native OS termination hooks (e.g. macOS
    /// `applicationShouldTerminate`) so a stalled OAuth request surfaces a prompt (`Retry` /
    /// `Cancel` / `Quit Anyway`) instead of hanging app termination indefinitely.
    pub async fn shutdown_with_timeout(&self, timeout: Option<Duration>) -> DomainResult<()> {
        let deadline = timeout.map(|limit| tokio::time::Instant::now() + limit);
        let drain = async {
            let mut closing_guard = ClosingLoginsGuard::new(self.closing_login_waiters.clone());
            // Acquire & release `pending_auth.write()` and `active_push_registrations.lock()` as
            // happens-before fences with `complete_login()` and `register_push_token()`: any call
            // admitted prior to `closing_login_waiters += 1` is already registered, and any later
            // call sees `is_closing_or_shut_down() == true` and is rejected immediately.
            {
                let _fence = self.pending_auth.write().await;
            }
            {
                let _push_fence = self
                    .active_push_registrations
                    .lock()
                    .unwrap_or_else(|e| e.into_inner());
            }
            let mut login_rx = self.active_login_exchanges.subscribe();
            let _ = login_rx.wait_for(|&count| count == 0).await;

            loop {
                // 1. Always perform a reversible, non-closing credential flush FIRST so:
                //    (a) recoverable dirty Keychain credentials (including `RestoreHead`) save
                //        before any remote revocation error or sticky warning is surfaced, and
                //    (b) any resolved `RestoreHead` emits its `reconciled_rejected_slots` before
                //        we promote and drain pending login revocations.
                self.tokens.drain_inflight_refresh().await?;

                // 2. Promote any deferred uncertain login grants whose `RestoreHead` rollback has
                //    now been confirmed on disk, then drain all pending aborted-login revocations
                //    AND any pending sign-out Matrix/push cleanups through shared `InFlightSlot`
                //    execution so neither app quit nor server switch ever drops a live grant!
                let _ = promote_reconciled_login_revocations_into(
                    &self.tokens,
                    &self.deferred_uncertain_login_revocations,
                    &self.pending_login_revocations,
                )
                .await;
                self.drain_pending_login_revocations().await?;
                self.drain_pending_logout_cleanups(None, None, None).await?;

                // 3. Sticky non-consuming read: Retry NEVER silently acknowledges an unconfirmable
                //    remote activation/revocation; only explicit `force_shutdown()` ("Quit Anyway")
                //    acknowledges that risk.
                if self.ambiguous_login_activation.load(Ordering::Acquire)
                    || !self
                        .deferred_uncertain_login_revocations
                        .lock()
                        .await
                        .entries
                        .is_empty()
                {
                    return Err(DomainError::Network(
                        "sign-in or login revocation could not be confirmed on the server; an active device may remain".into(),
                    ));
                }

                #[cfg(test)]
                {
                    let hook = self.before_shutdown_lifecycle_lock.lock().unwrap().take();
                    if let Some((arrived, resume)) = hook {
                        let _ = arrived.send(());
                        let _ = resume.await;
                    }
                }

                let lifecycle_guard = self.lifecycle_lock.clone().lock_owned().await;
                if self.shut_down.load(Ordering::Acquire) {
                    closing_guard.disarm();
                    return Ok(None);
                }
                // Re-check under `lifecycle_lock` that no concurrent `logout()` or admitted
                // `register_push_token()` enqueued new remote cleanups (or left an active
                // registration running) while we were waiting for the lock; once
                // `tokens.shutdown_and_drain()` commits `closed = true`, no new `logout()`
                // can succeed in clearing credentials or enqueuing further cleanups.
                let has_active_push_regs = self
                    .active_push_registrations
                    .lock()
                    .unwrap_or_else(|e| e.into_inner())
                    .iter()
                    .any(|(_, _, rx)| !*rx.borrow());
                let has_new_cleanups = has_active_push_regs
                    || !self.pending_matrix_logouts.lock().await.is_empty()
                    || !self.pending_push_unsubscribes.lock().await.is_empty()
                    || !self
                        .pending_unconfirmed_push_cleanups
                        .lock()
                        .await
                        .is_empty()
                    || !self.pending_login_revocations.lock().await.is_empty();
                if has_new_cleanups {
                    drop(lifecycle_guard);
                    continue;
                }
                // Re-check the sticky warning under `lifecycle_lock` AFTER confirming queues
                // are empty so a concurrent `logout()` that set `ambiguous_login_activation`
                // and removed its entry before we acquired the lock is never missed!
                if self.ambiguous_login_activation.load(Ordering::Acquire)
                    || !self
                        .deferred_uncertain_login_revocations
                        .lock()
                        .await
                        .entries
                        .is_empty()
                {
                    return Err(DomainError::Network(
                        "sign-in or login revocation could not be confirmed on the server; an active device may remain".into(),
                    ));
                }
                self.tokens.shutdown_and_drain().await?;
                closing_guard.disarm();
                return Ok(Some(lifecycle_guard));
            }
        };

        let lifecycle_opt = match deadline {
            Some(dl) => tokio::time::timeout_at(dl, drain).await.map_err(|_| {
                DomainError::Unavailable(
                    "timed out waiting for active sign-in or credential save to finish".into(),
                )
            })??,
            None => drain.await?,
        };
        if let Some(lifecycle_guard) = lifecycle_opt {
            // Synchronous spawn with ZERO `.await` after `shutdown_and_drain()` commits
            // `closed = true`, so cancellation after commit still finishes terminal teardown.
            // Bound waiting for teardown by the caller's remaining `deadline` (ADR-0008).
            let teardown = self.spawn_terminal_teardown(Some(lifecycle_guard), false, deadline);
            match deadline {
                Some(dl) => {
                    let _ = tokio::time::timeout_at(dl, teardown).await;
                }
                None => {
                    let _ = teardown.await;
                }
            }
        }
        Ok(())
    }

    async fn drain_pending_login_revocations(&self) -> DomainResult<()> {
        let snapshot = self.pending_login_revocations.lock().await.clone();
        if snapshot.is_empty() {
            return Ok(());
        }
        let mut first_err: Option<DomainError> = None;
        for entry in snapshot {
            if let Err(err) = execute_pending_login_revocation(
                entry,
                self.http.clone(),
                self.oidc.clone(),
                self.config.oidc.clone(),
                self.config.homeserver_url.clone(),
                self.pending_login_revocations.clone(),
                self.ambiguous_login_activation.clone(),
            )
            .await
                && first_err.is_none()
            {
                first_err = Some(err);
            }
        }
        if let Some(err) = first_err {
            return Err(err);
        }
        Ok(())
    }

    /// Strictly non-blocking forced terminal shutdown ("Quit Anyway"): sets terminal fences
    /// atomically, closes `TokenManager` lock-free via [`PublishGate`] CAS, schedules
    /// detached worker-abort teardown, and returns immediately without joining any locks.
    pub async fn force_shutdown(&self) {
        self.shut_down.store(true, Ordering::SeqCst);
        self.active_session_epoch.store(0, Ordering::SeqCst);
        self.lifecycle_seq.fetch_add(1, Ordering::SeqCst);
        let _ = self.shutdown_tx.send_replace(true);
        self.auth_seq.fetch_add(1, Ordering::AcqRel);
        // Lock-free SQLite retirement (`self.shut_down` is shared directly inside every
        // `LocalStore`'s `sqlite3_commit_hook` + `is_retired()`, and `retire_lock_free()` also
        // triggers `sqlite3_interrupt()` without taking any SQLite or subscriber lock).
        if let Ok(guard) = self.active_store.try_read()
            && let Some((_, store)) = guard.as_ref()
        {
            store.retire_lock_free();
        }
        self.tokens.force_shutdown().await;
        drop(self.spawn_terminal_teardown(None, true, None));
    }

    fn spawn_terminal_teardown(
        &self,
        lifecycle_guard: Option<OwnedMutexGuard<()>>,
        abort_workers: bool,
        deadline: Option<tokio::time::Instant>,
    ) -> JoinHandle<()> {
        // Commit terminal shutdown fences and lock-free SQLite retirement SYNCHRONOUSLY before
        // spawning teardown so even if the caller's deadline expires before the spawned task
        // runs (or session activation holds `active_store.write()`), the engine and every store
        // opened by it are ALREADY retired via `self.shut_down` (`external_retired`).
        self.shut_down.store(true, Ordering::SeqCst);
        self.active_session_epoch.store(0, Ordering::SeqCst);
        self.lifecycle_seq.fetch_add(1, Ordering::SeqCst);
        let _ = self.shutdown_tx.send_replace(true);
        self.auth_seq.fetch_add(1, Ordering::AcqRel);
        if let Ok(guard) = self.active_store.try_read()
            && let Some((_, store)) = guard.as_ref()
        {
            store.retire_lock_free();
        }

        let shut_down = self.shut_down.clone();
        let shutdown_tx = self.shutdown_tx.clone();
        let pending_auth = self.pending_auth.clone();
        let auth_seq = self.auth_seq.clone();
        let runtime = self.runtime.clone();
        let active_store = self.active_store.clone();
        let active_session_epoch = self.active_session_epoch.clone();
        let active_calls = self.active_calls.clone();
        let sync_worker = self.sync_worker.clone();
        let outbox_worker = self.outbox_worker.clone();
        let outbox_notify = self.outbox_notify.clone();

        tokio::spawn(async move {
            let _lifecycle = lifecycle_guard;
            shut_down.store(true, Ordering::SeqCst);
            active_session_epoch.store(0, Ordering::SeqCst);
            let _ = shutdown_tx.send_replace(true);
            auth_seq.fetch_add(1, Ordering::AcqRel);
            if let Ok(guard) = active_store.try_read()
                && let Some((_, store)) = guard.as_ref()
            {
                store.retire_lock_free();
            }
            if abort_workers {
                // Forced shutdown ("Quit Anyway") MUST NOT block on `pending_auth.write()`,
                // which may be held across a wedged Keychain write inside `commit_task`.
                if let Ok(mut pending) = pending_auth.try_write() {
                    *pending = None;
                }
            } else {
                let mut pending = pending_auth.write().await;
                *pending = None;
            }
            let drained_calls = {
                let mut rt_guard = runtime.write().await;
                if let Some(prev_rt) = rt_guard.take() {
                    prev_rt.store.retire_lock_free();
                    let _ = prev_rt.cancel_tx.send_replace(true);
                }
                if let Ok(mut guard) = active_store.write() {
                    *guard = None;
                }
                active_calls
                    .write()
                    .await
                    .drain()
                    .map(|(_, c)| c)
                    .collect::<Vec<_>>()
            };
            let mut handles: Vec<JoinHandle<()>> = Vec::new();
            let sync_w = sync_worker.write().await.take();
            if let Some(worker) = sync_w {
                let _ = worker.stop_tx.send(true);
                handles.push(worker.join);
            }
            let outbox_w = outbox_worker.write().await.take();
            if let Some(worker) = outbox_w {
                let _ = worker.stop_tx.send(true);
                outbox_notify.notify_waiters();
                handles.push(worker.join);
            }
            for mut call in drained_calls {
                if let Some(hb) = call.heartbeat.take() {
                    let _ = hb.stop_tx.send(true);
                    handles.push(hb.join);
                }
            }

            if abort_workers {
                for handle in handles {
                    handle.abort();
                }
            } else if let Some(dl) = deadline {
                for mut handle in handles {
                    if tokio::time::timeout_at(dl, &mut handle).await.is_err() {
                        handle.abort();
                    }
                }
            } else {
                for handle in handles {
                    let _ = handle.await;
                }
            }
        })
    }

    /// Manually reconciles any rooms marked dirty (exposed for integration tests and
    /// foreground resume triggers). Serialized across the engine's lifetime with the
    /// background sync reconciler and immediately cancelled if the active runtime is displaced
    /// by sign-out, re-sign-in, or shutdown.
    pub async fn reconcile_pending_rooms(&self) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        let mut cancel_rx = rt.cancel_tx.subscribe();
        if *cancel_rx.borrow() {
            return Err(DomainError::Unavailable("session displaced".into()));
        }
        tokio::select! {
            biased;
            _ = wait_for_shutdown(&mut cancel_rx) => {
                Err(DomainError::Unavailable("session displaced".into()))
            }
            _ = async {
                {
                    let _guard = self.reconcile_lock.lock().await;
                    if !*rt.cancel_tx.borrow() {
                        reconcile_dirty_rooms(
                            &rt.matrix,
                            &rt.store,
                            &self.events,
                            rt.session_epoch,
                            &self.edit_refresh_notify,
                        )
                        .await;
                    }
                }
                // Run authoritative `m.fully_read` probes strictly OUTSIDE `reconcile_lock` so
                // a stalled probe never delays subsequent timeline batches. If another recheck
                // pass is already running, return immediately without stalling behind it.
                let mut queued_timeline_work = false;
                if !*rt.cancel_tx.borrow()
                    && rt.store.has_fully_read_recheck_rooms().unwrap_or(false)
                    && let Ok(_recheck_guard) = self.recheck_lock.try_lock()
                    && !*rt.cancel_tx.borrow()
                {
                    let recheck_outcome = recheck_fully_read_rooms(
                        &rt.matrix,
                        &rt.store,
                        &self.events,
                        rt.session_epoch,
                    )
                    .await;
                    queued_timeline_work = recheck_outcome.queued_cross_worker;
                }
                if queued_timeline_work && !*rt.cancel_tx.borrow() {
                    let _guard = self.reconcile_lock.lock().await;
                    if !*rt.cancel_tx.borrow() {
                        reconcile_dirty_rooms(
                            &rt.matrix,
                            &rt.store,
                            &self.events,
                            rt.session_epoch,
                            &self.edit_refresh_notify,
                        )
                        .await;
                    }
                }
                // Run authoritative out-of-lock `/m.replace` edit refreshes strictly OUTSIDE
                // `reconcile_lock` so a slow or failing edit lookup never delays timeline batches.
                if !*rt.cancel_tx.borrow()
                    && rt.store.has_pending_edit_refreshes().unwrap_or(false)
                    && let Ok(_edit_guard) = self.edit_refresh_lock.try_lock()
                    && !*rt.cancel_tx.borrow()
                {
                    let _ = refresh_pending_edits(
                        &rt.matrix,
                        &rt.store,
                        &self.events,
                        rt.session_epoch,
                    )
                    .await;
                }
            } => {
                if *rt.cancel_tx.borrow() {
                    Err(DomainError::Unavailable("session displaced".into()))
                } else {
                    Ok(())
                }
            }
        }
    }

    // ---- Instant Account-Scoped Local-First Reads (TDLib pattern) ----

    pub fn cached_conversations(
        &self,
        filter: &ChatFilter,
        include_archived: bool,
    ) -> DomainResult<Vec<RoomSummary>> {
        self.require_store()?
            .list_conversations(filter, include_archived)
    }

    pub fn badge_summary(&self) -> DomainResult<BadgeSummary> {
        self.require_store()?.badge_summary()
    }

    pub fn app_preferences(&self) -> DomainResult<AppPreferences> {
        self.require_store()?.get_app_preferences()
    }

    pub async fn update_app_preferences(
        &self,
        prefs: AppPreferences,
    ) -> DomainResult<AppPreferences> {
        let rt = self.require_runtime().await?;
        let saved = rt.store.set_app_preferences(&prefs)?;
        if !saved.experimental_spaces_enabled {
            let _ = self
                .set_live_context(alkemio_domain::SpaceLiveContext::default())
                .await;
        }
        spaces::sync_watched_space_room_interests(
            &rt,
            &self.next_room_interest_lease,
            saved.experimental_spaces_enabled,
        );
        if self.ensure_same_runtime(&rt).await.is_ok() {
            let _ = self.events.send_for_session(
                rt.session_epoch,
                CoreEvent::AppPreferencesChanged(saved.clone()),
            );
        }
        Ok(saved)
    }

    pub fn effective_badge_count(&self) -> DomainResult<u32> {
        let store = self.require_store()?;
        let summary = store.badge_summary()?;
        let prefs = store.get_app_preferences()?;
        Ok(compute_effective_badge_count(summary, prefs.badge_mode))
    }

    pub fn top_reaction_emojis(&self, limit: u32) -> DomainResult<Vec<String>> {
        self.require_store()?.top_reaction_emojis(limit as usize)
    }

    /// Fetches Alkemio's non-chat In-App Notifications Feed, resolving `payload.refs` display
    /// names and server-owned web `url`s, and deduplicating out any notification referencing a
    /// Matrix room already synced in local Chats.
    pub async fn list_alkemio_notifications(
        &self,
        first: u32,
        after: Option<&str>,
    ) -> DomainResult<AlkemioNotificationsPage> {
        let rt = self.require_runtime().await?;
        let raw_page = rt.graphql.list_notifications(first, after).await?;
        // Narrow dedup strictly to Chats-list rooms (`direct`, `group`) so temporarily opening a
        // Space Updates or Post Comments room via `RoomInterest` never hides its Activity entries
        // (`ADR-0018`).
        let synced_rooms = rt.store.chat_list_room_ids()?;

        // First pass: extract referenced room/actor/target UUIDs and filter out notifications
        // belonging to locally synced Matrix rooms (preventing double-reporting with Chats).
        struct ParsedRaw {
            node: alkemio_graphql::RawNotificationNode,
            refs: NotificationPayloadRefs,
        }
        let mut kept = Vec::new();
        let mut all_ref_ids = Vec::new();
        for node in raw_page.items {
            let refs = extract_notification_payload_refs(&node.payload);
            if refs.rooms.iter().any(|r| synced_rooms.contains(r)) {
                continue;
            }
            all_ref_ids.extend(refs.resolvable_ref_ids());
            kept.push(ParsedRaw { node, refs });
        }

        let resolved = rt
            .graphql
            .resolve_notification_refs(&all_ref_ids)
            .await
            .unwrap_or_default();

        let pending_invitations: HashMap<Uuid, alkemio_domain::InvitationAction> = raw_page
            .pending_invitations
            .into_iter()
            .filter_map(|inv| {
                let (accept_event, reject_event) =
                    alkemio_domain::resolve_invitation_verbs_from_events(&inv.available_events)?;
                Some((
                    inv.id,
                    alkemio_domain::InvitationAction {
                        request_id: inv.id,
                        space_id: inv.space_id,
                        accept_event,
                        reject_event,
                    },
                ))
            })
            .collect();

        let mut items = Vec::with_capacity(kept.len());
        let mut unread_count = 0u32;
        for entry in kept {
            let item = assemble_alkemio_notification_item(
                entry.node,
                entry.refs,
                &resolved,
                &pending_invitations,
                &self.config.homeserver_url,
            );
            if !item.is_read {
                unread_count = unread_count.saturating_add(1);
            }
            items.push(item);
        }

        Ok(AlkemioNotificationsPage {
            items,
            unread_count,
            end_cursor: raw_page.end_cursor,
            has_next_page: raw_page.has_next_page,
        })
    }

    pub async fn mark_alkemio_notifications_read(&self, ids: &[Uuid]) -> DomainResult<u32> {
        let rt = self.require_runtime().await?;
        rt.graphql.mark_notifications_read(ids).await
    }

    pub async fn mark_alkemio_notifications_unread(&self, ids: &[Uuid]) -> DomainResult<u32> {
        let rt = self.require_runtime().await?;
        rt.graphql.mark_notifications_unread(ids).await
    }

    pub fn list_chat_folders(&self) -> DomainResult<Vec<ChatFolderSummary>> {
        self.require_store()?.list_chat_folders()
    }

    pub fn quick_switcher_search(
        &self,
        query: &str,
        limit: usize,
    ) -> DomainResult<Vec<QuickSwitcherItem>> {
        let store = self.require_store()?;
        let rooms = store.list_conversations(&ChatFilter::All, true)?;
        let folders = store.list_chat_folders()?;
        Ok(rank_quick_switcher_items(query, &rooms, &folders, limit))
    }

    pub async fn create_chat_folder(
        &self,
        title: String,
        icon_emoji: Option<String>,
        room_ids: Vec<RoomId>,
    ) -> DomainResult<ChatFolder> {
        let rt = self.require_runtime().await?;
        let raw_id = format!("f_{}", Uuid::new_v4().simple());
        let folder_id = ChatFolderId(raw_id);
        let folder =
            rt.store
                .create_chat_folder(folder_id.clone(), title, icon_emoji, &room_ids)?;

        self.emit_rooms_and_folders_for_runtime(&rt).await;

        let mut first_err: Option<DomainError> = None;
        for room_id in room_ids {
            match rt
                .matrix
                .set_room_folder_tag(room_id, &folder_id, true)
                .await
            {
                Ok(()) => {
                    let _ = rt
                        .store
                        .finish_chat_folder_membership(&folder_id, room_id, true, true, false);
                }
                Err(err) => {
                    let _ = rt
                        .store
                        .finish_chat_folder_membership(&folder_id, room_id, true, false, false);
                    if first_err.is_none() {
                        first_err = Some(err);
                    }
                }
            }
        }
        self.push_chat_folders_to_server_best_effort(&rt).await;
        self.emit_rooms_and_folders_for_runtime(&rt).await;
        if let Some(err) = first_err {
            return Err(err);
        }
        Ok(folder)
    }

    pub async fn update_chat_folder(
        &self,
        folder_id: ChatFolderId,
        title: Option<String>,
        icon_emoji: Option<Option<String>>,
        is_hidden: Option<bool>,
        shows_unread_count: Option<bool>,
    ) -> DomainResult<ChatFolder> {
        let rt = self.require_runtime().await?;
        let updated = rt.store.update_chat_folder(
            &folder_id,
            title,
            icon_emoji,
            is_hidden,
            shows_unread_count,
        )?;
        self.push_chat_folders_to_server_best_effort(&rt).await;
        self.emit_rooms_and_folders_for_runtime(&rt).await;
        Ok(updated)
    }

    pub async fn delete_chat_folder(&self, folder_id: ChatFolderId) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        let former_rooms = rt.store.delete_chat_folder(&folder_id)?;
        self.emit_rooms_and_folders_for_runtime(&rt).await;

        for room_id in former_rooms {
            if let Err(err) = rt
                .matrix
                .set_room_folder_tag(room_id, &folder_id, false)
                .await
            {
                debug!(
                    ?room_id,
                    folder = %folder_id.0,
                    ?err,
                    "best-effort cleanup of deleted folder room tag failed"
                );
            }
        }
        self.push_chat_folders_to_server_best_effort(&rt).await;
        self.emit_rooms_and_folders_for_runtime(&rt).await;
        Ok(())
    }

    pub async fn reorder_chat_folders(&self, ordered_ids: Vec<ChatFolderId>) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        rt.store.reorder_chat_folders(&ordered_ids)?;
        self.push_chat_folders_to_server_best_effort(&rt).await;
        self.emit_rooms_and_folders_for_runtime(&rt).await;
        Ok(())
    }

    pub async fn set_chat_folder_membership(
        &self,
        folder_id: ChatFolderId,
        room_id: RoomId,
        is_member: bool,
    ) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        let previous = rt
            .store
            .begin_chat_folder_membership(&folder_id, room_id, is_member)?;
        self.emit_rooms_and_folders_for_runtime(&rt).await;

        match rt
            .matrix
            .set_room_folder_tag(room_id, &folder_id, is_member)
            .await
        {
            Ok(()) => {
                rt.store.finish_chat_folder_membership(
                    &folder_id, room_id, is_member, true, previous,
                )?;
                self.emit_rooms_and_folders_for_runtime(&rt).await;
                Ok(())
            }
            Err(err) => {
                let _ = rt
                    .store
                    .finish_chat_folder_membership(&folder_id, room_id, is_member, false, previous);
                self.emit_rooms_and_folders_for_runtime(&rt).await;
                Err(err)
            }
        }
    }

    pub async fn mark_folder_read(&self, folder_id: ChatFolderId) -> DomainResult<u32> {
        let rooms = self.cached_conversations(&ChatFilter::Folder { id: folder_id }, false)?;
        let mut marked = 0u32;
        let mut first_err: Option<DomainError> = None;
        for room in rooms {
            if room.unread_count > 0 || room.is_marked_unread {
                match self.mark_room_as_read(room.id).await {
                    Ok(true) => marked = marked.saturating_add(1),
                    Ok(false) => {}
                    Err(err) => {
                        if first_err.is_none() {
                            first_err = Some(err);
                        }
                    }
                }
            }
        }
        if let Some(err) = first_err {
            return Err(err);
        }
        Ok(marked)
    }

    /// Best-effort sync of cross-device folder definitions (`io.alkemio.chat_folders`,
    /// `alkem-io/server-go#348`). Silently tolerates HTTP 404 before server support
    /// deploys while keeping local definitions and room tags fully functional.
    /// When the server has no document yet (or lacks locally-named custom folders not in
    /// `deleted_ids`), safely backfills human-named custom folders without ever uploading raw UUIDs.
    pub async fn sync_chat_folders_from_server(&self) -> DomainResult<bool> {
        let rt = self.require_runtime().await?;
        sync_chat_folders_from_server_for_runtime(&rt, &self.events).await
    }

    async fn push_chat_folders_to_server_best_effort(&self, rt: &Arc<ActiveRuntime>) {
        push_chat_folders_to_server_best_effort_for_runtime(rt).await;
    }

    async fn emit_rooms_and_folders_for_runtime(&self, rt: &Arc<ActiveRuntime>) {
        if self.ensure_same_runtime(rt).await.is_err() {
            return;
        }
        if let Ok((epoch, rooms)) = rt.store.list_conversations_fenced(&ChatFilter::All, true) {
            let _ = self
                .events
                .send_rooms_snapshot(rt.session_epoch, &rt.store, epoch, rooms);
        }
        let _ = self
            .events
            .send_for_session(rt.session_epoch, CoreEvent::ChatFoldersChanged);
    }

    pub fn cached_timeline(
        &self,
        room_id: RoomId,
        before_ts_ms: Option<i64>,
        limit: usize,
    ) -> DomainResult<Vec<TimelineItem>> {
        self.require_store()?
            .list_timeline(room_id, before_ts_ms, limit)
    }

    pub fn cached_message(
        &self,
        room_id: RoomId,
        message_id: MessageId,
    ) -> DomainResult<Option<TimelineItem>> {
        self.require_store()?.get_message(room_id, message_id)
    }

    pub fn cached_thread(
        &self,
        room_id: RoomId,
        thread_root_id: MessageId,
        limit: usize,
    ) -> DomainResult<Vec<TimelineItem>> {
        self.require_store()?
            .list_thread(room_id, thread_root_id, limit)
    }

    /// Returns all peers in `room_id` who have read up to or past `message_id`, resolved
    /// instantaneously from local SQLite (`room_peer_reads` + `actor_profiles`) with zero
    /// backend requests.
    pub fn list_message_readers(
        &self,
        room_id: RoomId,
        message_id: MessageId,
    ) -> DomainResult<Vec<MessageReader>> {
        self.require_store()?
            .list_message_readers(room_id, message_id)
    }

    pub fn room_shared_content_counts(&self, room_id: RoomId) -> DomainResult<SharedContentCounts> {
        self.require_store()?.room_shared_content_counts(room_id)
    }

    pub fn list_room_shared_content(
        &self,
        room_id: RoomId,
        kind: SharedContentKind,
        before_ts_ms: Option<i64>,
        limit: usize,
    ) -> DomainResult<Vec<SharedContentItem>> {
        self.require_store()?
            .list_room_shared_content(room_id, kind, before_ts_ms, limit)
    }

    pub fn load_hierarchy_scope(&self, scope_id: Option<Uuid>) -> DomainResult<HierarchyScope> {
        self.require_store()?.load_hierarchy_scope(scope_id)
    }

    pub fn room_membership_gen(&self, room_id: RoomId) -> DomainResult<Option<i64>> {
        self.require_store()?.room_membership_gen(room_id)
    }

    pub fn get_draft(&self, room_id: RoomId) -> DomainResult<Option<Draft>> {
        self.require_store()?.get_draft(room_id)
    }

    pub fn save_draft(&self, draft: &Draft) -> DomainResult<u64> {
        let (session_epoch, store) = self.require_store_with_epoch()?;
        let (changed, rev) = store.save_draft_with_rev(draft)?;
        if changed
            && let Ok((reset_epoch, rooms)) =
                store.list_conversations_fenced(&ChatFilter::All, false)
        {
            let _ = self
                .events
                .send_rooms_snapshot(session_epoch, &store, reset_epoch, rooms);
        }
        Ok(rev)
    }

    pub fn clear_draft(&self, room_id: RoomId) -> DomainResult<()> {
        let (session_epoch, store) = self.require_store_with_epoch()?;
        if store.clear_draft(room_id)?
            && let Ok((reset_epoch, rooms)) =
                store.list_conversations_fenced(&ChatFilter::All, false)
        {
            let _ = self
                .events
                .send_rooms_snapshot(session_epoch, &store, reset_epoch, rooms);
        }
        Ok(())
    }

    pub fn get_thread_draft(
        &self,
        room_id: RoomId,
        thread_root_id: MessageId,
    ) -> DomainResult<Option<String>> {
        self.require_store()?
            .get_thread_draft(room_id, thread_root_id)
    }

    pub fn save_thread_draft(
        &self,
        room_id: RoomId,
        thread_root_id: MessageId,
        text: &str,
    ) -> DomainResult<u64> {
        let store = self.require_store()?;
        let (_, rev) = store.save_thread_draft_with_rev(room_id, thread_root_id, text)?;
        Ok(rev)
    }

    pub fn clear_thread_draft(
        &self,
        room_id: RoomId,
        thread_root_id: MessageId,
    ) -> DomainResult<()> {
        let store = self.require_store()?;
        let _ = store.clear_thread_draft(room_id, thread_root_id)?;
        Ok(())
    }

    // ---- Atomic Optimistic Outbox Send, Edit, React, Redact, Media, Forward ----

    pub async fn enqueue_text_message(
        &self,
        room_id: RoomId,
        body: MessageBody,
        reply_to: Option<MessageId>,
        thread_root: Option<MessageId>,
    ) -> DomainResult<OutboxItem> {
        self.enqueue_text_message_with_mention_spans(room_id, body, &[], reply_to, thread_root)
            .await
    }

    pub async fn enqueue_text_message_with_mention_spans(
        &self,
        room_id: RoomId,
        body: MessageBody,
        mention_spans: &[MentionSpan],
        reply_to: Option<MessageId>,
        thread_root: Option<MessageId>,
    ) -> DomainResult<OutboxItem> {
        let rt = self.require_runtime().await?;
        self.enqueue_text_message_on(
            &rt,
            room_id,
            body,
            mention_spans,
            reply_to,
            thread_root,
            OutboxDraftClear::Scope,
            None,
            None,
        )
    }

    #[allow(clippy::too_many_arguments)]
    fn enqueue_text_message_on(
        &self,
        rt: &ActiveRuntime,
        room_id: RoomId,
        mut body: MessageBody,
        mention_spans: &[MentionSpan],
        reply_to: Option<MessageId>,
        thread_root: Option<MessageId>,
        draft_clear: OutboxDraftClear,
        require_unredacted_source: Option<(RoomId, MessageId, i64)>,
        require_target_membership_gen: Option<i64>,
    ) -> DomainResult<OutboxItem> {
        if body.html.is_none() {
            body.html = format_outgoing_body_html(rt, &body, mention_spans, &[]);
        }
        let now = now_ms();
        let txn_id = Uuid::new_v4();
        let echo_id = MessageId(Uuid::now_v7());

        let sender_seed = rt.actor_id.0.to_string();
        let echo = TimelineItem {
            id: echo_id,
            matrix_event_id: format!("${}", echo_id.0),
            room_id,
            sender_id: rt.actor_id,
            sender_name: None,
            sender_avatar_mxc: None,
            sender_avatar_monogram: compute_avatar_monogram(&sender_seed),
            sender_avatar_color_index: compute_avatar_color_index(&sender_seed),
            sender_is_virtual_contributor: false,
            timestamp_ms: now,
            content: MessageContent::Text(body.clone()),
            is_edited: false,
            reply_to: reply_to.map(|target| alkemio_domain::ReplyPreview {
                target_message_id: target,
                sender_id: rt.actor_id,
                sender_name: None,
                snippet: String::new(),
                quoted_excerpt: None,
            }),
            thread_root_id: thread_root,
            thread_summary: None,
            reactions: Vec::new(),
            send_state: SendState::LocalEcho,
            local_echo_id: None,
            server_ts_observed: false,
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

        let main_draft_cleared = rt.store.enqueue_outbox_with_echo_options(
            &item,
            &echo,
            draft_clear,
            require_unredacted_source,
            require_target_membership_gen,
        )?;

        if main_draft_cleared
            && !rt.store.is_retired()
            && let Ok((reset_epoch, cached)) =
                rt.store.list_conversations_fenced(&ChatFilter::All, false)
        {
            let _ =
                self.events
                    .send_rooms_snapshot(rt.session_epoch, &rt.store, reset_epoch, cached);
        }
        let _ = self
            .events
            .send_for_session(rt.session_epoch, CoreEvent::TimelineUpdated { room_id });
        let _ = self
            .events
            .send_for_session(rt.session_epoch, CoreEvent::OutboxUpdated { room_id });
        self.outbox_notify.notify_one();

        Ok(item)
    }

    pub async fn enqueue_media_message(
        &self,
        req: EnqueueMediaRequest,
    ) -> DomainResult<OutboxItem> {
        let rt = self.require_runtime().await?;
        // Use caller-supplied batch `expected_membership_gen` when present (fencing multi-file
        // batches across files), otherwise capture `membership_gen` BEFORE entering
        // `spawn_blocking` staging, rejecting absent/departed rooms immediately.
        let target_gen = match req.expected_membership_gen {
            Some(g) => g,
            None => rt.store.room_membership_gen(req.room_id)?.ok_or_else(|| {
                DomainError::NotFound(format!("room {} not found", req.room_id.0))
            })?,
        };
        #[cfg(test)]
        {
            let hook = self.before_media_stage_blocking.lock().unwrap().take();
            if let Some((arrived, resume)) = hook {
                let _ = arrived.send(());
                let _ = resume.await;
            }
        }
        let stage_source = MediaStageSource::Path(req.local_path.clone());
        self.enqueue_media_message_on(&rt, req, stage_source, None, Some(target_gen))
            .await
    }

    async fn enqueue_media_message_on(
        &self,
        rt: &Arc<ActiveRuntime>,
        req: EnqueueMediaRequest,
        stage_source: MediaStageSource,
        require_unredacted_source: Option<(RoomId, MessageId, i64)>,
        require_target_membership_gen: Option<i64>,
    ) -> DomainResult<OutboxItem> {
        let now = now_ms();
        let txn_id = Uuid::new_v4();
        let echo_id = MessageId(Uuid::now_v7());

        // Acquire the cross-engine / cross-process OS advisory lock on `<account_dir>/.outbox-media.lock`
        // across BOTH file staging and SQLite outbox insert so a second engine/process activating
        // this same account cannot sweep the newly staged file before its outbox row commits.
        let store_clone = rt.store.clone();
        let actor_id = rt.actor_id;
        let room_id = req.room_id;
        let clear_draft_rev = req.clear_draft_rev;
        let (item, main_draft_cleared) =
            tokio::task::spawn_blocking(move || -> DomainResult<(OutboxItem, bool)> {
                let _file_lock = store_clone.lock_outbox_media()?;
                let staged_path = match stage_source {
                    MediaStageSource::Path(path) => {
                        store_clone.stage_outbox_media(txn_id, &path)?
                    }
                    MediaStageSource::OpenedFile(mut file) => {
                        store_clone.stage_outbox_media_from_reader(txn_id, &mut file)?
                    }
                    MediaStageSource::Bytes(bytes) => {
                        store_clone.stage_outbox_media_bytes(txn_id, &bytes)?
                    }
                };

                let placeholder_media = MediaAttachment {
                    mxc_uri: format!("local://{staged_path}"),
                    filename: Some(req.filename.clone()),
                    mime_type: Some(req.mime_type.clone()),
                    size_bytes: None,
                    width: None,
                    height: None,
                    duration_ms: None,
                    thumbnail_mxc_uri: None,
                };
                let echo_content = media_content_for_mime(
                    &req.mime_type,
                    req.is_voice_note,
                    req.caption.clone(),
                    placeholder_media,
                );

                let sender_seed = actor_id.0.to_string();
                let echo = TimelineItem {
                    id: echo_id,
                    matrix_event_id: format!("${}", echo_id.0),
                    room_id,
                    sender_id: actor_id,
                    sender_name: None,
                    sender_avatar_mxc: None,
                    sender_avatar_monogram: compute_avatar_monogram(&sender_seed),
                    sender_avatar_color_index: compute_avatar_color_index(&sender_seed),
                    sender_is_virtual_contributor: false,
                    timestamp_ms: now,
                    content: echo_content,
                    is_edited: false,
                    reply_to: req.reply_to.map(|target| alkemio_domain::ReplyPreview {
                        target_message_id: target,
                        sender_id: actor_id,
                        sender_name: None,
                        snippet: String::new(),
                        quoted_excerpt: None,
                    }),
                    thread_root_id: req.thread_root,
                    thread_summary: None,
                    reactions: Vec::new(),
                    send_state: SendState::LocalEcho,
                    local_echo_id: None,
                    server_ts_observed: false,
                };

                let item = OutboxItem {
                    txn_id,
                    room_id,
                    local_echo_id: echo_id,
                    payload: OutboxPayload::Media {
                        local_path: staged_path.clone(),
                        filename: req.filename,
                        mime_type: req.mime_type,
                        caption: req.caption,
                        is_voice_note: req.is_voice_note,
                        reply_to: req.reply_to,
                        thread_root: req.thread_root,
                        uploaded_mxc: None,
                        uploaded_size: None,
                    },
                    state: OutboxState::Pending,
                    attempts: 0,
                    last_error: None,
                    created_at_ms: now,
                };

                let draft_policy = match clear_draft_rev {
                    Some(rev) if rev > 0 => OutboxDraftClear::IfRev(rev),
                    _ => OutboxDraftClear::None,
                };
                match store_clone.enqueue_outbox_with_echo_options(
                    &item,
                    &echo,
                    draft_policy,
                    require_unredacted_source,
                    require_target_membership_gen,
                ) {
                    Ok(cleared) => Ok((item, cleared)),
                    Err(err) => {
                        store_clone.remove_staged_outbox_media(&staged_path);
                        Err(err)
                    }
                }
            })
            .await
            .map_err(|e| DomainError::Storage(format!("stage media task failed: {e}")))??;

        if main_draft_cleared
            && !rt.store.is_retired()
            && let Ok((reset_epoch, cached)) =
                rt.store.list_conversations_fenced(&ChatFilter::All, false)
        {
            let _ =
                self.events
                    .send_rooms_snapshot(rt.session_epoch, &rt.store, reset_epoch, cached);
        }
        let _ = self
            .events
            .send_for_session(rt.session_epoch, CoreEvent::TimelineUpdated { room_id });
        let _ = self
            .events
            .send_for_session(rt.session_epoch, CoreEvent::OutboxUpdated { room_id });
        self.outbox_notify.notify_one();
        Ok(item)
    }

    /// Forwards an already-sent message (text/formatted or media) from `source_room_id` to
    /// `target_room_id` via the persistent optimistic outbox, without clearing any unsent draft in
    /// `target_room_id` and without re-triggering mentions from the original message.
    pub async fn forward_message(
        &self,
        source_room_id: RoomId,
        message_id: MessageId,
        target_room_id: RoomId,
    ) -> DomainResult<OutboxItem> {
        let rt = self.require_runtime().await?;
        let source_gen = rt
            .store
            .room_membership_gen(source_room_id)?
            .ok_or_else(|| {
                DomainError::NotFound(format!("source room {} not found", source_room_id.0))
            })?;
        let target_gen = rt
            .store
            .room_membership_gen(target_room_id)?
            .ok_or_else(|| {
                DomainError::NotFound(format!("destination room {} not found", target_room_id.0))
            })?;
        let source_ref = Some((source_room_id, message_id, source_gen));
        let target_gen_fence = Some(target_gen);
        if rt.store.is_event_redacted(source_room_id, message_id)? {
            return Err(DomainError::InvalidConfig(
                "cannot forward redacted or call events".into(),
            ));
        }
        let source = match rt.store.get_message(source_room_id, message_id)? {
            Some(item) => item,
            None => rt
                .matrix
                .fetch_event(source_room_id, message_id)
                .await?
                .ok_or_else(|| {
                    DomainError::NotFound(format!(
                        "message {} not found in room {}",
                        message_id.0, source_room_id.0
                    ))
                })?,
        };
        if source.send_state != SendState::Sent {
            return Err(DomainError::InvalidConfig(
                "cannot forward an unsent message".into(),
            ));
        }

        match source.content {
            MessageContent::Text(mut body) => {
                body.mentions = Mentions::default();
                self.ensure_same_runtime(&rt).await?;
                self.enqueue_text_message_on(
                    &rt,
                    target_room_id,
                    body,
                    &[],
                    None,
                    None,
                    OutboxDraftClear::None,
                    source_ref,
                    target_gen_fence,
                )
            }
            MessageContent::Image { caption, media } => {
                self.forward_media_on(
                    &rt,
                    source_ref,
                    target_gen_fence,
                    target_room_id,
                    media,
                    caption,
                    "image/png",
                    false,
                )
                .await
            }
            MessageContent::Video { caption, media } => {
                self.forward_media_on(
                    &rt,
                    source_ref,
                    target_gen_fence,
                    target_room_id,
                    media,
                    caption,
                    "video/mp4",
                    false,
                )
                .await
            }
            MessageContent::Audio {
                caption,
                media,
                is_voice_note,
            } => {
                self.forward_media_on(
                    &rt,
                    source_ref,
                    target_gen_fence,
                    target_room_id,
                    media,
                    caption,
                    "audio/ogg",
                    is_voice_note,
                )
                .await
            }
            MessageContent::File { caption, media } => {
                self.forward_media_on(
                    &rt,
                    source_ref,
                    target_gen_fence,
                    target_room_id,
                    media,
                    caption,
                    "application/octet-stream",
                    false,
                )
                .await
            }
            MessageContent::Call(_) | MessageContent::Redacted => Err(DomainError::InvalidConfig(
                "cannot forward redacted or call events".into(),
            )),
        }
    }

    #[allow(clippy::too_many_arguments)]
    async fn forward_media_on(
        &self,
        rt: &Arc<ActiveRuntime>,
        source_ref: Option<(RoomId, MessageId, i64)>,
        target_gen_fence: Option<i64>,
        target_room_id: RoomId,
        media: MediaAttachment,
        mut caption: Option<MessageBody>,
        fallback_mime: &str,
        is_voice_note: bool,
    ) -> DomainResult<OutboxItem> {
        if let Some(ref mut c) = caption {
            c.mentions = Mentions::default();
        }
        // Hold either an open read-only FD to the immutable `media_cache` blob or the freshly
        // downloaded bytes in memory across the gap into `enqueue_media_message_on` so concurrent
        // LRU cache eviction unlinking the cached path can never fail outbox staging.
        let stage_source = match rt
            .store
            .open_cached_media(&media.mxc_uri, MediaVariant::Original)?
        {
            Some(file) => MediaStageSource::OpenedFile(file),
            None => {
                let mut rt_cancel = rt.cancel_tx.subscribe();
                let mut engine_cancel = self.shutdown_tx.subscribe();
                if *rt_cancel.borrow() || *engine_cancel.borrow() {
                    return Err(DomainError::Unavailable(
                        "media download cancelled by session change or shutdown".into(),
                    ));
                }
                let (bytes, _ct) = tokio::select! {
                    res = rt.matrix.download_media(&media.mxc_uri, MediaVariant::Original) => res?,
                    _ = rt_cancel.wait_for(|&cancelled| cancelled) => {
                        return Err(DomainError::Unavailable(
                            "media download cancelled by session change".into(),
                        ));
                    }
                    _ = engine_cancel.wait_for(|&cancelled| cancelled) => {
                        return Err(DomainError::Unavailable(
                            "media download cancelled by shutdown".into(),
                        ));
                    }
                };
                self.ensure_same_runtime(rt).await?;
                // Best-effort cache population; forwarding stages directly from `bytes` so a
                // transient cache error or immediate LRU eviction cannot fail the forward.
                let _ = rt
                    .store
                    .put_cached_media(&media.mxc_uri, MediaVariant::Original, &bytes);
                MediaStageSource::Bytes(bytes)
            }
        };
        self.ensure_same_runtime(rt).await?;
        let filename = media
            .filename
            .filter(|f| !f.trim().is_empty())
            .unwrap_or_else(|| "attachment".into());
        let mime_type = media
            .mime_type
            .filter(|m| !m.trim().is_empty())
            .unwrap_or_else(|| fallback_mime.into());
        #[cfg(test)]
        {
            let hook = self.before_media_stage_blocking.lock().unwrap().take();
            if let Some((arrived, resume)) = hook {
                let _ = arrived.send(());
                let _ = resume.await;
            }
        }
        self.enqueue_media_message_on(
            rt,
            EnqueueMediaRequest {
                room_id: target_room_id,
                local_path: String::new(),
                filename,
                mime_type,
                caption,
                is_voice_note,
                reply_to: None,
                thread_root: None,
                clear_draft_rev: None,
                expected_membership_gen: None,
            },
            stage_source,
            source_ref,
            target_gen_fence,
        )
        .await
    }

    pub async fn retry_outbox_item(&self, txn_id: Uuid) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        if let Some(room_id) = rt.store.retry_outbox_with_echo(txn_id)? {
            let _ = self
                .events
                .send_for_session(rt.session_epoch, CoreEvent::TimelineUpdated { room_id });
            let _ = self
                .events
                .send_for_session(rt.session_epoch, CoreEvent::OutboxUpdated { room_id });
            self.outbox_notify.notify_one();
        }
        Ok(())
    }

    pub async fn cancel_outbox_item(&self, txn_id: Uuid) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        if let Some(removed) = rt.store.cancel_outbox_with_echo(txn_id)? {
            if let OutboxPayload::Media { ref local_path, .. } = removed.payload {
                rt.store.remove_staged_outbox_media(local_path);
            }
            let _ = self.events.send_for_session(
                rt.session_epoch,
                CoreEvent::TimelineUpdated {
                    room_id: removed.room_id,
                },
            );
            let _ = self.events.send_for_session(
                rt.session_epoch,
                CoreEvent::OutboxUpdated {
                    room_id: removed.room_id,
                },
            );
            // Wake the outbox worker immediately in case cancelling a backed-off head item
            // unblocked a newer queued message in the same room.
            self.outbox_notify.notify_one();
        }
        Ok(())
    }

    pub async fn edit_message(
        &self,
        room_id: RoomId,
        target: MessageId,
        new_body: MessageBody,
    ) -> DomainResult<MessageId> {
        self.edit_message_with_mention_spans(room_id, target, new_body, &[])
            .await
    }

    pub async fn edit_message_with_mention_spans(
        &self,
        room_id: RoomId,
        target: MessageId,
        new_body: MessageBody,
        mention_spans: &[MentionSpan],
    ) -> DomainResult<MessageId> {
        self.edit_message_with_rich_spans(room_id, target, new_body, mention_spans, &[])
            .await
    }

    pub async fn edit_message_with_rich_spans(
        &self,
        room_id: RoomId,
        target: MessageId,
        mut new_body: MessageBody,
        mention_spans: &[MentionSpan],
        preserved_links: &[PreservedLinkSpan],
    ) -> DomainResult<MessageId> {
        let rt = self.require_runtime().await?;
        let mutation_lock = self.reaction_toggle_lock(room_id, target);
        let _mutation_guard = mutation_lock.lock().await;
        self.ensure_same_runtime(&rt).await?;
        if new_body.html.is_none() {
            new_body.html =
                format_outgoing_body_html(&rt, &new_body, mention_spans, preserved_links);
        }
        let baseline_fence = rt.store.snapshot_local_edit_fence(room_id)?;
        let edit_id = rt
            .matrix
            .edit_text_with_txn(room_id, Uuid::new_v4(), target, &new_body)
            .await?;
        let outcome = rt
            .store
            .apply_local_edit(room_id, target, edit_id, &new_body, baseline_fence)
            .unwrap_or(LocalEditOutcome::Ignored);
        if self.ensure_same_runtime(&rt).await.is_ok() {
            match outcome {
                LocalEditOutcome::Applied { summary_updated } => {
                    let _ = self
                        .events
                        .send_for_session(rt.session_epoch, CoreEvent::TimelineUpdated { room_id });
                    if summary_updated
                        && let Ok((reset_epoch, rooms)) =
                            rt.store.list_conversations_fenced(&ChatFilter::All, false)
                    {
                        let _ = self.events.send_rooms_snapshot(
                            rt.session_epoch,
                            &rt.store,
                            reset_epoch,
                            rooms,
                        );
                    }
                }
                LocalEditOutcome::DeferredToReconcile => {
                    self.edit_refresh_notify.notify_one();
                }
                LocalEditOutcome::Ignored => {}
            }
        }
        Ok(edit_id)
    }

    /// Queries every non-redacted reaction on `target` (`GET /relations/{target}/m.annotation/m.reaction`)
    /// enriched with cached actor profiles (best-effort loading room members if any reactor's
    /// profile is not yet cached) so native UI shells can display "who reacted" tooltips/popovers.
    ///
    /// Interruptible by `logout()`, account switch, `shutdown()`, and `force_shutdown()` so a
    /// stalled reaction or member lookup never pins the engine or its `EngineDirLock`.
    pub async fn list_message_reactions(
        &self,
        room_id: RoomId,
        target: MessageId,
    ) -> DomainResult<Vec<ReactionSender>> {
        let rt = self.require_runtime().await?;
        let sender_fence = rt.store.snapshot_reaction_sender_fence(room_id, target)?;
        let mut rt_cancel = rt.cancel_tx.subscribe();
        let mut engine_cancel = self.shutdown_tx.subscribe();
        let raw = tokio::select! {
            res = rt.matrix.fetch_reaction_events(room_id, target) => res?,
            _ = rt_cancel.wait_for(|&cancelled| cancelled) => {
                return Err(DomainError::Unavailable(
                    "reaction lookup cancelled by session change".into(),
                ));
            }
            _ = engine_cancel.wait_for(|&cancelled| cancelled) => {
                return Err(DomainError::Unavailable(
                    "reaction lookup cancelled by shutdown".into(),
                ));
            }
        };
        let sender_entries: Vec<(String, MessageId, ActorId, i64)> = raw
            .iter()
            .map(|ev| {
                (
                    ev.emoji_key.clone(),
                    ev.event_id,
                    ev.sender_id,
                    ev.timestamp_ms,
                )
            })
            .collect();
        let mut senders_changed = false;
        if let Some(fence) = sender_fence
            && self.ensure_same_runtime(&rt).await.is_ok()
            && !rt.store.is_retired()
        {
            senders_changed = rt
                .store
                .set_reaction_senders_for_target_fenced(room_id, target, &sender_entries, fence)
                .unwrap_or(false);
        }
        if raw.is_empty() {
            if senders_changed && self.ensure_same_runtime(&rt).await.is_ok() {
                let _ = self
                    .events
                    .send_for_session(rt.session_epoch, CoreEvent::TimelineUpdated { room_id });
            }
            return Ok(Vec::new());
        }
        let sender_ids: Vec<ActorId> = raw.iter().map(|ev| ev.sender_id).collect();
        let mut profiles = rt.store.get_actor_profiles(&sender_ids)?;
        let mut profiles_changed = false;
        if sender_ids.iter().any(|id| !profiles.contains_key(id)) {
            let members_res = tokio::select! {
                res = rt.matrix.list_members(room_id) => Some(res),
                _ = rt_cancel.wait_for(|&cancelled| cancelled) => {
                    return Err(DomainError::Unavailable(
                        "reaction lookup cancelled by session change".into(),
                    ));
                }
                _ = engine_cancel.wait_for(|&cancelled| cancelled) => {
                    return Err(DomainError::Unavailable(
                        "reaction lookup cancelled by shutdown".into(),
                    ));
                }
            };
            if let Some(Ok(members)) = members_res {
                let observed: Vec<ObservedActorProfile> = members
                    .iter()
                    .map(|m| ObservedActorProfile {
                        actor_id: m.actor_id,
                        display_name: m.display_name.clone(),
                        avatar_mxc: m.avatar_mxc.clone(),
                    })
                    .collect();
                if self.ensure_same_runtime(&rt).await.is_ok() && !rt.store.is_retired() {
                    profiles_changed = rt.store.upsert_actor_profiles(&observed).unwrap_or(false);
                    if let Ok(refreshed) = rt.store.get_actor_profiles(&sender_ids) {
                        profiles = refreshed;
                    }
                }
            }
        }

        if (senders_changed || profiles_changed) && self.ensure_same_runtime(&rt).await.is_ok() {
            let _ = self
                .events
                .send_for_session(rt.session_epoch, CoreEvent::TimelineUpdated { room_id });
        }

        Ok(raw
            .into_iter()
            .map(|ev| {
                let profile = profiles.get(&ev.sender_id);
                let display_name = profile.and_then(|p| p.display_name.clone());
                let avatar_mxc = profile.and_then(|p| p.avatar_mxc.clone());
                let seed = ev.sender_id.0.to_string();
                let label = display_name
                    .as_deref()
                    .filter(|s| !s.trim().is_empty())
                    .unwrap_or(&seed);
                let avatar_monogram = compute_avatar_monogram(label);
                let avatar_color_index = compute_avatar_color_index(&seed);
                ReactionSender {
                    emoji_key: ev.emoji_key,
                    actor_id: ev.sender_id,
                    display_name,
                    avatar_mxc,
                    avatar_monogram,
                    avatar_color_index,
                    event_id: ev.event_id,
                    timestamp_ms: ev.timestamp_ms,
                }
            })
            .collect())
    }

    pub async fn send_reaction(
        &self,
        room_id: RoomId,
        target: MessageId,
        key: &str,
    ) -> DomainResult<MessageId> {
        let rt = self.require_runtime().await?;
        let rxn_id = rt
            .matrix
            .send_reaction_with_txn(room_id, Uuid::new_v4(), target, key)
            .await?;
        let _ = rt.store.record_my_reaction(room_id, target, key, rxn_id);
        let _ = rt
            .store
            .record_observed_reactions(&[ObservedReactionSender {
                room_id,
                target_event_id: target,
                emoji_key: key.to_string(),
                reaction_event_id: rxn_id,
                sender_id: rt.actor_id,
                timestamp_ms: now_ms(),
            }]);
        Ok(rxn_id)
    }

    fn reaction_toggle_lock(&self, room_id: RoomId, target: MessageId) -> Arc<Mutex<()>> {
        let mut map = self
            .reaction_toggle_locks
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        map.retain(|_, weak| weak.strong_count() > 0);
        let key = (room_id, target);
        if let Some(existing) = map.get(&key).and_then(std::sync::Weak::upgrade) {
            existing
        } else {
            let lock = Arc::new(Mutex::new(()));
            map.insert(key, Arc::downgrade(&lock));
            lock
        }
    }

    async fn ensure_same_runtime(&self, expected: &Arc<ActiveRuntime>) -> DomainResult<()> {
        let current = self.require_runtime().await?;
        if !Arc::ptr_eq(expected, &current) {
            return Err(DomainError::Unauthenticated(
                "session changed while reaction toggle was in progress".into(),
            ));
        }
        Ok(())
    }

    /// Authoritatively toggles `key` reaction for the current user on `target`.
    ///
    /// Queries `/_matrix/client/v1/rooms/{room}/relations/{target}/m.annotation/m.reaction`
    /// so reactions placed from other clients (e.g. `client-web`) are detected and redacted
    /// cleanly even though `alkem-io/server-go`'s aggregate chunks only carry `{key, count}`.
    /// Serialized per `(room_id, target)` and fenced to the originating session runtime so
    /// neither rapid clicks, different-emoji refreshes, nor queued clicks across an account
    /// switch can race or mutate the wrong account.
    /// Returns `Ok(true)` if the reaction was added, or `Ok(false)` if removed.
    pub async fn toggle_reaction(
        &self,
        room_id: RoomId,
        target: MessageId,
        key: &str,
    ) -> DomainResult<bool> {
        let trimmed = key.trim();
        if trimmed.is_empty() {
            return Err(DomainError::InvalidConfig(
                "reaction emoji key cannot be empty".into(),
            ));
        }
        // Capture originating session runtime BEFORE waiting on the per-target lock so a
        // queued click from Account A can NEVER inherit Account B's runtime after a switch.
        let rt = self.require_runtime().await?;
        let toggle_lock = self.reaction_toggle_lock(room_id, target);
        let _toggle_guard = toggle_lock.lock().await;
        self.ensure_same_runtime(&rt).await?;

        let sender_fence = rt.store.snapshot_reaction_sender_fence(room_id, target)?;
        let all_reactions = rt.matrix.fetch_reaction_events(room_id, target).await?;
        self.ensure_same_runtime(&rt).await?;
        let my_reactions: Vec<(String, MessageId)> = all_reactions
            .iter()
            .filter(|ev| ev.sender_id == rt.actor_id)
            .map(|ev| (ev.emoji_key.clone(), ev.event_id))
            .collect();
        let all_sender_entries: Vec<(String, MessageId, ActorId, i64)> = all_reactions
            .iter()
            .map(|ev| {
                (
                    ev.emoji_key.clone(),
                    ev.event_id,
                    ev.sender_id,
                    ev.timestamp_ms,
                )
            })
            .collect();
        let _ = rt
            .store
            .set_my_reactions_for_target(room_id, target, &my_reactions);
        if let Some(fence) = sender_fence {
            let _ = rt.store.set_reaction_senders_for_target_fenced(
                room_id,
                target,
                &all_sender_entries,
                fence,
            );
        }

        let matching_ids: Vec<MessageId> = my_reactions
            .iter()
            .filter(|(k, _)| k == trimmed)
            .map(|(_, id)| *id)
            .collect();

        let added_id = if !matching_ids.is_empty() {
            for rxn_id in &matching_ids {
                rt.matrix
                    .redact_with_txn(room_id, Uuid::new_v4(), *rxn_id, None)
                    .await?;
                let _ = rt.store.record_reaction_redaction(room_id, *rxn_id);
            }
            None
        } else {
            let rxn_id = rt
                .matrix
                .send_reaction_with_txn(room_id, Uuid::new_v4(), target, trimmed)
                .await?;
            let _ = rt
                .store
                .record_my_reaction(room_id, target, trimmed, rxn_id);
            let _ = rt.store.record_emoji_reaction_use(trimmed);
            let _ = rt
                .store
                .record_observed_reactions(&[ObservedReactionSender {
                    room_id,
                    target_event_id: target,
                    emoji_key: trimmed.to_string(),
                    reaction_event_id: rxn_id,
                    sender_id: rt.actor_id,
                    timestamp_ms: now_ms(),
                }]);
            Some(rxn_id)
        };

        // Atomically reserve a monotonic write revision AND mark `(room_id, target)` dirty
        // right after the server mutation succeeds:
        // - Older in-flight reconciles (`max_seq < write_rev`) skip overwriting `target` AND
        //   cannot clear the newer `target_dirty_rev`.
        // - If this task is cancelled mid-`/event`, `target` remains durably dirty so the next
        //   reconciliation converges to authoritative server state.
        // - Newer reconciles (`max_seq >= write_rev`) bump `room_event_write_revs` on commit so
        //   a stalled `/event` response from this call cannot overwrite them.
        let reservation = rt.store.reserve_event_mutation(room_id, target)?;

        match rt.matrix.fetch_event_authoritative(room_id, target).await {
            Ok(info) => {
                if let Some(item) = info.item {
                    let _ = rt.store.upsert_message_from_direct_mutation(
                        &item,
                        info.applied_edit_event_id,
                        reservation,
                    );
                    if rt.store.has_pending_edit_refreshes().unwrap_or(false) {
                        self.edit_refresh_notify.notify_one();
                    }
                } else {
                    let _ = rt.store.apply_my_reaction_delta(
                        room_id,
                        target,
                        trimmed,
                        added_id,
                        reservation,
                    );
                }
            }
            Err(_) => {
                let _ = rt.store.apply_my_reaction_delta(
                    room_id,
                    target,
                    trimmed,
                    added_id,
                    reservation,
                );
            }
        }
        if self.ensure_same_runtime(&rt).await.is_ok() {
            let _ = self
                .events
                .send_for_session(rt.session_epoch, CoreEvent::TimelineUpdated { room_id });
        }
        Ok(added_id.is_some())
    }

    pub async fn redact_message(
        &self,
        room_id: RoomId,
        target: MessageId,
        reason: Option<&str>,
    ) -> DomainResult<MessageId> {
        let rt = self.require_runtime().await?;
        let redaction_id = rt
            .matrix
            .redact_with_txn(room_id, Uuid::new_v4(), target, reason)
            .await?;
        let _ = rt.store.remove_my_reaction_by_event_id(room_id, target);
        Ok(redaction_id)
    }

    // ---- Timeline, Threads, Ephemeral State & Search ----

    pub async fn fetch_room_history(
        &self,
        room_id: RoomId,
        from_token: Option<&str>,
        limit: u32,
    ) -> DomainResult<TimelinePage> {
        let rt = self.require_runtime().await?;
        let pre_reset_epoch = rt.matrix.room_reset_epoch(room_id).await;
        let read_fence = rt.store.snapshot_room_read_fence(room_id)?;
        let backfill = rt
            .matrix
            .fetch_messages_with_targets(room_id, from_token, limit)
            .await?;
        let mut page = backfill.page;
        let page_ids: HashSet<MessageId> = page.items.iter().map(|m| m.id).collect();
        // `server-go`'s `/messages` (`eventRender.record`) omits `unsigned.m.relations.m.replace`.
        // Refresh any message targeted by an `m.replace` in this chunk OR already cached as
        // `is_edited == true` authoritatively via `/relations/{id}/m.replace`, carrying
        // `applied_edit_ids` + `unedited_originals` into SQLite for atomic tombstone checks.
        let edit_resolution = refresh_edited_items_authoritatively(
            &rt.matrix,
            &rt.store,
            room_id,
            &mut page.items,
            &backfill.edit_targets,
            false,
            None,
        )
        .await?;
        let mut to_persist =
            Vec::with_capacity(page.items.len() + edit_resolution.extra_items.len());
        to_persist.extend(page.items.iter().cloned());
        to_persist.extend(edit_resolution.extra_items);
        // Persist fetched history pages fenced by `(membership_gen, write_seq, read_ticket)`
        // without touching `room_sync_state`, `room_dirty_targets`, or `write_rev`, and return
        // only main-timeline (non-thread-reply) tombstone-sanitized items from this page.
        let outcome = rt.store.upsert_messages_batch_fenced_with_page_events(
            room_id,
            read_fence,
            &to_persist,
            &edit_resolution.applied_edit_ids,
            &edit_resolution.unedited_originals,
            &edit_resolution.edit_checked_ids,
            &edit_resolution.failed_edit_targets,
            &backfill.relation_links,
            &backfill.redacted_reactions,
            &backfill.redacted_targets,
        )?;
        if outcome.generation_stale {
            return Ok(TimelinePage {
                items: Vec::new(),
                next_batch: None,
                persisted_main_item_ids: Vec::new(),
            });
        }
        if rt.store.has_pending_edit_refreshes().unwrap_or(false) {
            self.edit_refresh_notify.notify_one();
        }
        if rt.store.has_dirty_rooms().unwrap_or(false) {
            self.reconcile_notify.notify_one();
        }
        let persisted_main_item_ids = outcome.persisted_main_item_ids;
        page.items = outcome
            .items
            .into_iter()
            .filter(|item| page_ids.contains(&item.id) && item.thread_root_id.is_none())
            .collect();
        page.persisted_main_item_ids = persisted_main_item_ids;
        if let Ok(Some(room)) = rt.store.get_room(room_id)
            && let Some(last_id) = room.last_message_id
            && let Ok(Some(msg)) = rt.store.get_message(room_id, last_id)
        {
            rt.matrix
                .sync_reconciled_preview(
                    room_id,
                    pre_reset_epoch,
                    last_id,
                    room.last_message_preview,
                    msg.timestamp_ms,
                )
                .await;
        }
        if outcome.preview_cleared
            && let Ok((reset_epoch, cached)) =
                rt.store.list_conversations_fenced(&ChatFilter::All, false)
        {
            let _ =
                self.events
                    .send_rooms_snapshot(rt.session_epoch, &rt.store, reset_epoch, cached);
        }
        let _ = self
            .events
            .send_for_session(rt.session_epoch, CoreEvent::TimelineUpdated { room_id });
        let sender_ids: Vec<ActorId> = page.items.iter().map(|item| item.sender_id).collect();
        spawn_actor_kind_resolution(
            rt,
            self.events.clone(),
            self.shutdown_tx.subscribe(),
            sender_ids,
            vec![room_id],
        );
        Ok(page)
    }

    pub async fn fetch_room_threads(
        &self,
        room_id: RoomId,
        from_token: Option<&str>,
        limit: u32,
    ) -> DomainResult<TimelinePage> {
        let rt = self.require_runtime().await?;
        let mut page = rt.matrix.fetch_threads(room_id, from_token, limit).await?;
        // Resolve edits for all non-redacted unedited thread roots (cold AND warm profiles);
        // any timed-out or 503 lookup falls back cleanly and queues a background refresh.
        let edit_resolution = refresh_edited_items_authoritatively(
            &rt.matrix,
            &rt.store,
            room_id,
            &mut page.items,
            &[],
            true,
            None,
        )
        .await?;
        if !edit_resolution.failed_edit_targets.is_empty() {
            let _ = rt
                .store
                .enqueue_pending_edit_refreshes(room_id, &edit_resolution.failed_edit_targets);
            self.edit_refresh_notify.notify_one();
        }
        page.items = rt.store.sanitize_timeline_items_with_edits(
            &page.items,
            &edit_resolution.applied_edit_ids,
            &edit_resolution.unedited_originals,
            &edit_resolution.failed_edit_targets,
        )?;
        Ok(page)
    }

    pub async fn fetch_thread_replies(
        &self,
        room_id: RoomId,
        root_id: MessageId,
        from_token: Option<&str>,
        limit: u32,
    ) -> DomainResult<TimelinePage> {
        let rt = self.require_runtime().await?;
        let pre_reset_epoch = rt.matrix.room_reset_epoch(room_id).await;
        let read_fence = rt.store.snapshot_room_read_fence(room_id)?;
        let mut page = rt
            .matrix
            .fetch_thread_replies(room_id, root_id, from_token, limit)
            .await?;
        // `server-go`'s `/relations/{root}/m.thread` (`eventRender.record`) omits `m.replace`.
        // Resolve latest non-redacted edits for ALL non-redacted unedited replies (both cold and
        // warm profiles) via bounded `/relations/{id}/m.replace` BEFORE persisting; any 503 or
        // stalled edit lookup never discards the page and queues a background edit refresh instead.
        let edit_resolution = refresh_edited_items_authoritatively(
            &rt.matrix,
            &rt.store,
            room_id,
            &mut page.items,
            &[],
            true,
            Some(root_id),
        )
        .await?;
        let outcome = rt.store.upsert_messages_batch_fenced(
            room_id,
            read_fence,
            &page.items,
            &edit_resolution.applied_edit_ids,
            &edit_resolution.unedited_originals,
            &edit_resolution.edit_checked_ids,
            &edit_resolution.failed_edit_targets,
        )?;
        if outcome.generation_stale {
            return Ok(TimelinePage {
                items: Vec::new(),
                next_batch: None,
                persisted_main_item_ids: Vec::new(),
            });
        }
        if rt.store.has_pending_edit_refreshes().unwrap_or(false) {
            self.edit_refresh_notify.notify_one();
        }
        if rt.store.has_dirty_rooms().unwrap_or(false) {
            self.reconcile_notify.notify_one();
        }
        page.items = outcome.items;
        if let Ok(Some(room)) = rt.store.get_room(room_id)
            && let Some(last_id) = room.last_message_id
            && let Ok(Some(msg)) = rt.store.get_message(room_id, last_id)
        {
            rt.matrix
                .sync_reconciled_preview(
                    room_id,
                    pre_reset_epoch,
                    last_id,
                    room.last_message_preview,
                    msg.timestamp_ms,
                )
                .await;
        }
        if outcome.preview_cleared
            && let Ok((reset_epoch, cached)) =
                rt.store.list_conversations_fenced(&ChatFilter::All, false)
        {
            let _ =
                self.events
                    .send_rooms_snapshot(rt.session_epoch, &rt.store, reset_epoch, cached);
        }
        Ok(page)
    }

    pub async fn set_typing(&self, room_id: RoomId, typing: bool) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        if typing
            && !rt
                .store
                .get_app_preferences()
                .map(|p| p.send_typing_indicators)
                .unwrap_or(true)
        {
            return Ok(());
        }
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
        let private = private
            || !rt
                .store
                .get_app_preferences()
                .map(|p| p.send_read_receipts)
                .unwrap_or(true);
        let mut rt_cancel = rt.cancel_tx.subscribe();
        let mut engine_cancel = self.shutdown_tx.subscribe();
        if *rt_cancel.borrow() || *engine_cancel.borrow() || rt.store.is_retired() {
            return Ok(());
        }
        // Capture BOTH room-reset coordination token and `(membership_gen, marked_unread_rev)`
        // BEFORE issuing any HTTP request so a concurrent VC conversation reset, departure,
        // session switch, or newer manual "Mark as Unread" aborts before `/read_markers` is
        // sent and can never clear a newer manual unread mark or mutate post-reset SQLite state.
        let Some((captured_reset_seq, reset_counters, mut room_reset_rx)) =
            rt.capture_room_reset_token(room_id)
        else {
            return Ok(());
        };
        let Some(fence) = rt.store.room_marked_unread_fence(room_id)? else {
            return Ok(());
        };
        let marked_unread_fence = if thread_root.is_none() {
            Some(Some(fence))
        } else {
            None
        };

        tokio::select! {
            biased;
            _ = rt_cancel.changed() => return Ok(()),
            _ = engine_cancel.changed() => return Ok(()),
            _ = room_reset_rx.changed() => return Ok(()),
            res = rt
                .matrix
                .send_read_receipt(room_id, event_id, private, thread_root) => res?,
        };

        if thread_root.is_none() {
            let was_marked_unread = rt.store.is_room_marked_unread(room_id).unwrap_or(false);
            if *rt_cancel.borrow() || *engine_cancel.borrow() || rt.store.is_retired() {
                return Ok(());
            }
            if !rt.is_room_reset_unchanged(room_id, captured_reset_seq) {
                return Ok(());
            }
            if let Some(Some(expected)) = marked_unread_fence
                && rt.store.room_marked_unread_fence(room_id)? != Some(expected)
            {
                return Ok(());
            }
            tokio::select! {
                biased;
                _ = rt_cancel.changed() => return Ok(()),
                _ = engine_cancel.changed() => return Ok(()),
                _ = room_reset_rx.changed() => return Ok(()),
                res = rt
                    .matrix
                    .set_read_markers(room_id, event_id, (!private).then_some(event_id)) => res?,
            };
            if *rt_cancel.borrow() || *engine_cancel.borrow() || rt.store.is_retired() {
                return Ok(());
            }
            if !rt.is_room_reset_unchanged(room_id, captured_reset_seq) {
                return Ok(());
            }
            // Re-read the server's `m.fully_read` marker (`GET .../account_data/m.fully_read`)
            // because `server-go` returns HTTP 200 even when a stale `/read_markers` request leaves
            // a newer marker in place (`matrix_read_marks.sql:38`), then apply the result through
            // our single monotonic SQLite transaction so an out-of-order delayed GET can never move
            // `fully_read_event_id` backward or delete newer pending candidates.
            let confirmed_id = tokio::select! {
                biased;
                _ = rt_cancel.changed() => return Ok(()),
                _ = engine_cancel.changed() => return Ok(()),
                _ = room_reset_rx.changed() => return Ok(()),
                res = rt.matrix.fetch_fully_read(room_id) => res.ok().flatten().unwrap_or(event_id),
            };
            let cached_for_broadcast = {
                if self.shut_down.load(Ordering::Acquire)
                    || rt.store.is_retired()
                    || *rt_cancel.borrow()
                    || *engine_cancel.borrow()
                {
                    return Ok(());
                }
                let reset_map = rt
                    .room_reset_state
                    .lock()
                    .unwrap_or_else(|e| e.into_inner());
                if !reset_map
                    .get(&room_id)
                    .is_none_or(|e| e.active_count == 0 && e.seq == captured_reset_seq)
                {
                    return Ok(());
                }
                let updated = match rt.store.set_room_fully_read_fenced(
                    room_id,
                    confirmed_id,
                    Some(event_id),
                    marked_unread_fence,
                ) {
                    Ok(v) => v,
                    Err(DomainError::Unavailable(_)) if rt.store.is_retired() => return Ok(()),
                    Err(err) => return Err(err),
                };
                let cached = if updated.is_some()
                    && !self.shut_down.load(Ordering::Acquire)
                    && !rt.store.is_retired()
                {
                    rt.store
                        .list_conversations_fenced(&ChatFilter::All, false)
                        .ok()
                } else {
                    None
                };
                drop(reset_map);
                cached
            };
            if let Some((store_reset_epoch, cached)) = cached_for_broadcast {
                let _ = self.events.send_rooms_snapshot_with_room_reset(
                    rt.session_epoch,
                    &rt.store,
                    store_reset_epoch,
                    RoomResetFence {
                        counters: reset_counters,
                        expected_seq: captured_reset_seq,
                        require_idle: true,
                    },
                    cached,
                );
                if was_marked_unread
                    && !*rt_cancel.borrow()
                    && !*engine_cancel.borrow()
                    && !rt.store.is_retired()
                {
                    let op_lock = rt.marked_unread_op_lock(room_id);
                    let _guard = op_lock.lock().await;
                    if !*rt_cancel.borrow()
                        && !*engine_cancel.borrow()
                        && !rt.store.is_retired()
                        && !rt.store.is_room_marked_unread(room_id).unwrap_or(false)
                    {
                        let clear_res = tokio::select! {
                            biased;
                            _ = rt_cancel.changed() => None,
                            _ = engine_cancel.changed() => None,
                            _ = room_reset_rx.changed() => None,
                            res = rt.matrix.set_room_marked_unread(room_id, false) => Some(res),
                        };
                        if let Some(Ok(true)) = clear_res {
                            rt.matrix
                                .record_confirmed_room_marked_unread(room_id, false)
                                .await;
                        }
                    }
                }
            }
        }
        Ok(())
    }

    /// Toggles cross-device per-room mute state via standard Matrix override push rules
    /// (`PUT`/`DELETE /_matrix/client/v3/pushrules/global/override/{roomId}`, matching
    /// `server-go` `push_rules.go`, `client-web`, and Element X) and persists locally in SQLite.
    pub async fn set_room_muted(&self, room_id: RoomId, muted: bool) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        let mute_lock = rt.mute_op_lock(room_id);
        let _mute_guard = mute_lock.lock().await;
        self.ensure_same_runtime(&rt).await?;
        rt.matrix.set_room_muted(room_id, muted).await?;
        if self.ensure_same_runtime(&rt).await.is_ok() && !rt.store.is_retired() {
            rt.matrix.record_confirmed_room_mute(room_id, muted).await;
            if rt.store.set_room_muted(room_id, muted)?.is_some()
                && !rt.store.is_retired()
                && let Ok((reset_epoch, cached)) =
                    rt.store.list_conversations_fenced(&ChatFilter::All, false)
            {
                let _ = self.events.send_rooms_snapshot(
                    rt.session_epoch,
                    &rt.store,
                    reset_epoch,
                    cached,
                );
            }
        }
        Ok(())
    }

    /// Toggles cross-device per-room "Mark as Unread" state via standard Matrix v1.12
    /// `m.marked_unread` room account data (`PUT .../rooms/{roomId}/account_data/m.marked_unread`),
    /// falling back cleanly to local SQLite on HTTP `404` for older servers that do not yet
    /// serve room account data.
    pub async fn set_room_marked_unread(
        &self,
        room_id: RoomId,
        marked_unread: bool,
    ) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        let mu_lock = rt.marked_unread_op_lock(room_id);
        let _mu_guard = mu_lock.lock().await;
        self.ensure_same_runtime(&rt).await?;
        let synced_to_server = rt
            .matrix
            .set_room_marked_unread(room_id, marked_unread)
            .await?;
        if self.ensure_same_runtime(&rt).await.is_ok() && !rt.store.is_retired() {
            if synced_to_server {
                rt.matrix
                    .record_confirmed_room_marked_unread(room_id, marked_unread)
                    .await;
            }
            if rt
                .store
                .set_room_marked_unread(room_id, marked_unread)?
                .is_some()
                && !rt.store.is_retired()
                && let Ok((reset_epoch, cached)) =
                    rt.store.list_conversations_fenced(&ChatFilter::All, false)
            {
                let _ = self.events.send_rooms_snapshot(
                    rt.session_epoch,
                    &rt.store,
                    reset_epoch,
                    cached,
                );
            }
        }
        Ok(())
    }

    /// Authoritative "Mark Room as Read" operation fenced on `(membership_gen, marked_unread_rev)`
    /// captured BEFORE any network call:
    /// 1. Resolves the latest `.sent` event using each event's OWN verified server
    ///    `origin_server_ts` (never trusting client-clock outbox echoes `server_ts_observed = 0`
    ///    or conflating `room.last_message_id` with unrelated SDK activity `room.last_message_ts_ms`,
    ///    and paginating `/messages` when local timestamps are incomplete or cache is cold so a
    ///    page of reactions/edits/state events cannot mask an older `.sent` message). A stalled
    ///    (repeated or empty) pagination cursor errors instead of mistaking the room for empty.
    /// 2. If a `.sent` target exists, posts room-wide unthreaded `/read_markers` (`m.fully_read` +
    ///    unthreaded `m.read` — accepted by `server-go` for both main messages and thread replies)
    ///    and commits via `set_room_fully_read_fenced_with_timestamps(..., Some(fence))` carrying
    ///    the verified server `origin_server_ts` so cold-cache rooms clear `unread_count`
    ///    immediately.
    /// 3. If the room is genuinely empty (all `/messages` pages exhausted with `next_batch == None`
    ///    and no local or server `.sent` events), clears `is_marked_unread` via SQLite-fenced
    ///    `set_room_marked_unread_fenced(..., fence)`.
    /// 4. Honors runtime/engine cancellation across every network boundary (aborting in-flight
    ///    history lookups and never posting a receipt or mutating SQLite on a retired runtime),
    ///    broadcasts `CoreEvent::RoomsUpdated` (fenced on `Arc::ptr_eq`), and returns `Ok(true)`
    ///    ONLY when the refreshed room row is confirmed `unread_count == 0 && !is_marked_unread`.
    pub async fn mark_room_as_read(&self, room_id: RoomId) -> DomainResult<bool> {
        let rt = self.require_runtime().await?;
        let mut rt_cancel = rt.cancel_tx.subscribe();
        let mut engine_cancel = self.shutdown_tx.subscribe();
        let cancelled_err = || {
            DomainError::Unavailable(
                "mark_room_as_read cancelled by session change or shutdown".into(),
            )
        };
        if *rt_cancel.borrow() || *engine_cancel.borrow() {
            return Err(cancelled_err());
        }

        let Some(fence) = rt.store.room_marked_unread_fence(room_id)? else {
            return Ok(false);
        };
        let was_marked_unread = rt.store.is_room_marked_unread(room_id).unwrap_or(false);
        let Some((captured_reset_seq, reset_counters, mut room_reset_rx)) =
            rt.capture_room_reset_token(room_id)
        else {
            return Ok(false);
        };

        let mut page_server_timestamps: Vec<(MessageId, i64)> = Vec::new();
        let target_event: Option<(MessageId, Option<i64>, Option<ActorId>)> = match rt
            .store
            .resolve_latest_sent_receipt_target(room_id)?
        {
            ReceiptTargetLookup::Resolved(id) => {
                let sender = rt
                    .store
                    .get_message(room_id, id)
                    .ok()
                    .flatten()
                    .map(|m| m.sender_id);
                Some((id, None, sender))
            }
            ReceiptTargetLookup::NeedsServerTail(local_fallback) => {
                // Paginate `/messages` backwards until a decoded `.sent` timeline message is
                // found or history is genuinely exhausted (`next_batch == None`). A repeated
                // or empty continuation token fails instead of misclassifying the room as
                // empty, and session switch / shutdown / room reset aborts any in-flight fetch.
                let mut cursor: Option<String> = None;
                let mut seen_tokens: std::collections::HashSet<String> =
                    std::collections::HashSet::new();
                let mut server_latest: Option<(MessageId, i64, ActorId)> = None;
                loop {
                    if *rt_cancel.borrow() || *engine_cancel.borrow() {
                        return Err(cancelled_err());
                    }
                    if !rt.is_room_reset_unchanged(room_id, captured_reset_seq) {
                        return Ok(false);
                    }
                    let page = tokio::select! {
                        biased;
                        _ = rt_cancel.changed() => return Err(cancelled_err()),
                        _ = engine_cancel.changed() => return Err(cancelled_err()),
                        _ = room_reset_rx.changed() => return Ok(false),
                        res = rt.matrix.fetch_messages(room_id, cursor.as_deref(), 50) => res?,
                    };
                    if *rt_cancel.borrow() || *engine_cancel.borrow() {
                        return Err(cancelled_err());
                    }
                    if !rt.is_room_reset_unchanged(room_id, captured_reset_seq) {
                        return Ok(false);
                    }
                    let sent_items: Vec<(MessageId, i64, ActorId)> = page
                        .items
                        .into_iter()
                        .filter(|item| item.send_state == SendState::Sent)
                        .map(|item| (item.id, item.timestamp_ms, item.sender_id))
                        .collect();
                    if let Some(latest) = sent_items.iter().copied().max_by_key(|&(_, ts, _)| ts) {
                        page_server_timestamps =
                            sent_items.iter().map(|&(id, ts, _)| (id, ts)).collect();
                        server_latest = Some(latest);
                        break;
                    }
                    match page.next_batch {
                        Some(next) if !next.is_empty() && seen_tokens.insert(next.clone()) => {
                            cursor = Some(next);
                        }
                        Some(_) => {
                            return Err(DomainError::Unavailable(
                                "history pagination stalled while resolving read target".into(),
                            ));
                        }
                        None => break,
                    }
                }
                let local_sender = |lid: MessageId| {
                    rt.store
                        .get_message(room_id, lid)
                        .ok()
                        .flatten()
                        .map(|m| m.sender_id)
                };
                match (server_latest, local_fallback) {
                    (Some((sid, sts, ssender)), Some((lid, lts))) => {
                        if sts >= lts {
                            Some((sid, Some(sts), Some(ssender)))
                        } else {
                            Some((lid, Some(lts), local_sender(lid)))
                        }
                    }
                    (Some((sid, sts, ssender)), None) => Some((sid, Some(sts), Some(ssender))),
                    (None, Some((lid, lts))) => Some((lid, Some(lts), local_sender(lid))),
                    (None, None) => None,
                }
            }
        };

        if *rt_cancel.borrow() || *engine_cancel.borrow() {
            return Err(cancelled_err());
        }
        // Re-check BOTH in-flight conversation reset coordination AND SQLite
        // `(membership_gen, marked_unread_rev)` AFTER any `/messages` pagination and BEFORE
        // dispatching `/read_markers` so a concurrent reset, departure, or explicit re-mark as
        // unread can never mark a post-reset message read on the server.
        if !rt.is_room_reset_unchanged(room_id, captured_reset_seq)
            || rt.store.room_marked_unread_fence(room_id)? != Some(fence)
        {
            return Ok(false);
        }

        let private_receipt = !rt
            .store
            .get_app_preferences()
            .map(|p| p.send_read_receipts)
            .unwrap_or(true);
        // A muted room always reports `unread_count == 0` under server-go#379/#402 even when
        // older peer messages remain unread, so muted rooms must still advance `m.read` so
        // unmuting later never resurrects stale unreads.
        let room_may_have_unread = rt
            .store
            .get_room(room_id)
            .ok()
            .flatten()
            .is_none_or(|r| r.unread_count > 0 || r.highlight_count > 0 || r.is_muted);
        let commit_payload = if let Some((event_id, event_server_ts, event_sender)) = target_event {
            // Avoid posting a wasted `m.read` receipt on our own newest message when there
            // are no unread peer notifications to clear (matches `client-web#10960` /
            // `server-go#402`): `m.fully_read` still advances cross-device scroll position
            // without waking every other member of the room.
            let include_read_receipt = event_sender != Some(rt.actor_id) || room_may_have_unread;
            tokio::select! {
                biased;
                _ = rt_cancel.changed() => return Err(cancelled_err()),
                _ = engine_cancel.changed() => return Err(cancelled_err()),
                _ = room_reset_rx.changed() => return Ok(false),
                res = rt.matrix.mark_room_read_unthreaded(
                    room_id,
                    event_id,
                    private_receipt,
                    include_read_receipt,
                ) => res?,
            };
            if *rt_cancel.borrow() || *engine_cancel.borrow() {
                return Err(cancelled_err());
            }
            if !rt.is_room_reset_unchanged(room_id, captured_reset_seq) {
                return Ok(false);
            }
            let confirmed_id = tokio::select! {
                biased;
                _ = rt_cancel.changed() => return Err(cancelled_err()),
                _ = engine_cancel.changed() => return Err(cancelled_err()),
                _ = room_reset_rx.changed() => return Ok(false),
                res = rt.matrix.fetch_fully_read(room_id) => res.ok().flatten().unwrap_or(event_id),
            };
            let mut verified_timestamps: Vec<(MessageId, i64)> = Vec::new();
            if let Some(ts) = event_server_ts {
                verified_timestamps.push((event_id, ts));
            }
            if confirmed_id != event_id
                && let Some(&(_, cts)) = page_server_timestamps
                    .iter()
                    .find(|&&(id, _)| id == confirmed_id)
            {
                verified_timestamps.push((confirmed_id, cts));
            }
            Some((event_id, confirmed_id, verified_timestamps))
        } else {
            None
        };

        #[cfg(test)]
        {
            let hook = self.before_mark_room_read_commit.lock().unwrap().take();
            if let Some((arrived, resume)) = hook {
                let _ = arrived.send(());
                let _ = resume.await;
            }
        }

        // Hold ONLY `rt.room_reset_state.lock()` across the single-room SQLite commit (strict
        // `room_reset_state -> store` lock order, NEVER holding `self.runtime.read()` across
        // SQLite so graceful shutdown's `runtime.write()` never stalls behind SQLite):
        // 1. No `begin_room_reset(room_id)` can register between the reset-fence check and SQLite
        //    commit.
        // 2. Sign-out, account switch, graceful shutdown, and `force_shutdown()` all invoke
        //    lock-free `store.retire_lock_free()` (ADR-0008 SQLite `commit_hook` boundary).
        // 3. Broadcast `CoreEvent::RoomsUpdated` under `self.runtime.read()` (ZERO SQLite held
        //    under `runtime.read()`) so account switch / sign-out (`runtime.write()`) can NEVER
        //    be raced by a displaced account's snapshot, while `force_shutdown()` never blocks on
        //    `runtime.write()` or subscriber wakers.
        let (updated, cached_for_broadcast) = {
            if self.shut_down.load(Ordering::Acquire)
                || rt.store.is_retired()
                || *rt_cancel.borrow()
                || *engine_cancel.borrow()
            {
                return Err(cancelled_err());
            }
            let reset_map = rt
                .room_reset_state
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            if !reset_map
                .get(&room_id)
                .is_none_or(|e| e.active_count == 0 && e.seq == captured_reset_seq)
            {
                return Ok(false);
            }
            let updated =
                if let Some((event_id, confirmed_id, verified_timestamps)) = commit_payload {
                    rt.store.set_room_fully_read_fenced_with_timestamps(
                        room_id,
                        confirmed_id,
                        Some(event_id),
                        &verified_timestamps,
                        Some(Some(fence)),
                    )?
                } else {
                    rt.store
                        .set_room_marked_unread_fenced(room_id, false, fence)?
                };
            let cached = if updated.is_some()
                && !self.shut_down.load(Ordering::Acquire)
                && !rt.store.is_retired()
            {
                rt.store
                    .list_conversations_fenced(&ChatFilter::All, false)
                    .ok()
            } else {
                None
            };
            drop(reset_map);
            (updated, cached)
        };

        if let Some((store_reset_epoch, cached)) = cached_for_broadcast {
            #[cfg(test)]
            {
                let barrier = self
                    .before_mark_room_read_broadcast
                    .lock()
                    .unwrap_or_else(|e| e.into_inner())
                    .take();
                if let Some((arrived_tx, resume_rx)) = barrier {
                    let _ = arrived_tx.send(());
                    let _ = resume_rx.await;
                }
            }
            // Publish lock-free (ZERO `runtime.read()` or `room_reset_state` lock held across
            // `broadcast::Sender::send()`): `CoreEventReceiver` enforces the atomic session,
            // cross-room `store_reset_epoch`, per-room reset, and shutdown fences on delivery so
            // neither stalled subscriber wakers nor late pre-reset (same-room OR other-room) /
            // pre-shutdown broadcasts can cause stalls or stale snapshots.
            let _ = self.events.send_rooms_snapshot_with_room_reset(
                rt.session_epoch,
                &rt.store,
                store_reset_epoch,
                RoomResetFence {
                    counters: reset_counters,
                    expected_seq: captured_reset_seq,
                    require_idle: true,
                },
                cached,
            );
        }

        // Confirm against the current room state (only returning `true` when this call's fenced
        // write was accepted AND the room is now both `unread_count == 0` and `!is_marked_unread`).
        if updated.is_some()
            && was_marked_unread
            && !*rt_cancel.borrow()
            && !*engine_cancel.borrow()
            && !rt.store.is_retired()
        {
            let op_lock = rt.marked_unread_op_lock(room_id);
            let _guard = op_lock.lock().await;
            if !*rt_cancel.borrow()
                && !*engine_cancel.borrow()
                && !rt.store.is_retired()
                && !rt.store.is_room_marked_unread(room_id).unwrap_or(false)
            {
                let clear_res = tokio::select! {
                    biased;
                    _ = rt_cancel.changed() => None,
                    _ = engine_cancel.changed() => None,
                    _ = room_reset_rx.changed() => None,
                    res = rt.matrix.set_room_marked_unread(room_id, false) => Some(res),
                };
                if let Some(Ok(true)) = clear_res {
                    rt.matrix
                        .record_confirmed_room_marked_unread(room_id, false)
                        .await;
                }
            }
        }
        Ok(updated.is_some_and(|r| r.unread_count == 0 && !r.is_marked_unread))
    }

    /// Fetches (or returns cached) SSRF-safe OpenGraph / HTML metadata preview (plus pinned local
    /// thumbnail) for a public `http://` or `https://` URL. Deduplicates concurrent in-flight
    /// requests inside a detached runtime-scoped task so cancelling one UI caller never cancels
    /// the shared fetch for other waiting callers, while still aborting on session switch/shutdown.
    pub async fn fetch_url_preview(&self, raw_url: &str) -> DomainResult<Option<UrlPreview>> {
        self.fetch_url_preview_with_policy(raw_url, url_preview::PreviewFetchPolicy::strict())
            .await
    }

    async fn fetch_url_preview_with_policy(
        &self,
        raw_url: &str,
        policy: url_preview::PreviewFetchPolicy,
    ) -> DomainResult<Option<UrlPreview>> {
        let rt = self.require_runtime().await?;
        let mut rt_cancel = rt.cancel_tx.subscribe();
        let mut engine_cancel = self.shutdown_tx.subscribe();
        if *rt_cancel.borrow() || *engine_cancel.borrow() {
            return Err(DomainError::Unavailable(
                "url preview cancelled by session change or shutdown".into(),
            ));
        }
        let Some(normalized) = policy.sanitize_url(raw_url).map(|u| u.to_string()) else {
            return Ok(None);
        };
        let cache_key = format!("{}{normalized}", url_preview::PREVIEW_CACHE_VERSION_PREFIX);
        if let Some(cached) = rt.store.get_cached_url_preview(&cache_key)? {
            if let Some(mut preview) = cached {
                // If LRU `media_cache` evicted the thumbnail file since the preview was cached,
                // drop the stale path instead of returning a dangling file reference.
                if let Some(ref p) = preview.image_local_path
                    && !Path::new(p).is_file()
                {
                    preview.image_local_path = None;
                }
                return Ok(Some(preview));
            }
            return Ok(None);
        }

        // Single-flight lookup or spawn of a detached runtime-scoped fetch task.
        // Re-check persisted `cancel_tx` / `shutdown_tx` (set via `send_replace(true)`) so a
        // caller that captured `rt` just before account switch/shutdown never starts a fetch.
        let mut rx = {
            let mut guard = rt
                .inflight_url_previews
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            if *rt.cancel_tx.borrow() || *self.shutdown_tx.borrow() {
                return Err(DomainError::Unavailable(
                    "url preview cancelled by session change or shutdown".into(),
                ));
            }
            if let Some(existing_rx) = guard.get(&normalized) {
                existing_rx.clone()
            } else {
                let (tx, rx) = watch::channel(None);
                guard.insert(normalized.clone(), rx.clone());

                let rt_task = rt.clone();
                let mut rt_cancel_task = rt.cancel_tx.subscribe();
                let mut engine_cancel_task = self.shutdown_tx.subscribe();
                let url_task = normalized.clone();
                let cache_key_task = cache_key.clone();

                tokio::spawn(async move {
                    struct InflightGuard {
                        map: InflightUrlPreviews,
                        key: String,
                    }
                    impl Drop for InflightGuard {
                        fn drop(&mut self) {
                            if let Ok(mut guard) = self.map.lock() {
                                guard.remove(&self.key);
                            }
                        }
                    }
                    let _cleanup = InflightGuard {
                        map: rt_task.inflight_url_previews.clone(),
                        key: url_task.clone(),
                    };
                    if *rt_cancel_task.borrow() || *engine_cancel_task.borrow() {
                        return;
                    }

                    let outcome = tokio::select! {
                        res = url_preview::fetch_url_preview_with_policy(&url_task, &rt_task.store, policy) => res,
                        _ = rt_cancel_task.wait_for(|&c| c) => return,
                        _ = engine_cancel_task.wait_for(|&c| c) => return,
                    };

                    let result = match outcome {
                        url_preview::PreviewFetchOutcome::Preview(preview) => {
                            let _ = rt_task.store.put_cached_url_preview(
                                &cache_key_task,
                                Some(&preview),
                                url_preview::POSITIVE_CACHE_TTL_MS,
                            );
                            Some(preview)
                        }
                        url_preview::PreviewFetchOutcome::EmptyCacheable => {
                            let _ = rt_task.store.put_cached_url_preview(
                                &cache_key_task,
                                None,
                                url_preview::NEGATIVE_CACHE_TTL_MS,
                            );
                            None
                        }
                        url_preview::PreviewFetchOutcome::TransientFailure => None,
                    };
                    let _ = tx.send(Some(result));
                });

                rx
            }
        };

        loop {
            if let Some(result) = rx.borrow().clone() {
                return Ok(result);
            }
            tokio::select! {
                changed = rx.changed() => {
                    if changed.is_err() {
                        // Task exited without publishing because session/shutdown cancelled it.
                        return Err(DomainError::Unavailable(
                            "url preview cancelled by session change or shutdown".into(),
                        ));
                    }
                }
                _ = rt_cancel.wait_for(|&c| c) => {
                    return Err(DomainError::Unavailable(
                        "url preview cancelled by session change".into(),
                    ));
                }
                _ = engine_cancel.wait_for(|&c| c) => {
                    return Err(DomainError::Unavailable(
                        "url preview cancelled by shutdown".into(),
                    ));
                }
            }
        }
    }

    pub fn cached_actor_presence(&self) -> DomainResult<HashMap<ActorId, PresenceState>> {
        self.require_store()?.list_all_actor_presence()
    }

    pub async fn refresh_actor_presence(
        &self,
        actor_id: ActorId,
    ) -> DomainResult<Option<PresenceState>> {
        let rt = self.require_runtime().await?;
        match rt.store.actor_kind(actor_id)? {
            Some(kind) if alkemio_store::is_non_human_actor_kind(&kind) => return Ok(None),
            None => {
                spawn_actor_kind_resolution(
                    rt,
                    self.events.clone(),
                    self.shutdown_tx.subscribe(),
                    vec![actor_id],
                    Vec::new(),
                );
                return Ok(None);
            }
            Some(_) => {}
        }
        let before_epoch = rt.presence_sync_epoch.load(Ordering::Acquire);
        let state = rt.matrix.get_presence(actor_id).await?;
        if let Some(presence) = state
            && rt.presence_sync_epoch.load(Ordering::Acquire) == before_epoch
            && rt
                .store
                .upsert_actor_presence(&[(actor_id, presence)])
                .unwrap_or(false)
            && self.ensure_same_runtime(&rt).await.is_ok()
        {
            if let Ok((reset_epoch, cached)) =
                rt.store.list_conversations_fenced(&ChatFilter::All, false)
            {
                let _ = self.events.send_rooms_snapshot(
                    rt.session_epoch,
                    &rt.store,
                    reset_epoch,
                    cached,
                );
            }
            let _ = self
                .events
                .send_for_session(rt.session_epoch, CoreEvent::PresenceUpdated);
        }
        Ok(state)
    }

    pub async fn set_presence(
        &self,
        presence: PresenceState,
        status_msg: Option<&str>,
    ) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        rt.matrix.set_presence(presence, status_msg).await?;
        if rt
            .store
            .upsert_actor_presence(&[(rt.matrix.my_actor_id(), presence)])
            .unwrap_or(false)
            && self.ensure_same_runtime(&rt).await.is_ok()
        {
            let _ = self
                .events
                .send_for_session(rt.session_epoch, CoreEvent::PresenceUpdated);
        }
        Ok(())
    }

    pub async fn search_messages(
        &self,
        term: &str,
        rooms: Option<&[RoomId]>,
        limit: u32,
        next_batch: Option<&str>,
    ) -> DomainResult<SearchResults> {
        let rt = self.require_runtime().await?;
        let mut results = rt
            .matrix
            .search_messages(term, rooms, limit, next_batch)
            .await?;
        for hit in &mut results.hits {
            let _ = rt
                .store
                .hydrate_timeline_items(std::slice::from_mut(&mut hit.message));
            let _ = rt.store.hydrate_timeline_items(&mut hit.events_before);
            let _ = rt.store.hydrate_timeline_items(&mut hit.events_after);
        }
        Ok(results)
    }

    // ---- Media Pipeline (Account-Scoped LRU Cache + Authenticated Fetch + Streaming Progress) ----

    pub async fn fetch_media_path(
        &self,
        mxc_uri: &str,
        variant: MediaVariant,
    ) -> DomainResult<PathBuf> {
        self.fetch_media_path_tracked(mxc_uri, variant, None, None)
            .await
    }

    /// Fetches media from the LRU cache or streams it from the homeserver, emitting throttled
    /// [`CoreEvent::MediaTransferProgress`] events when `transfer_id` is supplied and allowing
    /// live abort via [`Self::cancel_media_transfer`]. Never writes partial bytes to the cache.
    pub async fn fetch_media_path_tracked(
        &self,
        mxc_uri: &str,
        variant: MediaVariant,
        transfer_id: Option<String>,
        room_id: Option<RoomId>,
    ) -> DomainResult<PathBuf> {
        let rt = self.require_runtime().await?;
        self.fetch_media_path_on(&rt, mxc_uri, variant, transfer_id, room_id)
            .await
    }

    async fn fetch_media_path_on(
        &self,
        rt: &ActiveRuntime,
        mxc_uri: &str,
        variant: MediaVariant,
        transfer_id: Option<String>,
        room_id: Option<RoomId>,
    ) -> DomainResult<PathBuf> {
        if let Some(cached) = rt.store.get_cached_media(mxc_uri, variant)? {
            if let Some(tid) = transfer_id {
                let sz = std::fs::metadata(&cached).map(|m| m.len()).unwrap_or(0);
                let _ = self.events.send_for_session(
                    rt.session_epoch,
                    CoreEvent::MediaTransferProgress {
                        transfer_id: tid,
                        room_id,
                        mxc_uri: Some(mxc_uri.to_string()),
                        is_upload: false,
                        bytes_transferred: sz,
                        total_bytes: Some(sz),
                        done: true,
                    },
                );
            }
            return Ok(cached);
        }

        let mut rt_cancel = rt.cancel_tx.subscribe();
        let mut engine_cancel = self.shutdown_tx.subscribe();
        if *rt_cancel.borrow() || *engine_cancel.borrow() {
            return Err(DomainError::Unavailable(
                "media download cancelled by session change or shutdown".into(),
            ));
        }

        let bytes = if let Some(tid) = transfer_id {
            let (mut user_cancel, _transfer_guard) = register_media_transfer(rt, vec![tid.clone()]);
            let done_guard = ProgressDoneGuard::new(
                self.events.clone(),
                rt.session_epoch,
                tid.clone(),
                room_id,
                Some(mxc_uri.to_string()),
                false,
                None,
            );
            let events_cb = self.events.clone();
            let session_epoch_cb = rt.session_epoch;
            let tid_cb = tid.clone();
            let mxc_cb = mxc_uri.to_string();
            let last_bytes_cb = done_guard.last_bytes.clone();
            let last_total_cb = done_guard.last_total.clone();
            let (bytes, _ct) = tokio::select! {
                res = rt.matrix.download_media_with_progress(mxc_uri, variant, move |done, total| {
                    last_bytes_cb.store(done, Ordering::Relaxed);
                    if let Some(t) = total {
                        last_total_cb.store(t, Ordering::Relaxed);
                    }
                    let _ = events_cb.send_for_session(
                        session_epoch_cb,
                        CoreEvent::MediaTransferProgress {
                            transfer_id: tid_cb.clone(),
                            room_id,
                            mxc_uri: Some(mxc_cb.clone()),
                            is_upload: false,
                            bytes_transferred: done,
                            total_bytes: total,
                            done: false,
                        },
                    );
                }) => res?,
                _ = user_cancel.wait_for(|&cancelled| cancelled) => {
                    return Err(DomainError::Unavailable("media download cancelled".into()));
                }
                _ = rt_cancel.wait_for(|&cancelled| cancelled) => {
                    return Err(DomainError::Unavailable(
                        "media download cancelled by session change".into(),
                    ));
                }
                _ = engine_cancel.wait_for(|&cancelled| cancelled) => {
                    return Err(DomainError::Unavailable(
                        "media download cancelled by shutdown".into(),
                    ));
                }
            };
            let path = rt.store.put_cached_media(mxc_uri, variant, &bytes)?;
            let sz = bytes.len() as u64;
            done_guard.finish(sz, Some(sz));
            return Ok(path);
        } else {
            let (bytes, _ct) = tokio::select! {
                res = rt.matrix.download_media(mxc_uri, variant) => res?,
                _ = rt_cancel.wait_for(|&cancelled| cancelled) => {
                    return Err(DomainError::Unavailable(
                        "media download cancelled by session change".into(),
                    ));
                }
                _ = engine_cancel.wait_for(|&cancelled| cancelled) => {
                    return Err(DomainError::Unavailable(
                        "media download cancelled by shutdown".into(),
                    ));
                }
            };
            bytes
        };
        rt.store.put_cached_media(mxc_uri, variant, &bytes)
    }

    /// Cancels an active media download (by caller `transfer_id`) or media upload (by
    /// `local_echo_id` or `txn_id` UUID string, while still pending or during `POST /upload`
    /// before `PUT /send/{txn}` begins). Returns `Ok(true)` if an active or queued transfer was
    /// signalled/removed, `Ok(false)` if it already finished or entered the irreversible Matrix
    /// event send phase.
    pub async fn cancel_media_transfer(&self, transfer_id: &str) -> DomainResult<bool> {
        let rt = self.require_runtime().await?;
        let cancelled_active = {
            let guard = rt
                .active_transfers
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            if let Some(entries) = guard.get(transfer_id) {
                for (_, tx) in entries {
                    let _ = tx.send_replace(true);
                }
                !entries.is_empty()
            } else {
                false
            }
        };
        if cancelled_active {
            return Ok(true);
        }
        // Fallback: if the upload is still queued (`Pending` or `Failed`) in SQLite outbox,
        // cancel it atomically and clean up its staged media file.
        if let Ok(uuid) = Uuid::parse_str(transfer_id)
            && let Some(removed) = rt.store.cancel_outbox_with_echo(uuid)?
        {
            if let OutboxPayload::Media { ref local_path, .. } = removed.payload {
                rt.store.remove_staged_outbox_media(local_path);
            }
            let _ = self.events.send_for_session(
                rt.session_epoch,
                CoreEvent::MediaTransferProgress {
                    transfer_id: transfer_id.to_string(),
                    room_id: Some(removed.room_id),
                    mxc_uri: None,
                    is_upload: true,
                    bytes_transferred: 0,
                    total_bytes: None,
                    done: true,
                },
            );
            let _ = self.events.send_for_session(
                rt.session_epoch,
                CoreEvent::TimelineUpdated {
                    room_id: removed.room_id,
                },
            );
            let _ = self.events.send_for_session(
                rt.session_epoch,
                CoreEvent::OutboxUpdated {
                    room_id: removed.room_id,
                },
            );
            self.outbox_notify.notify_one();
            return Ok(true);
        }
        Ok(false)
    }

    // ---- DM & Group Conversation Management ----

    pub async fn search_users(
        &self,
        term: &str,
        limit: u32,
    ) -> DomainResult<Vec<UserDirectoryEntry>> {
        let rt = self.require_runtime().await?;
        let users = rt.matrix.search_users(term, limit).await?;
        let observed: Vec<ObservedActorProfile> = users
            .iter()
            .map(|u| ObservedActorProfile {
                actor_id: u.actor_id,
                display_name: u.display_name.clone(),
                avatar_mxc: u.avatar_mxc.clone(),
            })
            .collect();
        let _ = rt.store.upsert_actor_profiles(&observed);
        Ok(users)
    }

    /// Idempotently opens an existing 1-on-1 chat with `peer` (including archived chats,
    /// unarchiving them when online) or creates a new one if none exists yet.
    ///
    /// Lookup order:
    /// 1. Local SQLite room cache (`find_direct_room_by_peer`, including archived chats).
    /// 2. `POST /_matrix/client/v3/createRoom` (`is_direct: true`).
    /// 3. On `403 M_FORBIDDEN` `"direct conversation already exists"` (race or unsynced chat),
    ///    re-checks local store and falls back to `GET /_matrix/client/v3/user/{me}/account_data/m.direct`.
    pub async fn open_or_create_direct(&self, peer: ActorId) -> DomainResult<RoomId> {
        let rt = self.require_runtime().await?;

        if let Some((existing, expected_fence)) =
            rt.store.find_direct_room_with_archive_fence_by_peer(peer)?
        {
            if existing.is_archived {
                self.unarchive_direct_room_best_effort(&rt, existing.id, Some(expected_fence))
                    .await?;
                self.ensure_same_runtime(&rt).await?;
                if rt.store.room_membership_gen(existing.id)? != Some(expected_fence.0) {
                    return Err(DomainError::Unavailable(
                        "conversation is no longer available".into(),
                    ));
                }
            }
            return Ok(existing.id);
        }

        match rt.matrix.create_direct(peer).await {
            Ok(room_id) => Ok(room_id),
            Err(DomainError::Forbidden(msg)) if is_duplicate_direct_room_error(&msg) => {
                if let Some((existing, expected_fence)) =
                    rt.store.find_direct_room_with_archive_fence_by_peer(peer)?
                {
                    if existing.is_archived {
                        self.unarchive_direct_room_best_effort(
                            &rt,
                            existing.id,
                            Some(expected_fence),
                        )
                        .await?;
                        self.ensure_same_runtime(&rt).await?;
                        if rt.store.room_membership_gen(existing.id)? != Some(expected_fence.0) {
                            return Err(DomainError::Unavailable(
                                "conversation is no longer available".into(),
                            ));
                        }
                    }
                    return Ok(existing.id);
                }
                // Propagate lookup failures (timeout/503/rate-limit) directly so they are NEVER
                // misreported as a permission denial.
                let direct_map = rt.matrix.get_direct_rooms().await?;
                if let Some(candidates) = direct_map.get(&peer)
                    && !candidates.is_empty()
                {
                    let mut chosen = None;
                    for &rid in candidates {
                        if let Some((cached, fence)) = rt.store.get_room_with_archive_fence(rid)? {
                            if !cached.is_archived {
                                chosen = Some((rid, false, Some(fence)));
                                break;
                            }
                            if chosen.is_none() {
                                chosen = Some((rid, true, Some(fence)));
                            }
                        }
                    }
                    // An uncached candidate may be archived on the server; `DELETE .../tags/m.lowpriority`
                    // is idempotent, so unarchive it best-effort on the server while keeping Sliding Sync
                    // as the sole authoritative writer of `rooms` (no unfenced SQLite write).
                    let (room_id, needs_unarchive, expected_fence) =
                        chosen.unwrap_or((candidates[0], true, None));
                    if needs_unarchive {
                        self.unarchive_direct_room_best_effort(&rt, room_id, expected_fence)
                            .await?;
                        self.ensure_same_runtime(&rt).await?;
                        if let Some((gen_before, _)) = expected_fence
                            && rt.store.room_membership_gen(room_id)? != Some(gen_before)
                        {
                            return Err(DomainError::Unavailable(
                                "conversation is no longer available".into(),
                            ));
                        }
                    }
                    return Ok(room_id);
                }
                Err(DomainError::Unavailable(
                    "direct conversation already exists on server; please try again in a moment"
                        .into(),
                ))
            }
            Err(err) => Err(err),
        }
    }

    async fn unarchive_direct_room_best_effort(
        &self,
        rt: &Arc<ActiveRuntime>,
        room_id: RoomId,
        expected_archive_fence: Option<(i64, i64)>,
    ) -> DomainResult<()> {
        let archive_lock = rt.archive_op_lock(room_id);
        #[cfg(test)]
        if let Some(notify) = rt
            .archive_lock_wait_notify
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .as_ref()
        {
            notify.notify_one();
        }
        let _archive_guard = archive_lock.lock().await;
        if self.ensure_same_runtime(rt).await.is_err() || rt.store.is_retired() {
            return Ok(());
        }
        match expected_archive_fence {
            Some(expected_fence) => {
                // Re-verify `(membership_gen, archive_rev)` inside the per-room archive lock
                // BEFORE issuing Matrix `DELETE .../tags/m.lowpriority` so a delayed open never
                // undoes a newer Archive on the server OR in SQLite.
                if rt
                    .store
                    .get_room_with_archive_fence(room_id)
                    .ok()
                    .flatten()
                    .map(|(_, fence)| fence)
                    != Some(expected_fence)
                {
                    return Ok(());
                }
            }
            None => {
                // Uncached `m.direct` fallback: if the room entered the local cache while we
                // waited for the lock and is already active OR has a newer explicit archive
                // mutation (`archive_rev > 0`), do NOT send a stale `DELETE`.
                if let Ok(Some((cached, (_, archive_rev)))) =
                    rt.store.get_room_with_archive_fence(room_id)
                    && (!cached.is_archived || archive_rev > 0)
                {
                    return Ok(());
                }
            }
        }
        match rt.matrix.set_room_archived(room_id, false).await {
            Ok(()) => {
                if let Some(expected_fence) = expected_archive_fence
                    && self.ensure_same_runtime(rt).await.is_ok()
                    && rt
                        .store
                        .set_room_archived_fenced(room_id, false, expected_fence)
                        .ok()
                        .flatten()
                        .is_some()
                    && !rt.store.is_retired()
                    && let Ok((reset_epoch, all)) =
                        rt.store.list_conversations_fenced(&ChatFilter::All, false)
                {
                    let _ = self.events.send_rooms_snapshot(
                        rt.session_epoch,
                        &rt.store,
                        reset_epoch,
                        all,
                    );
                }
                Ok(())
            }
            Err(DomainError::Forbidden(_) | DomainError::NotFound(_)) => Err(
                DomainError::Unavailable("conversation is no longer available".into()),
            ),
            Err(err) => {
                tracing::warn!(
                    room = %room_id.0,
                    error = %err,
                    "open_or_create_direct could not unarchive existing chat; opening anyway"
                );
                Ok(())
            }
        }
    }

    pub async fn create_direct(&self, peer: ActorId) -> DomainResult<RoomId> {
        self.open_or_create_direct(peer).await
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
        let mut members = rt.matrix.list_members(room_id).await?;
        let actor_ids: Vec<ActorId> = members.iter().map(|m| m.actor_id).collect();
        let actor_kinds = rt.store.get_actor_kinds(&actor_ids).unwrap_or_default();
        let presence_map = rt.store.get_actor_presence(&actor_ids).unwrap_or_default();
        for member in &mut members {
            let kind = actor_kinds.get(&member.actor_id).map(String::as_str);
            member.is_virtual_contributor =
                kind.is_some_and(|k| k.eq_ignore_ascii_case("virtual_contributor"));
            if kind.is_some_and(|k| !alkemio_store::is_non_human_actor_kind(k))
                && let Some(&state) = presence_map.get(&member.actor_id)
            {
                member.presence = state;
            }
        }
        let observed: Vec<ObservedActorProfile> = members
            .iter()
            .map(|m| ObservedActorProfile {
                actor_id: m.actor_id,
                display_name: m.display_name.clone(),
                avatar_mxc: m.avatar_mxc.clone(),
            })
            .collect();
        if rt.store.upsert_actor_profiles(&observed).unwrap_or(false)
            && self.ensure_same_runtime(&rt).await.is_ok()
        {
            let _ = self
                .events
                .send_for_session(rt.session_epoch, CoreEvent::TimelineUpdated { room_id });
        }
        spawn_actor_kind_resolution(
            rt,
            self.events.clone(),
            self.shutdown_tx.subscribe(),
            actor_ids,
            vec![room_id],
        );
        Ok(members)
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

    pub async fn list_banned_members(
        &self,
        room_id: RoomId,
    ) -> DomainResult<Vec<UserDirectoryEntry>> {
        let rt = self.require_runtime().await?;
        rt.matrix.list_banned_members(room_id).await
    }

    pub async fn leave_room(&self, room_id: RoomId) -> DomainResult<()> {
        // Hold `call_lock` across call leave + remote room leave + local cleanup so a
        // concurrent `join_call` cannot publish call membership in the gap between
        // leaving the call and departing the room.
        let _call_guard = self.call_lock.lock().await;
        let rt = self.require_runtime().await?;
        let leave_scope = rt.begin_room_reset(room_id);
        let leave_counters = leave_scope.counters.clone();
        let _ = self.leave_call_locked(room_id, None).await;
        rt.matrix.leave_room(room_id).await?;
        rt.matrix.clear_room_in_memory_cache(room_id).await;
        // If `leave_call_locked` failed transiently before `leave_room` succeeded, drop the
        // stale `active_calls` handle now under strict `runtime -> active_calls` lock ordering.
        let stale_call = {
            let rt_guard = self.runtime.read().await;
            if rt_guard.as_ref().is_some_and(|cur| Arc::ptr_eq(cur, &rt)) {
                self.active_calls.write().await.remove(&room_id)
            } else {
                None
            }
        };
        if let Some(mut call) = stale_call {
            if let Some(hb) = call.heartbeat.take() {
                let _ = hb.stop_tx.send(true);
                let _ = hb.join.await;
            }
            let _ = self.events.send_for_session(
                rt.session_epoch,
                CoreEvent::CallStateChanged {
                    room_id,
                    active: false,
                },
            );
        }
        if self.ensure_same_runtime(&rt).await.is_ok() {
            if let Ok(staged_paths) = rt.store.remove_room_locally(room_id) {
                for p in staged_paths {
                    rt.store.remove_staged_outbox_media(&p);
                }
            }
            let snapshot_seq = leave_counters.seq.load(Ordering::SeqCst);
            if let Ok((reset_epoch, all)) =
                rt.store.list_conversations_fenced(&ChatFilter::All, false)
            {
                let _ = self.events.send_rooms_snapshot_with_room_reset(
                    rt.session_epoch,
                    &rt.store,
                    reset_epoch,
                    RoomResetFence {
                        counters: leave_counters,
                        expected_seq: snapshot_seq,
                        require_idle: false,
                    },
                    all,
                );
            }
        }
        drop(leave_scope);
        Ok(())
    }

    pub async fn set_room_name(&self, room_id: RoomId, name: &str) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        rt.matrix.set_room_name(room_id, name).await?;
        if self.ensure_same_runtime(&rt).await.is_ok()
            && rt
                .store
                .update_room_metadata_locally(room_id, Some(name), None)
                .unwrap_or(false)
            && let Ok((reset_epoch, all)) =
                rt.store.list_conversations_fenced(&ChatFilter::All, false)
        {
            let _ = self
                .events
                .send_rooms_snapshot(rt.session_epoch, &rt.store, reset_epoch, all);
        }
        Ok(())
    }

    pub async fn set_room_avatar(
        &self,
        room_id: RoomId,
        mxc_uri: Option<&str>,
    ) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        rt.matrix.set_room_avatar(room_id, mxc_uri).await?;
        if self.ensure_same_runtime(&rt).await.is_ok()
            && rt
                .store
                .update_room_metadata_locally(room_id, None, Some(mxc_uri))
                .unwrap_or(false)
            && let Ok((reset_epoch, all)) =
                rt.store.list_conversations_fenced(&ChatFilter::All, false)
        {
            let _ = self
                .events
                .send_rooms_snapshot(rt.session_epoch, &rt.store, reset_epoch, all);
        }
        Ok(())
    }

    /// Uploads a local image file to Matrix media storage and sets it as the room's avatar
    /// (`m.room.avatar`), returning the server-issued `mxc://` URI.
    pub async fn set_room_avatar_from_file(
        &self,
        room_id: RoomId,
        local_path: &str,
        filename: &str,
        mime_type: &str,
    ) -> DomainResult<String> {
        let rt = self.require_runtime().await?;
        if !mime_type.trim().to_ascii_lowercase().starts_with("image/") {
            return Err(DomainError::InvalidConfig(
                "room avatar must be an image MIME type".into(),
            ));
        }
        let bytes = tokio::fs::read(local_path)
            .await
            .map_err(|e| DomainError::Storage(format!("read avatar file {local_path}: {e}")))?;
        if bytes.is_empty() {
            return Err(DomainError::InvalidConfig(
                "room avatar file cannot be empty".into(),
            ));
        }
        let mxc = rt.matrix.upload_media(filename, mime_type, bytes).await?;
        rt.matrix.set_room_avatar(room_id, Some(&mxc)).await?;
        if self.ensure_same_runtime(&rt).await.is_ok()
            && rt
                .store
                .update_room_metadata_locally(room_id, None, Some(Some(mxc.as_str())))
                .unwrap_or(false)
            && let Ok((reset_epoch, all)) =
                rt.store.list_conversations_fenced(&ChatFilter::All, false)
        {
            let _ = self
                .events
                .send_rooms_snapshot(rt.session_epoch, &rt.store, reset_epoch, all);
        }
        Ok(mxc)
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
        if self.ensure_same_runtime(&rt).await.is_ok()
            && rt.store.set_room_pinned(room_id, pinned)?.is_some()
            && !rt.store.is_retired()
            && let Ok((reset_epoch, all)) =
                rt.store.list_conversations_fenced(&ChatFilter::All, false)
        {
            let _ = self
                .events
                .send_rooms_snapshot(rt.session_epoch, &rt.store, reset_epoch, all);
        }
        Ok(())
    }

    pub async fn set_room_archived(&self, room_id: RoomId, archived: bool) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        let initial_gen = rt.store.room_membership_gen(room_id)?;
        let archive_lock = rt.archive_op_lock(room_id);
        #[cfg(test)]
        if let Some(notify) = rt
            .archive_lock_wait_notify
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .as_ref()
        {
            notify.notify_one();
        }
        let _archive_guard = archive_lock.lock().await;
        self.ensure_same_runtime(&rt).await?;
        let locked_fence = rt
            .store
            .get_room_with_archive_fence(room_id)?
            .map(|(_, fence)| fence);
        if locked_fence.map(|(mgen, _)| mgen) != initial_gen {
            return Err(DomainError::Unavailable(
                "conversation is no longer available".into(),
            ));
        }
        rt.matrix.set_room_archived(room_id, archived).await?;
        // Only update SQLite when we hold an authoritative pre-request `(membership_gen, archive_rev)`
        // fence; on cache miss (`locked_fence == None`), leave `rooms` to Sliding Sync so a room
        // appearing during the HTTP request is never mutated without a membership_gen fence.
        if let Some(fence) = locked_fence
            && self.ensure_same_runtime(&rt).await.is_ok()
            && !rt.store.is_retired()
            && rt
                .store
                .set_room_archived_fenced(room_id, archived, fence)?
                .is_some()
            && let Ok((reset_epoch, all)) =
                rt.store.list_conversations_fenced(&ChatFilter::All, false)
        {
            let _ = self
                .events
                .send_rooms_snapshot(rt.session_epoch, &rt.store, reset_epoch, all);
        }
        Ok(())
    }

    pub async fn reset_virtual_contributor_conversation(
        &self,
        room_id: RoomId,
    ) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        let reset_scope = rt.begin_room_reset(room_id);
        let reset_seq = reset_scope.seq;
        let reset_counters = reset_scope.counters.clone();
        // Capture pre-reset replay cutoff BEFORE issuing GraphQL `resetConversation` so any
        // message created AFTER the server commits reset is never suppressed by `reset_cutoff_ts_ms`.
        let pre_reset_cutoff_ts = rt.store.room_latest_cached_ts(room_id)?;
        rt.graphql.reset_conversation(room_id).await?;
        let staged_paths = {
            let _reset_guard = rt.room_reset_lock.lock().await;
            rt.matrix.mark_room_reset(room_id).await;
            if self.active_session_epoch.load(Ordering::SeqCst) == rt.session_epoch
                && !rt.store.is_retired()
            {
                Some(
                    rt.store
                        .reset_room_conversation_cache(room_id, pre_reset_cutoff_ts)?,
                )
            } else {
                None
            }
        };
        if let Some(staged_paths) = staged_paths {
            for p in staged_paths {
                rt.store.remove_staged_outbox_media(&p);
            }
            // Schedule an authoritative post-reset reconciliation so any fresh message created
            // after the server committed reset (and before our local clear ran) is restored.
            let _ = rt.store.mark_rooms_dirty(&[room_id]);
            self.reconcile_notify.notify_one();
            let room_fence = RoomResetFence {
                counters: reset_counters,
                expected_seq: reset_seq,
                require_idle: false,
            };
            let _ = self.events.send_room_reset_fenced(
                rt.session_epoch,
                room_fence.clone(),
                CoreEvent::TimelineUpdated { room_id },
            );
            let _ = self.events.send_room_reset_fenced(
                rt.session_epoch,
                room_fence.clone(),
                CoreEvent::OutboxUpdated { room_id },
            );
            if let Ok((reset_epoch, all)) =
                rt.store.list_conversations_fenced(&ChatFilter::All, false)
            {
                let _ = self.events.send_rooms_snapshot_with_room_reset(
                    rt.session_epoch,
                    &rt.store,
                    reset_epoch,
                    room_fence,
                    all,
                );
            }
        }
        // Keep `reset_scope` (`active_count > 0`) alive until AFTER the post-reset `RoomsUpdated`
        // snapshot is published so no post-reset `mark_room_as_read` can interleave ahead of it,
        // while still holding ZERO locks across `broadcast::Sender::send()`.
        drop(reset_scope);
        Ok(())
    }

    /// Resolves and persists the GraphQL `actor_kind` of a direct conversation's peer if not
    /// already cached in SQLite `actor_profiles`, returning `true` when the peer is a Virtual
    /// Contributor AI agent. Interruptible by session change / shutdown.
    pub async fn refresh_direct_peer_kind(&self, room_id: RoomId) -> DomainResult<bool> {
        let rt = self.require_runtime().await?;
        let Some(room) = rt.store.get_room(room_id)? else {
            return Ok(false);
        };
        if room.kind != RoomKind::Direct {
            return Ok(false);
        }
        let Some(peer_id) = room.direct_peer_id else {
            return Ok(false);
        };
        if let Some(cached_kind) = rt.store.actor_kind(peer_id)? {
            return Ok(cached_kind == "virtual_contributor");
        }
        let profile = self.actor_profile(peer_id).await?;
        Ok(canonical_actor_kind(&profile) == "virtual_contributor")
    }

    // ---- Calls (MatrixRTC + LiveKit Heartbeat) ----

    /// Joins (or cleanly rejoins) a room call:
    /// 1. Prepares LiveKit discovery + SFU JWT first (non-mutating: failure preserves any active call)
    /// 2. If rejoining an active call in the same room, cancels the previous MSC4140 delayed-leave
    ///    timer FIRST (aborting rejoin on error so a stale timer never arms against the new call),
    ///    then stops & awaits the previous heartbeat
    /// 3. Publishes new `m.call.member` state + schedules fresh delayed-leave timer
    pub async fn join_call(
        &self,
        room_id: RoomId,
        call_id: &str,
    ) -> DomainResult<LiveKitJoinCredentials> {
        let _call_guard = self.call_lock.lock().await;
        let rt = self.require_runtime().await?;

        // Phase 1: non-mutating discovery + OpenID + LiveKit JWT exchange (reusing oldest active
        // peer's `foci_preferred` `livekit_alias` when joining an existing MatrixRTC call).
        let prepared = rt.matrix.prepare_call_join(room_id, call_id).await?;

        // Phase 2: cancel previous delayed leave before publishing replacement under same state key.
        let prev_delay_id = {
            self.active_calls
                .read()
                .await
                .get(&room_id)
                .and_then(|c| c.creds.delayed_leave_id.clone())
        };
        if let Some(ref old_delay_id) = prev_delay_id {
            match rt.matrix.cancel_call_leave(old_delay_id).await {
                Ok(()) | Err(DomainError::NotFound(_)) => {}
                Err(err) => {
                    // Abort rejoin; previous call handle & heartbeat remain active.
                    return Err(err);
                }
            }
        }

        // Strip `delayed_leave_id` and extract ONLY the old heartbeat handle IN PLACE while
        // keeping the `ActiveCall` entry inside `self.active_calls` BEFORE awaiting heartbeat
        // shutdown or `publish_call_membership`. Cancellation at any point leaves cleanup
        // ownership intact for `leave_call` / `logout`.
        let (old_heartbeat, unguarded_prev) = {
            let mut calls = self.active_calls.write().await;
            if let Some(entry) = calls.get_mut(&room_id) {
                let _ = entry.cancel_tx.send(true);
                let hb = entry.heartbeat.take();
                entry.creds.delayed_leave_id = None;
                (hb, Some(entry.creds.clone()))
            } else {
                (None, None)
            }
        };
        if let Some(hb) = old_heartbeat {
            let _ = hb.stop_tx.send(true);
            let _ = hb.join.await;
        }

        // Phase 3: publish replacement membership + schedule new delayed leave.
        // If this fails after cancelling the previous timer, attempt to clear the
        // now-unguarded remote membership (keeping the stored handle if cleanup also fails).
        let livekit_room_alias = prepared.livekit_room_alias.clone();
        let livekit_service_url = prepared.livekit_service_url.clone();
        let member_created_ts = prepared.created_ts;
        let creds = match rt.matrix.publish_call_membership(prepared, call_id).await {
            Ok(c) => c,
            Err(err) => {
                if let Some(old) = unguarded_prev
                    && rt.matrix.leave_call(&old).await.is_ok()
                {
                    self.active_calls.write().await.remove(&room_id);
                    let _ = self.events.send_for_session(
                        rt.session_epoch,
                        CoreEvent::CallStateChanged {
                            room_id,
                            active: false,
                        },
                    );
                }
                return Err(err);
            }
        };

        let heartbeat = if let Some(delay_id) = creds.delayed_leave_id.clone() {
            let (stop_tx, mut stop_rx) = watch::channel(false);
            let matrix = rt.matrix.clone();
            let interval = self.config.call_heartbeat_interval;
            let refresh_interval = Duration::from_millis(
                alkemio_matrix::calls::CALL_MEMBER_REFRESH_INTERVAL_MS as u64,
            );
            let member_state_key = creds.member_state_key.clone();
            let call_id_owned = creds.call_id.clone();
            let join = tokio::spawn(async move {
                let mut next_membership_refresh_at = tokio::time::Instant::now() + refresh_interval;
                loop {
                    tokio::select! {
                        _ = tokio::time::sleep(interval) => {
                            tokio::select! {
                                res = matrix.heartbeat_call(&delay_id) => {
                                    if let Err(err) = res {
                                        warn!(error = %err, delay_id, "MSC4140 call heartbeat failed");
                                    }
                                }
                                _ = wait_for_shutdown(&mut stop_rx) => {
                                    break;
                                }
                            }
                            if tokio::time::Instant::now() >= next_membership_refresh_at {
                                let now_ms = std::time::SystemTime::now()
                                    .duration_since(std::time::UNIX_EPOCH)
                                    .map(|d| d.as_millis() as i64)
                                    .unwrap_or(member_created_ts);
                                let elapsed_ms = now_ms.saturating_sub(member_created_ts).max(0);
                                let next_expires_ms = elapsed_ms.saturating_add(
                                    alkemio_matrix::calls::DEFAULT_CALL_MEMBER_EXPIRES_MS,
                                );
                                let refresh_req = alkemio_matrix::calls::CallMembershipRefresh {
                                    room_id,
                                    member_state_key: &member_state_key,
                                    call_id: &call_id_owned,
                                    livekit_room_alias: &livekit_room_alias,
                                    livekit_service_url: &livekit_service_url,
                                    created_ts: member_created_ts,
                                    expires_ms: next_expires_ms,
                                };
                                tokio::select! {
                                    res = matrix.refresh_call_membership(&refresh_req) => {
                                        match res {
                                            Ok(()) => {
                                                next_membership_refresh_at =
                                                    tokio::time::Instant::now() + refresh_interval;
                                            }
                                            Err(err) => {
                                                warn!(error = %err, ?room_id, "MSC4143 call.member refresh failed; will retry on next heartbeat");
                                            }
                                        }
                                    }
                                    _ = wait_for_shutdown(&mut stop_rx) => {
                                        break;
                                    }
                                }
                            }
                        }
                        _ = wait_for_shutdown(&mut stop_rx) => {
                            break;
                        }
                    }
                }
            });
            Some(WorkerHandle { stop_tx, join })
        } else {
            None
        };

        // Atomically verify runtime identity AND insert into `active_calls` under the
        // strict lock order `runtime -> active_calls` so a concurrent `logout()` (which
        // clears `runtime` and drains `active_calls` under `runtime.write()`) can NEVER
        // interleave and inherit a zombie call from the ended session.
        let installed = {
            let rt_guard = self.runtime.read().await;
            if rt_guard.as_ref().is_some_and(|cur| Arc::ptr_eq(cur, &rt)) {
                self.active_calls.write().await.insert(
                    room_id,
                    ActiveCall {
                        creds: creds.clone(),
                        heartbeat,
                        cancel_tx: watch::channel(false).0,
                    },
                );
                None
            } else {
                Some(heartbeat)
            }
        };
        if let Some(orphan_hb) = installed {
            if let Some(hb) = orphan_hb {
                let _ = hb.stop_tx.send(true);
                let _ = hb.join.await;
            }
            let _ = rt.matrix.leave_call(&creds).await;
            return Err(DomainError::Unauthenticated(
                "session ended during call join".into(),
            ));
        }

        let _ = self.events.send_for_session(
            rt.session_epoch,
            CoreEvent::CallStateChanged {
                room_id,
                active: true,
            },
        );
        Ok(creds)
    }

    pub async fn leave_call(&self, room_id: RoomId) -> DomainResult<()> {
        let _call_guard = self.call_lock.lock().await;
        self.leave_call_locked(room_id, None).await
    }

    /// Leaves the active call in `room_id` ONLY if the currently installed call matches
    /// `join_token` (so a stale/cancelled join rollback can never tear down a newer
    /// replacement join's membership or heartbeat).
    pub async fn leave_call_attempt(&self, room_id: RoomId, join_token: &str) -> DomainResult<()> {
        let _call_guard = self.call_lock.lock().await;
        self.leave_call_locked(room_id, Some(join_token)).await
    }

    async fn leave_call_locked(
        &self,
        room_id: RoomId,
        expected_join_token: Option<&str>,
    ) -> DomainResult<()> {
        // Atomically snapshot `rt` AND remove `call` under strict `runtime -> active_calls`
        // lock ordering so `leave_call` can never pair an ended session's call handle with
        // a newly signed-in account's runtime or bearer.
        let (rt, mut call) = {
            let rt_guard = self.runtime.read().await;
            let Some(rt) = rt_guard.clone() else {
                return Ok(());
            };
            let mut calls = self.active_calls.write().await;
            if let Some(expected) = expected_join_token {
                let matches = calls
                    .get(&room_id)
                    .is_some_and(|entry| entry.creds.join_token == expected);
                if !matches {
                    return Ok(());
                }
            }
            let Some(call) = calls.remove(&room_id) else {
                return Ok(());
            };
            let _ = call.cancel_tx.send(true);
            (rt, call)
        };
        if let Some(hb) = call.heartbeat.take() {
            let _ = hb.stop_tx.send(true);
            let _ = hb.join.await;
        }
        if let Err(err) = rt.matrix.leave_call(&call.creds).await {
            // Retain the call handle for retry ONLY if the same runtime is still active
            // (under strict `runtime -> active_calls` lock ordering so a concurrent logout
            // can never inherit a previous session's failed call handle).
            let rt_guard = self.runtime.read().await;
            if rt_guard.as_ref().is_some_and(|cur| Arc::ptr_eq(cur, &rt)) {
                self.active_calls
                    .write()
                    .await
                    .entry(room_id)
                    .or_insert(call);
            }
            return Err(err);
        }
        let _ = self.events.send_for_session(
            rt.session_epoch,
            CoreEvent::CallStateChanged {
                room_id,
                active: false,
            },
        );
        Ok(())
    }

    /// Sends an MSC4075 call ring notification strictly bound to the active call attempt
    /// identified by `(room_id, call_id, join_token)`. Does NOT hold `call_lock` across HTTP
    /// I/O so hangup and local sign-out never block on a stalled ring request; instead,
    /// hangup/rejoin/logout/shutdown immediately cancel the in-flight request via `cancel_tx`
    /// and a bounded 10-second timeout.
    pub async fn send_call_notify(
        &self,
        room_id: RoomId,
        call_id: &str,
        join_token: &str,
        is_video: bool,
    ) -> DomainResult<MessageId> {
        let rt = self.require_runtime().await?;
        let (member_event_id, mut call_cancel) = {
            let rt_guard = self.runtime.read().await;
            if !rt_guard.as_ref().is_some_and(|cur| Arc::ptr_eq(cur, &rt)) {
                return Err(DomainError::Unauthenticated(
                    "session ended before call notify".into(),
                ));
            }
            let calls = self.active_calls.read().await;
            let Some(entry) = calls.get(&room_id) else {
                return Err(DomainError::Unavailable(
                    "no active call in room for notification".into(),
                ));
            };
            if entry.creds.join_token != join_token || entry.creds.call_id != call_id {
                return Err(DomainError::Unavailable(
                    "call join attempt superseded; skipping stale ring notification".into(),
                ));
            }
            (
                entry.creds.member_event_id.clone(),
                entry.cancel_tx.subscribe(),
            )
        };
        let mut rt_cancel = rt.cancel_tx.subscribe();
        let mut engine_cancel = self.shutdown_tx.subscribe();
        tokio::select! {
            res = rt.matrix.send_call_notify(room_id, call_id, is_video, member_event_id.as_deref()) => res,
            _ = call_cancel.wait_for(|&cancelled| cancelled) => {
                Err(DomainError::Unavailable("call notify cancelled by hangup or rejoin".into()))
            }
            _ = rt_cancel.wait_for(|&cancelled| cancelled) => {
                Err(DomainError::Unavailable("call notify cancelled by session change".into()))
            }
            _ = engine_cancel.wait_for(|&cancelled| cancelled) => {
                Err(DomainError::Unavailable("call notify cancelled by shutdown".into()))
            }
            _ = tokio::time::sleep(Duration::from_secs(10)) => {
                Err(DomainError::Unavailable("call notify request timed out".into()))
            }
        }
    }

    pub async fn decline_call(
        &self,
        room_id: RoomId,
        notification_event_id: MessageId,
        call_id: Option<&str>,
    ) -> DomainResult<MessageId> {
        let rt = self.require_runtime().await?;
        rt.matrix
            .decline_call(room_id, notification_event_id, call_id)
            .await
    }

    // ---- Viewer & Native Push ----

    pub async fn viewer(&self) -> DomainResult<ViewerProfile> {
        let rt = self.require_runtime().await?;
        rt.graphql.viewer().await
    }

    // ---- Rich Actor Profiles & Own-Profile Editing (ADR-0007) ----

    /// Loads a rich Alkemio actor profile from GraphQL immediately without blocking on
    /// Matrix profile avatar hydration (call [`Self::actor_avatar_mxc`] separately to
    /// resolve the server-issued Matrix `avatar_url` locator ID).
    ///
    /// Interruptible by `logout()`, account switch, `shutdown()`, and `force_shutdown()`.
    pub async fn actor_profile(&self, actor_id: ActorId) -> DomainResult<ActorProfile> {
        let rt = self.require_runtime().await?;
        let mut rt_cancel = rt.cancel_tx.subscribe();
        let mut engine_cancel = self.shutdown_tx.subscribe();
        let mut profile = tokio::select! {
            res = rt.graphql.actor_profile(actor_id) => res?,
            _ = rt_cancel.wait_for(|&cancelled| cancelled) => {
                return Err(DomainError::Unavailable(
                    "profile lookup cancelled by session change".into(),
                ));
            }
            _ = engine_cancel.wait_for(|&cancelled| cancelled) => {
                return Err(DomainError::Unavailable(
                    "profile lookup cancelled by shutdown".into(),
                ));
            }
        };
        profile.is_self = profile.id == rt.actor_id;
        let _ = rt
            .store
            .upsert_actor_display_name(profile.id, profile.display_name.as_deref());
        let kind_str = canonical_actor_kind(&profile);
        if rt
            .store
            .upsert_actor_kind(profile.id, kind_str)
            .unwrap_or(false)
            && self.ensure_same_runtime(&rt).await.is_ok()
        {
            if let Ok((reset_epoch, all)) =
                rt.store.list_conversations_fenced(&ChatFilter::All, false)
            {
                let _ =
                    self.events
                        .send_rooms_snapshot(rt.session_epoch, &rt.store, reset_epoch, all);
            }
            let _ = self
                .events
                .send_for_session(rt.session_epoch, CoreEvent::PresenceUpdated);
        }
        Ok(profile)
    }

    pub async fn my_profile(&self) -> DomainResult<ActorProfile> {
        let rt = self.require_runtime().await?;
        let mut rt_cancel = rt.cancel_tx.subscribe();
        let mut engine_cancel = self.shutdown_tx.subscribe();
        tokio::select! {
            res = rt.graphql.actor_profile(rt.actor_id) => {
                let mut profile = res?;
                profile.is_self = true;
                let _ = rt
                    .store
                    .upsert_actor_display_name(profile.id, profile.display_name.as_deref());
                Ok(profile)
            }
            _ = rt_cancel.wait_for(|&cancelled| cancelled) => {
                Err(DomainError::Unavailable("profile lookup cancelled by session change".into()))
            }
            _ = engine_cancel.wait_for(|&cancelled| cancelled) => {
                Err(DomainError::Unavailable("profile lookup cancelled by shutdown".into()))
            }
        }
    }

    /// Updates the signed-in actor's profile via GraphQL `updateActor`.
    ///
    /// Interruptible by `logout()`, account switch, `shutdown()`, and `force_shutdown()`;
    /// returns a distinct `DomainError::Unavailable` message when interrupted so callers can
    /// distinguish an interrupted save (whose mutation may have committed on the server) from
    /// a confirmed validation/authorization rejection.
    pub async fn update_my_profile(
        &self,
        input: UpdateActorProfileInput,
    ) -> DomainResult<ActorProfile> {
        let rt = self.require_runtime().await?;
        let mut rt_cancel = rt.cancel_tx.subscribe();
        let mut engine_cancel = self.shutdown_tx.subscribe();
        tokio::select! {
            res = rt.graphql.update_actor_profile(rt.actor_id, &input) => {
                let mut profile = res?;
                profile.is_self = true;
                let _ = rt
                    .store
                    .upsert_actor_display_name(profile.id, profile.display_name.as_deref());
                Ok(profile)
            }
            _ = rt_cancel.wait_for(|&cancelled| cancelled) => {
                Err(DomainError::Unavailable(
                    "profile update interrupted by session change; server state may already reflect your changes".into(),
                ))
            }
            _ = engine_cancel.wait_for(|&cancelled| cancelled) => {
                Err(DomainError::Unavailable(
                    "profile update interrupted by shutdown; server state may already reflect your changes".into(),
                ))
            }
        }
    }

    /// Uploads a new profile avatar photo for the signed-in user via `Mutation.requestUpload`
    /// (`CREATE_AND_ATTACH` -> `"avatar"`) + single raw `PUT`, then refreshes `my_profile` +
    /// Matrix `avatar_url` and updates local `actor_profiles` cache.
    pub async fn upload_my_avatar(
        &self,
        bytes: Vec<u8>,
        mime_type: &str,
        filename: &str,
        aspect_ratio: Option<f64>,
    ) -> DomainResult<ActorProfile> {
        if bytes.is_empty() {
            return Err(DomainError::InvalidConfig(
                "avatar image cannot be empty".into(),
            ));
        }
        let rt = self.require_runtime().await?;
        let mut rt_cancel = rt.cancel_tx.subscribe();
        let mut engine_cancel = self.shutdown_tx.subscribe();
        let homeserver_url = self.config.homeserver_url.clone();

        let op = async {
            let grant = rt
                .graphql
                .request_avatar_upload(
                    rt.actor_id,
                    mime_type,
                    bytes.len() as u64,
                    filename,
                    aspect_ratio,
                )
                .await?;
            let _file_id = rt
                .graphql
                .upload_file_with_grant(&grant, &homeserver_url, mime_type, filename, bytes)
                .await?;
            let mut profile = rt.graphql.actor_profile(rt.actor_id).await?;
            profile.is_self = true;
            if let Ok((_, avatar_mxc)) = rt.matrix.get_profile(rt.actor_id).await {
                profile.avatar_mxc_uri = avatar_mxc;
            }
            let _ = rt.store.upsert_actor_profiles(&[ObservedActorProfile {
                actor_id: profile.id,
                display_name: profile.display_name.clone(),
                avatar_mxc: profile.avatar_mxc_uri.clone(),
            }]);
            Ok::<ActorProfile, DomainError>(profile)
        };

        tokio::select! {
            res = op => res,
            _ = rt_cancel.wait_for(|&cancelled| cancelled) => Err(DomainError::Unavailable(
                "avatar upload interrupted by session change".into(),
            )),
            _ = engine_cancel.wait_for(|&cancelled| cancelled) => Err(DomainError::Unavailable(
                "avatar upload interrupted by shutdown".into(),
            )),
        }
    }

    /// Removes the signed-in user's profile avatar via `Mutation.detachFile` (`destination: "avatar"`),
    /// then refreshes `my_profile` and clears the cached avatar in `actor_profiles`.
    pub async fn remove_my_avatar(&self) -> DomainResult<ActorProfile> {
        let rt = self.require_runtime().await?;
        let mut rt_cancel = rt.cancel_tx.subscribe();
        let mut engine_cancel = self.shutdown_tx.subscribe();

        let op = async {
            let current = rt.graphql.actor_profile(rt.actor_id).await?;
            if let Some(file_id) = current.avatar_file_id {
                rt.graphql.detach_avatar_file(rt.actor_id, file_id).await?;
            }
            let mut refreshed = rt.graphql.actor_profile(rt.actor_id).await?;
            refreshed.is_self = true;
            refreshed.avatar_mxc_uri = None;
            let _ = rt.store.upsert_actor_profiles(&[ObservedActorProfile {
                actor_id: refreshed.id,
                display_name: refreshed.display_name.clone(),
                avatar_mxc: None,
            }]);
            Ok::<ActorProfile, DomainError>(refreshed)
        };

        tokio::select! {
            res = op => res,
            _ = rt_cancel.wait_for(|&cancelled| cancelled) => Err(DomainError::Unavailable(
                "avatar removal interrupted by session change".into(),
            )),
            _ = engine_cancel.wait_for(|&cancelled| cancelled) => Err(DomainError::Unavailable(
                "avatar removal interrupted by shutdown".into(),
            )),
        }
    }

    /// Reads the signed-in user's server-backed Alkemio privacy & contactability settings
    /// (`core.user_contact`, `core.email_contact`, and visibility fields in `core.user_settings`).
    pub async fn account_privacy_settings(&self) -> DomainResult<AccountPrivacySettings> {
        let rt = self.require_runtime().await?;
        let mut rt_cancel = rt.cancel_tx.subscribe();
        let mut engine_cancel = self.shutdown_tx.subscribe();

        tokio::select! {
            res = rt.graphql.get_account_privacy_settings() => Ok(res?.0),
            _ = rt_cancel.wait_for(|&cancelled| cancelled) => Err(DomainError::Unavailable(
                "account settings lookup interrupted by session change".into(),
            )),
            _ = engine_cancel.wait_for(|&cancelled| cancelled) => Err(DomainError::Unavailable(
                "account settings lookup interrupted by shutdown".into(),
            )),
        }
    }

    /// Updates the signed-in user's Alkemio privacy & contactability settings, mutating only
    /// changed namespaces (`core.user_contact`, `core.email_contact`, `core.user_settings`)
    /// while preserving all sibling `core.user_settings` keys (such as `language` and `dashboard`).
    pub async fn update_account_privacy_settings(
        &self,
        settings: AccountPrivacySettings,
    ) -> DomainResult<AccountPrivacySettings> {
        let rt = self.require_runtime().await?;
        let mut rt_cancel = rt.cancel_tx.subscribe();
        let mut engine_cancel = self.shutdown_tx.subscribe();

        let op = async {
            let (current, mut raw_map) = rt.graphql.get_account_privacy_settings().await?;
            if settings.chat_contact != current.chat_contact {
                raw_map = rt
                    .graphql
                    .set_actor_setting(
                        rt.actor_id,
                        "core",
                        "user_contact",
                        serde_json::json!(settings.chat_contact.as_wire_str()),
                    )
                    .await?;
            }
            if settings.allow_email_contact != current.allow_email_contact {
                raw_map = rt
                    .graphql
                    .set_actor_setting(
                        rt.actor_id,
                        "core",
                        "email_contact",
                        serde_json::json!(settings.allow_email_contact),
                    )
                    .await?;
            }
            if settings.profile_visibility != current.profile_visibility
                || settings.show_contribution_roles_publicly
                    != current.show_contribution_roles_publicly
            {
                let payload = alkemio_graphql::build_user_settings_object(&raw_map, settings);
                raw_map = rt
                    .graphql
                    .set_actor_setting(rt.actor_id, "core", "user_settings", payload)
                    .await?;
            }
            Ok::<AccountPrivacySettings, DomainError>(
                alkemio_graphql::parse_account_privacy_settings(&raw_map),
            )
        };

        tokio::select! {
            res = op => res,
            _ = rt_cancel.wait_for(|&cancelled| cancelled) => Err(DomainError::Unavailable(
                "account settings update interrupted by session change".into(),
            )),
            _ = engine_cancel.wait_for(|&cancelled| cancelled) => Err(DomainError::Unavailable(
                "account settings update interrupted by shutdown".into(),
            )),
        }
    }

    /// Resolves the server-issued Matrix `avatar_url` (`mxc://<server_name>/<locator_id>`)
    /// via `GET /_matrix/client/v3/profile/{userId}` independently of GraphQL profile reads/saves.
    ///
    /// Interruptible by `logout()`, account switch, `shutdown()`, and `force_shutdown()` so a
    /// stalled Matrix profile response never pins the engine or its `EngineDirLock` during
    /// server switching or app termination.
    pub async fn actor_avatar_mxc(&self, actor_id: ActorId) -> DomainResult<Option<String>> {
        let rt = self.require_runtime().await?;
        let mut rt_cancel = rt.cancel_tx.subscribe();
        let mut engine_cancel = self.shutdown_tx.subscribe();
        tokio::select! {
            res = rt.matrix.get_profile(actor_id) => {
                let (display_name, avatar_url) = res?;
                let _ = rt.store.upsert_actor_profiles(&[ObservedActorProfile {
                    actor_id,
                    display_name,
                    avatar_mxc: avatar_url.clone(),
                }]);
                Ok(avatar_url)
            }
            _ = rt_cancel.wait_for(|&cancelled| cancelled) => {
                Err(DomainError::Unavailable("avatar lookup cancelled by session change".into()))
            }
            _ = engine_cancel.wait_for(|&cancelled| cancelled) => {
                Err(DomainError::Unavailable("avatar lookup cancelled by shutdown".into()))
            }
        }
    }

    pub async fn register_push_token(
        &self,
        transport: PushTransport,
        device_token: &str,
        user_agent: Option<&str>,
    ) -> DomainResult<PushSubscriptionInfo> {
        // Capture the caller's exact runtime BEFORE acquiring any lock so a queued registration
        // can NEVER cross account boundaries after a switch.
        let rt = self.require_runtime().await?;

        // Strict lock order: `push_locks[(actor, ep)] -> push_endpoint_locks[ep] -> runtime ->
        // active_push_subscriptions -> pending -> completed`.
        // Scoping both locks to the exact `endpoint` means a stalled operation on `ep-a` (even
        // while Account B queues behind Account A on `ep-a`) NEVER blocks Account B from
        // registering `ep-b` or running `logout()` cleanup for `ep-b`.
        let actor_push_lock = push_lock_for(&self.push_locks, rt.actor_id, device_token);
        let actor_push_guard = actor_push_lock.lock_for_registration(rt.session_id).await;
        if !self
            .runtime
            .read()
            .await
            .as_ref()
            .is_some_and(|cur| Arc::ptr_eq(cur, &rt))
        {
            return Err(DomainError::Unauthenticated(
                "session changed before push registration".into(),
            ));
        }

        let endpoint_lock = push_endpoint_lock_for(&self.push_endpoint_locks, device_token);
        let endpoint_guard = endpoint_lock.lock_owned().await;
        if !self
            .runtime
            .read()
            .await
            .as_ref()
            .is_some_and(|cur| Arc::ptr_eq(cur, &rt))
        {
            return Err(DomainError::Unauthenticated(
                "session changed before push registration".into(),
            ));
        }

        let (done_tx, done_rx) = watch::channel(false);
        {
            let mut reg = self
                .active_push_registrations
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            if self.is_closing_or_shut_down() {
                return Err(DomainError::Unavailable("engine is shutting down".into()));
            }
            reg.retain(|(_, _, rx)| !*rx.borrow());
            reg.push((rt.actor_id, rt.session_id, done_rx));
        }
        let done_guard = RegDoneGuard {
            tx: done_tx,
            registry: self.active_push_registrations.clone(),
        };

        // Execute `subscribePush` + active tracking / immediate orphan cleanup / ambiguous
        // lost-response tracking inside a detached task owning `actor_push_guard`,
        // `endpoint_guard`, and `done_guard`.
        let runtime = self.runtime.clone();
        let active_push_subscriptions = self.active_push_subscriptions.clone();
        let active_unconfirmed_endpoints = self.active_unconfirmed_endpoints.clone();
        let push_seq = self.push_seq.clone();
        let pending_push_unsubscribes = self.pending_push_unsubscribes.clone();
        let pending_unconfirmed_push_cleanups = self.pending_unconfirmed_push_cleanups.clone();
        let completed_orphan_unsubscribes = self.completed_orphan_unsubscribes.clone();
        let device_token = device_token.to_string();
        let reg_id = Uuid::new_v4();
        let reg_tag = format!("[alkemio-reg:{reg_id}]");
        let tagged_user_agent = match user_agent.map(str::trim).filter(|s| !s.is_empty()) {
            Some(ua) => format!("{ua} {reg_tag}"),
            None => reg_tag.clone(),
        };

        let reg_task = tokio::spawn(async move {
            let _actor_guard = actor_push_guard;
            let _endpoint_guard = endpoint_guard;
            let _done_guard = done_guard;
            let (info, used_bearer) = match rt
                .graphql
                .subscribe_push_tracking_bearer(transport, &device_token, Some(&tagged_user_agent))
                .await
            {
                Ok(ok) => ok,
                Err((err, maybe_bearer)) => {
                    // Record ambiguous post-connect errors for read-only verification via
                    // `viewer.pushSubscriptions` matching `reg_tag`. Because recovery is strictly
                    // read-only (never replaying `subscribePush`), it can never evict another
                    // device or overwrite another account's registration, AND we never discard
                    // an older account's record based on a newer account's failed attempt.
                    if let Some(used_bearer) = maybe_bearer
                        && is_ambiguous_push_commit_error(&err)
                    {
                        let spec = UnconfirmedPushSpec {
                            endpoint: device_token.clone(),
                            reg_tag,
                        };
                        let unconf_key = (rt.actor_id, reg_id);
                        let still_active = {
                            let rt_guard = runtime.read().await;
                            if rt_guard.as_ref().is_some_and(|cur| Arc::ptr_eq(cur, &rt)) {
                                active_unconfirmed_endpoints
                                    .write()
                                    .await
                                    .insert(unconf_key, spec.clone());
                                true
                            } else {
                                false
                            }
                        };
                        if !still_active {
                            let seq = push_seq.fetch_add(1, Ordering::SeqCst) + 1;
                            pending_unconfirmed_push_cleanups
                                .lock()
                                .await
                                .entry(unconf_key)
                                .or_insert_with(|| PendingUnconfirmedPushCleanup {
                                    seq,
                                    session_id: rt.session_id,
                                    spec,
                                    tokens: PushCleanupTokens::Static(used_bearer),
                                    in_flight: InFlightSlot::new(),
                                });
                        }
                    }
                    return Err(err);
                }
            };
            if let Ok(uuid) = Uuid::parse_str(&info.id) {
                let sub_key = (rt.actor_id, uuid);
                let installed = {
                    let rt_guard = runtime.read().await;
                    if rt_guard.as_ref().is_some_and(|cur| Arc::ptr_eq(cur, &rt)) {
                        let mut push_guard = active_push_subscriptions.write().await;
                        // Keep all OTHER distinct endpoints tracked; replace only if the same
                        // endpoint changed UUID.
                        push_guard.retain(|k, ep| ep != &device_token || *k == sub_key);
                        push_guard.insert(sub_key, device_token.clone());
                        pending_push_unsubscribes.lock().await.remove(&sub_key);
                        completed_orphan_unsubscribes.lock().await.remove(&sub_key);
                        drop(push_guard);
                        // This registration's fresh `reg_tag` overwrote any earlier unconfirmed
                        // attempt on `device_token` (`push.sql:20`).
                        active_unconfirmed_endpoints
                            .write()
                            .await
                            .retain(|_, spec| spec.endpoint != device_token);
                        true
                    } else {
                        false
                    }
                };
                if !installed {
                    if !active_push_subscriptions
                        .read()
                        .await
                        .contains_key(&sub_key)
                    {
                        match rt
                            .graphql
                            .unsubscribe_push_with_bearer(uuid, &used_bearer)
                            .await
                        {
                            Ok(_) | Err(DomainError::NotFound(_)) => {
                                pending_push_unsubscribes.lock().await.remove(&sub_key);
                                completed_orphan_unsubscribes.lock().await.insert(sub_key);
                            }
                            Err(err) => {
                                let seq = push_seq.fetch_add(1, Ordering::SeqCst) + 1;
                                // Overwrite any older session's superseded pending cleanup for
                                // `sub_key` (`server-go` reuses `sub_key` for the same endpoint)
                                // so cleanup ownership transfers to this session and its bearer,
                                // and clear any stale `completed_orphan_unsubscribes` marker.
                                let mut pending = pending_push_unsubscribes.lock().await;
                                let mut completed = completed_orphan_unsubscribes.lock().await;
                                pending.insert(
                                    sub_key,
                                    PendingPushUnsubscribe {
                                        seq,
                                        session_id: rt.session_id,
                                        endpoint: device_token.clone(),
                                        tokens: PushCleanupTokens::Static(used_bearer),
                                        in_flight: InFlightSlot::new(),
                                    },
                                );
                                completed.remove(&sub_key);
                                return Err(err);
                            }
                        }
                    }
                    return Err(DomainError::Unauthenticated(
                        "session ended during push registration".into(),
                    ));
                }
            }
            Ok(info)
        });

        reg_task
            .await
            .map_err(|e| DomainError::Protocol(format!("push registration task failed: {e}")))?
    }

    pub async fn reset_push_badge(&self) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        let _ = rt.graphql.reset_push_badge_count().await?;
        Ok(())
    }

    /// Serialized local sign-out followed by lock-free remote revocation:
    /// 1. Acquires `lifecycle_lock`, stops sync & outbox workers, clears `runtime` and
    ///    `active_store`, and atomically calls `tokens.take_session_for_logout()` — wiping
    ///    `SecureStore`, advancing `generation`, and immediately waking any foreground call
    ///    (`join_call`/`leave_call`) waiting on a stalled refresh with `Unauthenticated`
    /// 2. Drains `active_calls` and stops all call heartbeat workers (interruptible immediately
    ///    on shutdown; never blocks on `call_lock`)
    /// 3. Releases `lifecycle_lock` BEFORE remote cleanup so a new sign-in is NEVER blocked
    ///    by a slow or stalled token/homeserver endpoint
    /// 4. Runs remote cleanup (`leave_call`, `unsubscribePush`, Matrix `/logout`) via the
    ///    returned `LogoutTokenProvider`, which coalesces onto any already-in-flight refresh
    ///    (never reusing a single-use Hydra refresh token) and refreshes expired idle bearers
    pub async fn logout(&self) -> DomainResult<()> {
        let handle = self.begin_logout().await?;
        let _ = self.finish_logout(&handle).await?;
        Ok(())
    }

    /// Performs local sign-out (clearing stored credentials, stopping workers, and queuing
    /// remote Matrix + push cleanups) and returns a [`LogoutHandle`] bound to this specific
    /// logout operation. Call [`Self::finish_logout`] (retrying on transient network/5xx errors
    /// with the same handle) to complete remote revocation and obtain the exact confirmed
    /// post-rotation [`AuthSession`].
    pub async fn begin_logout(&self) -> DomainResult<LogoutHandle> {
        // Run the entire local sign-out phase in a detached task owning `lifecycle_guard`
        // (matching `activate_session_locked` cancel-safety):
        // - `tokens.take_session_for_logout()` runs FIRST as the ONLY fallible step: if
        //   `SecureStore::delete` fails, `runtime`, `active_calls`, `push_subscription_id`,
        //   and workers stay untouched so a follow-up `logout()` cleanly tears down everything.
        // - Once credentials are cleared, taking `push_subscription_id` and queuing BOTH the
        //   Matrix logout (`pending_matrix_logouts`) and push unsubscribe
        //   (`pending_push_unsubscribes`) happens atomically before releasing `lifecycle_lock`,
        //   so cancelling `logout()` at ANY point never strands a live Matrix device grant or
        //   push subscription.
        let engine_id = self.engine_id;
        let lifecycle_guard = self.lifecycle_lock.clone().lock_owned().await;
        let tokens = self.tokens.clone();
        let sync_worker = self.sync_worker.clone();
        let outbox_worker = self.outbox_worker.clone();
        let outbox_notify = self.outbox_notify.clone();
        let runtime = self.runtime.clone();
        let active_store = self.active_store.clone();
        let active_session_epoch = self.active_session_epoch.clone();
        let lifecycle_seq = self.lifecycle_seq.clone();
        let pending_auth = self.pending_auth.clone();
        let auth_seq = self.auth_seq.clone();
        let active_calls = self.active_calls.clone();
        let active_push_subscriptions = self.active_push_subscriptions.clone();
        let active_unconfirmed_endpoints = self.active_unconfirmed_endpoints.clone();
        let push_seq = self.push_seq.clone();
        let pending_push_unsubscribes = self.pending_push_unsubscribes.clone();
        let pending_unconfirmed_push_cleanups = self.pending_unconfirmed_push_cleanups.clone();
        let pending_matrix_logouts = self.pending_matrix_logouts.clone();
        let completed_orphan_unsubscribes = self.completed_orphan_unsubscribes.clone();
        let events = self.events.clone();

        let local_logout_task = tokio::spawn(async move {
            let _lifecycle = lifecycle_guard;
            let logout_ctx = tokens.take_session_for_logout().await?;
            // Atomically invalidate any pending or in-flight `begin_login`/`complete_login`
            // under `pending_auth`'s write lock BEFORE releasing `lifecycle_lock` so neither a
            // stalled discovery nor an in-flight code exchange can recreate a session after logout.
            {
                let mut pending = pending_auth.write().await;
                auth_seq.fetch_add(1, Ordering::AcqRel);
                *pending = None;
            }
            let current_actor = logout_ctx.as_ref().map(|(s, _)| s.actor_id);

            // Infallible local teardown (zero `?` returns after credentials are deleted):
            let (drained_calls, handle, lc_seq) = {
                let mut rt_guard = runtime.write().await;
                active_session_epoch.store(0, Ordering::SeqCst);
                let lc_seq = lifecycle_seq.fetch_add(1, Ordering::SeqCst) + 1;
                let logout_session_id = if let Some(prev_rt) = rt_guard.take() {
                    prev_rt.store.retire_lock_free();
                    let _ = prev_rt.cancel_tx.send_replace(true);
                    prev_rt.session_id
                } else {
                    Uuid::new_v4()
                };
                let calls = active_calls
                    .write()
                    .await
                    .drain()
                    .map(|(_, c)| c)
                    .collect::<Vec<_>>();
                let call_creds = calls.iter().map(|c| c.creds.clone()).collect::<Vec<_>>();
                let mut push_guard = active_push_subscriptions.write().await;
                let drained_subs: Vec<(PushSubKey, String)> = push_guard.drain().collect();
                let mut queued_pushes = Vec::new();
                if let Some((session, provider)) = logout_ctx.as_ref() {
                    let mut pending = pending_push_unsubscribes.lock().await;
                    let mut completed = completed_orphan_unsubscribes.lock().await;
                    for (sub_key, endpoint) in drained_subs {
                        if session.actor_id == sub_key.0 && !completed.remove(&sub_key) {
                            let seq = push_seq.fetch_add(1, Ordering::SeqCst) + 1;
                            pending.insert(
                                sub_key,
                                PendingPushUnsubscribe {
                                    seq,
                                    session_id: logout_session_id,
                                    endpoint,
                                    tokens: PushCleanupTokens::Logout(provider.clone()),
                                    in_flight: InFlightSlot::new(),
                                },
                            );
                            queued_pushes.push((sub_key, seq));
                        }
                    }
                }
                drop(push_guard);
                let mut unconf_guard = active_unconfirmed_endpoints.write().await;
                let drained_unconf: Vec<(PushUnconfirmedKey, UnconfirmedPushSpec)> =
                    unconf_guard.drain().collect();
                let mut queued_unconfirmed = Vec::new();
                if let Some((session, provider)) = logout_ctx.as_ref() {
                    let mut pending_unconf = pending_unconfirmed_push_cleanups.lock().await;
                    for (unconf_key, spec) in drained_unconf {
                        if session.actor_id == unconf_key.0 {
                            let seq = push_seq.fetch_add(1, Ordering::SeqCst) + 1;
                            pending_unconf.insert(
                                unconf_key,
                                PendingUnconfirmedPushCleanup {
                                    seq,
                                    session_id: logout_session_id,
                                    spec,
                                    tokens: PushCleanupTokens::Logout(provider.clone()),
                                    in_flight: InFlightSlot::new(),
                                },
                            );
                            queued_unconfirmed.push((unconf_key, seq));
                        }
                    }
                }
                drop(unconf_guard);
                let handle = if let Some((session, provider)) = logout_ctx {
                    let matrix_seq = push_seq.fetch_add(1, Ordering::SeqCst) + 1;
                    let confirmed_session = Arc::new(StdMutex::new(None));
                    pending_matrix_logouts
                        .lock()
                        .await
                        .push(PendingMatrixLogout {
                            seq: matrix_seq,
                            session,
                            provider,
                            call_creds,
                            queued_pushes,
                            queued_unconfirmed,
                            in_flight: InFlightSlot::new(),
                            confirmed_session: confirmed_session.clone(),
                        });
                    LogoutHandle {
                        engine_id,
                        actor_id: current_actor,
                        session_id: Some(logout_session_id),
                        matrix_seq: Some(matrix_seq),
                        confirmed_session: Some(confirmed_session),
                    }
                } else {
                    LogoutHandle {
                        engine_id,
                        actor_id: None,
                        session_id: None,
                        matrix_seq: None,
                        confirmed_session: None,
                    }
                };
                (calls, handle, lc_seq)
            };
            if let Ok(mut guard) = active_store.write() {
                *guard = None;
            }
            stop_workers(&sync_worker, &outbox_worker, &outbox_notify).await;
            for mut call in drained_calls {
                if let Some(hb) = call.heartbeat.take() {
                    let _ = hb.stop_tx.send(true);
                    let _ = hb.join.await;
                }
            }
            // Release `lifecycle_lock` before broadcasting `SessionChanged(false)` (stamped with
            // the `lc_seq` bumped atomically alongside `active_session_epoch = 0` above).
            drop(_lifecycle);
            let _ = events.send_lifecycle_event(
                lc_seq,
                0,
                CoreEvent::SessionChanged {
                    authenticated: false,
                },
            );
            Ok::<_, DomainError>(handle)
        });

        let handle = local_logout_task
            .await
            .map_err(|e| DomainError::Protocol(format!("local logout task failed: {e}")))??;
        // If `take_session_for_logout()` reconciled an earlier `RestoreHead`, immediately
        // promote and spawn detached revocation for those now-non-restorable login grants.
        let promoted = promote_reconciled_login_revocations_into(
            &self.tokens,
            &self.deferred_uncertain_login_revocations,
            &self.pending_login_revocations,
        )
        .await;
        for entry in promoted {
            let http_bg = self.http.clone();
            let oidc_bg = self.oidc.clone();
            let oidc_cfg_bg = self.config.oidc.clone();
            let hs_bg = self.config.homeserver_url.clone();
            let pending_bg = self.pending_login_revocations.clone();
            let amb_bg = self.ambiguous_login_activation.clone();
            tokio::spawn(async move {
                let _ = execute_pending_login_revocation(
                    entry,
                    http_bg,
                    oidc_bg,
                    oidc_cfg_bg,
                    hs_bg,
                    pending_bg,
                    amb_bg,
                )
                .await;
            });
        }
        // `lifecycle_lock` is now released: local sign-out is complete and the next sign-in
        // can proceed immediately even if remote revocation below is slow or stalled.
        Ok(handle)
    }

    /// Completes remote Matrix + push cleanup for `handle`, returning the exact confirmed
    /// post-rotation [`AuthSession`] ONLY if `handle`'s own Matrix `/logout` succeeded (`Ok(())`).
    ///
    /// Safe to retry with the same `handle` on transient errors without ever returning another
    /// session's credentials or losing an already-confirmed Matrix logout across late push retries.
    pub async fn finish_logout(&self, handle: &LogoutHandle) -> DomainResult<Option<AuthSession>> {
        if handle.engine_id != self.engine_id {
            return Err(DomainError::InvalidConfig(
                "logout handle belongs to a different MessengerEngine instance".into(),
            ));
        }
        self.drain_pending_logout_cleanups(handle.actor_id, handle.session_id, handle.matrix_seq)
            .await?;
        Ok(handle
            .confirmed_session
            .as_ref()
            .and_then(|slot| slot.lock().ok().and_then(|guard| guard.clone())))
    }

    async fn drain_pending_logout_cleanups(
        &self,
        current_actor: Option<ActorId>,
        target_session_id: Option<Uuid>,
        target_matrix_seq: Option<u64>,
    ) -> DomainResult<()> {
        // Run Phase 1 (Matrix call-leave & device logout) and Phase 2 (GraphQL `unsubscribePush`)
        // CONCURRENTLY via `tokio::join!` so a stalled Matrix OAuth retry after a lost response
        // NEVER blocks GraphQL `unsubscribePush` from immediately using a still-usable bearer
        // (server-go#263 D7).
        let matrix_phase = async {
            let mut matrix_err: Option<DomainError> = None;
            let (sync_matrix, bg_matrix) = {
                let pending = self.pending_matrix_logouts.lock().await;
                let mut sync_items = Vec::new();
                let mut bg_items = Vec::new();
                for item in pending.iter() {
                    let is_target = match target_matrix_seq {
                        Some(seq) => item.seq == seq,
                        None => {
                            current_actor.is_none() || current_actor == Some(item.session.actor_id)
                        }
                    };
                    if is_target {
                        sync_items.push(item.clone());
                    } else if let ClaimOutcome::Claimed(guard) = item.in_flight.try_claim() {
                        bg_items.push((item.clone(), guard));
                    }
                }
                (sync_items, bg_items)
            };
            for (item, guard) in bg_matrix {
                let http = self.http.clone();
                let data_dir = self.config.data_dir.clone();
                let pending_matrix = self.pending_matrix_logouts.clone();
                let pending_push = self.pending_push_unsubscribes.clone();
                let pending_unconf = self.pending_unconfirmed_push_cleanups.clone();
                let ambiguous_rev = self.ambiguous_login_activation.clone();
                tokio::spawn(async move {
                    let res = execute_pending_matrix_logout(
                        &item,
                        &http,
                        &data_dir,
                        &pending_matrix,
                        &pending_push,
                        &pending_unconf,
                        &ambiguous_rev,
                    )
                    .await;
                    let terminal = matches!(res, Ok(()) | Err(DomainError::Unauthenticated(_)));
                    guard.finish(&res, terminal);
                });
            }
            let mut matrix_join = JoinSet::new();
            for item in sync_matrix {
                let http = self.http.clone();
                let data_dir = self.config.data_dir.clone();
                let pending_matrix = self.pending_matrix_logouts.clone();
                let pending_push = self.pending_push_unsubscribes.clone();
                let pending_unconf = self.pending_unconfirmed_push_cleanups.clone();
                let ambiguous_rev = self.ambiguous_login_activation.clone();
                matrix_join.spawn(async move {
                    run_or_coalesce_matrix_logout(
                        item,
                        http,
                        data_dir,
                        pending_matrix,
                        pending_push,
                        pending_unconf,
                        ambiguous_rev,
                    )
                    .await
                });
            }
            while let Some(res) = matrix_join.join_next().await {
                match res {
                    Ok(Ok(())) => {}
                    Ok(Err(err)) => {
                        if matrix_err.is_none() {
                            matrix_err = Some(err);
                        }
                    }
                    Err(err) => {
                        if matrix_err.is_none() {
                            matrix_err =
                                Some(DomainError::Protocol(format!("matrix logout task: {err}")));
                        }
                    }
                }
            }
            matrix_err
        };

        let push_phase = async {
            let mut push_err: Option<DomainError> = None;
            // Wait for any already-executing `register_push_token` tasks matching `current_actor`
            // (or all active registrations when `current_actor == None`) to finish installing or
            // queuing orphan cleanups. Registrations merely waiting on another actor's endpoint
            // lock are NOT in `active_push_registrations` yet, so they NEVER stall this logout!
            {
                let active_regs: Vec<watch::Receiver<bool>> = {
                    let reg = self
                        .active_push_registrations
                        .lock()
                        .unwrap_or_else(|e| e.into_inner());
                    reg.iter()
                        .filter(|(reg_actor, reg_session, _)| match target_session_id {
                            Some(sid) => *reg_session == sid,
                            None => current_actor.is_none() || current_actor == Some(*reg_actor),
                        })
                        .map(|(_, _, rx)| rx.clone())
                        .collect()
                };
                for mut rx in active_regs {
                    while !*rx.borrow() {
                        if rx.changed().await.is_err() {
                            break;
                        }
                    }
                }
            }
            let (sync_push, bg_push, sync_unconf, bg_unconf) = {
                let active_subs = self.active_push_subscriptions.read().await;
                let mut pending = self.pending_push_unsubscribes.lock().await;
                let mut completed = self.completed_orphan_unsubscribes.lock().await;
                let mut sync_items = Vec::new();
                let mut bg_items = Vec::new();
                pending.retain(|sub_key, entry| {
                    if completed.remove(sub_key) || active_subs.contains_key(sub_key) {
                        false
                    } else {
                        let is_target = match target_session_id {
                            Some(sid) => entry.session_id == sid,
                            None => current_actor.is_none() || current_actor == Some(sub_key.0),
                        };
                        if is_target {
                            sync_items.push((
                                *sub_key,
                                entry.seq,
                                entry.endpoint.clone(),
                                entry.tokens.clone(),
                                entry.in_flight.clone(),
                            ));
                        } else if let ClaimOutcome::Claimed(guard) = entry.in_flight.try_claim() {
                            bg_items.push((
                                *sub_key,
                                entry.seq,
                                entry.endpoint.clone(),
                                entry.tokens.clone(),
                                guard,
                            ));
                        }
                        true
                    }
                });
                drop(completed);
                drop(pending);

                let pending_unconf = self.pending_unconfirmed_push_cleanups.lock().await;
                let mut sync_unconf_items = Vec::new();
                let mut bg_unconf_items = Vec::new();
                for (unconf_key, entry) in pending_unconf.iter() {
                    let is_target = match target_session_id {
                        Some(sid) => entry.session_id == sid,
                        None => current_actor.is_none() || current_actor == Some(unconf_key.0),
                    };
                    if is_target {
                        sync_unconf_items.push((
                            *unconf_key,
                            entry.seq,
                            entry.spec.clone(),
                            entry.tokens.clone(),
                            entry.in_flight.clone(),
                        ));
                    } else if let ClaimOutcome::Claimed(guard) = entry.in_flight.try_claim() {
                        bg_unconf_items.push((
                            *unconf_key,
                            entry.seq,
                            entry.spec.clone(),
                            entry.tokens.clone(),
                            guard,
                        ));
                    }
                }
                drop(pending_unconf);
                (sync_items, bg_items, sync_unconf_items, bg_unconf_items)
            };
            for (sub_key, item_seq, endpoint, tokens_for_id, guard) in bg_push {
                let http = self.http.clone();
                let gql = self.config.graphql_url.clone();
                let push_locks = self.push_locks.clone();
                let push_subs = self.active_push_subscriptions.clone();
                let active_unconf = self.active_unconfirmed_endpoints.clone();
                let pending_push = self.pending_push_unsubscribes.clone();
                let completed = self.completed_orphan_unsubscribes.clone();
                tokio::spawn(async move {
                    let res = execute_pending_push_unsubscribe(
                        sub_key,
                        item_seq,
                        &endpoint,
                        &tokens_for_id,
                        &http,
                        &gql,
                        &push_locks,
                        &push_subs,
                        &active_unconf,
                        &pending_push,
                        &completed,
                    )
                    .await;
                    guard.finish(&res, res.is_ok());
                });
            }
            for (unconf_key, item_seq, spec, tokens_for_id, guard) in bg_unconf {
                let http = self.http.clone();
                let gql = self.config.graphql_url.clone();
                let push_locks = self.push_locks.clone();
                let push_subs = self.active_push_subscriptions.clone();
                let pending_unconf = self.pending_unconfirmed_push_cleanups.clone();
                tokio::spawn(async move {
                    let res = execute_pending_unconfirmed_push_cleanup(
                        unconf_key,
                        item_seq,
                        &spec,
                        &tokens_for_id,
                        &http,
                        &gql,
                        &push_locks,
                        &push_subs,
                        &pending_unconf,
                    )
                    .await;
                    guard.finish(&res, res.is_ok());
                });
            }
            let mut push_join = JoinSet::new();
            for (sub_key, item_seq, endpoint, tokens_for_id, in_flight) in sync_push {
                let http = self.http.clone();
                let gql = self.config.graphql_url.clone();
                let push_locks = self.push_locks.clone();
                let push_subs = self.active_push_subscriptions.clone();
                let active_unconf = self.active_unconfirmed_endpoints.clone();
                let pending_push = self.pending_push_unsubscribes.clone();
                let completed = self.completed_orphan_unsubscribes.clone();
                push_join.spawn(async move {
                    run_or_coalesce_push_unsubscribe(
                        sub_key,
                        item_seq,
                        endpoint,
                        tokens_for_id,
                        in_flight,
                        target_session_id,
                        http,
                        gql,
                        push_locks,
                        push_subs,
                        active_unconf,
                        pending_push,
                        completed,
                    )
                    .await
                });
            }
            for (unconf_key, item_seq, spec, tokens_for_id, in_flight) in sync_unconf {
                let http = self.http.clone();
                let gql = self.config.graphql_url.clone();
                let push_locks = self.push_locks.clone();
                let push_subs = self.active_push_subscriptions.clone();
                let pending_unconf = self.pending_unconfirmed_push_cleanups.clone();
                push_join.spawn(async move {
                    run_or_coalesce_unconfirmed_push_cleanup(
                        unconf_key,
                        item_seq,
                        spec,
                        tokens_for_id,
                        in_flight,
                        target_session_id,
                        http,
                        gql,
                        push_locks,
                        push_subs,
                        pending_unconf,
                    )
                    .await
                });
            }
            while let Some(res) = push_join.join_next().await {
                match res {
                    Ok(Ok(())) => {}
                    Ok(Err(err)) => {
                        if push_err.is_none() {
                            push_err = Some(err);
                        }
                    }
                    Err(err) => {
                        if push_err.is_none() {
                            push_err = Some(DomainError::Protocol(format!(
                                "push unsubscribe task: {err}"
                            )));
                        }
                    }
                }
            }
            push_err
        };

        let (matrix_err, push_err) = tokio::join!(matrix_phase, push_phase);
        if let Some(err) = matrix_err.or(push_err) {
            return Err(err);
        }
        Ok(())
    }

    // ---- Internal Workers (must hold `lifecycle_lock`) ----

    async fn stop_sync_locked(&self) {
        stop_sync_worker(&self.sync_worker).await;
    }

    async fn require_runtime(&self) -> DomainResult<Arc<ActiveRuntime>> {
        self.runtime
            .read()
            .await
            .clone()
            .ok_or_else(|| DomainError::Unauthenticated("not signed in".into()))
    }

    fn require_store(&self) -> DomainResult<Arc<LocalStore>> {
        self.require_store_with_epoch().map(|(_, store)| store)
    }

    fn require_store_with_epoch(&self) -> DomainResult<(u64, Arc<LocalStore>)> {
        let (epoch, store) = self
            .active_store
            .read()
            .map_err(|_| DomainError::Storage("active store lock poisoned".into()))?
            .clone()
            .ok_or_else(|| DomainError::Unauthenticated("not signed in".into()))?;
        if self.shut_down.load(Ordering::SeqCst) || store.is_retired() {
            return Err(DomainError::Unavailable("engine is shut down".into()));
        }
        Ok((epoch, store))
    }
}

async fn stop_sync_worker(sync_worker: &RwLock<Option<WorkerHandle>>) {
    // Drop the write guard BEFORE awaiting `worker.join` so `force_shutdown()` never waits
    // behind an in-progress worker join.
    let worker = sync_worker.write().await.take();
    if let Some(worker) = worker {
        let _ = worker.stop_tx.send(true);
        let _ = worker.join.await;
    }
}

async fn stop_workers(
    sync_worker: &RwLock<Option<WorkerHandle>>,
    outbox_worker: &RwLock<Option<WorkerHandle>>,
    outbox_notify: &Notify,
) {
    stop_sync_worker(sync_worker).await;
    let worker = outbox_worker.write().await.take();
    if let Some(worker) = worker {
        let _ = worker.stop_tx.send(true);
        outbox_notify.notify_waiters();
        let _ = worker.join.await;
    }
}

async fn spawn_outbox_worker(
    outbox_worker: &RwLock<Option<WorkerHandle>>,
    outbox_notify: &Arc<Notify>,
    events: &CoreEventBus,
    rt: Arc<ActiveRuntime>,
    shut_down: &Arc<AtomicBool>,
    retry_backoffs_ms: Vec<u64>,
) -> bool {
    let prev = outbox_worker.write().await.take();
    if let Some(prev) = prev {
        let _ = prev.stop_tx.send(true);
        outbox_notify.notify_waiters();
        let _ = prev.join.await;
    }

    // Hold `outbox_worker.write()` across shutdown check, spawn, and handle registration, and
    // gate the worker's first poll on `start_tx` (sent only after registration) so the worker
    // can NEVER claim an outbox item before shutdown can see and abort it!
    let mut slot = outbox_worker.write().await;
    if shut_down.load(Ordering::Acquire) {
        return false;
    }
    let (stop_tx, mut stop_rx) = watch::channel(false);
    let (start_tx, start_rx) = oneshot::channel::<()>();

    let notify = outbox_notify.clone();
    let events = events.clone();
    let shut_down_bg = shut_down.clone();

    let join = tokio::spawn(async move {
        if start_rx.await.is_err() || shut_down_bg.load(Ordering::Acquire) {
            return;
        }
        loop {
            if shut_down_bg.load(Ordering::Acquire) {
                break;
            }
            let next_retry_at_ms = tokio::select! {
                next = drain_outbox_once(&rt, &events, &retry_backoffs_ms) => next,
                _ = wait_for_shutdown(&mut stop_rx) => {
                    break;
                }
            };
            tokio::select! {
                _ = notify.notified() => {}
                _ = wait_until_retry_at(next_retry_at_ms) => {}
                _ = wait_for_shutdown(&mut stop_rx) => {
                    break;
                }
            }
        }
    });

    *slot = Some(WorkerHandle { stop_tx, join });
    let _ = start_tx.send(());
    true
}

async fn wait_for_shutdown(stop_rx: &mut watch::Receiver<bool>) {
    if *stop_rx.borrow() {
        return;
    }
    while stop_rx.changed().await.is_ok() {
        if *stop_rx.borrow() {
            return;
        }
    }
}

#[derive(Debug, Clone, Copy, Default)]
struct ReconcileOutcome {
    had_failures: bool,
    any_completed: bool,
    remaining_dirty: bool,
    /// `true` ONLY when this pass newly queued work for the peer worker (timeline reconcile
    /// discovered a 404 `m.fully_read` marker, OR a `m.fully_read` probe enqueued a new uncached
    /// dirty target), preventing already-failing workers from waking each other and bypassing
    /// exponential backoff.
    queued_cross_worker: bool,
    /// `true` when timeline reconciliation newly enqueued out-of-lock `/m.replace` edit work.
    queued_edit_refresh: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum RoomReconcileStatus {
    Completed {
        queued_cross_worker: bool,
        queued_edit_refresh: bool,
    },
    Failed,
    Skipped,
}

/// Gap-free timeline reconciliation for every room marked dirty in SQLite.
/// Pages backward until the room's previously persisted `last_synced_event_id` is reached
/// (or room history is exhausted), atomically persists all messages and clears only the
/// captured `dirty_rev` / target revisions, refreshes the room preview if changed, and emits
/// `CoreEvent::TimelineUpdated` (plus `CoreEvent::RoomsUpdated` when the preview changed).
/// Any transient fetch failure leaves the room dirty so it is retried automatically.
async fn reconcile_dirty_rooms(
    matrix: &Arc<MatrixAdapter>,
    store: &Arc<LocalStore>,
    events: &CoreEventBus,
    session_epoch: u64,
    edit_refresh_notify: &Notify,
) -> ReconcileOutcome {
    let Ok(dirty_rooms) = store.list_dirty_rooms() else {
        return ReconcileOutcome {
            had_failures: true,
            any_completed: false,
            remaining_dirty: true,
            queued_cross_worker: false,
            queued_edit_refresh: false,
        };
    };
    if dirty_rooms.is_empty() {
        return ReconcileOutcome::default();
    }
    let started = std::time::Instant::now();
    let total_rooms = dirty_rooms.len();
    // Run room reconciliations inline via `buffer_unordered` (instead of detached `JoinSet`
    // tasks) so cancellation can ONLY occur at `.await` points and NEVER releases the
    // caller's `reconcile_lock` while a spawned child task is still inside synchronous SQLite code.
    let mut had_failures = false;
    let mut any_completed = false;
    let mut queued_cross_worker = false;
    let mut queued_edit_refresh = false;
    let mut stream = stream::iter(dirty_rooms)
        .map(|room_id| {
            reconcile_single_room(
                matrix,
                store,
                events,
                session_epoch,
                edit_refresh_notify,
                room_id,
            )
        })
        .buffer_unordered(CONCURRENT_RECONCILE_ROOMS);
    while let Some(status) = stream.next().await {
        match status {
            RoomReconcileStatus::Completed {
                queued_cross_worker: queued,
                queued_edit_refresh: queued_edits,
            } => {
                any_completed = true;
                queued_cross_worker |= queued;
                queued_edit_refresh |= queued_edits;
            }
            RoomReconcileStatus::Skipped => {}
            RoomReconcileStatus::Failed => had_failures = true,
        }
    }
    let remaining_dirty = store.has_dirty_rooms().unwrap_or(had_failures);
    info!(
        rooms = total_rooms,
        had_failures,
        remaining_dirty,
        elapsed_ms = started.elapsed().as_millis(),
        "reconcile_dirty_rooms finished"
    );
    ReconcileOutcome {
        had_failures,
        any_completed,
        remaining_dirty,
        queued_cross_worker,
        queued_edit_refresh,
    }
}

async fn reconcile_single_room(
    matrix: &MatrixAdapter,
    store: &LocalStore,
    events: &CoreEventBus,
    session_epoch: u64,
    edit_refresh_notify: &Notify,
    room_id: RoomId,
) -> RoomReconcileStatus {
    // Capture the room's `membership_gen`, `dirty_rev`, `last_synced_event_id`, and pending
    // `(target, dirty_rev)` set BEFORE issuing any HTTP calls so concurrent sync ticks bumping
    // revisions OR leave/rejoin bumping `membership_gen` while this reconcile is in flight
    // are NEVER lost or clobbered when we commit.
    let pre_reset_epoch = matrix.room_reset_epoch(room_id).await;
    let snapshot = match store.snapshot_dirty_room(room_id) {
        Ok(Some(s)) => s,
        Ok(None) => {
            let _ = store.clear_room_sync_state_if_absent(room_id);
            return RoomReconcileStatus::Skipped;
        }
        Err(err) => {
            warn!(room = %room_id.0, error = %err, "failed to snapshot dirty room state");
            return RoomReconcileStatus::Failed;
        }
    };

    let stop_at = snapshot.last_synced_event_id;
    let mut collected: Vec<TimelineItem> = Vec::new();
    let mut backfill_targets: Vec<MessageId> = Vec::new();
    let mut backfill_links: Vec<(RoomId, MessageId, MessageId, bool)> = Vec::new();
    let mut backfill_redacted_reactions: Vec<MessageId> = Vec::new();
    let mut backfill_redacted_targets: Vec<MessageId> = Vec::new();
    let mut backfill_edit_targets: Vec<MessageId> = Vec::new();
    let mut self_bumped_write_revs: HashMap<MessageId, i64> = HashMap::new();
    let mut from_token: Option<String> = None;
    let mut newest_event_id: Option<MessageId> = None;
    let mut failed = false;
    let mut departed = false;

    loop {
        match matrix
            .fetch_messages_with_targets(room_id, from_token.as_deref(), RECONCILE_PAGE_LIMIT)
            .await
        {
            Ok(backfill) => {
                if newest_event_id.is_none() {
                    newest_event_id = backfill.page.items.last().map(|m| m.id);
                }
                let reached_anchor = stop_at
                    .is_some_and(|anchor| backfill.page.items.iter().any(|m| m.id == anchor));
                let page_links: Vec<(RoomId, MessageId, MessageId, bool)> = backfill
                    .relation_links
                    .into_iter()
                    .map(|(rel_id, target_id, is_reaction)| {
                        (room_id, rel_id, target_id, is_reaction)
                    })
                    .collect();

                // Commit any redactions received on THIS page under the room's membership
                // generation fence IMMEDIATELY — BEFORE requesting the next `/messages` page
                // (which may stall or return 403/404/503) or issuing `/event/{id}` lookups!
                let page_has_redactions = !backfill.redacted_targets.is_empty()
                    || !backfill.redacted_reactions.is_empty()
                    || backfill
                        .page
                        .items
                        .iter()
                        .any(|it| it.content == MessageContent::Redacted);
                if page_has_redactions {
                    match store.record_backfill_redactions_fenced(
                        room_id,
                        snapshot.membership_gen,
                        snapshot.event_write_seq,
                        &page_links,
                        &backfill.redacted_reactions,
                        &backfill.page.items,
                        &backfill.redacted_targets,
                        &mut self_bumped_write_revs,
                    ) {
                        Ok(Some(res)) => {
                            if res.preview_cleared
                                && let Ok((reset_epoch, cached)) =
                                    store.list_conversations_fenced(&ChatFilter::All, false)
                            {
                                let _ = events.send_rooms_snapshot(
                                    session_epoch,
                                    store,
                                    reset_epoch,
                                    cached,
                                );
                            }
                            if res.mutated_timeline {
                                let _ = events.send_for_session(
                                    session_epoch,
                                    CoreEvent::TimelineUpdated { room_id },
                                );
                            }
                            if store.has_pending_edit_refreshes().unwrap_or(false) {
                                edit_refresh_notify.notify_one();
                            }
                        }
                        Ok(None) => return RoomReconcileStatus::Skipped,
                        Err(err) => {
                            warn!(
                                room = %room_id.0,
                                error = %err,
                                "failed to pre-commit page backfill redactions"
                            );
                        }
                    }
                }

                collected.extend(backfill.page.items);
                backfill_targets.extend(backfill.mutated_targets);
                backfill_links.extend(page_links);
                backfill_redacted_reactions.extend(backfill.redacted_reactions);
                backfill_redacted_targets.extend(backfill.redacted_targets);
                backfill_edit_targets.extend(backfill.edit_targets);

                // Cold initial discovery (`stop_at == None`) fetches only the latest page so
                // first sync never crawls multi-year histories; older pages load lazily on scroll
                // via `fetch_room_history`. Incremental catch-up (`stop_at.is_some()`) paginates
                // until `reached_anchor` so offline gaps are never skipped.
                if stop_at.is_none() || reached_anchor || backfill.page.next_batch.is_none() {
                    break;
                }
                from_token = backfill.page.next_batch;
            }
            Err(DomainError::Forbidden(_) | DomainError::NotFound(_)) => {
                departed = true;
                break;
            }
            Err(err) => {
                warn!(room = %room_id.0, error = %err, "room timeline reconcile failed; will retry on next sync");
                failed = true;
                break;
            }
        }
    }

    if departed {
        let _ = store.clear_room_sync_state_if_gen(
            room_id,
            snapshot.membership_gen,
            snapshot.dirty_rev,
            snapshot.recheck_rev,
            &snapshot.dirty_targets,
        );
        return RoomReconcileStatus::Skipped;
    }

    if failed {
        return RoomReconcileStatus::Failed;
    }

    // Keep relation links observed during catch-up backfill in memory for target resolution
    // and persist them atomically inside `complete_room_reconcile` AFTER the membership
    // generation fence passes so a rejected stale pass leaves no stale links behind.
    let backfill_link_map: HashMap<MessageId, MessageId> = backfill_links
        .iter()
        .map(|&(_, rel_id, target_id, _)| (rel_id, target_id))
        .collect();
    let resolve_parent = |rel_id: MessageId| -> Option<MessageId> {
        backfill_link_map.get(&rel_id).copied().or_else(|| {
            store
                .resolve_relation_target(room_id, rel_id)
                .ok()
                .flatten()
        })
    };

    // Refresh older cached messages mutated by edits, reactions, or redactions discovered via
    // Sliding Sync (`snapshot.dirty_targets`) OR `/messages` backfill (`backfill_targets` &
    // `backfill_redacted_reactions`) via single-call `GET /event/{id}` ONLY.
    //
    // Secondary `/relations/{id}/m.replace` lookups are NEVER issued inside `reconcile_lock`:
    // instead, any target that may carry or clear an edit (`backfill_edit_targets`, any resolved
    // relation parent such as a redacted edit's parent, any message already cached as
    // `is_edited == true`, or any non-redacted `/event/{id}` refresh without bundled `m.replace`)
    // is atomically queued in `room_pending_edit_refreshes` and drained by the independent
    // out-of-lock edit worker so a 503 or stalled edit lookup NEVER blocks timeline commits or
    // delays other rooms.
    let mut queue: VecDeque<MessageId> = VecDeque::new();
    let mut queued_or_seen: HashSet<MessageId> = HashSet::new();
    let mut pending_edit_set: HashSet<MessageId> = backfill_edit_targets.iter().copied().collect();
    for item in &collected {
        if item.content != MessageContent::Redacted
            && !item.is_edited
            && store
                .get_message(room_id, item.id)
                .ok()
                .flatten()
                .is_some_and(|cached| cached.is_edited)
        {
            pending_edit_set.insert(item.id);
        }
    }
    for tid in snapshot
        .dirty_targets
        .iter()
        .map(|(id, _)| *id)
        .chain(backfill_targets.into_iter())
        .chain(backfill_edit_targets.into_iter())
    {
        if queued_or_seen.insert(tid) {
            queue.push_back(tid);
        }
    }
    let mut discovered_redacted_reactions: Vec<MessageId> = backfill_redacted_reactions;
    let mut fetched_event_timestamps: Vec<(MessageId, i64)> = Vec::new();
    let mut missing_events: Vec<MessageId> = Vec::new();
    let mut applied_edit_ids: HashMap<MessageId, MessageId> = HashMap::new();
    for &rxn_id in &discovered_redacted_reactions {
        if let Some(parent_id) = resolve_parent(rxn_id) {
            pending_edit_set.insert(parent_id);
            if queued_or_seen.insert(parent_id) {
                queue.push_back(parent_id);
            }
        } else {
            for reacted_id in store.list_reacted_message_ids(room_id).unwrap_or_default() {
                if queued_or_seen.insert(reacted_id) {
                    queue.push_back(reacted_id);
                }
            }
        }
    }

    while let Some(target_id) = queue.pop_front() {
        let known_parent = resolve_parent(target_id);
        if let Some(parent_id) = known_parent {
            pending_edit_set.insert(parent_id);
            if queued_or_seen.insert(parent_id) {
                queue.push_back(parent_id);
            }
        }
        if collected.iter().any(|m| m.id == target_id) {
            continue;
        }
        match matrix.fetch_event_info(room_id, target_id).await {
            Ok(info) => {
                if let Some(ts_ms) = info.origin_server_ts {
                    fetched_event_timestamps.push((target_id, ts_ms));
                }
                if let Some(item) = info.item {
                    if let Some(edit_id) = info.applied_edit_event_id {
                        applied_edit_ids.insert(item.id, edit_id);
                    }
                    if item.content != MessageContent::Redacted && !item.is_edited {
                        // Queue `/m.replace` resolution outside `reconcile_lock` so edits on
                        // this target converge authoritatively without blocking timeline commits,
                        // while STILL passing `item` to `complete_room_reconcile_with_edit_work`
                        // so fresh `reactions` and `thread_summary` merge onto any live cached
                        // edited row independently of `/m.replace` success!
                        pending_edit_set.insert(item.id);
                    }
                    collected.push(item);
                }
                if let Some(parent_id) = info.parent_target {
                    pending_edit_set.insert(parent_id);
                    if queued_or_seen.insert(parent_id) {
                        queue.push_back(parent_id);
                    }
                }
                if info.is_redacted_reaction {
                    discovered_redacted_reactions.push(target_id);
                    if known_parent.is_none() && info.parent_target.is_none() {
                        for reacted_id in
                            store.list_reacted_message_ids(room_id).unwrap_or_default()
                        {
                            if queued_or_seen.insert(reacted_id) {
                                queue.push_back(reacted_id);
                            }
                        }
                    }
                }
            }
            Err(DomainError::NotFound(_)) => {
                missing_events.push(target_id);
            }
            Err(err) => {
                warn!(room = %room_id.0, target = %target_id.0, error = %err, "target event refresh failed; will retry");
                failed = true;
                break;
            }
        }
    }

    if failed {
        return RoomReconcileStatus::Failed;
    }

    // If `/event/{id}` just discovered that the room's stored `m.fully_read` marker permanently
    // 404s, flag `needs_fully_read_recheck = 1` atomically with the timeline commit so the
    // independent `m.fully_read` probe worker runs outside `reconcile_lock`.
    let discovered_missing_fully_read = snapshot
        .current_fully_read_event_id
        .is_some_and(|fr| missing_events.contains(&fr));
    let initial_recheck_outcome = if discovered_missing_fully_read {
        alkemio_store::FullyReadRecheckOutcome::FailedRetry
    } else {
        alkemio_store::FullyReadRecheckOutcome::NotRequested
    };
    let pending_edit_refreshes: Vec<MessageId> = pending_edit_set.into_iter().collect();
    let queued_edit_refresh = !pending_edit_refreshes.is_empty();

    let summary_updated = match store.complete_room_reconcile_with_edit_work(
        alkemio_store::RoomReconcileCommit {
            room_id,
            items: &collected,
            event_timestamps: &fetched_event_timestamps,
            missing_events: &missing_events,
            rechecked_fully_read: initial_recheck_outcome,
            relation_links: &backfill_links,
            redacted_reactions: &discovered_redacted_reactions,
            newest_event_id,
            expected_fence: Some((snapshot.membership_gen, snapshot.dirty_rev)),
            max_event_write_seq: Some(snapshot.event_write_seq),
            cleared_targets: &snapshot.dirty_targets,
        },
        &pending_edit_refreshes,
        &applied_edit_ids,
        &backfill_redacted_targets,
        &self_bumped_write_revs,
        Some(snapshot.history_read_ticket),
    ) {
        Ok(ReconcileCommitOutcome::Committed { summary_updated }) => summary_updated,
        Ok(ReconcileCommitOutcome::RejectedStaleGeneration) => {
            debug!(
                room = %room_id.0,
                captured_gen = snapshot.membership_gen,
                "discarded stale room reconciliation after leave/rejoin"
            );
            return RoomReconcileStatus::Skipped;
        }
        Err(err) => {
            warn!(room = %room_id.0, error = %err, "failed to persist reconciled room timeline");
            return RoomReconcileStatus::Failed;
        }
    };
    let queued_edit_refresh =
        queued_edit_refresh || store.has_pending_edit_refreshes().unwrap_or(false);
    if let Ok(Some(room)) = store.get_room(room_id)
        && let Some(last_id) = room.last_message_id
        && let Ok(Some(msg)) = store.get_message(room_id, last_id)
    {
        matrix
            .sync_reconciled_preview(
                room_id,
                pre_reset_epoch,
                last_id,
                room.last_message_preview,
                msg.timestamp_ms,
            )
            .await;
    }
    if summary_updated
        && let Ok((reset_epoch, cached)) = store.list_conversations_fenced(&ChatFilter::All, false)
    {
        let _ = events.send_rooms_snapshot(session_epoch, store, reset_epoch, cached);
    }
    let _ = events.send_for_session(session_epoch, CoreEvent::TimelineUpdated { room_id });
    RoomReconcileStatus::Completed {
        queued_cross_worker: discovered_missing_fully_read,
        queued_edit_refresh,
    }
}

struct AuthoritativeEditResolution {
    extra_items: Vec<TimelineItem>,
    applied_edit_ids: HashMap<MessageId, MessageId>,
    unedited_originals: HashMap<MessageId, TimelineItem>,
    /// Message IDs for which this call obtained a verified authoritative `/m.replace` or
    /// `/event` result (never set for unchecked unedited originals or failed/timed-out lookups).
    edit_checked_ids: HashSet<MessageId>,
    failed_edit_targets: Vec<MessageId>,
}

/// Shared page-level wall-clock budget for ALL inline foreground `/m.replace` + cross-page
/// `/event` enrichment inside a single `fetch_room_history`, `fetch_thread_replies`, or
/// `fetch_room_threads` call.
/// Rationale: bounds total foreground latency even on a 200-reply page where `/m.replace`
/// stalls; any lookup still incomplete at the deadline is immediately queued in
/// `room_pending_edit_refreshes` for the background edit worker without hiding fetched replies.
const INLINE_EDIT_PAGE_BUDGET: Duration = Duration::from_secs(3);

/// Bounded per-event timeout for background out-of-lock `/m.replace` refreshes so one stalled
/// target in Room A can never strand newly queued post-redaction or edit refreshes in Room B.
const BACKGROUND_EDIT_REFRESH_TIMEOUT: Duration = Duration::from_secs(10);

/// Resolves edits authoritatively via bounded `/relations/{id}/m.replace?dir=b&limit=5` (and
/// `/event/{id}` for cross-page `extra_edit_targets` absent from `items`) under ONE shared
/// page-level deadline (`INLINE_EDIT_PAGE_BUDGET`).
/// - When `refresh_all_unedited` is `true` (used by `fetch_thread_replies` & `fetch_room_threads`),
///   resolves edits for EVERY non-redacted unedited item in `items` concurrently so cold profiles
///   with zero local cache never miss edits on `/m.thread` or `/threads` responses.
/// - Never copies cached edited bodies back into `items` on failure (preserving exact SQLite
///   `applied_edit_id` provenance and preventing resurrection of scrubbed edits); instead,
///   failed/timed-out IDs are passed in `failed_edit_targets` so SQLite atomically preserves any
///   live non-tombstoned edited row and queues a background refresh.
async fn refresh_edited_items_authoritatively(
    matrix: &MatrixAdapter,
    store: &LocalStore,
    room_id: RoomId,
    items: &mut [TimelineItem],
    extra_edit_targets: &[MessageId],
    refresh_all_unedited: bool,
    default_thread_root: Option<MessageId>,
) -> DomainResult<AuthoritativeEditResolution> {
    refresh_edited_items_with_budget(
        matrix,
        store,
        room_id,
        items,
        extra_edit_targets,
        refresh_all_unedited,
        default_thread_root,
        INLINE_EDIT_PAGE_BUDGET,
    )
    .await
}

#[allow(clippy::too_many_arguments)]
async fn refresh_edited_items_with_budget(
    matrix: &MatrixAdapter,
    store: &LocalStore,
    room_id: RoomId,
    items: &mut [TimelineItem],
    extra_edit_targets: &[MessageId],
    refresh_all_unedited: bool,
    default_thread_root: Option<MessageId>,
    page_budget: Duration,
) -> DomainResult<AuthoritativeEditResolution> {
    const CONCURRENT_REPLACEMENT_LOOKUPS: usize = 8;

    let deadline = tokio::time::Instant::now() + page_budget;
    let extra_set: HashSet<MessageId> = extra_edit_targets.iter().copied().collect();
    let item_ids: HashSet<MessageId> = items.iter().map(|it| it.id).collect();
    let mut in_page_candidates: Vec<(usize, MessageId, ActorId)> = Vec::new();
    let mut unedited_originals: HashMap<MessageId, TimelineItem> = HashMap::new();
    for (idx, item) in items.iter().enumerate() {
        if item.content == MessageContent::Redacted || item.is_edited {
            continue;
        }
        let cached_edited = store
            .get_message(room_id, item.id)?
            .is_some_and(|cached| cached.is_edited);
        let should_refresh = refresh_all_unedited || extra_set.contains(&item.id) || cached_edited;
        if should_refresh {
            unedited_originals.insert(item.id, item.clone());
            in_page_candidates.push((idx, item.id, item.sender_id));
        }
    }

    let mut cross_page_targets: Vec<MessageId> = Vec::new();
    let mut seen_cross: HashSet<MessageId> = HashSet::new();
    for &tid in extra_edit_targets {
        if !item_ids.contains(&tid) && seen_cross.insert(tid) {
            cross_page_targets.push(tid);
        }
    }

    enum InlineLookup {
        InPage(usize, MessageId, ActorId),
        CrossPage(MessageId),
    }
    enum InlineLookupResult {
        InPage(
            usize,
            MessageId,
            Box<DomainResult<Option<(MessageId, MessageContent)>>>,
        ),
        CrossPage(
            MessageId,
            Box<DomainResult<alkemio_matrix::FetchedEventInfo>>,
        ),
    }

    let mut pending_ids: HashSet<MessageId> = HashSet::new();
    let mut lookups: Vec<InlineLookup> =
        Vec::with_capacity(in_page_candidates.len() + cross_page_targets.len());
    for (idx, id, sender) in in_page_candidates {
        pending_ids.insert(id);
        lookups.push(InlineLookup::InPage(idx, id, sender));
    }
    for tid in cross_page_targets {
        pending_ids.insert(tid);
        lookups.push(InlineLookup::CrossPage(tid));
    }

    let mut applied_edit_ids: HashMap<MessageId, MessageId> = HashMap::new();
    let mut edit_checked_ids: HashSet<MessageId> = HashSet::new();
    let mut failed_edit_targets: Vec<MessageId> = Vec::new();
    let mut extra_items: Vec<TimelineItem> = Vec::new();

    if !lookups.is_empty() {
        let mut stream = stream::iter(lookups)
            .map(|lookup| async move {
                match lookup {
                    InlineLookup::InPage(idx, id, sender) => InlineLookupResult::InPage(
                        idx,
                        id,
                        Box::new(matrix.fetch_latest_replacement(room_id, id, sender).await),
                    ),
                    InlineLookup::CrossPage(tid) => InlineLookupResult::CrossPage(
                        tid,
                        Box::new(matrix.fetch_event_authoritative(room_id, tid).await),
                    ),
                }
            })
            .buffer_unordered(CONCURRENT_REPLACEMENT_LOOKUPS);

        let sleep = tokio::time::sleep_until(deadline);
        tokio::pin!(sleep);
        loop {
            tokio::select! {
                biased;
                _ = &mut sleep => {
                    warn!(
                        room = %room_id.0,
                        remaining = pending_ids.len(),
                        "inline edit page budget elapsed; returning page and queuing remaining targets"
                    );
                    break;
                }
                next = stream.next() => {
                    let Some(result) = next else {
                        break;
                    };
                    match result {
                        InlineLookupResult::InPage(idx, id, boxed_res) => match *boxed_res {
                            Ok(Some((edit_id, new_content))) => {
                                pending_ids.remove(&id);
                                items[idx].content = new_content;
                                items[idx].is_edited = true;
                                applied_edit_ids.insert(id, edit_id);
                                edit_checked_ids.insert(id);
                            }
                            Ok(None) => {
                                pending_ids.remove(&id);
                                edit_checked_ids.insert(id);
                            }
                            Err(err) => {
                                pending_ids.remove(&id);
                                warn!(
                                    room = %room_id.0,
                                    event = %id.0,
                                    error = %err,
                                    "inline /m.replace lookup failed; returning page and queuing background retry"
                                );
                                failed_edit_targets.push(id);
                            }
                        },
                        InlineLookupResult::CrossPage(tid, boxed_res) => match *boxed_res {
                            Ok(info) => {
                                pending_ids.remove(&tid);
                                let Some(mut authoritative) = info.item else {
                                    continue;
                                };
                                if let Some(root_id) = default_thread_root
                                    && authoritative.id != root_id
                                    && authoritative.thread_root_id.is_none()
                                {
                                    authoritative.thread_root_id = Some(root_id);
                                }
                                if let Some(edit_id) = info.applied_edit_event_id {
                                    applied_edit_ids.insert(authoritative.id, edit_id);
                                }
                                edit_checked_ids.insert(authoritative.id);
                                extra_items.push(authoritative);
                            }
                            Err(DomainError::NotFound(_)) => {
                                pending_ids.remove(&tid);
                            }
                            Err(err) => {
                                pending_ids.remove(&tid);
                                warn!(
                                    room = %room_id.0,
                                    event = %tid.0,
                                    error = %err,
                                    "inline cross-page edit fetch failed; queuing background retry"
                                );
                                failed_edit_targets.push(tid);
                            }
                        },
                    }
                }
            }
        }
        // Any lookup still incomplete when `deadline` expired degrades cleanly to background retry.
        failed_edit_targets.extend(pending_ids);
    }

    Ok(AuthoritativeEditResolution {
        extra_items,
        applied_edit_ids,
        unedited_originals,
        edit_checked_ids,
        failed_edit_targets,
    })
}

/// Drains `room_pending_edit_refreshes` strictly OUTSIDE `reconcile_lock` with bounded
/// per-target timeout (`BACKGROUND_EDIT_REFRESH_TIMEOUT`) so a 503 or stalled `/m.replace`
/// lookup NEVER blocks timeline commits or strands newly queued refreshes in other rooms.
async fn refresh_pending_edits(
    matrix: &Arc<MatrixAdapter>,
    store: &Arc<LocalStore>,
    events: &CoreEventBus,
    session_epoch: u64,
) -> ReconcileOutcome {
    refresh_pending_edits_with_timeout(
        matrix,
        store,
        events,
        session_epoch,
        BACKGROUND_EDIT_REFRESH_TIMEOUT,
    )
    .await
}

async fn refresh_pending_edits_with_timeout(
    matrix: &Arc<MatrixAdapter>,
    store: &Arc<LocalStore>,
    events: &CoreEventBus,
    session_epoch: u64,
    per_target_timeout: Duration,
) -> ReconcileOutcome {
    let Ok(targets) = store.snapshot_pending_edit_refreshes() else {
        return ReconcileOutcome {
            had_failures: true,
            any_completed: false,
            remaining_dirty: true,
            queued_cross_worker: false,
            queued_edit_refresh: false,
        };
    };
    if targets.is_empty() {
        return ReconcileOutcome::default();
    }
    let mut had_failures = false;
    let mut any_completed = false;
    let mut stream = stream::iter(targets)
        .map(|target| {
            refresh_single_pending_edit(
                matrix,
                store,
                events,
                session_epoch,
                target,
                per_target_timeout,
            )
        })
        .buffer_unordered(CONCURRENT_RECONCILE_ROOMS);
    while let Some(status) = stream.next().await {
        match status {
            RoomReconcileStatus::Completed { .. } => any_completed = true,
            RoomReconcileStatus::Skipped => {}
            RoomReconcileStatus::Failed => had_failures = true,
        }
    }
    let remaining_dirty = store.has_pending_edit_refreshes().unwrap_or(had_failures);
    ReconcileOutcome {
        had_failures,
        any_completed,
        remaining_dirty,
        queued_cross_worker: false,
        queued_edit_refresh: false,
    }
}

async fn refresh_single_pending_edit(
    matrix: &MatrixAdapter,
    store: &LocalStore,
    events: &CoreEventBus,
    session_epoch: u64,
    target: PendingEditRefresh,
    per_target_timeout: Duration,
) -> RoomReconcileStatus {
    let fetch_res = match tokio::time::timeout(
        per_target_timeout,
        matrix.fetch_event_authoritative(target.room_id, target.event_id),
    )
    .await
    {
        Ok(res) => res,
        Err(_) => {
            warn!(
                room = %target.room_id.0,
                event = %target.event_id.0,
                "out-of-lock authoritative edit refresh timed out; will retry"
            );
            return RoomReconcileStatus::Failed;
        }
    };
    match fetch_res {
        Ok(info) => match store.complete_pending_edit_refresh(
            target,
            info.item.as_ref(),
            info.applied_edit_event_id,
        ) {
            Ok(EditRefreshCommitOutcome::Committed { summary_updated }) => {
                if summary_updated
                    && let Ok((reset_epoch, cached)) =
                        store.list_conversations_fenced(&ChatFilter::All, false)
                {
                    let _ = events.send_rooms_snapshot(session_epoch, store, reset_epoch, cached);
                }
                let _ = events.send_for_session(
                    session_epoch,
                    CoreEvent::TimelineUpdated {
                        room_id: target.room_id,
                    },
                );
                RoomReconcileStatus::Completed {
                    queued_cross_worker: false,
                    queued_edit_refresh: false,
                }
            }
            Ok(EditRefreshCommitOutcome::RejectedStale) => RoomReconcileStatus::Skipped,
            Ok(
                EditRefreshCommitOutcome::RetryTombstonedEdit
                | EditRefreshCommitOutcome::RetryStaleConflict,
            ) => RoomReconcileStatus::Failed,
            Err(err) => {
                warn!(
                    room = %target.room_id.0,
                    event = %target.event_id.0,
                    error = %err,
                    "failed to persist authoritative edit refresh"
                );
                RoomReconcileStatus::Failed
            }
        },
        Err(DomainError::NotFound(_) | DomainError::Forbidden(_)) => {
            let _ = store.complete_pending_edit_refresh(target, None, None);
            RoomReconcileStatus::Skipped
        }
        Err(err) => {
            warn!(
                room = %target.room_id.0,
                event = %target.event_id.0,
                error = %err,
                "out-of-lock authoritative edit refresh failed; will retry"
            );
            RoomReconcileStatus::Failed
        }
    }
}

/// Runs causally fresh `GET .../account_data/m.fully_read` probes for every room with
/// `needs_fully_read_recheck = 1`. Always invoked OUTSIDE `reconcile_lock` so a slow or
/// stalled probe can never delay timeline reconciliation for any room.
async fn recheck_fully_read_rooms(
    matrix: &Arc<MatrixAdapter>,
    store: &Arc<LocalStore>,
    events: &CoreEventBus,
    session_epoch: u64,
) -> ReconcileOutcome {
    let Ok(rooms) = store.list_fully_read_recheck_rooms() else {
        return ReconcileOutcome {
            had_failures: true,
            any_completed: false,
            remaining_dirty: true,
            queued_cross_worker: false,
            queued_edit_refresh: false,
        };
    };
    if rooms.is_empty() {
        return ReconcileOutcome::default();
    }
    let mut had_failures = false;
    let mut any_completed = false;
    let mut queued_cross_worker = false;
    let mut stream = stream::iter(rooms)
        .map(|room_id| {
            recheck_single_room_fully_read(matrix, store, events, session_epoch, room_id)
        })
        .buffer_unordered(CONCURRENT_RECONCILE_ROOMS);
    while let Some(status) = stream.next().await {
        match status {
            RoomReconcileStatus::Completed {
                queued_cross_worker: queued,
                ..
            } => {
                any_completed = true;
                queued_cross_worker |= queued;
            }
            RoomReconcileStatus::Skipped => {}
            RoomReconcileStatus::Failed => had_failures = true,
        }
    }
    let remaining_dirty = store.has_fully_read_recheck_rooms().unwrap_or(had_failures);
    ReconcileOutcome {
        had_failures,
        any_completed,
        remaining_dirty,
        queued_cross_worker,
        queued_edit_refresh: false,
    }
}

async fn recheck_single_room_fully_read(
    matrix: &MatrixAdapter,
    store: &LocalStore,
    events: &CoreEventBus,
    session_epoch: u64,
    room_id: RoomId,
) -> RoomReconcileStatus {
    let snapshot = match store.snapshot_dirty_room(room_id) {
        Ok(Some(s)) if s.needs_fully_read_recheck => s,
        Ok(_) => return RoomReconcileStatus::Skipped,
        Err(err) => {
            warn!(room = %room_id.0, error = %err, "failed to snapshot room for m.fully_read recheck");
            return RoomReconcileStatus::Failed;
        }
    };
    let probe_outcome = match matrix.fetch_fully_read(room_id).await {
        Ok(server_marker) => alkemio_store::FullyReadRecheckOutcome::Confirmed {
            expected_prev: snapshot.current_fully_read_event_id,
            server_marker,
        },
        Err(DomainError::NotFound(_)) => alkemio_store::FullyReadRecheckOutcome::Confirmed {
            expected_prev: snapshot.current_fully_read_event_id,
            server_marker: None,
        },
        Err(err) => {
            warn!(room = %room_id.0, error = %err, "authoritative m.fully_read recheck failed; will retry");
            return RoomReconcileStatus::Failed;
        }
    };
    match store.apply_fully_read_recheck(
        room_id,
        snapshot.membership_gen,
        snapshot.recheck_rev,
        probe_outcome,
    ) {
        Ok(FullyReadRecheckCommitOutcome::Committed {
            summary_updated: probe_updated,
            queued_timeline_work,
        }) => {
            if probe_updated
                && let Ok((reset_epoch, cached)) =
                    store.list_conversations_fenced(&ChatFilter::All, false)
            {
                let _ = events.send_rooms_snapshot(session_epoch, store, reset_epoch, cached);
            }
            RoomReconcileStatus::Completed {
                queued_cross_worker: queued_timeline_work,
                queued_edit_refresh: false,
            }
        }
        Ok(FullyReadRecheckCommitOutcome::RejectedStale) => RoomReconcileStatus::Skipped,
        Err(err) => {
            warn!(room = %room_id.0, error = %err, "failed to persist m.fully_read recheck outcome");
            RoomReconcileStatus::Failed
        }
    }
}

fn transient_outbox_retry_delay_ms(
    err: &DomainError,
    retry_index: usize,
    backoffs_ms: &[u64],
) -> Option<u64> {
    let &base = backoffs_ms.get(retry_index)?;
    match err {
        DomainError::RateLimited { retry_after_ms } => {
            Some((*retry_after_ms).max(base).min(30_000))
        }
        DomainError::Unavailable(msg) => {
            let hint_ms = parse_retry_after_hint_ms(msg);
            Some(base.max(hint_ms.unwrap_or(0)).min(30_000))
        }
        DomainError::Network(_) => Some(base),
        _ => None,
    }
}

fn parse_retry_after_hint_ms(msg: &str) -> Option<u64> {
    let marker = "retry after ";
    let idx = msg.find(marker)?;
    let rest = &msg[idx + marker.len()..];
    let digits: String = rest.chars().take_while(|c| c.is_ascii_digit()).collect();
    if digits.is_empty() {
        return None;
    }
    let secs: u64 = digits.parse().ok()?;
    Some(secs.saturating_mul(1000).min(30_000))
}

enum OutboxDispatchFailure {
    /// User explicitly cancelled a media upload before `PUT /send/{txn}` began.
    Cancelled,
    Error {
        error: DomainError,
        /// Only `true` for Matrix `PUT .../{txn_id}` send phases where retrying with the exact
        /// same `txn_id` is idempotent. Non-idempotent `POST /_matrix/media/v3/upload` failures
        /// MUST NEVER be auto-retried.
        idempotent_retryable: bool,
    },
}

async fn wait_until_retry_at(next_retry_at_ms: Option<i64>) {
    match next_retry_at_ms {
        Some(target_ms) => {
            let wait_ms = target_ms.saturating_sub(now_ms()).max(0) as u64;
            if wait_ms > 0 {
                tokio::time::sleep(Duration::from_millis(wait_ms)).await;
            }
        }
        None => std::future::pending::<()>().await,
    }
}

async fn drain_outbox_once(
    rt: &ActiveRuntime,
    events: &CoreEventBus,
    retry_backoffs_ms: &[u64],
) -> Option<i64> {
    let Ok(batch) = rt.store.list_due_pending_outbox(now_ms()) else {
        return None;
    };
    let due_items = batch.due_items;
    let mut earliest_future_retry_ms = batch.earliest_future_retry_ms;
    // Track rooms whose head item entered retry backoff during THIS drain pass so any later
    // item in the same room from the same `due_items` snapshot never bypasses it out of order.
    let mut blocked_rooms: HashSet<RoomId> = HashSet::new();

    for (mut item, retry_count) in due_items {
        if blocked_rooms.contains(&item.room_id) {
            continue;
        }
        // Register upload cancellation BEFORE claiming the outbox row so there is zero race
        // window between `claim_outbox_item` (transitioning `Pending` -> `Sending`) and starting
        // `POST /_matrix/media/v3/upload`.
        let upload_cancel = if matches!(
            item.payload,
            OutboxPayload::Media {
                uploaded_mxc: None,
                ..
            }
        ) {
            Some(register_media_transfer(
                rt,
                vec![item.local_echo_id.0.to_string(), item.txn_id.to_string()],
            ))
        } else {
            None
        };

        let claim_attempt = match rt.store.claim_outbox_item(item.txn_id) {
            Ok(Some(attempt)) => attempt,
            Ok(None) => continue,
            Err(err) => {
                warn!(txn_id = %item.txn_id, error = %err, "failed to claim outbox item");
                continue;
            }
        };

        let result =
            dispatch_outbox_item(rt, &mut item, claim_attempt, events, upload_cancel).await;
        match result {
            Ok((confirmed_id, confirmed_content)) => {
                if let Some(content) = confirmed_content {
                    let (reply_to, thread_root) = extract_item_relations(&item.payload);
                    let sender_seed = rt.actor_id.0.to_string();
                    let confirmed = TimelineItem {
                        id: confirmed_id,
                        matrix_event_id: rt.matrix.codec().format_event(confirmed_id),
                        room_id: item.room_id,
                        sender_id: rt.actor_id,
                        sender_name: None,
                        sender_avatar_mxc: None,
                        sender_avatar_monogram: compute_avatar_monogram(&sender_seed),
                        sender_avatar_color_index: compute_avatar_color_index(&sender_seed),
                        sender_is_virtual_contributor: false,
                        timestamp_ms: now_ms(),
                        content,
                        is_edited: false,
                        reply_to: reply_to.map(|target| alkemio_domain::ReplyPreview {
                            target_message_id: target,
                            sender_id: rt.actor_id,
                            sender_name: None,
                            snippet: String::new(),
                            quoted_excerpt: None,
                        }),
                        thread_root_id: thread_root,
                        thread_summary: None,
                        reactions: Vec::new(),
                        send_state: SendState::Sent,
                        local_echo_id: Some(item.local_echo_id),
                        server_ts_observed: false,
                    };
                    let completed = match rt.store.complete_outbox_with_confirmed(
                        item.txn_id,
                        claim_attempt,
                        item.local_echo_id,
                        &confirmed,
                    ) {
                        Ok(done) => done,
                        Err(err) => {
                            warn!(txn_id = %item.txn_id, error = %err, "failed to commit confirmed outbox promotion");
                            false
                        }
                    };
                    if completed && let OutboxPayload::Media { ref local_path, .. } = item.payload {
                        rt.store.remove_staged_outbox_media(local_path);
                    }
                } else if rt
                    .store
                    .complete_outbox_without_echo(item.txn_id, claim_attempt)
                    .unwrap_or(false)
                    && let OutboxPayload::Media { ref local_path, .. } = item.payload
                {
                    rt.store.remove_staged_outbox_media(local_path);
                }
            }
            Err(OutboxDispatchFailure::Cancelled) => {
                match rt
                    .store
                    .cancel_sending_upload_with_echo(item.txn_id, claim_attempt)
                {
                    Ok(Some(removed)) => {
                        if let OutboxPayload::Media { ref local_path, .. } = removed.payload {
                            rt.store.remove_staged_outbox_media(local_path);
                        }
                    }
                    Ok(None) => {}
                    Err(store_err) => {
                        warn!(
                            txn_id = %item.txn_id,
                            error = %store_err,
                            "failed to remove cancelled upload from outbox"
                        );
                    }
                }
            }
            Err(OutboxDispatchFailure::Error {
                error,
                idempotent_retryable,
            }) => {
                if idempotent_retryable
                    && let Some(delay_ms) = transient_outbox_retry_delay_ms(
                        &error,
                        retry_count as usize,
                        retry_backoffs_ms,
                    )
                {
                    let retry_at_ms = now_ms().saturating_add(delay_ms as i64);
                    info!(
                        txn_id = %item.txn_id,
                        retry = retry_count + 1,
                        max_retries = retry_backoffs_ms.len(),
                        delay_ms,
                        error = %error,
                        "transient outbox send error; scheduling non-blocking retry with same idempotent txn_id"
                    );
                    match rt.store.schedule_outbox_retry(
                        item.txn_id,
                        claim_attempt,
                        retry_at_ms,
                        &error.to_string(),
                    ) {
                        Ok(true) => {
                            blocked_rooms.insert(item.room_id);
                            earliest_future_retry_ms = Some(match earliest_future_retry_ms {
                                Some(cur) => cur.min(retry_at_ms),
                                None => retry_at_ms,
                            });
                            let _ = events.send_for_session(
                                rt.session_epoch,
                                CoreEvent::OutboxUpdated {
                                    room_id: item.room_id,
                                },
                            );
                            continue;
                        }
                        Ok(false) => continue,
                        Err(store_err) => {
                            warn!(
                                txn_id = %item.txn_id,
                                error = %store_err,
                                "failed to schedule outbox retry; marking failed"
                            );
                        }
                    }
                }

                warn!(txn_id = %item.txn_id, error = %error, "outbox send failed");
                if let Err(store_err) = rt.store.mark_outbox_failed_with_echo(
                    item.txn_id,
                    claim_attempt,
                    item.local_echo_id,
                    &error.to_string(),
                ) {
                    warn!(txn_id = %item.txn_id, error = %store_err, "failed to persist outbox failure");
                }
                let _ = events.send_for_session(
                    rt.session_epoch,
                    CoreEvent::Error {
                        message: user_facing_send_error(&error),
                    },
                );
            }
        }

        let _ = events.send_for_session(
            rt.session_epoch,
            CoreEvent::TimelineUpdated {
                room_id: item.room_id,
            },
        );
        let _ = events.send_for_session(
            rt.session_epoch,
            CoreEvent::OutboxUpdated {
                room_id: item.room_id,
            },
        );
    }

    earliest_future_retry_ms
}

fn user_facing_send_error(error: &DomainError) -> String {
    match error {
        DomainError::Network(_) => {
            "Couldn't send your message. Check your internet connection and try again.".into()
        }
        DomainError::Unavailable(_) => {
            "Couldn't send your message — Alkemio is temporarily unavailable. Try again in a moment."
                .into()
        }
        DomainError::RateLimited { .. } => {
            "You're sending messages too quickly. Wait a moment and try again.".into()
        }
        DomainError::Forbidden(_) => {
            "You don't have permission to send messages in this chat.".into()
        }
        DomainError::Unauthenticated(_) => {
            "Your session expired. Sign in again to continue.".into()
        }
        DomainError::SecondFactorRequired => {
            "Two-factor verification is required before sending messages.".into()
        }
        DomainError::NotFound(_) => "This chat is no longer available.".into(),
        DomainError::InvalidId(_)
        | DomainError::InvalidConfig(_)
        | DomainError::Storage(_)
        | DomainError::MemoPdfTooLarge
        | DomainError::Protocol(_) => "Couldn't send your message. Try again.".into(),
    }
}

async fn dispatch_outbox_item(
    rt: &ActiveRuntime,
    item: &mut OutboxItem,
    claim_attempt: u32,
    events: &CoreEventBus,
    mut upload_cancel: Option<(watch::Receiver<bool>, TransferCancelGuard)>,
) -> Result<(MessageId, Option<MessageContent>), OutboxDispatchFailure> {
    let retryable = |error: DomainError| OutboxDispatchFailure::Error {
        error,
        idempotent_retryable: true,
    };
    let non_retryable = |error: DomainError| OutboxDispatchFailure::Error {
        error,
        idempotent_retryable: false,
    };
    match &mut item.payload {
        OutboxPayload::Text {
            body,
            reply_to,
            thread_root,
        } => {
            let id = rt
                .matrix
                .send_text_with_txn(item.room_id, item.txn_id, body, *reply_to, *thread_root)
                .await
                .map_err(retryable)?;
            Ok((id, Some(MessageContent::Text(body.clone()))))
        }
        OutboxPayload::Edit {
            target_message_id,
            new_body,
        } => {
            let id = rt
                .matrix
                .edit_text_with_txn(item.room_id, item.txn_id, *target_message_id, new_body)
                .await
                .map_err(retryable)?;
            Ok((id, None))
        }
        OutboxPayload::Reaction {
            target_message_id,
            key,
        } => {
            let id = rt
                .matrix
                .send_reaction_with_txn(item.room_id, item.txn_id, *target_message_id, key)
                .await
                .map_err(retryable)?;
            Ok((id, None))
        }
        OutboxPayload::Redaction {
            target_message_id,
            reason,
        } => {
            let id = rt
                .matrix
                .redact_with_txn(
                    item.room_id,
                    item.txn_id,
                    *target_message_id,
                    reason.as_deref(),
                )
                .await
                .map_err(retryable)?;
            Ok((id, None))
        }
        OutboxPayload::Media {
            local_path,
            filename,
            mime_type,
            caption,
            is_voice_note,
            reply_to,
            thread_root,
            uploaded_mxc,
            uploaded_size,
        } => {
            let (mxc_uri, size) = match (uploaded_mxc.as_ref(), uploaded_size.as_ref()) {
                (Some(uri), Some(sz)) => {
                    drop(upload_cancel.take());
                    (uri.clone(), *sz)
                }
                _ => {
                    let transfer_id = item.local_echo_id.0.to_string();
                    let room_id = item.room_id;
                    let done_guard = ProgressDoneGuard::new(
                        events.clone(),
                        rt.session_epoch,
                        transfer_id.clone(),
                        Some(room_id),
                        None,
                        true,
                        None,
                    );
                    if let Some((ref cancel_rx, _)) = upload_cancel
                        && *cancel_rx.borrow()
                    {
                        return Err(OutboxDispatchFailure::Cancelled);
                    }
                    let bytes = tokio::fs::read(local_path.as_str()).await.map_err(|e| {
                        non_retryable(DomainError::Storage(format!(
                            "read upload file {local_path}: {e}"
                        )))
                    })?;
                    let sz = bytes.len() as u64;
                    done_guard.last_total.store(sz, Ordering::Relaxed);
                    let _ = events.send_for_session(
                        rt.session_epoch,
                        CoreEvent::MediaTransferProgress {
                            transfer_id: transfer_id.clone(),
                            room_id: Some(room_id),
                            mxc_uri: None,
                            is_upload: true,
                            bytes_transferred: 0,
                            total_bytes: Some(sz),
                            done: false,
                        },
                    );
                    if let Some((ref cancel_rx, _)) = upload_cancel
                        && *cancel_rx.borrow()
                    {
                        return Err(OutboxDispatchFailure::Cancelled);
                    }
                    let events_cb = events.clone();
                    let session_epoch_cb = rt.session_epoch;
                    let tid_cb = transfer_id.clone();
                    let last_bytes_cb = done_guard.last_bytes.clone();
                    let upload_fut = rt.matrix.upload_media_with_progress(
                        filename,
                        mime_type,
                        bytes,
                        Arc::new(move |sent, total| {
                            last_bytes_cb.store(sent, Ordering::Relaxed);
                            let _ = events_cb.send_for_session(
                                session_epoch_cb,
                                CoreEvent::MediaTransferProgress {
                                    transfer_id: tid_cb.clone(),
                                    room_id: Some(room_id),
                                    mxc_uri: None,
                                    is_upload: true,
                                    bytes_transferred: sent,
                                    total_bytes: Some(total),
                                    done: false,
                                },
                            );
                        }),
                    );
                    // `POST /_matrix/media/v3/upload` is NOT idempotent: never auto-retry
                    // upload failures (only the subsequent `txn_id`-protected send retries).
                    let uri = if let Some((ref mut cancel_rx, _)) = upload_cancel {
                        tokio::select! {
                            res = upload_fut => res.map_err(non_retryable)?,
                            _ = cancel_rx.wait_for(|&cancelled| cancelled) => {
                                return Err(OutboxDispatchFailure::Cancelled);
                            }
                        }
                    } else {
                        upload_fut.await.map_err(non_retryable)?
                    };
                    // Atomically verify under `active_transfers`'s mutex that no cancellation won
                    // the lock AND unregister all keys BEFORE persisting `uploaded_mxc` and
                    // entering the irreversible `PUT /send/{txn}` phase. This guarantees that
                    // `cancel_media_transfer` can NEVER return `Ok(true)` while the worker still
                    // proceeds to `PUT /send`.
                    if let Some((_, mut cancel_guard)) = upload_cancel.take()
                        && !cancel_guard.try_commit_irreversible()
                    {
                        return Err(OutboxDispatchFailure::Cancelled);
                    }
                    done_guard.finish(sz, Some(sz));

                    let persisted_payload = OutboxPayload::Media {
                        local_path: local_path.clone(),
                        filename: filename.clone(),
                        mime_type: mime_type.clone(),
                        caption: caption.clone(),
                        is_voice_note: *is_voice_note,
                        reply_to: *reply_to,
                        thread_root: *thread_root,
                        uploaded_mxc: Some(uri.clone()),
                        uploaded_size: Some(sz),
                    };
                    let persisted = rt
                        .store
                        .update_outbox_payload(item.txn_id, claim_attempt, &persisted_payload)
                        .map_err(non_retryable)?;
                    if !persisted {
                        return Err(non_retryable(DomainError::Forbidden(
                            "outbox claim lost before media send".into(),
                        )));
                    }
                    *uploaded_mxc = Some(uri.clone());
                    *uploaded_size = Some(sz);
                    (uri, sz)
                }
            };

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
            let id = rt
                .matrix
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
                .map_err(retryable)?;

            let confirmed_content =
                media_content_for_mime(mime_type, *is_voice_note, caption.clone(), attachment);
            Ok((id, Some(confirmed_content)))
        }
    }
}

fn media_content_for_mime(
    mime_type: &str,
    is_voice_note: bool,
    caption: Option<MessageBody>,
    media: MediaAttachment,
) -> MessageContent {
    if mime_type.starts_with("image/") {
        MessageContent::Image { caption, media }
    } else if mime_type.starts_with("video/") {
        MessageContent::Video { caption, media }
    } else if mime_type.starts_with("audio/") || is_voice_note {
        MessageContent::Audio {
            caption,
            media,
            is_voice_note,
        }
    } else {
        MessageContent::File { caption, media }
    }
}

fn extract_item_relations(payload: &OutboxPayload) -> (Option<MessageId>, Option<MessageId>) {
    match payload {
        OutboxPayload::Text {
            reply_to,
            thread_root,
            ..
        }
        | OutboxPayload::Media {
            reply_to,
            thread_root,
            ..
        } => (*reply_to, *thread_root),
        _ => (None, None),
    }
}

#[allow(clippy::too_many_arguments)]
async fn run_or_coalesce_matrix_logout(
    item: PendingMatrixLogout,
    http: reqwest::Client,
    data_dir: PathBuf,
    pending_matrix_logouts: Arc<Mutex<Vec<PendingMatrixLogout>>>,
    pending_push_unsubscribes: Arc<Mutex<PendingPushUnsubscribes>>,
    pending_unconfirmed_push_cleanups: Arc<Mutex<PendingUnconfirmedPushCleanups>>,
    ambiguous_revocation: Arc<AtomicBool>,
) -> DomainResult<()> {
    loop {
        match item.in_flight.try_claim() {
            ClaimOutcome::Claimed(guard) => {
                let still_queued = pending_matrix_logouts
                    .lock()
                    .await
                    .iter()
                    .any(|e| e.seq == item.seq);
                if !still_queued {
                    guard.finish(&Ok(()), true);
                    return Ok(());
                }
                let res = execute_pending_matrix_logout(
                    &item,
                    &http,
                    &data_dir,
                    &pending_matrix_logouts,
                    &pending_push_unsubscribes,
                    &pending_unconfirmed_push_cleanups,
                    &ambiguous_revocation,
                )
                .await;
                let terminal = matches!(res, Ok(()) | Err(DomainError::Unauthenticated(_)));
                guard.finish(&res, terminal);
                return res;
            }
            ClaimOutcome::Running(rx) => {
                if let Some(res) = wait_inflight_result(rx).await {
                    return res;
                }
                // Prior runner was cancelled before settling — loop to claim & execute!
            }
            ClaimOutcome::Done(res) => return res,
        }
    }
}

async fn execute_pending_matrix_logout(
    item: &PendingMatrixLogout,
    http: &reqwest::Client,
    data_dir: &std::path::Path,
    pending_matrix_logouts: &Mutex<Vec<PendingMatrixLogout>>,
    pending_push_unsubscribes: &Mutex<PendingPushUnsubscribes>,
    pending_unconfirmed_push_cleanups: &Mutex<PendingUnconfirmedPushCleanups>,
    ambiguous_revocation: &AtomicBool,
) -> DomainResult<()> {
    let Ok(codec) = MatrixIdCodec::new(&item.session.server_name) else {
        pending_matrix_logouts
            .lock()
            .await
            .retain(|e| e.seq != item.seq);
        return Ok(());
    };
    let cleanup_matrix = MatrixAdapter::from_validated(
        &item.session,
        data_dir,
        http.clone(),
        item.provider.clone(),
        codec,
    );
    for creds in &item.call_creds {
        if let Err(err) = cleanup_matrix.leave_call(creds).await {
            warn!(room = %creds.room_id.0, error = %err, "remote call leave during logout failed");
        }
    }
    match cleanup_matrix.logout().await {
        Ok(()) => {
            let final_session = item.provider.current_session().await;
            if let Ok(mut confirmed) = item.confirmed_session.lock() {
                *confirmed = final_session.clone();
            }
            pending_matrix_logouts
                .lock()
                .await
                .retain(|e| e.seq != item.seq);
            // Matrix `/logout` revoked the refresh grant while the current bearer remains valid
            // on `/graphql` until expiry (server-go#263 D7). Immediately switch all of this
            // logout's exact `seq` entries to `Static` so entering the 60s leeway never fails.
            if let Some(tok) = final_session.as_ref().map(|s| s.access_token.clone()) {
                if !item.queued_pushes.is_empty() {
                    let mut pending = pending_push_unsubscribes.lock().await;
                    for &(sub_key, push_seq) in &item.queued_pushes {
                        if let Some(slot) = pending.get_mut(&sub_key)
                            && slot.seq == push_seq
                        {
                            slot.tokens = PushCleanupTokens::Static(tok.clone());
                        }
                    }
                }
                if !item.queued_unconfirmed.is_empty() {
                    let mut pending_unconf = pending_unconfirmed_push_cleanups.lock().await;
                    for (ep_key, unconf_seq) in &item.queued_unconfirmed {
                        if let Some(slot) = pending_unconf.get_mut(ep_key)
                            && slot.seq == *unconf_seq
                        {
                            slot.tokens = PushCleanupTokens::Static(tok.clone());
                        }
                    }
                }
            }
            Ok(())
        }
        Err(err @ DomainError::Unauthenticated(_)) => {
            // Preserve the unconfirmed-revocation warning synchronously BEFORE removing the
            // entry so graceful `shutdown()` retries never silently treat an unconfirmed
            // Matrix revocation (e.g. spent single-use refresh token after 503) as clean!
            ambiguous_revocation.store(true, Ordering::Release);
            pending_matrix_logouts
                .lock()
                .await
                .retain(|e| e.seq != item.seq);
            warn!(error = %err, "remote Matrix logout returned Unauthenticated; revocation unconfirmed");
            Err(err)
        }
        Err(err) => {
            warn!(error = %err, "remote Matrix logout failed; retained for retry");
            Err(err)
        }
    }
}

enum PushCleanupExec {
    Finished(DomainResult<()>),
    Deferred {
        resolved: (String, bool, Option<DomainError>),
        start_attempt: usize,
    },
}

#[allow(clippy::too_many_arguments)]
async fn run_or_coalesce_push_unsubscribe(
    sub_key: PushSubKey,
    item_seq: u64,
    endpoint: String,
    initial_tokens: PushCleanupTokens,
    in_flight: Arc<InFlightSlot>,
    defer_for_session: Option<Uuid>,
    http: reqwest::Client,
    graphql_url: Url,
    push_locks: Arc<PushLocks>,
    active_push_subscriptions: Arc<RwLock<ActivePushSubscriptions>>,
    active_unconfirmed_endpoints: Arc<RwLock<HashMap<PushUnconfirmedKey, UnconfirmedPushSpec>>>,
    pending_push_unsubscribes: Arc<Mutex<PendingPushUnsubscribes>>,
    completed_orphan_unsubscribes: Arc<Mutex<HashSet<PushSubKey>>>,
) -> DomainResult<()> {
    let lock_state = push_lock_for(&push_locks, sub_key.0, &endpoint);
    loop {
        match in_flight.try_claim() {
            ClaimOutcome::Claimed(guard) => {
                let latest_tokens = {
                    let pending = pending_push_unsubscribes.lock().await;
                    match pending.get(&sub_key) {
                        Some(entry) if entry.seq == item_seq => entry.tokens.clone(),
                        _ => {
                            guard.finish(&Ok(()), true);
                            return Ok(());
                        }
                    }
                };
                let _ = &initial_tokens;
                let resolved = match resolve_push_cleanup_tokens(&latest_tokens).await {
                    Ok(ok) => ok,
                    Err(err) => {
                        warn!(
                            actor = %sub_key.0.0,
                            sub_id = %sub_key.1,
                            error = %err,
                            "remote push unsubscribe token resolution failed; retained for retry"
                        );
                        guard.finish(&Err(err.clone()), false);
                        return Err(err);
                    }
                };
                // Decide foreground vs background strictly AT EVERY LOCK ACQUISITION (attempt 0
                // AND attempt 1 after a 401 refresh): if a newer session holds `(actor, endpoint)`
                // lock for a push registration, hand the claimed `InFlightGuard` off to a
                // background task and return `Ok(())` immediately to the targeted logout retry.
                match execute_pending_push_unsubscribe_resolved(
                    sub_key,
                    item_seq,
                    &endpoint,
                    &latest_tokens,
                    resolved,
                    &http,
                    &graphql_url,
                    &lock_state,
                    &active_push_subscriptions,
                    &active_unconfirmed_endpoints,
                    &pending_push_unsubscribes,
                    &completed_orphan_unsubscribes,
                    defer_for_session,
                    0,
                )
                .await
                {
                    PushCleanupExec::Finished(res) => {
                        guard.finish(&res, res.is_ok());
                        return res;
                    }
                    PushCleanupExec::Deferred {
                        resolved,
                        start_attempt,
                    } => {
                        tokio::spawn(async move {
                            let res = match execute_pending_push_unsubscribe_resolved(
                                sub_key,
                                item_seq,
                                &endpoint,
                                &latest_tokens,
                                resolved,
                                &http,
                                &graphql_url,
                                &lock_state,
                                &active_push_subscriptions,
                                &active_unconfirmed_endpoints,
                                &pending_push_unsubscribes,
                                &completed_orphan_unsubscribes,
                                None,
                                start_attempt,
                            )
                            .await
                            {
                                PushCleanupExec::Finished(res) => res,
                                PushCleanupExec::Deferred { .. } => {
                                    unreachable!("defer_for_session=None never defers")
                                }
                            };
                            guard.finish(&res, res.is_ok());
                        });
                        return Ok(());
                    }
                }
            }
            ClaimOutcome::Running(rx) => {
                if let Some(sid) = defer_for_session {
                    loop {
                        let notified = lock_state.owner_changed.notified();
                        if lock_state.is_owned_by_other_session(sid) {
                            return Ok(());
                        }
                        tokio::select! {
                            res = wait_inflight_result(rx.clone()) => {
                                if let Some(res) = res {
                                    return res;
                                }
                                break;
                            }
                            _ = notified => continue,
                        }
                    }
                } else if let Some(res) = wait_inflight_result(rx).await {
                    return res;
                }
            }
            ClaimOutcome::Done(res) => return res,
        }
    }
}

async fn resolve_push_cleanup_tokens(
    tokens: &PushCleanupTokens,
) -> DomainResult<(String, bool, Option<DomainError>)> {
    match tokens {
        PushCleanupTokens::Static(tok) => Ok((tok.clone(), false, None)),
        PushCleanupTokens::Logout(provider) => {
            if let Some(usable) = provider.usable_existing_access_token().await {
                Ok((usable, true, None))
            } else {
                match provider.access_token().await {
                    Ok(tok) => Ok((tok, true, None)),
                    Err(err) => {
                        if let Some(existing) = provider.current_access_token().await {
                            Ok((existing, false, Some(err)))
                        } else {
                            Err(err)
                        }
                    }
                }
            }
        }
    }
}

#[allow(clippy::too_many_arguments)]
async fn execute_pending_push_unsubscribe(
    sub_key: PushSubKey,
    item_seq: u64,
    endpoint: &str,
    tokens: &PushCleanupTokens,
    http: &reqwest::Client,
    graphql_url: &Url,
    push_locks: &PushLocks,
    active_push_subscriptions: &RwLock<ActivePushSubscriptions>,
    active_unconfirmed_endpoints: &RwLock<HashMap<PushUnconfirmedKey, UnconfirmedPushSpec>>,
    pending_push_unsubscribes: &Mutex<PendingPushUnsubscribes>,
    completed_orphan_unsubscribes: &Mutex<HashSet<PushSubKey>>,
) -> DomainResult<()> {
    let resolved = match resolve_push_cleanup_tokens(tokens).await {
        Ok(ok) => ok,
        Err(err) => {
            warn!(
                actor = %sub_key.0.0,
                sub_id = %sub_key.1,
                error = %err,
                "remote push unsubscribe token resolution failed; retained for retry"
            );
            return Err(err);
        }
    };
    let lock_state = push_lock_for(push_locks, sub_key.0, endpoint);
    match execute_pending_push_unsubscribe_resolved(
        sub_key,
        item_seq,
        endpoint,
        tokens,
        resolved,
        http,
        graphql_url,
        &lock_state,
        active_push_subscriptions,
        active_unconfirmed_endpoints,
        pending_push_unsubscribes,
        completed_orphan_unsubscribes,
        None,
        0,
    )
    .await
    {
        PushCleanupExec::Finished(res) => res,
        PushCleanupExec::Deferred { .. } => unreachable!("defer_for_session=None never defers"),
    }
}

#[allow(clippy::too_many_arguments)]
async fn execute_pending_push_unsubscribe_resolved(
    sub_key: PushSubKey,
    item_seq: u64,
    endpoint: &str,
    tokens: &PushCleanupTokens,
    resolved: (String, bool, Option<DomainError>),
    http: &reqwest::Client,
    graphql_url: &Url,
    lock_state: &Arc<PushEndpointLockState>,
    active_push_subscriptions: &RwLock<ActivePushSubscriptions>,
    active_unconfirmed_endpoints: &RwLock<HashMap<PushUnconfirmedKey, UnconfirmedPushSpec>>,
    pending_push_unsubscribes: &Mutex<PendingPushUnsubscribes>,
    completed_orphan_unsubscribes: &Mutex<HashSet<PushSubKey>>,
    defer_for_session: Option<Uuid>,
    start_attempt: usize,
) -> PushCleanupExec {
    let (mut bearer, can_refresh_on_401, fallback_refresh_err) = resolved;
    let sub_id_str = sub_key.1.to_string();

    for attempt in start_attempt..2 {
        let outcome = {
            let Some(_push_guard) = lock_state.try_lock_for_cleanup(defer_for_session).await else {
                return PushCleanupExec::Deferred {
                    resolved: (bearer, can_refresh_on_401, fallback_refresh_err),
                    start_attempt: attempt,
                };
            };
            let (should_run, active_unconfirmed_tags) = {
                let active_subs = active_push_subscriptions.read().await;
                let mut pending = pending_push_unsubscribes.lock().await;
                let mut completed = completed_orphan_unsubscribes.lock().await;
                let active_unconf = active_unconfirmed_endpoints.read().await;
                if completed.remove(&sub_key) || active_subs.contains_key(&sub_key) {
                    if pending.get(&sub_key).is_some_and(|e| e.seq == item_seq) {
                        pending.remove(&sub_key);
                    }
                    (false, Vec::new())
                } else if pending.get(&sub_key).is_some_and(|e| e.seq == item_seq) {
                    let tags: Vec<String> = active_unconf
                        .iter()
                        .filter(|((actor, _), spec)| {
                            *actor == sub_key.0 && spec.endpoint == endpoint
                        })
                        .map(|(_, spec)| spec.reg_tag.clone())
                        .collect();
                    (true, tags)
                } else {
                    (false, Vec::new())
                }
            };
            if !should_run {
                return PushCleanupExec::Finished(Ok(()));
            }
            let cleanup_gql = AlkemioGraphqlClient::new(
                http.clone(),
                graphql_url.clone(),
                Arc::new(StaticTokenProvider::new(bearer.clone())),
            );
            // If an active session recorded a lost-response (unconfirmed) registration on the
            // same `(actor, endpoint)`, resolve it via read-only `viewer.pushSubscriptions`
            // matching its `[alkemio-reg:<uuid>]` tag BEFORE deleting `sub_key.1` (`server-go`
            // reuses `sub_key.1` on endpoint re-registration, `push.sql:16`).
            // Reserve `NotFound` success strictly for `unsubscribe_push` itself so a `NotFound`
            // error from `list_push_subscriptions` is treated as a retryable failure and never
            // marks the still-queued unsubscribe complete.
            let superseded_by_unconfirmed = if !active_unconfirmed_tags.is_empty() {
                match cleanup_gql.list_push_subscriptions().await {
                    Ok(subs) => Ok(subs.into_iter().any(|sub| {
                        sub.id == sub_id_str
                            && sub.user_agent.as_deref().is_some_and(|ua| {
                                active_unconfirmed_tags.iter().any(|tag| ua.contains(tag))
                            })
                    })),
                    Err(err) => Err(err),
                }
            } else {
                Ok(false)
            };
            match superseded_by_unconfirmed {
                Ok(true) => {
                    let mut pending = pending_push_unsubscribes.lock().await;
                    if pending.get(&sub_key).is_some_and(|e| e.seq == item_seq) {
                        pending.remove(&sub_key);
                    }
                    Ok(())
                }
                Ok(false) => match cleanup_gql.unsubscribe_push(sub_key.1).await {
                    Ok(_) | Err(DomainError::NotFound(_)) => {
                        let mut pending = pending_push_unsubscribes.lock().await;
                        if pending.get(&sub_key).is_some_and(|e| e.seq == item_seq) {
                            pending.remove(&sub_key);
                        }
                        Ok(())
                    }
                    Err(err) => Err(err),
                },
                Err(err) => Err(err),
            }
        };
        match outcome {
            Ok(()) => return PushCleanupExec::Finished(Ok(())),
            Err(DomainError::Unauthenticated(_)) if attempt == 0 && can_refresh_on_401 => {
                if let PushCleanupTokens::Logout(provider) = tokens {
                    match provider.refresh_rejected(&bearer).await {
                        Ok(next_tok) => bearer = next_tok,
                        Err(err) => {
                            warn!(
                                actor = %sub_key.0.0,
                                sub_id = %sub_key.1,
                                error = %err,
                                "remote push unsubscribe 401 refresh failed; retained for retry"
                            );
                            return PushCleanupExec::Finished(Err(err));
                        }
                    }
                } else {
                    return PushCleanupExec::Finished(Err(DomainError::Unauthenticated(
                        "static token rejected".into(),
                    )));
                }
            }
            Err(DomainError::Unauthenticated(_)) if fallback_refresh_err.is_some() => {
                let err = fallback_refresh_err.unwrap();
                warn!(
                    actor = %sub_key.0.0,
                    sub_id = %sub_key.1,
                    error = %err,
                    "remote push unsubscribe fallback bearer rejected; retained for retry"
                );
                return PushCleanupExec::Finished(Err(err));
            }
            Err(err) => {
                warn!(
                    actor = %sub_key.0.0,
                    sub_id = %sub_key.1,
                    error = %err,
                    "remote push unsubscribe failed; retained for retry"
                );
                return PushCleanupExec::Finished(Err(err));
            }
        }
    }
    PushCleanupExec::Finished(Ok(()))
}

#[allow(clippy::too_many_arguments)]
async fn run_or_coalesce_unconfirmed_push_cleanup(
    unconf_key: PushUnconfirmedKey,
    item_seq: u64,
    spec: UnconfirmedPushSpec,
    initial_tokens: PushCleanupTokens,
    in_flight: Arc<InFlightSlot>,
    defer_for_session: Option<Uuid>,
    http: reqwest::Client,
    graphql_url: Url,
    push_locks: Arc<PushLocks>,
    active_push_subscriptions: Arc<RwLock<ActivePushSubscriptions>>,
    pending_unconfirmed_push_cleanups: Arc<Mutex<PendingUnconfirmedPushCleanups>>,
) -> DomainResult<()> {
    let lock_state = push_lock_for(&push_locks, unconf_key.0, &spec.endpoint);
    loop {
        match in_flight.try_claim() {
            ClaimOutcome::Claimed(guard) => {
                let latest_tokens = {
                    let pending = pending_unconfirmed_push_cleanups.lock().await;
                    match pending.get(&unconf_key) {
                        Some(entry) if entry.seq == item_seq => entry.tokens.clone(),
                        _ => {
                            guard.finish(&Ok(()), true);
                            return Ok(());
                        }
                    }
                };
                let _ = &initial_tokens;
                let resolved = match resolve_push_cleanup_tokens(&latest_tokens).await {
                    Ok(ok) => ok,
                    Err(err) => {
                        guard.finish(&Err(err.clone()), false);
                        return Err(err);
                    }
                };
                match execute_pending_unconfirmed_push_cleanup_resolved(
                    unconf_key,
                    item_seq,
                    &spec,
                    &latest_tokens,
                    resolved,
                    &http,
                    &graphql_url,
                    &lock_state,
                    &active_push_subscriptions,
                    &pending_unconfirmed_push_cleanups,
                    defer_for_session,
                    0,
                )
                .await
                {
                    PushCleanupExec::Finished(res) => {
                        guard.finish(&res, res.is_ok());
                        return res;
                    }
                    PushCleanupExec::Deferred {
                        resolved,
                        start_attempt,
                    } => {
                        tokio::spawn(async move {
                            let res = match execute_pending_unconfirmed_push_cleanup_resolved(
                                unconf_key,
                                item_seq,
                                &spec,
                                &latest_tokens,
                                resolved,
                                &http,
                                &graphql_url,
                                &lock_state,
                                &active_push_subscriptions,
                                &pending_unconfirmed_push_cleanups,
                                None,
                                start_attempt,
                            )
                            .await
                            {
                                PushCleanupExec::Finished(res) => res,
                                PushCleanupExec::Deferred { .. } => {
                                    unreachable!("defer_for_session=None never defers")
                                }
                            };
                            guard.finish(&res, res.is_ok());
                        });
                        return Ok(());
                    }
                }
            }
            ClaimOutcome::Running(rx) => {
                if let Some(sid) = defer_for_session {
                    loop {
                        let notified = lock_state.owner_changed.notified();
                        if lock_state.is_owned_by_other_session(sid) {
                            return Ok(());
                        }
                        tokio::select! {
                            res = wait_inflight_result(rx.clone()) => {
                                if let Some(res) = res {
                                    return res;
                                }
                                break;
                            }
                            _ = notified => continue,
                        }
                    }
                } else if let Some(res) = wait_inflight_result(rx).await {
                    return res;
                }
            }
            ClaimOutcome::Done(res) => return res,
        }
    }
}

/// Resolves an ambiguous/lost-response `subscribePush` commit strictly via READ-ONLY
/// `viewer.pushSubscriptions` matching this registration attempt's unique `reg_tag`
/// (`[alkemio-reg:<uuid>]`), then calls actor-scoped `unsubscribePush(id)` ONLY for rows still
/// owned by this actor with that exact tag. NEVER calls `subscribePush` (zero device-cap
/// eviction, zero cross-account overwrite, and never suppressed by another account's failure).
/// Verifies an ambiguous (lost-response) `subscribePush` registration using strictly read-only
/// `viewer.pushSubscriptions` matching `[alkemio-reg:<uuid>]` in `userAgent`, then calls
/// `unsubscribePush(id)` if a matching non-active row exists.
///
/// Clears the pending record when no matching row is found so genuine pre-commit transport errors
/// never wedge `logout()`. Residual server-side races (late commit after proxy disconnect, or
/// same-actor multi-instance re-registration between lookup and `unsubscribePush(id)`) cannot be
/// closed without server-side device-bound revocation / CAS delete — see ADR-0006 and
/// `alkem-io/server-go#270`.
#[allow(clippy::too_many_arguments)]
async fn execute_pending_unconfirmed_push_cleanup(
    unconf_key: PushUnconfirmedKey,
    item_seq: u64,
    spec: &UnconfirmedPushSpec,
    tokens: &PushCleanupTokens,
    http: &reqwest::Client,
    graphql_url: &Url,
    push_locks: &PushLocks,
    active_push_subscriptions: &RwLock<ActivePushSubscriptions>,
    pending_unconfirmed_push_cleanups: &Mutex<PendingUnconfirmedPushCleanups>,
) -> DomainResult<()> {
    let resolved = resolve_push_cleanup_tokens(tokens).await?;
    let lock_state = push_lock_for(push_locks, unconf_key.0, &spec.endpoint);
    match execute_pending_unconfirmed_push_cleanup_resolved(
        unconf_key,
        item_seq,
        spec,
        tokens,
        resolved,
        http,
        graphql_url,
        &lock_state,
        active_push_subscriptions,
        pending_unconfirmed_push_cleanups,
        None,
        0,
    )
    .await
    {
        PushCleanupExec::Finished(res) => res,
        PushCleanupExec::Deferred { .. } => unreachable!("defer_for_session=None never defers"),
    }
}

#[allow(clippy::too_many_arguments)]
async fn execute_pending_unconfirmed_push_cleanup_resolved(
    unconf_key: PushUnconfirmedKey,
    item_seq: u64,
    spec: &UnconfirmedPushSpec,
    tokens: &PushCleanupTokens,
    resolved: (String, bool, Option<DomainError>),
    http: &reqwest::Client,
    graphql_url: &Url,
    lock_state: &Arc<PushEndpointLockState>,
    active_push_subscriptions: &RwLock<ActivePushSubscriptions>,
    pending_unconfirmed_push_cleanups: &Mutex<PendingUnconfirmedPushCleanups>,
    defer_for_session: Option<Uuid>,
    start_attempt: usize,
) -> PushCleanupExec {
    let (mut bearer, can_refresh_on_401, fallback_refresh_err) = resolved;

    for attempt in start_attempt..2 {
        let outcome = {
            let Some(_actor_guard) = lock_state.try_lock_for_cleanup(defer_for_session).await
            else {
                return PushCleanupExec::Deferred {
                    resolved: (bearer, can_refresh_on_401, fallback_refresh_err),
                    start_attempt: attempt,
                };
            };
            let still_pending = pending_unconfirmed_push_cleanups
                .lock()
                .await
                .get(&unconf_key)
                .is_some_and(|e| e.seq == item_seq);
            if !still_pending {
                return PushCleanupExec::Finished(Ok(()));
            }
            let cleanup_gql = AlkemioGraphqlClient::new(
                http.clone(),
                graphql_url.clone(),
                Arc::new(StaticTokenProvider::new(bearer.clone())),
            );
            let res: DomainResult<()> = match cleanup_gql.list_push_subscriptions().await {
                Ok(subs) => {
                    let mut delete_res = Ok(());
                    for sub in subs {
                        if sub
                            .user_agent
                            .as_deref()
                            .is_some_and(|ua| ua.contains(&spec.reg_tag))
                            && let Ok(uuid) = Uuid::parse_str(&sub.id)
                        {
                            let sub_key = (unconf_key.0, uuid);
                            if !active_push_subscriptions
                                .read()
                                .await
                                .contains_key(&sub_key)
                            {
                                match cleanup_gql.unsubscribe_push(uuid).await {
                                    Ok(_) | Err(DomainError::NotFound(_)) => {}
                                    Err(err) => {
                                        delete_res = Err(err);
                                        break;
                                    }
                                }
                            }
                        }
                    }
                    delete_res
                }
                Err(err) => Err(err),
            };
            if res.is_ok() {
                let mut pending = pending_unconfirmed_push_cleanups.lock().await;
                if pending.get(&unconf_key).is_some_and(|e| e.seq == item_seq) {
                    pending.remove(&unconf_key);
                }
            }
            res
        };
        match outcome {
            Ok(()) => return PushCleanupExec::Finished(Ok(())),
            Err(DomainError::Unauthenticated(_)) if attempt == 0 && can_refresh_on_401 => {
                if let PushCleanupTokens::Logout(provider) = tokens {
                    match provider.refresh_rejected(&bearer).await {
                        Ok(next_tok) => bearer = next_tok,
                        Err(err) => return PushCleanupExec::Finished(Err(err)),
                    }
                } else {
                    return PushCleanupExec::Finished(Err(DomainError::Unauthenticated(
                        "static token rejected".into(),
                    )));
                }
            }
            Err(DomainError::Unauthenticated(_)) if fallback_refresh_err.is_some() => {
                return PushCleanupExec::Finished(Err(fallback_refresh_err.unwrap()));
            }
            Err(err) => return PushCleanupExec::Finished(Err(err)),
        }
    }
    PushCleanupExec::Finished(Ok(()))
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

/// Returns `true` iff `room.active_call_memberships` contains a SINGLE active
/// `org.matrix.msc3401.call.member` record belonging to `call.caller_id` that matches:
/// 1. `m.actor_id == call.caller_id`
/// 2. When `call.member_event_id` is `Some(ref member_ev)`: `m.event_id == Some(member_ev)`
/// 3. When `!call.call_id.is_empty()`: `m.call_id == call.call_id`
pub fn is_incoming_call_active_in_room(call: &IncomingCall, room: &RoomSummary) -> bool {
    room.active_call_memberships.iter().any(|m| {
        if m.actor_id != call.caller_id {
            return false;
        }
        if let Some(ref member_ev) = call.member_event_id
            && m.event_id.as_deref() != Some(member_ev.as_str())
        {
            return false;
        }
        if !call.call_id.is_empty() && m.call_id != call.call_id {
            return false;
        }
        true
    })
}

fn now_secs() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

fn format_outgoing_body_html(
    rt: &ActiveRuntime,
    body: &MessageBody,
    mention_spans: &[MentionSpan],
    preserved_links: &[PreservedLinkSpan],
) -> Option<String> {
    if mention_spans.is_empty() && preserved_links.is_empty() {
        return format_message_markdown(&body.plain);
    }
    let mentioned: HashSet<ActorId> = body.mentions.user_ids.iter().copied().collect();
    let codec = rt.matrix.codec();
    let mut targets: Vec<MentionRangeTarget> = mention_spans
        .iter()
        .filter(|span| mentioned.contains(&span.actor_id))
        .map(|span| MentionRangeTarget {
            start_byte: span.start_byte,
            end_byte: span.end_byte,
            matrix_to_url: format!("https://matrix.to/#/{}", codec.format_user(span.actor_id)),
        })
        .collect();
    for link in preserved_links {
        let trimmed = link.url.trim();
        if !trimmed.is_empty() {
            targets.push(MentionRangeTarget {
                start_byte: link.start_byte,
                end_byte: link.end_byte,
                matrix_to_url: trimmed.to_string(),
            });
        }
    }
    if targets.is_empty() {
        return format_message_markdown(&body.plain);
    }
    format_message_markdown_with_mention_ranges(&body.plain, &targets)
}

fn is_duplicate_direct_room_error(message: &str) -> bool {
    message
        .to_ascii_lowercase()
        .contains("direct conversation already exists")
}

#[derive(Debug, Default, PartialEq, Eq)]
struct NotificationPayloadRefs {
    rooms: Vec<RoomId>,
    actors: Vec<Uuid>,
    documents: Vec<Uuid>,
    posts: Vec<Uuid>,
    spaces: Vec<Uuid>,
    messages: Vec<MessageId>,
    requests: Vec<Uuid>,
    other_targets: Vec<Uuid>,
}

impl NotificationPayloadRefs {
    /// Deterministic entity target order: direct documents -> posts -> spaces -> other targets.
    fn entity_target_ids(&self) -> impl Iterator<Item = Uuid> + '_ {
        self.documents
            .iter()
            .chain(self.posts.iter())
            .chain(self.spaces.iter())
            .chain(self.other_targets.iter())
            .copied()
    }

    /// GraphQL `Node` / `readMeta` resolvable UUIDs (excludes Matrix rooms and non-Node
    /// `messages` / `requests` refs).
    fn resolvable_ref_ids(&self) -> impl Iterator<Item = Uuid> + '_ {
        self.actors.iter().copied().chain(self.entity_target_ids())
    }
}

fn extract_notification_payload_refs(payload: &serde_json::Value) -> NotificationPayloadRefs {
    let mut out = NotificationPayloadRefs::default();
    let Some(refs) = payload.get("refs").and_then(|v| v.as_object()) else {
        return out;
    };
    for (role, val) in refs {
        let mut parsed_ids = Vec::new();
        if let Some(arr) = val.as_array() {
            for item in arr {
                if let Some(id) = item.as_str().and_then(|s| Uuid::parse_str(s.trim()).ok()) {
                    parsed_ids.push(id);
                }
            }
        } else if let Some(id) = val.as_str().and_then(|s| Uuid::parse_str(s.trim()).ok()) {
            parsed_ids.push(id);
        }
        let role_lower = role.to_ascii_lowercase();
        match role_lower.as_str() {
            "rooms" | "room" | "conversations" | "conversation" => {
                for id in parsed_ids {
                    out.rooms.push(RoomId(id));
                }
            }
            "actors" | "actor" | "senders" | "sender" | "authors" | "author" | "users" | "user" => {
                out.actors.extend(parsed_ids);
            }
            "documents" | "document" => {
                out.documents.extend(parsed_ids);
            }
            "posts" | "post" => {
                out.posts.extend(parsed_ids);
            }
            "spaces" | "space" => {
                out.spaces.extend(parsed_ids);
            }
            // Non-Node carrier UUIDs on server-go: preserve on NotificationPayloadRefs for direct
            // deep-linking (`/context/{eventId}` and inline invitation response) while keeping
            // them out of `resolvable_ref_ids()` to avoid noisy partial GraphQL errors.
            "messages" | "message" => {
                for id in parsed_ids {
                    out.messages.push(MessageId(id));
                }
            }
            "requests" | "request" => {
                out.requests.extend(parsed_ids);
            }
            _ => {
                out.other_targets.extend(parsed_ids);
            }
        }
    }
    out
}

fn assemble_alkemio_notification_item(
    node: alkemio_graphql::RawNotificationNode,
    refs: NotificationPayloadRefs,
    resolved: &HashMap<Uuid, alkemio_graphql::ResolvedNotificationRef>,
    pending_invitations: &HashMap<Uuid, alkemio_domain::InvitationAction>,
    homeserver_url: &Url,
) -> AlkemioNotificationItem {
    let is_read = node.state != "UNREAD";
    let actor_id = refs.actors.first().copied();
    let actor_name = actor_id
        .and_then(|id| resolved.get(&id))
        .and_then(|r| r.display_name.clone());
    let target_meta = refs
        .entity_target_ids()
        .find_map(|id| resolved.get(&id))
        .or_else(|| actor_id.and_then(|id| resolved.get(&id)));
    let target_name = target_meta.and_then(|r| r.display_name.clone());

    let document_target = refs
        .documents
        .iter()
        .chain(refs.posts.iter())
        .chain(refs.other_targets.iter())
        .find_map(|id| {
            let resolved_ref = resolved.get(id)?;
            let doc = resolved_ref.document.as_ref()?;
            let title = doc
                .title
                .clone()
                .or_else(|| resolved_ref.display_name.clone())
                .unwrap_or_else(|| doc.kind.default_title().to_string());
            let url = doc
                .url
                .as_deref()
                .or(resolved_ref.url.as_deref())
                .and_then(|raw| resolve_notification_browser_url(raw, homeserver_url));
            Some(NotificationDocumentTarget {
                id: doc.id,
                kind: doc.kind,
                title,
                url,
                discussion_room_id: doc.discussion_room_id,
            })
        });

    let browser_url = refs
        .entity_target_ids()
        .chain(refs.actors.iter().copied())
        .find_map(|id| resolved.get(&id).and_then(|r| r.url.as_deref()))
        .and_then(|raw_url| resolve_notification_browser_url(raw_url, homeserver_url))
        .or_else(|| document_target.as_ref().and_then(|d| d.url.clone()));

    let title = build_notification_title(&node.kind, actor_name.as_deref(), target_name.as_deref());
    let body = build_notification_body(
        node.message_text.as_deref(),
        node.message_media_kind.as_deref(),
        target_name.as_deref(),
    );
    let monogram_seed = actor_name
        .as_deref()
        .or(target_name.as_deref())
        .unwrap_or(&title);
    let actor_avatar_monogram = compute_avatar_monogram(monogram_seed);
    let color_seed = actor_id
        .or_else(|| refs.entity_target_ids().next())
        .unwrap_or(node.id);
    let created_at_ms = parse_rfc3339_ms(&node.created_at).unwrap_or(0);

    let target_message_id = refs.messages.first().copied();
    let target_space_id = refs.spaces.first().copied();
    let target_space_name = target_space_id
        .and_then(|id| resolved.get(&id))
        .and_then(|r| r.display_name.clone())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    let target_post_id = refs.posts.first().copied();
    let target_request_id = refs.requests.first().copied();
    let invitation_action = target_request_id
        .and_then(|rid| pending_invitations.get(&rid).cloned())
        .map(|mut act| {
            if act.space_id.is_none() {
                act.space_id = target_space_id;
            }
            act
        });

    let mut item = AlkemioNotificationItem {
        id: node.id,
        category: node.category,
        kind: node.kind,
        title,
        body,
        actor_name,
        actor_avatar_mxc: None,
        actor_avatar_monogram,
        actor_avatar_color_index: compute_avatar_color_index(&color_seed.to_string()),
        is_read,
        created_at_ms,
        browser_url,
        document_target,
        referenced_room_ids: refs.rooms,
        target_message_id,
        target_space_id,
        target_space_name,
        target_post_id,
        target_request_id,
        invitation_action,
        briefing_section: alkemio_domain::ActivityBriefingSection::Earlier,
    };
    let empty_set = HashSet::new();
    item.briefing_section = alkemio_domain::classify_activity_briefing_section(
        &item, &empty_set, &empty_set, &empty_set,
    );
    item
}

fn resolve_notification_browser_url(raw_url: &str, homeserver_url: &Url) -> Option<String> {
    alkemio_domain::resolve_same_origin_url(raw_url, homeserver_url.as_str())
}

fn build_notification_title(
    kind: &str,
    actor_name: Option<&str>,
    target_name: Option<&str>,
) -> String {
    let human_kind = kind.replace(['_', '.'], " ").trim().to_string();
    match (actor_name, target_name) {
        (Some(actor), Some(target)) if actor != target => format!("{actor} · {target}"),
        (Some(actor), _) => actor.to_string(),
        (None, Some(target)) => target.to_string(),
        (None, None) => {
            if human_kind.is_empty() {
                "Alkemio notification".to_string()
            } else {
                let mut chars = human_kind.chars();
                match chars.next() {
                    Some(first) => format!("{}{}", first.to_uppercase(), chars.as_str()),
                    None => "Alkemio notification".to_string(),
                }
            }
        }
    }
}

/// Converts Markdown links (`[label](https://...)`, `[label](http://...)`, `[label](/...)`)
/// and inline Markdown images (`![alt](...)`) in Alkemio platform notification previews into
/// plain human-readable text (`@Anthony van der Kroft`, `Space Alpha`, etc.) in O(N) time.
fn humanize_notification_markdown(input: &str) -> String {
    let bytes = input.as_bytes();
    let len = bytes.len();
    let mut out = String::with_capacity(len);
    let mut i = 0;

    while i < len {
        let is_image = bytes[i] == b'!' && i + 1 < len && bytes[i + 1] == b'[';
        let bracket_start = if is_image { i + 1 } else { i };

        if bytes[bracket_start] == b'[' {
            // Find matching `]` without crossing another `[` or newline.
            let mut j = bracket_start + 1;
            let mut found_close = None;
            while j < len {
                match bytes[j] {
                    b']' => {
                        found_close = Some(j);
                        break;
                    }
                    b'[' | b'\n' | b'\r' => break,
                    _ => j += 1,
                }
            }

            if let Some(close_bracket) = found_close
                && close_bracket + 1 < len
                && bytes[close_bracket + 1] == b'('
            {
                // Find matching `)` supporting balanced parentheses inside URLs.
                let url_start = close_bracket + 2;
                let mut k = url_start;
                let mut depth = 1usize;
                let mut found_paren = None;
                while k < len {
                    match bytes[k] {
                        b'(' => depth += 1,
                        b')' => {
                            depth -= 1;
                            if depth == 0 {
                                found_paren = Some(k);
                                break;
                            }
                        }
                        b'\n' | b'\r' => break,
                        _ => {}
                    }
                    k += 1;
                }

                if let Some(close_paren) = found_paren {
                    let label = &input[bracket_start + 1..close_bracket];
                    let raw_url = input[url_start..close_paren].trim();
                    let is_url = (raw_url.starts_with("https://")
                        || raw_url.starts_with("http://")
                        || raw_url.starts_with('/'))
                        && !raw_url.chars().any(char::is_whitespace);
                    if is_url {
                        let trimmed_label = label.trim();
                        if !trimmed_label.is_empty() {
                            out.push_str(trimmed_label);
                            i = close_paren + 1;
                            continue;
                        } else if is_image {
                            out.push_str("Image");
                            i = close_paren + 1;
                            continue;
                        }
                    }
                }
            }
        }

        let ch = input[i..].chars().next().unwrap();
        out.push(ch);
        i += ch.len_utf8();
    }

    out
}

fn build_notification_body(
    message_text: Option<&str>,
    message_media_kind: Option<&str>,
    target_name: Option<&str>,
) -> String {
    if let Some(text) = message_text.map(str::trim).filter(|s| !s.is_empty()) {
        let humanized = humanize_notification_markdown(text);
        let trimmed = humanized.trim();
        if !trimmed.is_empty() {
            return trimmed.to_string();
        }
    }
    match message_media_kind {
        Some("IMAGE") => "Shared an image".to_string(),
        Some("FILE") => "Shared a file".to_string(),
        _ => target_name
            .map(|t| format!("New activity in {t}"))
            .unwrap_or_else(|| "New activity on Alkemio".to_string()),
    }
}

/// Minimal zero-dependency RFC 3339 UTC timestamp parser (`YYYY-MM-DDTHH:MM:SS(.frac)?Z`) -> epoch ms.
fn parse_rfc3339_ms(raw: &str) -> Option<i64> {
    let s = raw.trim();
    if s.len() < 20 {
        return None;
    }
    let year: i64 = s.get(0..4)?.parse().ok()?;
    let month: u32 = s.get(5..7)?.parse().ok()?;
    let day: u32 = s.get(8..10)?.parse().ok()?;
    let hour: i64 = s.get(11..13)?.parse().ok()?;
    let min: i64 = s.get(14..16)?.parse().ok()?;
    let sec: i64 = s.get(17..19)?.parse().ok()?;
    if !(1..=12).contains(&month) || !(1..=31).contains(&day) || hour > 23 || min > 59 || sec > 60 {
        return None;
    }
    // Howard Hinnant's civil-from-days inverse algorithm (exact for all Gregorian dates).
    let y = year - i64::from(month <= 2);
    let era = y.div_euclid(400);
    let yoe = y - era * 400;
    let m = i64::from(month);
    let doy = (153 * (m + if m > 2 { -3 } else { 9 }) + 2) / 5 + i64::from(day) - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    let days = era * 146_097 + doe - 719_468;
    let secs = days * 86_400 + hour * 3_600 + min * 60 + sec;
    Some(secs * 1_000)
}

/// Strict wire contract for Matrix global user account_data `io.alkemio.chat_folders`
/// (`alkem-io/server-go#348`, `additionalProperties: false` everywhere).
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
struct WireChatFoldersDocument {
    version: u32,
    folders: Vec<WireChatFolder>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    deleted_ids: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
struct WireChatFolder {
    id: String,
    kind: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    title: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    icon: Option<String>,
    position: u32,
    #[serde(default)]
    is_hidden: bool,
    #[serde(default = "default_wire_shows_unread_count")]
    shows_unread_count: bool,
}

fn default_wire_shows_unread_count() -> bool {
    true
}

/// Builds a strict `server-go#348` `io.alkemio.chat_folders` payload from local SQLite folder
/// definitions: keeps IDs unique (server-go does not enforce uniqueness), emits only active
/// folders in `folders`, puts tombstoned custom IDs in `deleted_ids`, uses `icon` (never
/// `icon_emoji`), omits `title` on built-ins, and guarantees a non-empty `title` on custom folders.
fn build_wire_chat_folders_document(defs: &[StoredFolderDefinition]) -> WireChatFoldersDocument {
    let mut folders: Vec<WireChatFolder> = Vec::with_capacity(defs.len());
    let mut seen_active: HashSet<String> = HashSet::new();
    let mut deleted_ids: Vec<String> = Vec::new();
    let mut seen_deleted: HashSet<String> = HashSet::new();

    for def in defs {
        let id = ChatFolderId(def.id.clone());
        let is_builtin = id.is_builtin();
        if !is_builtin && !ChatFolderId::is_valid_custom_id(&id.0) {
            continue;
        }
        if def.tombstone && !is_builtin {
            if seen_deleted.insert(def.id.clone()) {
                deleted_ids.push(def.id.clone());
            }
            continue;
        }
        if !seen_active.insert(def.id.clone()) {
            continue;
        }
        // Omit unnamed/UUID-only auto-discovered custom folders from the wire document so a
        // device that discovered a folder via room tags never seeds or overwrites another
        // device's real folder title with an opaque ID/UUID.
        if !is_builtin
            && !alkemio_domain::is_human_custom_folder_title(&def.id, def.title.as_deref())
        {
            continue;
        }
        let kind = if is_builtin {
            def.id.clone()
        } else {
            "custom".to_string()
        };
        let title = if is_builtin {
            None
        } else {
            def.title
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(str::to_string)
        };
        let icon = def.icon_emoji.as_deref().and_then(|s| {
            let t = s.trim();
            if t.is_empty() {
                None
            } else {
                Some(t.to_string())
            }
        });
        let is_hidden = if def.id == "all" {
            false
        } else {
            def.is_hidden
        };
        folders.push(WireChatFolder {
            id: def.id.clone(),
            kind,
            title,
            icon,
            position: def.position,
            is_hidden,
            shows_unread_count: def.shows_unread_count,
        });
    }

    deleted_ids.retain(|id| !seen_active.contains(id));

    WireChatFoldersDocument {
        version: 1,
        folders,
        deleted_ids,
    }
}

/// Parses a remote `io.alkemio.chat_folders` JSON document (from `GET .../account_data/...` or
/// live Sliding Sync `extensions.account_data`) and applies it cleanly to `LocalStore`.
fn apply_wire_chat_folders_document(
    store: &LocalStore,
    doc: &serde_json::Value,
) -> DomainResult<bool> {
    let parsed: WireChatFoldersDocument = match serde_json::from_value(doc.clone()) {
        Ok(v) => v,
        Err(err) => {
            debug!(
                ?err,
                "ignoring malformed io.alkemio.chat_folders account_data payload"
            );
            return Ok(false);
        }
    };
    if parsed.version != 1 {
        debug!(
            version = parsed.version,
            "ignoring unsupported io.alkemio.chat_folders schema version"
        );
        return Ok(false);
    }
    let stored_defs: Vec<StoredFolderDefinition> = parsed
        .folders
        .into_iter()
        .map(|f| StoredFolderDefinition {
            id: f.id,
            kind: f.kind,
            title: f.title,
            icon_emoji: f.icon,
            position: f.position,
            is_hidden: f.is_hidden,
            shows_unread_count: f.shows_unread_count,
            revision: 1,
            tombstone: false,
        })
        .collect();
    store.apply_remote_chat_folders_snapshot(&stored_defs, &parsed.deleted_ids)
}

fn has_backfillable_local_chat_folders(store: &LocalStore) -> bool {
    let Ok(defs) = store.export_chat_folder_definitions() else {
        return false;
    };
    defs.iter().any(|def| {
        !def.tombstone
            && !ChatFolderId(def.id.clone()).is_builtin()
            && alkemio_domain::is_human_custom_folder_title(&def.id, def.title.as_deref())
    })
}

fn remote_doc_missing_local_named_custom_folders(
    store: &LocalStore,
    doc: &serde_json::Value,
) -> bool {
    let Ok(parsed) = serde_json::from_value::<WireChatFoldersDocument>(doc.clone()) else {
        return false;
    };
    if parsed.version != 1 {
        return false;
    }
    let deleted: HashSet<&str> = parsed.deleted_ids.iter().map(String::as_str).collect();
    let remote_titles: HashMap<&str, Option<&str>> = parsed
        .folders
        .iter()
        .map(|f| (f.id.as_str(), f.title.as_deref()))
        .collect();
    let Ok(defs) = store.export_chat_folder_definitions() else {
        return false;
    };
    defs.iter().any(|def| {
        if def.tombstone || ChatFolderId(def.id.clone()).is_builtin() {
            return false;
        }
        if deleted.contains(def.id.as_str()) {
            return false;
        }
        if !alkemio_domain::is_human_custom_folder_title(&def.id, def.title.as_deref()) {
            return false;
        }
        match remote_titles.get(def.id.as_str()) {
            None => true,
            Some(remote_title) => {
                !alkemio_domain::is_human_custom_folder_title(&def.id, *remote_title)
            }
        }
    })
}

async fn push_chat_folders_to_server_best_effort_for_runtime(rt: &Arc<ActiveRuntime>) {
    let Ok(defs) = rt.store.export_chat_folder_definitions() else {
        return;
    };
    let Ok(payload) = serde_json::to_value(build_wire_chat_folders_document(&defs)) else {
        return;
    };
    if let Err(err) = rt
        .matrix
        .put_user_account_data(MATRIX_CHAT_FOLDERS_ACCOUNT_DATA_TYPE, &payload)
        .await
    {
        debug!(
            ?err,
            "best-effort io.alkemio.chat_folders account_data write skipped"
        );
    }
}

async fn sync_chat_folders_from_server_for_runtime(
    rt: &Arc<ActiveRuntime>,
    events: &CoreEventBus,
) -> DomainResult<bool> {
    let doc = rt
        .matrix
        .get_user_account_data(MATRIX_CHAT_FOLDERS_ACCOUNT_DATA_TYPE)
        .await?;
    match doc {
        Some(doc) => {
            let changed = apply_wire_chat_folders_document(&rt.store, &doc)?;
            if changed {
                if let Ok((epoch, rooms)) =
                    rt.store.list_conversations_fenced(&ChatFilter::All, true)
                {
                    let _ = events.send_rooms_snapshot(rt.session_epoch, &rt.store, epoch, rooms);
                }
                let _ = events.send_for_session(rt.session_epoch, CoreEvent::ChatFoldersChanged);
            }
            if remote_doc_missing_local_named_custom_folders(&rt.store, &doc) {
                push_chat_folders_to_server_best_effort_for_runtime(rt).await;
            }
            Ok(changed)
        }
        None => {
            if has_backfillable_local_chat_folders(&rt.store) {
                push_chat_folders_to_server_best_effort_for_runtime(rt).await;
            }
            Ok(false)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use alkemio_domain::DocumentKind;

    #[test]
    fn notification_payload_refs_browser_url_and_rfc3339_parse_cleanly() {
        let room_uuid = Uuid::new_v4();
        let actor_uuid = Uuid::new_v4();
        let doc_uuid = Uuid::new_v4();
        let post_uuid = Uuid::new_v4();
        let space_uuid = Uuid::new_v4();
        let message_uuid = Uuid::new_v4();
        let request_uuid = Uuid::new_v4();
        let payload = serde_json::json!({
            "refs": {
                "rooms": [room_uuid.to_string()],
                "actors": [actor_uuid.to_string()],
                "documents": [doc_uuid.to_string()],
                "posts": [post_uuid.to_string()],
                "spaces": [space_uuid.to_string()],
                "messages": [message_uuid.to_string()],
                "requests": [request_uuid.to_string()]
            }
        });
        let refs = extract_notification_payload_refs(&payload);
        assert_eq!(refs.rooms, vec![RoomId(room_uuid)]);
        assert_eq!(refs.actors, vec![actor_uuid]);
        assert_eq!(refs.documents, vec![doc_uuid]);
        assert_eq!(refs.posts, vec![post_uuid]);
        assert_eq!(refs.spaces, vec![space_uuid]);
        assert_eq!(refs.messages, vec![MessageId(message_uuid)]);
        assert_eq!(refs.requests, vec![request_uuid]);
        // Non-Node message/request refs are never sent to GraphQL node(id:).
        let resolvable: Vec<Uuid> = refs.resolvable_ref_ids().collect();
        assert_eq!(
            resolvable,
            vec![actor_uuid, doc_uuid, post_uuid, space_uuid]
        );

        let base = Url::parse("https://alkem.io").unwrap();
        assert_eq!(
            resolve_notification_browser_url("/hub/climate-lab", &base).as_deref(),
            Some("https://alkem.io/hub/climate-lab")
        );
        assert_eq!(
            resolve_notification_browser_url("https://alkem.io/post/1", &base).as_deref(),
            Some("https://alkem.io/post/1")
        );
        assert!(resolve_notification_browser_url("javascript:alert(1)", &base).is_none());

        assert_eq!(parse_rfc3339_ms("1970-01-01T00:00:00Z"), Some(0));
        assert_eq!(
            parse_rfc3339_ms("2026-12-19T12:00:00Z"),
            Some(1_797_681_600_000)
        );
    }

    #[test]
    fn assemble_notification_item_attaches_yjs_document_target_with_fallbacks() {
        use alkemio_domain::DocumentId;
        use alkemio_graphql::{
            RawNotificationNode, ResolvedNotificationDocument, ResolvedNotificationRef,
        };

        let base = Url::parse("https://alkem.io").unwrap();
        let actor_id = Uuid::new_v4();
        let space_id = Uuid::new_v4();
        let comment_room_id = Uuid::new_v4();
        let msg_id = Uuid::new_v4();
        let memo_post_id = Uuid::new_v4();
        let memo_doc_id = Uuid::new_v4();
        let board_post_id = Uuid::new_v4();
        let board_doc_id = Uuid::new_v4();
        let wopi_post_id = Uuid::new_v4();

        let mut resolved = HashMap::new();
        resolved.insert(
            actor_id,
            ResolvedNotificationRef {
                display_name: Some("Maya Lin".into()),
                url: Some("/users/maya".into()),
                type_name: Some("User".into()),
                document: None,
            },
        );
        resolved.insert(
            space_id,
            ResolvedNotificationRef {
                display_name: Some("Climate Lab".into()),
                url: Some("/hub/climate-lab".into()),
                type_name: Some("Space".into()),
                document: None,
            },
        );
        // Post-wrapped Memo where Document.about & Document.url were null, falling back to readMeta/Post.url.
        resolved.insert(
            memo_post_id,
            ResolvedNotificationRef {
                display_name: Some("Q4 Roadmap Memo".into()),
                url: Some("/hub/climate-lab/collaboration/q4-roadmap".into()),
                type_name: Some("Post".into()),
                document: Some(ResolvedNotificationDocument {
                    id: DocumentId(memo_doc_id),
                    kind: DocumentKind::Memo,
                    title: None,
                    url: None,
                    discussion_room_id: Some(RoomId(comment_room_id)),
                }),
            },
        );
        // Post-wrapped Whiteboard with neither Document.about nor readMeta -> default "Whiteboard" title.
        resolved.insert(
            board_post_id,
            ResolvedNotificationRef {
                display_name: None,
                url: Some("/hub/climate-lab/collaboration/arch-board".into()),
                type_name: Some("Post".into()),
                document: Some(ResolvedNotificationDocument {
                    id: DocumentId(board_doc_id),
                    kind: DocumentKind::Whiteboard,
                    title: None,
                    url: Some("/hub/climate-lab/collaboration/arch-board".into()),
                    discussion_room_id: None,
                }),
            },
        );
        // WOPI Office sheet Post now resolves directly as a native OfficeSheet target.
        let wopi_doc_id = Uuid::new_v4();
        resolved.insert(
            wopi_post_id,
            ResolvedNotificationRef {
                display_name: Some("Budget Sheet".into()),
                url: Some("/hub/climate-lab/collaboration/budget".into()),
                type_name: Some("Post".into()),
                document: Some(ResolvedNotificationDocument {
                    id: DocumentId(wopi_doc_id),
                    kind: DocumentKind::OfficeSheet,
                    title: Some("Budget Sheet".into()),
                    url: Some("/hub/climate-lab/collaboration/budget".into()),
                    discussion_room_id: Some(RoomId(comment_room_id)),
                }),
            },
        );
        let empty_pending = HashMap::new();

        // 1) Comment mention on a Memo callout (unsynced Post comments room + messages + posts + spaces)
        let memo_payload = serde_json::json!({
            "refs": {
                "actors": [actor_id.to_string()],
                "rooms": [comment_room_id.to_string()],
                "messages": [msg_id.to_string()],
                "posts": [memo_post_id.to_string()],
                "spaces": [space_id.to_string()]
            }
        });
        let memo_refs = extract_notification_payload_refs(&memo_payload);
        assert_eq!(memo_refs.rooms, vec![RoomId(comment_room_id)]);
        let memo_item = assemble_alkemio_notification_item(
            RawNotificationNode {
                id: Uuid::new_v4(),
                kind: "mention".into(),
                category: "MESSAGES".into(),
                payload: memo_payload,
                state: "UNREAD".into(),
                created_at: "2026-12-21T02:00:00Z".into(),
                read_at: None,
                message_text: Some("Check section 2".into()),
                message_media_kind: None,
            },
            memo_refs,
            &resolved,
            &empty_pending,
            &base,
        );
        assert_eq!(
            memo_item.document_target,
            Some(NotificationDocumentTarget {
                id: DocumentId(memo_doc_id),
                kind: DocumentKind::Memo,
                title: "Q4 Roadmap Memo".into(),
                url: Some("https://alkem.io/hub/climate-lab/collaboration/q4-roadmap".into()),
                discussion_room_id: Some(RoomId(comment_room_id)),
            })
        );
        assert_eq!(
            memo_item.briefing_section,
            alkemio_domain::ActivityBriefingSection::NeedsYou
        );
        assert_eq!(
            memo_item.browser_url.as_deref(),
            Some("https://alkem.io/hub/climate-lab/collaboration/q4-roadmap")
        );
        assert_eq!(memo_item.referenced_room_ids, vec![RoomId(comment_room_id)]);
        assert_eq!(memo_item.target_message_id, Some(MessageId(msg_id)));
        assert_eq!(memo_item.target_space_id, Some(space_id));
        assert_eq!(memo_item.target_post_id, Some(memo_post_id));
        assert_eq!(memo_item.target_request_id, None);

        // 2) Published Whiteboard callout falls back to "Whiteboard" when display names are absent
        let board_payload = serde_json::json!({
            "refs": {
                "actors": [actor_id.to_string()],
                "posts": [board_post_id.to_string()],
                "spaces": [space_id.to_string()]
            }
        });
        let board_item = assemble_alkemio_notification_item(
            RawNotificationNode {
                id: Uuid::new_v4(),
                kind: "post_published".into(),
                category: "COLLABORATION".into(),
                payload: board_payload.clone(),
                state: "READ".into(),
                created_at: "2026-12-21T02:05:00Z".into(),
                read_at: Some("2026-12-21T02:06:00Z".into()),
                message_text: None,
                message_media_kind: None,
            },
            extract_notification_payload_refs(&board_payload),
            &resolved,
            &empty_pending,
            &base,
        );
        assert_eq!(
            board_item.document_target,
            Some(NotificationDocumentTarget {
                id: DocumentId(board_doc_id),
                kind: DocumentKind::Whiteboard,
                title: "Whiteboard".into(),
                url: Some("https://alkem.io/hub/climate-lab/collaboration/arch-board".into()),
                discussion_room_id: None,
            })
        );

        // 3) Collabora Office sheet notification resolves natively AND preserves browser_url
        let wopi_payload = serde_json::json!({
            "refs": {
                "actors": [actor_id.to_string()],
                "posts": [wopi_post_id.to_string()],
                "spaces": [space_id.to_string()]
            }
        });
        let wopi_item = assemble_alkemio_notification_item(
            RawNotificationNode {
                id: Uuid::new_v4(),
                kind: "space_collaboration_callout_reaction".into(),
                category: "COLLABORATION".into(),
                payload: wopi_payload.clone(),
                state: "UNREAD".into(),
                created_at: "2026-12-21T02:10:00Z".into(),
                read_at: None,
                message_text: None,
                message_media_kind: None,
            },
            extract_notification_payload_refs(&wopi_payload),
            &resolved,
            &empty_pending,
            &base,
        );
        assert_eq!(
            wopi_item.document_target,
            Some(NotificationDocumentTarget {
                id: DocumentId(wopi_doc_id),
                kind: DocumentKind::OfficeSheet,
                title: "Budget Sheet".into(),
                url: Some("https://alkem.io/hub/climate-lab/collaboration/budget".into()),
                discussion_room_id: Some(RoomId(comment_room_id)),
            })
        );
        assert_eq!(
            wopi_item.browser_url.as_deref(),
            Some("https://alkem.io/hub/climate-lab/collaboration/budget")
        );

        // 4) Pending invitation from viewer.pendingInvitations attaches server-authoritative
        // invitation_action (even when read -> StillOpen), while settled invitations get None!
        let open_req_id = Uuid::new_v4();
        let settled_req_id = Uuid::new_v4();
        let mut pending = HashMap::new();
        pending.insert(
            open_req_id,
            alkemio_domain::InvitationAction {
                request_id: open_req_id,
                space_id: Some(space_id),
                accept_event: "ACCEPT".into(),
                reject_event: "REJECT".into(),
            },
        );
        let open_inv_payload = serde_json::json!({
            "refs": { "requests": [open_req_id.to_string()], "spaces": [space_id.to_string()] }
        });
        let open_inv = assemble_alkemio_notification_item(
            RawNotificationNode {
                id: Uuid::new_v4(),
                kind: "invitation_received".into(),
                category: "SPACE_MEMBER".into(),
                payload: open_inv_payload.clone(),
                state: "READ".into(),
                created_at: "2026-12-21T02:15:00Z".into(),
                read_at: Some("2026-12-21T02:16:00Z".into()),
                message_text: None,
                message_media_kind: None,
            },
            extract_notification_payload_refs(&open_inv_payload),
            &resolved,
            &pending,
            &base,
        );
        assert!(open_inv.invitation_action.is_some());
        assert_eq!(
            open_inv.briefing_section,
            alkemio_domain::ActivityBriefingSection::StillOpen
        );

        let settled_inv_payload = serde_json::json!({
            "refs": { "requests": [settled_req_id.to_string()], "spaces": [space_id.to_string()] }
        });
        let settled_inv = assemble_alkemio_notification_item(
            RawNotificationNode {
                id: Uuid::new_v4(),
                kind: "invitation_received".into(),
                category: "SPACE_MEMBER".into(),
                payload: settled_inv_payload.clone(),
                state: "READ".into(),
                created_at: "2026-12-21T02:15:00Z".into(),
                read_at: Some("2026-12-21T02:16:00Z".into()),
                message_text: None,
                message_media_kind: None,
            },
            extract_notification_payload_refs(&settled_inv_payload),
            &resolved,
            &pending,
            &base,
        );
        assert!(settled_inv.invitation_action.is_none());
        assert_eq!(
            settled_inv.briefing_section,
            alkemio_domain::ActivityBriefingSection::Earlier
        );
    }

    #[tokio::test]
    async fn inflight_slot_replays_terminal_error_and_resets_on_retryable_or_drop() {
        let slot = InFlightSlot::new();

        // 1) Dropping a claimed guard without `finish` resets to Idle and wakes waiters with None.
        let ClaimOutcome::Claimed(guard1) = slot.try_claim() else {
            panic!("expected Claimed");
        };
        let ClaimOutcome::Running(rx1) = slot.try_claim() else {
            panic!("expected Running");
        };
        drop(guard1);
        assert!(wait_inflight_result(rx1).await.is_none());

        // 2) Retryable finish (`terminal = false`) broadcasts the error AND resets to Idle.
        let ClaimOutcome::Claimed(guard2) = slot.try_claim() else {
            panic!("expected Claimed after cancel");
        };
        let ClaimOutcome::Running(rx2) = slot.try_claim() else {
            panic!("expected Running");
        };
        guard2.finish(&Err(DomainError::Unavailable("503".into())), false);
        assert!(matches!(
            wait_inflight_result(rx2).await,
            Some(Err(DomainError::Unavailable(_)))
        ));

        // 3) Terminal finish (`terminal = true`) permanently transitions to Done so late
        //    followers claiming AFTER removal still observe the exact terminal Unauthenticated error!
        let ClaimOutcome::Claimed(guard3) = slot.try_claim() else {
            panic!("expected Claimed after retryable error");
        };
        guard3.finish(&Err(DomainError::Unauthenticated("revoked".into())), true);
        match slot.try_claim() {
            ClaimOutcome::Done(Err(DomainError::Unauthenticated(_))) => {}
            other => panic!(
                "expected Done(Err(Unauthenticated)), got {:?}",
                std::mem::discriminant(&other)
            ),
        }
    }

    #[test]
    fn account_storage_dir_namespaces_by_server_and_reclaims_orphan_outbox_media() {
        let tmp = tempfile::tempdir().unwrap();
        let actor = ActorId(Uuid::new_v4());

        let prod_hs = Url::parse("https://alkem.io").unwrap();
        let prod_gql = Url::parse("https://alkem.io/graphql").unwrap();
        let staging_hs = Url::parse("https://staging.alkem.io").unwrap();
        let staging_gql = Url::parse("https://staging.alkem.io/graphql").unwrap();

        let dir_prod = account_storage_dir(tmp.path(), &prod_hs, &prod_gql, "alkem.io", actor);
        let dir_staging = account_storage_dir(
            tmp.path(),
            &staging_hs,
            &staging_gql,
            "staging.alkem.io",
            actor,
        );
        assert_ne!(dir_prod, dir_staging);

        // Stage two files: one active in SQLite outbox, one orphaned after crash.
        let src = tmp.path().join("photo.jpg");
        std::fs::write(&src, b"jpeg-bytes").unwrap();
        let store = LocalStore::open(&dir_prod, 1024 * 1024).unwrap();

        let active_txn = Uuid::new_v4();
        let orphan_txn = Uuid::new_v4();
        let active_staged = store
            .stage_outbox_media(active_txn, src.to_str().unwrap())
            .unwrap();
        let orphan_staged = store
            .stage_outbox_media(orphan_txn, src.to_str().unwrap())
            .unwrap();

        let room_id = RoomId(Uuid::new_v4());
        let echo_id = MessageId(Uuid::new_v4());
        let echo = TimelineItem {
            id: echo_id,
            matrix_event_id: format!("${}", echo_id.0),
            room_id,
            sender_id: actor,
            sender_name: None,
            sender_avatar_mxc: None,
            sender_avatar_monogram: String::new(),
            sender_avatar_color_index: 0,
            sender_is_virtual_contributor: false,
            timestamp_ms: 1_000,
            content: MessageContent::Redacted,
            is_edited: false,
            reply_to: None,
            thread_root_id: None,
            thread_summary: None,
            reactions: Vec::new(),
            send_state: SendState::LocalEcho,
            local_echo_id: None,
            server_ts_observed: false,
        };
        let item = OutboxItem {
            txn_id: active_txn,
            room_id,
            local_echo_id: echo_id,
            payload: OutboxPayload::Media {
                local_path: active_staged.clone(),
                filename: "photo.jpg".into(),
                mime_type: "image/jpeg".into(),
                caption: None,
                is_voice_note: false,
                reply_to: None,
                thread_root: None,
                uploaded_mxc: None,
                uploaded_size: None,
            },
            state: OutboxState::Pending,
            attempts: 0,
            last_error: None,
            created_at_ms: 1_000,
        };
        store.enqueue_outbox_with_echo(&item, &echo, false).unwrap();

        store.reclaim_orphaned_outbox_media();
        assert!(Path::new(&active_staged).exists());
        assert!(!Path::new(&orphan_staged).exists());

        store.remove_staged_outbox_media(&active_staged);
        assert!(!Path::new(&active_staged).exists());

        // Cloned deployments sharing the same `server_name` on different URLs get distinct keys.
        let prod_key = deployment_key(&prod_hs, &prod_gql, "alkem.io");
        let clone_key = deployment_key(&staging_hs, &staging_gql, "alkem.io");
        assert_ne!(prod_key, clone_key);

        // Cross-engine OS advisory lock blocks a second handle until the first handle drops.
        let lock1 = store.lock_outbox_media().unwrap();
        let lock_path = dir_prod.join(".outbox-media.lock");
        let probe = std::fs::OpenOptions::new()
            .read(true)
            .write(true)
            .open(&lock_path)
            .unwrap();
        assert!(probe.try_lock().is_err());
        drop(lock1);
        probe.try_lock().unwrap();
    }

    #[tokio::test]
    async fn deterministic_shutdown_final_sticky_warning_recheck_catches_concurrent_unconfirmed_logout()
     {
        use alkemio_auth::{InMemorySecureStore, OidcConfig};
        use alkemio_domain::DeviceId;
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;

        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let base = Url::parse(&format!("http://{addr}")).unwrap();
        tokio::spawn(async move {
            loop {
                let Ok((mut socket, _)) = listener.accept().await else {
                    break;
                };
                tokio::spawn(async move {
                    let mut buf = vec![0u8; 4096];
                    let _ = socket.read(&mut buf).await;
                    let body = r#"{"errcode":"M_UNKNOWN_TOKEN"}"#;
                    let resp = format!(
                        "HTTP/1.1 401 Unauthorized\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                        body.len()
                    );
                    let _ = socket.write_all(resp.as_bytes()).await;
                });
            }
        });

        let tmp = tempfile::tempdir().unwrap();
        let engine = Arc::new(
            MessengerEngine::new(
                EngineConfig::new(
                    base.clone(),
                    base.join("/graphql").unwrap(),
                    "alkem.io",
                    tmp.path().to_path_buf(),
                    OidcConfig::default(),
                ),
                Arc::new(InMemorySecureStore::default()),
            )
            .unwrap(),
        );
        let codec = MatrixIdCodec::new("alkem.io").unwrap();
        let actor = ActorId(Uuid::new_v4());
        engine
            .login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: actor,
                matrix_user_id: codec.format_user(actor),
                device_id: DeviceId("dev-recheck".into()),
                access_token: "at-401".into(),
                refresh_token: None,
                expires_at_unix_secs: Some(9_999_999_999),
            })
            .await
            .unwrap();

        // Pause `shutdown()` deterministically AFTER Pass 1's first `ambiguous_login_activation`
        // read (`false`) and BEFORE acquiring `lifecycle_lock` for the final check.
        let (arrived_tx, arrived_rx) = oneshot::channel();
        let (resume_tx, resume_rx) = oneshot::channel();
        *engine.before_shutdown_lifecycle_lock.lock().unwrap() = Some((arrived_tx, resume_rx));

        let eng_shut = engine.clone();
        let shut_task = tokio::spawn(async move { eng_shut.shutdown().await });
        tokio::time::timeout(Duration::from_secs(3), arrived_rx)
            .await
            .expect("shutdown did not reach pre-lifecycle_lock barrier")
            .unwrap();

        // Now run `logout()` to completion while `shutdown()` sits at the barrier: `/v3/logout`
        // returns 401 with `refresh_token: None`, setting `ambiguous_login_activation = true` AND
        // removing its entry from `pending_matrix_logouts` so ALL queues are empty!
        assert!(matches!(
            engine.logout().await,
            Err(DomainError::Unauthenticated(_))
        ));
        assert!(engine.pending_matrix_logouts.lock().await.is_empty());

        // Resume `shutdown()`: queues are empty (`has_new_cleanups == false`), so ONLY the final
        // sticky-warning recheck under `lifecycle_lock` catches the unconfirmed revocation!
        let _ = resume_tx.send(());
        assert!(
            matches!(
                tokio::time::timeout(Duration::from_secs(3), shut_task)
                    .await
                    .expect("shutdown timed out")
                    .unwrap(),
                Err(DomainError::Network(_))
            ),
            "final sticky-warning recheck under lifecycle_lock must catch concurrent unconfirmed logout"
        );
        engine.force_shutdown().await;
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn cancelling_first_preview_caller_does_not_cancel_shared_fetch_for_waiter() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;

        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let (arrived_tx, arrived_rx) = oneshot::channel();
        let (release_tx, release_rx) = oneshot::channel();
        let hits = Arc::new(AtomicUsize::new(0));
        let hits_srv = hits.clone();
        tokio::spawn(async move {
            if let Ok((mut stream, _)) = listener.accept().await {
                hits_srv.fetch_add(1, Ordering::SeqCst);
                let mut buf = [0u8; 2048];
                let _ = stream.read(&mut buf).await;
                let _ = arrived_tx.send(());
                let _ = release_rx.await;
                let resp = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nConnection: close\r\n\r\n\
                    <html><head><meta property=\"og:title\" content=\"Shared Preview\"/></head></html>";
                let _ = stream.write_all(resp.as_bytes()).await;
                let _ = stream.shutdown().await;
            }
        });

        let dir = tempfile::tempdir().unwrap();
        let base = Url::parse("http://127.0.0.1:9").unwrap();
        let engine = Arc::new(
            MessengerEngine::new(
                EngineConfig::new(
                    base.clone(),
                    base.join("/graphql").unwrap(),
                    "alkem.io",
                    dir.path().to_path_buf(),
                    OidcConfig::default(),
                ),
                Arc::new(alkemio_auth::InMemorySecureStore::default()),
            )
            .unwrap(),
        );
        let codec = MatrixIdCodec::new("alkem.io").unwrap();
        let actor = ActorId(Uuid::new_v4());
        engine
            .login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: actor,
                matrix_user_id: codec.format_user(actor),
                device_id: DeviceId("dev-shared-prev".into()),
                access_token: "at-prev".into(),
                refresh_token: None,
                expires_at_unix_secs: Some(9_999_999_999),
            })
            .await
            .unwrap();

        let target_url = format!("http://127.0.0.1:{}/shared", addr.port());
        let eng1 = engine.clone();
        let url1 = target_url.clone();
        let caller1 = tokio::spawn(async move {
            eng1.fetch_url_preview_with_policy(
                &url1,
                url_preview::PreviewFetchPolicy::test_loopback(),
            )
            .await
        });

        // Wait until the single-flight request is actively in flight on the server.
        arrived_rx.await.unwrap();

        // Second caller joins the same in-flight fetch.
        let eng2 = engine.clone();
        let url2 = target_url.clone();
        let caller2 = tokio::spawn(async move {
            eng2.fetch_url_preview_with_policy(
                &url2,
                url_preview::PreviewFetchPolicy::test_loopback(),
            )
            .await
        });

        // Give caller2 a moment to subscribe to the inflight watch receiver, then ABORT caller1!
        tokio::time::sleep(Duration::from_millis(25)).await;
        caller1.abort();
        let _ = caller1.await;

        // Release server response: caller2 MUST still receive the shared preview (and only 1 HTTP hit!).
        let _ = release_tx.send(());
        let preview = caller2
            .await
            .unwrap()
            .unwrap()
            .expect("waiter must receive shared preview after leader cancellation");
        assert_eq!(preview.title.as_deref(), Some("Shared Preview"));
        assert_eq!(hits.load(Ordering::SeqCst), 1);

        // Account replacement with 0 active subscribers MUST persist `cancel_tx = true` via
        // `send_replace(true)` so a late subscriber on the displaced runtime observes `true`!
        let old_rt = engine.require_runtime().await.unwrap();
        let actor2 = ActorId(Uuid::new_v4());
        engine
            .login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: actor2,
                matrix_user_id: codec.format_user(actor2),
                device_id: DeviceId("dev-shared-prev-2".into()),
                access_token: "at-prev-2".into(),
                refresh_token: None,
                expires_at_unix_secs: Some(9_999_999_999),
            })
            .await
            .unwrap();
        assert!(
            *old_rt.cancel_tx.subscribe().borrow(),
            "displaced runtime cancel_tx must persist true for late subscribers"
        );

        engine.force_shutdown().await;
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn delayed_mark_read_after_account_switch_does_not_broadcast_old_account_rooms() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;

        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let (arrived_tx, arrived_rx) = oneshot::channel();
        let (release_tx, release_rx) = oneshot::channel();
        tokio::spawn(async move {
            let mut arrived_tx = Some(arrived_tx);
            let mut release_rx = Some(release_rx);
            while let Ok((mut stream, _)) = listener.accept().await {
                let mut buf = [0u8; 4096];
                let n = stream.read(&mut buf).await.unwrap_or(0);
                let req = String::from_utf8_lossy(&buf[..n]);
                if req.contains("/read_markers") {
                    if let Some(tx) = arrived_tx.take() {
                        let _ = tx.send(());
                    }
                    if let Some(rx) = release_rx.take() {
                        let _ = rx.await;
                    }
                }
                let resp = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}";
                let _ = stream.write_all(resp.as_bytes()).await;
                let _ = stream.shutdown().await;
            }
        });

        let dir = tempfile::tempdir().unwrap();
        let base = Url::parse(&format!("http://127.0.0.1:{}", addr.port())).unwrap();
        let engine = Arc::new(
            MessengerEngine::new(
                EngineConfig::new(
                    base.clone(),
                    base.join("/graphql").unwrap(),
                    "alkem.io",
                    dir.path().to_path_buf(),
                    OidcConfig::default(),
                ),
                Arc::new(alkemio_auth::InMemorySecureStore::default()),
            )
            .unwrap(),
        );
        let codec = MatrixIdCodec::new("alkem.io").unwrap();
        let actor_a = ActorId(Uuid::new_v4());
        let actor_b = ActorId(Uuid::new_v4());
        let room_a = RoomId(Uuid::new_v4());
        let ev_a = MessageId(Uuid::new_v4());

        engine
            .login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: actor_a,
                matrix_user_id: codec.format_user(actor_a),
                device_id: DeviceId("dev-a".into()),
                access_token: "at-a".into(),
                refresh_token: None,
                expires_at_unix_secs: Some(9_999_999_999),
            })
            .await
            .unwrap();

        let store_a = LocalStore::open(
            &account_storage_dir(
                dir.path(),
                &base,
                &base.join("/graphql").unwrap(),
                "alkem.io",
                actor_a,
            ),
            1024 * 1024,
        )
        .unwrap();
        store_a
            .upsert_room(&RoomSummary {
                id: room_a,
                matrix_room_id: codec.format_room(room_a),
                kind: alkemio_domain::RoomKind::Direct,
                title: "Account A Room".into(),
                topic: None,
                avatar_mxc: None,
                avatar_monogram: String::new(),
                avatar_color_index: 0,
                unread_count: 1,
                highlight_count: 0,
                last_message_id: Some(ev_a),
                last_message_preview: Some("hi".into()),
                last_message_ts_ms: Some(1000),
                typing_actors: vec![],
                typing_names: Vec::new(),
                is_pinned: false,
                is_muted: false,
                is_archived: false,
                is_marked_unread: false,
                draft_text: None,
                peer_presence: None,
                fully_read_event_id: None,
                fully_read_up_to_ts_ms: None,
                peer_read_event_id: None,
                peer_read_up_to_ts_ms: None,
                direct_peer_id: None,
                is_virtual_contributor: false,
                active_call_id: None,
                active_call_participants: vec![],
                active_call_memberships: vec![],
                folder_ids: Vec::new(),
                context: None,
                capabilities: alkemio_domain::RoomCapabilities::default(),
            })
            .unwrap();

        // Start Account A's `mark_read`; pause it inside `/read_markers`.
        let eng_mark = engine.clone();
        let mark_task =
            tokio::spawn(async move { eng_mark.mark_read(room_a, ev_a, false, None).await });
        arrived_rx.await.unwrap();

        // Switch engine to Account B BEFORE Account A's `mark_read` finishes.
        engine
            .login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: actor_b,
                matrix_user_id: codec.format_user(actor_b),
                device_id: DeviceId("dev-b".into()),
                access_token: "at-b".into(),
                refresh_token: None,
                expires_at_unix_secs: Some(9_999_999_999),
            })
            .await
            .unwrap();

        // Subscribe AFTER switching to Account B, then release Account A's delayed `mark_read`.
        let mut rx = engine.subscribe();
        let _ = release_tx.send(());
        mark_task.await.unwrap().unwrap();

        while let Ok(ev) = rx.try_recv() {
            if let CoreEvent::RoomsUpdated(rooms) = ev {
                assert!(
                    !rooms.iter().any(|r| r.id == room_a),
                    "delayed mark_read from displaced Account A must never broadcast Account A's rooms"
                );
            }
        }

        engine.force_shutdown().await;
    }

    #[tokio::test]
    async fn page_level_edit_budget_and_background_timeout_prevent_stalls() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;

        let codec = MatrixIdCodec::new("alkem.io").unwrap();
        let actor = ActorId(Uuid::new_v4());
        let room_a = RoomId(Uuid::new_v4());
        let room_b = RoomId(Uuid::new_v4());
        let ev_b = MessageId(Uuid::new_v4());
        let edit_b = MessageId(Uuid::new_v4());
        let ev_b_str = ev_b.0.to_string();
        let codec_srv = codec.clone();

        // Mock HTTP server:
        // - Requests for `ev_b` respond immediately with the edited event.
        // - All other `/relations/.../m.replace` or `/event/...` requests stall for 10s!
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            while let Ok((mut stream, _)) = listener.accept().await {
                let ev_b_str = ev_b_str.clone();
                let codec_srv = codec_srv.clone();
                tokio::spawn(async move {
                    let mut buf = [0u8; 2048];
                    let n = stream.read(&mut buf).await.unwrap_or(0);
                    let req = String::from_utf8_lossy(&buf[..n]);
                    let first_line = req.lines().next().unwrap_or_default();
                    if first_line.contains(&ev_b_str) && first_line.contains("/event/") {
                        let body = serde_json::json!({
                            "type": "m.room.message",
                            "event_id": codec_srv.format_event(ev_b),
                            "sender": codec_srv.format_user(actor),
                            "origin_server_ts": 2000,
                            "content": { "msgtype": "m.text", "body": "room b original" }
                        })
                        .to_string();
                        let resp = format!(
                            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                            body.len()
                        );
                        let _ = stream.write_all(resp.as_bytes()).await;
                    } else if first_line.contains(&ev_b_str) && first_line.contains("/m.replace") {
                        let body = serde_json::json!({
                            "chunk": [{
                                "type": "m.room.message",
                                "event_id": codec_srv.format_event(edit_b),
                                "sender": codec_srv.format_user(actor),
                                "origin_server_ts": 3000,
                                "content": {
                                    "msgtype": "m.text",
                                    "body": "* room b edited",
                                    "m.new_content": { "msgtype": "m.text", "body": "room b edited" },
                                    "m.relates_to": {
                                        "rel_type": "m.replace",
                                        "event_id": codec_srv.format_event(ev_b)
                                    }
                                }
                            }]
                        })
                        .to_string();
                        let resp = format!(
                            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                            body.len()
                        );
                        let _ = stream.write_all(resp.as_bytes()).await;
                    } else {
                        tokio::time::sleep(Duration::from_secs(10)).await;
                    }
                    let _ = stream.shutdown().await;
                });
            }
        });

        let dir = tempfile::tempdir().unwrap();
        let base = Url::parse(&format!("http://127.0.0.1:{}", addr.port())).unwrap();
        let store = Arc::new(LocalStore::open(dir.path(), 1024 * 1024).unwrap());
        let session = AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: codec.format_user(actor),
            device_id: DeviceId("dev-budget".into()),
            access_token: "at-budget".into(),
            refresh_token: None,
            expires_at_unix_secs: Some(9_999_999_999),
        };
        let tokens: Arc<dyn TokenProvider> = Arc::new(StaticTokenProvider::new("at-budget"));
        let matrix = Arc::new(
            MatrixAdapter::connect(
                &session,
                &dir.path().join("matrix-sdk"),
                reqwest::Client::new(),
                tokens,
            )
            .await
            .unwrap(),
        );
        let events_tx = CoreEventBus::new(
            16,
            Arc::new(AtomicBool::new(false)),
            Arc::new(AtomicU64::new(1)),
            Arc::new(AtomicU64::new(0)),
        );

        // 1. Page-level budget (Finding #4): 20 stalled lookups with a 60ms shared page budget
        //    MUST finish in << 1s (not 20 * 60ms) and queue ALL 20 IDs in `failed_edit_targets`!
        let mut items: Vec<TimelineItem> = (0..20)
            .map(|i| {
                let id = MessageId(Uuid::new_v4());
                TimelineItem {
                    id,
                    matrix_event_id: codec.format_event(id),
                    room_id: room_a,
                    sender_id: actor,
                    sender_name: None,
                    sender_avatar_mxc: None,
                    sender_avatar_monogram: String::new(),
                    sender_avatar_color_index: 0,
                    sender_is_virtual_contributor: false,
                    timestamp_ms: 1000 + i,
                    content: MessageContent::Text(MessageBody {
                        plain: format!("reply {i}"),
                        html: None,
                        mentions: Default::default(),
                    }),
                    is_edited: false,
                    reply_to: None,
                    thread_root_id: None,
                    thread_summary: None,
                    reactions: vec![],
                    send_state: SendState::Sent,
                    local_echo_id: None,
                    server_ts_observed: true,
                }
            })
            .collect();
        let started = std::time::Instant::now();
        let res = refresh_edited_items_with_budget(
            &matrix,
            &store,
            room_a,
            &mut items,
            &[],
            true,
            None,
            Duration::from_millis(60),
        )
        .await
        .unwrap();
        assert!(
            started.elapsed() < Duration::from_millis(800),
            "shared page budget must bound 20 stalled lookups cleanly"
        );
        assert_eq!(res.failed_edit_targets.len(), 20);
        assert!(res.edit_checked_ids.is_empty());

        // 2. Background worker per-target timeout (Finding #5): stalled Room A edit refresh times
        //    out promptly so Room B's newly queued refresh is NOT stranded!
        let make_room = |id: RoomId| RoomSummary {
            id,
            matrix_room_id: codec.format_room(id),
            kind: alkemio_domain::RoomKind::Direct,
            title: "Room".into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: String::new(),
            avatar_color_index: 0,
            unread_count: 0,
            highlight_count: 0,
            last_message_id: None,
            last_message_preview: None,
            last_message_ts_ms: None,
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: false,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        };
        store
            .sync_rooms(&[make_room(room_a), make_room(room_b)])
            .unwrap();
        let stalled_ev_a = MessageId(Uuid::new_v4());
        store
            .enqueue_pending_edit_refreshes(room_a, &[stalled_ev_a])
            .unwrap();

        let bg_started = std::time::Instant::now();
        let out1 = refresh_pending_edits_with_timeout(
            &matrix,
            &store,
            &events_tx,
            1,
            Duration::from_millis(80),
        )
        .await;
        assert!(
            bg_started.elapsed() < Duration::from_secs(1),
            "stalled background edit refresh must time out promptly"
        );
        assert!(out1.had_failures);

        // Queue Room B after Room A stalled: next pass MUST complete Room B promptly!
        store
            .enqueue_pending_edit_refreshes(room_b, &[ev_b])
            .unwrap();
        let out2 = refresh_pending_edits_with_timeout(
            &matrix,
            &store,
            &events_tx,
            1,
            Duration::from_millis(80),
        )
        .await;
        assert!(out2.any_completed);
        let stored_b = store.get_message(room_b, ev_b).unwrap().unwrap();
        assert!(stored_b.is_edited);
        assert!(matches!(
            &stored_b.content,
            MessageContent::Text(b) if b.plain == "room b edited"
        ));
    }

    #[test]
    fn incoming_call_active_check_rejects_stale_ring_for_replacement_call() {
        let room_id = RoomId(Uuid::new_v4());
        let caller_id = ActorId(Uuid::new_v4());
        let other_actor = ActorId(Uuid::new_v4());
        let mut room = RoomSummary {
            id: room_id,
            matrix_room_id: format!("!{}:alkem.io", room_id.0),
            kind: RoomKind::Group,
            title: "Group".into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: "G".into(),
            avatar_color_index: 0,
            unread_count: 0,
            highlight_count: 0,
            last_message_id: None,
            last_message_preview: None,
            last_message_ts_ms: None,
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: false,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: Some("call-2".into()),
            active_call_participants: vec![caller_id, other_actor],
            active_call_memberships: vec![
                alkemio_domain::ActiveCallMembership {
                    actor_id: caller_id,
                    event_id: Some("$mem-2".into()),
                    call_id: "call-2".into(),
                },
                alkemio_domain::ActiveCallMembership {
                    actor_id: other_actor,
                    event_id: Some("$mem-other".into()),
                    call_id: "call-1".into(),
                },
            ],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        };

        // 1. MSC4075 ring pointing to ended membership `$mem-1` MUST be rejected even though
        // `caller_id` is active in replacement call `$mem-2`.
        let stale_ref_ring = IncomingCall {
            room_id,
            caller_id,
            caller_name: None,
            call_id: "call-1".into(),
            is_video: false,
            event_id: MessageId(Uuid::new_v4()),
            timestamp_ms: 10_000,
            expires_at_ms: 70_000,
            member_event_id: Some("$mem-1".into()),
        };
        assert!(!is_incoming_call_active_in_room(&stale_ref_ring, &room));

        // 2. Ring from `caller_id` referencing ANOTHER participant's active membership `$mem-other`
        // MUST be rejected (actor + event_id + call_id must match on the same record).
        let cross_actor_ref_ring = IncomingCall {
            member_event_id: Some("$mem-other".into()),
            call_id: "call-1".into(),
            ..stale_ref_ring.clone()
        };
        assert!(!is_incoming_call_active_in_room(
            &cross_actor_ref_ring,
            &room
        ));

        // 3. Ring matching `caller_id` + `$mem-2` BUT carrying mismatched `call_id == "call-1"`
        // MUST be rejected so callee never joins with an unchecked call_id.
        let mismatched_call_id_ring = IncomingCall {
            member_event_id: Some("$mem-2".into()),
            call_id: "call-1".into(),
            ..stale_ref_ring.clone()
        };
        assert!(!is_incoming_call_active_in_room(
            &mismatched_call_id_ring,
            &room
        ));

        // 4. MSC4075 ring matching `caller_id` + `$mem-2` + `"call-2"` on one record IS accepted.
        let matching_ref_ring = IncomingCall {
            member_event_id: Some("$mem-2".into()),
            call_id: "call-2".into(),
            ..stale_ref_ring.clone()
        };
        assert!(is_incoming_call_active_in_room(&matching_ref_ring, &room));

        // 5. Legacy ring without `m.relates_to` (`member_event_id == None`) pointing to old
        // `call_id == "call-1"` MUST be rejected even though `other_actor` has `"call-1"`.
        let stale_legacy_ring = IncomingCall {
            member_event_id: None,
            call_id: "call-1".into(),
            ..stale_ref_ring.clone()
        };
        assert!(!is_incoming_call_active_in_room(&stale_legacy_ring, &room));

        // 6. Legacy ring matching `caller_id` + `call_id == "call-2"` IS accepted.
        let matching_legacy_ring = IncomingCall {
            member_event_id: None,
            call_id: "call-2".into(),
            ..stale_ref_ring.clone()
        };
        assert!(is_incoming_call_active_in_room(
            &matching_legacy_ring,
            &room
        ));

        // 7. Caller leaving the call invalidates even a previously matching ring.
        room.active_call_participants.retain(|a| *a != caller_id);
        room.active_call_memberships
            .retain(|m| m.actor_id != caller_id);
        assert!(!is_incoming_call_active_in_room(&matching_ref_ring, &room));
    }

    #[test]
    fn transfer_cancel_guard_commit_is_atomic_against_cancellation() {
        let map: ActiveTransfers = Arc::new(StdMutex::new(HashMap::new()));
        let (tx1, _rx1) = watch::channel(false);
        map.lock()
            .unwrap()
            .insert("echo-1".into(), vec![(1, tx1.clone())]);
        let mut guard1 = TransferCancelGuard {
            map: map.clone(),
            keys: vec!["echo-1".into()],
            attempt: 1,
            tx: tx1,
        };
        // Case A: worker commits irreversible BEFORE cancel -> commit returns true and map is empty
        // so any subsequent cancel observes no entry and returns false.
        assert!(guard1.try_commit_irreversible());
        assert!(map.lock().unwrap().is_empty());

        // Case B: cancel acquires lock FIRST and sets flag -> commit observes cancellation,
        // removes registration, and returns false so worker aborts before PUT /send.
        let (tx2, _rx2) = watch::channel(false);
        map.lock()
            .unwrap()
            .insert("echo-2".into(), vec![(2, tx2.clone())]);
        let mut guard2 = TransferCancelGuard {
            map: map.clone(),
            keys: vec!["echo-2".into()],
            attempt: 2,
            tx: tx2,
        };
        {
            let m = map.lock().unwrap();
            for (_, tx) in m.get("echo-2").unwrap() {
                let _ = tx.send_replace(true);
            }
        }
        assert!(!guard2.try_commit_irreversible());
        assert!(map.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn enqueue_media_message_fences_room_reset_after_capturing_membership_gen() {
        let dir = tempfile::tempdir().unwrap();
        let base = Url::parse("http://127.0.0.1:9/").unwrap();
        let cfg = EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            dir.path().to_path_buf(),
            OidcConfig::default(),
        );
        let engine = Arc::new(
            MessengerEngine::new(cfg, Arc::new(alkemio_auth::InMemorySecureStore::default()))
                .unwrap(),
        );
        let actor_id = ActorId(Uuid::new_v4());
        let codec = MatrixIdCodec::new("alkem.io").unwrap();
        engine
            .login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id,
                matrix_user_id: codec.format_user(actor_id),
                device_id: DeviceId("dev-stage-fence".into()),
                access_token: "tok-stage".into(),
                refresh_token: None,
                expires_at_unix_secs: Some(i64::MAX / 2),
            })
            .await
            .unwrap();

        let room_id = RoomId(Uuid::new_v4());
        let store = engine.require_store().unwrap();
        store
            .upsert_room(&RoomSummary {
                id: room_id,
                matrix_room_id: codec.format_room(room_id),
                kind: RoomKind::Direct,
                title: "Stage Room".into(),
                topic: None,
                avatar_mxc: None,
                avatar_monogram: "SR".into(),
                avatar_color_index: 0,
                unread_count: 0,
                highlight_count: 0,
                last_message_id: None,
                last_message_preview: None,
                last_message_ts_ms: None,
                typing_actors: vec![],
                typing_names: Vec::new(),
                is_pinned: false,
                is_muted: false,
                is_archived: false,
                is_marked_unread: false,
                draft_text: None,
                peer_presence: None,
                fully_read_event_id: None,
                fully_read_up_to_ts_ms: None,
                peer_read_event_id: None,
                peer_read_up_to_ts_ms: None,
                direct_peer_id: None,
                is_virtual_contributor: false,
                active_call_id: None,
                active_call_participants: vec![],
                active_call_memberships: vec![],
                folder_ids: Vec::new(),
                context: None,
                capabilities: alkemio_domain::RoomCapabilities::default(),
            })
            .unwrap();

        let src_file = dir.path().join("photo.png");
        std::fs::write(&src_file, b"\x89PNG\r\n\x1a\npayload").unwrap();

        // Pause `enqueue_media_message` deterministically AFTER it captured `target_gen` and
        // BEFORE `spawn_blocking` stages + commits.
        let (arrived_tx, arrived_rx) = oneshot::channel();
        let (resume_tx, resume_rx) = oneshot::channel();
        *engine.before_media_stage_blocking.lock().unwrap() = Some((arrived_tx, resume_rx));

        let eng_send = engine.clone();
        let src_path = src_file.to_string_lossy().into_owned();
        let send_task = tokio::spawn(async move {
            eng_send
                .enqueue_media_message(EnqueueMediaRequest {
                    room_id,
                    local_path: src_path,
                    filename: "photo.png".into(),
                    mime_type: "image/png".into(),
                    caption: None,
                    is_voice_note: false,
                    reply_to: None,
                    thread_root: None,
                    clear_draft_rev: None,
                    expected_membership_gen: None,
                })
                .await
        });

        tokio::time::timeout(Duration::from_secs(3), arrived_rx)
            .await
            .expect("enqueue_media_message should reach post-capture barrier")
            .unwrap();
        // Reset room while staging is paused -> bumps `membership_gen`.
        store.reset_room_conversation_cache(room_id, None).unwrap();
        let _ = resume_tx.send(());

        let res = send_task.await.unwrap();
        assert!(
            matches!(res, Err(DomainError::InvalidConfig(_))),
            "regular media enqueue outliving a room reset must fail cleanly, got {res:?}"
        );
        assert!(store.list_outbox_for_room(room_id).unwrap().is_empty());
        assert!(
            engine
                .cached_timeline(room_id, None, 20)
                .unwrap()
                .is_empty()
        );

        // Verify staged file was cleaned up on commit rejection.
        let staged_dir = account_storage_dir(
            dir.path(),
            &base,
            &base.join("/graphql").unwrap(),
            "alkem.io",
            actor_id,
        )
        .join("outbox-media");
        if staged_dir.exists() {
            assert_eq!(
                std::fs::read_dir(&staged_dir).unwrap().count(),
                0,
                "rejected media enqueue must delete staged file"
            );
        }

        engine.shutdown().await.unwrap();
    }

    #[tokio::test]
    async fn wp_m3b_round10_mark_room_as_read_reset_in_flight_and_runtime_retirement_before_commit()
    {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};

        let server_name = "alkem.io".to_string();
        let codec = MatrixIdCodec::new(&server_name).unwrap();
        let actor_id = ActorId(Uuid::new_v4());
        let peer_id = ActorId(Uuid::new_v4());

        let room_reset = RoomId(Uuid::new_v4());
        let ev_post_reset = MessageId(Uuid::new_v4());
        let room_retire = RoomId(Uuid::new_v4());
        let ev_retire_sent = MessageId(Uuid::new_v4());

        let read_markers_sent: Arc<StdMutex<Vec<String>>> = Arc::new(StdMutex::new(Vec::new()));
        let reset_hist_entered = Arc::new(Notify::new());
        let reset_hist_release = Arc::new(Notify::new());
        let gql_reset_entered = Arc::new(Notify::new());
        let gql_reset_release = Arc::new(Notify::new());

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let base = Url::parse(&format!("http://{addr}/")).unwrap();

        let peer_mxid = codec.format_user(peer_id);
        let reset_room_key = room_reset.0.to_string();
        let post_reset_chunk = serde_json::json!({
            "chunk": [
                {
                    "type": "m.room.message",
                    "event_id": codec.format_event(ev_post_reset),
                    "sender": peer_mxid,
                    "origin_server_ts": 9_500,
                    "content": { "msgtype": "m.text", "body": "post-reset msg" }
                }
            ]
        })
        .to_string();

        let rm_s = read_markers_sent.clone();
        let rh_in = reset_hist_entered.clone();
        let rh_rel = reset_hist_release.clone();
        let gr_in = gql_reset_entered.clone();
        let gr_rel = gql_reset_release.clone();
        let srv = tokio::spawn(async move {
            loop {
                let Ok((mut socket, _)) = listener.accept().await else {
                    break;
                };
                let rm = rm_s.clone();
                let rh_in = rh_in.clone();
                let rh_rel = rh_rel.clone();
                let gr_in = gr_in.clone();
                let gr_rel = gr_rel.clone();
                let reset_room_key = reset_room_key.clone();
                let post_reset_chunk = post_reset_chunk.clone();
                tokio::spawn(async move {
                    let mut raw = Vec::new();
                    let mut tmp = [0u8; 4096];
                    let header_end = loop {
                        let n = socket.read(&mut tmp).await.unwrap_or(0);
                        if n == 0 {
                            return;
                        }
                        raw.extend_from_slice(&tmp[..n]);
                        if let Some(pos) = raw.windows(4).position(|w| w == b"\r\n\r\n") {
                            break pos + 4;
                        }
                    };
                    let header_str = String::from_utf8_lossy(&raw[..header_end]).to_string();
                    let first_line = header_str.lines().next().unwrap_or("");
                    let path = first_line.split_whitespace().nth(1).unwrap_or("");
                    let content_len: usize = header_str
                        .lines()
                        .find_map(|l| {
                            let (k, v) = l.split_once(':')?;
                            k.eq_ignore_ascii_case("content-length")
                                .then(|| v.trim().parse().ok())
                                .flatten()
                        })
                        .unwrap_or(0);
                    while raw.len().saturating_sub(header_end) < content_len {
                        let n = socket.read(&mut tmp).await.unwrap_or(0);
                        if n == 0 {
                            break;
                        }
                        raw.extend_from_slice(&tmp[..n]);
                    }

                    let (status, resp_body) = if path.starts_with("/graphql") {
                        gr_in.notify_one();
                        gr_rel.notified().await;
                        (
                            "200 OK",
                            r#"{"data":{"resetConversation":true}}"#.to_string(),
                        )
                    } else if path.contains("/read_markers") {
                        rm.lock().unwrap().push(path.to_string());
                        ("200 OK", "{}".to_string())
                    } else if path.contains("/account_data/m.fully_read") {
                        ("404 Not Found", "{}".to_string())
                    } else if path.contains("/messages") && path.contains(&reset_room_key) {
                        rh_in.notify_one();
                        rh_rel.notified().await;
                        ("200 OK", post_reset_chunk)
                    } else {
                        ("200 OK", "{}".to_string())
                    };
                    let resp = format!(
                        "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                        resp_body.len(),
                        resp_body
                    );
                    let _ = socket.write_all(resp.as_bytes()).await;
                    let _ = socket.shutdown().await;
                });
            }
        });

        let dir = tempfile::tempdir().unwrap();
        let cfg = EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            server_name.clone(),
            dir.path().to_path_buf(),
            OidcConfig::default(),
        );
        let engine = Arc::new(
            MessengerEngine::new(cfg, Arc::new(alkemio_auth::InMemorySecureStore::default()))
                .unwrap(),
        );
        engine
            .login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: server_name.clone(),
                actor_id,
                matrix_user_id: codec.format_user(actor_id),
                device_id: DeviceId("DEV-R10".into()),
                access_token: "tok-r10".into(),
                refresh_token: None,
                expires_at_unix_secs: Some(9_999_999_999),
            })
            .await
            .unwrap();

        let acct_dir = account_storage_dir(
            dir.path(),
            &base,
            &base.join("/graphql").unwrap(),
            &server_name,
            actor_id,
        );
        let store = LocalStore::open(&acct_dir, 4 * 1024 * 1024).unwrap();
        let make_room = |id: RoomId, title: &str, unread: u32, ts: Option<i64>| RoomSummary {
            id,
            matrix_room_id: codec.format_room(id),
            kind: RoomKind::Direct,
            title: title.into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: "R10".into(),
            avatar_color_index: 0,
            unread_count: unread,
            highlight_count: 0,
            last_message_id: None,
            last_message_preview: None,
            last_message_ts_ms: ts,
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: true,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        };

        // Finding #1: `mark_room_as_read` is paused in `/messages` -> `reset_virtual_contributor_conversation`
        // starts and pauses in GraphQL `resetConversation` (BEFORE local `membership_gen` bumps!) ->
        // `mark_room_as_read` MUST abort immediately and dispatch ZERO `/read_markers`!
        store
            .upsert_room(&make_room(room_reset, "Reset In-Flight", 1, Some(9_000)))
            .unwrap();
        let eng_mr = engine.clone();
        let mr_task = tokio::spawn(async move { eng_mr.mark_room_as_read(room_reset).await });
        reset_hist_entered.notified().await;

        let eng_rst = engine.clone();
        let rst_task = tokio::spawn(async move {
            eng_rst
                .reset_virtual_contributor_conversation(room_reset)
                .await
        });
        gql_reset_entered.notified().await;

        // `mark_room_as_read` must already have aborted via `room_reset_rx` BEFORE `/messages` even releases!
        let mr_res = tokio::time::timeout(Duration::from_secs(2), mr_task)
            .await
            .expect("mark_room_as_read must abort immediately when conversation reset begins")
            .unwrap()
            .unwrap();
        assert!(!mr_res);
        assert!(
            !read_markers_sent
                .lock()
                .unwrap()
                .iter()
                .any(|p| p.contains(&room_reset.0.to_string())),
            "mark_room_as_read must never dispatch /read_markers across an in-flight reset"
        );
        // Calling `mark_room_as_read` while reset is STILL active also returns `Ok(false)` immediately!
        assert!(!engine.mark_room_as_read(room_reset).await.unwrap());

        reset_hist_release.notify_one();
        gql_reset_release.notify_one();
        rst_task.await.unwrap().unwrap();

        // Finding #2: `mark_room_as_read` pauses right before the SQLite commit (`before_mark_room_read_commit`)
        // -> `engine.shutdown()` retires the runtime -> resuming MUST observe the retired runtime
        // under `self.runtime.read()`, return `Unavailable`, and NEVER mutate SQLite!
        store
            .upsert_room(&make_room(room_retire, "Retire Pre-Commit", 2, Some(5_000)))
            .unwrap();
        store
            .upsert_message(&TimelineItem {
                id: ev_retire_sent,
                matrix_event_id: codec.format_event(ev_retire_sent),
                room_id: room_retire,
                sender_id: peer_id,
                sender_name: Some("Peer".into()),
                sender_avatar_mxc: None,
                sender_avatar_monogram: "P".into(),
                sender_avatar_color_index: 0,
                sender_is_virtual_contributor: false,
                timestamp_ms: 5_000,
                content: MessageContent::Text(MessageBody {
                    plain: "cached".into(),
                    html: None,
                    mentions: Mentions::default(),
                }),
                is_edited: false,
                reply_to: None,
                thread_root_id: None,
                thread_summary: None,
                reactions: vec![],
                send_state: SendState::Sent,
                local_echo_id: None,
                server_ts_observed: true,
            })
            .unwrap();

        let (arrived_tx, arrived_rx) = oneshot::channel();
        let (resume_tx, resume_rx) = oneshot::channel();
        *engine.before_mark_room_read_commit.lock().unwrap() = Some((arrived_tx, resume_rx));
        let mut events_rx = engine.subscribe();

        let eng_ret = engine.clone();
        let ret_task = tokio::spawn(async move { eng_ret.mark_room_as_read(room_retire).await });
        tokio::time::timeout(Duration::from_secs(3), arrived_rx)
            .await
            .expect("mark_room_as_read should reach pre-commit barrier")
            .unwrap();

        // Exercise strictly non-blocking `force_shutdown()` (zero mutexes on SQLite or
        // subscriber wakers): `store.retire_lock_free()` retires SQLite via `commit_hook`.
        tokio::time::timeout(Duration::from_millis(500), engine.force_shutdown())
            .await
            .expect("force_shutdown must return immediately without waiting on locks");
        let _ = resume_tx.send(());

        let ret_res = ret_task.await.unwrap();
        assert!(
            matches!(ret_res, Err(DomainError::Unavailable(_))),
            "force_shutdown must abort before SQLite commit, got {ret_res:?}"
        );
        let after_retire = store.get_room(room_retire).unwrap().unwrap();
        assert_eq!(
            after_retire.unread_count, 2,
            "force_shutdown must not clear unread_count in SQLite"
        );
        assert!(
            after_retire.is_marked_unread,
            "force_shutdown must not clear is_marked_unread in SQLite"
        );
        while let Ok(ev) = events_rx.try_recv() {
            assert!(
                !matches!(ev, CoreEvent::RoomsUpdated(_)),
                "force_shutdown must not broadcast RoomsUpdated from aborted mark_room_as_read"
            );
        }

        srv.abort();
    }

    #[tokio::test]
    async fn wp_m3b_round14_force_shutdown_ignores_stalled_subscriber_waker_and_graceful_honors_deadline()
     {
        use std::future::Future;
        use std::sync::Barrier;
        use std::task::{Context, Wake, Waker};

        // Finding #3: Register a custom `Waker` on `engine.subscribe()` that blocks inside
        // `wake()` while a sender calls `engine.events.send(...)` on another thread, and prove
        // `force_shutdown()` STILL returns immediately (< 200ms) without waiting on the waker!
        struct BlockingWaker {
            entered: Arc<Barrier>,
            release: Arc<Barrier>,
        }
        impl Wake for BlockingWaker {
            fn wake(self: Arc<Self>) {
                self.entered.wait();
                self.release.wait();
            }
        }

        let dir = tempfile::tempdir().unwrap();
        let base = Url::parse("http://127.0.0.1:9/").unwrap();
        let cfg = EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            dir.path().to_path_buf(),
            OidcConfig::default(),
        );
        let engine = Arc::new(
            MessengerEngine::new(cfg, Arc::new(alkemio_auth::InMemorySecureStore::default()))
                .unwrap(),
        );

        let mut rx = engine.subscribe();
        let entered = Arc::new(Barrier::new(2));
        let release = Arc::new(Barrier::new(2));
        let waker = Waker::from(Arc::new(BlockingWaker {
            entered: entered.clone(),
            release: release.clone(),
        }));
        // Poll `rx.recv()` once with our blocking waker so it registers in Tokio's waiter list.
        let mut recv_fut = Box::pin(rx.recv());
        let mut cx = Context::from_waker(&waker);
        assert!(recv_fut.as_mut().poll(&mut cx).is_pending());

        let events_tx = engine.events.clone();
        let sender_thread = std::thread::spawn(move || {
            let _ = events_tx.send_for_session(0, CoreEvent::RoomsUpdated(Vec::new()));
        });
        entered.wait();

        // While `sender_thread` is stalled inside the subscriber's `Waker::wake()`,
        // `force_shutdown()` MUST complete immediately!
        tokio::time::timeout(Duration::from_millis(250), engine.force_shutdown())
            .await
            .expect("force_shutdown must never block on a stalled subscriber waker");

        release.wait();
        sender_thread.join().unwrap();

        // Finding #2 & #3: Graceful `shutdown_with_timeout(deadline)` MUST return within its
        // deadline even if `runtime.write()` is held AND MUST have already synchronously set
        // `shut_down = true` and retired the active store BEFORE returning `Ok(())`!
        let dir2 = tempfile::tempdir().unwrap();
        let cfg2 = EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            dir2.path().to_path_buf(),
            OidcConfig::default(),
        );
        let engine2 = Arc::new(
            MessengerEngine::new(cfg2, Arc::new(alkemio_auth::InMemorySecureStore::default()))
                .unwrap(),
        );
        let actor_sd = ActorId(Uuid::new_v4());
        let codec = MatrixIdCodec::new("alkem.io").unwrap();
        engine2
            .login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: actor_sd,
                matrix_user_id: codec.format_user(actor_sd),
                device_id: DeviceId("DEV-SD".into()),
                access_token: "tok-sd".into(),
                refresh_token: None,
                expires_at_unix_secs: Some(9_999_999_999),
            })
            .await
            .unwrap();
        let (_, active_store_before_sd) = engine2
            .active_store
            .read()
            .unwrap()
            .clone()
            .expect("active store present before shutdown");
        let held_rt_read = engine2.runtime.read().await;
        let started = tokio::time::Instant::now();
        engine2
            .shutdown_with_timeout(Some(Duration::from_millis(120)))
            .await
            .unwrap();
        assert!(
            started.elapsed() < Duration::from_millis(500),
            "graceful shutdown_with_timeout must return within deadline even when runtime lock is held"
        );
        assert!(
            engine2.shut_down.load(Ordering::Acquire),
            "shutdown_with_timeout must set shut_down synchronously before returning"
        );
        assert!(
            active_store_before_sd.is_retired(),
            "shutdown_with_timeout must retire the active LocalStore synchronously before returning"
        );
        drop(held_rt_read);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn wp_m3b_round16_mark_read_lock_free_publish_fenced_against_reset_shutdown_and_activation_race()
     {
        use std::future::Future;
        use std::sync::Barrier;
        use std::task::{Context, Wake, Waker};
        use tokio::io::{AsyncReadExt, AsyncWriteExt};

        struct BlockingWaker {
            entered: Arc<Barrier>,
            release: Arc<Barrier>,
        }
        impl Wake for BlockingWaker {
            fn wake(self: Arc<Self>) {
                self.entered.wait();
                self.release.wait();
            }
        }

        // Mock Matrix + GraphQL server accepting `/read_markers`, `/messages`, `/account_data`,
        // `/logout`, and GraphQL `resetConversation`.
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let srv = tokio::spawn(async move {
            while let Ok((mut stream, _)) = listener.accept().await {
                tokio::spawn(async move {
                    let mut buf = vec![0u8; 8192];
                    let n = stream.read(&mut buf).await.unwrap_or(0);
                    let req = String::from_utf8_lossy(&buf[..n]);
                    let first_line = req.lines().next().unwrap_or("");
                    let body = if first_line.contains("/graphql") {
                        r#"{"data":{"resetConversation":true}}"#
                    } else if first_line.contains("/read_markers")
                        || first_line.contains("/logout")
                        || first_line.contains("/account_data/")
                    {
                        "{}"
                    } else {
                        r#"{"start":"s0","chunk":[]}"#
                    };
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                        body.len(),
                        body
                    );
                    let _ = stream.write_all(resp.as_bytes()).await;
                });
            }
        });
        let base = Url::parse(&format!("http://{addr}/")).unwrap();
        let codec = MatrixIdCodec::new("alkem.io").unwrap();

        let seed_unread_room = |store: &LocalStore, room_id: RoomId, sender: ActorId| {
            let ev_id = MessageId(Uuid::new_v4());
            let room = RoomSummary {
                id: room_id,
                matrix_room_id: codec.format_room(room_id),
                kind: RoomKind::Direct,
                title: "VC".into(),
                topic: None,
                avatar_mxc: None,
                avatar_monogram: "VC".into(),
                avatar_color_index: 0,
                unread_count: 2,
                highlight_count: 0,
                last_message_id: Some(ev_id),
                last_message_preview: Some("hello".into()),
                last_message_ts_ms: Some(1_000),
                typing_actors: vec![],
                typing_names: Vec::new(),
                is_pinned: false,
                is_muted: false,
                is_archived: false,
                is_marked_unread: true,
                draft_text: None,
                peer_presence: None,
                fully_read_event_id: None,
                fully_read_up_to_ts_ms: None,
                peer_read_event_id: None,
                peer_read_up_to_ts_ms: None,
                direct_peer_id: Some(sender),
                is_virtual_contributor: true,
                active_call_id: None,
                active_call_participants: vec![],
                active_call_memberships: vec![],
                folder_ids: Vec::new(),
                context: None,
                capabilities: alkemio_domain::RoomCapabilities::default(),
            };
            store.upsert_room(&room).unwrap();
            store.set_room_marked_unread(room_id, true).unwrap();
            store
                .upsert_message(&TimelineItem {
                    id: ev_id,
                    matrix_event_id: codec.format_event(ev_id),
                    room_id,
                    sender_id: sender,
                    sender_name: Some("VC".into()),
                    sender_avatar_mxc: None,
                    sender_avatar_monogram: "VC".into(),
                    sender_avatar_color_index: 0,
                    sender_is_virtual_contributor: false,
                    timestamp_ms: 1_000,
                    content: MessageContent::Text(MessageBody {
                        plain: "hello".into(),
                        html: None,
                        mentions: Mentions::default(),
                    }),
                    is_edited: false,
                    reply_to: None,
                    thread_root_id: None,
                    thread_summary: None,
                    reactions: vec![],
                    send_state: SendState::Sent,
                    local_echo_id: None,
                    server_ts_observed: true,
                })
                .unwrap();
        };

        // Finding #1: A stalled subscriber waker inside `mark_room_as_read`'s `RoomsUpdated`
        // broadcast MUST NOT stall `login_with_session()` (account switch) or `logout()`!
        let dir1 = tempfile::tempdir().unwrap();
        let cfg1 = EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            dir1.path().to_path_buf(),
            OidcConfig::default(),
        );
        let engine1 = Arc::new(
            MessengerEngine::new(cfg1, Arc::new(alkemio_auth::InMemorySecureStore::default()))
                .unwrap(),
        );
        let actor_a = ActorId(Uuid::new_v4());
        let actor_b = ActorId(Uuid::new_v4());
        engine1
            .login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: actor_a,
                matrix_user_id: codec.format_user(actor_a),
                device_id: DeviceId("DEV-A".into()),
                access_token: "tok-a".into(),
                refresh_token: None,
                expires_at_unix_secs: Some(9_999_999_999),
            })
            .await
            .unwrap();
        let room_f1 = RoomId(Uuid::new_v4());
        {
            let store = engine1.require_store().unwrap();
            seed_unread_room(&store, room_f1, actor_b);
        }

        let mut rx_blocked = engine1.subscribe();
        let entered = Arc::new(Barrier::new(2));
        let release = Arc::new(Barrier::new(2));
        let waker = Waker::from(Arc::new(BlockingWaker {
            entered: entered.clone(),
            release: release.clone(),
        }));
        let mut recv_fut = Box::pin(rx_blocked.recv());
        let mut cx = Context::from_waker(&waker);
        assert!(recv_fut.as_mut().poll(&mut cx).is_pending());

        // Spawn `mark_room_as_read` on a dedicated blocking-friendly thread so its `wake()`
        // blocks inside `broadcast::Sender::send()` without tying up the test's Tokio worker.
        let eng_mark = engine1.clone();
        let mark_handle = std::thread::spawn(move || {
            let rt = tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
                .unwrap();
            rt.block_on(eng_mark.mark_room_as_read(room_f1))
        });
        entered.wait();

        // While `mark_room_as_read` is stuck inside `BlockingWaker::wake()`, BOTH account switch
        // AND sign-out MUST complete promptly without blocking on `runtime.write()`!
        tokio::time::timeout(
            Duration::from_millis(500),
            engine1.login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: actor_b,
                matrix_user_id: codec.format_user(actor_b),
                device_id: DeviceId("DEV-B".into()),
                access_token: "tok-b".into(),
                refresh_token: None,
                expires_at_unix_secs: Some(9_999_999_999),
            }),
        )
        .await
        .expect(
            "account switch must not stall behind a blocked subscriber waker in mark_room_as_read",
        )
        .unwrap();

        tokio::time::timeout(Duration::from_millis(500), engine1.logout())
            .await
            .expect("logout must not stall behind a blocked subscriber waker in mark_room_as_read")
            .unwrap();

        release.wait();
        let _ = mark_handle.join().unwrap();

        // Finding #2a: Pre-reset `mark_room_as_read` snapshot paused right before `send()` MUST
        // NOT be observed after `reset_virtual_contributor_conversation` publishes its snapshot!
        let dir2 = tempfile::tempdir().unwrap();
        let cfg2 = EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            dir2.path().to_path_buf(),
            OidcConfig::default(),
        );
        let engine2 = Arc::new(
            MessengerEngine::new(cfg2, Arc::new(alkemio_auth::InMemorySecureStore::default()))
                .unwrap(),
        );
        engine2
            .login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: actor_a,
                matrix_user_id: codec.format_user(actor_a),
                device_id: DeviceId("DEV-R".into()),
                access_token: "tok-r".into(),
                refresh_token: None,
                expires_at_unix_secs: Some(9_999_999_999),
            })
            .await
            .unwrap();
        let room_f2 = RoomId(Uuid::new_v4());
        {
            let store = engine2.require_store().unwrap();
            seed_unread_room(&store, room_f2, actor_b);
        }
        let mut rx_f2 = engine2.subscribe();
        let (arrived_tx, arrived_rx) = oneshot::channel();
        let (resume_tx, resume_rx) = oneshot::channel();
        *engine2.before_mark_room_read_broadcast.lock().unwrap() = Some((arrived_tx, resume_rx));
        let eng2_mark = engine2.clone();
        let mark2_task = tokio::spawn(async move { eng2_mark.mark_room_as_read(room_f2).await });
        arrived_rx.await.unwrap();

        // Run reset to completion while `mark_room_as_read` is paused right before `send()`.
        engine2
            .reset_virtual_contributor_conversation(room_f2)
            .await
            .unwrap();
        // Release `mark_room_as_read` so it attempts to publish its stale pre-reset snapshot.
        let _ = resume_tx.send(());
        let _ = mark2_task.await.unwrap().unwrap();

        let mut seen_rooms_updates = Vec::new();
        while let Ok(ev) = rx_f2.try_recv() {
            if let CoreEvent::RoomsUpdated(rooms) = ev {
                seen_rooms_updates.push(rooms);
            }
        }
        assert_eq!(
            seen_rooms_updates.len(),
            1,
            "only the post-reset RoomsUpdated snapshot may be delivered; pre-reset mark_room_as_read snapshot must be dropped"
        );
        let post_reset_room = seen_rooms_updates[0]
            .iter()
            .find(|r| r.id == room_f2)
            .unwrap();
        assert!(
            post_reset_room.last_message_preview.is_none(),
            "delivered RoomsUpdated must be the post-reset cleared preview, not pre-reset 'hello'"
        );

        // Finding #2b: Pre-shutdown `mark_room_as_read` snapshot paused right before `send()`
        // MUST NOT be observed after `force_shutdown()` returns!
        {
            let store = engine2.require_store().unwrap();
            seed_unread_room(&store, room_f2, actor_b);
        }
        let mut rx_sd = engine2.subscribe();
        let (arrived_sd_tx, arrived_sd_rx) = oneshot::channel();
        let (resume_sd_tx, resume_sd_rx) = oneshot::channel();
        *engine2.before_mark_room_read_broadcast.lock().unwrap() =
            Some((arrived_sd_tx, resume_sd_rx));
        let eng2_sd = engine2.clone();
        let mark_sd_task = tokio::spawn(async move { eng2_sd.mark_room_as_read(room_f2).await });
        arrived_sd_rx.await.unwrap();

        engine2.force_shutdown().await;
        let _ = resume_sd_tx.send(());
        let _ = mark_sd_task.await.unwrap();
        while let Ok(ev) = rx_sd.try_recv() {
            assert!(
                !matches!(ev, CoreEvent::RoomsUpdated(_)),
                "post-force_shutdown subscriber must never observe a pre-shutdown RoomsUpdated"
            );
        }

        // Finding #3: Even when `active_store.write()` is held during session activation so BOTH
        // synchronous `active_store.try_read()` calls in `force_shutdown()` + teardown miss it,
        // `force_shutdown()` MUST still retire the newly installed store atomically so
        // synchronous `save_draft()` fails and commits nothing!
        let dir3 = tempfile::tempdir().unwrap();
        let cfg3 = EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            dir3.path().to_path_buf(),
            OidcConfig::default(),
        );
        let engine3 = Arc::new(
            MessengerEngine::new(cfg3, Arc::new(alkemio_auth::InMemorySecureStore::default()))
                .unwrap(),
        );
        let acct_dir3 = account_storage_dir(
            dir3.path(),
            &base,
            &base.join("/graphql").unwrap(),
            "alkem.io",
            actor_a,
        );
        let newly_opened_store = Arc::new(
            LocalStore::open_with_shutdown_flag(&acct_dir3, 1024 * 1024, engine3.shut_down.clone())
                .unwrap(),
        );
        {
            // Hold `active_store.write()` on another thread across `force_shutdown()` so BOTH
            // synchronous `try_read()` calls return `Err(WouldBlock)`, then install
            // `newly_opened_store` as session activation does!
            let held = Arc::new(Barrier::new(2));
            let release_writer = Arc::new(Barrier::new(2));
            let held_w = held.clone();
            let release_w = release_writer.clone();
            let active_slot = engine3.active_store.clone();
            let store_to_install = newly_opened_store.clone();
            let writer_thread = std::thread::spawn(move || {
                let mut active_guard = active_slot.write().unwrap();
                held_w.wait();
                release_w.wait();
                *active_guard = Some((1, store_to_install));
            });
            held.wait();
            engine3.force_shutdown().await;
            release_writer.wait();
            writer_thread.join().unwrap();
        }
        let room_f3 = RoomId(Uuid::new_v4());
        let draft = Draft {
            room_id: room_f3,
            text: "must-not-commit-after-quit".into(),
            reply_to_message_id: None,
            thread_root_id: None,
            editing_message_id: None,
            updated_at_ms: 42,
        };
        assert!(
            matches!(
                engine3.save_draft(&draft),
                Err(DomainError::Unavailable(_) | DomainError::Unauthenticated(_))
            ),
            "synchronous save_draft must reject after force_shutdown even when active_store.write() raced"
        );
        assert!(
            matches!(
                newly_opened_store.save_draft_with_rev(&draft),
                Err(DomainError::Unavailable(_))
            ),
            "newly installed store itself must reject commits via shared shutdown commit_hook"
        );
        let reopened3 = LocalStore::open(&acct_dir3, 1024 * 1024).unwrap();
        assert!(
            reopened3.get_draft(room_f3).unwrap().is_none(),
            "no draft may be persisted after force_shutdown"
        );

        srv.abort();
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn wp_m3b_round17_cross_account_rooms_cross_room_reset_and_lifecycle_waker_isolation() {
        use std::future::Future;
        use std::sync::Barrier;
        use std::task::{Context, Wake, Waker};
        use tokio::io::{AsyncReadExt, AsyncWriteExt};

        struct BlockingWaker {
            entered: Arc<Barrier>,
            release: Arc<Barrier>,
        }
        impl Wake for BlockingWaker {
            fn wake(self: Arc<Self>) {
                self.entered.wait();
                self.release.wait();
            }
        }

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let srv = tokio::spawn(async move {
            while let Ok((mut stream, _)) = listener.accept().await {
                tokio::spawn(async move {
                    let mut buf = vec![0u8; 8192];
                    let n = stream.read(&mut buf).await.unwrap_or(0);
                    let req = String::from_utf8_lossy(&buf[..n]);
                    let first_line = req.lines().next().unwrap_or("");
                    let body = if first_line.contains("/graphql") {
                        r#"{"data":{"resetConversation":true}}"#
                    } else if first_line.contains("/read_markers")
                        || first_line.contains("/logout")
                        || first_line.contains("/account_data/")
                    {
                        "{}"
                    } else {
                        r#"{"start":"s0","chunk":[]}"#
                    };
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                        body.len(),
                        body
                    );
                    let _ = stream.write_all(resp.as_bytes()).await;
                });
            }
        });
        let base = Url::parse(&format!("http://{addr}/")).unwrap();
        let codec = MatrixIdCodec::new("alkem.io").unwrap();
        let actor_a = ActorId(Uuid::new_v4());
        let actor_b = ActorId(Uuid::new_v4());

        let make_room = |room_id: RoomId, title: &str, preview: Option<&str>| RoomSummary {
            id: room_id,
            matrix_room_id: codec.format_room(room_id),
            kind: RoomKind::Direct,
            title: title.into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: "R".into(),
            avatar_color_index: 0,
            unread_count: 2,
            highlight_count: 0,
            last_message_id: preview.map(|_| MessageId(Uuid::new_v4())),
            last_message_preview: preview.map(str::to_string),
            last_message_ts_ms: preview.map(|_| 1_000),
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: true,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: Some(actor_b),
            is_virtual_contributor: true,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        };

        // Finding #1: Queued `RoomsUpdated` from Account A's text enqueue (clearing a draft)
        // MUST NOT be delivered after switching to Account B!
        let dir1 = tempfile::tempdir().unwrap();
        let cfg1 = EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            dir1.path().to_path_buf(),
            OidcConfig::default(),
        );
        let engine1 = Arc::new(
            MessengerEngine::new(cfg1, Arc::new(alkemio_auth::InMemorySecureStore::default()))
                .unwrap(),
        );
        engine1
            .login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: actor_a,
                matrix_user_id: codec.format_user(actor_a),
                device_id: DeviceId("DEV-A1".into()),
                access_token: "tok-a1".into(),
                refresh_token: None,
                expires_at_unix_secs: Some(9_999_999_999),
            })
            .await
            .unwrap();
        let room_acct_a = RoomId(Uuid::new_v4());
        {
            let store = engine1.require_store().unwrap();
            store
                .upsert_room(&make_room(room_acct_a, "Secret A", Some("secret-a")))
                .unwrap();
        }
        engine1
            .save_draft(&Draft {
                room_id: room_acct_a,
                text: "draft-secret-a".into(),
                reply_to_message_id: None,
                thread_root_id: None,
                editing_message_id: None,
                updated_at_ms: 100,
            })
            .unwrap();
        let mut rx1 = engine1.subscribe();
        let _ = engine1
            .enqueue_text_message(
                room_acct_a,
                MessageBody {
                    plain: "sending draft".into(),
                    html: None,
                    mentions: Mentions::default(),
                },
                None,
                None,
            )
            .await
            .unwrap();
        // Switch directly to Account B BEFORE consuming rx1.
        engine1
            .login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: actor_b,
                matrix_user_id: codec.format_user(actor_b),
                device_id: DeviceId("DEV-B1".into()),
                access_token: "tok-b1".into(),
                refresh_token: None,
                expires_at_unix_secs: Some(9_999_999_999),
            })
            .await
            .unwrap();
        while let Ok(ev) = rx1.try_recv() {
            if let CoreEvent::RoomsUpdated(rooms) = ev {
                assert!(
                    rooms.iter().all(|r| r.id != room_acct_a),
                    "queued RoomsUpdated from displaced Account A must never be observed after switching to Account B"
                );
            }
        }

        // Finding #2: Cross-room reset fence — Mark as Read on Room A snapshots BOTH Room A and
        // Room B ("old-B"), then pauses right before `send()`. Room B resets to completion
        // (clearing Room B's preview to None). When Room A resumes, its stale full-list snapshot
        // carrying "old-B" MUST be dropped by `CoreEventReceiver`!
        let room_a = RoomId(Uuid::new_v4());
        let room_b = RoomId(Uuid::new_v4());
        {
            let store = engine1.require_store().unwrap();
            store
                .upsert_room(&make_room(room_a, "Room A", Some("msg-a")))
                .unwrap();
            store.set_room_marked_unread(room_a, true).unwrap();
            store
                .upsert_room(&make_room(room_b, "Room B", Some("old-B")))
                .unwrap();
        }
        let mut rx2 = engine1.subscribe();
        let (arrived_tx, arrived_rx) = oneshot::channel();
        let (resume_tx, resume_rx) = oneshot::channel();
        *engine1.before_mark_room_read_broadcast.lock().unwrap() = Some((arrived_tx, resume_rx));
        let eng_mark_a = engine1.clone();
        let mark_a_task = tokio::spawn(async move { eng_mark_a.mark_room_as_read(room_a).await });
        arrived_rx.await.unwrap();

        // Reset Room B while Room A's snapshot is paused before `send()`.
        engine1
            .reset_virtual_contributor_conversation(room_b)
            .await
            .unwrap();
        let _ = resume_tx.send(());
        let _ = mark_a_task.await.unwrap().unwrap();

        let mut delivered_lists = Vec::new();
        while let Ok(ev) = rx2.try_recv() {
            if let CoreEvent::RoomsUpdated(rooms) = ev {
                delivered_lists.push(rooms);
            }
        }
        assert_eq!(
            delivered_lists.len(),
            1,
            "only Room B's post-reset RoomsUpdated may be delivered; Room A's stale cross-room snapshot must be dropped"
        );
        let room_b_after = delivered_lists[0].iter().find(|r| r.id == room_b).unwrap();
        assert!(
            room_b_after.last_message_preview.is_none(),
            "Room B preview must remain cleared, never reverted to 'old-B'"
        );

        // Finding #3: A stalled subscriber waker inside `SessionChanged(true)` (or `false`)
        // MUST NOT hold `lifecycle_lock` or block a concurrent `logout()` / account switch!
        let dir3 = tempfile::tempdir().unwrap();
        let cfg3 = EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            dir3.path().to_path_buf(),
            OidcConfig::default(),
        );
        let engine3 = Arc::new(
            MessengerEngine::new(cfg3, Arc::new(alkemio_auth::InMemorySecureStore::default()))
                .unwrap(),
        );
        let mut rx_block = engine3.subscribe();
        let entered = Arc::new(Barrier::new(2));
        let release = Arc::new(Barrier::new(2));
        let waker = Waker::from(Arc::new(BlockingWaker {
            entered: entered.clone(),
            release: release.clone(),
        }));
        let mut recv_fut = Box::pin(rx_block.recv());
        let mut cx = Context::from_waker(&waker);
        assert!(recv_fut.as_mut().poll(&mut cx).is_pending());

        let eng3_login = engine3.clone();
        let base_login = base.clone();
        let codec_login = codec.clone();
        let login_task = tokio::spawn(async move {
            eng3_login
                .login_with_session(AuthSession {
                    homeserver_url: base_login.clone(),
                    graphql_url: base_login.join("/graphql").unwrap(),
                    server_name: "alkem.io".into(),
                    actor_id: actor_a,
                    matrix_user_id: codec_login.format_user(actor_a),
                    device_id: DeviceId("DEV-LC".into()),
                    access_token: "tok-lc".into(),
                    refresh_token: None,
                    expires_at_unix_secs: Some(9_999_999_999),
                })
                .await
        });
        entered.wait();

        // While `login_with_session` is parked inside `BlockingWaker::wake()` on `SessionChanged(true)`,
        // `logout()` MUST acquire `lifecycle_lock` and complete immediately!
        tokio::time::timeout(Duration::from_millis(500), engine3.logout())
            .await
            .expect("logout must not stall behind a blocked subscriber waker in SessionChanged")
            .unwrap();

        release.wait();
        let _ = login_task.await.unwrap();
        drop(recv_fut);

        // Draining `rx_block` must observe ONLY the latest lifecycle event (`authenticated: false`),
        // never the superseded `authenticated: true`!
        let mut lc_events = Vec::new();
        while let Ok(ev) = rx_block.try_recv() {
            if let CoreEvent::SessionChanged { authenticated } = ev {
                lc_events.push(authenticated);
            }
        }
        assert_eq!(
            lc_events,
            vec![false],
            "stale SessionChanged(true) superseded by logout must be dropped by lifecycle_seq fence"
        );

        engine1.force_shutdown().await;
        engine3.force_shutdown().await;
        srv.abort();
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn wp_m3b_round18_isolated_subscriber_wakes_outbox_logout_and_lifecycle_fence() {
        use std::future::Future;
        use std::sync::Barrier;
        use std::task::{Context, Wake, Waker};
        use tokio::io::{AsyncReadExt, AsyncWriteExt};

        struct BlockingWaker {
            entered: Arc<Barrier>,
            release: Arc<Barrier>,
        }
        impl Wake for BlockingWaker {
            fn wake(self: Arc<Self>) {
                self.entered.wait();
                self.release.wait();
            }
        }

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let srv = tokio::spawn(async move {
            while let Ok((mut stream, _)) = listener.accept().await {
                tokio::spawn(async move {
                    let mut buf = vec![0u8; 8192];
                    let n = stream.read(&mut buf).await.unwrap_or(0);
                    let req = String::from_utf8_lossy(&buf[..n]);
                    let first_line = req.lines().next().unwrap_or("");
                    let body = if first_line.contains("/send/m.room.message/") {
                        format!(r#"{{"event_id":"${}"}}"#, Uuid::new_v4())
                    } else if first_line.contains("/logout") {
                        "{}".into()
                    } else {
                        r#"{"start":"s0","chunk":[]}"#.into()
                    };
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                        body.len(),
                        body
                    );
                    let _ = stream.write_all(resp.as_bytes()).await;
                });
            }
        });
        let base = Url::parse(&format!("http://{addr}/")).unwrap();
        let codec = MatrixIdCodec::new("alkem.io").unwrap();
        let actor = ActorId(Uuid::new_v4());

        // Finding #1: A stalled first subscriber MUST NOT keep a second healthy subscriber asleep!
        // Register BOTH `rx_stalled` (with `BlockingWaker`) and `rx_healthy` (awaiting `recv()`),
        // then trigger `login_with_session` + `logout` while `rx_stalled` remains parked.
        let dir1 = tempfile::tempdir().unwrap();
        let cfg1 = EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            dir1.path().to_path_buf(),
            OidcConfig::default(),
        );
        let engine1 = Arc::new(
            MessengerEngine::new(cfg1, Arc::new(alkemio_auth::InMemorySecureStore::default()))
                .unwrap(),
        );
        let mut rx_stalled = engine1.subscribe();
        let mut rx_healthy = engine1.subscribe();
        let entered1 = Arc::new(Barrier::new(2));
        let release1 = Arc::new(Barrier::new(2));
        let waker1 = Waker::from(Arc::new(BlockingWaker {
            entered: entered1.clone(),
            release: release1.clone(),
        }));
        let mut stalled_fut = Box::pin(rx_stalled.recv());
        let mut cx1 = Context::from_waker(&waker1);
        assert!(stalled_fut.as_mut().poll(&mut cx1).is_pending());

        let healthy_got_false = tokio::spawn(async move {
            loop {
                if let Ok(CoreEvent::SessionChanged {
                    authenticated: false,
                }) = rx_healthy.recv().await
                {
                    return true;
                }
            }
        });
        // Give `rx_healthy` a moment to register its waker behind `rx_stalled`.
        tokio::task::yield_now().await;

        engine1
            .login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: actor,
                matrix_user_id: codec.format_user(actor),
                device_id: DeviceId("DEV-R18-1".into()),
                access_token: "tok-r18-1".into(),
                refresh_token: None,
                expires_at_unix_secs: Some(9_999_999_999),
            })
            .await
            .unwrap();
        entered1.wait();

        // While `rx_stalled` is STILL blocked inside `BlockingWaker::wake()`, `logout()` MUST
        // succeed AND `rx_healthy` MUST wake up and receive `SessionChanged { authenticated: false }`!
        tokio::time::timeout(Duration::from_millis(500), engine1.logout())
            .await
            .expect("logout must succeed while rx_stalled is blocked")
            .unwrap();
        assert!(
            tokio::time::timeout(Duration::from_millis(500), healthy_got_false)
                .await
                .expect("healthy subscriber must wake and receive SessionChanged(false) even while first subscriber is stalled")
                .unwrap()
        );
        release1.wait();
        drop(stalled_fut);

        // Finding #2: A stalled subscriber waker triggered by `outbox_worker`'s `TimelineUpdated`
        // MUST NOT stall `outbox_worker` or block `logout()` from joining `outbox_worker`!
        let dir2 = tempfile::tempdir().unwrap();
        let cfg2 = EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            dir2.path().to_path_buf(),
            OidcConfig::default(),
        );
        let engine2 = Arc::new(
            MessengerEngine::new(cfg2, Arc::new(alkemio_auth::InMemorySecureStore::default()))
                .unwrap(),
        );
        engine2
            .login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: actor,
                matrix_user_id: codec.format_user(actor),
                device_id: DeviceId("DEV-R18-2".into()),
                access_token: "tok-r18-2".into(),
                refresh_token: None,
                expires_at_unix_secs: Some(9_999_999_999),
            })
            .await
            .unwrap();
        let mut rx_outbox = engine2.subscribe();
        let entered2 = Arc::new(Barrier::new(2));
        let release2 = Arc::new(Barrier::new(2));
        let waker2 = Waker::from(Arc::new(BlockingWaker {
            entered: entered2.clone(),
            release: release2.clone(),
        }));
        let mut outbox_fut = Box::pin(rx_outbox.recv());
        let mut cx2 = Context::from_waker(&waker2);
        assert!(outbox_fut.as_mut().poll(&mut cx2).is_pending());

        let room_ob = RoomId(Uuid::new_v4());
        let _ = engine2
            .enqueue_text_message(
                room_ob,
                MessageBody {
                    plain: "hello outbox".into(),
                    html: None,
                    mentions: Mentions::default(),
                },
                None,
                None,
            )
            .await
            .unwrap();
        entered2.wait();

        // While `rx_outbox` is parked in `BlockingWaker::wake()`, `logout()` MUST join
        // `outbox_worker` and finish promptly!
        tokio::time::timeout(Duration::from_millis(500), engine2.logout())
            .await
            .expect("logout must not stall joining outbox_worker when an outbox subscriber waker blocks")
            .unwrap();
        release2.wait();
        drop(outbox_fut);

        // Finding #3: Queued `SessionChanged(true)` carries BOTH `lifecycle_seq` AND
        // `session_epoch`, so clearing `active_session_epoch` to 0 immediately invalidates it
        // even before `stop_workers()` completes!
        let mut rx_auth = engine2.subscribe();
        engine2
            .login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: actor,
                matrix_user_id: codec.format_user(actor),
                device_id: DeviceId("DEV-R18-3".into()),
                access_token: "tok-r18-3".into(),
                refresh_token: None,
                expires_at_unix_secs: Some(9_999_999_999),
            })
            .await
            .unwrap();
        // Simulate the exact mid-sign-out window (after `active_session_epoch = 0` and
        // `lifecycle_seq` advance, BEFORE `SessionChanged(false)` is published).
        engine2.active_session_epoch.store(0, Ordering::SeqCst);
        engine2.lifecycle_seq.fetch_add(1, Ordering::SeqCst);
        while let Ok(ev) = rx_auth.try_recv() {
            assert!(
                !matches!(
                    ev,
                    CoreEvent::SessionChanged {
                        authenticated: true
                    }
                ),
                "queued SessionChanged(true) must be rejected immediately once sign-out clears active_session_epoch"
            );
        }

        engine1.force_shutdown().await;
        engine2.force_shutdown().await;
        srv.abort();
    }

    #[test]
    fn wp_m3b_round19_max_blocking_threads_1_runtime_drop_and_inline_fallback_wake() {
        use std::future::Future;
        use std::sync::Barrier;
        use std::task::{Context, Wake, Waker};

        struct BlockingWaker {
            entered: Arc<Barrier>,
            release: Arc<Barrier>,
        }
        impl Wake for BlockingWaker {
            fn wake(self: Arc<Self>) {
                self.entered.wait();
                self.release.wait();
            }
        }

        struct CountingWaker(Arc<AtomicUsize>);
        impl Wake for CountingWaker {
            fn wake(self: Arc<Self>) {
                self.0.fetch_add(1, Ordering::SeqCst);
            }
        }

        // Finding #1: Build a Tokio runtime with `max_blocking_threads(1)` so ANY wake placed on
        // Tokio's blocking pool would block both a second subscriber AND `spawn_blocking` AND
        // runtime drop after `force_shutdown()`!
        let entered = Arc::new(Barrier::new(2));
        let release = Arc::new(Barrier::new(2));
        let dir = tempfile::tempdir().unwrap();
        let base = Url::parse("http://127.0.0.1:9/").unwrap();
        let cfg = EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            dir.path().to_path_buf(),
            OidcConfig::default(),
        );
        let engine = Arc::new(
            MessengerEngine::new(cfg, Arc::new(alkemio_auth::InMemorySecureStore::default()))
                .unwrap(),
        );
        let rt = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .max_blocking_threads(1)
            .enable_all()
            .build()
            .unwrap();

        let (rx_stalled_out, rx_fallback_engine) = rt.block_on(async {
            let mut rx_stalled = engine.subscribe();
            let mut rx_healthy = engine.subscribe();
            let waker = Waker::from(Arc::new(BlockingWaker {
                entered: entered.clone(),
                release: release.clone(),
            }));
            let mut stalled_fut = Box::pin(rx_stalled.recv());
            let mut cx = Context::from_waker(&waker);
            assert!(stalled_fut.as_mut().poll(&mut cx).is_pending());

            let healthy_task = tokio::spawn(async move { rx_healthy.recv().await });
            tokio::task::yield_now().await;

            // Publish an event that wakes BOTH `rx_stalled` and `rx_healthy`.
            let _ = engine
                .events
                .send_for_session(0, CoreEvent::RoomsUpdated(Vec::new()));
            entered.wait();

            // Even with `max_blocking_threads(1)` and `rx_stalled` parked:
            // 1. `rx_healthy` wakes immediately!
            let got = tokio::time::timeout(Duration::from_millis(500), healthy_task)
                .await
                .expect("healthy subscriber must wake even with max_blocking_threads(1)")
                .unwrap()
                .unwrap();
            assert!(matches!(got, CoreEvent::RoomsUpdated(_)));

            // 2. Tokio's single blocking thread is STILL completely free (e.g. for media staging)!
            let blocking_ok = tokio::time::timeout(
                Duration::from_millis(500),
                tokio::task::spawn_blocking(|| 42_u32),
            )
            .await
            .expect("spawn_blocking pool must not be occupied by subscriber wakes")
            .unwrap();
            assert_eq!(blocking_ok, 42);

            // 3. `force_shutdown()` returns immediately!
            tokio::time::timeout(Duration::from_millis(250), engine.force_shutdown())
                .await
                .expect("force_shutdown must return immediately");
            drop(stalled_fut);
            (rx_stalled, engine.clone())
        });
        drop(rx_stalled_out);
        drop(rx_fallback_engine);

        // 4. Dropping the Tokio runtime MUST return immediately without waiting for `release`!
        let drop_started = std::time::Instant::now();
        drop(rt);
        assert!(
            drop_started.elapsed() < Duration::from_millis(500),
            "Tokio runtime drop must not hang on a stalled subscriber waker"
        );
        release.wait();

        // Round 21 Finding #1: Every admitted subscriber owns its own dedicated 1:1 OS wake
        // thread (zero shared fallback queue). Verify BOTH:
        // (a) Two simultaneously stalled blocking subscribers NEVER block each other, a third
        //     healthy subscriber, publishers, or bus closure!
        // (b) When OS thread creation fails, `try_subscribe()` fails explicitly with
        //     `DomainError::Storage`, `subscribe()` returns a closed receiver (never registering
        //     a shared-queue or publisher-thread waker), and healthy subscribers keep working.
        let bus = CoreEventBus::new(
            16,
            Arc::new(AtomicBool::new(false)),
            Arc::new(AtomicU64::new(1)),
            Arc::new(AtomicU64::new(0)),
        );
        let mut rx_stalled_a = bus.try_subscribe().unwrap();
        let entered_a = Arc::new(Barrier::new(2));
        let release_a = Arc::new(Barrier::new(2));
        let waker_a = Waker::from(Arc::new(BlockingWaker {
            entered: entered_a.clone(),
            release: release_a.clone(),
        }));
        let mut fut_a = Box::pin(rx_stalled_a.recv());
        let mut cx_a = Context::from_waker(&waker_a);
        assert!(fut_a.as_mut().poll(&mut cx_a).is_pending());

        let mut rx_stalled_b = bus.try_subscribe().unwrap();
        let entered_b = Arc::new(Barrier::new(2));
        let release_b = Arc::new(Barrier::new(2));
        let waker_b = Waker::from(Arc::new(BlockingWaker {
            entered: entered_b.clone(),
            release: release_b.clone(),
        }));
        let mut fut_b = Box::pin(rx_stalled_b.recv());
        let mut cx_b = Context::from_waker(&waker_b);
        assert!(fut_b.as_mut().poll(&mut cx_b).is_pending());

        let mut rx_healthy = bus.try_subscribe().unwrap();
        let healthy_woken = Arc::new(AtomicUsize::new(0));
        let waker_healthy = Waker::from(Arc::new(CountingWaker(healthy_woken.clone())));
        let mut fut_healthy = Box::pin(rx_healthy.recv());
        let mut cx_healthy = Context::from_waker(&waker_healthy);
        assert!(fut_healthy.as_mut().poll(&mut cx_healthy).is_pending());

        // Simulated OS thread-spawn failure rejects admission instead of sharing a fallback thread.
        bus.fail_spawn.store(true, Ordering::SeqCst);
        assert!(
            matches!(bus.try_subscribe(), Err(DomainError::Storage(_))),
            "try_subscribe must fail explicitly when OS refuses wake-thread creation"
        );
        let mut rx_failed = bus.subscribe();
        assert!(
            matches!(
                rx_failed.try_recv(),
                Err(tokio::sync::broadcast::error::TryRecvError::Closed)
            ),
            "infallible subscribe() fallback must return a closed receiver on thread-spawn failure"
        );
        let mut failed_fut = Box::pin(rx_failed.recv());
        assert!(
            matches!(
                failed_fut.as_mut().poll(&mut cx_healthy),
                std::task::Poll::Ready(Err(tokio::sync::broadcast::error::RecvError::Closed))
            ),
            "closed receiver must immediately return RecvError::Closed without parking a waker"
        );
        drop(failed_fut);
        bus.fail_spawn.store(false, Ordering::SeqCst);

        // Publisher runs OUTSIDE Tokio and returns immediately even though BOTH `rx_stalled_a`
        // and `rx_stalled_b` enter `BlockingWaker::wake()` concurrently!
        let pub_started = std::time::Instant::now();
        let _ = bus.send_for_session(1, CoreEvent::RoomsUpdated(Vec::new()));
        assert!(
            pub_started.elapsed() < Duration::from_millis(200),
            "publisher must never stall on blocking subscriber wakers"
        );
        entered_a.wait();
        entered_b.wait();
        let wake_deadline = std::time::Instant::now() + Duration::from_millis(500);
        while healthy_woken.load(Ordering::SeqCst) == 0 && std::time::Instant::now() < wake_deadline
        {
            std::thread::sleep(Duration::from_millis(5));
        }
        assert_eq!(
            healthy_woken.load(Ordering::SeqCst),
            1,
            "healthy subscriber must wake immediately while multiple other subscribers are stalled"
        );
        assert!(matches!(
            fut_healthy.as_mut().poll(&mut cx_healthy),
            std::task::Poll::Ready(Ok(CoreEvent::RoomsUpdated(_)))
        ));
        release_a.wait();
        release_b.wait();
        assert!(matches!(
            fut_a.as_mut().poll(&mut cx_a),
            std::task::Poll::Ready(Ok(CoreEvent::RoomsUpdated(_)))
        ));
        assert!(matches!(
            fut_b.as_mut().poll(&mut cx_b),
            std::task::Poll::Ready(Ok(CoreEvent::RoomsUpdated(_)))
        ));
        drop(fut_a);
        drop(fut_b);
        drop(fut_healthy);

        // Round 20 Finding #2: Replacing a stored waker in `recv()` AND dropping `CoreEventReceiver`
        // MUST drop the old waker strictly OUTSIDE both `BusInner` and `slot.state` mutexes so a
        // waker whose `Drop` reenters `bus.subscribe()` NEVER deadlocks!
        struct ReentrantDropWaker {
            bus: CoreEventBus,
            dropped: Arc<AtomicUsize>,
        }
        impl Wake for ReentrantDropWaker {
            fn wake(self: Arc<Self>) {}
        }
        impl Drop for ReentrantDropWaker {
            fn drop(&mut self) {
                // Reenter `bus.subscribe()` (acquires `BusInner::lock`) inside `Waker::drop`!
                let _sub = self.bus.subscribe();
                self.dropped.fetch_add(1, Ordering::SeqCst);
            }
        }
        let reentrant_drops = Arc::new(AtomicUsize::new(0));
        let mut rx_reent = bus.subscribe();
        let mut reent_fut = Box::pin(rx_reent.recv());
        {
            let w1 = Waker::from(Arc::new(ReentrantDropWaker {
                bus: bus.clone(),
                dropped: reentrant_drops.clone(),
            }));
            let mut cx1 = Context::from_waker(&w1);
            assert!(reent_fut.as_mut().poll(&mut cx1).is_pending());
        }
        // Poll again with a second waker -> replaces `w1`, dropping `w1` (must NOT deadlock!).
        {
            let w2 = Waker::from(Arc::new(ReentrantDropWaker {
                bus: bus.clone(),
                dropped: reentrant_drops.clone(),
            }));
            let mut cx2 = Context::from_waker(&w2);
            assert!(reent_fut.as_mut().poll(&mut cx2).is_pending());
        }
        assert_eq!(
            reentrant_drops.load(Ordering::SeqCst),
            1,
            "replacing waker in recv() must drop previous waker outside all bus locks"
        );
        drop(reent_fut);
        drop(rx_reent);
        assert_eq!(
            reentrant_drops.load(Ordering::SeqCst),
            2,
            "dropping CoreEventReceiver must drop stored waker outside subscriber mutex"
        );
    }

    #[tokio::test]
    async fn round74_sync_departure_and_explicit_leave_deliver_snapshot_and_abort_inflight_receipt()
    {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;
        use tokio::sync::Notify;

        let codec = MatrixIdCodec::new("alkem.io").unwrap();
        let actor_id = ActorId(Uuid::new_v4());
        let room_leave = RoomId(Uuid::new_v4());
        let room_sync_abort = RoomId(Uuid::new_v4());
        let ev_abort = MessageId(Uuid::new_v4());

        let leave_entered = Arc::new(Notify::new());
        let leave_release = Arc::new(Notify::new());
        let rm_entered = Arc::new(Notify::new());
        let rm_release = Arc::new(Notify::new());

        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let base = Url::parse(&format!("http://{addr}")).unwrap();

        let leave_key = room_leave.0.to_string();
        let abort_key = room_sync_abort.0.to_string();
        let l_in = leave_entered.clone();
        let l_rel = leave_release.clone();
        let r_in = rm_entered.clone();
        let r_rel = rm_release.clone();
        let srv = tokio::spawn(async move {
            loop {
                let Ok((mut socket, _)) = listener.accept().await else {
                    break;
                };
                let leave_key = leave_key.clone();
                let abort_key = abort_key.clone();
                let l_in = l_in.clone();
                let l_rel = l_rel.clone();
                let r_in = r_in.clone();
                let r_rel = r_rel.clone();
                tokio::spawn(async move {
                    let mut raw = Vec::new();
                    let mut tmp = [0u8; 4096];
                    let header_end = loop {
                        let n = socket.read(&mut tmp).await.unwrap_or(0);
                        if n == 0 {
                            return;
                        }
                        raw.extend_from_slice(&tmp[..n]);
                        if let Some(pos) = raw.windows(4).position(|w| w == b"\r\n\r\n") {
                            break pos + 4;
                        }
                    };
                    let header_str = String::from_utf8_lossy(&raw[..header_end]).to_string();
                    let first_line = header_str.lines().next().unwrap_or("");
                    let path = first_line.split_whitespace().nth(1).unwrap_or("");
                    let content_len: usize = header_str
                        .lines()
                        .find_map(|l| {
                            let (k, v) = l.split_once(':')?;
                            k.eq_ignore_ascii_case("content-length")
                                .then(|| v.trim().parse().ok())
                                .flatten()
                        })
                        .unwrap_or(0);
                    while raw.len().saturating_sub(header_end) < content_len {
                        let n = socket.read(&mut tmp).await.unwrap_or(0);
                        if n == 0 {
                            break;
                        }
                        raw.extend_from_slice(&tmp[..n]);
                    }
                    if path.contains("/leave") && path.contains(&leave_key) {
                        l_in.notify_one();
                        l_rel.notified().await;
                    } else if path.contains("/read_markers") && path.contains(&abort_key) {
                        r_in.notify_one();
                        r_rel.notified().await;
                    }
                    let body = "{}";
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                        body.len(),
                        body
                    );
                    let _ = socket.write_all(resp.as_bytes()).await;
                    let _ = socket.shutdown().await;
                });
            }
        });

        let dir = tempfile::tempdir().unwrap();
        let cfg = EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            dir.path().to_path_buf(),
            OidcConfig::default(),
        );
        let engine = Arc::new(
            MessengerEngine::new(cfg, Arc::new(alkemio_auth::InMemorySecureStore::default()))
                .unwrap(),
        );
        engine
            .login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id,
                matrix_user_id: codec.format_user(actor_id),
                device_id: DeviceId("DEV-R74".into()),
                access_token: "tok-r74".into(),
                refresh_token: None,
                expires_at_unix_secs: Some(9_999_999_999),
            })
            .await
            .unwrap();

        let rt = engine.require_runtime().await.unwrap();
        let make_room = |id: RoomId, title: &str| RoomSummary {
            id,
            matrix_room_id: codec.format_room(id),
            kind: RoomKind::Group,
            title: title.into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: "R".into(),
            avatar_color_index: 0,
            unread_count: 1,
            highlight_count: 0,
            last_message_id: None,
            last_message_preview: None,
            last_message_ts_ms: Some(1_000),
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: false,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        };

        let sync_room_summary = make_room(room_sync_abort, "Sync Abort Room");
        rt.store
            .upsert_room(&make_room(room_leave, "Leave Overlap Room"))
            .unwrap();
        rt.store.upsert_room(&sync_room_summary).unwrap();

        // Finding #1: Sliding Sync removes `room_leave` while explicit `leave_room(room_leave)` is
        // in flight. Neither snapshot may be suppressed — subscriber MUST observe `room_leave`
        // absent from `RoomsUpdated` without waiting for another update!
        let mut rx = engine.subscribe();
        let eng_leave = engine.clone();
        let leave_task = tokio::spawn(async move { eng_leave.leave_room(room_leave).await });
        leave_entered.notified().await;

        let departed = reconcile_synced_rooms_with_lifecycle_guards(
            &rt.store,
            &rt.room_reset_state,
            std::slice::from_ref(&sync_room_summary),
            &HashSet::new(),
        )
        .unwrap();
        assert_eq!(departed, vec![room_leave]);
        let (sync_epoch, sync_rooms) = rt
            .store
            .list_conversations_fenced(&ChatFilter::All, false)
            .unwrap();
        let _ =
            engine
                .events
                .send_rooms_snapshot(rt.session_epoch, &rt.store, sync_epoch, sync_rooms);

        leave_release.notify_one();
        leave_task.await.unwrap().unwrap();

        let mut saw_departed_snapshot = false;
        while let Ok(ev) = rx.try_recv() {
            if let CoreEvent::RoomsUpdated(rooms) = ev
                && !rooms.iter().any(|r| r.id == room_leave)
            {
                saw_departed_snapshot = true;
            }
        }
        assert!(
            saw_departed_snapshot,
            "overlapping Sliding Sync departure + explicit leave_room must deliver a RoomsUpdated snapshot without the departed room"
        );

        // Finding #2 (and Round 75 Finding #1): Sliding Sync departure acquires room reset guards
        // (firing `room_reset_rx`) strictly BEFORE committing SQLite deletion, AND if a concurrent
        // `upsert_room` introduces another departing room between scan and commit, SQLite refuses
        // the unguarded deletion (`NeedsGuards`), leaves BOTH rooms intact, acquires the missing
        // guard (firing its `room_reset_rx` BEFORE commit), and only then commits!
        let room_raced = RoomId(Uuid::new_v4());
        let (_seq_abort, _cnt_abort, rx_abort) = rt
            .capture_room_reset_token(room_sync_abort)
            .expect("room_sync_abort token");
        let (_seq_raced, _cnt_raced, rx_raced) = rt
            .capture_room_reset_token(room_raced)
            .expect("room_raced token");

        let eng_mr = engine.clone();
        let mr_task = tokio::spawn(async move {
            eng_mr
                .mark_read(room_sync_abort, ev_abort, false, None)
                .await
        });
        rm_entered.notified().await;

        let mut saw_pre_commit_attempt_0 = false;
        let mut saw_pre_commit_attempt_1 = false;
        let departed_sync = reconcile_synced_rooms_with_lifecycle_guards_hooked(
            &rt.store,
            &rt.room_reset_state,
            &[],
            &HashSet::new(),
            |attempt| {
                if attempt == 0 {
                    // Before SQLite commit on attempt 0: `room_sync_abort` is STILL in SQLite,
                    // yet its cancellation signal has ALREADY fired!
                    assert!(
                        rt.store.get_room(room_sync_abort).unwrap().is_some(),
                        "room_sync_abort must still exist in SQLite before guarded commit"
                    );
                    assert!(
                        rx_abort.has_changed().unwrap(),
                        "room_sync_abort cancellation signal must fire BEFORE SQLite commit"
                    );
                    // Simulate a concurrent `upsert_room` inserting `room_raced` right between the
                    // initial scan and SQLite commit: attempt 0 MUST return `NeedsGuards` without
                    // deleting either room!
                    rt.store
                        .upsert_room(&make_room(room_raced, "Concurrent Upsert Room"))
                        .unwrap();
                    saw_pre_commit_attempt_0 = true;
                } else if attempt == 1 {
                    // On retry attempt 1: BOTH rooms are STILL in SQLite (attempt 0 rolled back
                    // untouched!) AND BOTH cancellation signals have ALREADY fired BEFORE commit!
                    assert!(
                        rt.store.get_room(room_sync_abort).unwrap().is_some(),
                        "NeedsGuards must not commit partial deletion of room_sync_abort"
                    );
                    assert!(
                        rt.store.get_room(room_raced).unwrap().is_some(),
                        "NeedsGuards must not delete unguarded room_raced"
                    );
                    assert!(
                        rx_raced.has_changed().unwrap(),
                        "room_raced cancellation signal must fire BEFORE retry SQLite commit"
                    );
                    saw_pre_commit_attempt_1 = true;
                }
            },
        )
        .unwrap();
        assert!(saw_pre_commit_attempt_0 && saw_pre_commit_attempt_1);
        assert_eq!(departed_sync.len(), 2);
        assert!(departed_sync.contains(&room_sync_abort));
        assert!(departed_sync.contains(&room_raced));

        tokio::time::timeout(std::time::Duration::from_secs(2), mr_task)
            .await
            .expect("Sliding Sync departure must abort stalled /read_markers immediately")
            .unwrap()
            .unwrap();
        rm_release.notify_one();

        engine.force_shutdown().await;
        srv.abort();
    }

    #[tokio::test]
    async fn forward_media_survives_concurrent_cache_eviction_between_lookup_and_staging() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};

        let server_name = "alkem.io".to_string();
        let actor_id = ActorId(Uuid::new_v4());
        let peer_id = ActorId(Uuid::new_v4());
        let room_src = RoomId(Uuid::new_v4());
        let room_dst = RoomId(Uuid::new_v4());
        let codec = alkemio_domain::MatrixIdCodec::new(&server_name).unwrap();

        let cached_media_id = Uuid::new_v4();
        let uncached_media_id = Uuid::new_v4();
        let cached_mxc = format!("mxc://alkem.io/{cached_media_id}");
        let uncached_mxc = format!("mxc://alkem.io/{uncached_media_id}");
        let evictor_mxc_1 = format!("mxc://alkem.io/{}", Uuid::new_v4());
        let evictor_mxc_2 = format!("mxc://alkem.io/{}", Uuid::new_v4());
        let uncached_dl_path =
            format!("/_matrix/client/v1/media/download/alkem.io/{uncached_media_id}");
        let cached_payload: Vec<u8> = b"cached-fwd-payload!!".to_vec(); // 20 bytes
        let uncached_payload: Vec<u8> = b"fresh-download-body!".to_vec(); // 20 bytes
        let evictor_payload: Vec<u8> = b"evictor-cache-entry!".to_vec(); // 20 bytes

        let uploaded_bodies: Arc<StdMutex<Vec<Vec<u8>>>> = Arc::new(StdMutex::new(Vec::new()));
        let uploaded_srv = uploaded_bodies.clone();
        let uncached_srv = uncached_payload.clone();
        let uncached_dl_path_srv = uncached_dl_path.clone();

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let base = Url::parse(&format!("http://{addr}/")).unwrap();

        let srv = tokio::spawn(async move {
            loop {
                let Ok((mut socket, _)) = listener.accept().await else {
                    break;
                };
                let uploaded_srv = uploaded_srv.clone();
                let uncached_srv = uncached_srv.clone();
                let uncached_dl_path_srv = uncached_dl_path_srv.clone();
                tokio::spawn(async move {
                    let mut raw = Vec::new();
                    let mut tmp = [0u8; 4096];
                    let header_end = loop {
                        let n = socket.read(&mut tmp).await.unwrap_or(0);
                        if n == 0 {
                            return;
                        }
                        raw.extend_from_slice(&tmp[..n]);
                        if let Some(pos) = raw.windows(4).position(|w| w == b"\r\n\r\n") {
                            break pos + 4;
                        }
                    };
                    let header_str = String::from_utf8_lossy(&raw[..header_end]).to_string();
                    let first_line = header_str.lines().next().unwrap_or("");
                    let path = first_line.split_whitespace().nth(1).unwrap_or("");
                    let content_len = header_str
                        .lines()
                        .find_map(|l| {
                            let (k, v) = l.split_once(':')?;
                            k.eq_ignore_ascii_case("content-length")
                                .then(|| v.trim().parse::<usize>().ok())
                                .flatten()
                        })
                        .unwrap_or(0);
                    while raw.len() < header_end + content_len {
                        let n = socket.read(&mut tmp).await.unwrap_or(0);
                        if n == 0 {
                            break;
                        }
                        raw.extend_from_slice(&tmp[..n]);
                    }
                    let req_body = raw
                        [header_end..header_end.saturating_add(content_len).min(raw.len())]
                        .to_vec();

                    if path == uncached_dl_path_srv {
                        let headers = format!(
                            "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                            uncached_srv.len()
                        );
                        let _ = socket.write_all(headers.as_bytes()).await;
                        let _ = socket.write_all(&uncached_srv).await;
                    } else if path.starts_with("/_matrix/client/v1/media/download/") {
                        // `cached_mxc` MUST be staged from its already-opened FD, never re-downloaded!
                        let resp = "HTTP/1.1 500 Internal Server Error\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
                        let _ = socket.write_all(resp.as_bytes()).await;
                    } else if path.starts_with("/_matrix/media/v3/upload") {
                        uploaded_srv.lock().unwrap().push(req_body);
                        let resp_body =
                            format!(r#"{{"content_uri":"mxc://alkem.io/{}"}}"#, Uuid::new_v4());
                        let resp = format!(
                            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                            resp_body.len(),
                            resp_body
                        );
                        let _ = socket.write_all(resp.as_bytes()).await;
                    } else if path.contains("/send/m.room.message/") {
                        let resp_body = format!(r#"{{"event_id":"${}"}}"#, Uuid::new_v4());
                        let resp = format!(
                            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                            resp_body.len(),
                            resp_body
                        );
                        let _ = socket.write_all(resp.as_bytes()).await;
                    } else {
                        let resp = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}";
                        let _ = socket.write_all(resp.as_bytes()).await;
                    }
                    let _ = socket.shutdown().await;
                });
            }
        });

        let dir = tempfile::tempdir().unwrap();
        let mut cfg = EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            server_name.clone(),
            dir.path().to_path_buf(),
            OidcConfig::default(),
        );
        // 24-byte media cache cap: a second 20-byte write deterministically evicts & unlinks the first.
        cfg.media_cache_max_bytes = 24;

        let engine = Arc::new(
            MessengerEngine::new(cfg, Arc::new(alkemio_auth::InMemorySecureStore::default()))
                .unwrap(),
        );
        engine
            .login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: server_name.clone(),
                actor_id,
                matrix_user_id: codec.format_user(actor_id),
                device_id: DeviceId("DEVFWD".into()),
                access_token: "fwd-at".into(),
                refresh_token: None,
                expires_at_unix_secs: Some(9_999_999_999),
            })
            .await
            .unwrap();

        let account_dir = account_storage_dir(
            dir.path(),
            &base,
            &base.join("/graphql").unwrap(),
            &server_name,
            actor_id,
        );
        let store = LocalStore::open(&account_dir, 24).unwrap();

        let make_room = |id: RoomId, title: &str| RoomSummary {
            id,
            matrix_room_id: codec.format_room(id),
            kind: RoomKind::Group,
            title: title.into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: "R".into(),
            avatar_color_index: 0,
            unread_count: 0,
            highlight_count: 0,
            last_message_id: None,
            last_message_preview: None,
            last_message_ts_ms: Some(1_000),
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: false,
            is_marked_unread: false,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        };
        store.upsert_room(&make_room(room_src, "Source")).unwrap();
        store.upsert_room(&make_room(room_dst, "Dest")).unwrap();

        let cached_msg_id = MessageId(Uuid::new_v4());
        let uncached_msg_id = MessageId(Uuid::new_v4());
        let make_img_item = |id: MessageId, mxc: String, filename: &str, ts: i64| TimelineItem {
            id,
            matrix_event_id: codec.format_event(id),
            room_id: room_src,
            sender_id: peer_id,
            sender_name: Some("Peer".into()),
            sender_avatar_mxc: None,
            sender_avatar_monogram: "P".into(),
            sender_avatar_color_index: 1,
            sender_is_virtual_contributor: false,
            timestamp_ms: ts,
            content: MessageContent::Image {
                caption: None,
                media: MediaAttachment {
                    mxc_uri: mxc,
                    filename: Some(filename.into()),
                    mime_type: Some("image/png".into()),
                    size_bytes: Some(20),
                    width: Some(10),
                    height: Some(10),
                    duration_ms: None,
                    thumbnail_mxc_uri: None,
                },
            },
            is_edited: false,
            reply_to: None,
            thread_root_id: None,
            thread_summary: None,
            reactions: Vec::new(),
            send_state: SendState::Sent,
            local_echo_id: None,
            server_ts_observed: true,
        };
        store
            .upsert_messages_batch(&[
                make_img_item(cached_msg_id, cached_mxc.clone(), "cached.png", 1_000),
                make_img_item(uncached_msg_id, uncached_mxc.clone(), "uncached.png", 2_000),
            ])
            .unwrap();

        // (1) Cached forward: install explicit barrier AFTER `open_cached_media` and BEFORE
        // `enqueue_media_message_on`, then evict & unlink `cached_path` deterministically.
        let cached_path = store
            .put_cached_media(&cached_mxc, MediaVariant::Original, &cached_payload)
            .unwrap();
        assert!(cached_path.exists());

        let (arrived_tx, arrived_rx) = tokio::sync::oneshot::channel();
        let (resume_tx, resume_rx) = tokio::sync::oneshot::channel();
        *engine.before_media_stage_blocking.lock().unwrap() = Some((arrived_tx, resume_rx));
        let eng_fwd = engine.clone();
        let mut fwd_task = tokio::spawn(async move {
            eng_fwd
                .forward_message(room_src, cached_msg_id, room_dst)
                .await
        });

        // Deterministic signal: `open_cached_media` has returned the open FD and staging has not run yet.
        tokio::select! {
            res = arrived_rx => res.expect("forward_message must reach pre-staging barrier"),
            early = &mut fwd_task => {
                panic!("cached forward_message exited before reaching pre-staging barrier: {early:?}");
            }
        }
        let evictor_path_1 = store
            .put_cached_media(&evictor_mxc_1, MediaVariant::Original, &evictor_payload)
            .unwrap();
        assert!(evictor_path_1.exists());
        assert!(
            !cached_path.exists(),
            "concurrent cache write must have evicted and unlinked cached source file"
        );

        let _ = resume_tx.send(());
        let outbox_cached = fwd_task
            .await
            .unwrap()
            .expect("cached forward must succeed via open FD despite LRU eviction before staging");
        assert!(matches!(outbox_cached.payload, OutboxPayload::Media { .. }));

        // (2) Uncached forward: install explicit barrier AFTER download + `put_cached_media` and
        // BEFORE staging, evict & unlink the newly cached file, and verify staging from in-memory bytes.
        let (arrived2_tx, arrived2_rx) = tokio::sync::oneshot::channel();
        let (resume2_tx, resume2_rx) = tokio::sync::oneshot::channel();
        *engine.before_media_stage_blocking.lock().unwrap() = Some((arrived2_tx, resume2_rx));
        let eng_fwd2 = engine.clone();
        let mut fwd_task2 = tokio::spawn(async move {
            eng_fwd2
                .forward_message(room_src, uncached_msg_id, room_dst)
                .await
        });

        tokio::select! {
            res = arrived2_rx => res.expect("uncached forward_message must reach pre-staging barrier"),
            early = &mut fwd_task2 => {
                panic!("uncached forward_message exited before reaching pre-staging barrier: {early:?}");
            }
        }
        let uncached_cached_path = store
            .get_cached_media(&uncached_mxc, MediaVariant::Original)
            .unwrap()
            .expect("uncached download should have populated cache");
        let evictor_path_2 = store
            .put_cached_media(&evictor_mxc_2, MediaVariant::Original, &evictor_payload)
            .unwrap();
        assert!(evictor_path_2.exists());
        assert!(
            !uncached_cached_path.exists(),
            "evictor write must have unlinked freshly cached download before staging"
        );

        let _ = resume2_tx.send(());
        let outbox_uncached = fwd_task2.await.unwrap().expect(
            "uncached forward must succeed via downloaded bytes despite immediate LRU eviction",
        );
        assert!(matches!(
            outbox_uncached.payload,
            OutboxPayload::Media { .. }
        ));

        // Wait until outbox worker finishes uploading both forwarded items with exact bytes.
        let deadline = tokio::time::Instant::now() + std::time::Duration::from_secs(5);
        loop {
            if uploaded_bodies.lock().unwrap().len() >= 2 {
                break;
            }
            assert!(
                tokio::time::Instant::now() < deadline,
                "timed out waiting for forwarded uploads"
            );
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
        }
        let bodies = uploaded_bodies.lock().unwrap().clone();
        assert!(bodies.contains(&cached_payload));
        assert!(bodies.contains(&uncached_payload));

        engine.force_shutdown().await;
        srv.abort();
    }

    #[tokio::test]
    async fn outgoing_send_and_edit_emit_matrix_to_mention_pills_in_formatted_body() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};

        let server_name = "alkem.io".to_string();
        let actor_id = ActorId(Uuid::new_v4());
        let alice_id = ActorId(Uuid::new_v4());
        let room_id = RoomId(Uuid::new_v4());
        let codec = MatrixIdCodec::new(&server_name).unwrap();
        let alice_mxid = codec.format_user(alice_id);
        let alice_matrix_to = format!("https://matrix.to/#/{alice_mxid}");

        let sent_payloads: Arc<StdMutex<Vec<serde_json::Value>>> =
            Arc::new(StdMutex::new(Vec::new()));
        let sent_srv = sent_payloads.clone();

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let base = Url::parse(&format!("http://{addr}/")).unwrap();

        let srv = tokio::spawn(async move {
            loop {
                let Ok((mut socket, _)) = listener.accept().await else {
                    break;
                };
                let sent_srv = sent_srv.clone();
                tokio::spawn(async move {
                    let mut raw = Vec::new();
                    let mut tmp = [0u8; 4096];
                    let header_end = loop {
                        let n = socket.read(&mut tmp).await.unwrap_or(0);
                        if n == 0 {
                            return;
                        }
                        raw.extend_from_slice(&tmp[..n]);
                        if let Some(pos) = raw.windows(4).position(|w| w == b"\r\n\r\n") {
                            break pos + 4;
                        }
                    };
                    let header_str = String::from_utf8_lossy(&raw[..header_end]).to_string();
                    let first_line = header_str.lines().next().unwrap_or("");
                    let path = first_line.split_whitespace().nth(1).unwrap_or("");
                    let content_len = header_str
                        .lines()
                        .find_map(|l| {
                            let (k, v) = l.split_once(':')?;
                            k.eq_ignore_ascii_case("content-length")
                                .then(|| v.trim().parse::<usize>().ok())
                                .flatten()
                        })
                        .unwrap_or(0);
                    while raw.len() < header_end + content_len {
                        let n = socket.read(&mut tmp).await.unwrap_or(0);
                        if n == 0 {
                            break;
                        }
                        raw.extend_from_slice(&tmp[..n]);
                    }
                    let body_bytes =
                        &raw[header_end..header_end.saturating_add(content_len).min(raw.len())];
                    if path.contains("/send/m.room.message/") {
                        if let Ok(json_body) =
                            serde_json::from_slice::<serde_json::Value>(body_bytes)
                        {
                            sent_srv.lock().unwrap().push(json_body);
                        }
                        let resp_body = format!(r#"{{"event_id":"${}"}}"#, Uuid::new_v4());
                        let resp = format!(
                            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                            resp_body.len(),
                            resp_body
                        );
                        let _ = socket.write_all(resp.as_bytes()).await;
                    } else {
                        let resp = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}";
                        let _ = socket.write_all(resp.as_bytes()).await;
                    }
                    let _ = socket.shutdown().await;
                });
            }
        });

        let dir = tempfile::tempdir().unwrap();
        let cfg = EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            server_name.clone(),
            dir.path().to_path_buf(),
            OidcConfig::default(),
        );
        let engine = Arc::new(
            MessengerEngine::new(cfg, Arc::new(alkemio_auth::InMemorySecureStore::default()))
                .unwrap(),
        );
        engine
            .login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: server_name.clone(),
                actor_id,
                matrix_user_id: codec.format_user(actor_id),
                device_id: DeviceId("DEVMENT".into()),
                access_token: "ment-at".into(),
                refresh_token: None,
                expires_at_unix_secs: Some(9_999_999_999),
            })
            .await
            .unwrap();

        let account_dir = account_storage_dir(
            dir.path(),
            &base,
            &base.join("/graphql").unwrap(),
            &server_name,
            actor_id,
        );
        let store = LocalStore::open(&account_dir, 1024 * 1024).unwrap();
        store
            .upsert_room(&RoomSummary {
                id: room_id,
                matrix_room_id: codec.format_room(room_id),
                kind: RoomKind::Group,
                title: "Mentions Room".into(),
                topic: None,
                avatar_mxc: None,
                avatar_monogram: "MR".into(),
                avatar_color_index: 0,
                unread_count: 0,
                highlight_count: 0,
                last_message_id: None,
                last_message_preview: None,
                last_message_ts_ms: Some(1_000),
                typing_actors: vec![],
                typing_names: Vec::new(),
                is_pinned: false,
                is_muted: false,
                is_archived: false,
                is_marked_unread: false,
                draft_text: None,
                peer_presence: None,
                fully_read_event_id: None,
                fully_read_up_to_ts_ms: None,
                peer_read_event_id: None,
                peer_read_up_to_ts_ms: None,
                direct_peer_id: None,
                is_virtual_contributor: false,
                active_call_id: None,
                active_call_participants: vec![],
                active_call_memberships: vec![],
                folder_ids: Vec::new(),
                context: None,
                capabilities: alkemio_domain::RoomCapabilities::default(),
            })
            .unwrap();
        store
            .upsert_actor_profiles(&[ObservedActorProfile {
                actor_id: alice_id,
                display_name: Some("Alice Smith".into()),
                avatar_mxc: None,
            }])
            .unwrap();

        let anna_id = ActorId(Uuid::new_v4());
        let anna_mxid = codec.format_user(anna_id);
        let anna_matrix_to = format!("https://matrix.to/#/{anna_mxid}");

        let send_plain = "@Anna Smith and @Alice Smith, please review!";
        let second_start = send_plain.find("@Alice Smith").unwrap();
        let item = engine
            .enqueue_text_message_with_mention_spans(
                room_id,
                MessageBody {
                    plain: send_plain.into(),
                    html: None,
                    mentions: Mentions {
                        user_ids: vec![anna_id, alice_id],
                        room: false,
                    },
                },
                &[
                    MentionSpan {
                        start_byte: 0,
                        end_byte: "@Anna".len(),
                        actor_id: anna_id,
                    },
                    MentionSpan {
                        start_byte: second_start,
                        end_byte: second_start + "@Alice Smith".len(),
                        actor_id: alice_id,
                    },
                ],
                None,
                None,
            )
            .await
            .unwrap();
        let expected_send_html = format!(
            "<p><a href=\"{anna_matrix_to}\">@Anna</a> Smith and <a href=\"{alice_matrix_to}\">@Alice Smith</a>, please review!</p>"
        );
        match &item.payload {
            OutboxPayload::Text { body, .. } => {
                assert_eq!(body.html.as_deref(), Some(expected_send_html.as_str()));
            }
            other => panic!("expected Text payload, got {other:?}"),
        }

        // Wait for outbox worker to send initial message, then edit it with a mention span too.
        let deadline = tokio::time::Instant::now() + std::time::Duration::from_secs(5);
        loop {
            if !sent_payloads.lock().unwrap().is_empty() {
                break;
            }
            assert!(tokio::time::Instant::now() < deadline);
            tokio::time::sleep(std::time::Duration::from_millis(15)).await;
        }
        let target_id = MessageId(Uuid::new_v4());
        let edit_plain = "Updated for @Alice Smith";
        let edit_start = edit_plain.find("@Alice Smith").unwrap();
        engine
            .edit_message_with_mention_spans(
                room_id,
                target_id,
                MessageBody {
                    plain: edit_plain.into(),
                    html: None,
                    mentions: Mentions {
                        user_ids: vec![alice_id],
                        room: false,
                    },
                },
                &[MentionSpan {
                    start_byte: edit_start,
                    end_byte: edit_start + "@Alice Smith".len(),
                    actor_id: alice_id,
                }],
            )
            .await
            .unwrap();

        let profile_edit_plain = "See Anna and skip bad";
        let profile_start = profile_edit_plain.find("Anna").unwrap();
        let bad_start = profile_edit_plain.find("bad").unwrap();
        engine
            .edit_message_with_rich_spans(
                room_id,
                target_id,
                MessageBody {
                    plain: profile_edit_plain.into(),
                    html: None,
                    mentions: Mentions::default(),
                },
                &[],
                &[
                    PreservedLinkSpan {
                        start_byte: profile_start,
                        end_byte: profile_start + "Anna".len(),
                        url: anna_matrix_to.clone(),
                    },
                    PreservedLinkSpan {
                        start_byte: bad_start,
                        end_byte: bad_start + "bad".len(),
                        url: "javascript:alert(1)".into(),
                    },
                ],
            )
            .await
            .unwrap();

        let payloads = sent_payloads.lock().unwrap().clone();
        assert_eq!(payloads.len(), 3);
        assert_eq!(payloads[0]["format"], "org.matrix.custom.html");
        assert_eq!(payloads[0]["formatted_body"], expected_send_html);
        assert_eq!(
            payloads[0]["m.mentions"]["user_ids"],
            serde_json::json!([anna_mxid, alice_mxid])
        );
        assert_eq!(
            payloads[1]["m.new_content"]["format"],
            "org.matrix.custom.html"
        );
        assert_eq!(
            payloads[1]["m.new_content"]["formatted_body"],
            format!("<p>Updated for <a href=\"{alice_matrix_to}\">@Alice Smith</a></p>")
        );
        assert_eq!(
            payloads[2]["m.new_content"]["format"],
            "org.matrix.custom.html"
        );
        assert_eq!(
            payloads[2]["m.new_content"]["formatted_body"],
            format!("<p>See <a href=\"{anna_matrix_to}\">Anna</a> and skip bad</p>")
        );
        assert!(payloads[2].get("m.mentions").is_none());

        engine.force_shutdown().await;
        srv.abort();
    }

    #[tokio::test]
    async fn archive_lock_deterministically_serializes_archive_unarchive_and_cache_miss() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;

        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let base = Url::parse(&format!("http://127.0.0.1:{port}")).unwrap();

        let me = ActorId(Uuid::new_v4());
        let peer_direct = ActorId(Uuid::new_v4());
        let peer_uncached = ActorId(Uuid::new_v4());
        let peer_stale_direct = ActorId(Uuid::new_v4());
        let room_id = RoomId(Uuid::new_v4());
        let room_uncached = RoomId(Uuid::new_v4());
        let room_stale_direct = RoomId(Uuid::new_v4());
        let room_cache_miss = RoomId(Uuid::new_v4());
        let codec = alkemio_domain::MatrixIdCodec::new("alkem.io").unwrap();
        let peer_uncached_mxid = codec.format_user(peer_uncached);
        let room_uncached_mxid = codec.format_room(room_uncached);
        let peer_stale_mxid = codec.format_user(peer_stale_direct);
        let room_stale_mxid = codec.format_room(room_stale_direct);
        let room_stale_str = room_stale_direct.0.to_string();
        let room_cache_miss_str = room_cache_miss.0.to_string();

        let ops: Arc<StdMutex<Vec<String>>> = Arc::new(StdMutex::new(Vec::new()));
        let put_miss_entered = Arc::new(tokio::sync::Notify::new());
        let release_put_miss = Arc::new(tokio::sync::Notify::new());
        let put_entered = Arc::new(tokio::sync::Notify::new());
        let delete_entered = Arc::new(tokio::sync::Notify::new());
        let release_delete = Arc::new(tokio::sync::Notify::new());

        let ops_s = ops.clone();
        let put_miss_entered_s = put_miss_entered.clone();
        let release_put_miss_s = release_put_miss.clone();
        let put_entered_s = put_entered.clone();
        let delete_entered_s = delete_entered.clone();
        let release_delete_s = release_delete.clone();
        let peer_uncached_mxid_s = peer_uncached_mxid.clone();
        let room_uncached_mxid_s = room_uncached_mxid.clone();
        let peer_stale_mxid_s = peer_stale_mxid.clone();
        let room_stale_mxid_s = room_stale_mxid.clone();
        let room_stale_str_s = room_stale_str.clone();
        let room_cache_miss_str_s = room_cache_miss_str.clone();

        let srv = tokio::spawn(async move {
            loop {
                let Ok((mut socket, _)) = listener.accept().await else {
                    break;
                };
                let ops = ops_s.clone();
                let put_miss_entered = put_miss_entered_s.clone();
                let release_put_miss = release_put_miss_s.clone();
                let put_entered = put_entered_s.clone();
                let delete_entered = delete_entered_s.clone();
                let release_delete = release_delete_s.clone();
                let peer_uncached_mxid = peer_uncached_mxid_s.clone();
                let room_uncached_mxid = room_uncached_mxid_s.clone();
                let peer_stale_mxid = peer_stale_mxid_s.clone();
                let room_stale_mxid = room_stale_mxid_s.clone();
                let room_stale_str = room_stale_str_s.clone();
                let room_cache_miss_str = room_cache_miss_str_s.clone();
                tokio::spawn(async move {
                    let mut buf = [0u8; 4096];
                    let n = socket.read(&mut buf).await.unwrap_or(0);
                    if n == 0 {
                        return;
                    }
                    let raw = String::from_utf8_lossy(&buf[..n]);
                    let first_line = raw.lines().next().unwrap_or("");
                    let (status, body) = if first_line.starts_with("POST ")
                        && first_line.contains("/createRoom")
                    {
                        (
                            "403 Forbidden",
                            r#"{"errcode":"M_FORBIDDEN","error":"direct conversation already exists"}"#
                                .to_string(),
                        )
                    } else if first_line.starts_with("GET ")
                        && first_line.contains("/account_data/m.direct")
                    {
                        (
                            "200 OK",
                            serde_json::json!({
                                peer_uncached_mxid: [room_uncached_mxid],
                                peer_stale_mxid: [room_stale_mxid],
                            })
                            .to_string(),
                        )
                    } else if first_line.starts_with("PUT ")
                        && first_line.contains("/tags/m.lowpriority")
                    {
                        if first_line.contains(&room_cache_miss_str) {
                            put_miss_entered.notify_one();
                            release_put_miss.notified().await;
                        } else {
                            put_entered.notify_one();
                        }
                        ops.lock().unwrap().push("PUT".into());
                        ("200 OK", "{}".into())
                    } else if first_line.starts_with("DELETE ")
                        && first_line.contains("/tags/m.lowpriority")
                    {
                        if first_line.contains(&room_stale_str) {
                            (
                                "403 Forbidden",
                                r#"{"errcode":"M_FORBIDDEN","error":"not a member"}"#.to_string(),
                            )
                        } else {
                            ops.lock().unwrap().push("DELETE_START".into());
                            delete_entered.notify_one();
                            release_delete.notified().await;
                            ops.lock().unwrap().push("DELETE_DONE".into());
                            ("200 OK", "{}".into())
                        }
                    } else {
                        ("200 OK", "{}".into())
                    };
                    let resp = format!(
                        "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                        body.len()
                    );
                    let _ = socket.write_all(resp.as_bytes()).await;
                });
            }
        });

        let tmp = tempfile::tempdir().unwrap();
        let config = EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            tmp.path().to_path_buf(),
            OidcConfig::default(),
        );
        let engine = Arc::new(
            MessengerEngine::new(
                config,
                Arc::new(alkemio_auth::InMemorySecureStore::default()),
            )
            .unwrap(),
        );
        engine
            .login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: me,
                matrix_user_id: codec.format_user(me),
                device_id: DeviceId(Uuid::new_v4().to_string()),
                access_token: "tok-det-archive".into(),
                refresh_token: None,
                expires_at_unix_secs: Some(9_999_999_999),
            })
            .await
            .unwrap();

        let rt = engine.require_runtime().await.unwrap();
        let make_dm = |id: RoomId, archived: bool| RoomSummary {
            id,
            matrix_room_id: codec.format_room(id),
            kind: RoomKind::Direct,
            title: "Maya".into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: "MA".into(),
            avatar_color_index: 0,
            unread_count: 0,
            highlight_count: 0,
            last_message_id: None,
            last_message_preview: None,
            last_message_ts_ms: Some(1_000),
            typing_actors: vec![],
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: false,
            is_archived: archived,
            is_marked_unread: false,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: vec![],
            active_call_memberships: vec![],
            folder_ids: Vec::new(),
            context: None,
            capabilities: alkemio_domain::RoomCapabilities::default(),
        };

        let wait_notify = Arc::new(tokio::sync::Notify::new());
        *rt.archive_lock_wait_notify.lock().unwrap() = Some(wait_notify.clone());

        // A. Queued `set_room_archived` captures `initial_gen` BEFORE waiting on `archive_op_lock`;
        //    if the room leaves & rejoins while waiting, `set_room_archived` aborts with
        //    `Unavailable`, sends ZERO `PUT`, and leaves the rejoined active room untouched.
        rt.store.upsert_room(&make_dm(room_id, false)).unwrap();
        let held = rt.archive_op_lock(room_id).lock_owned().await;
        let engine_a = engine.clone();
        let mut arch_task =
            tokio::spawn(async move { engine_a.set_room_archived(room_id, true).await });
        tokio::select! {
            _ = wait_notify.notified() => {}
            res = &mut arch_task => panic!("arch_task exited before archive_op_lock: {res:?}"),
        }
        assert!(
            ops.lock().unwrap().is_empty(),
            "PUT must not fire while archive_op_lock is held"
        );
        rt.store.remove_room_locally(room_id).unwrap();
        rt.store.upsert_room(&make_dm(room_id, false)).unwrap();
        drop(held);
        assert!(matches!(
            arch_task.await.unwrap(),
            Err(DomainError::Unavailable(_))
        ));
        assert!(ops.lock().unwrap().is_empty());
        assert!(!rt.store.get_room(room_id).unwrap().unwrap().is_archived);

        // B. Uncached `m.direct` fallback queued behind `archive_op_lock` skips `DELETE` if the
        //    room enters cache with a newer explicit Archive (`archive_rev > 0`) before lock grant.
        let held_u = rt.archive_op_lock(room_uncached).lock_owned().await;
        let engine_b = engine.clone();
        let mut open_u =
            tokio::spawn(async move { engine_b.open_or_create_direct(peer_uncached).await });
        tokio::select! {
            _ = wait_notify.notified() => {}
            res = &mut open_u => panic!("open_u exited before archive_op_lock: {res:?}"),
        }
        rt.store
            .upsert_room(&make_dm(room_uncached, false))
            .unwrap();
        rt.store.set_room_archived(room_uncached, true).unwrap();
        drop(held_u);
        assert_eq!(open_u.await.unwrap().unwrap(), room_uncached);
        assert!(
            ops.lock().unwrap().is_empty(),
            "uncached m.direct fallback must skip DELETE after room received newer Archive"
        );
        assert!(
            rt.store
                .get_room(room_uncached)
                .unwrap()
                .unwrap()
                .is_archived
        );

        // C. A concurrent `set_room_archived(true)` (`PUT`) waits for an active in-flight
        //    automatic unarchive `DELETE` triggered by `open_or_create_direct`, so a delayed
        //    automatic unarchive can never land on the server after a newer `Archive` request.
        *rt.archive_lock_wait_notify.lock().unwrap() = None;
        let mut archived_dm = make_dm(room_id, true);
        archived_dm.direct_peer_id = Some(peer_direct);
        rt.store.upsert_room(&archived_dm).unwrap();
        let engine_del = engine.clone();
        let mut del_task =
            tokio::spawn(async move { engine_del.open_or_create_direct(peer_direct).await });
        tokio::select! {
            _ = delete_entered.notified() => {}
            res = &mut del_task => panic!("del_task exited before DELETE: {res:?}"),
        }
        let put_wait_notify = Arc::new(tokio::sync::Notify::new());
        *rt.archive_lock_wait_notify.lock().unwrap() = Some(put_wait_notify.clone());
        let engine_c = engine.clone();
        let mut put_task =
            tokio::spawn(async move { engine_c.set_room_archived(room_id, true).await });
        tokio::select! {
            _ = put_wait_notify.notified() => {}
            res = &mut put_task => panic!("put_task exited before archive_op_lock: {res:?}"),
        }
        let probe_client = reqwest::Client::new();
        let ping_url = base.join("/_test/ping").unwrap();
        for _ in 0..5 {
            tokio::select! {
                biased;
                _ = put_entered.notified() => {
                    panic!("PUT fired while open_or_create_direct DELETE still held archive_op_lock")
                }
                res = &mut put_task => {
                    panic!("put_task finished while DELETE still held archive_op_lock: {res:?}")
                }
                resp = probe_client.get(ping_url.clone()).send() => {
                    assert!(resp.unwrap().status().is_success());
                }
            }
        }
        assert_eq!(*ops.lock().unwrap(), vec!["DELETE_START"]);
        release_delete.notify_one();
        assert_eq!(del_task.await.unwrap().unwrap(), room_id);
        put_task.await.unwrap().unwrap();
        assert_eq!(
            *ops.lock().unwrap(),
            vec!["DELETE_START", "DELETE_DONE", "PUT"]
        );
        assert!(rt.store.get_room(room_id).unwrap().unwrap().is_archived);
        *rt.archive_lock_wait_notify.lock().unwrap() = None;

        // D. Cache miss in `set_room_archived` (`locked_fence == None`) never performs an unfenced
        //    SQLite write if the room enters cache while `PUT` is in flight.
        ops.lock().unwrap().clear();
        let engine_d = engine.clone();
        let mut miss_task =
            tokio::spawn(async move { engine_d.set_room_archived(room_cache_miss, true).await });
        tokio::select! {
            _ = put_miss_entered.notified() => {}
            res = &mut miss_task => panic!("miss_task exited before PUT: {res:?}"),
        }
        rt.store
            .upsert_room(&make_dm(room_cache_miss, false))
            .unwrap();
        release_put_miss.notify_one();
        miss_task.await.unwrap().unwrap();
        assert!(
            !rt.store
                .get_room(room_cache_miss)
                .unwrap()
                .unwrap()
                .is_archived,
            "cache-miss set_room_archived must not perform an unfenced SQLite write"
        );

        // E. A stale `m.direct` room that departed before unarchive (`403 M_FORBIDDEN`) fails
        //    with `Unavailable` instead of returning a dead room ID that strands New Chat.
        assert!(matches!(
            engine.open_or_create_direct(peer_stale_direct).await,
            Err(DomainError::Unavailable(_))
        ));

        engine.force_shutdown().await;
        srv.abort();
    }

    #[test]
    fn wire_chat_folders_document_matches_server_go_348_strict_schema_and_roundtrips() {
        use serde_json::Value;

        let dir_a = tempfile::tempdir().unwrap();
        let store = LocalStore::open(dir_a.path(), 1024 * 1024).unwrap();
        let created = store
            .create_chat_folder(
                ChatFolderId("clients".into()),
                "Clients".into(),
                Some("💼".into()),
                &[],
            )
            .unwrap();
        let doomed = store
            .create_chat_folder(
                ChatFolderId("temporary".into()),
                "Temporary".into(),
                None,
                &[],
            )
            .unwrap();
        store.delete_chat_folder(&doomed.id).unwrap();

        let exported = store.export_chat_folder_definitions().unwrap();
        let wire = build_wire_chat_folders_document(&exported);
        let json = serde_json::to_value(&wire).unwrap();

        // Top-level additionalProperties: false check (only version, folders, optional deleted_ids).
        let top = json.as_object().unwrap();
        for key in top.keys() {
            assert!(
                matches!(key.as_str(), "version" | "folders" | "deleted_ids"),
                "unexpected top-level key in io.alkemio.chat_folders: {key}"
            );
        }
        assert_eq!(top.get("version").and_then(Value::as_u64), Some(1));

        let folders = top.get("folders").and_then(Value::as_array).unwrap();
        let mut seen_ids = HashSet::new();
        for f in folders {
            let obj = f.as_object().unwrap();
            for key in obj.keys() {
                assert!(
                    matches!(
                        key.as_str(),
                        "id" | "kind"
                            | "title"
                            | "icon"
                            | "position"
                            | "is_hidden"
                            | "shows_unread_count"
                    ),
                    "unexpected folder key in io.alkemio.chat_folders: {key}"
                );
            }
            let id = obj.get("id").and_then(Value::as_str).unwrap();
            assert!(seen_ids.insert(id.to_string()), "duplicate folder id: {id}");
            let kind = obj.get("kind").and_then(Value::as_str).unwrap();
            if kind == "custom" {
                assert!(
                    obj.get("title")
                        .and_then(Value::as_str)
                        .is_some_and(|t| !t.is_empty()),
                    "custom folder must carry non-empty title"
                );
            } else {
                assert!(
                    !obj.contains_key("title"),
                    "built-in folder must omit title"
                );
            }
        }
        let client_entry = folders
            .iter()
            .find(|f| f.get("id").and_then(Value::as_str) == Some(created.id.as_str()))
            .expect("custom folder exported");
        assert_eq!(client_entry.get("icon").and_then(Value::as_str), Some("💼"));
        assert_eq!(
            top.get("deleted_ids").and_then(Value::as_array),
            Some(&vec![Value::String(doomed.id.0.clone())])
        );

        // Round-trip into a second device's store, verify idempotency + cross-device edit/tombstone.
        let dir_b = tempfile::tempdir().unwrap();
        let store_b = LocalStore::open(dir_b.path(), 1024 * 1024).unwrap();
        assert!(apply_wire_chat_folders_document(&store_b, &json).unwrap());
        assert!(!apply_wire_chat_folders_document(&store_b, &json).unwrap());
        let b_folders = store_b.list_chat_folders().unwrap();
        let b_clients = b_folders
            .iter()
            .find(|s| s.folder.id == created.id)
            .expect("clients synced to device B");
        assert_eq!(b_clients.folder.title.as_deref(), Some("Clients"));
        assert_eq!(b_clients.folder.icon_emoji.as_deref(), Some("💼"));
        assert!(
            !b_folders.iter().any(|s| s.folder.id == doomed.id),
            "deleted folder must stay tombstoned on device B"
        );
    }

    #[test]
    fn chat_folder_backfill_seeds_human_names_only_and_never_uuids() {
        use alkemio_domain::is_human_custom_folder_title;

        assert!(!is_human_custom_folder_title("abc", None));
        assert!(!is_human_custom_folder_title("abc", Some("   ")));
        assert!(is_human_custom_folder_title("clients", Some("Clients")));
        assert!(!is_human_custom_folder_title(
            "f-1",
            Some("550e8400-e29b-41d4-a716-446655440000")
        ));
        assert!(!is_human_custom_folder_title(
            "f_550e8400e29b41d4a716446655440000",
            Some("F 550e8400e29b41d4a716446655440000")
        ));
        assert!(is_human_custom_folder_title(
            "f_550e8400e29b41d4a716446655440000",
            Some("Alkemio")
        ));

        // 2-device reproduction: Device A (iOS) discovered folder F via room tag (so its local
        // fallback title is `"F <32-hex>"`) PLUS a named folder `"Personal"`. Device A uploads
        // its wire doc -> F MUST be omitted from the wire doc while `"Personal"` is uploaded.
        let folder_f_id = "f_550e8400e29b41d4a716446655440000";
        let folder_f_fallback_title = "F 550e8400e29b41d4a716446655440000";
        let dir_ios = tempfile::tempdir().unwrap();
        let store_ios = LocalStore::open(dir_ios.path(), 1024 * 1024).unwrap();
        store_ios
            .create_chat_folder(
                ChatFolderId(folder_f_id.into()),
                folder_f_fallback_title.into(),
                None,
                &[],
            )
            .unwrap();
        assert!(
            !has_backfillable_local_chat_folders(&store_ios),
            "UUID-only folder alone must never trigger backfill"
        );
        store_ios
            .create_chat_folder(
                ChatFolderId("f-personal".into()),
                "Personal".into(),
                None,
                &[],
            )
            .unwrap();
        assert!(has_backfillable_local_chat_folders(&store_ios));

        let ios_wire =
            build_wire_chat_folders_document(&store_ios.export_chat_folder_definitions().unwrap());
        let ios_json = serde_json::to_value(&ios_wire).unwrap();
        assert!(
            !ios_wire.folders.iter().any(|f| f.id == folder_f_id),
            "unnamed UUID folder must be omitted from uploaded wire document"
        );
        assert!(
            ios_wire
                .folders
                .iter()
                .any(|f| f.id == "f-personal" && f.title.as_deref() == Some("Personal"))
        );

        // Device B (Mac) has folder F named "Work". Applying iOS's snapshot imports "Personal"
        // while preserving Mac's "Work" title, AND detects that "Work" is missing from remote.
        let dir_mac = tempfile::tempdir().unwrap();
        let store_mac = LocalStore::open(dir_mac.path(), 1024 * 1024).unwrap();
        store_mac
            .create_chat_folder(ChatFolderId(folder_f_id.into()), "Work".into(), None, &[])
            .unwrap();
        apply_wire_chat_folders_document(&store_mac, &ios_json).unwrap();
        let mac_folders = store_mac.list_chat_folders().unwrap();
        assert_eq!(
            mac_folders
                .iter()
                .find(|s| s.folder.id.as_str() == folder_f_id)
                .and_then(|s| s.folder.title.as_deref()),
            Some("Work")
        );
        assert_eq!(
            mac_folders
                .iter()
                .find(|s| s.folder.id.as_str() == "f-personal")
                .and_then(|s| s.folder.title.as_deref()),
            Some("Personal")
        );
        assert!(remote_doc_missing_local_named_custom_folders(
            &store_mac, &ios_json
        ));

        // Even if a hostile/legacy remote doc explicitly sends a UUID title for F, applying it
        // onto Mac MUST preserve Mac's human-authored title "Work".
        let legacy_uuid_remote = serde_json::json!({
            "version": 1,
            "folders": [{
                "id": folder_f_id,
                "kind": "custom",
                "title": folder_f_id,
                "position": 4
            }],
            "deleted_ids": []
        });
        apply_wire_chat_folders_document(&store_mac, &legacy_uuid_remote).unwrap();
        assert_eq!(
            store_mac
                .list_chat_folders()
                .unwrap()
                .iter()
                .find(|s| s.folder.id.as_str() == folder_f_id)
                .and_then(|s| s.folder.title.as_deref()),
            Some("Work")
        );

        // Mac backfills -> iOS applies Mac's wire doc -> iOS's UUID folder F becomes "Work"!
        let mac_wire =
            build_wire_chat_folders_document(&store_mac.export_chat_folder_definitions().unwrap());
        let mac_json = serde_json::to_value(&mac_wire).unwrap();
        assert!(!remote_doc_missing_local_named_custom_folders(
            &store_mac, &mac_json
        ));
        apply_wire_chat_folders_document(&store_ios, &mac_json).unwrap();
        assert_eq!(
            store_ios
                .list_chat_folders()
                .unwrap()
                .iter()
                .find(|s| s.folder.id.as_str() == folder_f_id)
                .and_then(|s| s.folder.title.as_deref()),
            Some("Work")
        );

        // Remote doc tombstoning F or unsupported version 2 -> must NOT backfill.
        let remote_deleted = serde_json::json!({
            "version": 1,
            "folders": [],
            "deleted_ids": [folder_f_id, "f-personal"]
        });
        assert!(!remote_doc_missing_local_named_custom_folders(
            &store_mac,
            &remote_deleted
        ));
        let remote_v2 = serde_json::json!({
            "version": 2,
            "folders": [],
            "deleted_ids": []
        });
        assert!(!remote_doc_missing_local_named_custom_folders(
            &store_mac, &remote_v2
        ));
    }

    #[test]
    fn build_notification_body_humanizes_markdown_links_and_preserves_plain_text() {
        assert_eq!(
            build_notification_body(
                Some(
                    "Hi [@Anthony van der Kroft](https://alkem.io/user/anthony-vanderkroft) and [@Bruce Lam](https://alkem.io/user/bruce-lam)!"
                ),
                None,
                None,
            ),
            "Hi @Anthony van der Kroft and @Bruce Lam!"
        );
        assert_eq!(
            build_notification_body(
                Some(
                    "Updated [Space Alpha](/spaces/alpha) and [Rust](https://en.wikipedia.org/wiki/Rust_(programming_language))"
                ),
                None,
                None,
            ),
            "Updated Space Alpha and Rust"
        );
        assert_eq!(
            build_notification_body(
                Some("![Roadmap](https://alkem.io/img.png) + ![](https://alkem.io/empty.png)"),
                None,
                None,
            ),
            "Roadmap + Image"
        );
        // Non-URL parenthesized text and malformed brackets stay intact.
        assert_eq!(
            build_notification_body(Some("[TODO](check later) and [unclosed 🚀"), None, None,),
            "[TODO](check later) and [unclosed 🚀"
        );
        assert_eq!(
            build_notification_body(None, Some("IMAGE"), Some("Design")),
            "Shared an image"
        );
    }

    #[tokio::test]
    async fn start_sync_tears_down_expired_session_and_emits_session_changed_false() {
        let dir = tempfile::tempdir().unwrap();
        let secure_store = Arc::new(alkemio_auth::InMemorySecureStore::default());
        let base = Url::parse("http://127.0.0.1:9").unwrap();
        let engine = MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                dir.path().to_path_buf(),
                OidcConfig::default(),
            ),
            secure_store.clone(),
        )
        .unwrap();

        let actor = ActorId(Uuid::new_v4());
        let mut rx = engine.subscribe();
        engine
            .login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: actor,
                matrix_user_id: format!("@{}:alkem.io", actor.0),
                device_id: DeviceId("dev-expired-core".into()),
                access_token: "expired-at".into(),
                refresh_token: None,
                expires_at_unix_secs: Some(1),
            })
            .await
            .unwrap();

        engine.start_sync().await.unwrap();

        let saw_session_false = tokio::time::timeout(Duration::from_secs(5), async {
            loop {
                match rx.recv().await {
                    Ok(CoreEvent::SessionChanged {
                        authenticated: false,
                    }) => return true,
                    Ok(_) => continue,
                    Err(_) => return false,
                }
            }
        })
        .await
        .expect("timed out waiting for SessionChanged(false)");
        assert!(saw_session_false);
        assert!(
            engine.tokens.current_session().await.is_none(),
            "expired session must be cleared from TokenManager"
        );
        assert!(
            engine.runtime.read().await.is_none(),
            "expired session must clear active runtime"
        );
        engine.force_shutdown().await;
    }

    #[tokio::test]
    async fn set_room_muted_writes_push_rule_and_syncs_m_push_rules_from_server() {
        let dir = tempfile::tempdir().unwrap();
        let me = ActorId(Uuid::new_v4());
        let room_a = RoomId(Uuid::new_v4());
        let room_b = RoomId(Uuid::new_v4());
        let codec = MatrixIdCodec::new("alkem.io").unwrap();
        let room_a_wire = codec.format_room(room_a);
        let room_b_wire = codec.format_room(room_b);
        let fail_next_put = Arc::new(AtomicBool::new(true));
        let fail_next_put_srv = fail_next_put.clone();
        let seen_requests = Arc::new(StdMutex::new(Vec::<(String, String, String)>::new()));
        let seen_requests_srv = seen_requests.clone();
        let sync_tick = Arc::new(AtomicU64::new(0));
        let sync_tick_srv = sync_tick.clone();

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let base = Url::parse(&format!("http://{addr}")).unwrap();
        tokio::spawn(async move {
            use tokio::io::{AsyncReadExt, AsyncWriteExt};
            loop {
                let Ok((mut socket, _)) = listener.accept().await else {
                    break;
                };
                let fail_next_put_srv = fail_next_put_srv.clone();
                let seen_requests_srv = seen_requests_srv.clone();
                let sync_tick_srv = sync_tick_srv.clone();
                let room_a_wire = room_a_wire.clone();
                let room_b_wire = room_b_wire.clone();
                tokio::spawn(async move {
                    let mut buf = vec![0u8; 64 * 1024];
                    let Ok(n) = socket.read(&mut buf).await else {
                        return;
                    };
                    let raw = String::from_utf8_lossy(&buf[..n]);
                    let Some((head, body_part)) = raw.split_once("\r\n\r\n") else {
                        return;
                    };
                    let mut lines = head.lines();
                    let req_line = lines.next().unwrap_or("");
                    let mut parts = req_line.split_whitespace();
                    let method = parts.next().unwrap_or("").to_string();
                    let path = parts.next().unwrap_or("").to_string();
                    let mut content_len: usize = 0;
                    for line in lines {
                        if let Some((k, v)) = line.split_once(':')
                            && k.eq_ignore_ascii_case("content-length")
                        {
                            content_len = v.trim().parse().unwrap_or(0);
                        }
                    }
                    let mut body = body_part.to_string();
                    while body.len() < content_len {
                        let Ok(more) = socket.read(&mut buf).await else {
                            break;
                        };
                        if more == 0 {
                            break;
                        }
                        body.push_str(&String::from_utf8_lossy(&buf[..more]));
                    }
                    if path.starts_with("/_matrix/client/v3/pushrules/") {
                        seen_requests_srv.lock().unwrap().push((
                            method.clone(),
                            path.clone(),
                            body.clone(),
                        ));
                    }
                    let (status, resp_body) = if path == "/_matrix/client/versions" {
                        (
                            200,
                            br#"{"versions":["v1.11"],"unstable_features":{"org.matrix.simplified_msc3575":true}}"#
                                .to_vec(),
                        )
                    } else if method == "PUT"
                        && path.starts_with("/_matrix/client/v3/pushrules/global/override/")
                    {
                        if fail_next_put_srv.swap(false, Ordering::SeqCst) {
                            (
                                500,
                                br#"{"errcode":"M_UNKNOWN","error":"temporary failure"}"#.to_vec(),
                            )
                        } else {
                            (200, b"{}".to_vec())
                        }
                    } else if path
                        .starts_with("/_matrix/client/unstable/org.matrix.simplified_msc3575/sync")
                    {
                        let n = sync_tick_srv.fetch_add(1, Ordering::SeqCst);
                        if n == 0 {
                            let payload = serde_json::json!({
                                "pos": "p1",
                                "lists": {
                                    "direct_messages": { "count": 2, "ops": [] },
                                    "group_conversations": { "count": 0, "ops": [] }
                                },
                                "rooms": {
                                    room_a_wire.clone(): {
                                        "name": "Alpha",
                                        "initial": true,
                                        "timeline": [],
                                        "required_state": [
                                            { "type": "m.room.create", "state_key": "", "sender": "@a:alkem.io", "origin_server_ts": 1, "event_id": "$c1", "content": { "room_version": "11" } }
                                        ]
                                    },
                                    room_b_wire.clone(): {
                                        "name": "Beta",
                                        "initial": true,
                                        "timeline": [],
                                        "required_state": [
                                            { "type": "m.room.create", "state_key": "", "sender": "@a:alkem.io", "origin_server_ts": 1, "event_id": "$c2", "content": { "room_version": "11" } }
                                        ]
                                    }
                                },
                                "extensions": {
                                    "account_data": {
                                        "global": [{
                                            "type": "m.push_rules",
                                            "content": {
                                                "global": {
                                                    "override": [{
                                                        "rule_id": room_b_wire.clone(),
                                                        "default": false,
                                                        "enabled": true,
                                                        "actions": [],
                                                        "conditions": [{
                                                            "kind": "event_match",
                                                            "key": "room_id",
                                                            "pattern": room_b_wire.clone()
                                                        }]
                                                    }]
                                                }
                                            }
                                        }]
                                    }
                                }
                            });
                            (200, serde_json::to_vec(&payload).unwrap())
                        } else {
                            tokio::time::sleep(Duration::from_secs(30)).await;
                            return;
                        }
                    } else {
                        (200, b"{}".to_vec())
                    };
                    let header = format!(
                        "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                        resp_body.len()
                    );
                    let _ = socket.write_all(header.as_bytes()).await;
                    let _ = socket.write_all(&resp_body).await;
                });
            }
        });

        let engine = MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                dir.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(alkemio_auth::InMemorySecureStore::default()),
        )
        .unwrap();
        let mut rx = engine.subscribe();
        engine
            .login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: me,
                matrix_user_id: codec.format_user(me),
                device_id: DeviceId("dev-mute-core".into()),
                access_token: "tok-core-mute".into(),
                refresh_token: None,
                expires_at_unix_secs: None,
            })
            .await
            .unwrap();

        // 1. Live Sliding Sync `m.push_rules` marks room_b muted from server (e.g. client-web).
        engine.start_sync().await.unwrap();
        let synced_remote_mute = tokio::time::timeout(Duration::from_secs(5), async {
            loop {
                if let Ok(CoreEvent::RoomsUpdated(rooms)) = rx.recv().await
                    && rooms.iter().any(|r| r.id == room_a && !r.is_muted)
                    && rooms.iter().any(|r| r.id == room_b && r.is_muted)
                {
                    return true;
                }
            }
        })
        .await
        .expect("timed out waiting for Sliding Sync m.push_rules mute state");
        assert!(synced_remote_mute);

        // 2. Failed PUT must return Err and leave SQLite unchanged.
        assert!(engine.set_room_muted(room_a, true).await.is_err());
        let rooms = engine
            .cached_conversations(&ChatFilter::All, false)
            .unwrap();
        assert!(!rooms.iter().find(|r| r.id == room_a).unwrap().is_muted);

        // 3. Successful PUT mutes room_a via override push rule and updates SQLite.
        engine.set_room_muted(room_a, true).await.unwrap();
        let rooms = engine
            .cached_conversations(&ChatFilter::All, false)
            .unwrap();
        assert!(rooms.iter().find(|r| r.id == room_a).unwrap().is_muted);

        // 4. Unmute sends DELETE and clears SQLite.
        engine.set_room_muted(room_a, false).await.unwrap();
        let rooms = engine
            .cached_conversations(&ChatFilter::All, false)
            .unwrap();
        assert!(!rooms.iter().find(|r| r.id == room_a).unwrap().is_muted);

        let reqs = seen_requests.lock().unwrap().clone();
        assert_eq!(reqs.len(), 3);
        assert_eq!(reqs[0].0, "PUT");
        assert_eq!(reqs[1].0, "PUT");
        assert_eq!(reqs[2].0, "DELETE");

        engine.force_shutdown().await;
    }

    #[tokio::test]
    async fn pre_upgrade_local_room_mutes_migrate_once_to_push_rules() {
        let dir = tempfile::tempdir().unwrap();
        let me = ActorId(Uuid::new_v4());
        let room_a = RoomId(Uuid::new_v4());
        let room_b = RoomId(Uuid::new_v4());
        let codec = MatrixIdCodec::new("alkem.io").unwrap();
        let room_a_wire = codec.format_room(room_a);
        let room_b_wire = codec.format_room(room_b);
        let put_paths = Arc::new(StdMutex::new(Vec::<String>::new()));
        let put_paths_srv = put_paths.clone();
        let sync_tick = Arc::new(AtomicU64::new(0));
        let sync_tick_srv = sync_tick.clone();

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let base = Url::parse(&format!("http://{addr}")).unwrap();
        tokio::spawn(async move {
            use tokio::io::{AsyncReadExt, AsyncWriteExt};
            loop {
                let Ok((mut socket, _)) = listener.accept().await else {
                    break;
                };
                let put_paths_srv = put_paths_srv.clone();
                let sync_tick_srv = sync_tick_srv.clone();
                let room_a_wire = room_a_wire.clone();
                let room_b_wire = room_b_wire.clone();
                tokio::spawn(async move {
                    let mut buf = vec![0u8; 64 * 1024];
                    let Ok(n) = socket.read(&mut buf).await else {
                        return;
                    };
                    let raw = String::from_utf8_lossy(&buf[..n]);
                    let Some((head, _)) = raw.split_once("\r\n\r\n") else {
                        return;
                    };
                    let req_line = head.lines().next().unwrap_or("");
                    let mut parts = req_line.split_whitespace();
                    let method = parts.next().unwrap_or("").to_string();
                    let path = parts.next().unwrap_or("").to_string();
                    let (status, resp_body) = if path == "/_matrix/client/versions" {
                        (
                            200,
                            br#"{"versions":["v1.11"],"unstable_features":{"org.matrix.simplified_msc3575":true}}"#.to_vec(),
                        )
                    } else if method == "PUT"
                        && path.starts_with("/_matrix/client/v3/pushrules/global/override/")
                    {
                        put_paths_srv.lock().unwrap().push(path);
                        (200, b"{}".to_vec())
                    } else if path
                        .starts_with("/_matrix/client/unstable/org.matrix.simplified_msc3575/sync")
                    {
                        let n = sync_tick_srv.fetch_add(1, Ordering::SeqCst);
                        if n == 0 {
                            let payload = serde_json::json!({
                                "pos": "p1",
                                "lists": {
                                    "direct_messages": { "count": 2, "ops": [] },
                                    "group_conversations": { "count": 0, "ops": [] }
                                },
                                "rooms": {
                                    room_a_wire.clone(): {
                                        "name": "Alpha",
                                        "initial": true,
                                        "timeline": [],
                                        "required_state": [
                                            { "type": "m.room.create", "state_key": "", "sender": "@a:alkem.io", "origin_server_ts": 1, "event_id": "$c1", "content": { "room_version": "11" } }
                                        ]
                                    },
                                    room_b_wire.clone(): {
                                        "name": "Beta",
                                        "initial": true,
                                        "timeline": [],
                                        "required_state": [
                                            { "type": "m.room.create", "state_key": "", "sender": "@a:alkem.io", "origin_server_ts": 1, "event_id": "$c2", "content": { "room_version": "11" } }
                                        ]
                                    }
                                },
                                "extensions": {
                                    "account_data": {
                                        "global": [{
                                            "type": "m.push_rules",
                                            "content": {
                                                "global": {
                                                    "override": [{
                                                        "rule_id": room_b_wire.clone(),
                                                        "default": false,
                                                        "enabled": true,
                                                        "actions": [],
                                                        "conditions": [{
                                                            "kind": "event_match",
                                                            "key": "room_id",
                                                            "pattern": room_b_wire.clone()
                                                        }]
                                                    }]
                                                }
                                            }
                                        }]
                                    }
                                }
                            });
                            (200, serde_json::to_vec(&payload).unwrap())
                        } else if n == 1 {
                            // Server now unmutes both rooms after migration completed.
                            let payload = serde_json::json!({
                                "pos": "p2",
                                "lists": {
                                    "direct_messages": { "count": 2, "ops": [] },
                                    "group_conversations": { "count": 0, "ops": [] }
                                },
                                "rooms": {},
                                "extensions": {
                                    "account_data": {
                                        "global": [{
                                            "type": "m.push_rules",
                                            "content": { "global": { "override": [] } }
                                        }]
                                    }
                                }
                            });
                            (200, serde_json::to_vec(&payload).unwrap())
                        } else {
                            tokio::time::sleep(Duration::from_secs(30)).await;
                            return;
                        }
                    } else {
                        (200, b"{}".to_vec())
                    };
                    let header = format!(
                        "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                        resp_body.len()
                    );
                    let _ = socket.write_all(header.as_bytes()).await;
                    let _ = socket.write_all(&resp_body).await;
                });
            }
        });

        let engine = MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                dir.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(alkemio_auth::InMemorySecureStore::default()),
        )
        .unwrap();
        let mut rx = engine.subscribe();
        engine
            .login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: me,
                matrix_user_id: codec.format_user(me),
                device_id: DeviceId("dev-mute-migrate".into()),
                access_token: "tok-core-migrate".into(),
                refresh_token: None,
                expires_at_unix_secs: None,
            })
            .await
            .unwrap();

        // Seed pre-upgrade local-only mute on room_a (before `push_rules_mute_migrated` is set).
        {
            let store = engine.require_store().unwrap();
            store
                .upsert_room(&RoomSummary {
                    id: room_a,
                    matrix_room_id: codec.format_room(room_a),
                    kind: RoomKind::Direct,
                    title: "Alpha".into(),
                    topic: None,
                    avatar_mxc: None,
                    avatar_monogram: "A".into(),
                    avatar_color_index: 0,
                    unread_count: 0,
                    highlight_count: 0,
                    last_message_id: None,
                    last_message_preview: None,
                    last_message_ts_ms: None,
                    typing_actors: vec![],
                    typing_names: vec![],
                    is_pinned: false,
                    is_muted: true,
                    is_archived: false,
                    is_marked_unread: false,
                    draft_text: None,
                    peer_presence: None,
                    fully_read_event_id: None,
                    fully_read_up_to_ts_ms: None,
                    peer_read_event_id: None,
                    peer_read_up_to_ts_ms: None,
                    direct_peer_id: None,
                    is_virtual_contributor: false,
                    active_call_id: None,
                    active_call_participants: vec![],
                    active_call_memberships: vec![],
                    folder_ids: vec![],
                    context: None,
                    capabilities: alkemio_domain::RoomCapabilities::default(),
                })
                .unwrap();
            assert!(!store.is_push_rules_mute_migrated().unwrap());
        }

        engine.start_sync().await.unwrap();

        // Tick 0 migrates room_a up to push rules (keeping both room_a and room_b muted),
        // then Tick 1 unmutes both via authoritative server `m.push_rules` without re-migrating.
        let mut saw_both_muted = false;
        let mut saw_both_unmuted = false;
        let done = tokio::time::timeout(Duration::from_secs(5), async {
            loop {
                if let Ok(CoreEvent::RoomsUpdated(rooms)) = rx.recv().await {
                    let a_muted = rooms.iter().find(|r| r.id == room_a).map(|r| r.is_muted);
                    let b_muted = rooms.iter().find(|r| r.id == room_b).map(|r| r.is_muted);
                    if a_muted == Some(true) && b_muted == Some(true) {
                        saw_both_muted = true;
                    }
                    if saw_both_muted && a_muted == Some(false) && b_muted == Some(false) {
                        saw_both_unmuted = true;
                        return true;
                    }
                }
            }
        })
        .await
        .expect("timed out waiting for migration + subsequent server unmute");
        assert!(done && saw_both_muted && saw_both_unmuted);
        assert!(
            engine
                .require_store()
                .unwrap()
                .is_push_rules_mute_migrated()
                .unwrap()
        );
        let puts = put_paths.lock().unwrap().clone();
        assert_eq!(
            puts.len(),
            1,
            "pre-upgrade local mute must be pushed to server exactly once: {puts:?}"
        );
        assert!(puts[0].contains(&room_a.0.to_string()));

        engine.force_shutdown().await;
    }

    #[tokio::test]
    async fn set_room_marked_unread_and_thread_read_receipt_contract() {
        let dir = tempfile::tempdir().unwrap();
        let me = ActorId(Uuid::new_v4());
        let room_a = RoomId(Uuid::new_v4());
        let main_ev = MessageId(Uuid::new_v4());
        let thread_reply_ev = MessageId(Uuid::new_v4());
        let codec = MatrixIdCodec::new("alkem.io").unwrap();
        let seen = Arc::new(StdMutex::new(Vec::<(String, String, String)>::new()));
        let seen_srv = seen.clone();

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let base = Url::parse(&format!("http://{addr}")).unwrap();
        tokio::spawn(async move {
            use tokio::io::{AsyncReadExt, AsyncWriteExt};
            loop {
                let Ok((mut socket, _)) = listener.accept().await else {
                    break;
                };
                let seen_srv = seen_srv.clone();
                tokio::spawn(async move {
                    let mut buf = vec![0u8; 64 * 1024];
                    let Ok(n) = socket.read(&mut buf).await else {
                        return;
                    };
                    let raw = String::from_utf8_lossy(&buf[..n]);
                    let Some((head, body_part)) = raw.split_once("\r\n\r\n") else {
                        return;
                    };
                    let mut lines = head.lines();
                    let req_line = lines.next().unwrap_or("");
                    let mut parts = req_line.split_whitespace();
                    let method = parts.next().unwrap_or("").to_string();
                    let path = parts.next().unwrap_or("").to_string();
                    let mut content_len: usize = 0;
                    for line in lines {
                        if let Some((k, v)) = line.split_once(':')
                            && k.eq_ignore_ascii_case("content-length")
                        {
                            content_len = v.trim().parse().unwrap_or(0);
                        }
                    }
                    let mut body = body_part.to_string();
                    while body.len() < content_len {
                        let Ok(more) = socket.read(&mut buf).await else {
                            break;
                        };
                        if more == 0 {
                            break;
                        }
                        body.push_str(&String::from_utf8_lossy(&buf[..more]));
                    }
                    seen_srv
                        .lock()
                        .unwrap()
                        .push((method.clone(), path.clone(), body.clone()));
                    let resp_body = b"{}".to_vec();
                    let header = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                        resp_body.len()
                    );
                    let _ = socket.write_all(header.as_bytes()).await;
                    let _ = socket.write_all(&resp_body).await;
                });
            }
        });

        let engine = MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                dir.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(alkemio_auth::InMemorySecureStore::default()),
        )
        .unwrap();
        engine
            .login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: me,
                matrix_user_id: codec.format_user(me),
                device_id: DeviceId("dev-r1r3".into()),
                access_token: "tok-r1r3".into(),
                refresh_token: None,
                expires_at_unix_secs: None,
            })
            .await
            .unwrap();

        let store = engine.require_store().unwrap();
        store
            .upsert_room(&RoomSummary {
                id: room_a,
                matrix_room_id: codec.format_room(room_a),
                kind: RoomKind::Direct,
                title: "Peer".into(),
                topic: None,
                avatar_mxc: None,
                avatar_monogram: "P".into(),
                avatar_color_index: 0,
                unread_count: 1,
                highlight_count: 0,
                last_message_id: Some(thread_reply_ev),
                last_message_preview: Some("thread reply".into()),
                last_message_ts_ms: Some(2_000),
                typing_actors: vec![],
                typing_names: vec![],
                is_pinned: false,
                is_muted: false,
                is_archived: false,
                is_marked_unread: false,
                draft_text: None,
                peer_presence: None,
                fully_read_event_id: None,
                fully_read_up_to_ts_ms: None,
                peer_read_event_id: None,
                peer_read_up_to_ts_ms: None,
                direct_peer_id: None,
                is_virtual_contributor: false,
                active_call_id: None,
                active_call_participants: vec![],
                active_call_memberships: vec![],
                folder_ids: vec![],
                context: None,
                capabilities: alkemio_domain::RoomCapabilities::default(),
            })
            .unwrap();
        store
            .upsert_messages_batch(&[
                TimelineItem {
                    id: main_ev,
                    matrix_event_id: codec.format_event(main_ev),
                    room_id: room_a,
                    sender_id: ActorId(Uuid::new_v4()),
                    sender_name: Some("Peer".into()),
                    sender_avatar_mxc: None,
                    sender_avatar_monogram: String::new(),
                    sender_avatar_color_index: 0,
                    sender_is_virtual_contributor: false,
                    timestamp_ms: 1_000,
                    content: MessageContent::Text(MessageBody::plain("root")),
                    is_edited: false,
                    reply_to: None,
                    thread_root_id: None,
                    thread_summary: None,
                    reactions: vec![],
                    send_state: SendState::Sent,
                    local_echo_id: None,
                    server_ts_observed: true,
                },
                TimelineItem {
                    id: thread_reply_ev,
                    matrix_event_id: codec.format_event(thread_reply_ev),
                    room_id: room_a,
                    sender_id: ActorId(Uuid::new_v4()),
                    sender_name: Some("Peer".into()),
                    sender_avatar_mxc: None,
                    sender_avatar_monogram: String::new(),
                    sender_avatar_color_index: 0,
                    sender_is_virtual_contributor: false,
                    timestamp_ms: 2_000,
                    content: MessageContent::Text(MessageBody::plain("newer thread reply")),
                    is_edited: false,
                    reply_to: None,
                    thread_root_id: Some(main_ev),
                    thread_summary: None,
                    reactions: vec![],
                    send_state: SendState::Sent,
                    local_echo_id: None,
                    server_ts_observed: true,
                },
            ])
            .unwrap();

        // R1: thread-scoped receipt posts `{"thread_id": "$main_ev"}` to `/receipt/m.read/$thread_reply_ev`.
        engine
            .mark_read(room_a, thread_reply_ev, false, Some(main_ev))
            .await
            .unwrap();

        // R3: set_room_marked_unread writes `m.marked_unread` `{"unread": true}` and updates SQLite.
        engine.set_room_marked_unread(room_a, true).await.unwrap();
        assert!(store.is_room_marked_unread(room_a).unwrap());

        // R1 + R3: mark_room_as_read selects the newer thread reply (`thread_reply_ev`) for
        // unthreaded `/read_markers` AND clears `m.marked_unread` (`{"unread": false}`) on server.
        assert!(engine.mark_room_as_read(room_a).await.unwrap());
        assert!(!store.is_room_marked_unread(room_a).unwrap());

        let reqs = seen.lock().unwrap().clone();
        assert!(
            reqs.iter().any(|(m, p, b)| m == "POST"
                && p.contains("/receipt/m.read/")
                && serde_json::from_str::<serde_json::Value>(b)
                    .ok()
                    .and_then(|v| v
                        .get("thread_id")
                        .and_then(|s| s.as_str())
                        .map(String::from))
                    == Some(codec.format_event(main_ev))),
            "expected thread-scoped receipt: {reqs:?}"
        );
        assert!(
            reqs.iter().any(|(m, p, b)| m == "POST"
                && p.ends_with("/read_markers")
                && serde_json::from_str::<serde_json::Value>(b)
                    .ok()
                    .and_then(|v| v.get("m.read").and_then(|s| s.as_str()).map(String::from))
                    == Some(codec.format_event(thread_reply_ev))),
            "expected mark_room_as_read to advance unthreaded receipt past newer thread reply: {reqs:?}"
        );
        assert!(
            reqs.iter().any(|(m, p, b)| m == "PUT"
                && p.ends_with("/account_data/m.marked_unread")
                && b.contains("\"unread\":true")),
            "expected PUT m.marked_unread true: {reqs:?}"
        );
        assert!(
            reqs.iter().any(|(m, p, b)| m == "PUT"
                && p.ends_with("/account_data/m.marked_unread")
                && b.contains("\"unread\":false")),
            "expected mark_room_as_read to clear m.marked_unread false: {reqs:?}"
        );

        // Point 7 (server-go#402 / client-web#10960): when our own newest message arrives in an
        // unmuted room with `unread_count == 0`, `mark_room_as_read` advances `m.fully_read` ONLY
        // and omits `m.read`/`m.read.private` so we don't wake peers with a redundant receipt.
        seen.lock().unwrap().clear();
        let own_newest_ev = MessageId(Uuid::new_v4());
        store
            .upsert_messages_batch(&[TimelineItem {
                id: own_newest_ev,
                matrix_event_id: codec.format_event(own_newest_ev),
                room_id: room_a,
                sender_id: me,
                sender_name: Some("Me".into()),
                sender_avatar_mxc: None,
                sender_avatar_monogram: String::new(),
                sender_avatar_color_index: 0,
                sender_is_virtual_contributor: false,
                timestamp_ms: 3_000,
                content: MessageContent::Text(MessageBody::plain("my own message")),
                is_edited: false,
                reply_to: None,
                thread_root_id: None,
                thread_summary: None,
                reactions: vec![],
                send_state: SendState::Sent,
                local_echo_id: None,
                server_ts_observed: true,
            }])
            .unwrap();
        assert!(engine.mark_room_as_read(room_a).await.unwrap());
        let own_reqs = seen.lock().unwrap().clone();
        assert!(
            own_reqs.iter().any(|(m, p, b)| {
                if m != "POST" || !p.ends_with("/read_markers") {
                    return false;
                }
                let Ok(v) = serde_json::from_str::<serde_json::Value>(b) else {
                    return false;
                };
                v.get("m.fully_read").and_then(|s| s.as_str())
                    == Some(codec.format_event(own_newest_ev).as_str())
                    && v.get("m.read").is_none()
                    && v.get("m.read.private").is_none()
            }),
            "expected own newest message with unread_count==0 to post m.fully_read only: {own_reqs:?}"
        );

        // Muted rooms always report `unread_count == 0` under server-go#379/#402 even when older
        // peer messages remain unread, so muted rooms MUST still post `m.read` on own newest msg.
        seen.lock().unwrap().clear();
        store.set_room_muted(room_a, true).unwrap();
        assert!(engine.mark_room_as_read(room_a).await.unwrap());
        let muted_reqs = seen.lock().unwrap().clone();
        assert!(
            muted_reqs.iter().any(|(m, p, b)| {
                if m != "POST" || !p.ends_with("/read_markers") {
                    return false;
                }
                let Ok(v) = serde_json::from_str::<serde_json::Value>(b) else {
                    return false;
                };
                v.get("m.fully_read").and_then(|s| s.as_str())
                    == Some(codec.format_event(own_newest_ev).as_str())
                    && v.get("m.read").and_then(|s| s.as_str())
                        == Some(codec.format_event(own_newest_ev).as_str())
            }),
            "expected muted room with own newest message to still post m.read: {muted_reqs:?}"
        );

        engine.force_shutdown().await;
    }

    #[tokio::test]
    async fn msc4559_presence_hydrates_dm_and_members_without_clobbering_offline() {
        let dir = tempfile::tempdir().unwrap();
        let me = ActorId(Uuid::new_v4());
        let peer_a = ActorId(Uuid::new_v4());
        let peer_b = ActorId(Uuid::new_v4());
        let vc_actor = ActorId(Uuid::new_v4());
        let room_dm = RoomId(Uuid::new_v4());
        let room_vc_dm = RoomId(Uuid::new_v4());
        let codec = MatrixIdCodec::new("alkem.io").unwrap();
        let me_wire = codec.format_user(me);
        let peer_a_wire = codec.format_user(peer_a);
        let vc_wire = codec.format_user(vc_actor);
        let room_dm_wire = codec.format_room(room_dm);
        let room_vc_dm_wire = codec.format_room(room_vc_dm);
        let sync_tick = Arc::new(AtomicU64::new(0));
        let sync_tick_srv = sync_tick.clone();
        let vc_presence_fetches = Arc::new(AtomicU64::new(0));
        let vc_presence_fetches_srv = vc_presence_fetches.clone();

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let base = Url::parse(&format!("http://{addr}")).unwrap();
        tokio::spawn(async move {
            use tokio::io::{AsyncReadExt, AsyncWriteExt};
            loop {
                let Ok((mut socket, _)) = listener.accept().await else {
                    break;
                };
                let sync_tick_srv = sync_tick_srv.clone();
                let vc_presence_fetches_srv = vc_presence_fetches_srv.clone();
                let me_wire = me_wire.clone();
                let peer_a_wire = peer_a_wire.clone();
                let vc_wire = vc_wire.clone();
                let room_dm_wire = room_dm_wire.clone();
                let room_vc_dm_wire = room_vc_dm_wire.clone();
                tokio::spawn(async move {
                    let mut buf = vec![0u8; 64 * 1024];
                    let Ok(n) = socket.read(&mut buf).await else {
                        return;
                    };
                    let raw = String::from_utf8_lossy(&buf[..n]);
                    let Some((head, body)) = raw.split_once("\r\n\r\n") else {
                        return;
                    };
                    let req_line = head.lines().next().unwrap_or("");
                    let mut parts = req_line.split_whitespace();
                    let method = parts.next().unwrap_or("").to_string();
                    let path = parts.next().unwrap_or("").to_string();
                    let (status, resp_body) = if path == "/graphql" {
                        let parsed: serde_json::Value =
                            serde_json::from_str(body).unwrap_or_default();
                        let vars = parsed
                            .get("variables")
                            .and_then(|v| v.as_object())
                            .cloned()
                            .unwrap_or_default();
                        let mut data = serde_json::Map::new();
                        for (k, v) in vars {
                            let id_str = v.as_str().unwrap_or("");
                            let node = if id_str == vc_actor.0.to_string() {
                                serde_json::json!({
                                    "__typename": "Agent",
                                    "actorType": "agent",
                                    "kind": "VC"
                                })
                            } else {
                                serde_json::json!({
                                    "__typename": "User",
                                    "actorType": "user"
                                })
                            };
                            data.insert(k, node);
                        }
                        (
                            200,
                            serde_json::to_vec(&serde_json::json!({ "data": data })).unwrap(),
                        )
                    } else if path == "/_matrix/client/versions" {
                        (
                            200,
                            br#"{"versions":["v1.11"],"unstable_features":{"org.matrix.simplified_msc3575":true,"org.continuwuity.presence_v2.msc4559":true}}"#
                                .to_vec(),
                        )
                    } else if path
                        .starts_with("/_matrix/client/unstable/org.matrix.simplified_msc3575/sync")
                    {
                        let n = sync_tick_srv.fetch_add(1, Ordering::SeqCst);
                        if n == 0 {
                            let payload = serde_json::json!({
                                "pos": "p1",
                                "lists": {
                                    "direct_messages": { "count": 2, "ops": [] },
                                    "group_conversations": { "count": 0, "ops": [] }
                                },
                                "rooms": {
                                    room_dm_wire.clone(): {
                                        "name": "Alice",
                                        "initial": true,
                                        "heroes": [
                                            { "user_id": peer_a_wire.clone(), "name": "Alice" }
                                        ],
                                        "timeline": [],
                                        "required_state": [
                                            { "type": "m.room.create", "state_key": "", "sender": me_wire.clone(), "origin_server_ts": 1, "event_id": "$c1", "content": { "room_version": "11" } }
                                        ]
                                    },
                                    room_vc_dm_wire.clone(): {
                                        "name": "AI Helper",
                                        "initial": true,
                                        "heroes": [
                                            { "user_id": vc_wire.clone(), "name": "AI Helper" }
                                        ],
                                        "timeline": [],
                                        "required_state": [
                                            { "type": "m.room.create", "state_key": "", "sender": me_wire.clone(), "origin_server_ts": 2, "event_id": "$c2", "content": { "room_version": "11" } }
                                        ]
                                    }
                                },
                                "extensions": {
                                    "account_data": {
                                        "global": [
                                            {
                                                "type": "m.direct",
                                                "content": {
                                                    peer_a_wire.clone(): [room_dm_wire.clone()],
                                                    vc_wire.clone(): [room_vc_dm_wire.clone()]
                                                }
                                            }
                                        ]
                                    },
                                    "org.continuwuity.presence_v2.msc4559.presence": {
                                        "user_ids": {
                                            peer_a_wire.clone(): { "presence": "online" },
                                            vc_wire.clone(): { "presence": "online" }
                                        }
                                    }
                                }
                            });
                            (200, serde_json::to_vec(&payload).unwrap())
                        } else {
                            tokio::time::sleep(Duration::from_secs(30)).await;
                            return;
                        }
                    } else if method == "GET" && path.ends_with("/joined_members") {
                        let payload = serde_json::json!({
                            "joined": {
                                me_wire.clone(): { "display_name": "Me" },
                                peer_a_wire.clone(): { "display_name": "Alice" },
                                vc_wire.clone(): { "display_name": "AI Helper" }
                            }
                        });
                        (200, serde_json::to_vec(&payload).unwrap())
                    } else if method == "GET" && path.ends_with("/state/m.room.power_levels") {
                        (200, br#"{"users":{},"users_default":0}"#.to_vec())
                    } else if method == "GET"
                        && path.contains("/_matrix/client/v3/presence/")
                        && path.contains(&peer_b.0.to_string())
                    {
                        (200, br#"{"presence":"unavailable"}"#.to_vec())
                    } else if method == "GET"
                        && path.contains("/_matrix/client/v3/presence/")
                        && path.contains(&vc_actor.0.to_string())
                    {
                        vc_presence_fetches_srv.fetch_add(1, Ordering::SeqCst);
                        (200, br#"{"presence":"online"}"#.to_vec())
                    } else {
                        (200, b"{}".to_vec())
                    };
                    let header = format!(
                        "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                        resp_body.len()
                    );
                    let _ = socket.write_all(header.as_bytes()).await;
                    let _ = socket.write_all(&resp_body).await;
                });
            }
        });

        let engine = MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                dir.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(alkemio_auth::InMemorySecureStore::default()),
        )
        .unwrap();
        let mut rx = engine.subscribe();
        engine
            .login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: me,
                matrix_user_id: codec.format_user(me),
                device_id: DeviceId("dev-pres-core".into()),
                access_token: "tok-core-pres".into(),
                refresh_token: None,
                expires_at_unix_secs: None,
            })
            .await
            .unwrap();

        engine.start_sync().await.unwrap();
        let mut saw_room_online = false;
        let mut saw_vc_classified = false;
        let mut saw_presence_event = false;
        tokio::time::timeout(Duration::from_secs(5), async {
            while !(saw_room_online && saw_vc_classified && saw_presence_event) {
                match rx.recv().await {
                    Ok(CoreEvent::RoomsUpdated(rooms)) => {
                        if rooms.iter().any(|r| {
                            r.id == room_dm && r.peer_presence == Some(PresenceState::Online)
                        }) {
                            saw_room_online = true;
                        }
                        if rooms.iter().any(|r| {
                            r.id == room_vc_dm
                                && r.is_virtual_contributor
                                && r.peer_presence.is_none()
                        }) {
                            saw_vc_classified = true;
                        }
                    }
                    Ok(CoreEvent::PresenceUpdated) => {
                        saw_presence_event = true;
                    }
                    _ => {}
                }
            }
        })
        .await
        .expect("timed out waiting for MSC4559 presence + actor_kind hydration");

        // `list_members` must hydrate human `peer_a` as Online (never clobbering back to
        // Offline) and mark `vc_actor` as `is_virtual_contributor == true` with Offline
        // presence, while `cached_actor_presence` excludes `vc_actor` completely.
        let members = engine.list_members(room_dm).await.unwrap();
        let alice = members.iter().find(|m| m.actor_id == peer_a).unwrap();
        assert_eq!(alice.presence, PresenceState::Online);
        assert!(!alice.is_virtual_contributor);
        let vc_member = members.iter().find(|m| m.actor_id == vc_actor).unwrap();
        assert!(vc_member.is_virtual_contributor);
        assert_eq!(vc_member.presence, PresenceState::Offline);

        let cached = engine.cached_actor_presence().unwrap();
        assert_eq!(cached.get(&peer_a), Some(&PresenceState::Online));
        assert!(!cached.contains_key(&vc_actor));

        // `refresh_actor_presence` short-circuits for virtual contributors (zero HTTP fetch).
        assert_eq!(engine.refresh_actor_presence(vc_actor).await.unwrap(), None);
        assert_eq!(vc_presence_fetches.load(Ordering::SeqCst), 0);

        // Unresolved actors return `Ok(None)` from `refresh_actor_presence` (triggering
        // background kind resolution instead of surfacing a premature dot).
        let unknown_peer = ActorId(Uuid::new_v4());
        assert_eq!(
            engine.refresh_actor_presence(unknown_peer).await.unwrap(),
            None
        );

        // On-demand `refresh_actor_presence` uses GET /v3/presence/{userId}/status for humans.
        {
            let rt = engine.require_runtime().await.unwrap();
            rt.store.upsert_actor_kind(peer_b, "user").unwrap();
        }
        assert_eq!(
            engine.refresh_actor_presence(peer_b).await.unwrap(),
            Some(PresenceState::Unavailable)
        );
        assert_eq!(
            engine.cached_actor_presence().unwrap().get(&peer_b),
            Some(&PresenceState::Unavailable)
        );

        engine.force_shutdown().await;
    }
}
