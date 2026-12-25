mod collab;
pub use collab::CollabRows;
mod spaces;

use std::collections::{HashMap, HashSet};
use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{SystemTime, UNIX_EPOCH};

use alkemio_domain::{
    ActorId, AppPreferences, BUILTIN_FOLDER_ALL, BUILTIN_FOLDER_GROUPS, BUILTIN_FOLDER_PEOPLE,
    BUILTIN_FOLDER_UNREAD, BadgeSummary, BreadcrumbItem, ChatFilter, ChatFolder, ChatFolderId,
    ChatFolderKind, ChatFolderSummary, ContainerKind, DomainError, DomainResult, Draft,
    HierarchyNode, HierarchyScope, MediaKind, MediaVariant, MessageBody, MessageContent, MessageId,
    MessageReader, ObservedActorProfile, ObservedPeerRead, ObservedReactionSender, OutboxItem,
    OutboxPayload, OutboxState, PresenceState, ReactionGroup, RoomId, RoomKind, RoomSummary,
    SendState, SharedContentCounts, SharedContentItem, SharedContentKind, TimelineItem, UrlPreview,
    compute_avatar_color_index, compute_avatar_monogram, compute_badge_summary,
    compute_group_avatar_monogram, extract_reply_quote_excerpt, extract_shared_links,
    format_preview_text,
};
use rusqlite::{Connection, OptionalExtension, params};
use sha2::{Digest, Sha256};
use uuid::Uuid;

const SCHEMA_SQL: &str = r#"
PRAGMA journal_mode = WAL;
PRAGMA synchronous = NORMAL;
PRAGMA foreign_keys = ON;
PRAGMA busy_timeout = 5000;
PRAGMA temp_store = MEMORY;
PRAGMA cache_size = -16384;
PRAGMA mmap_size = 67108864;

CREATE TABLE IF NOT EXISTS rooms (
    id TEXT PRIMARY KEY,
    kind TEXT NOT NULL,
    is_pinned INTEGER NOT NULL DEFAULT 0,
    is_muted INTEGER NOT NULL DEFAULT 0,
    is_archived INTEGER NOT NULL DEFAULT 0,
    archive_rev INTEGER NOT NULL DEFAULT 0,
    is_marked_unread INTEGER NOT NULL DEFAULT 0,
    marked_unread_rev INTEGER NOT NULL DEFAULT 0,
    unread_count INTEGER NOT NULL DEFAULT 0,
    last_message_ts_ms INTEGER,
    summary_json TEXT NOT NULL,
    updated_at_ms INTEGER NOT NULL,
    membership_gen INTEGER NOT NULL DEFAULT 1,
    local_read_receipt_ts_ms INTEGER,
    reset_cutoff_ts_ms INTEGER,
    reset_cutoff_unverified INTEGER NOT NULL DEFAULT 0,
    pending_unverified_sync_json TEXT,
    verified_rejected_sync_key TEXT
);

CREATE INDEX IF NOT EXISTS idx_rooms_sort
    ON rooms (is_archived, is_pinned DESC, COALESCE(last_message_ts_ms, 0) DESC);

CREATE TABLE IF NOT EXISTS messages (
    id TEXT PRIMARY KEY,
    room_id TEXT NOT NULL,
    thread_root_id TEXT,
    timestamp_ms INTEGER NOT NULL,
    send_state TEXT NOT NULL,
    item_json TEXT NOT NULL,
    applied_edit_id TEXT,
    edit_body_suppressed INTEGER NOT NULL DEFAULT 0,
    server_ts_observed INTEGER NOT NULL DEFAULT 0
);

CREATE INDEX IF NOT EXISTS idx_messages_room_ts
    ON messages (room_id, timestamp_ms DESC);

CREATE INDEX IF NOT EXISTS idx_messages_room_main_ts
    ON messages (room_id, timestamp_ms DESC)
    WHERE thread_root_id IS NULL;

CREATE INDEX IF NOT EXISTS idx_messages_thread_ts
    ON messages (room_id, thread_root_id, timestamp_ms ASC)
    WHERE thread_root_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS drafts (
    room_id TEXT PRIMARY KEY,
    draft_json TEXT NOT NULL,
    updated_at_ms INTEGER NOT NULL,
    draft_rev INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS thread_drafts (
    room_id TEXT NOT NULL,
    thread_root_id TEXT NOT NULL,
    text TEXT NOT NULL,
    updated_at_ms INTEGER NOT NULL,
    draft_rev INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (room_id, thread_root_id)
);

CREATE TABLE IF NOT EXISTS outbox (
    txn_id TEXT PRIMARY KEY,
    room_id TEXT NOT NULL,
    local_echo_id TEXT NOT NULL,
    state TEXT NOT NULL,
    attempts INTEGER NOT NULL DEFAULT 0,
    retry_count INTEGER NOT NULL DEFAULT 0,
    next_retry_at_ms INTEGER,
    last_error TEXT,
    payload_json TEXT NOT NULL,
    created_at_ms INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_outbox_state_created
    ON outbox (state, created_at_ms ASC);

CREATE TABLE IF NOT EXISTS hierarchy_nodes (
    id TEXT PRIMARY KEY,
    parent_id TEXT,
    kind TEXT NOT NULL,
    node_json TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_hierarchy_parent
    ON hierarchy_nodes (parent_id);

CREATE TABLE IF NOT EXISTS media_cache (
    cache_key TEXT PRIMARY KEY,
    mxc_uri TEXT NOT NULL,
    variant TEXT NOT NULL,
    file_path TEXT NOT NULL,
    size_bytes INTEGER NOT NULL,
    last_accessed_ms INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_media_cache_lru
    ON media_cache (last_accessed_ms ASC);

CREATE TABLE IF NOT EXISTS kv_meta (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS room_sync_state (
    room_id TEXT PRIMARY KEY,
    needs_reconcile INTEGER NOT NULL DEFAULT 0,
    last_synced_event_id TEXT,
    dirty_rev INTEGER NOT NULL DEFAULT 0,
    needs_fully_read_recheck INTEGER NOT NULL DEFAULT 0,
    recheck_rev INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS room_dirty_targets (
    room_id TEXT NOT NULL,
    event_id TEXT NOT NULL,
    dirty_rev INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (room_id, event_id)
);

CREATE TABLE IF NOT EXISTS room_relation_targets (
    room_id TEXT NOT NULL,
    relation_event_id TEXT NOT NULL,
    target_event_id TEXT NOT NULL,
    is_reaction INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (room_id, relation_event_id)
);

CREATE TABLE IF NOT EXISTS room_redacted_events (
    room_id TEXT NOT NULL,
    event_id TEXT NOT NULL,
    is_reaction INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (room_id, event_id)
);

CREATE TABLE IF NOT EXISTS room_my_reactions (
    room_id TEXT NOT NULL,
    target_event_id TEXT NOT NULL,
    emoji_key TEXT NOT NULL,
    reaction_event_id TEXT NOT NULL,
    PRIMARY KEY (room_id, reaction_event_id)
);

CREATE INDEX IF NOT EXISTS idx_room_my_reactions_target
    ON room_my_reactions (room_id, target_event_id);

CREATE TABLE IF NOT EXISTS room_reaction_senders (
    room_id TEXT NOT NULL,
    target_event_id TEXT NOT NULL,
    emoji_key TEXT NOT NULL,
    reaction_event_id TEXT NOT NULL,
    sender_id TEXT NOT NULL,
    timestamp_ms INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (room_id, reaction_event_id)
);

CREATE INDEX IF NOT EXISTS idx_room_reaction_senders_target
    ON room_reaction_senders (room_id, target_event_id, emoji_key, timestamp_ms);

CREATE TABLE IF NOT EXISTS room_reaction_sender_revs (
    room_id TEXT NOT NULL,
    target_event_id TEXT NOT NULL,
    sender_rev INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (room_id, target_event_id)
);

CREATE TABLE IF NOT EXISTS chat_folders (
    id TEXT PRIMARY KEY,
    kind TEXT NOT NULL,
    title TEXT,
    icon_emoji TEXT,
    position INTEGER NOT NULL,
    is_hidden INTEGER NOT NULL DEFAULT 0,
    shows_unread_count INTEGER NOT NULL DEFAULT 1,
    revision INTEGER NOT NULL DEFAULT 1,
    tombstone INTEGER NOT NULL DEFAULT 0,
    updated_at_ms INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS chat_folder_members (
    folder_id TEXT NOT NULL,
    room_id TEXT NOT NULL,
    sort_order REAL,
    pending_op TEXT,
    updated_at_ms INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (folder_id, room_id)
);

CREATE INDEX IF NOT EXISTS idx_chat_folder_members_room
    ON chat_folder_members (room_id);

CREATE TABLE IF NOT EXISTS actor_presence (
    actor_id TEXT PRIMARY KEY,
    presence TEXT NOT NULL,
    updated_at_ms INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS app_preferences (
    key TEXT PRIMARY KEY,
    value_json TEXT NOT NULL,
    updated_at_ms INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS emoji_reaction_usage (
    emoji_key TEXT PRIMARY KEY,
    use_count INTEGER NOT NULL DEFAULT 0,
    last_used_ms INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS room_event_write_revs (
    room_id TEXT NOT NULL,
    event_id TEXT NOT NULL,
    write_rev INTEGER NOT NULL,
    read_rev INTEGER NOT NULL DEFAULT 0,
    fg_edit_commit_rev INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (room_id, event_id)
);

CREATE TABLE IF NOT EXISTS room_pending_edit_refreshes (
    room_id TEXT NOT NULL,
    event_id TEXT NOT NULL,
    dirty_rev INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (room_id, event_id)
);

CREATE TABLE IF NOT EXISTS url_previews (
    url TEXT PRIMARY KEY,
    status TEXT NOT NULL,
    preview_json TEXT,
    expires_at_ms INTEGER NOT NULL,
    updated_at_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS room_pending_receipts (
    room_id TEXT NOT NULL,
    kind TEXT NOT NULL,
    event_id TEXT NOT NULL,
    clear_unread INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (room_id, kind, event_id)
);

CREATE TABLE IF NOT EXISTS room_peer_reads (
    room_id TEXT NOT NULL,
    actor_id TEXT NOT NULL,
    event_id TEXT NOT NULL,
    message_ts_ms INTEGER,
    read_at_ms INTEGER,
    PRIMARY KEY (room_id, actor_id, event_id)
);

CREATE INDEX IF NOT EXISTS idx_room_peer_reads_room_ts
    ON room_peer_reads (room_id, message_ts_ms DESC);

CREATE TABLE IF NOT EXISTS room_event_timestamps (
    room_id TEXT NOT NULL,
    event_id TEXT NOT NULL,
    timestamp_ms INTEGER NOT NULL,
    PRIMARY KEY (room_id, event_id)
);

CREATE TABLE IF NOT EXISTS room_missing_events (
    room_id TEXT NOT NULL,
    event_id TEXT NOT NULL,
    PRIMARY KEY (room_id, event_id)
);

CREATE TABLE IF NOT EXISTS room_rechecked_markers (
    room_id TEXT NOT NULL,
    missing_event_id TEXT NOT NULL,
    candidate_event_id TEXT NOT NULL,
    PRIMARY KEY (room_id, missing_event_id, candidate_event_id)
);

CREATE TABLE IF NOT EXISTS actor_profiles (
    actor_id TEXT PRIMARY KEY,
    display_name TEXT,
    avatar_mxc TEXT,
    actor_kind TEXT,
    updated_at_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS cached_spaces (
    space_id TEXT PRIMARY KEY,
    summary_json TEXT NOT NULL,
    updated_at_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS pinned_spaces (
    space_id TEXT PRIMARY KEY,
    pinned_at_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS recent_work_items (
    item_key TEXT PRIMARY KEY,
    item_json TEXT NOT NULL,
    touched_at_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS space_lens_state (
    space_id TEXT PRIMARY KEY,
    state_json TEXT NOT NULL,
    updated_at_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS space_rooms (
    space_id TEXT NOT NULL,
    room_id TEXT NOT NULL,
    PRIMARY KEY (space_id, room_id)
);

CREATE TABLE IF NOT EXISTS space_post_drafts (
    draft_id TEXT PRIMARY KEY,
    space_id TEXT NOT NULL,
    parent_id TEXT NOT NULL,
    draft_json TEXT NOT NULL,
    updated_at_ms INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_space_post_drafts_space
    ON space_post_drafts (space_id, updated_at_ms DESC);

CREATE TABLE IF NOT EXISTS watched_space_rooms (
    room_id TEXT PRIMARY KEY,
    space_id TEXT NOT NULL,
    kind TEXT NOT NULL,
    title TEXT NOT NULL,
    watched_at_ms INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_watched_space_rooms_space
    ON watched_space_rooms (space_id);

CREATE TABLE IF NOT EXISTS opened_activity_items (
    notification_id TEXT PRIMARY KEY,
    opened_at_ms INTEGER NOT NULL
);
"#;

/// Atomic snapshot of a room's pending reconciliation state captured before HTTP requests
/// so concurrent sync ticks bumping `dirty_rev`, leave/rejoin bumping `membership_gen`,
/// or foreground mutations bumping `event_write_seq` are never lost or clobbered when an
/// older reconcile commits.
#[derive(Debug, Clone)]
pub struct DirtyRoomSnapshot {
    pub room_id: RoomId,
    pub membership_gen: i64,
    pub dirty_rev: i64,
    pub recheck_rev: i64,
    pub event_write_seq: i64,
    pub history_read_ticket: i64,
    pub last_synced_event_id: Option<MessageId>,
    pub dirty_targets: Vec<(MessageId, i64)>,
    pub needs_fully_read_recheck: bool,
    pub current_fully_read_event_id: Option<MessageId>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ReconcileCommitOutcome {
    RejectedStaleGeneration,
    Committed { summary_updated: bool },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FullyReadRecheckCommitOutcome {
    RejectedStale,
    Committed {
        summary_updated: bool,
        queued_timeline_work: bool,
    },
}

/// Atomic reservation returned by [`LocalStore::reserve_event_mutation`] right after a
/// foreground mutation (e.g. `toggle_reaction`) succeeds on the server.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct EventMutationReservation {
    pub write_rev: i64,
    pub target_dirty_rev: i64,
}

/// Atomic read fence captured before history/thread HTTP calls so out-of-order concurrent reads
/// cannot clobber newer reads (`read_ticket`), stale reads cannot overwrite newer authoritative
/// writes (`write_seq`), and departed/rejoined rooms cannot receive stale rows (`membership_gen`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct RoomReadFence {
    pub membership_gen: Option<i64>,
    pub write_seq: i64,
    pub read_ticket: i64,
}

/// Result of a generation/read-fenced batch message upsert.
#[derive(Debug, Clone)]
pub struct FencedBatchOutcome {
    pub items: Vec<TimelineItem>,
    /// Main-timeline (non-thread-reply) message IDs actually written to `messages` by this fenced
    /// batch (excluding no-membership reads, stale read/write-rev fallbacks, and redacted-edit
    /// display fallbacks).
    pub persisted_main_item_ids: Vec<MessageId>,
    pub preview_cleared: bool,
    /// True when the caller captured `Some(expected_gen)` before a leave/rejoin or
    /// Virtual Contributor conversation reset bumped `rooms.membership_gen`.
    pub generation_stale: bool,
}

/// Snapshot of a pending background `/m.replace` edit refresh executed outside `reconcile_lock`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PendingEditRefresh {
    pub room_id: RoomId,
    pub event_id: MessageId,
    pub membership_gen: i64,
    pub dirty_rev: i64,
    pub event_write_seq: i64,
    pub fg_edit_commit_seq: i64,
    pub history_read_ticket: i64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EditRefreshCommitOutcome {
    RejectedStale,
    RetryTombstonedEdit,
    RetryStaleConflict,
    Committed { summary_updated: bool },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct LocalEditFence {
    pub membership_gen: Option<i64>,
    pub write_seq: i64,
    pub fg_edit_commit_seq: i64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LocalEditOutcome {
    Applied { summary_updated: bool },
    DeferredToReconcile,
    Ignored,
}

#[derive(Debug, Clone)]
pub struct DueOutboxBatch {
    pub due_items: Vec<(OutboxItem, u32)>,
    pub earliest_future_retry_ms: Option<i64>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FullyReadRecheckOutcome {
    /// No `m.fully_read` probe was requested during this reconciliation pass.
    NotRequested,
    /// The probe failed transiently (e.g. HTTP 503); commit fetched timeline data anyway and
    /// keep `needs_fully_read_recheck = 1` so the probe retries on the next pass.
    FailedRetry,
    /// The probe completed (`(expected_prev_marker, server_marker_opt)`): `Some(marker)` advances
    /// via CAS when `room.fully_read_event_id == expected_prev_marker`; `None` (empty/404) clears
    /// the flag and releases dedupe entries for `expected_prev_marker`.
    Confirmed {
        expected_prev: Option<MessageId>,
        server_marker: Option<MessageId>,
    },
}

/// Result of pre-committing redactions received on a single `/messages` backfill page.
#[derive(Debug, Clone, Default)]
pub struct BackfillRedactionResult {
    pub mutated_timeline: bool,
    pub preview_cleared: bool,
}

/// Atomic commit payload for [`LocalStore::complete_room_reconcile`].
pub struct RoomReconcileCommit<'a> {
    pub room_id: RoomId,
    pub items: &'a [TimelineItem],
    pub event_timestamps: &'a [(MessageId, i64)],
    pub missing_events: &'a [MessageId],
    pub rechecked_fully_read: FullyReadRecheckOutcome,
    pub relation_links: &'a [(RoomId, MessageId, MessageId, bool)],
    pub redacted_reactions: &'a [MessageId],
    pub newest_event_id: Option<MessageId>,
    pub expected_fence: Option<(i64, i64)>,
    pub max_event_write_seq: Option<i64>,
    pub cleared_targets: &'a [(MessageId, i64)],
}

/// Result of resolving the latest `.sent` read-receipt target locally for `mark_room_as_read`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ReceiptTargetLookup {
    /// Authoritative local `.sent` target resolved without needing a server `/messages` lookup.
    Resolved(MessageId),
    /// Server tail lookup (`/messages?dir=b&limit=1`) is needed (carrying any local `.sent`
    /// fallback `(id, own_timestamp_ms)` so the caller can compare by real event timestamp).
    NeedsServerTail(Option<(MessageId, i64)>),
}

/// Controls which draft row (if any) is cleared atomically inside an outbox enqueue transaction.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum OutboxDraftClear {
    None,
    Scope,
    IfRev(u64),
}

/// Result of [`LocalStore::try_sync_rooms_fenced_with_guarded_departures`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum GuardedRoomSyncOutcome {
    /// Every departing room was covered by `guarded_departures` and the SQLite transaction
    /// committed; contains the departed [`RoomId`]s removed in this tick.
    Committed(Vec<RoomId>),
    /// At least one departing room was absent from `guarded_departures`; the transaction was
    /// aborted untouched so the caller can acquire pre-commit lifecycle guards and retry.
    NeedsGuards(Vec<RoomId>),
}

#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct StoredFolderDefinition {
    pub id: String,
    pub kind: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub icon_emoji: Option<String>,
    pub position: u32,
    #[serde(default)]
    pub is_hidden: bool,
    #[serde(default = "default_shows_unread_count")]
    pub shows_unread_count: bool,
    #[serde(default = "default_folder_revision")]
    pub revision: u64,
    #[serde(default)]
    pub tombstone: bool,
}

fn default_shows_unread_count() -> bool {
    true
}

fn default_folder_revision() -> u64 {
    1
}

/// TDLib-inspired account-scoped SQLite state & LRU media cache for `alkemio-core`.
/// Enables instant (<16ms) paint of chat lists, timelines, threads, drafts,
/// multi-level Space/Forum scopes, and crash-safe optimistic send queues.
pub struct LocalStore {
    collab: Mutex<Option<Connection>>,
    // Declare `read_conn` BEFORE `conn` so Rust's declaration drop order closes the
    // read-only WAL connection first, letting the primary read-write connection cleanly
    // checkpoint and remove `-wal`/`-shm` sidecar files on drop.
    read_conn: Mutex<Connection>,
    conn: Mutex<Connection>,
    retired: Arc<AtomicBool>,
    external_retired: Arc<AtomicBool>,
    room_reset_epoch: Arc<AtomicU64>,
    interrupt_handle: rusqlite::InterruptHandle,
    read_interrupt_handle: rusqlite::InterruptHandle,
    account_dir: PathBuf,
    media_dir: PathBuf,
    media_max_bytes: u64,
}

impl LocalStore {
    pub fn open(account_dir: &Path, media_max_bytes: u64) -> DomainResult<Self> {
        Self::open_with_shutdown_flag(
            account_dir,
            media_max_bytes,
            Arc::new(AtomicBool::new(false)),
        )
    }

    pub fn open_with_shutdown_flag(
        account_dir: &Path,
        media_max_bytes: u64,
        external_retired: Arc<AtomicBool>,
    ) -> DomainResult<Self> {
        if external_retired.load(Ordering::SeqCst) {
            return Err(DomainError::Unavailable(
                "local store retired by sign-out or shutdown".into(),
            ));
        }
        fs::create_dir_all(account_dir)
            .map_err(|e| DomainError::Storage(format!("create account_dir: {e}")))?;
        let media_dir = account_dir.join("media-cache");
        fs::create_dir_all(&media_dir)
            .map_err(|e| DomainError::Storage(format!("create media_dir: {e}")))?;

        // Preserve the original SQLite filename across the `amsg` -> `alkemio` rename so
        // existing drafts, outbox rows, and staged `outbox-media` attachments remain intact.
        let db_path = account_dir.join("amsg-local.sqlite3");
        let mut conn = Connection::open(&db_path)
            .map_err(|e| DomainError::Storage(format!("open sqlite: {e}")))?;
        let retired = Arc::new(AtomicBool::new(false));
        let retired_for_hook = retired.clone();
        let external_for_hook = external_retired.clone();
        // Install SQLite's native `sqlite3_commit_hook` IMMEDIATELY after `Connection::open`
        // (BEFORE schema DDL and upgrade migrations!) so if `force_shutdown()` sets
        // `external_retired = true` while activation is opening the store, no schema or
        // migration transaction can commit past the retirement boundary (ADR-0008).
        conn.commit_hook(Some(move || {
            retired_for_hook.load(Ordering::SeqCst) || external_for_hook.load(Ordering::SeqCst)
        }));
        if external_retired.load(Ordering::SeqCst) {
            return Err(DomainError::Unavailable(
                "local store retired by sign-out or shutdown".into(),
            ));
        }
        conn.execute_batch(SCHEMA_SQL).map_err(sql_err)?;
        // Install the collaboration tables before any chat or journal worker
        // can start. Snapshot and journal writes keep their own FULL connection.
        conn.execute_batch(collab::SCHEMA).map_err(sql_err)?;
        seed_builtin_chat_folders_on(&conn)?;
        ensure_column(
            &conn,
            "rooms",
            "membership_gen",
            "INTEGER NOT NULL DEFAULT 1",
        )?;
        ensure_column(
            &conn,
            "room_sync_state",
            "dirty_rev",
            "INTEGER NOT NULL DEFAULT 0",
        )?;
        ensure_column(
            &conn,
            "room_dirty_targets",
            "dirty_rev",
            "INTEGER NOT NULL DEFAULT 0",
        )?;
        ensure_column(
            &conn,
            "room_pending_receipts",
            "clear_unread",
            "INTEGER NOT NULL DEFAULT 0",
        )?;
        ensure_column(&conn, "rooms", "local_read_receipt_ts_ms", "INTEGER")?;
        ensure_column(
            &conn,
            "room_sync_state",
            "needs_fully_read_recheck",
            "INTEGER NOT NULL DEFAULT 0",
        )?;
        ensure_column(
            &conn,
            "room_sync_state",
            "recheck_rev",
            "INTEGER NOT NULL DEFAULT 0",
        )?;
        ensure_column(
            &conn,
            "room_event_write_revs",
            "read_rev",
            "INTEGER NOT NULL DEFAULT 0",
        )?;
        ensure_column(
            &conn,
            "room_event_write_revs",
            "fg_edit_commit_rev",
            "INTEGER NOT NULL DEFAULT 0",
        )?;
        ensure_column(&conn, "messages", "applied_edit_id", "TEXT")?;
        ensure_column(
            &conn,
            "messages",
            "edit_body_suppressed",
            "INTEGER NOT NULL DEFAULT 0",
        )?;
        ensure_column(
            &conn,
            "messages",
            "server_ts_observed",
            "INTEGER NOT NULL DEFAULT 0",
        )?;
        ensure_column(
            &conn,
            "room_relation_targets",
            "is_reaction",
            "INTEGER NOT NULL DEFAULT 0",
        )?;
        ensure_column(
            &conn,
            "room_redacted_events",
            "is_reaction",
            "INTEGER NOT NULL DEFAULT 0",
        )?;
        ensure_column(&conn, "outbox", "retry_count", "INTEGER NOT NULL DEFAULT 0")?;
        ensure_column(&conn, "outbox", "next_retry_at_ms", "INTEGER")?;
        ensure_column(&conn, "actor_profiles", "actor_kind", "TEXT")?;
        conn.execute(
            "CREATE INDEX IF NOT EXISTS idx_actor_profiles_kind ON actor_profiles (actor_kind) WHERE actor_kind IS NOT NULL",
            [],
        )
        .map_err(sql_err)?;
        ensure_column(&conn, "rooms", "reset_cutoff_ts_ms", "INTEGER")?;
        ensure_column(
            &conn,
            "rooms",
            "reset_cutoff_unverified",
            "INTEGER NOT NULL DEFAULT 0",
        )?;
        ensure_column(&conn, "rooms", "pending_unverified_sync_json", "TEXT")?;
        ensure_column(&conn, "rooms", "verified_rejected_sync_key", "TEXT")?;
        ensure_column(
            &conn,
            "rooms",
            "is_marked_unread",
            "INTEGER NOT NULL DEFAULT 0",
        )?;
        ensure_column(
            &conn,
            "rooms",
            "marked_unread_rev",
            "INTEGER NOT NULL DEFAULT 0",
        )?;
        ensure_column(&conn, "rooms", "archive_rev", "INTEGER NOT NULL DEFAULT 0")?;
        ensure_column(&conn, "drafts", "draft_rev", "INTEGER NOT NULL DEFAULT 0")?;
        ensure_column(
            &conn,
            "thread_drafts",
            "draft_rev",
            "INTEGER NOT NULL DEFAULT 0",
        )?;
        // Seed `recheck_rev_seq` during open BEFORE any worker can run so an upgraded DB
        // holding a pending probe (e.g. `recheck_rev = 1`, no `kv_meta` row yet) can never
        // reuse revision 1 if 403/404 cleanup deletes `room_sync_state` before the first allocation.
        conn.execute(
            "INSERT OR IGNORE INTO kv_meta (key, value)
             VALUES ('recheck_rev_seq', CAST((SELECT COALESCE(MAX(recheck_rev), 0) FROM room_sync_state) AS TEXT))",
            [],
        )
        .map_err(sql_err)?;
        // One-time upgrade migration: pre-`server_ts_observed` databases could have copied
        // fast client-clock outbox timestamps into `rooms.last_message_ts_ms` and
        // `rooms.reset_cutoff_ts_ms`. Scrub unverified `last_message_ts_ms` so Sliding Sync
        // re-establishes authoritative server `origin_server_ts` (without `a.max(inflated_b)`),
        // while RETAINING any existing `reset_cutoff_ts_ms` marked `reset_cutoff_unverified = 1`
        // so pre-reset Sliding Sync replays remain rejected AND authoritative `/messages`
        // reconciliation repairs any inflated cutoff once a post-reset message is observed.
        let migrated_provenance: bool = conn
            .query_row(
                "SELECT 1 FROM kv_meta WHERE key = 'migrated_server_ts_provenance_v2'",
                [],
                |_| Ok(true),
            )
            .optional()
            .map_err(sql_err)?
            .unwrap_or(false);
        if !migrated_provenance {
            let tx = conn.transaction().map_err(sql_err)?;
            let room_rows: Vec<(String, String, Option<i64>)> = {
                let mut stmt = tx
                    .prepare("SELECT id, summary_json, reset_cutoff_ts_ms FROM rooms")
                    .map_err(sql_err)?;
                let rows = stmt
                    .query_map([], |r| {
                        Ok((
                            r.get::<_, String>(0)?,
                            r.get::<_, String>(1)?,
                            r.get::<_, Option<i64>>(2)?,
                        ))
                    })
                    .map_err(sql_err)?;
                rows.collect::<Result<Vec<_>, _>>().map_err(sql_err)?
            };
            for (room_id_key, raw_json, existing_cutoff) in room_rows {
                let unverified_flag = i64::from(existing_cutoff.is_some());
                if let Ok(mut room) = serde_json::from_str::<RoomSummary>(&raw_json)
                    && room.last_message_ts_ms.is_some()
                {
                    room.last_message_ts_ms = None;
                    let updated_json = serde_json::to_string(&room).map_err(ser_err)?;
                    tx.execute(
                        "UPDATE rooms SET last_message_ts_ms = NULL, reset_cutoff_unverified = ?1, pending_unverified_sync_json = NULL, summary_json = ?2 WHERE id = ?3",
                        params![unverified_flag, updated_json, room_id_key],
                    )
                    .map_err(sql_err)?;
                } else {
                    tx.execute(
                        "UPDATE rooms SET last_message_ts_ms = NULL, reset_cutoff_unverified = ?1, pending_unverified_sync_json = NULL WHERE id = ?2",
                        params![unverified_flag, room_id_key],
                    )
                    .map_err(sql_err)?;
                }
                if existing_cutoff.is_some() {
                    tx.execute(
                        "INSERT INTO room_sync_state (room_id, needs_reconcile, dirty_rev)
                         VALUES (?1, 1, 1)
                         ON CONFLICT(room_id) DO UPDATE SET
                             needs_reconcile = 1,
                             dirty_rev = room_sync_state.dirty_rev + 1",
                        params![room_id_key],
                    )
                    .map_err(sql_err)?;
                }
            }
            tx.execute(
                "INSERT OR REPLACE INTO kv_meta (key, value) VALUES ('migrated_server_ts_provenance_v2', '1')",
                [],
            )
            .map_err(sql_err)?;
            tx.commit().map_err(sql_err)?;
        }

        // One-time upgrade migration: pre-provenance databases could have populated
        // `rooms.local_read_receipt_ts_ms` (and cached `fully_read_up_to_ts_ms` /
        // `peer_read_up_to_ts_ms` in `summary_json`) from an unhydrated outbox-confirmed row's
        // fast client clock (`server_ts_observed = 0`), suppressing Sliding Sync unread counts
        // through monotonic `max`. Scrub `local_read_receipt_ts_ms` and re-derive read-marker
        // timestamps strictly from server-observed rows (`server_ts_observed = 1` /
        // `room_event_timestamps`).
        let migrated_read_watermarks: bool = conn
            .query_row(
                "SELECT 1 FROM kv_meta WHERE key = 'migrated_local_read_receipt_ts_v1'",
                [],
                |_| Ok(true),
            )
            .optional()
            .map_err(sql_err)?
            .unwrap_or(false);
        if !migrated_read_watermarks {
            let tx = conn.transaction().map_err(sql_err)?;
            let room_rows: Vec<(String, String)> = {
                let mut stmt = tx
                    .prepare("SELECT id, summary_json FROM rooms")
                    .map_err(sql_err)?;
                let rows = stmt
                    .query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))
                    .map_err(sql_err)?;
                rows.collect::<Result<Vec<_>, _>>().map_err(sql_err)?
            };
            for (room_id_key, raw_json) in room_rows {
                if let Ok(mut room) = serde_json::from_str::<RoomSummary>(&raw_json) {
                    let verified_fr_ts = match room.fully_read_event_id {
                        Some(fr_id) => {
                            let ts = message_timestamp_on(&tx, &room_id_key, fr_id)?;
                            if ts.is_none() {
                                enqueue_dirty_target_if_not_missing_on(&tx, &room_id_key, fr_id)?;
                            }
                            ts
                        }
                        None => None,
                    };
                    let verified_peer_ts = match room.peer_read_event_id {
                        Some(peer_id) => message_timestamp_on(&tx, &room_id_key, peer_id)?,
                        None => None,
                    };
                    if room.fully_read_up_to_ts_ms != verified_fr_ts
                        || room.peer_read_up_to_ts_ms != verified_peer_ts
                    {
                        room.fully_read_up_to_ts_ms = verified_fr_ts;
                        room.peer_read_up_to_ts_ms = verified_peer_ts;
                        let updated_json = serde_json::to_string(&room).map_err(ser_err)?;
                        tx.execute(
                            "UPDATE rooms SET local_read_receipt_ts_ms = NULL, summary_json = ?1 WHERE id = ?2",
                            params![updated_json, room_id_key],
                        )
                        .map_err(sql_err)?;
                    } else {
                        tx.execute(
                            "UPDATE rooms SET local_read_receipt_ts_ms = NULL WHERE id = ?1",
                            params![room_id_key],
                        )
                        .map_err(sql_err)?;
                    }
                } else {
                    tx.execute(
                        "UPDATE rooms SET local_read_receipt_ts_ms = NULL WHERE id = ?1",
                        params![room_id_key],
                    )
                    .map_err(sql_err)?;
                }
            }
            tx.execute(
                "INSERT OR REPLACE INTO kv_meta (key, value) VALUES ('migrated_local_read_receipt_ts_v1', '1')",
                [],
            )
            .map_err(sql_err)?;
            tx.commit().map_err(sql_err)?;
        }

        if external_retired.load(Ordering::SeqCst) {
            return Err(DomainError::Unavailable(
                "local store retired by sign-out or shutdown".into(),
            ));
        }
        // Dedicated read-only WAL connection so UI hot-path reads (`list_timeline`,
        // `list_conversations`, `badge_summary`, `list_chat_folders`, etc.) never block
        // behind background Sliding Sync or history hydration write transactions.
        let read_conn =
            Connection::open_with_flags(&db_path, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY)
                .map_err(|e| DomainError::Storage(format!("open readonly sqlite: {e}")))?;
        read_conn
            .execute_batch(
                "PRAGMA query_only = ON;\
                 PRAGMA busy_timeout = 5000;\
                 PRAGMA temp_store = MEMORY;\
                 PRAGMA cache_size = -16384;\
                 PRAGMA mmap_size = 67108864;",
            )
            .map_err(sql_err)?;

        let interrupt_handle = conn.get_interrupt_handle();
        let read_interrupt_handle = read_conn.get_interrupt_handle();
        Ok(Self {
            collab: Mutex::new(None),
            conn: Mutex::new(conn),
            read_conn: Mutex::new(read_conn),
            retired,
            external_retired,
            room_reset_epoch: Arc::new(AtomicU64::new(0)),
            interrupt_handle,
            read_interrupt_handle,
            account_dir: account_dir.to_path_buf(),
            media_dir,
            media_max_bytes,
        })
    }

    pub fn room_reset_epoch_handle(&self) -> Arc<AtomicU64> {
        self.room_reset_epoch.clone()
    }

    /// Lock-free retirement for sign-out, account switch, graceful shutdown, and `force_shutdown`:
    /// flips `retired = true` (enforced atomically inside SQLite `COMMIT` via `commit_hook`) and
    /// signals `sqlite3_interrupt()` without acquiring `self.conn`.
    pub fn retire_lock_free(&self) {
        self.retired.store(true, Ordering::SeqCst);
        self.interrupt_handle.interrupt();
        self.read_interrupt_handle.interrupt();
    }

    pub fn is_retired(&self) -> bool {
        self.retired.load(Ordering::SeqCst) || self.external_retired.load(Ordering::SeqCst)
    }

    pub fn account_dir(&self) -> &Path {
        &self.account_dir
    }

    /// Acquires an OS-level advisory lock serializing outbox media staging + SQLite enqueue
    /// against startup orphan reclamation across engines and processes sharing `account_dir`.
    pub fn lock_outbox_media(&self) -> DomainResult<fs::File> {
        fs::create_dir_all(&self.account_dir)
            .map_err(|e| DomainError::Storage(format!("create account dir: {e}")))?;
        let lock_path = self.account_dir.join(".outbox-media.lock");
        let file = fs::OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .truncate(false)
            .open(&lock_path)
            .map_err(|e| DomainError::Storage(format!("open outbox media lock: {e}")))?;
        file.lock()
            .map_err(|e| DomainError::Storage(format!("acquire outbox media lock: {e}")))?;
        Ok(file)
    }

    /// Atomically copies attachment bytes into `<account_dir>/outbox-media/<txn_id>` via a
    /// `.part` temporary file + `rename` so pending uploads are never partially published and
    /// remain readable even if the original picker file is removed.
    pub fn stage_outbox_media(&self, txn_id: Uuid, source_path: &str) -> DomainResult<String> {
        let dir = self.account_dir.join("outbox-media");
        fs::create_dir_all(&dir)
            .map_err(|e| DomainError::Storage(format!("create outbox media dir: {e}")))?;
        let tmp = dir.join(format!("{txn_id}.part"));
        let dest = dir.join(txn_id.to_string());
        if let Err(e) = fs::copy(source_path, &tmp) {
            let _ = fs::remove_file(&tmp);
            return Err(DomainError::Storage(format!(
                "stage media attachment {source_path}: {e}"
            )));
        }
        if let Err(e) = fs::rename(&tmp, &dest) {
            let _ = fs::remove_file(&tmp);
            return Err(DomainError::Storage(format!(
                "publish staged media attachment {source_path}: {e}"
            )));
        }
        Ok(dest.to_string_lossy().into_owned())
    }

    /// Stages media bytes from an already-opened reader (such as an open `media_cache` file
    /// handle) into `<account_dir>/outbox-media/<txn_id>` atomically via `.part` + `rename`.
    /// Holding an open handle across cache lookup -> staging makes media forwarding immune to
    /// concurrent LRU cache eviction unlinking the cache path.
    pub fn stage_outbox_media_from_reader<R: std::io::Read>(
        &self,
        txn_id: Uuid,
        reader: &mut R,
    ) -> DomainResult<String> {
        let dir = self.account_dir.join("outbox-media");
        fs::create_dir_all(&dir)
            .map_err(|e| DomainError::Storage(format!("create outbox media dir: {e}")))?;
        let tmp = dir.join(format!("{txn_id}.part"));
        let dest = dir.join(txn_id.to_string());
        let copy_res: std::io::Result<()> = (|| {
            let mut out = fs::File::create(&tmp)?;
            std::io::copy(reader, &mut out)?;
            out.flush()?;
            Ok(())
        })();
        if let Err(e) = copy_res {
            let _ = fs::remove_file(&tmp);
            return Err(DomainError::Storage(format!(
                "stage media attachment {txn_id}: {e}"
            )));
        }
        if let Err(e) = fs::rename(&tmp, &dest) {
            let _ = fs::remove_file(&tmp);
            return Err(DomainError::Storage(format!(
                "publish staged media attachment {txn_id}: {e}"
            )));
        }
        Ok(dest.to_string_lossy().into_owned())
    }

    /// Stages in-memory media bytes into `<account_dir>/outbox-media/<txn_id>` atomically via
    /// `.part` + `rename`, avoiding any dependency on `media_cache` survival after download.
    pub fn stage_outbox_media_bytes(&self, txn_id: Uuid, bytes: &[u8]) -> DomainResult<String> {
        let mut cursor = std::io::Cursor::new(bytes);
        self.stage_outbox_media_from_reader(txn_id, &mut cursor)
    }

    /// Removes a staged attachment copy inside `<account_dir>/outbox-media/` (no-op for external paths).
    pub fn remove_staged_outbox_media(&self, local_path: &str) {
        let staged_root = self.account_dir.join("outbox-media");
        let candidate = Path::new(local_path);
        if candidate.starts_with(&staged_root) {
            let _ = fs::remove_file(candidate);
        }
    }

    /// Removes any staged files in `<account_dir>/outbox-media/` whose `txn_id` is no longer in
    /// SQLite's `outbox` table. Callers MUST hold `lock_outbox_media()`.
    pub fn reclaim_orphaned_outbox_media(&self) {
        let dir = self.account_dir.join("outbox-media");
        let Ok(entries) = fs::read_dir(&dir) else {
            return;
        };
        let Ok(active_txns) = self.list_all_outbox_txn_ids() else {
            return;
        };
        for entry in entries.flatten() {
            let path = entry.path();
            if !path.is_file() {
                continue;
            }
            let name = entry.file_name();
            let Some(name_str) = name.to_str() else {
                let _ = fs::remove_file(&path);
                continue;
            };
            if !active_txns.contains(name_str) {
                let _ = fs::remove_file(&path);
            }
        }
    }

    /// Resets any `Sending` outbox items back to `Pending` on startup after a crash/restart.
    pub fn recover_in_flight_outbox(&self) -> DomainResult<usize> {
        let conn = self.lock()?;
        conn.execute(
            "UPDATE outbox SET state = 'pending', next_retry_at_ms = NULL WHERE state = 'sending'",
            [],
        )
        .map_err(sql_err)
    }

    // ---- Rooms ----

    /// Atomically upserts all currently joined rooms and removes any cached room rows
    /// that are no longer joined (reconciling leaves, kicks, and bans).
    pub fn sync_rooms(&self, joined_rooms: &[RoomSummary]) -> DomainResult<usize> {
        self.sync_rooms_fenced(joined_rooms, &HashSet::new())
    }

    /// Generation-fenced variant of [`LocalStore::sync_rooms`]: for any room in
    /// `reset_fenced_rooms` (projected from a Sliding Sync tick that started before a
    /// Virtual Contributor conversation reset) OR any room whose incoming preview timestamp
    /// is at or before its persisted `reset_cutoff_ts_ms`, preserves the cleared post-reset
    /// preview/unread/marker state instead of writing deleted pre-reset text back.
    pub fn sync_rooms_fenced(
        &self,
        joined_rooms: &[RoomSummary],
        reset_fenced_rooms: &HashSet<RoomId>,
    ) -> DomainResult<usize> {
        Ok(self
            .sync_rooms_fenced_with_departed(joined_rooms, reset_fenced_rooms)?
            .len())
    }

    /// Returns every cached room ID currently in `rooms` that is absent from `joined_rooms`,
    /// without mutating SQLite. Used by the core engine to acquire room-lifecycle reset guards
    /// BEFORE committing Sliding Sync departures so in-flight receipts abort with zero gap.
    pub fn list_departing_room_ids(
        &self,
        joined_rooms: &[RoomSummary],
    ) -> DomainResult<Vec<RoomId>> {
        let conn = self.lock()?;
        let joined_ids: HashSet<String> = joined_rooms.iter().map(|r| r.id.0.to_string()).collect();
        // Only conversation rooms (`direct`/`group`) are tracked by persistent Sliding Sync lists;
        // Space `updates`/`comments`/`discussion` rooms use temporary `room_subscriptions` and are
        // not departing when released (`ADR-0018`, `server-go#349`).
        let mut stmt = conn
            .prepare("SELECT id FROM rooms WHERE kind IN ('direct', 'group')")
            .map_err(sql_err)?;
        let rows = stmt
            .query_map([], |r| r.get::<_, String>(0))
            .map_err(sql_err)?;
        let mut departing = Vec::new();
        for row in rows {
            let id = row.map_err(sql_err)?;
            if !joined_ids.contains(&id)
                && let Ok(uuid) = Uuid::parse_str(&id)
            {
                departing.push(RoomId(uuid));
            }
        }
        Ok(departing)
    }

    /// Variant of [`LocalStore::sync_rooms_fenced`] returning the departed [`RoomId`]s removed
    /// during reconciliation.
    pub fn sync_rooms_fenced_with_departed(
        &self,
        joined_rooms: &[RoomSummary],
        reset_fenced_rooms: &HashSet<RoomId>,
    ) -> DomainResult<Vec<RoomId>> {
        match self.sync_rooms_fenced_inner(joined_rooms, reset_fenced_rooms, None)? {
            GuardedRoomSyncOutcome::Committed(departed) => Ok(departed),
            GuardedRoomSyncOutcome::NeedsGuards(_) => {
                unreachable!("unguarded sync never requests guards")
            }
        }
    }

    /// Atomically reconciles `joined_rooms` ONLY if every departing room currently in SQLite is
    /// already present in `guarded_departures`. If a concurrent `upsert_room` introduced an
    /// unguarded departing room after the caller's scan, returns
    /// [`GuardedRoomSyncOutcome::NeedsGuards`] without modifying or committing SQLite so the
    /// caller can acquire pre-commit lifecycle guards and retry with zero unguarded deletion gap.
    pub fn try_sync_rooms_fenced_with_guarded_departures(
        &self,
        joined_rooms: &[RoomSummary],
        reset_fenced_rooms: &HashSet<RoomId>,
        guarded_departures: &HashSet<RoomId>,
    ) -> DomainResult<GuardedRoomSyncOutcome> {
        self.sync_rooms_fenced_inner(joined_rooms, reset_fenced_rooms, Some(guarded_departures))
    }

    fn sync_rooms_fenced_inner(
        &self,
        joined_rooms: &[RoomSummary],
        reset_fenced_rooms: &HashSet<RoomId>,
        guarded_departures: Option<&HashSet<RoomId>>,
    ) -> DomainResult<GuardedRoomSyncOutcome> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;

        let joined_ids: HashSet<String> = joined_rooms.iter().map(|r| r.id.0.to_string()).collect();

        #[derive(serde::Serialize, serde::Deserialize)]
        struct PendingUnverifiedSync {
            event_id: MessageId,
            timestamp_ms: Option<i64>,
            unread_count: u32,
            highlight_count: u32,
        }
        struct ExistingRoomRow {
            summary: RoomSummary,
            local_read_ts: Option<i64>,
            reset_cutoff_ts: Option<i64>,
            reset_cutoff_unverified: bool,
            membership_gen: i64,
            pending_unverified_event_id: Option<MessageId>,
            verified_rejected_sync_key: Option<String>,
        }

        let existing_rows: HashMap<String, ExistingRoomRow> = {
            let mut stmt = tx
                .prepare(
                    "SELECT id, summary_json, local_read_receipt_ts_ms, reset_cutoff_ts_ms, reset_cutoff_unverified, membership_gen, pending_unverified_sync_json, verified_rejected_sync_key FROM rooms",
                )
                .map_err(sql_err)?;
            let mut map = HashMap::new();
            let rows = stmt
                .query_map([], |r| {
                    Ok((
                        r.get::<_, String>(0)?,
                        r.get::<_, String>(1)?,
                        r.get::<_, Option<i64>>(2)?,
                        r.get::<_, Option<i64>>(3)?,
                        r.get::<_, i64>(4)? != 0,
                        r.get::<_, i64>(5)?,
                        r.get::<_, Option<String>>(6)?,
                        r.get::<_, Option<String>>(7)?,
                    ))
                })
                .map_err(sql_err)?;
            for row in rows {
                let (
                    id,
                    raw_json,
                    local_read_ts,
                    reset_cutoff_ts,
                    reset_cutoff_unverified,
                    membership_gen,
                    pending_raw,
                    verified_rejected_sync_key,
                ) = row.map_err(sql_err)?;
                let pending_unverified_event_id = pending_raw
                    .as_deref()
                    .and_then(|s| serde_json::from_str::<PendingUnverifiedSync>(s).ok())
                    .map(|p| p.event_id);
                if let Ok(parsed) = serde_json::from_str::<RoomSummary>(&raw_json) {
                    map.insert(
                        id,
                        ExistingRoomRow {
                            summary: parsed,
                            local_read_ts,
                            reset_cutoff_ts,
                            reset_cutoff_unverified,
                            membership_gen,
                            pending_unverified_event_id,
                            verified_rejected_sync_key,
                        },
                    );
                }
            }
            map
        };

        if let Some(allowed) = guarded_departures {
            let mut missing_guards = Vec::new();
            for (id, existing) in &existing_rows {
                // Only conversation rooms (`Direct`/`Group`) are tracked by persistent Sliding
                // Sync lists; Space `Updates`/`Comments`/`Discussion` rooms use temporary
                // `room_subscriptions` and stop appearing in `joined_rooms` upon lease release,
                // which is NOT a leave/kick/ban (`ADR-0018`, `server-go#349`).
                if existing.summary.kind.is_conversation()
                    && !joined_ids.contains(id)
                    && let Ok(uuid) = Uuid::parse_str(id)
                    && !allowed.contains(&RoomId(uuid))
                {
                    missing_guards.push(RoomId(uuid));
                }
            }
            if !missing_guards.is_empty() {
                return Ok(GuardedRoomSyncOutcome::NeedsGuards(missing_guards));
            }
        }

        let mut departed_rooms = Vec::new();
        for (id, existing) in &existing_rows {
            if existing.summary.kind.is_conversation() && !joined_ids.contains(id) {
                tx.execute("DELETE FROM rooms WHERE id = ?1", params![id])
                    .map_err(sql_err)?;
                tx.execute("DELETE FROM thread_drafts WHERE room_id = ?1", params![id])
                    .map_err(sql_err)?;
                tx.execute(
                    "DELETE FROM chat_folder_members WHERE room_id = ?1",
                    params![id],
                )
                .map_err(sql_err)?;
                delete_room_sync_state_on(&tx, id)?;
                tx.execute(
                    "DELETE FROM room_pending_receipts WHERE room_id = ?1",
                    params![id],
                )
                .map_err(sql_err)?;
                tx.execute(
                    "DELETE FROM room_peer_reads WHERE room_id = ?1",
                    params![id],
                )
                .map_err(sql_err)?;
                tx.execute(
                    "DELETE FROM room_event_timestamps WHERE room_id = ?1",
                    params![id],
                )
                .map_err(sql_err)?;
                tx.execute(
                    "DELETE FROM room_missing_events WHERE room_id = ?1",
                    params![id],
                )
                .map_err(sql_err)?;
                if let Ok(uuid) = Uuid::parse_str(id) {
                    departed_rooms.push(RoomId(uuid));
                }
            }
        }

        let now = now_ms();
        for room in joined_rooms {
            let room_key = room.id.0.to_string();
            let mut merged = room.clone();
            let existing = existing_rows.get(&room_key);
            let is_reset_fenced = reset_fenced_rooms.contains(&room.id);
            let reset_cutoff_ts = existing.and_then(|e| e.reset_cutoff_ts);
            let reset_cutoff_unverified = existing.is_some_and(|e| e.reset_cutoff_unverified);
            let cutoff_suppressed = reset_cutoff_ts
                .is_some_and(|cutoff| merged.last_message_ts_ms.is_some_and(|ts| ts <= cutoff));
            let mut pending_unverified_sync_update: Option<Option<String>> = None;
            let mut clear_unverified_flag = false;
            if is_reset_fenced || cutoff_suppressed {
                if !is_reset_fenced
                    && cutoff_suppressed
                    && reset_cutoff_unverified
                    && let Some(event_id) = room.last_message_id
                {
                    let current_gen = existing.map_or(1, |e| e.membership_gen);
                    let candidate_key = format!("{current_gen}:{}", event_id.0);
                    let already_verified_rejected = existing.is_some_and(|e| {
                        e.verified_rejected_sync_key.as_deref() == Some(candidate_key.as_str())
                    });
                    let already_pending =
                        existing.is_some_and(|e| e.pending_unverified_event_id == Some(event_id));
                    if !already_verified_rejected {
                        // On an upgraded DB whose pre-migration `reset_cutoff_ts_ms` may have been
                        // inflated by a fast client clock, hold the candidate suppressed until
                        // authoritative `/messages` reconciliation confirms whether `event_id` is a
                        // surviving post-reset message or a deleted pre-reset replay. Always refresh
                        // the stashed counts so a newer sync tick clearing unread (e.g. read on
                        // another device) overwrites stale counts, while deduplicating the
                        // `/messages` trigger by `(membership_gen, event_id)` when already pending.
                        let candidate = PendingUnverifiedSync {
                            event_id,
                            timestamp_ms: room.last_message_ts_ms,
                            unread_count: room.unread_count,
                            highlight_count: room.highlight_count,
                        };
                        pending_unverified_sync_update =
                            Some(Some(serde_json::to_string(&candidate).map_err(ser_err)?));
                        if !already_pending {
                            tx.execute(
                                "INSERT INTO room_sync_state (room_id, needs_reconcile, dirty_rev)
                                 VALUES (?1, 1, 1)
                                 ON CONFLICT(room_id) DO UPDATE SET
                                     needs_reconcile = 1,
                                     dirty_rev = room_sync_state.dirty_rev + 1",
                                params![room_key],
                            )
                            .map_err(sql_err)?;
                        }
                    }
                }
                merged.last_message_id = None;
                merged.last_message_preview = None;
                merged.last_message_ts_ms = None;
                merged.unread_count = 0;
                merged.highlight_count = 0;
                if is_reset_fenced {
                    merged.fully_read_event_id = None;
                    merged.fully_read_up_to_ts_ms = None;
                    merged.peer_read_event_id = None;
                    merged.peer_read_up_to_ts_ms = None;
                }
            } else if reset_cutoff_unverified && merged.last_message_ts_ms.is_some() {
                // Incoming server timestamp strictly exceeds the migrated cutoff -> no longer
                // unverified.
                clear_unverified_flag = true;
                pending_unverified_sync_update = Some(None);
            }
            if let Some(prev_row) = existing {
                let prev = &prev_row.summary;
                // Compare incoming vs persisted previews using each event's OWN verified server
                // timestamp when known (never conflating `last_message_id` with an unrelated
                // `sdk_ts_ms` / `recency_stamp` bump from reactions, receipts, or cross-device
                // `m.fully_read` projections).
                let prev_id_own_ts = match prev.last_message_id {
                    Some(pid) => message_timestamp_on(&tx, &room_key, pid)?,
                    None => None,
                };
                let incoming_id_own_ts = match merged.last_message_id {
                    Some(iid) => message_timestamp_on(&tx, &room_key, iid)?,
                    None => None,
                };
                let prev_compare_ts = prev_id_own_ts.or(prev.last_message_ts_ms);
                let incoming_compare_ts = incoming_id_own_ts.or(merged.last_message_ts_ms);
                let incoming_is_same = merged.last_message_id.is_some()
                    && merged.last_message_id == prev.last_message_id;
                let incoming_is_older = match (incoming_compare_ts, prev_compare_ts) {
                    (Some(inc), Some(old)) => {
                        inc < old
                            || (inc == old
                                && prev_id_own_ts.is_some()
                                && merged
                                    .last_message_id
                                    .zip(prev.last_message_id)
                                    .is_some_and(|(inc_id, old_id)| inc_id.0 < old_id.0))
                    }
                    _ => false,
                };
                if merged.last_message_id.is_none() || incoming_is_same || incoming_is_older {
                    // Preserve the reconciled preview/id when Sliding Sync omits it, repeats the
                    // same event (which may have been edited or redacted after reconciliation),
                    // or reports an older event than our reconciled cache.
                    merged.last_message_id = prev.last_message_id;
                    merged.last_message_preview = prev.last_message_preview.clone();
                }
                merged.last_message_ts_ms =
                    match (merged.last_message_ts_ms, prev.last_message_ts_ms) {
                        (Some(a), Some(b)) => Some(a.max(b)),
                        (Some(a), None) => Some(a),
                        (None, Some(b)) => Some(b),
                        (None, None) => None,
                    };
                // Preserve `is_muted` when a Sliding Sync tick carries no `m.push_rules` update
                // (authoritative `m.push_rules` updates reconcile all rooms via
                // `apply_muted_rooms_from_push_rules`); preserve local `is_marked_unread`
                // across ticks (clearing it on reset-fenced ticks or cross-device `m.fully_read`
                // advance below).
                merged.is_muted = prev.is_muted;
                merged.is_marked_unread = if is_reset_fenced {
                    false
                } else {
                    prev.is_marked_unread
                };
                if merged.direct_peer_id.is_none() && merged.kind == RoomKind::Direct {
                    merged.direct_peer_id = prev.direct_peer_id;
                }
                // Preserve `m.fully_read` across sync ticks without regressing or guessing order
                // when either anchor's timestamp is uncached:
                // - `(Some(it), Some(pt))`: adopt `inc_id` iff `it >= pt`.
                // - Otherwise: defer `inc_id` in `room_pending_receipts` (`kind = 'fully_read'`)
                //   AND enqueue any uncached anchor (`prev_id` / `inc_id`) into `room_dirty_targets`
                //   so reconciliation fetches its exact `origin_server_ts` via `/event/{id}` and
                //   `resolve_pending_receipts_on` compares both timestamps deterministically!
                merged.fully_read_event_id = match merged.fully_read_event_id {
                    None => prev.fully_read_event_id,
                    Some(inc_id) => Some(merge_fully_read_marker_on(
                        &tx,
                        &room_key,
                        prev.fully_read_event_id,
                        inc_id,
                    )?),
                };
                // Monotonically preserve peer read receipts (`✓✓` read watermark); if an incoming
                // peer receipt's target isn't cached yet, retain it in `room_pending_receipts`.
                let incoming_peer_ts = match merged.peer_read_event_id {
                    Some(eid) => {
                        let resolved = merged
                            .peer_read_up_to_ts_ms
                            .or(message_timestamp_on(&tx, &room_key, eid)?);
                        if resolved.is_none() {
                            tx.execute(
                                "INSERT OR IGNORE INTO room_pending_receipts (room_id, kind, event_id) VALUES (?1, 'peer_read', ?2)",
                                params![room_key, eid.0.to_string()],
                            )
                            .map_err(sql_err)?;
                        }
                        resolved
                    }
                    None => merged.peer_read_up_to_ts_ms,
                };
                match (prev.peer_read_up_to_ts_ms, incoming_peer_ts) {
                    (Some(old_ts), Some(inc_ts)) if inc_ts < old_ts => {
                        merged.peer_read_event_id = prev.peer_read_event_id;
                        merged.peer_read_up_to_ts_ms = Some(old_ts);
                    }
                    (Some(old_ts), None) => {
                        merged.peer_read_event_id = prev.peer_read_event_id;
                        merged.peer_read_up_to_ts_ms = Some(old_ts);
                    }
                    (None, None) if merged.peer_read_event_id.is_none() => {
                        merged.peer_read_event_id = prev.peer_read_event_id;
                        merged.peer_read_up_to_ts_ms = prev.peer_read_up_to_ts_ms;
                    }
                    (_, ts) => {
                        merged.peer_read_up_to_ts_ms = ts;
                    }
                }
            } else if let Some(eid) = merged.peer_read_event_id
                && merged.peer_read_up_to_ts_ms.is_none()
            {
                let resolved = message_timestamp_on(&tx, &room_key, eid)?;
                if resolved.is_none() {
                    tx.execute(
                        "INSERT OR IGNORE INTO room_pending_receipts (room_id, kind, event_id) VALUES (?1, 'peer_read', ?2)",
                        params![room_key, eid.0.to_string()],
                    )
                    .map_err(sql_err)?;
                }
                merged.peer_read_up_to_ts_ms = resolved;
            }
            // Populate `fully_read_up_to_ts_ms` monotonically from cached `messages` or
            // `room_event_timestamps` (preserving redacted marker timestamps too).
            merged.fully_read_up_to_ts_ms = match merged.fully_read_event_id {
                Some(fr_id) => {
                    let cached_ts = message_timestamp_on(&tx, &room_key, fr_id)?;
                    let prev_ts = existing.and_then(|e| {
                        (e.summary.fully_read_event_id == Some(fr_id))
                            .then_some(e.summary.fully_read_up_to_ts_ms)
                            .flatten()
                    });
                    let resolved = match (cached_ts, prev_ts, merged.fully_read_up_to_ts_ms) {
                        (Some(a), Some(b), _) => Some(a.max(b)),
                        (Some(a), None, _) => Some(a),
                        (None, Some(b), _) => Some(b),
                        (None, None, c) => c,
                    };
                    if resolved.is_none() {
                        enqueue_dirty_target_if_not_missing_on(&tx, &room_key, fr_id)?;
                    }
                    resolved
                }
                None => None,
            };
            // Only suppress stale Sliding Sync unread/highlight counts when THIS client's own
            // confirmed `m.read` / `m.read.private` receipt (`local_read_receipt_ts_ms`) strictly
            // covers `merged.last_message_ts_ms`. Never suppress from `m.fully_read` alone because
            // `server-go` computes unread counters from `m.read` / `m.read.private`.
            if let (Some(local_read_ts), Some(last_ts)) = (
                existing.and_then(|e| e.local_read_ts),
                merged.last_message_ts_ms,
            ) && local_read_ts >= last_ts
            {
                merged.unread_count = 0;
                merged.highlight_count = 0;
            }
            // If another device strictly advanced `m.fully_read` to cover the latest message and
            // server unread is 0, auto-clear any stale local `is_marked_unread` flag (without
            // clearing manual "Mark as Unread" when `m.fully_read` did not advance).
            let prev_fully_read = existing.and_then(|e| e.summary.fully_read_event_id);
            if merged.is_marked_unread
                && merged.unread_count == 0
                && let Some(fr_id) = merged.fully_read_event_id
                && merged.fully_read_event_id != prev_fully_read
                && receipt_covers_latest(
                    fr_id,
                    merged.fully_read_up_to_ts_ms,
                    merged.last_message_id,
                    merged.last_message_ts_ms,
                )
            {
                merged.is_marked_unread = false;
            }
            if let Some(last_id) = merged.last_message_id
                && is_event_redacted_on(&tx, &room_key, &last_id.0.to_string())?
            {
                merged.last_message_preview = None;
            }
            apply_direct_peer_kind_on(&tx, &mut merged)?;
            let new_membership_gen = if existing.is_some() {
                0
            } else {
                allocate_membership_gen(&tx)?
            };
            let json = serde_json::to_string(&merged).map_err(ser_err)?;
            tx.execute(
                r#"
                INSERT INTO rooms (id, kind, is_pinned, is_muted, is_archived, is_marked_unread, unread_count, last_message_ts_ms, summary_json, updated_at_ms, membership_gen)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)
                ON CONFLICT(id) DO UPDATE SET
                    kind = excluded.kind,
                    is_pinned = excluded.is_pinned,
                    is_muted = excluded.is_muted,
                    is_archived = excluded.is_archived,
                    archive_rev = CASE WHEN rooms.is_archived != excluded.is_archived THEN rooms.archive_rev + 1 ELSE rooms.archive_rev END,
                    is_marked_unread = excluded.is_marked_unread,
                    unread_count = excluded.unread_count,
                    last_message_ts_ms = excluded.last_message_ts_ms,
                    summary_json = excluded.summary_json,
                    updated_at_ms = excluded.updated_at_ms
                "#,
                params![
                    room_key,
                    room_kind_key(merged.kind),
                    merged.is_pinned as i64,
                    merged.is_muted as i64,
                    merged.is_archived as i64,
                    merged.is_marked_unread as i64,
                    merged.unread_count as i64,
                    merged.last_message_ts_ms,
                    json,
                    now,
                    new_membership_gen,
                ],
            )
            .map_err(sql_err)?;
            if clear_unverified_flag {
                tx.execute(
                    "UPDATE rooms SET reset_cutoff_unverified = 0, pending_unverified_sync_json = NULL, verified_rejected_sync_key = NULL WHERE id = ?1",
                    params![room_key],
                )
                .map_err(sql_err)?;
            } else if let Some(pending_json) = pending_unverified_sync_update {
                tx.execute(
                    "UPDATE rooms SET pending_unverified_sync_json = ?1 WHERE id = ?2",
                    params![pending_json, room_key],
                )
                .map_err(sql_err)?;
            }
            reconcile_room_folder_tags_on(&tx, &room_key, &room.folder_ids, now)?;
        }

        tx.commit().map_err(sql_err)?;
        if !departed_rooms.is_empty() {
            self.room_reset_epoch.fetch_add(1, Ordering::SeqCst);
        }
        Ok(GuardedRoomSyncOutcome::Committed(departed_rooms))
    }

    /// Persists known redacted `m.reaction` event IDs (even when their parent relation link
    /// was already stripped by the server) with `is_reaction = 1` in `room_redacted_events`,
    /// clears any cached parent's `reacted_by_me` / `my_reaction_event_id` for those reactions,
    /// and returns the deduplicated list of rooms whose cached timeline messages were mutated.
    pub fn record_redacted_reactions(
        &self,
        reactions: &[(RoomId, MessageId)],
    ) -> DomainResult<Vec<RoomId>> {
        if reactions.is_empty() {
            return Ok(Vec::new());
        }
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let mut mutated_rooms = Vec::new();
        let mut seen = HashSet::new();
        for &(room_id, rxn_id) in reactions {
            if !mark_redacted_reactions_on(
                &tx,
                &room_id.0.to_string(),
                &[rxn_id],
                None,
                None,
                true,
            )?
            .is_empty()
                && seen.insert(room_id)
            {
                mutated_rooms.push(room_id);
            }
        }
        tx.commit().map_err(sql_err)?;
        Ok(mutated_rooms)
    }

    /// Immediately applies relation links, known redacted reactions, wire-redacted items, and
    /// explicit `m.room.redaction` targets already received from `/messages` under the room's
    /// `expected_membership_gen` fence BEFORE reconciliation fetches the next page or issues
    /// follow-up `/event/{id}` lookups.
    /// Updates `self_bumped_write_revs` in place across multiple reaction cleanups on the same
    /// message (and across pages) whenever no concurrent writer had already advanced the event
    /// past `max(expected_max_write_seq, prior_self_rev)`.
    /// Returns `Ok(Some(BackfillRedactionResult))` if the generation matched, or `Ok(None)` if
    /// the room departed/rejoined under a newer generation.
    #[allow(clippy::too_many_arguments)]
    pub fn record_backfill_redactions_fenced(
        &self,
        room_id: RoomId,
        expected_membership_gen: i64,
        expected_max_write_seq: i64,
        relation_links: &[(RoomId, MessageId, MessageId, bool)],
        redacted_reactions: &[MessageId],
        wire_redacted_items: &[TimelineItem],
        explicit_redactions: &[MessageId],
        self_bumped_write_revs: &mut HashMap<MessageId, i64>,
    ) -> DomainResult<Option<BackfillRedactionResult>> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = room_id.0.to_string();
        if !room_membership_gen_matches_on(&tx, &room_key, expected_membership_gen)? {
            return Ok(None);
        }
        for &(link_room_id, rel_id, target_id, is_reaction) in relation_links {
            tx.execute(
                r#"
                INSERT INTO room_relation_targets (room_id, relation_event_id, target_event_id, is_reaction)
                VALUES (?1, ?2, ?3, ?4)
                ON CONFLICT(room_id, relation_event_id) DO UPDATE SET
                    target_event_id = excluded.target_event_id,
                    is_reaction = MAX(room_relation_targets.is_reaction, excluded.is_reaction)
                "#,
                params![
                    link_room_id.0.to_string(),
                    rel_id.0.to_string(),
                    target_id.0.to_string(),
                    i64::from(is_reaction),
                ],
            )
            .map_err(sql_err)?;
        }
        let mut tracked_self_revs = self_bumped_write_revs.clone();
        let rxn_mutated = !mark_redacted_reactions_on(
            &tx,
            &room_key,
            redacted_reactions,
            None,
            Some((expected_max_write_seq, &mut tracked_self_revs)),
            false,
        )?
        .is_empty();
        let now = now_ms();
        // Per-page backfill commit runs BEFORE later pages have delivered their `redacted_reactions`
        // or `relation_links`: record tombstones and apply ONLY exact `applied_edit_id = ?2`
        // suppression immediately, deferring legacy `applied_edit_id IS NULL` sweeps until
        // `complete_room_reconcile_with_edit_work` after all pages are collected.
        let (mutated_timeline, preview_cleared, _) = preapply_wire_redactions_with_mutation_on(
            &tx,
            &room_key,
            wire_redacted_items,
            explicit_redactions,
            false,
            None,
            Some((expected_max_write_seq, &mut tracked_self_revs)),
            false,
            now,
        )?;
        tx.commit().map_err(sql_err)?;
        *self_bumped_write_revs = tracked_self_revs;
        Ok(Some(BackfillRedactionResult {
            mutated_timeline: rxn_mutated || mutated_timeline,
            preview_cleared,
        }))
    }

    /// Persists durable event-level redaction tombstones from Sliding Sync, coerces any
    /// already-cached timeline copy to `MessageContent::Redacted`, and immediately clears
    /// `last_message_preview` on any matching room so neither stalled reconciliation nor an
    /// in-flight pre-redaction `/messages` response can restore deleted text.
    /// Returns the deduplicated list of `RoomId`s whose cached timeline messages were mutated.
    pub fn record_redactions(&self, redacted: &[(RoomId, MessageId)]) -> DomainResult<Vec<RoomId>> {
        if redacted.is_empty() {
            return Ok(Vec::new());
        }
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let now = now_ms();
        let mut mutated_timeline_rooms: Vec<RoomId> = Vec::new();
        let mut seen_rooms: HashSet<RoomId> = HashSet::new();
        for (room_id, event_id) in redacted {
            let room_key = room_id.0.to_string();
            let event_key = event_id.0.to_string();
            tx.execute(
                "INSERT OR IGNORE INTO room_redacted_events (room_id, event_id) VALUES (?1, ?2)",
                params![room_key, event_key],
            )
            .map_err(sql_err)?;
            let mut mutated_for_event =
                !clear_cached_my_reaction_on(&tx, &room_key, *event_id, None, None, true)?
                    .is_empty();
            let deleted_my_rxn = tx
                .execute(
                    "DELETE FROM room_my_reactions WHERE room_id = ?1 AND reaction_event_id = ?2",
                    params![room_key, event_key],
                )
                .map_err(sql_err)?
                > 0;
            if deleted_my_rxn {
                tx.execute(
                    "UPDATE room_relation_targets SET is_reaction = 1 WHERE room_id = ?1 AND relation_event_id = ?2",
                    params![room_key, event_key],
                )
                .map_err(sql_err)?;
            }
            tx.execute(
                "DELETE FROM room_my_reactions WHERE room_id = ?1 AND target_event_id = ?2",
                params![room_key, event_key],
            )
            .map_err(sql_err)?;
            bump_reaction_sender_rev_for_event_on(&tx, &room_key, &event_key)?;
            tx.execute(
                "DELETE FROM room_reaction_senders WHERE room_id = ?1 AND (reaction_event_id = ?2 OR target_event_id = ?2)",
                params![room_key, event_key],
            )
            .map_err(sql_err)?;

            let cached_msg: Option<String> = tx
                .query_row(
                    "SELECT item_json FROM messages WHERE id = ?1 AND room_id = ?2",
                    params![event_key, room_key],
                    |r| r.get(0),
                )
                .optional()
                .map_err(sql_err)?;
            if let Some(raw_msg) = cached_msg
                && let Ok(mut item) = serde_json::from_str::<TimelineItem>(&raw_msg)
                && item.content != MessageContent::Redacted
            {
                item.content = MessageContent::Redacted;
                item.is_edited = false;
                let updated_msg = serde_json::to_string(&item).map_err(ser_err)?;
                tx.execute(
                    "UPDATE messages SET item_json = ?1, applied_edit_id = NULL, edit_body_suppressed = 0 WHERE id = ?2",
                    params![updated_msg, event_key],
                )
                .map_err(sql_err)?;
                mutated_for_event = true;
            }

            let _ = clear_room_preview_if_matching_on(&tx, &room_key, *event_id, now)?;

            // If `event_id` was an `m.replace` edit currently applied to a cached parent message
            // (or an unverified legacy edited row), suppress the edit body IN PLACE (preserving
            // the message row and its `thread_root_id` placement), clear any matching room
            // preview, and queue an authoritative background edit refresh.
            let (scrubbed_parents, _) = scrub_parents_for_redacted_edit_on(
                &tx,
                &room_key,
                &event_key,
                deleted_my_rxn,
                true,
                now,
            )?;
            if (mutated_for_event || scrubbed_parents) && seen_rooms.insert(*room_id) {
                mutated_timeline_rooms.push(*room_id);
            }
        }
        tx.commit().map_err(sql_err)?;
        Ok(mutated_timeline_rooms)
    }

    // ---- Sync Reconciliation Cursors ----

    pub fn mark_rooms_dirty(&self, room_ids: &[RoomId]) -> DomainResult<()> {
        if room_ids.is_empty() {
            return Ok(());
        }
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        for rid in room_ids {
            tx.execute(
                r#"
                INSERT INTO room_sync_state (room_id, needs_reconcile, dirty_rev)
                VALUES (?1, 1, 1)
                ON CONFLICT(room_id) DO UPDATE SET
                    needs_reconcile = 1,
                    dirty_rev = room_sync_state.dirty_rev + 1
                "#,
                params![rid.0.to_string()],
            )
            .map_err(sql_err)?;
        }
        tx.commit().map_err(sql_err)?;
        Ok(())
    }

    /// Records older target message IDs modified by edits, reactions, or redactions so
    /// reconciliation refreshes them via `/event/{eventId}` even if outside the latest page.
    pub fn mark_dirty_targets(&self, targets: &[(RoomId, MessageId)]) -> DomainResult<()> {
        if targets.is_empty() {
            return Ok(());
        }
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        for (rid, eid) in targets {
            let target_dirty_rev = allocate_dirty_target_rev_on(&tx)?;
            tx.execute(
                r#"
                INSERT INTO room_dirty_targets (room_id, event_id, dirty_rev)
                VALUES (?1, ?2, ?3)
                ON CONFLICT(room_id, event_id) DO UPDATE SET
                    dirty_rev = excluded.dirty_rev
                "#,
                params![rid.0.to_string(), eid.0.to_string(), target_dirty_rev],
            )
            .map_err(sql_err)?;
            tx.execute(
                r#"
                INSERT INTO room_sync_state (room_id, needs_reconcile, dirty_rev)
                VALUES (?1, 1, 1)
                ON CONFLICT(room_id) DO UPDATE SET
                    needs_reconcile = 1,
                    dirty_rev = room_sync_state.dirty_rev + 1
                "#,
                params![rid.0.to_string()],
            )
            .map_err(sql_err)?;
        }
        tx.commit().map_err(sql_err)?;
        Ok(())
    }

    pub fn list_dirty_targets(&self, room_id: RoomId) -> DomainResult<Vec<MessageId>> {
        let conn = self.lock()?;
        let mut stmt = conn
            .prepare("SELECT event_id FROM room_dirty_targets WHERE room_id = ?1")
            .map_err(sql_err)?;
        stmt.query_map(params![room_id.0.to_string()], |r| r.get::<_, String>(0))
            .map_err(sql_err)?
            .map(|res| {
                let raw = res.map_err(sql_err)?;
                Uuid::parse_str(&raw)
                    .map(MessageId)
                    .map_err(|e| DomainError::Storage(format!("bad dirty target event_id: {e}")))
            })
            .collect()
    }

    pub fn clear_room_sync_state(&self, room_id: RoomId) -> DomainResult<()> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        delete_room_sync_state_on(&tx, &room_id.0.to_string())?;
        tx.commit().map_err(sql_err)?;
        Ok(())
    }

    /// Clears sync reconciliation state ONLY if `room_id` is currently absent from `rooms`,
    /// preventing a stale check from wiping work queued after a room rejoins.
    pub fn clear_room_sync_state_if_absent(&self, room_id: RoomId) -> DomainResult<bool> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = room_id.0.to_string();
        let present: Option<i64> = tx
            .query_row(
                "SELECT 1 FROM rooms WHERE id = ?1",
                params![room_key],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?;
        if present.is_some() {
            return Ok(false);
        }
        delete_room_sync_state_on(&tx, &room_key)?;
        tx.commit().map_err(sql_err)?;
        Ok(true)
    }

    /// Clears sync reconciliation state ONLY if `room_id` is either absent from `rooms` or
    /// still at `(expected_membership_gen, expected_room_rev)` with no newer dirty targets,
    /// preventing a late `403`/`404` from erasing newer work queued within the same or a
    /// rejoined membership generation.
    pub fn clear_room_sync_state_if_gen(
        &self,
        room_id: RoomId,
        expected_membership_gen: i64,
        expected_room_rev: i64,
        expected_recheck_rev: i64,
        captured_targets: &[(MessageId, i64)],
    ) -> DomainResult<bool> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = room_id.0.to_string();
        let current_gen: Option<i64> = tx
            .query_row(
                "SELECT membership_gen FROM rooms WHERE id = ?1",
                params![room_key],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?;
        if current_gen.is_some_and(|g| g != expected_membership_gen) {
            return Ok(false);
        }
        if current_gen.is_some() {
            let current_revs: Option<(i64, i64)> = tx
                .query_row(
                    "SELECT dirty_rev, recheck_rev FROM room_sync_state WHERE room_id = ?1",
                    params![room_key],
                    |r| Ok((r.get(0)?, r.get(1)?)),
                )
                .optional()
                .map_err(sql_err)?;
            if current_revs
                .is_some_and(|(rev, rrev)| rev != expected_room_rev || rrev != expected_recheck_rev)
            {
                return Ok(false);
            }
            let captured_map: HashMap<String, i64> = captured_targets
                .iter()
                .map(|(id, rev)| (id.0.to_string(), *rev))
                .collect();
            let has_newer_target = {
                let mut stmt = tx
                    .prepare(
                        "SELECT event_id, dirty_rev FROM room_dirty_targets WHERE room_id = ?1",
                    )
                    .map_err(sql_err)?;
                let mut rows = stmt.query(params![room_key]).map_err(sql_err)?;
                let mut newer = false;
                while let Some(row) = rows.next().map_err(sql_err)? {
                    let ev_id: String = row.get(0).map_err(sql_err)?;
                    let rev: i64 = row.get(1).map_err(sql_err)?;
                    if captured_map.get(&ev_id).is_none_or(|&cap| rev > cap) {
                        newer = true;
                        break;
                    }
                }
                newer
            };
            if has_newer_target {
                return Ok(false);
            }
        }
        delete_room_sync_state_on(&tx, &room_key)?;
        tx.commit().map_err(sql_err)?;
        Ok(true)
    }

    /// Persists `(room_id, relation_event_id -> target_event_id, is_reaction)` mappings observed
    /// prior to redaction so redacting a reaction whose `/event/{id}` returns `content: {}`
    /// resolves the parent message AND preserves reaction classification regardless of author.
    pub fn record_relation_targets(
        &self,
        mappings: &[(RoomId, MessageId, MessageId, bool)],
    ) -> DomainResult<()> {
        if mappings.is_empty() {
            return Ok(());
        }
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        for &(room_id, rel_id, target_id, is_reaction) in mappings {
            tx.execute(
                r#"
                INSERT INTO room_relation_targets (room_id, relation_event_id, target_event_id, is_reaction)
                VALUES (?1, ?2, ?3, ?4)
                ON CONFLICT(room_id, relation_event_id) DO UPDATE SET
                    target_event_id = excluded.target_event_id,
                    is_reaction = MAX(room_relation_targets.is_reaction, excluded.is_reaction)
                "#,
                params![
                    room_id.0.to_string(),
                    rel_id.0.to_string(),
                    target_id.0.to_string(),
                    i64::from(is_reaction),
                ],
            )
            .map_err(sql_err)?;
        }
        tx.commit().map_err(sql_err)?;
        Ok(())
    }

    /// Records a reaction authored by the current user on `target_id` so `reacted_by_me` and
    /// `my_reaction_event_id` survive refreshes against `server-go`'s `{key, count}` aggregates.
    pub fn record_my_reaction(
        &self,
        room_id: RoomId,
        target_id: MessageId,
        emoji_key: &str,
        reaction_event_id: MessageId,
    ) -> DomainResult<()> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = room_id.0.to_string();
        let target_key = target_id.0.to_string();
        let rxn_key = reaction_event_id.0.to_string();
        if !is_event_redacted_on(&tx, &room_key, &rxn_key)? {
            tx.execute(
                r#"
                INSERT INTO room_my_reactions (room_id, target_event_id, emoji_key, reaction_event_id)
                VALUES (?1, ?2, ?3, ?4)
                ON CONFLICT(room_id, reaction_event_id) DO UPDATE SET
                    target_event_id = excluded.target_event_id,
                    emoji_key = excluded.emoji_key
                "#,
                params![room_key, target_key, emoji_key, rxn_key],
            )
            .map_err(sql_err)?;
        }
        tx.execute(
            r#"
            INSERT INTO room_relation_targets (room_id, relation_event_id, target_event_id, is_reaction)
            VALUES (?1, ?2, ?3, 1)
            ON CONFLICT(room_id, relation_event_id) DO UPDATE SET
                target_event_id = excluded.target_event_id,
                is_reaction = 1
            "#,
            params![room_key, rxn_key, target_key],
        )
        .map_err(sql_err)?;
        tx.commit().map_err(sql_err)?;
        Ok(())
    }

    /// Replaces the cached set of the current user's live reactions on `target_id` with
    /// authoritative server state from `/relations/{event}/m.annotation/m.reaction`.
    pub fn set_my_reactions_for_target(
        &self,
        room_id: RoomId,
        target_id: MessageId,
        reactions: &[(String, MessageId)],
    ) -> DomainResult<()> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = room_id.0.to_string();
        let target_key = target_id.0.to_string();
        tx.execute(
            "DELETE FROM room_my_reactions WHERE room_id = ?1 AND target_event_id = ?2",
            params![room_key, target_key],
        )
        .map_err(sql_err)?;
        for (emoji_key, rxn_id) in reactions {
            let rxn_key = rxn_id.0.to_string();
            // Enforce persisted redaction tombstones so a delayed `/relations` response can
            // never resurrect ownership of a reaction already tombstoned by reconciliation.
            if is_event_redacted_on(&tx, &room_key, &rxn_key)? {
                continue;
            }
            tx.execute(
                r#"
                INSERT INTO room_my_reactions (room_id, target_event_id, emoji_key, reaction_event_id)
                VALUES (?1, ?2, ?3, ?4)
                ON CONFLICT(room_id, reaction_event_id) DO UPDATE SET
                    target_event_id = excluded.target_event_id,
                    emoji_key = excluded.emoji_key
                "#,
                params![room_key, target_key, emoji_key, rxn_key],
            )
            .map_err(sql_err)?;
            tx.execute(
                r#"
                INSERT INTO room_relation_targets (room_id, relation_event_id, target_event_id, is_reaction)
                VALUES (?1, ?2, ?3, 1)
                ON CONFLICT(room_id, relation_event_id) DO UPDATE SET
                    target_event_id = excluded.target_event_id,
                    is_reaction = 1
                "#,
                params![room_key, rxn_key, target_key],
            )
            .map_err(sql_err)?;
        }
        tx.commit().map_err(sql_err)?;
        Ok(())
    }

    /// Captures `(membership_gen, sender_rev)` for `(room_id, target_id)` before fetching
    /// `/relations/{target}/m.annotation/m.reaction`, returning `None` if `room_id` is absent.
    pub fn snapshot_reaction_sender_fence(
        &self,
        room_id: RoomId,
        target_id: MessageId,
    ) -> DomainResult<Option<(i64, i64)>> {
        let conn = self.lock()?;
        let room_key = room_id.0.to_string();
        let target_key = target_id.0.to_string();
        let Some(mgen): Option<i64> = conn
            .query_row(
                "SELECT membership_gen FROM rooms WHERE id = ?1",
                params![room_key],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?
        else {
            return Ok(None);
        };
        let rev: i64 = conn
            .query_row(
                "SELECT sender_rev FROM room_reaction_sender_revs WHERE room_id = ?1 AND target_event_id = ?2",
                params![room_key, target_key],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?
            .unwrap_or(0);
        Ok(Some((mgen, rev)))
    }

    /// Records observed reaction sender metadata (from live sync or `send_reaction`/`toggle_reaction`)
    /// so `ReactionGroup.preview_senders` hydrates instant hover tooltips without refetching.
    /// Skips departed/absent rooms and bumps `room_reaction_sender_revs` so an older in-flight
    /// `/relations` snapshot cannot overwrite newly observed senders.
    pub fn record_observed_reactions(
        &self,
        observations: &[ObservedReactionSender],
    ) -> DomainResult<()> {
        if observations.is_empty() {
            return Ok(());
        }
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        for obs in observations {
            let room_key = obs.room_id.0.to_string();
            let target_key = obs.target_event_id.0.to_string();
            let rxn_key = obs.reaction_event_id.0.to_string();
            let sender_key = obs.sender_id.0.to_string();
            let room_exists: bool = tx
                .query_row(
                    "SELECT 1 FROM rooms WHERE id = ?1",
                    params![room_key],
                    |_| Ok(()),
                )
                .optional()
                .map_err(sql_err)?
                .is_some();
            if !room_exists
                || is_event_redacted_on(&tx, &room_key, &rxn_key)?
                || is_event_redacted_on(&tx, &room_key, &target_key)?
            {
                continue;
            }
            tx.execute(
                r#"
                INSERT INTO room_reaction_senders (room_id, target_event_id, emoji_key, reaction_event_id, sender_id, timestamp_ms)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6)
                ON CONFLICT(room_id, reaction_event_id) DO UPDATE SET
                    target_event_id = excluded.target_event_id,
                    emoji_key = excluded.emoji_key,
                    sender_id = excluded.sender_id,
                    timestamp_ms = excluded.timestamp_ms
                "#,
                params![
                    room_key,
                    target_key,
                    obs.emoji_key,
                    rxn_key,
                    sender_key,
                    obs.timestamp_ms
                ],
            )
            .map_err(sql_err)?;
            bump_reaction_sender_rev_on(&tx, &room_key, &target_key)?;
        }
        tx.commit().map_err(sql_err)?;
        Ok(())
    }

    /// Replaces cached reaction sender rows for `(room_id, target_id)` with an authoritative
    /// `/relations/{target}/m.annotation/m.reaction` snapshot ONLY when `(membership_gen, sender_rev)`
    /// still matches `expected_fence` (protecting against concurrent room reset/departure AND
    /// newer Sliding Sync/redaction/toggle observations). Returns `true` if cached rows changed.
    pub fn set_reaction_senders_for_target_fenced(
        &self,
        room_id: RoomId,
        target_id: MessageId,
        entries: &[(String, MessageId, ActorId, i64)],
        expected_fence: (i64, i64),
    ) -> DomainResult<bool> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = room_id.0.to_string();
        let target_key = target_id.0.to_string();

        let current_gen: Option<i64> = tx
            .query_row(
                "SELECT membership_gen FROM rooms WHERE id = ?1",
                params![room_key],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?;
        if current_gen != Some(expected_fence.0) {
            return Ok(false);
        }
        let current_rev: i64 = tx
            .query_row(
                "SELECT sender_rev FROM room_reaction_sender_revs WHERE room_id = ?1 AND target_event_id = ?2",
                params![room_key, target_key],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?
            .unwrap_or(0);
        if current_rev != expected_fence.1 {
            return Ok(false);
        }

        let existing: Vec<(String, String, String, i64)> = {
            let mut stmt = tx
                .prepare(
                    "SELECT emoji_key, reaction_event_id, sender_id, timestamp_ms
                     FROM room_reaction_senders
                     WHERE room_id = ?1 AND target_event_id = ?2
                     ORDER BY reaction_event_id ASC",
                )
                .map_err(sql_err)?;
            let rows = stmt
                .query_map(params![room_key, target_key], |r| {
                    Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?))
                })
                .map_err(sql_err)?;
            rows.filter_map(Result::ok).collect()
        };

        let mut next: Vec<(String, String, String, i64)> = Vec::with_capacity(entries.len());
        if !is_event_redacted_on(&tx, &room_key, &target_key)? {
            for (emoji_key, rxn_id, sender_id, ts_ms) in entries {
                let rxn_key = rxn_id.0.to_string();
                if is_event_redacted_on(&tx, &room_key, &rxn_key)? {
                    continue;
                }
                next.push((emoji_key.clone(), rxn_key, sender_id.0.to_string(), *ts_ms));
            }
        }
        next.sort_by(|a, b| a.1.cmp(&b.1));
        next.dedup_by(|a, b| a.1 == b.1);

        if existing == next {
            return Ok(false);
        }

        tx.execute(
            "DELETE FROM room_reaction_senders WHERE room_id = ?1 AND target_event_id = ?2",
            params![room_key, target_key],
        )
        .map_err(sql_err)?;
        for (emoji_key, rxn_key, sender_key, ts_ms) in &next {
            tx.execute(
                r#"
                INSERT INTO room_reaction_senders (room_id, target_event_id, emoji_key, reaction_event_id, sender_id, timestamp_ms)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6)
                ON CONFLICT(room_id, reaction_event_id) DO UPDATE SET
                    target_event_id = excluded.target_event_id,
                    emoji_key = excluded.emoji_key,
                    sender_id = excluded.sender_id,
                    timestamp_ms = excluded.timestamp_ms
                "#,
                params![room_key, target_key, emoji_key, rxn_key, sender_key, ts_ms],
            )
            .map_err(sql_err)?;
        }
        bump_reaction_sender_rev_on(&tx, &room_key, &target_key)?;
        tx.commit().map_err(sql_err)?;
        Ok(true)
    }

    /// Removes a specific reaction event owned by the current user from `room_my_reactions`.
    pub fn remove_my_reaction_by_event_id(
        &self,
        room_id: RoomId,
        reaction_event_id: MessageId,
    ) -> DomainResult<()> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = room_id.0.to_string();
        let ev_key = reaction_event_id.0.to_string();
        bump_reaction_sender_rev_for_event_on(&tx, &room_key, &ev_key)?;
        tx.execute(
            "DELETE FROM room_my_reactions WHERE room_id = ?1 AND reaction_event_id = ?2",
            params![room_key, ev_key],
        )
        .map_err(sql_err)?;
        tx.execute(
            "DELETE FROM room_reaction_senders WHERE room_id = ?1 AND (reaction_event_id = ?2 OR target_event_id = ?2)",
            params![room_key, ev_key],
        )
        .map_err(sql_err)?;
        tx.commit().map_err(sql_err)?;
        Ok(())
    }

    /// Atomically tombstones a known reaction redaction (`toggle_reaction`), removes its
    /// ownership row from `room_my_reactions`, and marks any matching `room_relation_targets`
    /// row with `is_reaction = 1` so neither this call nor a subsequent Sliding Sync delivery
    /// of the same redaction ever suppresses legacy edited bodies on the target message.
    /// Deliberately leaves `messages` reaction counts untouched because `toggle_reaction`
    /// immediately follows with `reserve_event_mutation` -> `/event` refresh (or
    /// `apply_my_reaction_delta` on 503).
    pub fn record_reaction_redaction(
        &self,
        room_id: RoomId,
        reaction_event_id: MessageId,
    ) -> DomainResult<()> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = room_id.0.to_string();
        let rxn_key = reaction_event_id.0.to_string();
        tx.execute(
            "INSERT INTO room_redacted_events (room_id, event_id, is_reaction)
             VALUES (?1, ?2, 1)
             ON CONFLICT(room_id, event_id) DO UPDATE SET is_reaction = 1",
            params![room_key, rxn_key],
        )
        .map_err(sql_err)?;
        bump_reaction_sender_rev_for_event_on(&tx, &room_key, &rxn_key)?;
        tx.execute(
            "DELETE FROM room_my_reactions WHERE room_id = ?1 AND reaction_event_id = ?2",
            params![room_key, rxn_key],
        )
        .map_err(sql_err)?;
        tx.execute(
            "DELETE FROM room_reaction_senders WHERE room_id = ?1 AND reaction_event_id = ?2",
            params![room_key, rxn_key],
        )
        .map_err(sql_err)?;
        tx.execute(
            "UPDATE room_relation_targets SET is_reaction = 1 WHERE room_id = ?1 AND relation_event_id = ?2",
            params![room_key, rxn_key],
        )
        .map_err(sql_err)?;
        tx.commit().map_err(sql_err)?;
        Ok(())
    }

    /// Atomically bumps `room_event_write_revs` AND marks `(room_id, event_id)` dirty in
    /// `room_dirty_targets` right after a foreground mutation succeeds on the server.
    ///
    /// Deliberately does NOT touch `room_sync_state` (`needs_reconcile` / room `dirty_rev`)
    /// because `list_dirty_rooms` already unions `room_dirty_targets`, keeping room-wide
    /// history reconciliation work completely isolated from per-event foreground refreshes.
    ///
    /// Guarantees all three invariants simultaneously:
    /// 1. Any older in-flight reconciliation (`max_seq < write_rev`) skips overwriting the event
    ///    AND cannot clear its dirty target (`dirty_rev < target_dirty_rev`).
    /// 2. If the foreground `/event` fetch is cancelled or fails, the target stays durably dirty
    ///    in `room_dirty_targets` so the next reconciliation refreshes and commits the server state.
    /// 3. If a newer reconciliation (`max_seq >= write_rev`) commits first, it bumps
    ///    `room_event_write_revs` past `write_rev` so a stalled foreground `/event` refresh
    ///    cannot overwrite the newer reconciliation.
    pub fn reserve_event_mutation(
        &self,
        room_id: RoomId,
        event_id: MessageId,
    ) -> DomainResult<EventMutationReservation> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = room_id.0.to_string();
        let event_key = event_id.0.to_string();
        let write_rev = bump_event_write_rev_on(&tx, &room_key, &event_key)?;
        let target_dirty_rev = allocate_dirty_target_rev_on(&tx)?;
        tx.execute(
            r#"
            INSERT INTO room_dirty_targets (room_id, event_id, dirty_rev)
            VALUES (?1, ?2, ?3)
            ON CONFLICT(room_id, event_id) DO UPDATE SET
                dirty_rev = excluded.dirty_rev
            "#,
            params![room_key, event_key, target_dirty_rev],
        )
        .map_err(sql_err)?;
        tx.commit().map_err(sql_err)?;
        Ok(EventMutationReservation {
            write_rev,
            target_dirty_rev,
        })
    }

    /// Applies an immediate local reaction delta to the cached message row (used as a
    /// fallback when `/event/{id}` refresh fails transiently after a successful toggle)
    /// only if no newer writer has bumped `room_event_write_revs` past `reservation.write_rev`.
    /// Leaves the reserved dirty target in place so background reconciliation still converges
    /// to authoritative server state.
    pub fn apply_my_reaction_delta(
        &self,
        room_id: RoomId,
        target_id: MessageId,
        emoji_key: &str,
        added: Option<MessageId>,
        reservation: EventMutationReservation,
    ) -> DomainResult<()> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = room_id.0.to_string();
        let target_key = target_id.0.to_string();
        if event_write_rev_exceeds(&tx, &room_key, &target_key, reservation.write_rev)? {
            return Ok(());
        }
        let existing: Option<String> = tx
            .query_row(
                "SELECT item_json FROM messages WHERE id = ?1 AND room_id = ?2",
                params![target_key, room_key],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?;
        let Some(raw) = existing else {
            return Ok(());
        };
        let mut item: TimelineItem = serde_json::from_str(&raw).map_err(ser_err)?;
        if let Some(rxn_id) = added {
            if let Some(group) = item.reactions.iter_mut().find(|g| g.key == emoji_key) {
                if !group.reacted_by_me {
                    group.count = group.count.saturating_add(1);
                }
                group.reacted_by_me = true;
                group.my_reaction_event_id = Some(rxn_id);
            } else {
                item.reactions.push(ReactionGroup {
                    key: emoji_key.to_string(),
                    count: 1,
                    reacted_by_me: true,
                    my_reaction_event_id: Some(rxn_id),
                    preview_senders: Vec::new(),
                });
            }
        } else if let Some(idx) = item.reactions.iter().position(|g| g.key == emoji_key) {
            // Only decrement if the cached row still reflects our own reaction; if
            // `record_reaction_redaction` already cleared `reacted_by_me` and decremented
            // `count`, do not subtract a second time and remove a peer's reaction!
            if item.reactions[idx].reacted_by_me {
                if item.reactions[idx].count <= 1 {
                    item.reactions.remove(idx);
                } else {
                    item.reactions[idx].count -= 1;
                    item.reactions[idx].reacted_by_me = false;
                    item.reactions[idx].my_reaction_event_id = None;
                }
            }
        }
        let updated = serde_json::to_string(&item).map_err(ser_err)?;
        tx.execute(
            "UPDATE messages SET item_json = ?1 WHERE id = ?2 AND room_id = ?3",
            params![updated, target_key, room_key],
        )
        .map_err(sql_err)?;
        let _ = bump_event_write_rev_on(&tx, &room_key, &target_key)?;
        tx.commit().map_err(sql_err)?;
        Ok(())
    }

    /// Upserts a message refreshed directly by a foreground mutation (e.g. `toggle_reaction`)
    /// only if no newer writer (such as a post-mutation background reconciliation) has bumped
    /// `room_event_write_revs` past `reservation.write_rev` AND any `applied_edit_id` is not
    /// already tombstoned in `room_redacted_events`, then bumps `room_event_write_revs` and
    /// clears the reserved dirty target atomically on commit.
    pub fn upsert_message_from_direct_mutation(
        &self,
        item: &TimelineItem,
        applied_edit_id: Option<MessageId>,
        reservation: EventMutationReservation,
    ) -> DomainResult<bool> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = item.room_id.0.to_string();
        let event_key = item.id.0.to_string();
        if let Some(edit_id) = applied_edit_id
            && is_event_redacted_on(&tx, &room_key, &edit_id.0.to_string())?
        {
            enqueue_pending_edit_refresh_on(&tx, &room_key, item.id)?;
            tx.commit().map_err(sql_err)?;
            return Ok(false);
        }
        if item.content != MessageContent::Redacted
            && event_write_rev_exceeds(&tx, &room_key, &event_key, reservation.write_rev)?
        {
            return Ok(false);
        }
        let _ = upsert_message_with_edit_on(&tx, item, applied_edit_id)?;
        let _ = bump_event_write_rev_on(&tx, &room_key, &event_key)?;
        tx.execute(
            "DELETE FROM room_dirty_targets WHERE room_id = ?1 AND event_id = ?2 AND dirty_rev <= ?3",
            params![room_key, event_key, reservation.target_dirty_rev],
        )
        .map_err(sql_err)?;
        tx.commit().map_err(sql_err)?;
        Ok(true)
    }

    /// Looks up the parent target message for a previously observed relation event ID.
    pub fn resolve_relation_target(
        &self,
        room_id: RoomId,
        relation_event_id: MessageId,
    ) -> DomainResult<Option<MessageId>> {
        let conn = self.lock()?;
        let raw: Option<String> = conn
            .query_row(
                "SELECT target_event_id FROM room_relation_targets WHERE room_id = ?1 AND relation_event_id = ?2",
                params![room_id.0.to_string(), relation_event_id.0.to_string()],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?;
        raw.map(|s| {
            Uuid::parse_str(&s)
                .map(MessageId)
                .map_err(|e| DomainError::Storage(format!("bad relation target event_id: {e}")))
        })
        .transpose()
    }

    /// Returns cached message IDs in `room_id` that currently carry non-empty reaction counts.
    /// Used as a fallback when an unmapped other-user reaction is redacted and the backend
    /// returns `content: {}` for the redacted reaction event.
    pub fn list_reacted_message_ids(&self, room_id: RoomId) -> DomainResult<Vec<MessageId>> {
        let conn = self.lock()?;
        let mut stmt = conn
            .prepare("SELECT item_json FROM messages WHERE room_id = ?1")
            .map_err(sql_err)?;
        let rows = stmt
            .query_map(params![room_id.0.to_string()], |r| r.get::<_, String>(0))
            .map_err(sql_err)?;
        let mut out = Vec::new();
        for row in rows {
            let raw = row.map_err(sql_err)?;
            let item: TimelineItem = serde_json::from_str(&raw).map_err(ser_err)?;
            if !item.reactions.is_empty() {
                out.push(item.id);
            }
        }
        Ok(out)
    }

    pub fn has_dirty_rooms(&self) -> DomainResult<bool> {
        let conn = self.lock()?;
        let has: i64 = conn
            .query_row(
                r#"
                SELECT EXISTS(
                    SELECT 1 FROM room_sync_state WHERE needs_reconcile = 1
                    UNION ALL
                    SELECT 1 FROM room_dirty_targets
                )
                "#,
                [],
                |r| r.get(0),
            )
            .map_err(sql_err)?;
        Ok(has != 0)
    }

    pub fn list_dirty_rooms(&self) -> DomainResult<Vec<RoomId>> {
        let conn = self.lock()?;
        let mut stmt = conn
            .prepare(
                r#"
                SELECT room_id FROM room_sync_state WHERE needs_reconcile = 1
                UNION
                SELECT DISTINCT room_id FROM room_dirty_targets
                "#,
            )
            .map_err(sql_err)?;
        stmt.query_map([], |r| r.get::<_, String>(0))
            .map_err(sql_err)?
            .map(|res| {
                let raw = res.map_err(sql_err)?;
                Uuid::parse_str(&raw)
                    .map(RoomId)
                    .map_err(|e| DomainError::Storage(format!("bad dirty room_id: {e}")))
            })
            .collect()
    }

    /// Returns `true` when at least one room has a pending authoritative
    /// `GET .../account_data/m.fully_read` probe (run independently of timeline reconciliation).
    pub fn has_fully_read_recheck_rooms(&self) -> DomainResult<bool> {
        let conn = self.lock()?;
        let has: i64 = conn
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM room_sync_state WHERE needs_fully_read_recheck = 1)",
                [],
                |r| r.get(0),
            )
            .map_err(sql_err)?;
        Ok(has != 0)
    }

    /// Lists rooms needing a causally fresh `GET .../account_data/m.fully_read` probe.
    pub fn list_fully_read_recheck_rooms(&self) -> DomainResult<Vec<RoomId>> {
        let conn = self.lock()?;
        let mut stmt = conn
            .prepare("SELECT room_id FROM room_sync_state WHERE needs_fully_read_recheck = 1")
            .map_err(sql_err)?;
        stmt.query_map([], |r| r.get::<_, String>(0))
            .map_err(sql_err)?
            .map(|res| {
                let raw = res.map_err(sql_err)?;
                Uuid::parse_str(&raw)
                    .map(RoomId)
                    .map_err(|e| DomainError::Storage(format!("bad recheck room_id: {e}")))
            })
            .collect()
    }

    /// Atomically captures the room's current `membership_gen`, `dirty_rev`, `recheck_rev`,
    /// `last_synced_event_id`, and all pending `(event_id, dirty_rev)` targets before starting
    /// HTTP reconciliation requests. Returns `Ok(None)` if the room is not joined or not dirty.
    pub fn snapshot_dirty_room(&self, room_id: RoomId) -> DomainResult<Option<DirtyRoomSnapshot>> {
        let conn = self.lock()?;
        let room_key = room_id.0.to_string();
        let Some((membership_gen, raw_summary)): Option<(i64, String)> = conn
            .query_row(
                "SELECT membership_gen, summary_json FROM rooms WHERE id = ?1",
                params![room_key],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()
            .map_err(sql_err)?
        else {
            return Ok(None);
        };
        let current_fully_read_event_id = serde_json::from_str::<RoomSummary>(&raw_summary)
            .ok()
            .and_then(|r| r.fully_read_event_id);
        let state_row: Option<(i64, Option<String>, i64, i64, i64)> = conn
            .query_row(
                "SELECT needs_reconcile, last_synced_event_id, dirty_rev, needs_fully_read_recheck, recheck_rev FROM room_sync_state WHERE room_id = ?1",
                params![room_key],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?)),
            )
            .optional()
            .map_err(sql_err)?;
        let mut stmt = conn
            .prepare("SELECT event_id, dirty_rev FROM room_dirty_targets WHERE room_id = ?1")
            .map_err(sql_err)?;
        let dirty_targets: Vec<(MessageId, i64)> = stmt
            .query_map(params![room_key], |r| {
                Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?))
            })
            .map_err(sql_err)?
            .map(|res| {
                let (raw, rev) = res.map_err(sql_err)?;
                let id = Uuid::parse_str(&raw)
                    .map(MessageId)
                    .map_err(|e| DomainError::Storage(format!("bad dirty target event_id: {e}")))?;
                Ok((id, rev))
            })
            .collect::<DomainResult<Vec<_>>>()?;

        let (needs_reconcile, raw_last_synced, dirty_rev, needs_fully_read_recheck, recheck_rev) =
            match state_row {
                Some(row) => row,
                None if dirty_targets.is_empty() => return Ok(None),
                None => (1, None, 0, 0, 0),
            };
        if needs_reconcile == 0 && needs_fully_read_recheck == 0 && dirty_targets.is_empty() {
            return Ok(None);
        }
        let last_synced_event_id = raw_last_synced
            .map(|s| {
                Uuid::parse_str(&s)
                    .map(MessageId)
                    .map_err(|e| DomainError::Storage(format!("bad synced event_id: {e}")))
            })
            .transpose()?;
        let event_write_seq = current_event_write_seq(&conn)?;
        let history_read_ticket = current_history_read_ticket(&conn)?;
        Ok(Some(DirtyRoomSnapshot {
            room_id,
            membership_gen,
            dirty_rev,
            recheck_rev,
            event_write_seq,
            history_read_ticket,
            last_synced_event_id,
            dirty_targets,
            needs_fully_read_recheck: needs_fully_read_recheck != 0,
            current_fully_read_event_id,
        }))
    }

    pub fn get_last_synced_event_id(&self, room_id: RoomId) -> DomainResult<Option<MessageId>> {
        let conn = self.lock()?;
        let raw: Option<Option<String>> = conn
            .query_row(
                "SELECT last_synced_event_id FROM room_sync_state WHERE room_id = ?1",
                params![room_id.0.to_string()],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?;
        raw.flatten()
            .map(|s| {
                Uuid::parse_str(&s)
                    .map(MessageId)
                    .map_err(|e| DomainError::Storage(format!("bad synced event_id: {e}")))
            })
            .transpose()
    }

    /// Atomically persists backfilled messages + refreshed older target events for `room_id`,
    /// updates `last_synced_event_id`, clears only the captured target revisions (`dirty_rev <= rev`),
    /// clears `needs_reconcile` only if `room_sync_state.dirty_rev` still matches `expected_room_rev`
    /// (and no newer dirty targets remain), and refreshes the room's cached preview from the
    /// authoritative timeline (reflecting edits and explicitly clearing redacted previews).
    /// When `expected_membership_gen` is `Some(gen)`, rejects the entire transaction with
    /// `ReconcileCommitOutcome::RejectedStaleGeneration` if the room left or rejoined under a
    /// newer `membership_gen`.
    pub fn complete_room_reconcile(
        &self,
        commit: RoomReconcileCommit<'_>,
    ) -> DomainResult<ReconcileCommitOutcome> {
        self.complete_room_reconcile_with_edit_work(
            commit,
            &[],
            &HashMap::new(),
            &[],
            &HashMap::new(),
            None,
        )
    }

    /// Atomic room reconciliation that also enqueues `pending_edit_refreshes` for the
    /// independent out-of-lock `/m.replace` worker, applies `explicit_redactions` discovered
    /// on the `/messages` pages, honors `self_bumped_write_revs` produced by this same pass's
    /// per-page redaction commits, checks `max_history_read_ticket` so fresher foreground
    /// history commits are never clobbered, and atomically checks `applied_edit_ids` against
    /// `room_redacted_events` so a stale in-flight edit body can never be persisted.
    #[allow(clippy::too_many_arguments)]
    pub fn complete_room_reconcile_with_edit_work(
        &self,
        commit: RoomReconcileCommit<'_>,
        pending_edit_refreshes: &[MessageId],
        applied_edit_ids: &HashMap<MessageId, MessageId>,
        explicit_redactions: &[MessageId],
        self_bumped_write_revs: &HashMap<MessageId, i64>,
        max_history_read_ticket: Option<i64>,
    ) -> DomainResult<ReconcileCommitOutcome> {
        let RoomReconcileCommit {
            room_id,
            items,
            event_timestamps,
            missing_events,
            rechecked_fully_read,
            relation_links,
            redacted_reactions,
            newest_event_id,
            expected_fence,
            max_event_write_seq,
            cleared_targets,
        } = commit;
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = room_id.0.to_string();
        if let Some((expected_gen, _)) = expected_fence {
            let current_gen: Option<i64> = tx
                .query_row(
                    "SELECT membership_gen FROM rooms WHERE id = ?1",
                    params![room_key],
                    |r| r.get(0),
                )
                .optional()
                .map_err(sql_err)?;
            if current_gen != Some(expected_gen) {
                return Ok(ReconcileCommitOutcome::RejectedStaleGeneration);
            }
        }
        for &(link_room_id, rel_id, target_id, is_reaction) in relation_links {
            tx.execute(
                r#"
                INSERT INTO room_relation_targets (room_id, relation_event_id, target_event_id, is_reaction)
                VALUES (?1, ?2, ?3, ?4)
                ON CONFLICT(room_id, relation_event_id) DO UPDATE SET
                    target_event_id = excluded.target_event_id,
                    is_reaction = MAX(room_relation_targets.is_reaction, excluded.is_reaction)
                "#,
                params![
                    link_room_id.0.to_string(),
                    rel_id.0.to_string(),
                    target_id.0.to_string(),
                    i64::from(is_reaction),
                ],
            )
            .map_err(sql_err)?;
        }
        // Apply discovered redacted reactions BEFORE upserting refreshed parent aggregates
        // in the same transaction so removed ownership rows never mis-hydrate another user's
        // remaining reaction with the same emoji key as ours AND unknown-parent redacted
        // reactions carry `is_reaction = 1` before explicit redaction pre-application runs.
        let _ = mark_redacted_reactions_on(&tx, &room_key, redacted_reactions, None, None, false)?;
        let mut preview_cleared = preapply_wire_redactions_on(
            &tx,
            &room_key,
            items,
            explicit_redactions,
            true,
            None,
            None,
            false,
            now_ms(),
        )?
        .0;
        for item in items {
            let event_key = item.id.0.to_string();
            // Reject stale in-flight edit bodies whose `m.replace` edit event was already
            // tombstoned in `room_redacted_events`, scheduling a fresh edit refresh instead.
            if let Some(&edit_id) = applied_edit_ids.get(&item.id)
                && is_event_redacted_on(&tx, &room_key, &edit_id.0.to_string())?
            {
                enqueue_pending_edit_refresh_on(&tx, &room_key, item.id)?;
                continue;
            }
            // Symmetric freshness check: if another writer updated this message AFTER
            // `max_event_write_seq` (accounting for any `self_bumped_write_revs` written by
            // THIS reconciliation pass's own per-page redaction commit) OR a newer foreground
            // history read committed AFTER `max_history_read_ticket`, skip overwriting it with
            // an older non-redacted snapshot; otherwise write and bump `write_rev`.
            if item.content != MessageContent::Redacted
                && let Some(max_seq) = max_event_write_seq
            {
                let effective_max_seq = self_bumped_write_revs
                    .get(&item.id)
                    .copied()
                    .map_or(max_seq, |self_rev| max_seq.max(self_rev));
                let stale = match max_history_read_ticket {
                    Some(max_ticket) => event_read_or_write_rev_exceeds(
                        &tx,
                        &room_key,
                        &event_key,
                        effective_max_seq,
                        max_ticket,
                    )?,
                    None => event_write_rev_exceeds(&tx, &room_key, &event_key, effective_max_seq)?,
                };
                if stale {
                    continue;
                }
            }
            // Protect concurrently committed live edited rows (e.g. from a foreground read whose
            // `fg_edit_commit_rev` does not bump `write_rev`): preserve the verified edit body
            // AND `applied_edit_id`, while STILL applying fresh server `reactions` and
            // `thread_summary` independently of edit-body resolution, and queue a background
            // edit refresh to confirm/update the edit body.
            if item.content != MessageContent::Redacted
                && !item.is_edited
                && !applied_edit_ids.contains_key(&item.id)
                && let Some((mut fresh, existing_edit_id)) =
                    load_live_cached_edited_with_id_on(&tx, &room_key, &event_key)?
            {
                fresh.reactions = item.reactions.clone();
                fresh.thread_summary = item.thread_summary.clone();
                let (stored, cleared) =
                    upsert_message_with_edit_on(&tx, &fresh, Some(existing_edit_id))?;
                if stored.is_some() {
                    let _ = bump_event_write_rev_on(&tx, &room_key, &event_key)?;
                }
                preview_cleared |= cleared;
                enqueue_pending_edit_refresh_on(&tx, &room_key, item.id)?;
                continue;
            }
            let (stored, cleared) =
                upsert_message_with_edit_on(&tx, item, applied_edit_ids.get(&item.id).copied())?;
            if stored.is_some() {
                let _ = bump_event_write_rev_on(&tx, &room_key, &event_key)?;
            }
            preview_cleared |= cleared;
        }
        for &edit_target in pending_edit_refreshes {
            enqueue_pending_edit_refresh_on(&tx, &room_key, edit_target)?;
        }
        // Persist fetched event timestamps independently of `TimelineItem` so non-message
        // timeline events (such as `m.reaction` targets of `m.fully_read`) resolve cleanly.
        for &(event_id, ts_ms) in event_timestamps {
            let event_key = event_id.0.to_string();
            tx.execute(
                "INSERT INTO room_event_timestamps (room_id, event_id, timestamp_ms)
                 VALUES (?1, ?2, ?3)
                 ON CONFLICT(room_id, event_id) DO UPDATE SET timestamp_ms = excluded.timestamp_ms",
                params![room_key, event_key, ts_ms],
            )
            .map_err(sql_err)?;
            tx.execute(
                "DELETE FROM room_missing_events WHERE room_id = ?1 AND event_id = ?2",
                params![room_key, event_key],
            )
            .map_err(sql_err)?;
        }
        for &missing_id in missing_events {
            tx.execute(
                "INSERT OR IGNORE INTO room_missing_events (room_id, event_id) VALUES (?1, ?2)",
                params![room_key, missing_id.0.to_string()],
            )
            .map_err(sql_err)?;
        }
        for (target_id, captured_rev) in cleared_targets {
            tx.execute(
                "DELETE FROM room_dirty_targets WHERE room_id = ?1 AND event_id = ?2 AND dirty_rev <= ?3",
                params![room_key, target_id.0.to_string(), captured_rev],
            )
            .map_err(sql_err)?;
        }
        let recheck_mode: i64 = match rechecked_fully_read {
            FullyReadRecheckOutcome::NotRequested => 0,
            FullyReadRecheckOutcome::FailedRetry => 1,
            FullyReadRecheckOutcome::Confirmed { .. } => 2,
        };
        let initial_recheck_flag: i64 = i64::from(recheck_mode == 1);
        let next_recheck_rev: i64 = if recheck_mode == 1 {
            allocate_recheck_rev_on(&tx)?
        } else {
            0
        };
        match expected_fence.map(|(_, rev)| rev) {
            Some(captured_room_rev) => {
                tx.execute(
                    r#"
                    INSERT INTO room_sync_state (room_id, needs_reconcile, last_synced_event_id, dirty_rev, needs_fully_read_recheck, recheck_rev)
                    VALUES (?1, 0, ?2, ?3, ?4, ?6)
                    ON CONFLICT(room_id) DO UPDATE SET
                        needs_reconcile = CASE
                            WHEN room_sync_state.dirty_rev = ?3
                                 AND NOT EXISTS (SELECT 1 FROM room_dirty_targets WHERE room_id = ?1)
                            THEN 0
                            ELSE room_sync_state.needs_reconcile
                        END,
                        needs_fully_read_recheck = CASE
                            WHEN ?5 = 1 THEN 1
                            WHEN ?5 = 2 AND room_sync_state.dirty_rev = ?3 THEN 0
                            ELSE room_sync_state.needs_fully_read_recheck
                        END,
                        recheck_rev = CASE
                            WHEN ?5 = 1 THEN ?6
                            ELSE room_sync_state.recheck_rev
                        END,
                        last_synced_event_id = COALESCE(excluded.last_synced_event_id, room_sync_state.last_synced_event_id)
                    "#,
                    params![
                        room_key,
                        newest_event_id.map(|id| id.0.to_string()),
                        captured_room_rev,
                        initial_recheck_flag,
                        recheck_mode,
                        next_recheck_rev,
                    ],
                )
                .map_err(sql_err)?;
            }
            None => {
                tx.execute(
                    r#"
                    INSERT INTO room_sync_state (room_id, needs_reconcile, last_synced_event_id, dirty_rev, needs_fully_read_recheck, recheck_rev)
                    VALUES (?1, 0, ?2, 0, ?3, ?5)
                    ON CONFLICT(room_id) DO UPDATE SET
                        needs_reconcile = CASE
                            WHEN NOT EXISTS (SELECT 1 FROM room_dirty_targets WHERE room_id = ?1)
                            THEN 0
                            ELSE room_sync_state.needs_reconcile
                        END,
                        needs_fully_read_recheck = CASE
                            WHEN ?4 = 1 THEN 1
                            WHEN ?4 = 2 THEN 0
                            ELSE room_sync_state.needs_fully_read_recheck
                        END,
                        recheck_rev = CASE
                            WHEN ?4 = 1 THEN ?5
                            ELSE room_sync_state.recheck_rev
                        END,
                        last_synced_event_id = COALESCE(excluded.last_synced_event_id, room_sync_state.last_synced_event_id)
                    "#,
                    params![
                        room_key,
                        newest_event_id.map(|id| id.0.to_string()),
                        initial_recheck_flag,
                        recheck_mode,
                        next_recheck_rev,
                    ],
                )
                .map_err(sql_err)?;
            }
        }

        struct ReconcileRoomMeta {
            raw_room: String,
            local_read_ts: Option<i64>,
            prev_cutoff: Option<i64>,
            reset_cutoff_unverified: bool,
            membership_gen: i64,
            pending_unverified_json: Option<String>,
        }
        let mut summary_updated = false;
        let room_meta: Option<ReconcileRoomMeta> = tx
            .query_row(
                "SELECT summary_json, local_read_receipt_ts_ms, reset_cutoff_ts_ms, reset_cutoff_unverified, membership_gen, pending_unverified_sync_json FROM rooms WHERE id = ?1",
                params![room_key],
                |r| {
                    Ok(ReconcileRoomMeta {
                        raw_room: r.get(0)?,
                        local_read_ts: r.get(1)?,
                        prev_cutoff: r.get(2)?,
                        reset_cutoff_unverified: r.get::<_, i64>(3)? != 0,
                        membership_gen: r.get(4)?,
                        pending_unverified_json: r.get(5)?,
                    })
                },
            )
            .optional()
            .map_err(sql_err)?;
        if let Some(ReconcileRoomMeta {
            raw_room,
            local_read_ts,
            prev_cutoff,
            reset_cutoff_unverified,
            membership_gen,
            pending_unverified_json,
        }) = room_meta
            && let Ok(mut room) = serde_json::from_str::<RoomSummary>(&raw_room)
        {
            let latest_sent: Option<TimelineItem> = tx
                .query_row(
                    "SELECT item_json FROM messages WHERE room_id = ?1 AND send_state = 'sent' AND server_ts_observed = 1 ORDER BY timestamp_ms DESC, id DESC LIMIT 1",
                    params![room_key],
                    |r| r.get::<_, String>(0),
                )
                .optional()
                .map_err(sql_err)?
                .and_then(|s| serde_json::from_str::<TimelineItem>(&s).ok());
            // Authoritative events confirmed by THIS reconciliation response (excluding any stale
            // pre-reset rows that might remain cached locally if another device reset offline).
            let reconciled_latest: Option<&TimelineItem> = items
                .iter()
                .filter(|it| it.send_state == SendState::Sent)
                .max_by(|a, b| {
                    a.timestamp_ms
                        .cmp(&b.timestamp_ms)
                        .then_with(|| a.id.0.cmp(&b.id.0))
                });

            let prev_id = room.last_message_id;
            let prev_preview = room.last_message_preview.clone();
            let prev_ts = room.last_message_ts_ms;
            let prev_unread = room.unread_count;
            let prev_highlight = room.highlight_count;
            let prev_fully_read = room.fully_read_event_id;
            let prev_fully_read_ts = room.fully_read_up_to_ts_ms;

            apply_fully_read_recheck_to_room_on(&tx, &room_key, &mut room, rechecked_fully_read)?;

            let mut repaired_cutoff: Option<Option<i64>> = None;
            let mut clear_unverified = false;
            let mut clear_pending_unverified = false;
            let mut record_verified_rejected_key: Option<String> = None;
            if reset_cutoff_unverified {
                if let Some(latest) = reconciled_latest {
                    // THIS authoritative `/messages` response returned a surviving server-stamped
                    // post-reset message. Repair any inflated pre-migration cutoff strictly below
                    // `latest` and restore stashed unread/highlight counts ONLY when the pending
                    // event is confirmed in THIS reconciliation's `items`.
                    let ceiling = latest.timestamp_ms.saturating_sub(1);
                    let next_cutoff = prev_cutoff.map_or(ceiling, |c| c.min(ceiling));
                    repaired_cutoff = Some(Some(next_cutoff));
                    clear_unverified = true;
                    clear_pending_unverified = true;
                    if let Some(ref pending_raw) = pending_unverified_json
                        && let Ok(pending) = serde_json::from_str::<serde_json::Value>(pending_raw)
                        && let Some(ev_str) = pending.get("event_id").and_then(|v| v.as_str())
                    {
                        let event_confirmed_now = items.iter().any(|it| {
                            it.send_state == SendState::Sent && it.id.0.to_string() == ev_str
                        });
                        let locally_read =
                            local_read_ts.is_some_and(|rt| rt >= latest.timestamp_ms);
                        if event_confirmed_now && !locally_read {
                            let unread = pending
                                .get("unread_count")
                                .and_then(|v| v.as_u64())
                                .unwrap_or(0) as u32;
                            let highlight = pending
                                .get("highlight_count")
                                .and_then(|v| v.as_u64())
                                .unwrap_or(0) as u32;
                            room.unread_count = room.unread_count.max(unread);
                            room.highlight_count = room.highlight_count.max(highlight);
                        }
                    }
                } else if let Some(ref pending_raw) = pending_unverified_json {
                    // THIS authoritative `/messages` response is empty -> stashed candidate was a
                    // deleted pre-reset replay; record `(membership_gen, event_id)` as verified
                    // rejected so repeated Sliding Sync snapshots do not re-trigger `/messages`,
                    // while keeping `reset_cutoff_ts_ms` intact.
                    clear_pending_unverified = true;
                    if let Ok(pending) = serde_json::from_str::<serde_json::Value>(pending_raw)
                        && let Some(ev_str) = pending.get("event_id").and_then(|v| v.as_str())
                    {
                        record_verified_rejected_key = Some(format!("{membership_gen}:{ev_str}"));
                    }
                }
            }

            let effective_latest = if reset_cutoff_unverified {
                // Build the chat-list preview from the sanitized, tombstone- and freshness-checked
                // SQLite row for the event confirmed in THIS reconciliation response (never from
                // raw pre-sanitization `items` that could resurrect an in-flight redaction/edit).
                if let Some(confirmed) = reconciled_latest {
                    tx.query_row(
                        "SELECT item_json FROM messages WHERE room_id = ?1 AND id = ?2 AND send_state = 'sent' AND server_ts_observed = 1",
                        params![room_key, confirmed.id.0.to_string()],
                        |r| r.get::<_, String>(0),
                    )
                    .optional()
                    .map_err(sql_err)?
                    .and_then(|s| serde_json::from_str::<TimelineItem>(&s).ok())
                } else {
                    None
                }
            } else {
                latest_sent
            };
            if let Some(latest) = effective_latest {
                let prev_id_purged = prev_id.is_some_and(|pid| {
                    pid != latest.id
                        && cleared_targets.iter().any(|(tid, _)| *tid == pid)
                        && tx
                            .query_row(
                                "SELECT 1 FROM messages WHERE id = ?1 AND room_id = ?2",
                                params![pid.0.to_string(), room_key],
                                |_| Ok(()),
                            )
                            .optional()
                            .ok()
                            .flatten()
                            .is_none()
                });
                let prev_id_own_ts = match prev_id {
                    Some(pid) => message_timestamp_on(&tx, &room_key, pid)?,
                    None => None,
                };
                let concurrent_sync_pending = match expected_fence {
                    Some((_, captured_rev)) => tx
                        .query_row(
                            "SELECT dirty_rev FROM room_sync_state WHERE room_id = ?1",
                            params![room_key],
                            |r| r.get::<_, i64>(0),
                        )
                        .optional()
                        .map_err(sql_err)?
                        .is_some_and(|cur_rev| cur_rev != captured_rev),
                    None => false,
                };
                // Compare `latest` against `prev_id`'s OWN verified timestamp rather than
                // `room.last_message_ts_ms` (which may be inflated by non-message events such as
                // reactions, receipts, or Sliding Sync `recency_stamp`). When `prev_id` is not
                // cached and no concurrent Sliding Sync tick bumped `dirty_rev` while `/messages`
                // was in flight, the authoritative `/messages` head supersedes the uncached id.
                let latest_beats_prev = match prev_id_own_ts {
                    Some(own_ts) => {
                        latest.timestamp_ms > own_ts
                            || (latest.timestamp_ms == own_ts
                                && prev_id.is_none_or(|pid| latest.id.0 >= pid.0))
                    }
                    None => {
                        (!concurrent_sync_pending && !reset_cutoff_unverified)
                            || latest.timestamp_ms >= prev_ts.unwrap_or(i64::MIN)
                    }
                };
                let should_adopt = prev_id == Some(latest.id)
                    || prev_id.is_none()
                    || prev_id_purged
                    || latest_beats_prev;
                if should_adopt {
                    room.last_message_id = Some(latest.id);
                    room.last_message_preview = preview_for_timeline_item(&latest);
                    room.last_message_ts_ms =
                        Some(prev_ts.map_or(latest.timestamp_ms, |t| t.max(latest.timestamp_ms)));
                }
            } else if let Some(pid) = prev_id
                && cleared_targets.iter().any(|(tid, _)| *tid == pid)
            {
                room.last_message_preview = None;
            }

            if let Some(next_cutoff) = repaired_cutoff {
                tx.execute(
                    "UPDATE rooms SET reset_cutoff_ts_ms = ?1, reset_cutoff_unverified = 0, pending_unverified_sync_json = NULL, verified_rejected_sync_key = NULL WHERE id = ?2",
                    params![next_cutoff, room_key],
                )
                .map_err(sql_err)?;
            } else if clear_unverified
                || clear_pending_unverified
                || record_verified_rejected_key.is_some()
            {
                tx.execute(
                    "UPDATE rooms SET
                        reset_cutoff_unverified = CASE WHEN ?1 = 1 THEN 0 ELSE reset_cutoff_unverified END,
                        pending_unverified_sync_json = NULL,
                        verified_rejected_sync_key = COALESCE(?2, verified_rejected_sync_key)
                     WHERE id = ?3",
                    params![
                        i64::from(clear_unverified),
                        record_verified_rejected_key,
                        room_key
                    ],
                )
                .map_err(sql_err)?;
            }

            if room.last_message_id != prev_id
                || room.last_message_preview != prev_preview
                || room.last_message_ts_ms != prev_ts
                || room.unread_count != prev_unread
                || room.highlight_count != prev_highlight
                || room.fully_read_event_id != prev_fully_read
                || room.fully_read_up_to_ts_ms != prev_fully_read_ts
            {
                let updated_json = serde_json::to_string(&room).map_err(ser_err)?;
                tx.execute(
                    "UPDATE rooms SET unread_count = ?1, last_message_ts_ms = ?2, summary_json = ?3, updated_at_ms = ?4 WHERE id = ?5",
                    params![
                        room.unread_count as i64,
                        room.last_message_ts_ms,
                        updated_json,
                        now_ms(),
                        room_key
                    ],
                )
                .map_err(sql_err)?;
                summary_updated = true;
            }
        }
        summary_updated |= resolve_pending_receipts_on(&tx, room_id)?;
        summary_updated |= preview_cleared;

        tx.commit().map_err(sql_err)?;
        Ok(ReconcileCommitOutcome::Committed { summary_updated })
    }

    /// Atomically applies the outcome of a causally fresh `GET .../account_data/m.fully_read`
    /// probe independently of timeline reconciliation, fenced by
    /// `(expected_membership_gen, expected_recheck_rev)`. Because `recheck_rev` is allocated
    /// monotonically from `kv_meta`, a stale probe can never clear or overwrite a replacement
    /// probe scheduled after 403/404 `clear_room_sync_state_if_gen` cleanup.
    pub fn apply_fully_read_recheck(
        &self,
        room_id: RoomId,
        expected_membership_gen: i64,
        expected_recheck_rev: i64,
        outcome: FullyReadRecheckOutcome,
    ) -> DomainResult<FullyReadRecheckCommitOutcome> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = room_id.0.to_string();
        let current_gen: Option<i64> = tx
            .query_row(
                "SELECT membership_gen FROM rooms WHERE id = ?1",
                params![room_key],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?;
        if current_gen != Some(expected_membership_gen) {
            return Ok(FullyReadRecheckCommitOutcome::RejectedStale);
        }
        let current_recheck_rev: Option<i64> = tx
            .query_row(
                "SELECT recheck_rev FROM room_sync_state WHERE room_id = ?1",
                params![room_key],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?;
        if current_recheck_rev != Some(expected_recheck_rev) {
            return Ok(FullyReadRecheckCommitOutcome::RejectedStale);
        }

        let target_rev_before = current_dirty_target_rev_on(&tx)?;
        match outcome {
            FullyReadRecheckOutcome::NotRequested => {}
            FullyReadRecheckOutcome::FailedRetry => {
                tx.execute(
                    "UPDATE room_sync_state SET needs_fully_read_recheck = 1 WHERE room_id = ?1 AND recheck_rev = ?2",
                    params![room_key, expected_recheck_rev],
                )
                .map_err(sql_err)?;
            }
            FullyReadRecheckOutcome::Confirmed { .. } => {
                tx.execute(
                    "UPDATE room_sync_state
                     SET needs_fully_read_recheck = 0
                     WHERE room_id = ?1 AND recheck_rev = ?2",
                    params![room_key, expected_recheck_rev],
                )
                .map_err(sql_err)?;
            }
        }

        let mut summary_updated = false;
        if let Some(raw_room) = tx
            .query_row(
                "SELECT summary_json FROM rooms WHERE id = ?1",
                params![room_key],
                |r| r.get::<_, String>(0),
            )
            .optional()
            .map_err(sql_err)?
            && let Ok(mut room) = serde_json::from_str::<RoomSummary>(&raw_room)
        {
            let prev_fully_read = room.fully_read_event_id;
            let prev_fully_read_ts = room.fully_read_up_to_ts_ms;
            apply_fully_read_recheck_to_room_on(&tx, &room_key, &mut room, outcome)?;
            if room.fully_read_event_id != prev_fully_read
                || room.fully_read_up_to_ts_ms != prev_fully_read_ts
            {
                let updated_json = serde_json::to_string(&room).map_err(ser_err)?;
                tx.execute(
                    "UPDATE rooms SET summary_json = ?1, updated_at_ms = ?2 WHERE id = ?3",
                    params![updated_json, now_ms(), room_key],
                )
                .map_err(sql_err)?;
                summary_updated = true;
            }
        }
        summary_updated |= resolve_pending_receipts_on(&tx, room_id)?;
        let queued_timeline_work = current_dirty_target_rev_on(&tx)? > target_rev_before;
        tx.commit().map_err(sql_err)?;
        Ok(FullyReadRecheckCommitOutcome::Committed {
            summary_updated,
            queued_timeline_work,
        })
    }

    pub fn upsert_room(&self, room: &RoomSummary) -> DomainResult<()> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = room.id.0.to_string();
        let existing: Option<i64> = tx
            .query_row(
                "SELECT 1 FROM rooms WHERE id = ?1",
                params![room_key],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?;
        let new_membership_gen = if existing.is_some() {
            0
        } else {
            allocate_membership_gen(&tx)?
        };
        let mut sanitized = room.clone();
        if let Some(last_id) = sanitized.last_message_id
            && is_event_redacted_on(&tx, &room_key, &last_id.0.to_string())?
        {
            sanitized.last_message_preview = None;
        }
        let json = serde_json::to_string(&sanitized).map_err(ser_err)?;
        tx.execute(
            r#"
            INSERT INTO rooms (id, kind, is_pinned, is_muted, is_archived, is_marked_unread, unread_count, last_message_ts_ms, summary_json, updated_at_ms, membership_gen)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)
            ON CONFLICT(id) DO UPDATE SET
                kind = excluded.kind,
                is_pinned = excluded.is_pinned,
                is_muted = excluded.is_muted,
                is_archived = excluded.is_archived,
                is_marked_unread = excluded.is_marked_unread,
                unread_count = excluded.unread_count,
                last_message_ts_ms = excluded.last_message_ts_ms,
                summary_json = excluded.summary_json,
                updated_at_ms = excluded.updated_at_ms
            "#,
            params![
                room_key,
                room_kind_key(sanitized.kind),
                sanitized.is_pinned as i64,
                sanitized.is_muted as i64,
                sanitized.is_archived as i64,
                sanitized.is_marked_unread as i64,
                sanitized.unread_count as i64,
                sanitized.last_message_ts_ms,
                json,
                now_ms(),
                new_membership_gen,
            ],
        )
        .map_err(sql_err)?;
        tx.commit().map_err(sql_err)?;
        Ok(())
    }

    pub fn get_room(&self, room_id: RoomId) -> DomainResult<Option<RoomSummary>> {
        Ok(self
            .get_room_with_archive_fence(room_id)?
            .map(|(room, _)| room))
    }

    /// Reads a cached room summary together with `(membership_gen, archive_rev)` atomically in
    /// a single query so callers can fence follow-up archive mutations against both leave/rejoin
    /// and newer same-membership Archive/Unarchive updates.
    pub fn get_room_with_archive_fence(
        &self,
        room_id: RoomId,
    ) -> DomainResult<Option<(RoomSummary, (i64, i64))>> {
        let conn = self.lock()?;
        let row: Option<(String, i64, i64, i64)> = conn
            .query_row(
                "SELECT summary_json, is_archived, membership_gen, archive_rev FROM rooms WHERE id = ?1",
                params![room_id.0.to_string()],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
            )
            .optional()
            .map_err(sql_err)?;
        let Some((s, is_archived, membership_gen, archive_rev)) = row else {
            return Ok(None);
        };
        let mut room: RoomSummary = serde_json::from_str(&s).map_err(ser_err)?;
        room.is_archived = is_archived != 0;
        apply_direct_peer_kind_on(&conn, &mut room)?;
        Ok(Some((room, (membership_gen, archive_rev))))
    }

    /// Finds an existing 1-on-1 direct chat with `peer_actor_id` (including archived chats,
    /// preferring non-archived and most recently active rooms when multiple exist).
    pub fn find_direct_room_by_peer(
        &self,
        peer_actor_id: ActorId,
    ) -> DomainResult<Option<RoomSummary>> {
        Ok(self
            .find_direct_room_with_archive_fence_by_peer(peer_actor_id)?
            .map(|(room, _)| room))
    }

    /// Atomic variant of [`Self::find_direct_room_by_peer`] returning
    /// `(RoomSummary, (membership_gen, archive_rev))` from a single SQLite row read so callers
    /// can fence follow-up mutations against both leave/rejoin and concurrent Archive actions.
    pub fn find_direct_room_with_archive_fence_by_peer(
        &self,
        peer_actor_id: ActorId,
    ) -> DomainResult<Option<(RoomSummary, (i64, i64))>> {
        let conn = self.lock()?;
        let mut stmt = conn
            .prepare(
                "SELECT summary_json, is_archived, membership_gen, archive_rev
                 FROM rooms
                 WHERE kind = 'direct'
                 ORDER BY is_archived ASC, COALESCE(last_message_ts_ms, 0) DESC",
            )
            .map_err(sql_err)?;
        let rows = stmt
            .query_map([], |r| {
                Ok((
                    r.get::<_, String>(0)?,
                    r.get::<_, i64>(1)? != 0,
                    r.get::<_, i64>(2)?,
                    r.get::<_, i64>(3)?,
                ))
            })
            .map_err(sql_err)?;
        for row in rows {
            let (summary_json, is_archived, membership_gen, archive_rev) = row.map_err(sql_err)?;
            let mut room: RoomSummary = serde_json::from_str(&summary_json).map_err(ser_err)?;
            room.is_archived = is_archived;
            if room.direct_peer_id == Some(peer_actor_id) {
                apply_direct_peer_kind_on(&conn, &mut room)?;
                return Ok(Some((room, (membership_gen, archive_rev))));
            }
        }
        Ok(None)
    }

    /// Updates cached room title and/or avatar immediately after a successful moderation mutation
    /// (`set_room_name` / `set_room_avatar`) so UI shells reflect changes before the next sync tick.
    pub fn update_room_metadata_locally(
        &self,
        room_id: RoomId,
        new_name: Option<&str>,
        new_avatar: Option<Option<&str>>,
    ) -> DomainResult<bool> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = room_id.0.to_string();
        let Some(raw) = tx
            .query_row(
                "SELECT summary_json FROM rooms WHERE id = ?1",
                params![room_key],
                |r| r.get::<_, String>(0),
            )
            .optional()
            .map_err(sql_err)?
        else {
            return Ok(false);
        };
        let mut room: RoomSummary = serde_json::from_str(&raw).map_err(ser_err)?;
        let mut changed = false;
        if let Some(name) = new_name {
            let trimmed = name.trim();
            if !trimmed.is_empty() && room.title != trimmed {
                room.title = trimmed.to_string();
                room.avatar_monogram = compute_avatar_monogram(trimmed);
                changed = true;
            }
        }
        if let Some(avatar_opt) = new_avatar {
            let normalized = avatar_opt
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(ToOwned::to_owned);
            if room.avatar_mxc != normalized {
                room.avatar_mxc = normalized;
                changed = true;
            }
        }
        if !changed {
            return Ok(false);
        }
        let updated_json = serde_json::to_string(&room).map_err(ser_err)?;
        tx.execute(
            "UPDATE rooms SET summary_json = ?1, updated_at_ms = ?2 WHERE id = ?3",
            params![updated_json, now_ms(), room_key],
        )
        .map_err(sql_err)?;
        tx.commit().map_err(sql_err)?;
        Ok(true)
    }

    /// Removes a room and all of its local cached state (messages, drafts, outbox, sync markers)
    /// immediately after `leave_room` succeeds. Returns any staged outbox media file paths that
    /// the caller should remove on disk after releasing the DB lock.
    pub fn remove_room_locally(&self, room_id: RoomId) -> DomainResult<Vec<String>> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = room_id.0.to_string();
        let (deleted_rooms, staged_paths) = purge_room_rows_on(&tx, &room_key)?;
        tx.commit().map_err(sql_err)?;
        if deleted_rooms > 0 {
            self.room_reset_epoch.fetch_add(1, Ordering::SeqCst);
        }
        Ok(staged_paths)
    }

    /// Returns the highest server-observed cached timestamp (ms) known locally for `room_id`
    /// across `rooms.last_message_ts_ms`, server-observed `messages.timestamp_ms`
    /// (`send_state = 'sent' AND server_ts_observed = 1`), `room_event_timestamps`, and any
    /// prior `reset_cutoff_ts_ms`. Both unsent/failed echoes AND client-clock outbox-promoted
    /// `Sent` rows (`server_ts_observed = 0`) are excluded so a fast local clock can never push
    /// `reset_cutoff_ts_ms` past genuinely fresh server-stamped post-reset messages.
    pub fn room_latest_cached_ts(&self, room_id: RoomId) -> DomainResult<Option<i64>> {
        let conn = self.lock()?;
        let room_key = room_id.0.to_string();
        let room_ts: Option<i64> = conn
            .query_row(
                "SELECT last_message_ts_ms FROM rooms WHERE id = ?1",
                params![room_key],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?
            .flatten();
        let max_msg_ts: Option<i64> = conn
            .query_row(
                "SELECT MAX(timestamp_ms) FROM messages WHERE room_id = ?1 AND send_state = 'sent' AND server_ts_observed = 1",
                params![room_key],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?
            .flatten();
        let max_ev_ts: Option<i64> = conn
            .query_row(
                "SELECT MAX(timestamp_ms) FROM room_event_timestamps WHERE room_id = ?1",
                params![room_key],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?
            .flatten();
        let prev_cutoff: Option<i64> = conn
            .query_row(
                "SELECT CASE WHEN reset_cutoff_unverified = 0 THEN reset_cutoff_ts_ms ELSE NULL END FROM rooms WHERE id = ?1",
                params![room_key],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?
            .flatten();
        Ok([room_ts, max_msg_ts, max_ev_ts, prev_cutoff]
            .into_iter()
            .flatten()
            .max())
    }

    /// Atomically clears cached messages, outbox items, sync markers, and summary preview/unread
    /// state after `resetConversation` succeeds on `server-go`, bumping `membership_gen` so any
    /// concurrent pre-reset history/reconcile response cannot write deleted messages back.
    /// `pre_reset_cutoff_ts` MUST be captured BEFORE issuing the GraphQL reset request so any
    /// fresh message sent after server reset is never suppressed by `reset_cutoff_ts_ms`.
    /// Returns staged outbox media paths to clean up on disk.
    pub fn reset_room_conversation_cache(
        &self,
        room_id: RoomId,
        pre_reset_cutoff_ts: Option<i64>,
    ) -> DomainResult<Vec<String>> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = room_id.0.to_string();
        let staged_paths = collect_room_outbox_media_paths_on(&tx, &room_key)?;
        tx.execute("DELETE FROM messages WHERE room_id = ?1", params![room_key])
            .map_err(sql_err)?;
        tx.execute(
            "DELETE FROM thread_drafts WHERE room_id = ?1",
            params![room_key],
        )
        .map_err(sql_err)?;
        tx.execute(
            "DELETE FROM chat_folder_members WHERE room_id = ?1",
            params![room_key],
        )
        .map_err(sql_err)?;
        tx.execute("DELETE FROM outbox WHERE room_id = ?1", params![room_key])
            .map_err(sql_err)?;
        delete_room_sync_state_on(&tx, &room_key)?;
        tx.execute(
            "DELETE FROM room_pending_receipts WHERE room_id = ?1",
            params![room_key],
        )
        .map_err(sql_err)?;
        tx.execute(
            "DELETE FROM room_peer_reads WHERE room_id = ?1",
            params![room_key],
        )
        .map_err(sql_err)?;
        tx.execute(
            "DELETE FROM room_event_timestamps WHERE room_id = ?1",
            params![room_key],
        )
        .map_err(sql_err)?;
        tx.execute(
            "DELETE FROM room_missing_events WHERE room_id = ?1",
            params![room_key],
        )
        .map_err(sql_err)?;
        tx.execute(
            "DELETE FROM room_rechecked_markers WHERE room_id = ?1",
            params![room_key],
        )
        .map_err(sql_err)?;

        if let Some((raw, prev_cutoff, prev_unverified)) = tx
            .query_row(
                "SELECT summary_json, reset_cutoff_ts_ms, reset_cutoff_unverified FROM rooms WHERE id = ?1",
                params![room_key],
                |r| {
                    Ok((
                        r.get::<_, String>(0)?,
                        r.get::<_, Option<i64>>(1)?,
                        r.get::<_, i64>(2)? != 0,
                    ))
                },
            )
            .optional()
            .map_err(sql_err)?
        {
            let mut room: RoomSummary = serde_json::from_str(&raw).map_err(ser_err)?;
            // Preserve an existing migrated unverified replay cutoff when resetting an already
            // empty room (`pre_reset_cutoff_ts == None`) so the same pre-reset Sliding Sync
            // snapshot stays rejected; once a verified post-upgrade server timestamp exists,
            // replace the unverified cutoff cleanly with it.
            let (reset_cutoff_ts, next_unverified) = if prev_unverified {
                match pre_reset_cutoff_ts {
                    Some(verified) => (Some(verified), 0_i64),
                    None => (prev_cutoff, 1_i64),
                }
            } else {
                (
                    [pre_reset_cutoff_ts, prev_cutoff]
                        .into_iter()
                        .flatten()
                        .max(),
                    0_i64,
                )
            };
            room.unread_count = 0;
            room.highlight_count = 0;
            room.is_marked_unread = false;
            room.last_message_id = None;
            room.last_message_preview = None;
            room.last_message_ts_ms = None;
            room.fully_read_event_id = None;
            room.fully_read_up_to_ts_ms = None;
            room.peer_read_event_id = None;
            room.peer_read_up_to_ts_ms = None;
            let new_gen = allocate_membership_gen(&tx)?;
            let updated_json = serde_json::to_string(&room).map_err(ser_err)?;
            tx.execute(
                "UPDATE rooms SET unread_count = 0, is_marked_unread = 0, marked_unread_rev = marked_unread_rev + 1, last_message_ts_ms = NULL, local_read_receipt_ts_ms = NULL, reset_cutoff_ts_ms = ?1, reset_cutoff_unverified = ?2, pending_unverified_sync_json = NULL, verified_rejected_sync_key = NULL, summary_json = ?3, updated_at_ms = ?4, membership_gen = ?5 WHERE id = ?6",
                params![
                    reset_cutoff_ts,
                    next_unverified,
                    updated_json,
                    now_ms(),
                    new_gen,
                    room_key
                ],
            )
            .map_err(sql_err)?;
        }

        tx.commit().map_err(sql_err)?;
        self.room_reset_epoch.fetch_add(1, Ordering::SeqCst);
        Ok(staged_paths)
    }

    /// Updates per-room mute state atomically across both the `is_muted` column and
    /// `summary_json` (synchronized with Matrix `m.push_rules` per-room override rules).
    pub fn set_room_muted(
        &self,
        room_id: RoomId,
        muted: bool,
    ) -> DomainResult<Option<RoomSummary>> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = room_id.0.to_string();
        let Some(raw) = tx
            .query_row(
                "SELECT summary_json FROM rooms WHERE id = ?1",
                params![room_key],
                |r| r.get::<_, String>(0),
            )
            .optional()
            .map_err(sql_err)?
        else {
            return Ok(None);
        };
        let mut room: RoomSummary = serde_json::from_str(&raw).map_err(ser_err)?;
        room.is_muted = muted;
        let updated_json = serde_json::to_string(&room).map_err(ser_err)?;
        tx.execute(
            "UPDATE rooms SET is_muted = ?1, summary_json = ?2, updated_at_ms = ?3 WHERE id = ?4",
            params![muted as i64, updated_json, now_ms(), room_key],
        )
        .map_err(sql_err)?;
        tx.commit().map_err(sql_err)?;
        Ok(Some(room))
    }

    /// Reconciles every cached room's `is_muted` flag against an authoritative `m.push_rules`
    /// muted-room set delivered over Sliding Sync. Returns `true` if any room changed.
    pub fn apply_muted_rooms_from_push_rules(
        &self,
        muted_rooms: &HashSet<RoomId>,
    ) -> DomainResult<bool> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let rows: Vec<(String, String)> = {
            let mut stmt = tx
                .prepare("SELECT id, summary_json FROM rooms")
                .map_err(sql_err)?;
            let mapped = stmt
                .query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))
                .map_err(sql_err)?;
            mapped.collect::<Result<Vec<_>, _>>().map_err(sql_err)?
        };
        let ts = now_ms();
        let mut changed = false;
        for (room_key, raw) in rows {
            let Ok(mut room) = serde_json::from_str::<RoomSummary>(&raw) else {
                continue;
            };
            let desired = muted_rooms.contains(&room.id);
            if room.is_muted != desired {
                room.is_muted = desired;
                let updated_json = serde_json::to_string(&room).map_err(ser_err)?;
                tx.execute(
                    "UPDATE rooms SET is_muted = ?1, summary_json = ?2, updated_at_ms = ?3 WHERE id = ?4",
                    params![desired as i64, updated_json, ts, room_key],
                )
                .map_err(sql_err)?;
                changed = true;
            }
        }
        tx.commit().map_err(sql_err)?;
        Ok(changed)
    }

    /// Returns whether this local SQLite database has already completed the one-time migration
    /// that pushes pre-upgrade local-only room mutes up to Matrix `m.push_rules`.
    pub fn is_push_rules_mute_migrated(&self) -> DomainResult<bool> {
        let conn = self.lock()?;
        let migrated: bool = conn
            .query_row(
                "SELECT 1 FROM kv_meta WHERE key = 'push_rules_mute_migrated'",
                [],
                |_| Ok(true),
            )
            .optional()
            .map_err(sql_err)?
            .unwrap_or(false);
        Ok(migrated)
    }

    /// Records that pre-upgrade local-only room mutes have been migrated to Matrix `m.push_rules`.
    pub fn mark_push_rules_mute_migrated(&self) -> DomainResult<()> {
        let conn = self.lock()?;
        conn.execute(
            "INSERT OR REPLACE INTO kv_meta (key, value) VALUES ('push_rules_mute_migrated', '1')",
            [],
        )
        .map_err(sql_err)?;
        Ok(())
    }

    /// Lists all room IDs currently marked `is_muted = 1` in local SQLite cache.
    pub fn list_muted_room_ids(&self) -> DomainResult<Vec<RoomId>> {
        let conn = self.lock()?;
        let mut stmt = conn
            .prepare("SELECT id FROM rooms WHERE is_muted = 1")
            .map_err(sql_err)?;
        let rows = stmt
            .query_map([], |r| r.get::<_, String>(0))
            .map_err(sql_err)?;
        let mut out = Vec::new();
        for row in rows {
            let raw = row.map_err(sql_err)?;
            if let Ok(uuid) = Uuid::parse_str(&raw) {
                out.push(RoomId(uuid));
            }
        }
        Ok(out)
    }

    /// Reconciles cached rooms' `is_marked_unread` flags against authoritative Matrix v1.12
    /// `m.marked_unread` room account data delivered over Sliding Sync. Returns `true` if any
    /// room changed.
    pub fn apply_marked_unread_from_sync(
        &self,
        updates: &HashMap<RoomId, bool>,
    ) -> DomainResult<bool> {
        if updates.is_empty() {
            return Ok(false);
        }
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let ts = now_ms();
        let mut changed = false;
        for (&room_id, &desired) in updates {
            let room_key = room_id.0.to_string();
            let Some(raw) = tx
                .query_row(
                    "SELECT summary_json FROM rooms WHERE id = ?1",
                    params![room_key],
                    |r| r.get::<_, String>(0),
                )
                .optional()
                .map_err(sql_err)?
            else {
                continue;
            };
            let Ok(mut room) = serde_json::from_str::<RoomSummary>(&raw) else {
                continue;
            };
            if room.is_marked_unread != desired {
                room.is_marked_unread = desired;
                let updated_json = serde_json::to_string(&room).map_err(ser_err)?;
                tx.execute(
                    "UPDATE rooms SET is_marked_unread = ?1, marked_unread_rev = marked_unread_rev + 1, summary_json = ?2, updated_at_ms = ?3 WHERE id = ?4",
                    params![desired as i64, updated_json, ts, room_key],
                )
                .map_err(sql_err)?;
                changed = true;
            }
        }
        tx.commit().map_err(sql_err)?;
        Ok(changed)
    }

    /// Returns whether `room_id` currently has `is_marked_unread == 1` in SQLite.
    pub fn is_room_marked_unread(&self, room_id: RoomId) -> DomainResult<bool> {
        let conn = self.lock_read()?;
        let flag: Option<i64> = conn
            .query_row(
                "SELECT is_marked_unread FROM rooms WHERE id = ?1",
                params![room_id.0.to_string()],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?;
        Ok(flag.unwrap_or(0) != 0)
    }

    /// Atomically updates `is_pinned` inside a single SQLite transaction without overwriting
    /// concurrent changes to `is_marked_unread`, `is_muted`, `unread_count`, or `summary_json`.
    pub fn set_room_pinned(
        &self,
        room_id: RoomId,
        pinned: bool,
    ) -> DomainResult<Option<RoomSummary>> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = room_id.0.to_string();
        let Some(raw): Option<String> = tx
            .query_row(
                "SELECT summary_json FROM rooms WHERE id = ?1",
                params![room_key],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?
        else {
            return Ok(None);
        };
        let mut room: RoomSummary = serde_json::from_str(&raw).map_err(ser_err)?;
        room.is_pinned = pinned;
        let updated_json = serde_json::to_string(&room).map_err(ser_err)?;
        tx.execute(
            "UPDATE rooms SET is_pinned = ?1, summary_json = ?2, updated_at_ms = ?3 WHERE id = ?4",
            params![pinned as i64, updated_json, now_ms(), room_key],
        )
        .map_err(sql_err)?;
        tx.commit().map_err(sql_err)?;
        Ok(Some(room))
    }

    /// Atomically updates `is_archived` inside a single SQLite transaction without overwriting
    /// concurrent changes to `is_marked_unread`, `is_muted`, `unread_count`, or `summary_json`.
    pub fn set_room_archived(
        &self,
        room_id: RoomId,
        archived: bool,
    ) -> DomainResult<Option<RoomSummary>> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = room_id.0.to_string();
        let Some(raw): Option<String> = tx
            .query_row(
                "SELECT summary_json FROM rooms WHERE id = ?1",
                params![room_key],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?
        else {
            return Ok(None);
        };
        let mut room: RoomSummary = serde_json::from_str(&raw).map_err(ser_err)?;
        room.is_archived = archived;
        let updated_json = serde_json::to_string(&room).map_err(ser_err)?;
        tx.execute(
            "UPDATE rooms SET is_archived = ?1, archive_rev = archive_rev + 1, summary_json = ?2, updated_at_ms = ?3 WHERE id = ?4",
            params![archived as i64, updated_json, now_ms(), room_key],
        )
        .map_err(sql_err)?;
        tx.commit().map_err(sql_err)?;
        Ok(Some(room))
    }

    /// Fenced variant of [`Self::set_room_archived`]: mutates `is_archived` ONLY when `room_id`
    /// still exists at `expected_fence = (membership_gen, archive_rev)`, so a delayed unarchive
    /// can never mutate a leave/rejoin replacement row OR overwrite a newer same-membership
    /// Archive action.
    pub fn set_room_archived_fenced(
        &self,
        room_id: RoomId,
        archived: bool,
        expected_fence: (i64, i64),
    ) -> DomainResult<Option<RoomSummary>> {
        let (expected_membership_gen, expected_archive_rev) = expected_fence;
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = room_id.0.to_string();
        let Some((current_gen, current_archive_rev, raw)): Option<(i64, i64, String)> = tx
            .query_row(
                "SELECT membership_gen, archive_rev, summary_json FROM rooms WHERE id = ?1",
                params![room_key],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )
            .optional()
            .map_err(sql_err)?
        else {
            return Ok(None);
        };
        if current_gen != expected_membership_gen || current_archive_rev != expected_archive_rev {
            return Ok(None);
        }
        let mut room: RoomSummary = serde_json::from_str(&raw).map_err(ser_err)?;
        room.is_archived = archived;
        let updated_json = serde_json::to_string(&room).map_err(ser_err)?;
        let updated = tx
            .execute(
                "UPDATE rooms SET is_archived = ?1, archive_rev = archive_rev + 1, summary_json = ?2, updated_at_ms = ?3 WHERE id = ?4 AND membership_gen = ?5 AND archive_rev = ?6",
                params![
                    archived as i64,
                    updated_json,
                    now_ms(),
                    room_key,
                    expected_membership_gen,
                    expected_archive_rev
                ],
            )
            .map_err(sql_err)?;
        tx.commit().map_err(sql_err)?;
        if updated > 0 {
            Ok(Some(room))
        } else {
            Ok(None)
        }
    }

    /// Returns the current `membership_gen` for `room_id`, or `None` if the room is not in `rooms`.
    pub fn room_membership_gen(&self, room_id: RoomId) -> DomainResult<Option<i64>> {
        let conn = self.lock()?;
        conn.query_row(
            "SELECT membership_gen FROM rooms WHERE id = ?1",
            params![room_id.0.to_string()],
            |r| r.get(0),
        )
        .optional()
        .map_err(sql_err)
    }

    /// Returns `(membership_gen, marked_unread_rev)` for `room_id` (`None` if the room row does
    /// not yet exist) so in-flight `mark_read` requests can fence clearing `is_marked_unread`
    /// against both newer manual "Mark as Unread" toggles AND leave/rejoin cycles that recreate
    /// the room row at `marked_unread_rev = 0`.
    pub fn room_marked_unread_fence(&self, room_id: RoomId) -> DomainResult<Option<(i64, i64)>> {
        let conn = self.lock()?;
        conn.query_row(
            "SELECT membership_gen, marked_unread_rev FROM rooms WHERE id = ?1",
            params![room_id.0.to_string()],
            |r| Ok((r.get::<_, i64>(0)?, r.get::<_, i64>(1)?)),
        )
        .optional()
        .map_err(sql_err)
    }

    /// Fenced variant of [`Self::set_room_marked_unread`]: mutates `is_marked_unread` ONLY if
    /// `(membership_gen, marked_unread_rev)` still equals `expected_fence` inside the SQLite
    /// transaction. Used by `mark_room_as_read`'s empty-room fallback so a concurrent room reset
    /// or newer manual "Mark as Unread" toggle can never be overwritten.
    pub fn set_room_marked_unread_fenced(
        &self,
        room_id: RoomId,
        marked_unread: bool,
        expected_fence: (i64, i64),
    ) -> DomainResult<Option<RoomSummary>> {
        if self.is_retired() {
            return Err(DomainError::Unavailable(
                "local store retired by sign-out or shutdown".into(),
            ));
        }
        let mut conn = self.lock()?;
        if self.is_retired() {
            return Err(DomainError::Unavailable(
                "local store retired by sign-out or shutdown".into(),
            ));
        }
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = room_id.0.to_string();
        let Some((raw, current_gen, current_rev)) = tx
            .query_row(
                "SELECT summary_json, membership_gen, marked_unread_rev FROM rooms WHERE id = ?1",
                params![room_key],
                |r| {
                    Ok((
                        r.get::<_, String>(0)?,
                        r.get::<_, i64>(1)?,
                        r.get::<_, i64>(2)?,
                    ))
                },
            )
            .optional()
            .map_err(sql_err)?
        else {
            return Ok(None);
        };
        if current_gen != expected_fence.0 || current_rev != expected_fence.1 {
            return Ok(None);
        }
        let mut room: RoomSummary = serde_json::from_str(&raw).map_err(ser_err)?;
        if room.is_marked_unread == marked_unread {
            return Ok(None);
        }
        room.is_marked_unread = marked_unread;
        let updated_json = serde_json::to_string(&room).map_err(ser_err)?;
        tx.execute(
            "UPDATE rooms SET is_marked_unread = ?1, marked_unread_rev = marked_unread_rev + 1, summary_json = ?2, updated_at_ms = ?3 WHERE id = ?4",
            params![marked_unread as i64, updated_json, now_ms(), room_key],
        )
        .map_err(sql_err)?;
        tx.commit().map_err(sql_err)?;
        Ok(Some(room))
    }

    /// Resolves the latest `.sent` receipt target for `room_id` using each event's OWN verified
    /// server `origin_server_ts` (`messages` with `send_state = 'sent' AND server_ts_observed = 1`
    /// or `room_event_timestamps`), NEVER trusting client-clock outbox echoes
    /// (`server_ts_observed = 0`) and NEVER comparing `room.last_message_id` against an unrelated
    /// SDK activity `room.last_message_ts_ms`. Requests a server `/messages` tail lookup whenever
    /// any unhydrated outbox-confirmed row exists, when `last_message_id`'s own server timestamp is
    /// unknown locally, when the cache has no server-observed `.sent` messages, or when
    /// `unread_count > 0` and `last_message_ts_ms` indicates newer server activity beyond cache.
    pub fn resolve_latest_sent_receipt_target(
        &self,
        room_id: RoomId,
    ) -> DomainResult<ReceiptTargetLookup> {
        let conn = self.lock()?;
        let room_key = room_id.0.to_string();
        let cached: Option<(MessageId, i64)> = conn
            .query_row(
                "SELECT id, timestamp_ms FROM messages WHERE room_id = ?1 AND send_state = 'sent' AND server_ts_observed = 1 ORDER BY timestamp_ms DESC, rowid DESC LIMIT 1",
                params![room_key],
                |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?)),
            )
            .optional()
            .map_err(sql_err)?
            .and_then(|(id_str, ts)| Uuid::parse_str(&id_str).ok().map(|u| (MessageId(u), ts)));

        let has_unhydrated_sent: bool = conn
            .query_row(
                "SELECT 1 FROM messages WHERE room_id = ?1 AND send_state = 'sent' AND server_ts_observed = 0 LIMIT 1",
                params![room_key],
                |_| Ok(true),
            )
            .optional()
            .map_err(sql_err)?
            .unwrap_or(false);

        let room: Option<RoomSummary> = conn
            .query_row(
                "SELECT summary_json FROM rooms WHERE id = ?1",
                params![room_key],
                |r| r.get::<_, String>(0),
            )
            .optional()
            .map_err(sql_err)?
            .map(|raw| serde_json::from_str(&raw).map_err(ser_err))
            .transpose()?;

        let Some(room) = room else {
            return Ok(ReceiptTargetLookup::NeedsServerTail(cached));
        };

        let mut best = cached;
        let mut needs_server_tail = has_unhydrated_sent;
        if let Some(last_id) = room.last_message_id {
            if let Some(last_own_ts) = message_timestamp_on(&conn, &room_key, last_id)? {
                if best.is_none_or(|(_, best_ts)| last_own_ts > best_ts) {
                    best = Some((last_id, last_own_ts));
                }
            } else {
                // `last_message_id`'s own verified server timestamp is unknown locally -> fetch
                // server tail to compare by real event timestamps without conflating with
                // `last_message_ts_ms` or client-clock outbox rows.
                needs_server_tail = true;
            }
        }

        if needs_server_tail {
            return Ok(ReceiptTargetLookup::NeedsServerTail(best));
        }

        if room.unread_count > 0
            && let Some(summary_ts) = room.last_message_ts_ms
            && best.is_none_or(|(_, best_ts)| summary_ts > best_ts)
        {
            return Ok(ReceiptTargetLookup::NeedsServerTail(best));
        }

        match best {
            Some((id, _)) => Ok(ReceiptTargetLookup::Resolved(id)),
            None => Ok(ReceiptTargetLookup::NeedsServerTail(None)),
        }
    }

    /// Updates local per-room "Mark as Unread" state atomically across both `is_marked_unread`
    /// and `summary_json` (preserved across Sliding Sync ticks until `server-go` supports
    /// room-scoped `m.marked_unread` account data), ALWAYS bumping `marked_unread_rev` when the
    /// room row exists so even a repeat explicit "Mark as Unread" invalidates an older in-flight
    /// `mark_room_as_read` / `mark_read` clear. Returns `Ok(None)` when the visible flag value is
    /// unchanged or the room is absent.
    pub fn set_room_marked_unread(
        &self,
        room_id: RoomId,
        marked_unread: bool,
    ) -> DomainResult<Option<RoomSummary>> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = room_id.0.to_string();
        let Some(raw) = tx
            .query_row(
                "SELECT summary_json FROM rooms WHERE id = ?1",
                params![room_key],
                |r| r.get::<_, String>(0),
            )
            .optional()
            .map_err(sql_err)?
        else {
            return Ok(None);
        };
        let mut room: RoomSummary = serde_json::from_str(&raw).map_err(ser_err)?;
        if room.is_marked_unread == marked_unread {
            tx.execute(
                "UPDATE rooms SET marked_unread_rev = marked_unread_rev + 1, updated_at_ms = ?1 WHERE id = ?2",
                params![now_ms(), room_key],
            )
            .map_err(sql_err)?;
            tx.commit().map_err(sql_err)?;
            return Ok(None);
        }
        room.is_marked_unread = marked_unread;
        let updated_json = serde_json::to_string(&room).map_err(ser_err)?;
        tx.execute(
            "UPDATE rooms SET is_marked_unread = ?1, marked_unread_rev = marked_unread_rev + 1, summary_json = ?2, updated_at_ms = ?3 WHERE id = ?4",
            params![marked_unread as i64, updated_json, now_ms(), room_key],
        )
        .map_err(sql_err)?;
        tx.commit().map_err(sql_err)?;
        Ok(Some(room))
    }

    /// Persists an optimistic/confirmed `m.fully_read` update monotonically inside a single SQLite
    /// transaction, along with an optional confirmed `m.read` / `m.read.private` receipt target
    /// (`read_receipt_event_id`). Never regresses `fully_read_event_id` even if HTTP read-back
    /// responses arrive out of order, preserves all newer pending `'fully_read'` / `'local_read'`
    /// candidates, enqueues any uncached anchor into `room_dirty_targets`, and clears
    /// `unread_count`/`highlight_count` ONLY when the confirmed `m.read` receipt covers the room's
    /// latest known message timestamp.
    pub fn set_room_fully_read(
        &self,
        room_id: RoomId,
        fully_read_event_id: MessageId,
        read_receipt_event_id: Option<MessageId>,
    ) -> DomainResult<Option<RoomSummary>> {
        self.set_room_fully_read_fenced(room_id, fully_read_event_id, read_receipt_event_id, None)
    }

    /// Generation- and revision-fenced variant of [`Self::set_room_fully_read`].
    /// - `None`: unfenced clear of `is_marked_unread` when `read_receipt_event_id` is `Some`.
    /// - `Some(None)`: room row did not exist when `mark_read` started; never clears a newer
    ///   manual unread mark on a subsequently created room row.
    /// - `Some(Some((gen, rev)))`: clears `is_marked_unread` ONLY if the room's current
    ///   `(membership_gen, marked_unread_rev)` still matches `(gen, rev)`, fencing against both
    ///   newer manual unread toggles and leave/rejoin cycles that recreate the row at `rev = 0`.
    pub fn set_room_fully_read_fenced(
        &self,
        room_id: RoomId,
        fully_read_event_id: MessageId,
        read_receipt_event_id: Option<MessageId>,
        expected_marked_unread_fence: Option<Option<(i64, i64)>>,
    ) -> DomainResult<Option<RoomSummary>> {
        self.set_room_fully_read_fenced_with_timestamps(
            room_id,
            fully_read_event_id,
            read_receipt_event_id,
            &[],
            expected_marked_unread_fence,
        )
    }

    /// Generation- and revision-fenced variant of [`Self::set_room_fully_read`] that also seeds
    /// any verified server `origin_server_ts` values (e.g. from `/messages` during a cold-cache
    /// `mark_room_as_read`) into `room_event_timestamps` inside the same fenced SQLite transaction
    /// AFTER verifying the room's `membership_gen` still matches.
    pub fn set_room_fully_read_fenced_with_timestamps(
        &self,
        room_id: RoomId,
        fully_read_event_id: MessageId,
        read_receipt_event_id: Option<MessageId>,
        verified_event_timestamps: &[(MessageId, i64)],
        expected_marked_unread_fence: Option<Option<(i64, i64)>>,
    ) -> DomainResult<Option<RoomSummary>> {
        if self.is_retired() {
            return Err(DomainError::Unavailable(
                "local store retired by sign-out or shutdown".into(),
            ));
        }
        let mut conn = self.lock()?;
        if self.is_retired() {
            return Err(DomainError::Unavailable(
                "local store retired by sign-out or shutdown".into(),
            ));
        }
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = room_id.0.to_string();
        let Some((
            raw,
            mut local_read_receipt_ts_ms,
            current_membership_gen,
            current_marked_unread_rev,
        )) = tx
            .query_row(
                "SELECT summary_json, local_read_receipt_ts_ms, membership_gen, marked_unread_rev FROM rooms WHERE id = ?1",
                params![room_key],
                |r| {
                    Ok((
                        r.get::<_, String>(0)?,
                        r.get::<_, Option<i64>>(1)?,
                        r.get::<_, i64>(2)?,
                        r.get::<_, i64>(3)?,
                    ))
                },
            )
            .optional()
            .map_err(sql_err)?
        else {
            return Ok(None);
        };
        let mut room: RoomSummary = serde_json::from_str(&raw).map_err(ser_err)?;
        // Reject the entire acknowledgement when the room was absent at request start or its
        // membership generation changed (leave+rejoin or reset), before touching
        // `room_event_timestamps`, `m.fully_read`, receipts, or unread/highlight counts.
        let fence_allows_clear_marked_unread = match expected_marked_unread_fence {
            None => true,
            Some(None) => return Ok(None),
            Some(Some((exp_gen, exp_rev))) => {
                if current_membership_gen != exp_gen {
                    return Ok(None);
                }
                current_marked_unread_rev == exp_rev
            }
        };
        for &(ev_id, ts_ms) in verified_event_timestamps {
            tx.execute(
                "INSERT INTO room_event_timestamps (room_id, event_id, timestamp_ms)
                 VALUES (?1, ?2, ?3)
                 ON CONFLICT(room_id, event_id) DO UPDATE SET timestamp_ms = excluded.timestamp_ms",
                params![room_key, ev_id.0.to_string(), ts_ms],
            )
            .map_err(sql_err)?;
        }
        let new_ts = message_timestamp_on(&tx, &room_key, fully_read_event_id)?;

        // 1. Advance `m.fully_read` monotonically (completely independent of `m.read` receipts).
        room.fully_read_event_id = Some(merge_fully_read_marker_on(
            &tx,
            &room_key,
            room.fully_read_event_id,
            fully_read_event_id,
        )?);
        if let Some(fr_id) = room.fully_read_event_id {
            let resolved_fr_ts = if fr_id == fully_read_event_id {
                new_ts
            } else {
                message_timestamp_on(&tx, &room_key, fr_id)?
            };
            if let Some(ts) = resolved_fr_ts {
                room.fully_read_up_to_ts_ms =
                    Some(room.fully_read_up_to_ts_ms.map_or(ts, |cur| cur.max(ts)));
            } else {
                enqueue_dirty_target_if_not_missing_on(&tx, &room_key, fr_id)?;
            }
        }

        // 2. Record confirmed `m.read` / `m.read.private` receipt independently of `m.fully_read`
        //    adoption so an unrelated uncached `m.fully_read` anchor can never delay or drop a
        //    verified local receipt.
        if let Some(receipt_id) = read_receipt_event_id {
            if fence_allows_clear_marked_unread {
                room.is_marked_unread = false;
            }
            let receipt_ts = if receipt_id == fully_read_event_id {
                new_ts
            } else {
                message_timestamp_on(&tx, &room_key, receipt_id)?
            };
            if let Some(rt) = receipt_ts {
                local_read_receipt_ts_ms =
                    Some(local_read_receipt_ts_ms.map_or(rt, |prev| prev.max(rt)));
                if receipt_covers_latest(
                    receipt_id,
                    Some(rt),
                    room.last_message_id,
                    room.last_message_ts_ms,
                ) {
                    room.unread_count = 0;
                    room.highlight_count = 0;
                }
            } else {
                if receipt_covers_latest(
                    receipt_id,
                    None,
                    room.last_message_id,
                    room.last_message_ts_ms,
                ) {
                    room.unread_count = 0;
                    room.highlight_count = 0;
                }
                // Always queue an uncached receipt for `local_read_receipt_ts_ms` resolution
                // even when an immediate clear was safe (e.g. `last_message_ts_ms == None`),
                // so a delayed sync snapshot cannot resurrect unread counts after hydration.
                tx.execute(
                    "INSERT INTO room_pending_receipts (room_id, kind, event_id, clear_unread)
                     VALUES (?1, 'local_read', ?2, 1)
                     ON CONFLICT(room_id, kind, event_id) DO UPDATE SET clear_unread = 1",
                    params![room_key, receipt_id.0.to_string()],
                )
                .map_err(sql_err)?;
                let rev = allocate_dirty_target_rev_on(&tx)?;
                tx.execute(
                    "INSERT INTO room_dirty_targets (room_id, event_id, dirty_rev) VALUES (?1, ?2, ?3)
                     ON CONFLICT(room_id, event_id) DO UPDATE SET dirty_rev = excluded.dirty_rev",
                    params![room_key, receipt_id.0.to_string(), rev],
                )
                .map_err(sql_err)?;
            }
        }
        let updated_json = serde_json::to_string(&room).map_err(ser_err)?;
        tx.execute(
            "UPDATE rooms SET unread_count = ?1, is_marked_unread = ?2, local_read_receipt_ts_ms = ?3, summary_json = ?4, updated_at_ms = ?5 WHERE id = ?6",
            params![
                room.unread_count as i64,
                room.is_marked_unread as i64,
                local_read_receipt_ts_ms,
                updated_json,
                now_ms(),
                room_key,
            ],
        )
        .map_err(sql_err)?;
        tx.commit().map_err(sql_err)?;
        Ok(Some(room))
    }

    /// Monotonically advances a room's peer read receipt watermark (`peer_read_event_id` and
    /// `peer_read_up_to_ts_ms`) from any peer `m.read` events observed in Sliding Sync.
    /// Any target whose message is not yet cached in `messages` is durably retained in
    /// `room_pending_receipts` (`kind = 'peer_read'`) so later history hydration advances the
    /// watermark accurately even when an earlier watermark already exists.
    /// Returns `Some(updated_summary)` only when the room summary actually changed.
    pub fn record_peer_read_receipts(
        &self,
        room_id: RoomId,
        peer_event_ids: &[MessageId],
    ) -> DomainResult<Option<RoomSummary>> {
        if peer_event_ids.is_empty() {
            return Ok(None);
        }
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = room_id.0.to_string();
        let Some(raw) = tx
            .query_row(
                "SELECT summary_json FROM rooms WHERE id = ?1",
                params![room_key],
                |r| r.get::<_, String>(0),
            )
            .optional()
            .map_err(sql_err)?
        else {
            return Ok(None);
        };
        let mut room: RoomSummary = serde_json::from_str(&raw).map_err(ser_err)?;
        let prev_event = room.peer_read_event_id;
        let prev_ts = room.peer_read_up_to_ts_ms;

        let mut best_cached: Option<(MessageId, i64)> = None;
        let mut unresolved: Vec<MessageId> = Vec::new();
        for &eid in peer_event_ids {
            if let Some(ts) = message_timestamp_on(&tx, &room_key, eid)? {
                tx.execute(
                    "DELETE FROM room_pending_receipts WHERE room_id = ?1 AND kind = 'peer_read' AND event_id = ?2",
                    params![room_key, eid.0.to_string()],
                )
                .map_err(sql_err)?;
                if best_cached.is_none_or(|(_, cur_ts)| ts > cur_ts) {
                    best_cached = Some((eid, ts));
                }
            } else {
                tx.execute(
                    "INSERT OR IGNORE INTO room_pending_receipts (room_id, kind, event_id) VALUES (?1, 'peer_read', ?2)",
                    params![room_key, eid.0.to_string()],
                )
                .map_err(sql_err)?;
                unresolved.push(eid);
            }
        }

        if let Some((best_id, best_ts)) = best_cached {
            if room.peer_read_up_to_ts_ms.is_none_or(|cur| best_ts >= cur) {
                room.peer_read_event_id = Some(best_id);
                room.peer_read_up_to_ts_ms = Some(best_ts);
            }
        } else if room.peer_read_up_to_ts_ms.is_none()
            && room.peer_read_event_id.is_none()
            && let Some(&last_id) = unresolved.last()
        {
            room.peer_read_event_id = Some(last_id);
        }

        if room.peer_read_event_id == prev_event && room.peer_read_up_to_ts_ms == prev_ts {
            tx.commit().map_err(sql_err)?;
            return Ok(None);
        }
        let updated_json = serde_json::to_string(&room).map_err(ser_err)?;
        tx.execute(
            "UPDATE rooms SET summary_json = ?1, updated_at_ms = ?2 WHERE id = ?3",
            params![updated_json, now_ms(), room_key],
        )
        .map_err(sql_err)?;
        tx.commit().map_err(sql_err)?;
        Ok(Some(room))
    }

    /// Monotonically advances BOTH the room-wide peer read watermark AND per-member read
    /// watermarks in `room_peer_reads` from Sliding Sync `extensions.receipts`.
    /// Returns `(updated_room_summary, peer_reads_changed)`.
    pub fn record_peer_reads(
        &self,
        room_id: RoomId,
        reads: &[ObservedPeerRead],
    ) -> DomainResult<(Option<RoomSummary>, bool)> {
        if reads.is_empty() {
            return Ok((None, false));
        }
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = room_id.0.to_string();
        let Some(raw) = tx
            .query_row(
                "SELECT summary_json FROM rooms WHERE id = ?1",
                params![room_key],
                |r| r.get::<_, String>(0),
            )
            .optional()
            .map_err(sql_err)?
        else {
            return Ok((None, false));
        };
        let mut room: RoomSummary = serde_json::from_str(&raw).map_err(ser_err)?;
        let prev_event = room.peer_read_event_id;
        let prev_ts = room.peer_read_up_to_ts_ms;

        let mut best_cached: Option<(MessageId, i64)> = None;
        let mut unresolved: Vec<MessageId> = Vec::new();
        let mut peer_reads_changed = false;

        for obs in reads {
            let eid = obs.event_id;
            let event_key = eid.0.to_string();
            let actor_key = obs.actor_id.0.to_string();
            let msg_ts = message_timestamp_on(&tx, &room_key, eid)?;

            // 1. Update room-wide watermark inputs.
            if let Some(ts) = msg_ts {
                tx.execute(
                    "DELETE FROM room_pending_receipts WHERE room_id = ?1 AND kind = 'peer_read' AND event_id = ?2",
                    params![room_key, event_key],
                )
                .map_err(sql_err)?;
                if best_cached.is_none_or(|(_, cur_ts)| ts > cur_ts) {
                    best_cached = Some((eid, ts));
                }
            } else {
                tx.execute(
                    "INSERT OR IGNORE INTO room_pending_receipts (room_id, kind, event_id) VALUES (?1, 'peer_read', ?2)",
                    params![room_key, event_key],
                )
                .map_err(sql_err)?;
                unresolved.push(eid);
            }

            // 2. Monotonically upsert per-actor watermark in `room_peer_reads`.
            if upsert_peer_read_on(&tx, &room_key, &actor_key, eid, msg_ts, obs.read_at_ms)? {
                peer_reads_changed = true;
            }
        }

        if let Some((best_id, best_ts)) = best_cached {
            if room.peer_read_up_to_ts_ms.is_none_or(|cur| best_ts >= cur) {
                room.peer_read_event_id = Some(best_id);
                room.peer_read_up_to_ts_ms = Some(best_ts);
            }
        } else if room.peer_read_up_to_ts_ms.is_none()
            && room.peer_read_event_id.is_none()
            && let Some(&last_id) = unresolved.last()
        {
            room.peer_read_event_id = Some(last_id);
        }

        let updated_summary =
            if room.peer_read_event_id != prev_event || room.peer_read_up_to_ts_ms != prev_ts {
                let updated_json = serde_json::to_string(&room).map_err(ser_err)?;
                tx.execute(
                    "UPDATE rooms SET summary_json = ?1, updated_at_ms = ?2 WHERE id = ?3",
                    params![updated_json, now_ms(), room_key],
                )
                .map_err(sql_err)?;
                Some(room)
            } else {
                None
            };

        tx.commit().map_err(sql_err)?;
        Ok((updated_summary, peer_reads_changed))
    }

    /// Returns all peers in `room_id` who have read up to or past `message_id`, resolved
    /// instantaneously from local SQLite (`room_peer_reads` + `actor_profiles`) with zero
    /// network calls and without blocking on the SQLite writer lock.
    pub fn list_message_readers(
        &self,
        room_id: RoomId,
        message_id: MessageId,
    ) -> DomainResult<Vec<MessageReader>> {
        let conn = self.lock_read()?;
        let room_key = room_id.0.to_string();
        let msg_key = message_id.0.to_string();
        let Some((item_json, msg_ts)) = conn
            .query_row(
                "SELECT item_json, timestamp_ms FROM messages WHERE room_id = ?1 AND id = ?2",
                params![room_key, msg_key],
                |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?)),
            )
            .optional()
            .map_err(sql_err)?
        else {
            return Ok(Vec::new());
        };
        let sender_str = serde_json::from_str::<TimelineItem>(&item_json)
            .map_err(ser_err)?
            .sender_id
            .0
            .to_string();

        let mut stmt = conn
            .prepare(
                "SELECT r.actor_id, MAX(r.read_at_ms) AS read_at_ms, p.display_name, p.avatar_mxc
                 FROM room_peer_reads r
                 LEFT JOIN actor_profiles p ON p.actor_id = r.actor_id
                 WHERE r.room_id = ?1
                   AND r.actor_id != ?2
                   AND (r.event_id = ?3 OR (r.message_ts_ms IS NOT NULL AND r.message_ts_ms >= ?4))
                 GROUP BY r.actor_id",
            )
            .map_err(sql_err)?;

        let rows = stmt
            .query_map(params![room_key, sender_str, msg_key, msg_ts], |r| {
                Ok((
                    r.get::<_, String>(0)?,
                    r.get::<_, Option<i64>>(1)?,
                    r.get::<_, Option<String>>(2)?,
                    r.get::<_, Option<String>>(3)?,
                ))
            })
            .map_err(sql_err)?;

        let mut readers = Vec::new();
        for row in rows {
            let (actor_str, read_at_ms, display_name, avatar_mxc) = row.map_err(sql_err)?;
            let Ok(actor_uuid) = Uuid::parse_str(&actor_str) else {
                continue;
            };
            let actor_id = ActorId(actor_uuid);
            let avatar_monogram = compute_avatar_monogram(
                display_name
                    .as_deref()
                    .filter(|s| !s.trim().is_empty())
                    .unwrap_or(&actor_str),
            );
            let avatar_color_index = compute_avatar_color_index(&actor_str);
            readers.push(MessageReader {
                actor_id,
                display_name,
                avatar_mxc,
                avatar_monogram,
                avatar_color_index,
                read_at_ms,
            });
        }

        // Most-recent readers first (`read_at_ms DESC NULLS LAST`), then alphabetical by name.
        readers.sort_by(|a, b| match (b.read_at_ms, a.read_at_ms) {
            (Some(bt), Some(at)) if bt != at => bt.cmp(&at),
            (Some(_), None) => std::cmp::Ordering::Less,
            (None, Some(_)) => std::cmp::Ordering::Greater,
            _ => {
                let an = a.display_name.as_deref().unwrap_or("").to_lowercase();
                let bn = b.display_name.as_deref().unwrap_or("").to_lowercase();
                an.cmp(&bn).then_with(|| a.actor_id.0.cmp(&b.actor_id.0))
            }
        });
        Ok(readers)
    }

    // ---- URL Preview TTL Cache ----

    /// Looks up a cached URL preview.
    /// - `Ok(None)` = cache miss or expired
    /// - `Ok(Some(Some(preview)))` = positive hit
    /// - `Ok(Some(None))` = negative cache hit (page had no preview metadata / non-HTML)
    pub fn get_cached_url_preview(&self, url: &str) -> DomainResult<Option<Option<UrlPreview>>> {
        let conn = self.lock()?;
        let row: Option<(String, Option<String>, i64)> = conn
            .query_row(
                "SELECT status, preview_json, expires_at_ms FROM url_previews WHERE url = ?1",
                params![url],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )
            .optional()
            .map_err(sql_err)?;
        let Some((status, json, expires_at_ms)) = row else {
            return Ok(None);
        };
        if expires_at_ms <= now_ms() {
            let _ = conn.execute("DELETE FROM url_previews WHERE url = ?1", params![url]);
            return Ok(None);
        }
        if status == "empty" {
            return Ok(Some(None));
        }
        match json.and_then(|j| serde_json::from_str::<UrlPreview>(&j).ok()) {
            Some(preview) => Ok(Some(Some(preview))),
            None => Ok(None),
        }
    }

    /// Stores a positive (`Some(preview)`) or negative (`None`) URL preview cache entry with a
    /// bounded cache size (500 most-recently-updated rows).
    pub fn put_cached_url_preview(
        &self,
        url: &str,
        preview: Option<&UrlPreview>,
        ttl_ms: i64,
    ) -> DomainResult<()> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let now = now_ms();
        let expires_at_ms = now.saturating_add(ttl_ms.max(0));
        let (status, json) = match preview {
            Some(p) => ("ok", Some(serde_json::to_string(p).map_err(ser_err)?)),
            None => ("empty", None),
        };
        tx.execute(
            r#"
            INSERT INTO url_previews (url, status, preview_json, expires_at_ms, updated_at_ms)
            VALUES (?1, ?2, ?3, ?4, ?5)
            ON CONFLICT(url) DO UPDATE SET
                status = excluded.status,
                preview_json = excluded.preview_json,
                expires_at_ms = excluded.expires_at_ms,
                updated_at_ms = excluded.updated_at_ms
            "#,
            params![url, status, json, expires_at_ms, now],
        )
        .map_err(sql_err)?;
        tx.execute(
            r#"
            DELETE FROM url_previews
            WHERE url NOT IN (
                SELECT url FROM url_previews ORDER BY updated_at_ms DESC LIMIT 500
            )
            "#,
            [],
        )
        .map_err(sql_err)?;
        tx.commit().map_err(sql_err)?;
        Ok(())
    }

    /// Lists cached conversations ordered Telegram-style: pinned first, then newest activity,
    /// attaching any persisted local draft text. Uses a single deferred read transaction on the
    /// lock-free WAL read connection so multi-table reads see one consistent snapshot.
    pub fn list_conversations(
        &self,
        filter: &ChatFilter,
        include_archived: bool,
    ) -> DomainResult<Vec<RoomSummary>> {
        let mut conn = self.lock_read()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let res = list_conversations_on(&tx, filter, include_archived);
        let _ = tx.finish();
        res
    }

    /// Lists cached conversations atomically with this store's monotonic `room_reset_epoch`
    /// under the SQLite connection lock, so any cross-room reset committed afterwards
    /// deterministically invalidates stale full-list snapshots on delivery.
    pub fn list_conversations_fenced(
        &self,
        filter: &ChatFilter,
        include_archived: bool,
    ) -> DomainResult<(u64, Vec<RoomSummary>)> {
        let conn = self.lock()?;
        let reset_epoch = self.room_reset_epoch.load(Ordering::SeqCst);
        let rooms = list_conversations_on(&conn, filter, include_archived)?;
        Ok((reset_epoch, rooms))
    }

    // ---- Presence, Badge Summary & Custom Chat Folders ----

    pub fn upsert_actor_presence(
        &self,
        updates: &[(ActorId, PresenceState)],
    ) -> DomainResult<bool> {
        if updates.is_empty() {
            return Ok(false);
        }
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let now = now_ms();
        let mut changed = false;
        for (actor_id, presence) in updates {
            let key = actor_id.0.to_string();
            let desired = presence_to_db(*presence);
            let existing: Option<String> = tx
                .query_row(
                    "SELECT presence FROM actor_presence WHERE actor_id = ?1",
                    params![key],
                    |r| r.get(0),
                )
                .optional()
                .map_err(sql_err)?;
            if existing.as_deref() != Some(desired) {
                changed = true;
            }
            tx.execute(
                r#"
                INSERT INTO actor_presence (actor_id, presence, updated_at_ms)
                VALUES (?1, ?2, ?3)
                ON CONFLICT(actor_id) DO UPDATE SET
                    presence = excluded.presence,
                    updated_at_ms = excluded.updated_at_ms
                "#,
                params![key, desired, now],
            )
            .map_err(sql_err)?;
        }
        tx.commit().map_err(sql_err)?;
        Ok(changed)
    }

    /// Reconciles cached presence against an initial MSC4559 Sliding Sync snapshot (which omits
    /// offline peers without status): marks any previously non-offline cached actor absent from
    /// `updates` as `Offline` and applies all incoming states. Returns `true` iff any actor's
    /// stored presence changed.
    pub fn reconcile_initial_actor_presence(
        &self,
        updates: &[(ActorId, PresenceState)],
    ) -> DomainResult<bool> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let now = now_ms();
        let existing = load_actor_presence_map_on(&tx)?;
        let incoming: HashMap<String, PresenceState> = updates
            .iter()
            .map(|(id, p)| (id.0.to_string(), *p))
            .collect();
        let mut changed = false;
        for (actor_key, prev) in &existing {
            if !incoming.contains_key(actor_key) && *prev != PresenceState::Offline {
                tx.execute(
                    "UPDATE actor_presence SET presence = 'offline', updated_at_ms = ?1 WHERE actor_id = ?2",
                    params![now, actor_key],
                )
                .map_err(sql_err)?;
                changed = true;
            }
        }
        for (actor_key, presence) in &incoming {
            let desired = presence_to_db(*presence);
            if existing.get(actor_key).copied() != Some(*presence) {
                changed = true;
            }
            tx.execute(
                r#"
                INSERT INTO actor_presence (actor_id, presence, updated_at_ms)
                VALUES (?1, ?2, ?3)
                ON CONFLICT(actor_id) DO UPDATE SET
                    presence = excluded.presence,
                    updated_at_ms = excluded.updated_at_ms
                "#,
                params![actor_key, desired, now],
            )
            .map_err(sql_err)?;
        }
        tx.commit().map_err(sql_err)?;
        Ok(changed)
    }

    pub fn get_actor_presence(
        &self,
        actor_ids: &[ActorId],
    ) -> DomainResult<HashMap<ActorId, PresenceState>> {
        if actor_ids.is_empty() {
            return Ok(HashMap::new());
        }
        let conn = self.lock_read()?;
        let all = load_actor_presence_map_on(&conn)?;
        let mut out = HashMap::with_capacity(actor_ids.len());
        for &id in actor_ids {
            if let Some(&state) = all.get(&id.0.to_string()) {
                out.insert(id, state);
            }
        }
        Ok(out)
    }

    /// Returns live presence exclusively for actors with a known human `actor_kind`
    /// (`actor_kind IS NOT NULL` and neither `"virtual_contributor"` nor `"agent"`).
    /// Known human actors without an active `actor_presence` row default to `Offline`;
    /// virtual contributors, agents, and unresolved actors are intentionally absent so
    /// native clients never render premature or spurious presence dots.
    pub fn list_all_actor_presence(&self) -> DomainResult<HashMap<ActorId, PresenceState>> {
        let conn = self.lock_read()?;
        let mut stmt = conn
            .prepare_cached(
                r#"
                SELECT ap.actor_id, COALESCE(p.presence, 'offline')
                FROM actor_profiles ap
                LEFT JOIN actor_presence p ON p.actor_id = ap.actor_id
                WHERE ap.actor_kind IS NOT NULL
                  AND LOWER(ap.actor_kind) NOT IN ('virtual_contributor', 'agent')
                "#,
            )
            .map_err(sql_err)?;
        let rows = stmt
            .query_map([], |r| {
                Ok((
                    r.get::<_, String>(0)?,
                    presence_from_db(&r.get::<_, String>(1)?),
                ))
            })
            .map_err(sql_err)?;
        let mut out = HashMap::new();
        for row in rows {
            let (raw, state) = row.map_err(sql_err)?;
            if let Ok(uuid) = Uuid::parse_str(&raw) {
                out.insert(ActorId(uuid), state);
            }
        }
        Ok(out)
    }

    pub fn badge_summary(&self) -> DomainResult<BadgeSummary> {
        let mut conn = self.lock_read()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let rooms = list_conversations_on(&tx, &ChatFilter::All, false)?;
        let _ = tx.finish();
        Ok(compute_badge_summary(&rooms))
    }

    pub fn synced_room_ids(&self) -> DomainResult<HashSet<RoomId>> {
        let conn = self.lock_read()?;
        let mut stmt = conn
            .prepare_cached("SELECT id FROM rooms")
            .map_err(sql_err)?;
        let rows = stmt
            .query_map([], |r| r.get::<_, String>(0))
            .map_err(sql_err)?;
        let mut out = HashSet::new();
        for raw in rows {
            let s = raw.map_err(sql_err)?;
            if let Ok(uuid) = Uuid::parse_str(&s) {
                out.insert(RoomId(uuid));
            }
        }
        Ok(out)
    }

    pub fn get_app_preferences(&self) -> DomainResult<AppPreferences> {
        let conn = self.lock_read()?;
        let mut stmt = conn
            .prepare_cached("SELECT value_json FROM app_preferences WHERE key = 'preferences'")
            .map_err(sql_err)?;
        let raw: Option<String> = stmt
            .query_row([], |r| r.get(0))
            .optional()
            .map_err(sql_err)?;
        match raw {
            Some(json) => serde_json::from_str(&json).map_err(ser_err),
            None => Ok(AppPreferences::default()),
        }
    }

    pub fn set_app_preferences(&self, prefs: &AppPreferences) -> DomainResult<AppPreferences> {
        let conn = self.lock()?;
        let json = serde_json::to_string(prefs).map_err(ser_err)?;
        let now = now_ms();
        conn.execute(
            r#"
            INSERT INTO app_preferences (key, value_json, updated_at_ms)
            VALUES ('preferences', ?1, ?2)
            ON CONFLICT(key) DO UPDATE SET
                value_json = excluded.value_json,
                updated_at_ms = excluded.updated_at_ms
            "#,
            params![json, now],
        )
        .map_err(sql_err)?;
        Ok(prefs.clone())
    }

    /// Increments local reaction-emoji usage frequency so quick-reaction toolbars and context
    /// menus surface the user's most-used emojis first (matching Discord / Telegram).
    pub fn record_emoji_reaction_use(&self, emoji_key: &str) -> DomainResult<()> {
        let trimmed = emoji_key.trim();
        if trimmed.is_empty() {
            return Ok(());
        }
        let conn = self.lock()?;
        let now = now_ms();
        conn.execute(
            r#"
            INSERT INTO emoji_reaction_usage (emoji_key, use_count, last_used_ms)
            VALUES (?1, 1, ?2)
            ON CONFLICT(emoji_key) DO UPDATE SET
                use_count = emoji_reaction_usage.use_count + 1,
                last_used_ms = excluded.last_used_ms
            "#,
            params![trimmed, now],
        )
        .map_err(sql_err)?;
        Ok(())
    }

    /// Returns up to `limit` quick-reaction emojis ordered by personal usage frequency
    /// (falling back to historical `room_my_reactions` counts if `emoji_reaction_usage` is
    /// empty, then filling remaining slots with standard defaults without duplicates).
    pub fn top_reaction_emojis(&self, limit: usize) -> DomainResult<Vec<String>> {
        const DEFAULTS: &[&str] = &["👍", "❤️", "😂", "🎉", "👀", "🔥"];
        if limit == 0 {
            return Ok(Vec::new());
        }
        let mut conn = self.lock_read()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let mut out: Vec<String> = {
            let mut stmt = tx
                .prepare_cached(
                    "SELECT emoji_key FROM emoji_reaction_usage \
                     ORDER BY use_count DESC, last_used_ms DESC \
                     LIMIT ?1",
                )
                .map_err(sql_err)?;
            let rows = stmt
                .query_map(params![limit as i64], |r| r.get::<_, String>(0))
                .map_err(sql_err)?;
            rows.collect::<Result<Vec<_>, _>>().map_err(sql_err)?
        };
        if out.is_empty() {
            let mut stmt = tx
                .prepare_cached(
                    "SELECT emoji_key, COUNT(*) AS cnt \
                     FROM room_my_reactions \
                     GROUP BY emoji_key \
                     ORDER BY cnt DESC, emoji_key ASC \
                     LIMIT ?1",
                )
                .map_err(sql_err)?;
            let rows = stmt
                .query_map(params![limit as i64], |r| r.get::<_, String>(0))
                .map_err(sql_err)?;
            out = rows.collect::<Result<Vec<_>, _>>().map_err(sql_err)?;
        }
        let _ = tx.finish();

        for &fallback in DEFAULTS {
            if out.len() >= limit {
                break;
            }
            if !out.iter().any(|e| e == fallback) {
                out.push(fallback.to_string());
            }
        }
        out.truncate(limit);
        Ok(out)
    }

    pub fn list_chat_folders(&self) -> DomainResult<Vec<ChatFolderSummary>> {
        let mut conn = self.lock_read()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let folders = load_active_chat_folders_on(&tx)?;
        let all_non_archived = list_conversations_on(&tx, &ChatFilter::All, false)?;
        // Also fetch non-conversation rooms that belong to any custom folder (Space-ready).
        let extra_folder_rooms = load_non_conversation_folder_rooms_on(&tx)?;
        let _ = tx.finish();

        let mut out = Vec::with_capacity(folders.len());
        for folder in folders {
            let mut chat_count = 0u32;
            let mut unread_chat_count = 0u32;
            let mut muted_unread_chat_count = 0u32;
            let mut mention_count = 0u32;

            let iter = all_non_archived.iter().chain(extra_folder_rooms.iter());
            for room in iter {
                if room.is_archived {
                    continue;
                }
                let matches = match folder.kind {
                    ChatFolderKind::All => room.kind.is_conversation(),
                    ChatFolderKind::Unread => {
                        room.kind.is_conversation()
                            && (room.unread_count > 0
                                || room.highlight_count > 0
                                || room.is_marked_unread)
                    }
                    ChatFolderKind::People => room.kind == RoomKind::Direct,
                    ChatFolderKind::Groups => room.kind == RoomKind::Group,
                    ChatFolderKind::Custom => room.folder_ids.contains(&folder.id),
                };
                if !matches {
                    continue;
                }
                chat_count = chat_count.saturating_add(1);
                let has_unread = room.unread_count > 0 || room.is_marked_unread;
                if has_unread {
                    if room.is_muted {
                        muted_unread_chat_count = muted_unread_chat_count.saturating_add(1);
                    } else {
                        unread_chat_count = unread_chat_count.saturating_add(1);
                    }
                }
                if !room.is_muted {
                    mention_count = mention_count.saturating_add(room.highlight_count);
                }
            }

            out.push(ChatFolderSummary {
                folder,
                chat_count,
                unread_chat_count,
                muted_unread_chat_count,
                mention_count,
            });
        }
        Ok(out)
    }

    pub fn create_chat_folder(
        &self,
        id: ChatFolderId,
        title: String,
        icon_emoji: Option<String>,
        room_ids: &[RoomId],
    ) -> DomainResult<ChatFolder> {
        let trimmed_title = title.trim().to_string();
        if trimmed_title.is_empty() {
            return Err(DomainError::InvalidId(
                "folder title must not be empty".into(),
            ));
        }
        if id.is_builtin() || !ChatFolderId::is_valid_custom_id(&id.0) {
            return Err(DomainError::InvalidId(format!(
                "invalid custom folder id: {}",
                id.0
            )));
        }
        let icon_clean = icon_emoji.and_then(|s| {
            let t = s.trim().to_string();
            if t.is_empty() { None } else { Some(t) }
        });
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let next_pos: i64 = tx
            .query_row(
                "SELECT COALESCE(MAX(position) + 1, 4) FROM chat_folders WHERE tombstone = 0",
                [],
                |r| r.get(0),
            )
            .map_err(sql_err)?;
        let now = now_ms();
        tx.execute(
            r#"
            INSERT INTO chat_folders
                (id, kind, title, icon_emoji, position, is_hidden, shows_unread_count, revision, tombstone, updated_at_ms)
            VALUES (?1, 'custom', ?2, ?3, ?4, 0, 1, 1, 0, ?5)
            ON CONFLICT(id) DO UPDATE SET
                title = excluded.title,
                icon_emoji = excluded.icon_emoji,
                position = excluded.position,
                is_hidden = 0,
                tombstone = 0,
                revision = chat_folders.revision + 1,
                updated_at_ms = excluded.updated_at_ms
            "#,
            params![id.0, trimmed_title, icon_clean, next_pos, now],
        )
        .map_err(sql_err)?;

        for room_id in room_ids {
            tx.execute(
                r#"
                INSERT INTO chat_folder_members (folder_id, room_id, pending_op, updated_at_ms)
                VALUES (?1, ?2, 'add', ?3)
                ON CONFLICT(folder_id, room_id) DO UPDATE SET
                    pending_op = 'add',
                    updated_at_ms = excluded.updated_at_ms
                "#,
                params![id.0, room_id.0.to_string(), now],
            )
            .map_err(sql_err)?;
        }

        tx.commit().map_err(sql_err)?;
        Ok(ChatFolder {
            id,
            kind: ChatFolderKind::Custom,
            title: Some(trimmed_title),
            icon_emoji: icon_clean,
            position: next_pos.max(0) as u32,
            is_hidden: false,
            shows_unread_count: true,
        })
    }

    pub fn update_chat_folder(
        &self,
        id: &ChatFolderId,
        title: Option<String>,
        icon_emoji: Option<Option<String>>,
        is_hidden: Option<bool>,
        shows_unread_count: Option<bool>,
    ) -> DomainResult<ChatFolder> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let existing = load_chat_folder_by_id_on(&tx, &id.0)?
            .ok_or_else(|| DomainError::NotFound(format!("chat folder not found: {}", id.0)))?;

        if existing.kind == ChatFolderKind::All && is_hidden == Some(true) {
            return Err(DomainError::InvalidConfig(
                "cannot hide the All chats folder".into(),
            ));
        }

        let new_title = if existing.kind == ChatFolderKind::Custom {
            match title {
                Some(t) => {
                    let trimmed = t.trim().to_string();
                    if trimmed.is_empty() {
                        return Err(DomainError::InvalidId(
                            "folder title must not be empty".into(),
                        ));
                    }
                    Some(trimmed)
                }
                None => existing.title.clone(),
            }
        } else {
            None
        };

        let new_icon = match icon_emoji {
            Some(opt) => opt.and_then(|s| {
                let t = s.trim().to_string();
                if t.is_empty() { None } else { Some(t) }
            }),
            None => existing.icon_emoji.clone(),
        };
        let new_hidden = is_hidden.unwrap_or(existing.is_hidden);
        let new_shows_unread = shows_unread_count.unwrap_or(existing.shows_unread_count);
        let now = now_ms();

        tx.execute(
            r#"
            UPDATE chat_folders
            SET title = ?1,
                icon_emoji = ?2,
                is_hidden = ?3,
                shows_unread_count = ?4,
                revision = revision + 1,
                updated_at_ms = ?5
            WHERE id = ?6 AND tombstone = 0
            "#,
            params![
                new_title,
                new_icon,
                new_hidden as i64,
                new_shows_unread as i64,
                now,
                id.0
            ],
        )
        .map_err(sql_err)?;
        tx.commit().map_err(sql_err)?;

        Ok(ChatFolder {
            id: existing.id,
            kind: existing.kind,
            title: new_title,
            icon_emoji: new_icon,
            position: existing.position,
            is_hidden: new_hidden,
            shows_unread_count: new_shows_unread,
        })
    }

    /// Marks a custom folder tombstoned (so stale devices never resurrect it from leftover room
    /// tags), clears its memberships, and returns the room IDs whose tags should be removed.
    pub fn delete_chat_folder(&self, id: &ChatFolderId) -> DomainResult<Vec<RoomId>> {
        if id.is_builtin() {
            return Err(DomainError::Forbidden(
                "built-in folders cannot be deleted".into(),
            ));
        }
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let member_room_ids: Vec<RoomId> = {
            let mut stmt = tx
                .prepare("SELECT room_id FROM chat_folder_members WHERE folder_id = ?1")
                .map_err(sql_err)?;
            let rows = stmt
                .query_map(params![id.0], |r| r.get::<_, String>(0))
                .map_err(sql_err)?;
            let mut ids = Vec::new();
            for raw in rows {
                let s = raw.map_err(sql_err)?;
                if let Ok(uuid) = Uuid::parse_str(&s) {
                    ids.push(RoomId(uuid));
                }
            }
            ids
        };
        let now = now_ms();
        let updated = tx
            .execute(
                r#"
                UPDATE chat_folders
                SET tombstone = 1,
                    revision = revision + 1,
                    updated_at_ms = ?1
                WHERE id = ?2 AND kind = 'custom' AND tombstone = 0
                "#,
                params![now, id.0],
            )
            .map_err(sql_err)?;
        if updated == 0 {
            return Err(DomainError::NotFound(format!(
                "chat folder not found: {}",
                id.0
            )));
        }
        tx.execute(
            "DELETE FROM chat_folder_members WHERE folder_id = ?1",
            params![id.0],
        )
        .map_err(sql_err)?;
        tx.commit().map_err(sql_err)?;
        Ok(member_room_ids)
    }

    pub fn reorder_chat_folders(&self, ordered_ids: &[ChatFolderId]) -> DomainResult<()> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let now = now_ms();
        let mut pos: i64 = 0;
        let mut seen = HashSet::new();
        for id in ordered_ids {
            if !seen.insert(id.0.clone()) {
                continue;
            }
            let updated = tx
                .execute(
                    r#"
                    UPDATE chat_folders
                    SET position = ?1, revision = revision + 1, updated_at_ms = ?2
                    WHERE id = ?3 AND tombstone = 0
                    "#,
                    params![pos, now, id.0],
                )
                .map_err(sql_err)?;
            if updated > 0 {
                pos += 1;
            }
        }
        // Keep any remaining active folders deterministically ordered after the supplied list.
        let remaining: Vec<String> = {
            let mut stmt = tx
                .prepare("SELECT id FROM chat_folders WHERE tombstone = 0 ORDER BY position ASC")
                .map_err(sql_err)?;
            let rows = stmt
                .query_map([], |r| r.get::<_, String>(0))
                .map_err(sql_err)?;
            rows.collect::<Result<Vec<_>, _>>().map_err(sql_err)?
        };
        for id in remaining {
            if seen.contains(&id) {
                continue;
            }
            tx.execute(
                "UPDATE chat_folders SET position = ?1, updated_at_ms = ?2 WHERE id = ?3",
                params![pos, now, id],
            )
            .map_err(sql_err)?;
            pos += 1;
        }
        tx.commit().map_err(sql_err)?;
        Ok(())
    }

    /// Optimistically marks a local folder membership write as pending (`'add'` or `'remove'`)
    /// so concurrent Sliding Sync ticks cannot overwrite it before the Matrix tag request settles.
    /// Returns whether `room_id` was previously a member.
    pub fn begin_chat_folder_membership(
        &self,
        folder_id: &ChatFolderId,
        room_id: RoomId,
        is_member: bool,
    ) -> DomainResult<bool> {
        if folder_id.is_builtin() {
            return Err(DomainError::InvalidConfig(
                "cannot edit membership of a built-in folder".into(),
            ));
        }
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let exists = load_chat_folder_by_id_on(&tx, &folder_id.0)?.is_some();
        if !exists {
            return Err(DomainError::NotFound(format!(
                "chat folder not found: {}",
                folder_id.0
            )));
        }
        let room_key = room_id.0.to_string();
        let prev_op: Option<Option<String>> = tx
            .query_row(
                "SELECT pending_op FROM chat_folder_members WHERE folder_id = ?1 AND room_id = ?2",
                params![folder_id.0, room_key],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?;
        let previous_was_member = match prev_op {
            Some(Some(op)) if op == "remove" => false,
            Some(_) => true,
            None => false,
        };
        let now = now_ms();
        let pending = if is_member { "add" } else { "remove" };
        tx.execute(
            r#"
            INSERT INTO chat_folder_members (folder_id, room_id, pending_op, updated_at_ms)
            VALUES (?1, ?2, ?3, ?4)
            ON CONFLICT(folder_id, room_id) DO UPDATE SET
                pending_op = excluded.pending_op,
                updated_at_ms = excluded.updated_at_ms
            "#,
            params![folder_id.0, room_key, pending, now],
        )
        .map_err(sql_err)?;
        tx.commit().map_err(sql_err)?;
        Ok(previous_was_member)
    }

    pub fn finish_chat_folder_membership(
        &self,
        folder_id: &ChatFolderId,
        room_id: RoomId,
        is_member: bool,
        succeeded: bool,
        previous_was_member: bool,
    ) -> DomainResult<()> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = room_id.0.to_string();
        let now = now_ms();
        let effective_member = if succeeded {
            is_member
        } else {
            previous_was_member
        };
        if effective_member {
            tx.execute(
                r#"
                INSERT INTO chat_folder_members (folder_id, room_id, pending_op, updated_at_ms)
                VALUES (?1, ?2, NULL, ?3)
                ON CONFLICT(folder_id, room_id) DO UPDATE SET
                    pending_op = NULL,
                    updated_at_ms = excluded.updated_at_ms
                "#,
                params![folder_id.0, room_key, now],
            )
            .map_err(sql_err)?;
        } else {
            tx.execute(
                "DELETE FROM chat_folder_members WHERE folder_id = ?1 AND room_id = ?2",
                params![folder_id.0, room_key],
            )
            .map_err(sql_err)?;
        }
        tx.commit().map_err(sql_err)?;
        Ok(())
    }

    pub fn export_chat_folder_definitions(&self) -> DomainResult<Vec<StoredFolderDefinition>> {
        let conn = self.lock()?;
        let mut stmt = conn
            .prepare(
                r#"
                SELECT id, kind, title, icon_emoji, position, is_hidden, shows_unread_count, revision, tombstone
                FROM chat_folders
                ORDER BY position ASC, id ASC
                "#,
            )
            .map_err(sql_err)?;
        let rows = stmt
            .query_map([], |r| {
                Ok(StoredFolderDefinition {
                    id: r.get(0)?,
                    kind: r.get(1)?,
                    title: r.get(2)?,
                    icon_emoji: r.get(3)?,
                    position: r.get::<_, i64>(4)?.max(0) as u32,
                    is_hidden: r.get::<_, i64>(5)? != 0,
                    shows_unread_count: r.get::<_, i64>(6)? != 0,
                    revision: r.get::<_, i64>(7)?.max(0) as u64,
                    tombstone: r.get::<_, i64>(8)? != 0,
                })
            })
            .map_err(sql_err)?;
        rows.collect::<Result<Vec<_>, _>>().map_err(sql_err)
    }

    /// Merges remote folder definitions (`io.alkemio.chat_folders`) using highest-revision-wins
    /// (with tombstones winning ties so deleted folders never resurrect). Returns `true` if any
    /// local row changed.
    pub fn import_chat_folder_definitions(
        &self,
        defs: &[StoredFolderDefinition],
    ) -> DomainResult<bool> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let now = now_ms();
        let mut changed = false;
        for def in defs {
            let id = ChatFolderId(def.id.clone());
            if !id.is_builtin() && !ChatFolderId::is_valid_custom_id(&id.0) {
                continue;
            }
            let existing: Option<(i64, i64)> = tx
                .query_row(
                    "SELECT revision, tombstone FROM chat_folders WHERE id = ?1",
                    params![def.id],
                    |r| Ok((r.get(0)?, r.get(1)?)),
                )
                .optional()
                .map_err(sql_err)?;
            let apply = match existing {
                None => true,
                Some((local_rev, local_tomb)) => {
                    let remote_rev = def.revision as i64;
                    remote_rev > local_rev
                        || (remote_rev == local_rev && def.tombstone && local_tomb == 0)
                }
            };
            if !apply {
                continue;
            }
            let safe_hidden = if def.id == BUILTIN_FOLDER_ALL {
                false
            } else {
                def.is_hidden
            };
            let safe_tombstone = if id.is_builtin() {
                false
            } else {
                def.tombstone
            };
            tx.execute(
                r#"
                INSERT INTO chat_folders
                    (id, kind, title, icon_emoji, position, is_hidden, shows_unread_count, revision, tombstone, updated_at_ms)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)
                ON CONFLICT(id) DO UPDATE SET
                    kind = excluded.kind,
                    title = excluded.title,
                    icon_emoji = excluded.icon_emoji,
                    position = excluded.position,
                    is_hidden = excluded.is_hidden,
                    shows_unread_count = excluded.shows_unread_count,
                    revision = excluded.revision,
                    tombstone = excluded.tombstone,
                    updated_at_ms = excluded.updated_at_ms
                "#,
                params![
                    def.id,
                    if id.is_builtin() {
                        def.id.as_str()
                    } else {
                        "custom"
                    },
                    if id.is_builtin() {
                        None
                    } else {
                        def.title.as_deref()
                    },
                    def.icon_emoji.as_deref(),
                    i64::from(def.position),
                    safe_hidden as i64,
                    def.shows_unread_count as i64,
                    def.revision as i64,
                    safe_tombstone as i64,
                    now,
                ],
            )
            .map_err(sql_err)?;
            if safe_tombstone {
                tx.execute(
                    "DELETE FROM chat_folder_members WHERE folder_id = ?1",
                    params![def.id],
                )
                .map_err(sql_err)?;
            }
            changed = true;
        }
        tx.commit().map_err(sql_err)?;
        Ok(changed)
    }

    /// Applies an authoritative remote `io.alkemio.chat_folders` snapshot (`server-go#348`)
    /// containing active folder definitions and `deleted_ids` tombstones.
    ///
    /// Unlike `import_chat_folder_definitions` (which compares local `revision`), the `#348`
    /// strict wire schema has no per-folder `revision` field, so the server snapshot is treated
    /// as authoritative for listed folders and tombstones while avoiding no-op writes so UI
    /// redraws fire only when an actual field changes.
    pub fn apply_remote_chat_folders_snapshot(
        &self,
        defs: &[StoredFolderDefinition],
        deleted_ids: &[String],
    ) -> DomainResult<bool> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let now = now_ms();
        let mut changed = false;

        let mut deleted_set: HashSet<String> = HashSet::new();
        for raw_id in deleted_ids {
            let id = ChatFolderId(raw_id.clone());
            if id.is_builtin() || !ChatFolderId::is_valid_custom_id(&id.0) {
                continue;
            }
            deleted_set.insert(id.0);
        }

        // Deduplicate incoming folder definitions by `id` (last wins), ignoring tombstoned IDs.
        let mut deduped: Vec<&StoredFolderDefinition> = Vec::with_capacity(defs.len());
        let mut seen_idx: HashMap<&str, usize> = HashMap::new();
        for def in defs {
            let id = ChatFolderId(def.id.clone());
            if !id.is_builtin() && !ChatFolderId::is_valid_custom_id(&id.0) {
                continue;
            }
            if deleted_set.contains(def.id.as_str()) {
                continue;
            }
            if let Some(&idx) = seen_idx.get(def.id.as_str()) {
                deduped[idx] = def;
            } else {
                seen_idx.insert(def.id.as_str(), deduped.len());
                deduped.push(def);
            }
        }

        for def in deduped {
            let id = ChatFolderId(def.id.clone());
            let safe_kind = if id.is_builtin() {
                def.id.as_str()
            } else {
                "custom"
            };
            let safe_title: Option<String> = if id.is_builtin() {
                None
            } else {
                let t = def.title.as_deref().map(str::trim).unwrap_or("");
                if t.is_empty() {
                    Some(def.id.clone())
                } else {
                    Some(t.to_string())
                }
            };
            let safe_icon: Option<String> = def.icon_emoji.as_deref().and_then(|s| {
                let t = s.trim();
                if t.is_empty() {
                    None
                } else {
                    Some(t.to_string())
                }
            });
            let safe_hidden = if def.id == BUILTIN_FOLDER_ALL {
                false
            } else {
                def.is_hidden
            };
            let safe_pos = i64::from(def.position);
            let safe_unread = def.shows_unread_count as i64;

            struct ExistingFolderRow {
                kind: String,
                title: Option<String>,
                icon: Option<String>,
                pos: i64,
                hidden: i64,
                unread: i64,
                rev: i64,
                tomb: i64,
            }

            let existing: Option<ExistingFolderRow> = tx
                .query_row(
                    r#"
                    SELECT kind, title, icon_emoji, position, is_hidden, shows_unread_count, revision, tombstone
                    FROM chat_folders
                    WHERE id = ?1
                    "#,
                    params![def.id],
                    |r| {
                        Ok(ExistingFolderRow {
                            kind: r.get(0)?,
                            title: r.get(1)?,
                            icon: r.get(2)?,
                            pos: r.get(3)?,
                            hidden: r.get(4)?,
                            unread: r.get(5)?,
                            rev: r.get(6)?,
                            tomb: r.get(7)?,
                        })
                    },
                )
                .optional()
                .map_err(sql_err)?;

            let (effective_title, needs_write, next_rev) = match existing {
                None => (safe_title, true, 1i64),
                Some(row) => {
                    // Never allow an empty or ID/UUID-only remote title to clobber a genuine
                    // human-authored local custom folder name (`io.alkemio.chat_folders` safety).
                    let resolved_title = if !id.is_builtin()
                        && alkemio_domain::is_human_custom_folder_title(
                            &def.id,
                            row.title.as_deref(),
                        )
                        && !alkemio_domain::is_human_custom_folder_title(
                            &def.id,
                            safe_title.as_deref(),
                        ) {
                        row.title.clone()
                    } else {
                        safe_title
                    };
                    let identical = row.kind == safe_kind
                        && row.title == resolved_title
                        && row.icon == safe_icon
                        && row.pos == safe_pos
                        && row.hidden == (safe_hidden as i64)
                        && row.unread == safe_unread
                        && row.tomb == 0;
                    (resolved_title, !identical, row.rev.saturating_add(1))
                }
            };
            if !needs_write {
                continue;
            }

            tx.execute(
                r#"
                INSERT INTO chat_folders
                    (id, kind, title, icon_emoji, position, is_hidden, shows_unread_count, revision, tombstone, updated_at_ms)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, 0, ?9)
                ON CONFLICT(id) DO UPDATE SET
                    kind = excluded.kind,
                    title = excluded.title,
                    icon_emoji = excluded.icon_emoji,
                    position = excluded.position,
                    is_hidden = excluded.is_hidden,
                    shows_unread_count = excluded.shows_unread_count,
                    revision = excluded.revision,
                    tombstone = 0,
                    updated_at_ms = excluded.updated_at_ms
                "#,
                params![
                    def.id,
                    safe_kind,
                    effective_title.as_deref(),
                    safe_icon.as_deref(),
                    safe_pos,
                    safe_hidden as i64,
                    safe_unread,
                    next_rev,
                    now,
                ],
            )
            .map_err(sql_err)?;
            changed = true;
        }

        for deleted_id in deleted_set {
            let existing: Option<(i64, i64)> = tx
                .query_row(
                    "SELECT revision, tombstone FROM chat_folders WHERE id = ?1",
                    params![deleted_id],
                    |r| Ok((r.get(0)?, r.get(1)?)),
                )
                .optional()
                .map_err(sql_err)?;
            let member_deleted = tx
                .execute(
                    "DELETE FROM chat_folder_members WHERE folder_id = ?1",
                    params![deleted_id],
                )
                .map_err(sql_err)?;
            match existing {
                Some((_, 1)) => {
                    if member_deleted > 0 {
                        changed = true;
                    }
                }
                Some((rev, _)) => {
                    tx.execute(
                        r#"
                        UPDATE chat_folders
                        SET tombstone = 1,
                            revision = ?1,
                            updated_at_ms = ?2
                        WHERE id = ?3 AND kind = 'custom'
                        "#,
                        params![rev.saturating_add(1), now, deleted_id],
                    )
                    .map_err(sql_err)?;
                    changed = true;
                }
                None => {
                    tx.execute(
                        r#"
                        INSERT INTO chat_folders
                            (id, kind, title, icon_emoji, position, is_hidden, shows_unread_count, revision, tombstone, updated_at_ms)
                        VALUES (?1, 'custom', ?2, NULL, 9999, 0, 1, 1, 1, ?3)
                        "#,
                        params![deleted_id, deleted_id, now],
                    )
                    .map_err(sql_err)?;
                    changed = true;
                }
            }
        }

        tx.commit().map_err(sql_err)?;
        Ok(changed)
    }

    // ---- Messages & Threads ----

    pub fn upsert_message(&self, item: &TimelineItem) -> DomainResult<()> {
        let conn = self.lock()?;
        let _ = upsert_message_on(&conn, item)?;
        Ok(())
    }

    /// Returns `true` when at least one message has a pending out-of-lock `/m.replace` edit refresh.
    pub fn has_pending_edit_refreshes(&self) -> DomainResult<bool> {
        let conn = self.lock()?;
        let has: i64 = conn
            .query_row(
                "SELECT EXISTS(
                    SELECT 1 FROM room_pending_edit_refreshes p
                    INNER JOIN rooms r ON r.id = p.room_id
                )",
                [],
                |r| r.get(0),
            )
            .map_err(sql_err)?;
        Ok(has != 0)
    }

    /// Snapshots all pending out-of-lock edit refreshes joined against active `rooms` so
    /// departed rooms are skipped and each entry carries `(membership_gen, dirty_rev, event_write_seq, fg_edit_commit_seq)`.
    pub fn snapshot_pending_edit_refreshes(&self) -> DomainResult<Vec<PendingEditRefresh>> {
        let conn = self.lock()?;
        let event_write_seq = current_event_write_seq(&conn)?;
        let fg_edit_commit_seq = current_fg_edit_commit_seq(&conn)?;
        let history_read_ticket = current_history_read_ticket(&conn)?;
        let mut stmt = conn
            .prepare(
                "SELECT p.room_id, p.event_id, r.membership_gen, p.dirty_rev
                 FROM room_pending_edit_refreshes p
                 INNER JOIN rooms r ON r.id = p.room_id",
            )
            .map_err(sql_err)?;
        stmt.query_map([], |r| {
            Ok((
                r.get::<_, String>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, i64>(2)?,
                r.get::<_, i64>(3)?,
            ))
        })
        .map_err(sql_err)?
        .map(|res| {
            let (room_raw, event_raw, membership_gen, dirty_rev) = res.map_err(sql_err)?;
            let room_id = Uuid::parse_str(&room_raw)
                .map(RoomId)
                .map_err(|e| DomainError::Storage(format!("bad edit refresh room_id: {e}")))?;
            let event_id = Uuid::parse_str(&event_raw)
                .map(MessageId)
                .map_err(|e| DomainError::Storage(format!("bad edit refresh event_id: {e}")))?;
            Ok(PendingEditRefresh {
                room_id,
                event_id,
                membership_gen,
                dirty_rev,
                event_write_seq,
                fg_edit_commit_seq,
                history_read_ticket,
            })
        })
        .collect()
    }

    /// Atomically commits a single out-of-lock authoritative edit refresh, fenced by
    /// `(membership_gen, event_write_seq, fg_edit_commit_seq, dirty_rev)` and checking
    /// `applied_edit_id` against `room_redacted_events`:
    /// - `fg_edit_commit_seq` is allocated AT COMMIT TIME exclusively when a foreground read
    ///   actually resolved `/m.replace` (or `/event`) for an item — so (a) even a foreground
    ///   read that started before the worker snapshotted and committed a fresher edit afterward
    ///   beats the older worker response, AND (b) an unchecked unedited history page write
    ///   never blocks or drops an authoritative pending edit refresh!
    pub fn complete_pending_edit_refresh(
        &self,
        target: PendingEditRefresh,
        item: Option<&TimelineItem>,
        applied_edit_id: Option<MessageId>,
    ) -> DomainResult<EditRefreshCommitOutcome> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = target.room_id.0.to_string();
        let event_key = target.event_id.0.to_string();
        if !room_membership_gen_matches_on(&tx, &room_key, target.membership_gen)? {
            return Ok(EditRefreshCommitOutcome::RejectedStale);
        }
        if let Some(edit_id) = applied_edit_id
            && is_event_redacted_on(&tx, &room_key, &edit_id.0.to_string())?
        {
            // Keep the pending entry so the worker retries and fetches post-redaction state.
            return Ok(EditRefreshCommitOutcome::RetryTombstonedEdit);
        }
        let mut summary_updated = false;
        if let Some(it) = item {
            let stale_writer = it.content != MessageContent::Redacted
                && event_worker_write_rev_exceeds(
                    &tx,
                    &room_key,
                    &event_key,
                    target.event_write_seq,
                    target.fg_edit_commit_seq,
                )?;
            if stale_writer {
                // Keep the pending entry intact so the worker retries with a fresh snapshot
                // instead of dropping a newer authoritative edit after a concurrent foreground
                // commit bumped `fg_edit_commit_rev` or `write_rev`.
                return Ok(EditRefreshCommitOutcome::RetryStaleConflict);
            }
            // If a fresher foreground history read committed newer reaction aggregates or thread
            // metadata while this worker was waiting on `/m.replace` (`read_rev > target.history_read_ticket`),
            // preserve BOTH fresher cached `reactions` AND `thread_summary` while applying the
            // resolved edit body!
            let mut item_to_store = it.clone();
            if item_to_store.content != MessageContent::Redacted
                && event_read_rev_exceeds(&tx, &room_key, &event_key, target.history_read_ticket)?
                && let Some(cached_raw) = tx
                    .query_row(
                        "SELECT item_json FROM messages WHERE id = ?1 AND room_id = ?2",
                        params![event_key, room_key],
                        |r| r.get::<_, String>(0),
                    )
                    .optional()
                    .map_err(sql_err)?
                && let Ok(cached_item) = serde_json::from_str::<TimelineItem>(&cached_raw)
                && cached_item.content != MessageContent::Redacted
            {
                item_to_store.reactions = cached_item.reactions;
                item_to_store.thread_summary = cached_item.thread_summary;
            }
            let (stored, preview_cleared) =
                upsert_message_with_edit_on(&tx, &item_to_store, applied_edit_id)?;
            summary_updated |= preview_cleared;
            if let Some(clean) = stored {
                let _ = bump_event_write_rev_on(&tx, &room_key, &event_key)?;
                let room_json: Option<String> = tx
                    .query_row(
                        "SELECT summary_json FROM rooms WHERE id = ?1",
                        params![room_key],
                        |r| r.get(0),
                    )
                    .optional()
                    .map_err(sql_err)?;
                if let Some(raw_room) = room_json
                    && let Ok(mut room) = serde_json::from_str::<RoomSummary>(&raw_room)
                    && room.last_message_id == Some(clean.id)
                {
                    let next_preview = preview_for_timeline_item(&clean);
                    if room.last_message_preview != next_preview {
                        room.last_message_preview = next_preview;
                        let updated_json = serde_json::to_string(&room).map_err(ser_err)?;
                        tx.execute(
                            "UPDATE rooms SET summary_json = ?1, updated_at_ms = ?2 WHERE id = ?3",
                            params![updated_json, now_ms(), room_key],
                        )
                        .map_err(sql_err)?;
                        summary_updated = true;
                    }
                }
            }
        }
        tx.execute(
            "DELETE FROM room_pending_edit_refreshes WHERE room_id = ?1 AND event_id = ?2 AND dirty_rev <= ?3",
            params![room_key, event_key, target.dirty_rev],
        )
        .map_err(sql_err)?;
        tx.commit().map_err(sql_err)?;
        Ok(EditRefreshCommitOutcome::Committed { summary_updated })
    }

    /// Enqueues out-of-lock `/m.replace` edit refreshes for `room_id` ONLY when `room_id` is
    /// currently joined in `rooms` (used when inline foreground thread/history lookups fail or
    /// time out so pages still return immediately and converge in the background).
    pub fn enqueue_pending_edit_refreshes(
        &self,
        room_id: RoomId,
        event_ids: &[MessageId],
    ) -> DomainResult<()> {
        if event_ids.is_empty() {
            return Ok(());
        }
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = room_id.0.to_string();
        let joined: Option<i64> = tx
            .query_row(
                "SELECT 1 FROM rooms WHERE id = ?1",
                params![room_key],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?;
        if joined.is_none() {
            return Ok(());
        }
        for &eid in event_ids {
            enqueue_pending_edit_refresh_on(&tx, &room_key, eid)?;
        }
        tx.commit().map_err(sql_err)?;
        Ok(())
    }

    /// Captures `(membership_gen, current_event_write_seq, read_ticket)` atomically before
    /// issuing read-path HTTP calls (`fetch_room_history`, `fetch_thread_replies`).
    /// The strictly increasing `read_ticket` ensures out-of-order concurrent history reads
    /// cannot clobber newer reads without bumping `write_rev` (keeping reconciliation unaffected).
    pub fn snapshot_room_read_fence(&self, room_id: RoomId) -> DomainResult<RoomReadFence> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let membership_gen: Option<i64> = tx
            .query_row(
                "SELECT membership_gen FROM rooms WHERE id = ?1",
                params![room_id.0.to_string()],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?;
        let write_seq = current_event_write_seq(&tx)?;
        let read_ticket = allocate_history_read_ticket_on(&tx)?;
        tx.commit().map_err(sql_err)?;
        Ok(RoomReadFence {
            membership_gen,
            write_seq,
            read_ticket,
        })
    }

    /// Upserts a batch of timeline items and returns `(sanitized_items, room_preview_cleared)`
    /// so callers never return pre-redaction bodies and immediately emit `RoomsUpdated` when
    /// a history-first redaction cleared a room's cached preview.
    pub fn upsert_messages_batch(
        &self,
        items: &[TimelineItem],
    ) -> DomainResult<(Vec<TimelineItem>, bool)> {
        let Some(first) = items.first() else {
            return Ok((Vec::new(), false));
        };
        let empty_edits = HashMap::new();
        let empty_originals = HashMap::new();
        let empty_checked = HashSet::new();
        let outcome = self.upsert_messages_batch_fenced_inner(
            first.room_id,
            None,
            items,
            &empty_edits,
            &empty_originals,
            &empty_checked,
            &[],
            &[],
            &[],
            &[],
        )?;
        Ok((outcome.items, outcome.preview_cleared))
    }

    /// Fenced variant of [`LocalStore::upsert_messages_batch`] used by `fetch_room_history` and
    /// `fetch_thread_replies`:
    /// - Strictly enforces `fence.membership_gen`: if the room was absent when the read started
    ///   (`None`) OR departed/rejoined (`current_gen != Some(expected_gen)`), writes ZERO rows to
    ///   SQLite and returns tombstone-sanitized items in memory.
    /// - For any item in `failed_edit_targets`, checks the CURRENT SQLite row atomically: if a
    ///   non-tombstoned cached edited row still exists, leaves SQLite untouched (preserving its
    ///   exact `applied_edit_id`) and returns that cached row; if absent (cold load or scrubbed
    ///   by redaction), writes the unedited wire item without ever resurrecting deleted edit text.
    /// - Atomically rejects any item whose `applied_edit_ids` entry is already tombstoned in
    ///   `room_redacted_events`, reverting to its unedited original and enqueueing a fresh
    ///   background edit refresh instead of persisting deleted edit text.
    /// - Enforces BOTH `write_rev <= fence.write_seq` AND `read_rev <= fence.read_ticket`,
    ///   updating `read_rev` for every written item and bumping commit-time `fg_edit_commit_rev`
    ///   ONLY for items in `edit_checked_ids` (so unchecked unedited history reads never block
    ///   the authoritative edit worker, while fresher edit-checked foreground reads always beat
    ///   older worker commits).
    #[allow(clippy::too_many_arguments)]
    pub fn upsert_messages_batch_fenced(
        &self,
        room_id: RoomId,
        fence: RoomReadFence,
        items: &[TimelineItem],
        applied_edit_ids: &HashMap<MessageId, MessageId>,
        unedited_originals: &HashMap<MessageId, TimelineItem>,
        edit_checked_ids: &HashSet<MessageId>,
        failed_edit_targets: &[MessageId],
    ) -> DomainResult<FencedBatchOutcome> {
        self.upsert_messages_batch_fenced_inner(
            room_id,
            Some(fence),
            items,
            applied_edit_ids,
            unedited_originals,
            edit_checked_ids,
            failed_edit_targets,
            &[],
            &[],
            &[],
        )
    }

    /// Extended fenced upsert used by `fetch_room_history` to also persist observed
    /// `(relation_id, target_id, is_reaction)` links, mark known redacted `m.reaction` IDs
    /// (even when their parent link was stripped), and pre-apply explicit `m.room.redaction`
    /// targets from the `/messages` chunk atomically before cached fallbacks are evaluated.
    #[allow(clippy::too_many_arguments)]
    pub fn upsert_messages_batch_fenced_with_page_events(
        &self,
        room_id: RoomId,
        fence: RoomReadFence,
        items: &[TimelineItem],
        applied_edit_ids: &HashMap<MessageId, MessageId>,
        unedited_originals: &HashMap<MessageId, TimelineItem>,
        edit_checked_ids: &HashSet<MessageId>,
        failed_edit_targets: &[MessageId],
        page_relation_links: &[(MessageId, MessageId, bool)],
        redacted_reactions: &[MessageId],
        explicit_redactions: &[MessageId],
    ) -> DomainResult<FencedBatchOutcome> {
        self.upsert_messages_batch_fenced_inner(
            room_id,
            Some(fence),
            items,
            applied_edit_ids,
            unedited_originals,
            edit_checked_ids,
            failed_edit_targets,
            page_relation_links,
            redacted_reactions,
            explicit_redactions,
        )
    }

    #[allow(clippy::too_many_arguments)]
    fn upsert_messages_batch_fenced_inner(
        &self,
        room_id: RoomId,
        fence: Option<RoomReadFence>,
        items: &[TimelineItem],
        applied_edit_ids: &HashMap<MessageId, MessageId>,
        unedited_originals: &HashMap<MessageId, TimelineItem>,
        edit_checked_ids: &HashSet<MessageId>,
        failed_edit_targets: &[MessageId],
        page_relation_links: &[(MessageId, MessageId, bool)],
        redacted_reactions: &[MessageId],
        explicit_redactions: &[MessageId],
    ) -> DomainResult<FencedBatchOutcome> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = room_id.0.to_string();
        if let Some(f) = fence {
            match f.membership_gen {
                Some(expected_gen) => {
                    if !room_membership_gen_matches_on(&tx, &room_key, expected_gen)? {
                        return Ok(FencedBatchOutcome {
                            items: Vec::new(),
                            persisted_main_item_ids: Vec::new(),
                            preview_cleared: false,
                            generation_stale: true,
                        });
                    }
                }
                None => {
                    if items.is_empty() {
                        return Ok(FencedBatchOutcome {
                            items: Vec::new(),
                            persisted_main_item_ids: Vec::new(),
                            preview_cleared: false,
                            generation_stale: false,
                        });
                    }
                    let mut sanitized =
                        sanitize_slice_on(&tx, items, applied_edit_ids, unedited_originals, &[])?;
                    if !explicit_redactions.is_empty() {
                        let red_set: HashSet<MessageId> =
                            explicit_redactions.iter().copied().collect();
                        for it in &mut sanitized {
                            if red_set.contains(&it.id) {
                                it.content = MessageContent::Redacted;
                                it.is_edited = false;
                            } else if let Some(&edit_id) = applied_edit_ids.get(&it.id)
                                && red_set.contains(&edit_id)
                                && let Some(orig) = unedited_originals.get(&it.id)
                            {
                                *it = orig.clone();
                            }
                        }
                    }
                    hydrate_timeline_items_on(&tx, &mut sanitized)?;
                    return Ok(FencedBatchOutcome {
                        items: sanitized,
                        persisted_main_item_ids: Vec::new(),
                        preview_cleared: false,
                        generation_stale: false,
                    });
                }
            }
        }
        if items.is_empty()
            && failed_edit_targets.is_empty()
            && page_relation_links.is_empty()
            && redacted_reactions.is_empty()
            && explicit_redactions.is_empty()
        {
            return Ok(FencedBatchOutcome {
                items: Vec::new(),
                persisted_main_item_ids: Vec::new(),
                preview_cleared: false,
                generation_stale: false,
            });
        }
        for &(rel_id, target_id, is_reaction) in page_relation_links {
            tx.execute(
                r#"
                INSERT INTO room_relation_targets (room_id, relation_event_id, target_event_id, is_reaction)
                VALUES (?1, ?2, ?3, ?4)
                ON CONFLICT(room_id, relation_event_id) DO UPDATE SET
                    target_event_id = excluded.target_event_id,
                    is_reaction = MAX(room_relation_targets.is_reaction, excluded.is_reaction)
                "#,
                params![
                    room_key,
                    rel_id.0.to_string(),
                    target_id.0.to_string(),
                    i64::from(is_reaction),
                ],
            )
            .map_err(sql_err)?;
        }
        let page_item_ids: HashSet<MessageId> = items.iter().map(|it| it.id).collect();
        let mut rxn_mutated_ids: HashSet<MessageId> = mark_redacted_reactions_on(
            &tx,
            &room_key,
            redacted_reactions,
            Some(&page_item_ids),
            None,
            true,
        )?
        .into_iter()
        .collect();
        let failed_set: HashSet<MessageId> = failed_edit_targets.iter().copied().collect();
        let mut sanitized = Vec::with_capacity(items.len());
        let mut persisted_main_item_ids = Vec::with_capacity(items.len());
        let (mut preview_cleared, prepass_rxn_mutated) = preapply_wire_redactions_on(
            &tx,
            &room_key,
            items,
            explicit_redactions,
            true,
            Some(&page_item_ids),
            None,
            true,
            now_ms(),
        )?;
        rxn_mutated_ids.extend(prepass_rxn_mutated);
        let mut bumped_rxn_ids: HashSet<MessageId> = HashSet::new();
        let mut touched_rooms: HashSet<RoomId> = HashSet::new();
        for item in items {
            let item_room_key = item.room_id.0.to_string();
            let event_key = item.id.0.to_string();
            let applied_edit_id = applied_edit_ids.get(&item.id).copied();
            if let Some(edit_id) = applied_edit_id
                && is_event_redacted_on(&tx, &item_room_key, &edit_id.0.to_string())?
            {
                // Stale in-flight edit body whose edit event was tombstoned: NEVER persist or
                // return the redacted edit text; queue an authoritative background refresh.
                enqueue_pending_edit_refresh_on(&tx, &item_room_key, item.id)?;
                if let Some(orig) = unedited_originals.get(&item.id) {
                    let mut fallback = orig.clone();
                    if fallback.content != MessageContent::Redacted
                        && is_event_redacted_on(&tx, &item_room_key, &event_key)?
                    {
                        fallback.content = MessageContent::Redacted;
                    }
                    sanitized.push(fallback);
                }
                continue;
            }
            if item.content != MessageContent::Redacted
                && let Some(f) = fence
                && event_read_or_write_rev_exceeds(
                    &tx,
                    &item_room_key,
                    &event_key,
                    f.write_seq,
                    f.read_ticket,
                )?
            {
                if let Some(fresh) = load_safe_cached_message_on(&tx, &item_room_key, &event_key)? {
                    sanitized.push(fresh);
                } else {
                    let mut fallback = item.clone();
                    if fallback.content != MessageContent::Redacted
                        && is_event_redacted_on(&tx, &item_room_key, &event_key)?
                    {
                        fallback.content = MessageContent::Redacted;
                        fallback.is_edited = false;
                    } else if fallback.is_edited && applied_edit_id.is_none() {
                        fallback.content = MessageContent::Text(MessageBody {
                            plain: String::new(),
                            html: None,
                            mentions: Default::default(),
                        });
                        fallback.is_edited = false;
                    }
                    sanitized.push(fallback);
                }
                continue;
            }
            if failed_set.contains(&item.id) && item.content != MessageContent::Redacted {
                // Inline `/m.replace` failed or timed out on a fresh read: if SQLite STILL holds
                // a live non-tombstoned edited row with a verified `applied_edit_id`, preserve its
                // edit body AND exact `applied_edit_id` while applying the fresh server `reactions`
                // and `thread_summary` independently of edit-body resolution!
                if let Some((mut fresh, existing_edit_id)) =
                    load_live_cached_edited_with_id_on(&tx, &item_room_key, &event_key)?
                {
                    fresh.reactions = item.reactions.clone();
                    fresh.thread_summary = item.thread_summary.clone();
                    let (stored, cleared) =
                        upsert_message_with_edit_on(&tx, &fresh, Some(existing_edit_id))?;
                    if stored.is_some()
                        && let Some(f) = fence
                    {
                        record_event_read_ticket_on(
                            &tx,
                            &item_room_key,
                            &event_key,
                            f.read_ticket,
                        )?;
                        if rxn_mutated_ids.contains(&item.id) {
                            let _ = bump_event_write_rev_on(&tx, &item_room_key, &event_key)?;
                            bumped_rxn_ids.insert(item.id);
                        }
                    }
                    touched_rooms.insert(item.room_id);
                    if let Some(clean) = stored {
                        if clean.thread_root_id.is_none() {
                            persisted_main_item_ids.push(clean.id);
                        }
                        sanitized.push(clean);
                    }
                    preview_cleared |= cleared;
                    continue;
                }
            }
            let (stored, cleared) = upsert_message_with_edit_on(&tx, item, applied_edit_id)?;
            if stored.is_some()
                && let Some(f) = fence
            {
                record_event_read_ticket_on(&tx, &item_room_key, &event_key, f.read_ticket)?;
                if edit_checked_ids.contains(&item.id) {
                    let _ = bump_fg_edit_commit_rev_on(&tx, &item_room_key, &event_key)?;
                }
                if rxn_mutated_ids.contains(&item.id) {
                    let _ = bump_event_write_rev_on(&tx, &item_room_key, &event_key)?;
                    bumped_rxn_ids.insert(item.id);
                }
            }
            touched_rooms.insert(item.room_id);
            if let Some(clean) = stored {
                if clean.thread_root_id.is_none() {
                    persisted_main_item_ids.push(clean.id);
                }
                sanitized.push(clean);
            }
            preview_cleared |= cleared;
        }
        // Guarantee every same-page parent whose cached reaction was cleaned by the pre-pass
        // advances `write_rev` even when the main loop returned early (e.g. failed `/m.replace`
        // fallback preserving a verified cached edit or stale-read short-circuit).
        for mid in rxn_mutated_ids {
            if !bumped_rxn_ids.contains(&mid) && page_item_ids.contains(&mid) {
                let _ = bump_event_write_rev_on(&tx, &room_key, &mid.0.to_string())?;
            }
        }
        for &failed_id in failed_edit_targets {
            enqueue_pending_edit_refresh_on(&tx, &room_key, failed_id)?;
        }
        for rid in touched_rooms {
            preview_cleared |= resolve_pending_receipts_on(&tx, rid)?;
            preview_cleared |= refresh_room_preview_from_latest_sent_on(&tx, rid)?;
        }
        hydrate_timeline_items_on(&tx, &mut sanitized)?;
        tx.commit().map_err(sql_err)?;
        Ok(FencedBatchOutcome {
            items: sanitized,
            persisted_main_item_ids,
            preview_cleared,
            generation_stale: false,
        })
    }

    /// Captures `(membership_gen, write_seq, fg_edit_commit_seq)` atomically BEFORE issuing a
    /// foreground `edit_message` HTTP request so a delayed acknowledgment can verify neither a
    /// leave/rejoin cycle (`membership_gen`), a reconciliation write (`write_rev`), nor a
    /// history/thread verified edit (`fg_edit_commit_rev`) superseded the target row in flight.
    pub fn snapshot_local_edit_fence(&self, room_id: RoomId) -> DomainResult<LocalEditFence> {
        let conn = self.lock()?;
        let membership_gen: Option<i64> = conn
            .query_row(
                "SELECT membership_gen FROM rooms WHERE id = ?1",
                params![room_id.0.to_string()],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?;
        let write_seq = current_event_write_seq(&conn)?;
        let fg_edit_commit_seq = current_fg_edit_commit_seq(&conn)?;
        Ok(LocalEditFence {
            membership_gen,
            write_seq,
            fg_edit_commit_seq,
        })
    }

    /// Atomically records `(room_id, edit_id, target)` AND updates the cached target message row
    /// (plus `rooms.last_message_preview` when `target` is the room's latest message) right after
    /// `edit_text_with_txn` succeeds, provided `membership_gen` still matches (no leave/rejoin
    /// wiped per-room revision rows), no newer write (`write_rev`) or verified foreground edit
    /// read (`fg_edit_commit_rev`) touched `target` since `baseline_fence`, and neither `target`
    /// nor `edit_id` is tombstoned.
    ///
    /// When `membership_gen` no longer matches, returns [`LocalEditOutcome::Ignored`] BEFORE
    /// writing either `room_relation_targets` or `messages`. When a concurrent write or
    /// history-verified edit already bumped either revision past `baseline_fence`, returns
    /// [`LocalEditOutcome::DeferredToReconcile`] and queues an authoritative
    /// `/relations/.../m.replace` refresh instead of risking overwriting a newer edit.
    pub fn apply_local_edit(
        &self,
        room_id: RoomId,
        target: MessageId,
        edit_id: MessageId,
        new_body: &MessageBody,
        baseline_fence: LocalEditFence,
    ) -> DomainResult<LocalEditOutcome> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = room_id.0.to_string();
        let target_key = target.0.to_string();
        let edit_key = edit_id.0.to_string();

        let gen_valid = match baseline_fence.membership_gen {
            Some(expected_gen) => room_membership_gen_matches_on(&tx, &room_key, expected_gen)?,
            None => false,
        };
        if !gen_valid {
            return Ok(LocalEditOutcome::Ignored);
        }

        tx.execute(
            r#"
            INSERT INTO room_relation_targets (room_id, relation_event_id, target_event_id, is_reaction)
            VALUES (?1, ?2, ?3, 0)
            ON CONFLICT(room_id, relation_event_id) DO UPDATE SET
                target_event_id = excluded.target_event_id
            "#,
            params![room_key, edit_key, target_key],
        )
        .map_err(sql_err)?;

        if is_event_redacted_on(&tx, &room_key, &target_key)?
            || is_event_redacted_on(&tx, &room_key, &edit_key)?
        {
            tx.commit().map_err(sql_err)?;
            return Ok(LocalEditOutcome::Ignored);
        }

        if event_worker_write_rev_exceeds(
            &tx,
            &room_key,
            &target_key,
            baseline_fence.write_seq,
            baseline_fence.fg_edit_commit_seq,
        )? {
            enqueue_pending_edit_refresh_on(&tx, &room_key, target)?;
            tx.commit().map_err(sql_err)?;
            return Ok(LocalEditOutcome::DeferredToReconcile);
        }

        let existing_raw: Option<String> = tx
            .query_row(
                "SELECT item_json FROM messages WHERE room_id = ?1 AND id = ?2",
                params![room_key, target_key],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?;

        let Some(raw) = existing_raw else {
            tx.commit().map_err(sql_err)?;
            return Ok(LocalEditOutcome::Ignored);
        };

        let mut item: TimelineItem = serde_json::from_str(&raw).map_err(ser_err)?;
        if item.content == MessageContent::Redacted {
            tx.commit().map_err(sql_err)?;
            return Ok(LocalEditOutcome::Ignored);
        }

        item.content = MessageContent::Text(new_body.clone());
        item.is_edited = true;
        let updated_json = serde_json::to_string(&item).map_err(ser_err)?;
        tx.execute(
            "UPDATE messages SET item_json = ?1, applied_edit_id = ?2, edit_body_suppressed = 0 WHERE room_id = ?3 AND id = ?4",
            params![updated_json, edit_key, room_key, target_key],
        )
        .map_err(sql_err)?;
        let _ = bump_event_write_rev_on(&tx, &room_key, &target_key)?;
        let _ = bump_fg_edit_commit_rev_on(&tx, &room_key, &target_key)?;

        let mut summary_updated = false;
        let room_raw: Option<String> = tx
            .query_row(
                "SELECT summary_json FROM rooms WHERE id = ?1",
                params![room_key],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?;
        if let Some(rjson) = room_raw
            && let Ok(mut room) = serde_json::from_str::<RoomSummary>(&rjson)
            && room.last_message_id == Some(target)
        {
            room.last_message_preview =
                format_preview_text(&new_body.plain, new_body.html.as_deref());
            let updated_room_json = serde_json::to_string(&room).map_err(ser_err)?;
            tx.execute(
                "UPDATE rooms SET summary_json = ?1, updated_at_ms = ?2 WHERE id = ?3",
                params![updated_room_json, now_ms(), room_key],
            )
            .map_err(sql_err)?;
            summary_updated = true;
        }

        tx.commit().map_err(sql_err)?;
        Ok(LocalEditOutcome::Applied { summary_updated })
    }

    // ---- Actor Profile Cache & Sender Hydration ----

    /// Authoritatively upserts Matrix actor profiles (e.g. from Sliding Sync `heroes`,
    /// `m.room.member`, `joined_members`, user directory search, or `/profile/{userId}`).
    /// Returns `Ok(true)` if at least one stored `(display_name, avatar_mxc)` changed.
    pub fn upsert_actor_profiles(&self, profiles: &[ObservedActorProfile]) -> DomainResult<bool> {
        if profiles.is_empty() {
            return Ok(false);
        }
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let now = now_ms();
        let mut changed = false;
        for profile in profiles {
            let key = profile.actor_id.0.to_string();
            let norm_name = profile
                .display_name
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty());
            let norm_mxc = profile
                .avatar_mxc
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty());
            let existing: Option<(Option<String>, Option<String>)> = tx
                .query_row(
                    "SELECT display_name, avatar_mxc FROM actor_profiles WHERE actor_id = ?1",
                    params![key],
                    |r| Ok((r.get(0)?, r.get(1)?)),
                )
                .optional()
                .map_err(sql_err)?;
            let differs = match existing {
                Some((old_name, old_mxc)) => {
                    old_name.as_deref() != norm_name || old_mxc.as_deref() != norm_mxc
                }
                None => true,
            };
            if differs {
                tx.execute(
                    r#"
                    INSERT INTO actor_profiles (actor_id, display_name, avatar_mxc, updated_at_ms)
                    VALUES (?1, ?2, ?3, ?4)
                    ON CONFLICT(actor_id) DO UPDATE SET
                        display_name = excluded.display_name,
                        avatar_mxc = excluded.avatar_mxc,
                        updated_at_ms = excluded.updated_at_ms
                    "#,
                    params![key, norm_name, norm_mxc, now],
                )
                .map_err(sql_err)?;
                changed = true;
            }
        }
        tx.commit().map_err(sql_err)?;
        Ok(changed)
    }

    /// Updates a cached actor's `display_name` while preserving any existing Matrix `avatar_mxc`
    /// (used after GraphQL profile reads/updates which do not carry Matrix avatar locators).
    pub fn upsert_actor_display_name(
        &self,
        actor_id: ActorId,
        display_name: Option<&str>,
    ) -> DomainResult<bool> {
        let norm_name = display_name.map(str::trim).filter(|s| !s.is_empty());
        let Some(name) = norm_name else {
            return Ok(false);
        };
        let conn = self.lock()?;
        let key = actor_id.0.to_string();
        let existing: Option<Option<String>> = conn
            .query_row(
                "SELECT display_name FROM actor_profiles WHERE actor_id = ?1",
                params![key],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?;
        if matches!(existing.as_ref().and_then(|o| o.as_deref()), Some(prev) if prev == name) {
            return Ok(false);
        }
        conn.execute(
            r#"
            INSERT INTO actor_profiles (actor_id, display_name, avatar_mxc, updated_at_ms)
            VALUES (?1, ?2, NULL, ?3)
            ON CONFLICT(actor_id) DO UPDATE SET
                display_name = excluded.display_name,
                updated_at_ms = excluded.updated_at_ms
            "#,
            params![key, name, now_ms()],
        )
        .map_err(sql_err)?;
        Ok(true)
    }

    /// Persists an actor's GraphQL `actor_kind` (e.g. `"virtual_contributor"`, `"user"`,
    /// `"organization"`, `"generic"`) while preserving cached `display_name` and `avatar_mxc`.
    /// Returns `Ok(true)` if the stored `actor_kind` changed.
    pub fn upsert_actor_kind(&self, actor_id: ActorId, actor_kind: &str) -> DomainResult<bool> {
        let norm = actor_kind.trim();
        if norm.is_empty() {
            return Ok(false);
        }
        let conn = self.lock()?;
        let key = actor_id.0.to_string();
        let existing: Option<Option<String>> = conn
            .query_row(
                "SELECT actor_kind FROM actor_profiles WHERE actor_id = ?1",
                params![key],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?;
        if matches!(existing.as_ref().and_then(|o| o.as_deref()), Some(prev) if prev == norm) {
            return Ok(false);
        }
        conn.execute(
            r#"
            INSERT INTO actor_profiles (actor_id, display_name, avatar_mxc, actor_kind, updated_at_ms)
            VALUES (?1, NULL, NULL, ?2, ?3)
            ON CONFLICT(actor_id) DO UPDATE SET
                actor_kind = excluded.actor_kind,
                updated_at_ms = excluded.updated_at_ms
            "#,
            params![key, norm, now_ms()],
        )
        .map_err(sql_err)?;
        Ok(true)
    }

    /// Persists a batch of GraphQL `actor_kind` strings in a single SQLite transaction
    /// while preserving cached `display_name` and `avatar_mxc`. Returns `Ok(true)` iff
    /// at least one actor's stored `actor_kind` changed.
    pub fn upsert_actor_kinds(&self, kinds: &HashMap<ActorId, String>) -> DomainResult<bool> {
        if kinds.is_empty() {
            return Ok(false);
        }
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let now = now_ms();
        let mut changed = false;
        for (&actor_id, raw_kind) in kinds {
            let norm = raw_kind.trim();
            if norm.is_empty() {
                continue;
            }
            let key = actor_id.0.to_string();
            let existing: Option<Option<String>> = tx
                .query_row(
                    "SELECT actor_kind FROM actor_profiles WHERE actor_id = ?1",
                    params![key],
                    |r| r.get(0),
                )
                .optional()
                .map_err(sql_err)?;
            if matches!(existing.as_ref().and_then(|o| o.as_deref()), Some(prev) if prev == norm) {
                continue;
            }
            tx.execute(
                r#"
                INSERT INTO actor_profiles (actor_id, display_name, avatar_mxc, actor_kind, updated_at_ms)
                VALUES (?1, NULL, NULL, ?2, ?3)
                ON CONFLICT(actor_id) DO UPDATE SET
                    actor_kind = excluded.actor_kind,
                    updated_at_ms = excluded.updated_at_ms
                "#,
                params![key, norm, now],
            )
            .map_err(sql_err)?;
            changed = true;
        }
        tx.commit().map_err(sql_err)?;
        Ok(changed)
    }

    /// Returns cached non-NULL GraphQL `actor_kind` values for the requested `actor_ids`.
    pub fn get_actor_kinds(&self, actor_ids: &[ActorId]) -> DomainResult<HashMap<ActorId, String>> {
        if actor_ids.is_empty() {
            return Ok(HashMap::new());
        }
        let conn = self.lock_read()?;
        load_actor_kinds_for_ids_on(&conn, actor_ids)
    }

    /// Returns the cached GraphQL `actor_kind` for `actor_id`, if already resolved.
    pub fn actor_kind(&self, actor_id: ActorId) -> DomainResult<Option<String>> {
        let conn = self.lock()?;
        let row: Option<Option<String>> = conn
            .query_row(
                "SELECT actor_kind FROM actor_profiles WHERE actor_id = ?1",
                params![actor_id.0.to_string()],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?;
        Ok(row.flatten())
    }

    pub fn get_actor_profiles(
        &self,
        actor_ids: &[ActorId],
    ) -> DomainResult<HashMap<ActorId, ObservedActorProfile>> {
        if actor_ids.is_empty() {
            return Ok(HashMap::new());
        }
        let conn = self.lock()?;
        load_actor_profiles_on(&conn, actor_ids)
    }

    pub fn hydrate_timeline_items(&self, items: &mut [TimelineItem]) -> DomainResult<()> {
        if items.is_empty() {
            return Ok(());
        }
        let conn = self.lock()?;
        hydrate_timeline_items_on(&conn, items)
    }

    /// Applies persisted event-level redaction tombstones (for both parent events and any
    /// `applied_edit_ids`, reverting tombstoned edits to `unedited_originals`) and preserves
    /// verified live cached edits for any `failed_edit_targets` without mutating SQLite (used
    /// for read-only views like `fetch_room_threads`).
    pub fn sanitize_timeline_items_with_edits(
        &self,
        items: &[TimelineItem],
        applied_edit_ids: &HashMap<MessageId, MessageId>,
        unedited_originals: &HashMap<MessageId, TimelineItem>,
        failed_edit_targets: &[MessageId],
    ) -> DomainResult<Vec<TimelineItem>> {
        if items.is_empty() {
            return Ok(Vec::new());
        }
        let conn = self.lock()?;
        let mut sanitized = sanitize_slice_on(
            &conn,
            items,
            applied_edit_ids,
            unedited_originals,
            failed_edit_targets,
        )?;
        hydrate_timeline_items_on(&conn, &mut sanitized)?;
        Ok(sanitized)
    }

    /// Applies persisted event-level redaction tombstones to a slice of timeline items
    /// without mutating the `messages` table.
    pub fn sanitize_timeline_items(
        &self,
        items: &[TimelineItem],
    ) -> DomainResult<Vec<TimelineItem>> {
        self.sanitize_timeline_items_with_edits(items, &HashMap::new(), &HashMap::new(), &[])
    }

    pub fn delete_message(&self, message_id: MessageId) -> DomainResult<()> {
        let conn = self.lock()?;
        conn.execute(
            "DELETE FROM messages WHERE id = ?1",
            params![message_id.0.to_string()],
        )
        .map_err(sql_err)?;
        Ok(())
    }

    /// Returns newest-window main timeline messages in ascending chronological order.
    /// Uses a single deferred read transaction on the lock-free WAL read connection + partial
    /// main-timeline index so timeline rows, reactions, replies, and profiles share one snapshot.
    pub fn list_timeline(
        &self,
        room_id: RoomId,
        before_ts_ms: Option<i64>,
        limit: usize,
    ) -> DomainResult<Vec<TimelineItem>> {
        let mut conn = self.lock_read()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let mut items: Vec<TimelineItem> = {
            let mut stmt = tx
                .prepare_cached(
                    r#"
                    SELECT item_json, server_ts_observed FROM messages
                    WHERE room_id = ?1
                      AND thread_root_id IS NULL
                      AND (?2 IS NULL OR timestamp_ms < ?2)
                    ORDER BY timestamp_ms DESC
                    LIMIT ?3
                    "#,
                )
                .map_err(sql_err)?;

            stmt.query_map(
                params![room_id.0.to_string(), before_ts_ms, limit as i64],
                |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?)),
            )
            .map_err(sql_err)?
            .map(|res| {
                let (raw, observed) = res.map_err(sql_err)?;
                let mut item: TimelineItem = serde_json::from_str(&raw).map_err(ser_err)?;
                item.server_ts_observed = observed != 0;
                Ok(item)
            })
            .collect::<DomainResult<Vec<_>>>()?
        };

        items.reverse();
        hydrate_timeline_items_on(&tx, &mut items)?;
        let _ = tx.finish();
        Ok(items)
    }

    /// Direct O(1) lookup of a cached message (top-level or thread reply) by `(room_id, message_id)`.
    pub fn is_event_redacted(&self, room_id: RoomId, event_id: MessageId) -> DomainResult<bool> {
        let conn = self.lock_read()?;
        is_event_redacted_on(&conn, &room_id.0.to_string(), &event_id.0.to_string())
    }

    pub fn get_message(
        &self,
        room_id: RoomId,
        message_id: MessageId,
    ) -> DomainResult<Option<TimelineItem>> {
        let mut conn = self.lock_read()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let raw: Option<(String, i64)> = {
            let mut stmt = tx
                .prepare_cached(
                    "SELECT item_json, server_ts_observed FROM messages WHERE room_id = ?1 AND id = ?2",
                )
                .map_err(sql_err)?;
            stmt.query_row(
                params![room_id.0.to_string(), message_id.0.to_string()],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()
            .map_err(sql_err)?
        };
        let mut item = raw
            .map(|(s, observed)| -> DomainResult<TimelineItem> {
                let mut it: TimelineItem = serde_json::from_str(&s).map_err(ser_err)?;
                it.server_ts_observed = observed != 0;
                Ok(it)
            })
            .transpose()?;
        if let Some(ref mut it) = item {
            hydrate_timeline_items_on(&tx, std::slice::from_mut(it))?;
        }
        let _ = tx.finish();
        Ok(item)
    }

    /// Returns replies in a thread ordered oldest-to-newest.
    pub fn list_thread(
        &self,
        room_id: RoomId,
        thread_root_id: MessageId,
        limit: usize,
    ) -> DomainResult<Vec<TimelineItem>> {
        let mut conn = self.lock_read()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let mut items: Vec<TimelineItem> = {
            let mut stmt = tx
                .prepare_cached(
                    r#"
                    SELECT item_json, server_ts_observed FROM messages
                    WHERE room_id = ?1 AND thread_root_id = ?2
                    ORDER BY timestamp_ms ASC
                    LIMIT ?3
                    "#,
                )
                .map_err(sql_err)?;

            stmt.query_map(
                params![
                    room_id.0.to_string(),
                    thread_root_id.0.to_string(),
                    limit as i64
                ],
                |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?)),
            )
            .map_err(sql_err)?
            .map(|res| {
                let (raw, observed) = res.map_err(sql_err)?;
                let mut item: TimelineItem = serde_json::from_str(&raw).map_err(ser_err)?;
                item.server_ts_observed = observed != 0;
                Ok(item)
            })
            .collect::<DomainResult<Vec<_>>>()?
        };
        hydrate_timeline_items_on(&tx, &mut items)?;
        let _ = tx.finish();
        Ok(items)
    }

    // ---- Room Shared Media / Files / Links Index (Slice 5) ----

    /// Counts cached shared Media (images/videos), Files (files/audio), and external Links in a
    /// room using the lock-free WAL read connection inside a single deferred read transaction.
    /// Uses SQL-side `LIKE` prefiltering so plain-text messages without URLs skip JSON decoding.
    pub fn room_shared_content_counts(&self, room_id: RoomId) -> DomainResult<SharedContentCounts> {
        let mut conn = self.lock_read()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let mut counts = SharedContentCounts::default();
        {
            let mut stmt = tx
                .prepare_cached(
                    "SELECT item_json FROM messages \
                     WHERE room_id = ?1 \
                       AND (item_json LIKE '%\"Image\"%' \
                            OR item_json LIKE '%\"Video\"%' \
                            OR item_json LIKE '%\"File\"%' \
                            OR item_json LIKE '%\"Audio\"%' \
                            OR item_json LIKE '%http%') \
                     ORDER BY timestamp_ms DESC",
                )
                .map_err(sql_err)?;
            let rows = stmt
                .query_map(params![room_id.0.to_string()], |r| r.get::<_, String>(0))
                .map_err(sql_err)?;
            for row in rows {
                let raw = row.map_err(sql_err)?;
                let Ok(item) = serde_json::from_str::<TimelineItem>(&raw) else {
                    continue;
                };
                match &item.content {
                    MessageContent::Image { caption, .. }
                    | MessageContent::Video { caption, .. } => {
                        counts.media_count = counts.media_count.saturating_add(1);
                        if let Some(c) = caption {
                            counts.links_count = counts
                                .links_count
                                .saturating_add(extract_shared_links(c).len() as u32);
                        }
                    }
                    MessageContent::File { caption, .. }
                    | MessageContent::Audio { caption, .. } => {
                        counts.files_count = counts.files_count.saturating_add(1);
                        if let Some(c) = caption {
                            counts.links_count = counts
                                .links_count
                                .saturating_add(extract_shared_links(c).len() as u32);
                        }
                    }
                    MessageContent::Text(body) => {
                        counts.links_count = counts
                            .links_count
                            .saturating_add(extract_shared_links(body).len() as u32);
                    }
                    MessageContent::Call(_) | MessageContent::Redacted => {}
                }
            }
        }
        let _ = tx.finish();
        Ok(counts)
    }

    /// Returns newest-first paged shared Media, Files, or Links for a room using the lock-free
    /// WAL read connection inside a single deferred read transaction.
    ///
    /// Boundary-safe pagination: once `limit` items have been collected, finishes emitting all
    /// remaining items sharing the exact same `timestamp_ms` as the boundary item (including all
    /// remaining links in the same message and any sibling same-timestamp messages), so the next
    /// page's strict `timestamp_ms < last.timestamp_ms` cursor never drops items across pages.
    pub fn list_room_shared_content(
        &self,
        room_id: RoomId,
        kind: SharedContentKind,
        before_ts_ms: Option<i64>,
        limit: usize,
    ) -> DomainResult<Vec<SharedContentItem>> {
        if limit == 0 {
            return Ok(Vec::new());
        }
        let mut conn = self.lock_read()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let mut results: Vec<SharedContentItem> = Vec::with_capacity(limit.min(64));
        let mut sender_ids: Vec<ActorId> = Vec::new();
        let sql = match kind {
            SharedContentKind::Media => {
                "SELECT item_json FROM messages \
                 WHERE room_id = ?1 AND (?2 IS NULL OR timestamp_ms < ?2) \
                   AND (item_json LIKE '%\"Image\"%' OR item_json LIKE '%\"Video\"%') \
                 ORDER BY timestamp_ms DESC, id DESC"
            }
            SharedContentKind::Files => {
                "SELECT item_json FROM messages \
                 WHERE room_id = ?1 AND (?2 IS NULL OR timestamp_ms < ?2) \
                   AND (item_json LIKE '%\"File\"%' OR item_json LIKE '%\"Audio\"%') \
                 ORDER BY timestamp_ms DESC, id DESC"
            }
            SharedContentKind::Links => {
                "SELECT item_json FROM messages \
                 WHERE room_id = ?1 AND (?2 IS NULL OR timestamp_ms < ?2) \
                   AND item_json LIKE '%http%' \
                 ORDER BY timestamp_ms DESC, id DESC"
            }
        };
        {
            let mut stmt = tx.prepare_cached(sql).map_err(sql_err)?;
            let rows = stmt
                .query_map(params![room_id.0.to_string(), before_ts_ms], |r| {
                    r.get::<_, String>(0)
                })
                .map_err(sql_err)?;
            let mut boundary_ts_ms: Option<i64> = None;
            for row in rows {
                let raw = row.map_err(sql_err)?;
                let Ok(item) = serde_json::from_str::<TimelineItem>(&raw) else {
                    continue;
                };
                if let Some(boundary_ts) = boundary_ts_ms
                    && item.timestamp_ms < boundary_ts
                {
                    break;
                }
                match (kind, &item.content) {
                    (SharedContentKind::Media, MessageContent::Image { caption, media }) => {
                        sender_ids.push(item.sender_id);
                        results.push(SharedContentItem {
                            message_id: item.id,
                            room_id: item.room_id,
                            sender_id: item.sender_id,
                            sender_name: item.sender_name,
                            timestamp_ms: item.timestamp_ms,
                            kind: SharedContentKind::Media,
                            media_kind: MediaKind::Image,
                            mxc_uri: Some(media.mxc_uri.clone()),
                            mime_type: media.mime_type.clone(),
                            filename: media.filename.clone(),
                            width: media.width,
                            height: media.height,
                            size_bytes: media.size_bytes,
                            duration_ms: None,
                            is_voice_note: false,
                            url: None,
                            url_domain: None,
                            text_snippet: caption.as_ref().map(|c| c.plain.clone()),
                        });
                    }
                    (SharedContentKind::Media, MessageContent::Video { caption, media }) => {
                        sender_ids.push(item.sender_id);
                        results.push(SharedContentItem {
                            message_id: item.id,
                            room_id: item.room_id,
                            sender_id: item.sender_id,
                            sender_name: item.sender_name,
                            timestamp_ms: item.timestamp_ms,
                            kind: SharedContentKind::Media,
                            media_kind: MediaKind::Video,
                            mxc_uri: Some(media.mxc_uri.clone()),
                            mime_type: media.mime_type.clone(),
                            filename: media.filename.clone(),
                            width: media.width,
                            height: media.height,
                            size_bytes: media.size_bytes,
                            duration_ms: media.duration_ms,
                            is_voice_note: false,
                            url: None,
                            url_domain: None,
                            text_snippet: caption.as_ref().map(|c| c.plain.clone()),
                        });
                    }
                    (SharedContentKind::Files, MessageContent::File { caption, media }) => {
                        sender_ids.push(item.sender_id);
                        results.push(SharedContentItem {
                            message_id: item.id,
                            room_id: item.room_id,
                            sender_id: item.sender_id,
                            sender_name: item.sender_name,
                            timestamp_ms: item.timestamp_ms,
                            kind: SharedContentKind::Files,
                            media_kind: MediaKind::File,
                            mxc_uri: Some(media.mxc_uri.clone()),
                            mime_type: media.mime_type.clone(),
                            filename: media.filename.clone(),
                            width: None,
                            height: None,
                            size_bytes: media.size_bytes,
                            duration_ms: None,
                            is_voice_note: false,
                            url: None,
                            url_domain: None,
                            text_snippet: caption.as_ref().map(|c| c.plain.clone()),
                        });
                    }
                    (
                        SharedContentKind::Files,
                        MessageContent::Audio {
                            caption,
                            media,
                            is_voice_note,
                        },
                    ) => {
                        sender_ids.push(item.sender_id);
                        results.push(SharedContentItem {
                            message_id: item.id,
                            room_id: item.room_id,
                            sender_id: item.sender_id,
                            sender_name: item.sender_name,
                            timestamp_ms: item.timestamp_ms,
                            kind: SharedContentKind::Files,
                            media_kind: if *is_voice_note {
                                MediaKind::VoiceNote
                            } else {
                                MediaKind::Audio
                            },
                            mxc_uri: Some(media.mxc_uri.clone()),
                            mime_type: media.mime_type.clone(),
                            filename: media.filename.clone(),
                            width: None,
                            height: None,
                            size_bytes: media.size_bytes,
                            duration_ms: media.duration_ms,
                            is_voice_note: *is_voice_note,
                            url: None,
                            url_domain: None,
                            text_snippet: caption.as_ref().map(|c| c.plain.clone()),
                        });
                    }
                    (SharedContentKind::Links, content) => {
                        let maybe_body = match content {
                            MessageContent::Text(b) => Some(b),
                            MessageContent::Image { caption, .. }
                            | MessageContent::Video { caption, .. }
                            | MessageContent::File { caption, .. }
                            | MessageContent::Audio { caption, .. } => caption.as_ref(),
                            MessageContent::Call(_) | MessageContent::Redacted => None,
                        };
                        if let Some(body) = maybe_body {
                            // Emit ALL links from this message so pagination on `timestamp_ms`
                            // never truncates mid-message and drops trailing links.
                            for (url, domain) in extract_shared_links(body) {
                                sender_ids.push(item.sender_id);
                                results.push(SharedContentItem {
                                    message_id: item.id,
                                    room_id: item.room_id,
                                    sender_id: item.sender_id,
                                    sender_name: item.sender_name.clone(),
                                    timestamp_ms: item.timestamp_ms,
                                    kind: SharedContentKind::Links,
                                    media_kind: MediaKind::None,
                                    mxc_uri: None,
                                    mime_type: None,
                                    filename: None,
                                    width: None,
                                    height: None,
                                    size_bytes: None,
                                    duration_ms: None,
                                    is_voice_note: false,
                                    url: Some(url),
                                    url_domain: Some(domain),
                                    text_snippet: format_preview_text(
                                        &body.plain,
                                        body.html.as_deref(),
                                    ),
                                });
                            }
                        }
                    }
                    _ => {}
                }
                if boundary_ts_ms.is_none() && results.len() >= limit {
                    boundary_ts_ms = results.last().map(|r| r.timestamp_ms);
                }
            }
        }
        let profiles = load_actor_profiles_on(&tx, &sender_ids)?;
        for entry in &mut results {
            if let Some(name) = profiles
                .get(&entry.sender_id)
                .and_then(|p| p.display_name.clone())
            {
                entry.sender_name = Some(name);
            }
        }
        let _ = tx.finish();
        Ok(results)
    }

    // ---- Drafts ----

    /// Saves or clears a room draft, returning `Ok(true)` only when stored draft state actually
    /// changed so callers skip redundant SQLite writes and `RoomsUpdated` broadcasts on no-ops.
    pub fn save_draft(&self, draft: &Draft) -> DomainResult<bool> {
        Ok(self.save_draft_with_rev(draft)?.0)
    }

    /// Saves or clears a room draft, returning `(changed, draft_rev)`.
    /// Every non-empty persisted draft receives a strictly monotonic `draft_rev >= 1` (allocated
    /// from `kv_meta`) that survives delete/re-insert cycles so outbox enqueue can consume the
    /// exact submitted draft revision atomically. Empty drafts clear the row and return `(deleted > 0, 0)`.
    pub fn save_draft_with_rev(&self, draft: &Draft) -> DomainResult<(bool, u64)> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = draft.room_id.0.to_string();
        if draft.text.trim().is_empty()
            && draft.reply_to_message_id.is_none()
            && draft.editing_message_id.is_none()
        {
            let deleted = tx
                .execute("DELETE FROM drafts WHERE room_id = ?1", params![room_key])
                .map_err(sql_err)?;
            tx.commit().map_err(sql_err)?;
            return Ok((deleted > 0, 0));
        }
        let existing: Option<String> = tx
            .query_row(
                "SELECT draft_json FROM drafts WHERE room_id = ?1",
                params![room_key],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?;
        let content_unchanged = existing
            .as_deref()
            .and_then(|raw| serde_json::from_str::<Draft>(raw).ok())
            .is_some_and(|prev| {
                prev.text == draft.text
                    && prev.reply_to_message_id == draft.reply_to_message_id
                    && prev.thread_root_id == draft.thread_root_id
                    && prev.editing_message_id == draft.editing_message_id
            });
        // Always allocate a strictly monotonic `draft_rev` even when text/context match so
        // retyping the exact same caption while an earlier attachment is staging NEVER inherits
        // the submitted `draft_rev` (while still returning `changed = false` to suppress no-op
        // `RoomsUpdated` broadcasts).
        let rev = allocate_draft_rev(&tx)?;
        if content_unchanged {
            tx.execute(
                "UPDATE drafts SET draft_rev = ?1 WHERE room_id = ?2",
                params![rev as i64, room_key],
            )
            .map_err(sql_err)?;
            tx.commit().map_err(sql_err)?;
            return Ok((false, rev));
        }
        let json = serde_json::to_string(draft).map_err(ser_err)?;
        tx.execute(
            r#"
            INSERT INTO drafts (room_id, draft_json, updated_at_ms, draft_rev)
            VALUES (?1, ?2, ?3, ?4)
            ON CONFLICT(room_id) DO UPDATE SET
                draft_json = excluded.draft_json,
                updated_at_ms = excluded.updated_at_ms,
                draft_rev = excluded.draft_rev
            "#,
            params![room_key, json, draft.updated_at_ms, rev as i64],
        )
        .map_err(sql_err)?;
        tx.commit().map_err(sql_err)?;
        Ok((true, rev))
    }

    pub fn get_draft(&self, room_id: RoomId) -> DomainResult<Option<Draft>> {
        let conn = self.lock_read()?;
        let mut stmt = conn
            .prepare_cached("SELECT draft_json FROM drafts WHERE room_id = ?1")
            .map_err(sql_err)?;
        let row: Option<String> = stmt
            .query_row(params![room_id.0.to_string()], |r| r.get(0))
            .optional()
            .map_err(sql_err)?;
        row.map(|s| serde_json::from_str(&s).map_err(ser_err))
            .transpose()
    }

    /// Clears a room draft, returning `Ok(true)` only if a draft actually existed.
    pub fn clear_draft(&self, room_id: RoomId) -> DomainResult<bool> {
        let conn = self.lock()?;
        let deleted = conn
            .execute(
                "DELETE FROM drafts WHERE room_id = ?1",
                params![room_id.0.to_string()],
            )
            .map_err(sql_err)?;
        Ok(deleted > 0)
    }

    /// Saves or clears a per-thread draft keyed by `(room_id, thread_root_id)`.
    /// Returns `Ok(true)` only when stored state actually changed.
    pub fn save_thread_draft(
        &self,
        room_id: RoomId,
        thread_root_id: MessageId,
        text: &str,
    ) -> DomainResult<bool> {
        Ok(self
            .save_thread_draft_with_rev(room_id, thread_root_id, text)?
            .0)
    }

    /// Saves or clears a per-thread draft keyed by `(room_id, thread_root_id)`, returning
    /// `(changed, draft_rev)` with a strictly monotonic `draft_rev >= 1` for non-empty drafts.
    pub fn save_thread_draft_with_rev(
        &self,
        room_id: RoomId,
        thread_root_id: MessageId,
        text: &str,
    ) -> DomainResult<(bool, u64)> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let room_key = room_id.0.to_string();
        let root_key = thread_root_id.0.to_string();
        if text.trim().is_empty() {
            let deleted = tx
                .execute(
                    "DELETE FROM thread_drafts WHERE room_id = ?1 AND thread_root_id = ?2",
                    params![room_key, root_key],
                )
                .map_err(sql_err)?;
            tx.commit().map_err(sql_err)?;
            return Ok((deleted > 0, 0));
        }
        let existing: Option<String> = tx
            .query_row(
                "SELECT text FROM thread_drafts WHERE room_id = ?1 AND thread_root_id = ?2",
                params![room_key, root_key],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?;
        // Always allocate a strictly monotonic `draft_rev` even when text matches so retyping the
        // exact same caption while an earlier thread attachment is staging never inherits the
        // submitted `draft_rev`.
        let rev = allocate_draft_rev(&tx)?;
        if existing.as_deref() == Some(text) {
            tx.execute(
                "UPDATE thread_drafts SET draft_rev = ?1 WHERE room_id = ?2 AND thread_root_id = ?3",
                params![rev as i64, room_key, root_key],
            )
            .map_err(sql_err)?;
            tx.commit().map_err(sql_err)?;
            return Ok((false, rev));
        }
        tx.execute(
            r#"
            INSERT INTO thread_drafts (room_id, thread_root_id, text, updated_at_ms, draft_rev)
            VALUES (?1, ?2, ?3, ?4, ?5)
            ON CONFLICT(room_id, thread_root_id) DO UPDATE SET
                text = excluded.text,
                updated_at_ms = excluded.updated_at_ms,
                draft_rev = excluded.draft_rev
            "#,
            params![room_key, root_key, text, now_ms(), rev as i64],
        )
        .map_err(sql_err)?;
        tx.commit().map_err(sql_err)?;
        Ok((true, rev))
    }

    pub fn get_thread_draft(
        &self,
        room_id: RoomId,
        thread_root_id: MessageId,
    ) -> DomainResult<Option<String>> {
        let conn = self.lock()?;
        conn.query_row(
            "SELECT text FROM thread_drafts WHERE room_id = ?1 AND thread_root_id = ?2",
            params![room_id.0.to_string(), thread_root_id.0.to_string()],
            |r| r.get(0),
        )
        .optional()
        .map_err(sql_err)
    }

    pub fn clear_thread_draft(
        &self,
        room_id: RoomId,
        thread_root_id: MessageId,
    ) -> DomainResult<bool> {
        let conn = self.lock()?;
        let deleted = conn
            .execute(
                "DELETE FROM thread_drafts WHERE room_id = ?1 AND thread_root_id = ?2",
                params![room_id.0.to_string(), thread_root_id.0.to_string()],
            )
            .map_err(sql_err)?;
        Ok(deleted > 0)
    }

    // ---- Atomic Persistent Optimistic Outbox ----

    /// Atomically inserts the local echo timeline item, enqueues the outbox row,
    /// and optionally clears the room/thread draft in a single SQLite transaction.
    pub fn enqueue_outbox_with_echo(
        &self,
        item: &OutboxItem,
        echo: &TimelineItem,
        clear_draft: bool,
    ) -> DomainResult<()> {
        let policy = if clear_draft {
            OutboxDraftClear::Scope
        } else {
            OutboxDraftClear::None
        };
        let _ = self.enqueue_outbox_with_echo_options(item, echo, policy, None, None)?;
        Ok(())
    }

    /// Extended atomic outbox enqueue supporting:
    /// - `draft_clear`: clearing either the full scope (`Scope`), only an exact submitted draft
    ///   revision (`IfRev`, preserving any newer edit even with identical text), or nothing (`None`).
    /// - `require_unredacted_source`: revalidating inside the same SQLite transaction that a
    ///   forwarded source `(room_id, message_id, expected_membership_gen)` still belongs to the
    ///   same room membership generation (rejecting source-room reset or departure) and has NOT
    ///   been redacted while media was being downloaded or staged.
    /// - `require_target_membership_gen`: revalidating inside the same SQLite transaction that
    ///   the destination room (`item.room_id`) still belongs to the same membership generation
    ///   captured before an async forward fetch/download.
    ///
    /// Returns `Ok(true)` if a main-room `drafts` row was removed (so callers can broadcast
    /// `RoomsUpdated`).
    pub fn enqueue_outbox_with_echo_options(
        &self,
        item: &OutboxItem,
        echo: &TimelineItem,
        draft_clear: OutboxDraftClear,
        require_unredacted_source: Option<(RoomId, MessageId, i64)>,
        require_target_membership_gen: Option<i64>,
    ) -> DomainResult<bool> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;

        if let Some(expected_target_gen) = require_target_membership_gen {
            let current_target_gen: Option<i64> = tx
                .query_row(
                    "SELECT membership_gen FROM rooms WHERE id = ?1",
                    params![item.room_id.0.to_string()],
                    |r| r.get(0),
                )
                .optional()
                .map_err(sql_err)?;
            if current_target_gen != Some(expected_target_gen) {
                return Err(DomainError::InvalidConfig(
                    "target room was reset or left before send committed".into(),
                ));
            }
        }

        if let Some((src_room, src_msg, expected_src_gen)) = require_unredacted_source {
            let src_room_key = src_room.0.to_string();
            let src_msg_key = src_msg.0.to_string();
            let current_src_gen: Option<i64> = tx
                .query_row(
                    "SELECT membership_gen FROM rooms WHERE id = ?1",
                    params![src_room_key],
                    |r| r.get(0),
                )
                .optional()
                .map_err(sql_err)?;
            if current_src_gen != Some(expected_src_gen) {
                return Err(DomainError::InvalidConfig(
                    "source room was reset or left before forward committed".into(),
                ));
            }
            if is_event_redacted_on(&tx, &src_room_key, &src_msg_key)? {
                return Err(DomainError::InvalidConfig(
                    "cannot forward redacted or call events".into(),
                ));
            }
            if let Some(raw) = tx
                .query_row(
                    "SELECT item_json FROM messages WHERE room_id = ?1 AND id = ?2",
                    params![src_room_key, src_msg_key],
                    |r| r.get::<_, String>(0),
                )
                .optional()
                .map_err(sql_err)?
                && let Ok(cached) = serde_json::from_str::<TimelineItem>(&raw)
                && cached.content == alkemio_domain::MessageContent::Redacted
            {
                return Err(DomainError::InvalidConfig(
                    "cannot forward redacted or call events".into(),
                ));
            }
        }

        upsert_message_with_edit_and_source_on(&tx, echo, None, false)?;
        let payload_json = serde_json::to_string(&item.payload).map_err(ser_err)?;
        tx.execute(
            r#"
            INSERT INTO outbox (txn_id, room_id, local_echo_id, state, attempts, last_error, payload_json, created_at_ms)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
            "#,
            params![
                item.txn_id.to_string(),
                item.room_id.0.to_string(),
                item.local_echo_id.0.to_string(),
                outbox_state_key(item.state),
                item.attempts as i64,
                item.last_error,
                payload_json,
                item.created_at_ms,
            ],
        )
        .map_err(sql_err)?;

        let mut main_draft_cleared = false;
        match draft_clear {
            OutboxDraftClear::None => {}
            OutboxDraftClear::Scope => {
                if let Some(root_id) = echo.thread_root_id {
                    tx.execute(
                        "DELETE FROM thread_drafts WHERE room_id = ?1 AND thread_root_id = ?2",
                        params![item.room_id.0.to_string(), root_id.0.to_string()],
                    )
                    .map_err(sql_err)?;
                } else {
                    main_draft_cleared = tx
                        .execute(
                            "DELETE FROM drafts WHERE room_id = ?1",
                            params![item.room_id.0.to_string()],
                        )
                        .map_err(sql_err)?
                        > 0;
                }
            }
            OutboxDraftClear::IfRev(rev) if rev > 0 => {
                // `draft_rev` is allocated from a single global monotonic sequence
                // (`kv_meta['draft_rev_seq']`) shared across `drafts` and `thread_drafts`.
                // Matching by `(room_id, draft_rev)` across both tables clears the exact
                // originating composer's draft even when the main composer replies to a pinned
                // thread message from search (`echo.thread_root_id.is_some()` while `rev` belongs
                // to `drafts`), without ever touching the thread's own draft!
                main_draft_cleared = tx
                    .execute(
                        "DELETE FROM drafts WHERE room_id = ?1 AND draft_rev = ?2",
                        params![item.room_id.0.to_string(), rev as i64],
                    )
                    .map_err(sql_err)?
                    > 0;
                if !main_draft_cleared {
                    tx.execute(
                        "DELETE FROM thread_drafts WHERE room_id = ?1 AND draft_rev = ?2",
                        params![item.room_id.0.to_string(), rev as i64],
                    )
                    .map_err(sql_err)?;
                }
            }
            OutboxDraftClear::IfRev(_) => {}
        }

        tx.commit().map_err(sql_err)?;
        Ok(main_draft_cleared)
    }

    pub fn list_pending_outbox(&self) -> DomainResult<Vec<OutboxItem>> {
        self.query_outbox_by_state("pending")
    }

    /// Returns all currently due `pending` outbox items (`(item, retry_count)`) while strictly
    /// preserving per-room durable FIFO insertion order (`ORDER BY rowid ASC`, immune to backward
    /// wall-clock adjustments): if an older `pending` item in a room is waiting in retry backoff
    /// (`next_retry_at_ms > now_ms`), later `pending` items in that SAME room wait behind it,
    /// while unrelated rooms remain due immediately. Also returns the earliest future
    /// `next_retry_at_ms` so the outbox worker wakes cleanly when backoff expires.
    pub fn list_due_pending_outbox(&self, now_ms: i64) -> DomainResult<DueOutboxBatch> {
        let conn = self.lock()?;
        let mut stmt = conn
            .prepare(
                r#"
                SELECT txn_id, room_id, local_echo_id, state, attempts, last_error, payload_json, created_at_ms, retry_count, next_retry_at_ms
                FROM outbox
                WHERE state = 'pending'
                ORDER BY rowid ASC
                "#,
            )
            .map_err(sql_err)?;
        let rows = stmt
            .query_map([], |row| {
                let item = decode_outbox_row(row)?;
                let retry_count: i64 = row.get(8)?;
                let next_retry_at_ms: Option<i64> = row.get(9)?;
                Ok((item, retry_count.max(0) as u32, next_retry_at_ms))
            })
            .map_err(sql_err)?;

        let mut due_items = Vec::new();
        let mut blocked_rooms: HashSet<RoomId> = HashSet::new();
        let mut earliest_future_retry_ms: Option<i64> = None;

        for res in rows {
            let (item_res, retry_count, next_retry_at_ms) = res.map_err(sql_err)?;
            let item = item_res?;
            if blocked_rooms.contains(&item.room_id) {
                continue;
            }
            if let Some(retry_at) = next_retry_at_ms
                && retry_at > now_ms
            {
                blocked_rooms.insert(item.room_id);
                earliest_future_retry_ms = Some(match earliest_future_retry_ms {
                    Some(cur) => cur.min(retry_at),
                    None => retry_at,
                });
                continue;
            }
            due_items.push((item, retry_count));
        }

        Ok(DueOutboxBatch {
            due_items,
            earliest_future_retry_ms,
        })
    }

    pub fn list_outbox_for_room(&self, room_id: RoomId) -> DomainResult<Vec<OutboxItem>> {
        let conn = self.lock()?;
        let mut stmt = conn
            .prepare(
                r#"
                SELECT txn_id, room_id, local_echo_id, state, attempts, last_error, payload_json, created_at_ms
                FROM outbox
                WHERE room_id = ?1
                ORDER BY rowid ASC
                "#,
            )
            .map_err(sql_err)?;

        stmt.query_map(params![room_id.0.to_string()], decode_outbox_row)
            .map_err(sql_err)?
            .collect::<Result<Vec<_>, _>>()
            .map_err(sql_err)?
            .into_iter()
            .collect()
    }

    /// Atomically transitions a `pending` outbox item to `sending` and returns its
    /// claim generation (`attempts`). Returns `Ok(None)` if already claimed or cancelled.
    pub fn claim_outbox_item(&self, txn_id: Uuid) -> DomainResult<Option<u32>> {
        let conn = self.lock()?;
        let attempt: Option<i64> = conn
            .query_row(
                "UPDATE outbox SET state = 'sending', attempts = attempts + 1, next_retry_at_ms = NULL WHERE txn_id = ?1 AND state = 'pending' RETURNING attempts",
                params![txn_id.to_string()],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?;
        Ok(attempt.map(|n| n as u32))
    }

    /// Releases a claimed `sending` outbox item back to `pending` with an explicit backoff
    /// deadline (`next_retry_at_ms`) and incremented `retry_count`, keeping its local echo in
    /// `SendState::LocalEcho` so unrelated rooms drain without blocking and the user can cancel
    /// the waiting item at any time during backoff.
    pub fn schedule_outbox_retry(
        &self,
        txn_id: Uuid,
        claim_attempt: u32,
        next_retry_at_ms: i64,
        error: &str,
    ) -> DomainResult<bool> {
        let conn = self.lock()?;
        let updated = conn
            .execute(
                r#"
                UPDATE outbox
                SET state = 'pending',
                    retry_count = retry_count + 1,
                    next_retry_at_ms = ?3,
                    last_error = ?4
                WHERE txn_id = ?1 AND state = 'sending' AND attempts = ?2
                "#,
                params![
                    txn_id.to_string(),
                    claim_attempt as i64,
                    next_retry_at_ms,
                    error
                ],
            )
            .map_err(sql_err)?;
        Ok(updated == 1)
    }

    /// Updates an in-flight outbox item's payload (e.g. persisting an uploaded `mxc://` URI
    /// so retries reuse the exact same media URI under the original Matrix `txn_id`).
    pub fn update_outbox_payload(
        &self,
        txn_id: Uuid,
        claim_attempt: u32,
        payload: &OutboxPayload,
    ) -> DomainResult<bool> {
        let conn = self.lock()?;
        let payload_json = serde_json::to_string(payload).map_err(ser_err)?;
        let affected = conn
            .execute(
                "UPDATE outbox SET payload_json = ?3 WHERE txn_id = ?1 AND state = 'sending' AND attempts = ?2",
                params![txn_id.to_string(), claim_attempt as i64, payload_json],
            )
            .map_err(sql_err)?;
        Ok(affected == 1)
    }

    /// Atomically verifies claim ownership (`state = 'sending' AND attempts = claim_attempt`),
    /// deletes the outbox row, and replaces the local echo with `confirmed`.
    /// Returns `Ok(false)` without mutating `messages` if claim ownership no longer matches.
    pub fn complete_outbox_with_confirmed(
        &self,
        txn_id: Uuid,
        claim_attempt: u32,
        local_echo_id: MessageId,
        confirmed: &TimelineItem,
    ) -> DomainResult<bool> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let deleted = tx
            .execute(
                "DELETE FROM outbox WHERE txn_id = ?1 AND state = 'sending' AND attempts = ?2",
                params![txn_id.to_string(), claim_attempt as i64],
            )
            .map_err(sql_err)?;
        if deleted != 1 {
            return Ok(false);
        }
        tx.execute(
            "DELETE FROM messages WHERE id = ?1",
            params![local_echo_id.0.to_string()],
        )
        .map_err(sql_err)?;
        // If server sync/reconciliation ALREADY inserted `confirmed.id` with a real
        // `origin_server_ts` (`server_ts_observed = 1`), preserve that authoritative server row
        // (stamping `local_echo_id` onto it so UI shells match the replacement by exact identity)
        // and only remove the local echo + outbox entry. Otherwise insert `confirmed` with
        // `local_echo_id = Some(local_echo_id)` and `server_ts_observed = 0` so its client-clock
        // `timestamp_ms` can NEVER inflate `reset_cutoff_ts_ms` or `rooms.last_message_ts_ms`.
        let existing_row: Option<(i64, String)> = tx
            .query_row(
                "SELECT server_ts_observed, item_json FROM messages WHERE id = ?1",
                params![confirmed.id.0.to_string()],
                |r| Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?)),
            )
            .optional()
            .map_err(sql_err)?;
        if let Some((observed, existing_json)) = existing_row
            && observed != 0
        {
            if let Ok(mut existing_item) = serde_json::from_str::<TimelineItem>(&existing_json)
                && existing_item.local_echo_id != Some(local_echo_id)
            {
                existing_item.local_echo_id = Some(local_echo_id);
                let updated_json = serde_json::to_string(&existing_item).map_err(ser_err)?;
                tx.execute(
                    "UPDATE messages SET item_json = ?2 WHERE id = ?1",
                    params![confirmed.id.0.to_string(), updated_json],
                )
                .map_err(sql_err)?;
            }
        } else {
            let mut confirmed_with_echo = confirmed.clone();
            confirmed_with_echo.local_echo_id = Some(local_echo_id);
            upsert_message_with_edit_and_source_on(&tx, &confirmed_with_echo, None, false)?;
        }
        tx.commit().map_err(sql_err)?;
        Ok(true)
    }

    /// Completes a claimed non-echo outbox item (edit/reaction/redaction) if claim still matches.
    pub fn complete_outbox_without_echo(
        &self,
        txn_id: Uuid,
        claim_attempt: u32,
    ) -> DomainResult<bool> {
        let conn = self.lock()?;
        let deleted = conn
            .execute(
                "DELETE FROM outbox WHERE txn_id = ?1 AND state = 'sending' AND attempts = ?2",
                params![txn_id.to_string(), claim_attempt as i64],
            )
            .map_err(sql_err)?;
        Ok(deleted == 1)
    }

    /// Atomically marks the claimed outbox item `failed` AND transitions its timeline echo to
    /// `SendState::Failed` so `cached_timeline` reflects failure immediately.
    pub fn mark_outbox_failed_with_echo(
        &self,
        txn_id: Uuid,
        claim_attempt: u32,
        local_echo_id: MessageId,
        error: &str,
    ) -> DomainResult<bool> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let updated = tx
            .execute(
                "UPDATE outbox SET state = 'failed', last_error = ?3 WHERE txn_id = ?1 AND state = 'sending' AND attempts = ?2",
                params![txn_id.to_string(), claim_attempt as i64, error],
            )
            .map_err(sql_err)?;
        if updated != 1 {
            return Ok(false);
        }
        update_message_send_state(&tx, local_echo_id, SendState::Failed)?;
        tx.commit().map_err(sql_err)?;
        Ok(true)
    }

    /// Atomically resets a `failed` outbox item to `pending` and its timeline echo back to
    /// `SendState::LocalEcho`. Matches either `txn_id` or `local_echo_id` so UI shells can
    /// retry failed messages directly from `TimelineItem.id` even across app restarts.
    /// Refuses to reset an in-flight `sending` item so callers cannot bypass the in-flight
    /// cancellation guard.
    pub fn retry_outbox_with_echo(&self, id: Uuid) -> DomainResult<Option<RoomId>> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let existing = tx
            .query_row(
                r#"
                SELECT txn_id, room_id, local_echo_id, state, attempts, last_error, payload_json, created_at_ms
                FROM outbox WHERE txn_id = ?1 OR local_echo_id = ?1
                "#,
                params![id.to_string()],
                decode_outbox_row,
            )
            .optional()
            .map_err(sql_err)?
            .transpose()?;

        let Some(item) = existing else {
            return Ok(None);
        };
        if item.state == OutboxState::Sending {
            return Err(DomainError::Forbidden(
                "cannot retry outbox item currently in flight".into(),
            ));
        }
        if item.state != OutboxState::Failed {
            return Ok(Some(item.room_id));
        }

        tx.execute(
            "UPDATE outbox SET state = 'pending', retry_count = 0, next_retry_at_ms = NULL, last_error = NULL WHERE txn_id = ?1 AND state = 'failed'",
            params![item.txn_id.to_string()],
        )
        .map_err(sql_err)?;
        update_message_send_state(&tx, item.local_echo_id, SendState::LocalEcho)?;
        tx.commit().map_err(sql_err)?;
        Ok(Some(item.room_id))
    }

    /// Atomically cancels an outbox item (matched by `txn_id` or `local_echo_id`) and deletes
    /// its local echo timeline row. Refuses to cancel an item that is currently `sending`.
    pub fn cancel_outbox_with_echo(&self, id: Uuid) -> DomainResult<Option<OutboxItem>> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let existing = tx
            .query_row(
                r#"
                SELECT txn_id, room_id, local_echo_id, state, attempts, last_error, payload_json, created_at_ms
                FROM outbox WHERE txn_id = ?1 OR local_echo_id = ?1
                "#,
                params![id.to_string()],
                decode_outbox_row,
            )
            .optional()
            .map_err(sql_err)?
            .transpose()?;

        let Some(item) = existing else {
            return Ok(None);
        };
        if item.state == OutboxState::Sending {
            return Err(DomainError::Forbidden(
                "cannot cancel outbox item currently in flight".into(),
            ));
        }

        tx.execute(
            "DELETE FROM outbox WHERE txn_id = ?1",
            params![item.txn_id.to_string()],
        )
        .map_err(sql_err)?;
        tx.execute(
            "DELETE FROM messages WHERE id = ?1",
            params![item.local_echo_id.0.to_string()],
        )
        .map_err(sql_err)?;
        tx.commit().map_err(sql_err)?;
        Ok(Some(item))
    }

    /// Atomically cancels an active `sending` media upload whose HTTP upload was aborted BEFORE
    /// `PUT /send/{txn}` began, fenced strictly by `(txn_id, claim_attempt)`. Removes both the
    /// outbox row and its local timeline echo and returns the removed `OutboxItem` so the caller
    /// can clean up the staged media file on disk.
    pub fn cancel_sending_upload_with_echo(
        &self,
        txn_id: Uuid,
        claim_attempt: u32,
    ) -> DomainResult<Option<OutboxItem>> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let existing = tx
            .query_row(
                r#"
                SELECT txn_id, room_id, local_echo_id, state, attempts, last_error, payload_json, created_at_ms
                FROM outbox WHERE txn_id = ?1 AND state = 'sending' AND attempts = ?2
                "#,
                params![txn_id.to_string(), claim_attempt as i64],
                decode_outbox_row,
            )
            .optional()
            .map_err(sql_err)?
            .transpose()?;
        let Some(item) = existing else {
            return Ok(None);
        };
        tx.execute(
            "DELETE FROM outbox WHERE txn_id = ?1 AND state = 'sending' AND attempts = ?2",
            params![txn_id.to_string(), claim_attempt as i64],
        )
        .map_err(sql_err)?;
        tx.execute(
            "DELETE FROM messages WHERE id = ?1",
            params![item.local_echo_id.0.to_string()],
        )
        .map_err(sql_err)?;
        tx.commit().map_err(sql_err)?;
        Ok(Some(item))
    }

    /// Returns all `txn_id` strings currently tracked in the outbox (pending, sending, or failed)
    /// so `alkemio-core` can reclaim orphaned staged attachment files on startup.
    pub fn list_all_outbox_txn_ids(&self) -> DomainResult<std::collections::HashSet<String>> {
        let conn = self.lock()?;
        let mut stmt = conn.prepare("SELECT txn_id FROM outbox").map_err(sql_err)?;
        let rows = stmt
            .query_map([], |row| row.get::<_, String>(0))
            .map_err(sql_err)?;
        let mut ids = std::collections::HashSet::new();
        for row in rows {
            ids.insert(row.map_err(sql_err)?);
        }
        Ok(ids)
    }

    fn query_outbox_by_state(&self, state: &str) -> DomainResult<Vec<OutboxItem>> {
        let conn = self.lock()?;
        let mut stmt = conn
            .prepare(
                r#"
                SELECT txn_id, room_id, local_echo_id, state, attempts, last_error, payload_json, created_at_ms
                FROM outbox
                WHERE state = ?1
                ORDER BY rowid ASC
                "#,
            )
            .map_err(sql_err)?;

        stmt.query_map(params![state], decode_outbox_row)
            .map_err(sql_err)?
            .collect::<Result<Vec<_>, _>>()
            .map_err(sql_err)?
            .into_iter()
            .collect()
    }

    // ---- Multi-level Space & Forum Hierarchy Cache ----

    pub fn upsert_hierarchy_node(&self, node: &HierarchyNode) -> DomainResult<()> {
        let conn = self.lock()?;
        let json = serde_json::to_string(node).map_err(ser_err)?;
        conn.execute(
            r#"
            INSERT INTO hierarchy_nodes (id, parent_id, kind, node_json)
            VALUES (?1, ?2, ?3, ?4)
            ON CONFLICT(id) DO UPDATE SET
                parent_id = excluded.parent_id,
                kind = excluded.kind,
                node_json = excluded.node_json
            "#,
            params![
                node.id.to_string(),
                node.parent_id.map(|id| id.to_string()),
                container_kind_key(node.kind),
                json,
            ],
        )
        .map_err(sql_err)?;
        Ok(())
    }

    /// Computes a `HierarchyScope` (breadcrumb chain + direct rooms + subspaces + forums)
    /// for any Space/Subspace/Forum ID, or top-level Spaces when `scope_id` is `None`.
    /// Uses visited-set cycle detection rather than an arbitrary depth cap.
    pub fn load_hierarchy_scope(&self, scope_id: Option<Uuid>) -> DomainResult<HierarchyScope> {
        let conn = self.lock()?;

        let load_node = |id: Uuid| -> DomainResult<Option<HierarchyNode>> {
            let raw: Option<String> = conn
                .query_row(
                    "SELECT node_json FROM hierarchy_nodes WHERE id = ?1",
                    params![id.to_string()],
                    |r| r.get(0),
                )
                .optional()
                .map_err(sql_err)?;
            raw.map(|s| serde_json::from_str(&s).map_err(ser_err))
                .transpose()
        };

        let current = match scope_id {
            Some(id) => load_node(id)?,
            None => None,
        };

        // Walk ancestor chain with visited-set cycle detection (no silent hop truncation).
        let mut breadcrumb = Vec::new();
        let mut visited = HashSet::new();
        let mut cursor = current.clone();
        while let Some(node) = cursor {
            if !visited.insert(node.id) {
                break;
            }
            breadcrumb.push(BreadcrumbItem {
                entity_id: node.id,
                kind: node.kind,
                title: node.title.clone(),
            });
            cursor = match node.parent_id {
                Some(pid) => load_node(pid)?,
                None => None,
            };
        }
        breadcrumb.reverse();

        let mut stmt = match scope_id {
            Some(_) => conn
                .prepare("SELECT node_json FROM hierarchy_nodes WHERE parent_id = ?1")
                .map_err(sql_err)?,
            None => conn
                .prepare("SELECT node_json FROM hierarchy_nodes WHERE parent_id IS NULL")
                .map_err(sql_err)?,
        };

        let children: Vec<HierarchyNode> = match scope_id {
            Some(id) => stmt
                .query_map(params![id.to_string()], |r| r.get::<_, String>(0))
                .map_err(sql_err)?
                .map(|res| {
                    let raw = res.map_err(sql_err)?;
                    serde_json::from_str(&raw).map_err(ser_err)
                })
                .collect::<DomainResult<Vec<_>>>()?,
            None => stmt
                .query_map([], |r| r.get::<_, String>(0))
                .map_err(sql_err)?
                .map(|res| {
                    let raw = res.map_err(sql_err)?;
                    serde_json::from_str(&raw).map_err(ser_err)
                })
                .collect::<DomainResult<Vec<_>>>()?,
        };

        let mut child_subspaces = Vec::new();
        let mut child_forums = Vec::new();
        for child in children {
            match child.kind {
                ContainerKind::Forum | ContainerKind::ForumCategory => child_forums.push(child),
                ContainerKind::Space | ContainerKind::Subspace | ContainerKind::KnowledgeBase => {
                    child_subspaces.push(child)
                }
            }
        }

        let mut direct_rooms = Vec::new();
        if let Some(ref cur) = current {
            for rid in &cur.child_room_ids {
                if let Some(raw) = conn
                    .query_row(
                        "SELECT summary_json FROM rooms WHERE id = ?1",
                        params![rid.0.to_string()],
                        |r| r.get::<_, String>(0),
                    )
                    .optional()
                    .map_err(sql_err)?
                {
                    direct_rooms.push(serde_json::from_str(&raw).map_err(ser_err)?);
                }
            }
        }

        Ok(HierarchyScope {
            current,
            breadcrumb,
            direct_rooms,
            child_subspaces,
            child_forums,
        })
    }

    // ---- LRU Media Disk Cache ----

    pub fn get_cached_media(
        &self,
        mxc_uri: &str,
        variant: MediaVariant,
    ) -> DomainResult<Option<PathBuf>> {
        let key = media_cache_key(mxc_uri, variant);
        let mut conn = self.lock()?;
        if self.is_retired() {
            return Err(DomainError::Unavailable(
                "local store retired by sign-out or shutdown".into(),
            ));
        }

        // Run lookup + existence check + conditional LRU touch atomically inside `BEGIN IMMEDIATE`
        // so another store connection cannot concurrently evict and unlink the blob between
        // lookup and LRU touch.
        let begin_err = match conn
            .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)
        {
            Ok(tx) => {
                let row: Option<String> = tx
                    .query_row(
                        "SELECT file_path FROM media_cache WHERE cache_key = ?1",
                        params![key],
                        |r| r.get(0),
                    )
                    .optional()
                    .map_err(sql_err)?;
                let Some(path_str) = row else {
                    return Ok(None);
                };
                let path = PathBuf::from(&path_str);
                if !path.exists() {
                    let cleanup_res: rusqlite::Result<()> = (|| {
                        tx.execute(
                            "DELETE FROM media_cache WHERE cache_key = ?1 AND file_path = ?2",
                            params![key, path_str],
                        )?;
                        tx.commit()?;
                        Ok(())
                    })();
                    match cleanup_res {
                        Ok(()) => {}
                        Err(err)
                            if is_disk_full_or_readonly_sql_err(&err) && !self.is_retired() => {}
                        Err(err) => return Err(sql_err(err)),
                    }
                    return Ok(None);
                }

                let touch_res: rusqlite::Result<usize> = (|| {
                    let updated = tx.execute(
                        "UPDATE media_cache SET last_accessed_ms = ?2 WHERE cache_key = ?1 AND file_path = ?3",
                        params![key, now_ms(), path_str],
                    )?;
                    if updated == 0 {
                        return Ok(0);
                    }
                    tx.commit()?;
                    Ok(updated)
                })();
                return match touch_res {
                    Ok(0) => Ok(None),
                    Ok(_) => Ok(if path.exists() { Some(path) } else { None }),
                    Err(err)
                        if is_disk_full_or_readonly_sql_err(&err)
                            && !self.is_retired()
                            && path.exists() =>
                    {
                        // Full/read-only disk prevented the best-effort LRU touch, but the cached
                        // blob is intact on disk: still return it so playback and forwarding work.
                        Ok(Some(path))
                    }
                    Err(err) => Err(sql_err(err)),
                };
            }
            Err(err) => err,
        };

        if is_disk_full_or_readonly_sql_err(&begin_err) && !self.is_retired() {
            // WAL cannot grow / DB is read-only: fall back to a read-only cache lookup so an
            // already-indexed intact blob remains readable on a full or read-only disk.
            let path = conn
                .query_row(
                    "SELECT file_path FROM media_cache WHERE cache_key = ?1",
                    params![key],
                    |r| r.get::<_, String>(0),
                )
                .optional()
                .map_err(sql_err)?
                .map(PathBuf::from)
                .filter(|p| p.exists());
            return Ok(path);
        }

        Err(sql_err(begin_err))
    }

    /// Removes a specific cached media entry from `media_cache` and unlinks its local file on
    /// disk (used by PDF `Reload` to recover from corrupt or stale cached downloads).
    /// Returns `true` if a matching cache row existed and was removed.
    pub fn invalidate_cached_media(
        &self,
        mxc_uri: &str,
        variant: MediaVariant,
    ) -> DomainResult<bool> {
        let key = media_cache_key(mxc_uri, variant);
        let removed_path = {
            let mut conn = self.lock()?;
            if self.is_retired() {
                return Err(DomainError::Unavailable(
                    "local store retired by sign-out or shutdown".into(),
                ));
            }
            let tx = conn
                .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)
                .map_err(sql_err)?;
            let row: Option<String> = tx
                .query_row(
                    "SELECT file_path FROM media_cache WHERE cache_key = ?1",
                    params![key],
                    |r| r.get(0),
                )
                .optional()
                .map_err(sql_err)?;
            let Some(path_str) = row else {
                return Ok(false);
            };
            tx.execute("DELETE FROM media_cache WHERE cache_key = ?1", params![key])
                .map_err(sql_err)?;
            tx.commit().map_err(sql_err)?;
            PathBuf::from(path_str)
        };
        let _ = fs::remove_file(removed_path);
        Ok(true)
    }

    /// Looks up a cached media blob and opens a read-only OS file handle to it atomically inside
    /// `BEGIN IMMEDIATE`, refreshing its LRU timestamp.
    ///
    /// Because `media_cache` blobs are immutable unique-UUID files, holding the returned
    /// `fs::File` keeps the blob readable even if a concurrent download immediately LRU-evicts
    /// and unlinks its path before the caller finishes copying it (e.g. outbox staging for
    /// `forward_message`).
    pub fn open_cached_media(
        &self,
        mxc_uri: &str,
        variant: MediaVariant,
    ) -> DomainResult<Option<fs::File>> {
        let key = media_cache_key(mxc_uri, variant);
        let mut conn = self.lock()?;
        if self.is_retired() {
            return Err(DomainError::Unavailable(
                "local store retired by sign-out or shutdown".into(),
            ));
        }

        let begin_err = match conn
            .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)
        {
            Ok(tx) => {
                let row: Option<String> = tx
                    .query_row(
                        "SELECT file_path FROM media_cache WHERE cache_key = ?1",
                        params![key],
                        |r| r.get(0),
                    )
                    .optional()
                    .map_err(sql_err)?;
                let Some(path_str) = row else {
                    return Ok(None);
                };
                let path = PathBuf::from(&path_str);
                let file = match fs::File::open(&path) {
                    Ok(file) => file,
                    Err(err) if err.kind() == std::io::ErrorKind::NotFound => {
                        let cleanup_res: rusqlite::Result<()> = (|| {
                            tx.execute(
                                "DELETE FROM media_cache WHERE cache_key = ?1 AND file_path = ?2",
                                params![key, path_str],
                            )?;
                            tx.commit()?;
                            Ok(())
                        })();
                        match cleanup_res {
                            Ok(()) => {}
                            Err(err)
                                if is_disk_full_or_readonly_sql_err(&err) && !self.is_retired() => {
                            }
                            Err(err) => return Err(sql_err(err)),
                        }
                        return Ok(None);
                    }
                    Err(err) => {
                        return Err(DomainError::Storage(format!(
                            "open cached media {}: {err}",
                            path.display()
                        )));
                    }
                };

                let touch_res: rusqlite::Result<usize> = (|| {
                    let updated = tx.execute(
                        "UPDATE media_cache SET last_accessed_ms = ?2 WHERE cache_key = ?1 AND file_path = ?3",
                        params![key, now_ms(), path_str],
                    )?;
                    if updated == 0 {
                        return Ok(0);
                    }
                    tx.commit()?;
                    Ok(updated)
                })();
                return match touch_res {
                    Ok(0) => Ok(None),
                    Ok(_) => Ok(Some(file)),
                    Err(err) if is_disk_full_or_readonly_sql_err(&err) && !self.is_retired() => {
                        Ok(Some(file))
                    }
                    Err(err) => Err(sql_err(err)),
                };
            }
            Err(err) => err,
        };

        if is_disk_full_or_readonly_sql_err(&begin_err) && !self.is_retired() {
            let path: Option<PathBuf> = conn
                .query_row(
                    "SELECT file_path FROM media_cache WHERE cache_key = ?1",
                    params![key],
                    |r| r.get::<_, String>(0),
                )
                .optional()
                .map_err(sql_err)?
                .map(PathBuf::from);
            return match path {
                None => Ok(None),
                Some(path) => match fs::File::open(&path) {
                    Ok(file) => Ok(Some(file)),
                    Err(err) if err.kind() == std::io::ErrorKind::NotFound => Ok(None),
                    Err(err) => Err(DomainError::Storage(format!(
                        "open cached media {}: {err}",
                        path.display()
                    ))),
                },
            };
        }

        Err(sql_err(begin_err))
    }

    /// Publishes media bytes to a unique immutable per-write blob file (`{key}.{uuid}`),
    /// atomically updates the `media_cache` index and LRU evictions in a single `BEGIN IMMEDIATE`
    /// SQLite transaction, and only unlinks evicted files AFTER `tx.commit()` succeeds.
    ///
    /// - If another concurrent download already indexed a live file for the same immutable
    ///   `(mxc_uri, variant)`, the existing indexed path is preserved (never unlinked out from
    ///   under an earlier caller such as `forward_message` or media playback), its LRU timestamp
    ///   is refreshed, and this duplicate write's redundant `blob_path` is removed.
    /// - If `fs::write` fails partway through (e.g. `ENOSPC`) OR SQLite rejects the commit
    ///   (e.g. retirement via `commit_hook`), only this write's unique `blob_path` is removed —
    ///   zero unindexed blobs are leaked and no other session's cached file can ever be touched.
    pub fn put_cached_media(
        &self,
        mxc_uri: &str,
        variant: MediaVariant,
        bytes: &[u8],
    ) -> DomainResult<PathBuf> {
        let key = media_cache_key(mxc_uri, variant);
        let blob_path = self.media_dir.join(format!("{key}.{}", Uuid::new_v4()));

        let (published_path, redundant_blob, evicted_paths) = {
            let mut conn = self.lock()?;
            if self.is_retired() {
                return Err(DomainError::Unavailable(
                    "local store retired by sign-out or shutdown".into(),
                ));
            }

            // Phase 1: Atomically check for an already-indexed live file INSIDE `BEGIN IMMEDIATE`
            // BEFORE writing any new blob bytes to disk. Holding SQLite's write lock across the
            // lookup + `exists()` + `UPDATE WHERE cache_key = ?1 AND file_path = ?3` prevents
            // concurrent eviction from another store connection from racing between check and use.
            let pre_write_reuse: DomainResult<Option<(PathBuf, Vec<PathBuf>)>> = (|| {
                let begin_err = match conn
                    .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)
                {
                    Ok(tx) => {
                        let prev: Option<String> = tx
                            .query_row(
                                "SELECT file_path FROM media_cache WHERE cache_key = ?1",
                                params![key],
                                |r| r.get(0),
                            )
                            .optional()
                            .map_err(sql_err)?;
                        if let Some(existing_str) = prev {
                            let existing_path = PathBuf::from(&existing_str);
                            if existing_path.exists() {
                                let touch_res: rusqlite::Result<Vec<PathBuf>> = (|| {
                                    let updated = tx.execute(
                                            "UPDATE media_cache SET last_accessed_ms = ?2 WHERE cache_key = ?1 AND file_path = ?3",
                                            params![key, now_ms(), existing_str],
                                        )?;
                                    if updated == 0 {
                                        return Err(rusqlite::Error::QueryReturnedNoRows);
                                    }
                                    let evicted =
                                        evict_media_lru_sql(&tx, self.media_max_bytes, Some(&key))?;
                                    tx.commit()?;
                                    Ok(evicted)
                                })(
                                );
                                return match touch_res {
                                    Ok(evicted) => Ok(Some((existing_path, evicted))),
                                    Err(err)
                                        if is_disk_full_or_readonly_sql_err(&err)
                                            && !self.is_retired()
                                            && existing_path.exists() =>
                                    {
                                        // Full/read-only disk blocked the best-effort LRU touch,
                                        // but the cached blob is intact and readable: reuse it.
                                        Ok(Some((existing_path, Vec::new())))
                                    }
                                    Err(err) => Err(sql_err(err)),
                                };
                            }
                        }
                        // No live indexed row yet; roll back read-only tx and proceed to Phase 2.
                        return Ok(None);
                    }
                    Err(err) => err,
                };
                if is_disk_full_or_readonly_sql_err(&begin_err) && !self.is_retired() {
                    // WAL cannot grow / DB is read-only: fall back to a read-only cache lookup
                    // so an already-indexed intact blob is still reusable on a full disk.
                    let existing: Option<PathBuf> = conn
                        .query_row(
                            "SELECT file_path FROM media_cache WHERE cache_key = ?1",
                            params![key],
                            |r| r.get::<_, String>(0),
                        )
                        .optional()
                        .map_err(sql_err)?
                        .map(PathBuf::from)
                        .filter(|p| p.exists());
                    if let Some(existing_path) = existing {
                        return Ok(Some((existing_path, Vec::new())));
                    }
                }
                Err(sql_err(begin_err))
            })();

            if let Some((existing_path, evicted)) = pre_write_reuse? {
                (existing_path, None, evicted)
            } else {
                // Phase 2: No live cached file existed -> write our unique immutable blob file and
                // index it atomically inside `BEGIN IMMEDIATE`.
                if let Err(e) = fs::write(&blob_path, bytes) {
                    let _ = fs::remove_file(&blob_path);
                    // Even if another connection won the race and filled the remaining disk space,
                    // reuse its live indexed file if present instead of surfacing a spurious error.
                    if !self.is_retired() {
                        let raced_existing: Option<PathBuf> = conn
                            .query_row(
                                "SELECT file_path FROM media_cache WHERE cache_key = ?1",
                                params![key],
                                |r| r.get::<_, String>(0),
                            )
                            .optional()
                            .ok()
                            .flatten()
                            .map(PathBuf::from)
                            .filter(|p| p.exists());
                        if let Some(existing_path) = raced_existing {
                            return Ok(existing_path);
                        }
                    }
                    return Err(DomainError::Storage(format!(
                        "write cached media file: {e}"
                    )));
                }
                let tx_res: DomainResult<(PathBuf, Option<PathBuf>, Vec<PathBuf>)> = (|| {
                    let tx = conn
                        .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)
                        .map_err(sql_err)?;
                    let prev: Option<String> = tx
                        .query_row(
                            "SELECT file_path FROM media_cache WHERE cache_key = ?1",
                            params![key],
                            |r| r.get(0),
                        )
                        .optional()
                        .map_err(sql_err)?;
                    if let Some(existing_str) = prev {
                        let existing_path = PathBuf::from(&existing_str);
                        if existing_path.exists() {
                            let touch_res: rusqlite::Result<Vec<PathBuf>> = (|| {
                                let updated = tx.execute(
                                    "UPDATE media_cache SET last_accessed_ms = ?2 WHERE cache_key = ?1 AND file_path = ?3",
                                    params![key, now_ms(), existing_str],
                                )?;
                                if updated == 0 {
                                    return Err(rusqlite::Error::QueryReturnedNoRows);
                                }
                                let evicted =
                                    evict_media_lru_sql(&tx, self.media_max_bytes, Some(&key))?;
                                tx.commit()?;
                                Ok(evicted)
                            })(
                            );
                            return match touch_res {
                                Ok(evicted) => {
                                    Ok((existing_path, Some(blob_path.clone()), evicted))
                                }
                                Err(err)
                                    if is_disk_full_or_readonly_sql_err(&err)
                                        && !self.is_retired()
                                        && existing_path.exists() =>
                                {
                                    Ok((existing_path, Some(blob_path.clone()), Vec::new()))
                                }
                                Err(err) => Err(sql_err(err)),
                            };
                        }
                    }
                    tx.execute(
                        r#"
                        INSERT INTO media_cache (cache_key, mxc_uri, variant, file_path, size_bytes, last_accessed_ms)
                        VALUES (?1, ?2, ?3, ?4, ?5, ?6)
                        ON CONFLICT(cache_key) DO UPDATE SET
                            file_path = excluded.file_path,
                            size_bytes = excluded.size_bytes,
                            last_accessed_ms = excluded.last_accessed_ms
                        "#,
                        params![
                            key,
                            mxc_uri,
                            variant.cache_key_suffix(),
                            blob_path.to_string_lossy().to_string(),
                            bytes.len() as i64,
                            now_ms(),
                        ],
                    )
                    .map_err(sql_err)?;
                    let evicted = evict_media_lru_sql(&tx, self.media_max_bytes, Some(&key))
                        .map_err(sql_err)?;
                    tx.commit().map_err(sql_err)?;
                    Ok((blob_path.clone(), None, evicted))
                })(
                );
                match tx_res {
                    Ok(res) => res,
                    Err(err) => {
                        // Only remove OUR unique UUID blob file — never any path indexed by another session.
                        let _ = fs::remove_file(&blob_path);
                        return Err(err);
                    }
                }
            }
        };

        if let Some(redundant) = redundant_blob
            && redundant != published_path
        {
            let _ = fs::remove_file(&redundant);
        }
        for victim in evicted_paths {
            if victim != published_path {
                let _ = fs::remove_file(&victim);
            }
        }
        Ok(published_path)
    }

    fn lock(&self) -> DomainResult<std::sync::MutexGuard<'_, Connection>> {
        self.conn
            .lock()
            .map_err(|_| DomainError::Storage("sqlite mutex poisoned".into()))
    }

    fn lock_read(&self) -> DomainResult<std::sync::MutexGuard<'_, Connection>> {
        if self.is_retired() {
            return Err(DomainError::Unavailable(
                "local store retired by sign-out or shutdown".into(),
            ));
        }
        self.read_conn
            .lock()
            .map_err(|_| DomainError::Storage("sqlite readonly mutex poisoned".into()))
    }
}

fn is_disk_full_or_readonly_sql_err(err: &rusqlite::Error) -> bool {
    matches!(
        err,
        rusqlite::Error::SqliteFailure(
            rusqlite::ffi::Error {
                code: rusqlite::ErrorCode::DiskFull
                    | rusqlite::ErrorCode::SystemIoFailure
                    | rusqlite::ErrorCode::ReadOnly
                    | rusqlite::ErrorCode::CannotOpen,
                ..
            },
            _,
        )
    )
}

fn evict_media_lru_sql(
    conn: &Connection,
    media_max_bytes: u64,
    protected_key: Option<&str>,
) -> rusqlite::Result<Vec<PathBuf>> {
    let mut total: u64 = conn.query_row(
        "SELECT COALESCE(SUM(size_bytes), 0) FROM media_cache",
        [],
        |r| r.get::<_, i64>(0),
    )? as u64;

    if total <= media_max_bytes {
        return Ok(Vec::new());
    }

    let mut stmt = conn.prepare(
        "SELECT cache_key, file_path, size_bytes FROM media_cache ORDER BY last_accessed_ms ASC",
    )?;

    let victims: Vec<(String, String, u64)> = stmt
        .query_map([], |r| {
            Ok((
                r.get::<_, String>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, i64>(2)? as u64,
            ))
        })?
        .collect::<Result<Vec<_>, _>>()?;

    let mut paths_to_unlink = Vec::new();
    for (key, file_path, size) in victims {
        if total <= media_max_bytes {
            break;
        }
        if protected_key == Some(key.as_str()) {
            continue;
        }
        conn.execute(
            "DELETE FROM media_cache WHERE cache_key = ?1 AND file_path = ?2",
            params![key, file_path],
        )?;
        paths_to_unlink.push(PathBuf::from(file_path));
        total = total.saturating_sub(size);
    }
    Ok(paths_to_unlink)
}

fn presence_to_db(p: PresenceState) -> &'static str {
    match p {
        PresenceState::Online => "online",
        PresenceState::Unavailable => "unavailable",
        PresenceState::Offline => "offline",
    }
}

fn presence_from_db(raw: &str) -> PresenceState {
    match raw {
        "online" => PresenceState::Online,
        "unavailable" => PresenceState::Unavailable,
        _ => PresenceState::Offline,
    }
}

fn seed_builtin_chat_folders_on(conn: &Connection) -> DomainResult<()> {
    let builtins = [
        (BUILTIN_FOLDER_ALL, "all", 0i64),
        (BUILTIN_FOLDER_UNREAD, "unread", 1i64),
        (BUILTIN_FOLDER_PEOPLE, "people", 2i64),
        (BUILTIN_FOLDER_GROUPS, "groups", 3i64),
    ];
    for (id, kind, pos) in builtins {
        conn.execute(
            r#"
            INSERT OR IGNORE INTO chat_folders
                (id, kind, title, icon_emoji, position, is_hidden, shows_unread_count, revision, tombstone, updated_at_ms)
            VALUES (?1, ?2, NULL, NULL, ?3, 0, 1, 1, 0, 0)
            "#,
            params![id, kind, pos],
        )
        .map_err(sql_err)?;
    }
    Ok(())
}

fn load_chat_folder_by_id_on(conn: &Connection, id: &str) -> DomainResult<Option<ChatFolder>> {
    conn.query_row(
        r#"
        SELECT id, kind, title, icon_emoji, position, is_hidden, shows_unread_count
        FROM chat_folders
        WHERE id = ?1 AND tombstone = 0
        "#,
        params![id],
        |r| {
            Ok(ChatFolder {
                id: ChatFolderId(r.get(0)?),
                kind: ChatFolderKind::from_db_str(&r.get::<_, String>(1)?),
                title: r.get(2)?,
                icon_emoji: r.get(3)?,
                position: r.get::<_, i64>(4)?.max(0) as u32,
                is_hidden: r.get::<_, i64>(5)? != 0,
                shows_unread_count: r.get::<_, i64>(6)? != 0,
            })
        },
    )
    .optional()
    .map_err(sql_err)
}

fn load_active_chat_folders_on(conn: &Connection) -> DomainResult<Vec<ChatFolder>> {
    let mut stmt = conn
        .prepare(
            r#"
            SELECT id, kind, title, icon_emoji, position, is_hidden, shows_unread_count
            FROM chat_folders
            WHERE tombstone = 0
            ORDER BY position ASC, id ASC
            "#,
        )
        .map_err(sql_err)?;
    let rows = stmt
        .query_map([], |r| {
            Ok(ChatFolder {
                id: ChatFolderId(r.get(0)?),
                kind: ChatFolderKind::from_db_str(&r.get::<_, String>(1)?),
                title: r.get(2)?,
                icon_emoji: r.get(3)?,
                position: r.get::<_, i64>(4)?.max(0) as u32,
                is_hidden: r.get::<_, i64>(5)? != 0,
                shows_unread_count: r.get::<_, i64>(6)? != 0,
            })
        })
        .map_err(sql_err)?;
    rows.collect::<Result<Vec<_>, _>>().map_err(sql_err)
}

fn reconcile_room_folder_tags_on(
    tx: &rusqlite::Transaction<'_>,
    room_key: &str,
    server_folder_ids: &[ChatFolderId],
    now: i64,
) -> DomainResult<()> {
    let tombstoned: HashSet<String> = {
        let mut stmt = tx
            .prepare("SELECT id FROM chat_folders WHERE tombstone = 1")
            .map_err(sql_err)?;
        let rows = stmt
            .query_map([], |r| r.get::<_, String>(0))
            .map_err(sql_err)?;
        rows.collect::<Result<HashSet<_>, _>>().map_err(sql_err)?
    };
    let existing_members: HashMap<String, Option<String>> = {
        let mut stmt = tx
            .prepare("SELECT folder_id, pending_op FROM chat_folder_members WHERE room_id = ?1")
            .map_err(sql_err)?;
        let rows = stmt
            .query_map(params![room_key], |r| {
                Ok((r.get::<_, String>(0)?, r.get::<_, Option<String>>(1)?))
            })
            .map_err(sql_err)?;
        rows.collect::<Result<HashMap<_, _>, _>>()
            .map_err(sql_err)?
    };

    let mut server_active = HashSet::new();
    for folder_id in server_folder_ids {
        if folder_id.is_builtin()
            || !ChatFolderId::is_valid_custom_id(&folder_id.0)
            || tombstoned.contains(&folder_id.0)
        {
            continue;
        }
        server_active.insert(folder_id.0.clone());

        // Ensure a local custom folder definition exists even if synced via room tag before
        // `io.alkemio.chat_folders` (`server-go#348`) definitions arrive.
        let exists: Option<i64> = tx
            .query_row(
                "SELECT 1 FROM chat_folders WHERE id = ?1",
                params![folder_id.0],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?;
        if exists.is_none() {
            let next_pos: i64 = tx
                .query_row(
                    "SELECT COALESCE(MAX(position) + 1, 4) FROM chat_folders WHERE tombstone = 0",
                    [],
                    |r| r.get(0),
                )
                .map_err(sql_err)?;
            let fallback_title = fallback_folder_title_from_id(&folder_id.0);
            tx.execute(
                r#"
                INSERT OR IGNORE INTO chat_folders
                    (id, kind, title, icon_emoji, position, is_hidden, shows_unread_count, revision, tombstone, updated_at_ms)
                VALUES (?1, 'custom', ?2, NULL, ?3, 0, 1, 1, 0, ?4)
                "#,
                params![folder_id.0, fallback_title, next_pos, now],
            )
            .map_err(sql_err)?;
        }

        if existing_members
            .get(&folder_id.0)
            .and_then(|op| op.as_deref())
            == Some("remove")
        {
            continue;
        }
        tx.execute(
            r#"
            INSERT INTO chat_folder_members (folder_id, room_id, pending_op, updated_at_ms)
            VALUES (?1, ?2, NULL, ?3)
            ON CONFLICT(folder_id, room_id) DO UPDATE SET
                pending_op = NULL,
                updated_at_ms = excluded.updated_at_ms
            "#,
            params![folder_id.0, room_key, now],
        )
        .map_err(sql_err)?;
    }

    for (folder_id, pending_op) in existing_members {
        if server_active.contains(&folder_id) {
            continue;
        }
        if pending_op.as_deref() == Some("add") {
            continue;
        }
        tx.execute(
            "DELETE FROM chat_folder_members WHERE folder_id = ?1 AND room_id = ?2",
            params![folder_id, room_key],
        )
        .map_err(sql_err)?;
    }
    Ok(())
}

fn fallback_folder_title_from_id(raw: &str) -> String {
    let cleaned = raw.replace(['-', '_'], " ");
    let mut chars = cleaned.chars();
    match chars.next() {
        Some(first) => format!("{}{}", first.to_uppercase(), chars.as_str()),
        None => "Folder".to_string(),
    }
}

fn load_room_folder_memberships_map_on(
    conn: &Connection,
) -> DomainResult<HashMap<String, Vec<ChatFolderId>>> {
    let mut stmt = conn
        .prepare_cached(
            r#"
            SELECT m.room_id, m.folder_id
            FROM chat_folder_members m
            INNER JOIN chat_folders f ON f.id = m.folder_id
            WHERE f.tombstone = 0
              AND (m.pending_op IS NULL OR m.pending_op != 'remove')
            ORDER BY f.position ASC, f.id ASC
            "#,
        )
        .map_err(sql_err)?;
    let rows = stmt
        .query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))
        .map_err(sql_err)?;
    let mut map: HashMap<String, Vec<ChatFolderId>> = HashMap::new();
    for item in rows {
        let (room_id, folder_id) = item.map_err(sql_err)?;
        map.entry(room_id)
            .or_default()
            .push(ChatFolderId(folder_id));
    }
    Ok(map)
}

fn load_actor_presence_map_on(conn: &Connection) -> DomainResult<HashMap<String, PresenceState>> {
    let mut stmt = conn
        .prepare_cached("SELECT actor_id, presence FROM actor_presence")
        .map_err(sql_err)?;
    let rows = stmt
        .query_map([], |r| {
            Ok((
                r.get::<_, String>(0)?,
                presence_from_db(&r.get::<_, String>(1)?),
            ))
        })
        .map_err(sql_err)?;
    rows.collect::<Result<HashMap<_, _>, _>>().map_err(sql_err)
}

/// Returns `true` for actor kinds that represent non-human AI / bot accounts whose
/// presence dots must never be displayed in the UI.
pub fn is_non_human_actor_kind(kind: &str) -> bool {
    kind.eq_ignore_ascii_case("virtual_contributor") || kind.eq_ignore_ascii_case("agent")
}

fn load_actor_kinds_map_on(conn: &Connection) -> DomainResult<HashMap<String, String>> {
    let mut stmt = conn
        .prepare_cached(
            "SELECT actor_id, actor_kind FROM actor_profiles WHERE actor_kind IS NOT NULL",
        )
        .map_err(sql_err)?;
    let rows = stmt
        .query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))
        .map_err(sql_err)?;
    rows.collect::<Result<HashMap<_, _>, _>>().map_err(sql_err)
}

fn load_actor_kinds_for_ids_on(
    conn: &Connection,
    actor_ids: &[ActorId],
) -> DomainResult<HashMap<ActorId, String>> {
    let mut map = HashMap::new();
    if actor_ids.is_empty() {
        return Ok(map);
    }
    let mut unique_ids: Vec<(ActorId, String)> = Vec::with_capacity(actor_ids.len());
    let mut seen = HashSet::with_capacity(actor_ids.len());
    for &actor_id in actor_ids {
        if seen.insert(actor_id) {
            unique_ids.push((actor_id, actor_id.0.to_string()));
        }
    }
    for chunk in unique_ids.chunks(200) {
        let placeholders = vec!["?"; chunk.len()].join(", ");
        let sql = format!(
            "SELECT actor_id, actor_kind FROM actor_profiles \
             WHERE actor_kind IS NOT NULL AND actor_id IN ({placeholders})"
        );
        let mut stmt = conn.prepare(&sql).map_err(sql_err)?;
        let rows = stmt
            .query_map(
                rusqlite::params_from_iter(chunk.iter().map(|(_, s)| s.as_str())),
                |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)),
            )
            .map_err(sql_err)?;
        for row in rows {
            let (id_str, kind) = row.map_err(sql_err)?;
            if let Ok(uuid) = Uuid::parse_str(&id_str) {
                map.insert(ActorId(uuid), kind);
            }
        }
    }
    Ok(map)
}

fn load_actor_display_names_for_ids_on(
    conn: &Connection,
    actor_ids: &HashSet<String>,
) -> DomainResult<HashMap<String, String>> {
    let mut map = HashMap::new();
    if actor_ids.is_empty() {
        return Ok(map);
    }
    let ids: Vec<&str> = actor_ids.iter().map(String::as_str).collect();
    for chunk in ids.chunks(200) {
        let placeholders = vec!["?"; chunk.len()].join(", ");
        let sql = format!(
            "SELECT actor_id, display_name FROM actor_profiles \
             WHERE actor_id IN ({placeholders}) \
               AND display_name IS NOT NULL AND TRIM(display_name) != ''"
        );
        let mut stmt = conn.prepare(&sql).map_err(sql_err)?;
        let rows = stmt
            .query_map(rusqlite::params_from_iter(chunk.iter()), |r| {
                Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
            })
            .map_err(sql_err)?;
        for row in rows {
            let (id, name) = row.map_err(sql_err)?;
            map.insert(id, name);
        }
    }
    Ok(map)
}

fn hydrate_room_row_on(
    room: &mut RoomSummary,
    draft_json: Option<String>,
    folder_map: &HashMap<String, Vec<ChatFolderId>>,
    presence_map: &HashMap<String, PresenceState>,
    actor_kinds: &HashMap<String, String>,
    actor_names: &HashMap<String, String>,
) -> DomainResult<()> {
    if room.avatar_monogram.is_empty() {
        room.avatar_monogram = match room.kind {
            RoomKind::Group => compute_group_avatar_monogram(&[], &room.title),
            _ => compute_avatar_monogram(&room.title),
        };
        room.avatar_color_index = compute_avatar_color_index(&room.id.0.to_string());
    }
    if let Some(dj) = draft_json {
        let draft: Draft = serde_json::from_str(&dj).map_err(ser_err)?;
        room.draft_text = Some(draft.text);
    }
    if room.kind == RoomKind::Direct {
        if let Some(peer_id) = room.direct_peer_id {
            let peer_key = peer_id.0.to_string();
            let peer_kind = actor_kinds.get(&peer_key).map(String::as_str);
            let is_vc = peer_kind.is_some_and(|k| k.eq_ignore_ascii_case("virtual_contributor"));
            room.is_virtual_contributor = is_vc;
            room.capabilities.can_reset_conversation = is_vc;
            room.peer_presence = match peer_kind {
                Some(kind) if !is_non_human_actor_kind(kind) => Some(
                    presence_map
                        .get(&peer_key)
                        .copied()
                        .unwrap_or(PresenceState::Offline),
                ),
                // Virtual contributors, agents, and unresolved actors suppress presence dots
                // until a human kind is known (eliminating cold-start grey dots on AI DMs).
                _ => None,
            };
        } else {
            room.is_virtual_contributor = false;
            room.capabilities.can_reset_conversation = false;
            room.peer_presence = None;
        }
    } else {
        room.is_virtual_contributor = false;
        room.capabilities.can_reset_conversation = false;
        room.peer_presence = None;
    }
    let room_key = room.id.0.to_string();
    room.folder_ids = folder_map.get(&room_key).cloned().unwrap_or_default();
    room.typing_names = room
        .typing_actors
        .iter()
        .filter_map(|actor_id| actor_names.get(&actor_id.0.to_string()).cloned())
        .collect();
    Ok(())
}

fn load_non_conversation_folder_rooms_on(conn: &Connection) -> DomainResult<Vec<RoomSummary>> {
    let folder_map = load_room_folder_memberships_map_on(conn)?;
    let presence_map = load_actor_presence_map_on(conn)?;
    let actor_kinds = load_actor_kinds_map_on(conn)?;
    let mut stmt = conn
        .prepare_cached(
            r#"
            SELECT DISTINCT r.summary_json, d.draft_json
            FROM rooms r
            INNER JOIN chat_folder_members m ON m.room_id = r.id
            INNER JOIN chat_folders f ON f.id = m.folder_id
            LEFT JOIN drafts d ON d.room_id = r.id
            WHERE r.kind NOT IN ('direct', 'group')
              AND r.is_archived = 0
              AND f.tombstone = 0
              AND (m.pending_op IS NULL OR m.pending_op != 'remove')
            "#,
        )
        .map_err(sql_err)?;
    let rows = stmt
        .query_map([], |row| {
            Ok((row.get::<_, String>(0)?, row.get::<_, Option<String>>(1)?))
        })
        .map_err(sql_err)?;
    let mut parsed: Vec<(RoomSummary, Option<String>)> = Vec::new();
    let mut typing_actor_ids: HashSet<String> = HashSet::new();
    for item in rows {
        let (summary_json, draft_json) = item.map_err(sql_err)?;
        let room: RoomSummary = serde_json::from_str(&summary_json).map_err(ser_err)?;
        for actor_id in &room.typing_actors {
            typing_actor_ids.insert(actor_id.0.to_string());
        }
        parsed.push((room, draft_json));
    }
    let actor_names = load_actor_display_names_for_ids_on(conn, &typing_actor_ids)?;
    let mut out = Vec::with_capacity(parsed.len());
    for (mut room, draft_json) in parsed {
        hydrate_room_row_on(
            &mut room,
            draft_json,
            &folder_map,
            &presence_map,
            &actor_kinds,
            &actor_names,
        )?;
        out.push(room);
    }
    Ok(out)
}

fn list_conversations_on(
    conn: &Connection,
    filter: &ChatFilter,
    include_archived: bool,
) -> DomainResult<Vec<RoomSummary>> {
    let custom_folder_id: Option<&ChatFolderId> = match filter {
        ChatFilter::Folder { id } if !id.is_builtin() => Some(id),
        _ => None,
    };

    let folder_map = load_room_folder_memberships_map_on(conn)?;
    let presence_map = load_actor_presence_map_on(conn)?;
    let actor_kinds = load_actor_kinds_map_on(conn)?;

    let sql = if custom_folder_id.is_some() {
        // Custom folders lift the `direct`/`group` restriction so Space rooms can be pinned into
        // a personal folder cleanly (Alkemio Clarity §6.8).
        r#"
        SELECT r.summary_json, d.draft_json
        FROM rooms r
        INNER JOIN chat_folder_members m ON m.room_id = r.id
        INNER JOIN chat_folders f ON f.id = m.folder_id
        LEFT JOIN drafts d ON d.room_id = r.id
        WHERE m.folder_id = ?2
          AND f.tombstone = 0
          AND (m.pending_op IS NULL OR m.pending_op != 'remove')
          AND (?1 = 1 OR r.is_archived = 0)
        ORDER BY r.is_pinned DESC, COALESCE(r.last_message_ts_ms, 0) DESC
        "#
    } else {
        r#"
        SELECT r.summary_json, d.draft_json
        FROM rooms r
        LEFT JOIN drafts d ON d.room_id = r.id
        WHERE r.kind IN ('direct', 'group')
          AND (?1 = 1 OR r.is_archived = 0)
        ORDER BY r.is_pinned DESC, COALESCE(r.last_message_ts_ms, 0) DESC
        "#
    };

    let mut stmt = conn.prepare_cached(sql).map_err(sql_err)?;
    let collect_row = |row: &rusqlite::Row<'_>| {
        let summary_json: String = row.get(0)?;
        let draft_json: Option<String> = row.get(1)?;
        Ok((summary_json, draft_json))
    };

    let raw_rows: Vec<(String, Option<String>)> = if let Some(fid) = custom_folder_id {
        stmt.query_map(params![include_archived as i64, fid.0], collect_row)
            .map_err(sql_err)?
            .collect::<Result<Vec<_>, _>>()
            .map_err(sql_err)?
    } else {
        stmt.query_map(params![include_archived as i64], collect_row)
            .map_err(sql_err)?
            .collect::<Result<Vec<_>, _>>()
            .map_err(sql_err)?
    };

    let mut parsed: Vec<(RoomSummary, Option<String>)> = Vec::with_capacity(raw_rows.len());
    let mut typing_actor_ids: HashSet<String> = HashSet::new();
    for (summary_json, draft_json) in raw_rows {
        let room: RoomSummary = serde_json::from_str(&summary_json).map_err(ser_err)?;
        for actor_id in &room.typing_actors {
            typing_actor_ids.insert(actor_id.0.to_string());
        }
        parsed.push((room, draft_json));
    }
    let actor_names = load_actor_display_names_for_ids_on(conn, &typing_actor_ids)?;

    let mut rooms = Vec::with_capacity(parsed.len());
    for (mut room, draft_json) in parsed {
        hydrate_room_row_on(
            &mut room,
            draft_json,
            &folder_map,
            &presence_map,
            &actor_kinds,
            &actor_names,
        )?;
        let keep = match filter {
            ChatFilter::All => true,
            ChatFilter::Unread => {
                room.unread_count > 0 || room.highlight_count > 0 || room.is_marked_unread
            }
            ChatFilter::Direct => room.kind == RoomKind::Direct,
            ChatFilter::Groups => room.kind == RoomKind::Group,
            ChatFilter::Folder { id } => match id.0.as_str() {
                BUILTIN_FOLDER_ALL => true,
                BUILTIN_FOLDER_UNREAD => {
                    room.unread_count > 0 || room.highlight_count > 0 || room.is_marked_unread
                }
                BUILTIN_FOLDER_PEOPLE => room.kind == RoomKind::Direct,
                BUILTIN_FOLDER_GROUPS => room.kind == RoomKind::Group,
                _ => room.folder_ids.contains(id),
            },
        };
        if keep {
            rooms.push(room);
        }
    }
    Ok(rooms)
}

fn is_event_redacted_on(conn: &Connection, room_key: &str, event_key: &str) -> DomainResult<bool> {
    let found: Option<i64> = conn
        .query_row(
            "SELECT 1 FROM room_redacted_events WHERE room_id = ?1 AND event_id = ?2",
            params![room_key, event_key],
            |r| r.get(0),
        )
        .optional()
        .map_err(sql_err)?;
    Ok(found.is_some())
}

fn message_timestamp_on(
    conn: &Connection,
    room_key: &str,
    event_id: MessageId,
) -> DomainResult<Option<i64>> {
    let event_key = event_id.0.to_string();
    if let Some(ts) = conn
        .query_row(
            "SELECT timestamp_ms FROM messages WHERE room_id = ?1 AND id = ?2 AND send_state = 'sent' AND server_ts_observed = 1",
            params![room_key, event_key],
            |r| r.get(0),
        )
        .optional()
        .map_err(sql_err)?
    {
        return Ok(Some(ts));
    }
    conn.query_row(
        "SELECT timestamp_ms FROM room_event_timestamps WHERE room_id = ?1 AND event_id = ?2",
        params![room_key, event_key],
        |r| r.get(0),
    )
    .optional()
    .map_err(sql_err)
}

fn is_event_missing_on(
    conn: &Connection,
    room_key: &str,
    event_id: MessageId,
) -> DomainResult<bool> {
    Ok(conn
        .query_row(
            "SELECT 1 FROM room_missing_events WHERE room_id = ?1 AND event_id = ?2",
            params![room_key, event_id.0.to_string()],
            |_| Ok(()),
        )
        .optional()
        .map_err(sql_err)?
        .is_some())
}

fn enqueue_dirty_target_if_not_missing_on(
    tx: &rusqlite::Transaction<'_>,
    room_key: &str,
    event_id: MessageId,
) -> DomainResult<()> {
    if is_event_missing_on(tx, room_key, event_id)? {
        return Ok(());
    }
    let rev = allocate_dirty_target_rev_on(tx)?;
    tx.execute(
        "INSERT INTO room_dirty_targets (room_id, event_id, dirty_rev) VALUES (?1, ?2, ?3)
         ON CONFLICT(room_id, event_id) DO UPDATE SET dirty_rev = excluded.dirty_rev",
        params![room_key, event_id.0.to_string(), rev],
    )
    .map_err(sql_err)?;
    Ok(())
}

fn apply_fully_read_recheck_to_room_on(
    tx: &rusqlite::Transaction<'_>,
    room_key: &str,
    room: &mut RoomSummary,
    outcome: FullyReadRecheckOutcome,
) -> DomainResult<()> {
    let FullyReadRecheckOutcome::Confirmed {
        expected_prev: expected_prev_marker,
        server_marker: server_marker_opt,
    } = outcome
    else {
        return Ok(());
    };
    match server_marker_opt {
        Some(server_marker) => {
            if room.fully_read_event_id == expected_prev_marker
                && expected_prev_marker != Some(server_marker)
            {
                // Causally verified fresh `GET .../m.fully_read` issued after the missing marker
                // was already committed: advance directly to the server's monotonic head.
                room.fully_read_event_id = Some(server_marker);
                let resolved_ts = message_timestamp_on(tx, room_key, server_marker)?;
                room.fully_read_up_to_ts_ms = resolved_ts;
                if resolved_ts.is_none() {
                    enqueue_dirty_target_if_not_missing_on(tx, room_key, server_marker)?;
                }
                tx.execute(
                    "DELETE FROM room_rechecked_markers WHERE room_id = ?1",
                    params![room_key],
                )
                .map_err(sql_err)?;
            } else if room.fully_read_event_id != Some(server_marker) {
                // Marker moved concurrently while the recheck GET was in flight; fall back safely
                // to verified timestamp comparison.
                let merged = merge_fully_read_marker_on(
                    tx,
                    room_key,
                    room.fully_read_event_id,
                    server_marker,
                )?;
                room.fully_read_event_id = Some(merged);
                if let Some(ts) = message_timestamp_on(tx, room_key, merged)? {
                    room.fully_read_up_to_ts_ms =
                        Some(room.fully_read_up_to_ts_ms.map_or(ts, |cur| cur.max(ts)));
                }
            }
        }
        None => {
            // Empty/404 probe did not confirm any server marker; release the dedupe entries for
            // `expected_prev_marker` so seeing the candidate again after recovery schedules a fresh probe.
            if let Some(prev_m) = expected_prev_marker {
                tx.execute(
                    "DELETE FROM room_rechecked_markers WHERE room_id = ?1 AND missing_event_id = ?2",
                    params![room_key, prev_m.0.to_string()],
                )
                .map_err(sql_err)?;
            }
        }
    }
    Ok(())
}

fn schedule_fully_read_recheck_on(
    tx: &rusqlite::Transaction<'_>,
    room_key: &str,
    missing_id: MessageId,
    candidate_id: MessageId,
) -> DomainResult<()> {
    let inserted = tx
        .execute(
            "INSERT OR IGNORE INTO room_rechecked_markers (room_id, missing_event_id, candidate_event_id)
             VALUES (?1, ?2, ?3)",
            params![room_key, missing_id.0.to_string(), candidate_id.0.to_string()],
        )
        .map_err(sql_err)?;
    if inserted > 0 {
        let rev = allocate_recheck_rev_on(tx)?;
        tx.execute(
            "INSERT INTO room_sync_state (room_id, needs_reconcile, needs_fully_read_recheck, dirty_rev, recheck_rev)
             VALUES (?1, 0, 1, 0, ?2)
             ON CONFLICT(room_id) DO UPDATE SET
                 needs_fully_read_recheck = 1,
                 recheck_rev = ?2",
            params![room_key, rev],
        )
        .map_err(sql_err)?;
    }
    Ok(())
}

fn merge_fully_read_marker_on(
    tx: &rusqlite::Transaction<'_>,
    room_key: &str,
    prev_id: Option<MessageId>,
    inc_id: MessageId,
) -> DomainResult<MessageId> {
    let Some(prev_id) = prev_id else {
        return Ok(inc_id);
    };
    if prev_id == inc_id {
        return Ok(prev_id);
    }
    let inc_ts = message_timestamp_on(tx, room_key, inc_id)?;
    let prev_ts = message_timestamp_on(tx, room_key, prev_id)?;
    match (inc_ts, prev_ts) {
        (Some(it), Some(pt)) if it >= pt => {
            tx.execute(
                "DELETE FROM room_pending_receipts WHERE room_id = ?1 AND kind = 'fully_read' AND event_id = ?2",
                params![room_key, inc_id.0.to_string()],
            )
            .map_err(sql_err)?;
            Ok(inc_id)
        }
        (Some(_), Some(_)) => Ok(prev_id),
        (_, None) if is_event_missing_on(tx, room_key, prev_id)? => {
            // `prev_id` permanently 404'd, so timestamp ordering is impossible (even if `inc_id`
            // also 404'd, account-data GET can still confirm `inc_id` as the current server head).
            // Never guess whether `inc_id` is newer or older — schedule one causally fresh
            // `GET .../account_data/m.fully_read` probe deduped per `(prev_id, inc_id)`.
            schedule_fully_read_recheck_on(tx, room_key, prev_id, inc_id)?;
            Ok(prev_id)
        }
        (None, _) if is_event_missing_on(tx, room_key, inc_id)? => Ok(prev_id),
        _ => {
            tx.execute(
                "INSERT OR IGNORE INTO room_pending_receipts (room_id, kind, event_id, clear_unread)
                 VALUES (?1, 'fully_read', ?2, 0)",
                params![room_key, inc_id.0.to_string()],
            )
            .map_err(sql_err)?;
            if inc_ts.is_none() {
                enqueue_dirty_target_if_not_missing_on(tx, room_key, inc_id)?;
            }
            if prev_ts.is_none() {
                enqueue_dirty_target_if_not_missing_on(tx, room_key, prev_id)?;
            }
            Ok(prev_id)
        }
    }
}

fn receipt_covers_latest(
    receipt_id: MessageId,
    receipt_ts: Option<i64>,
    last_message_id: Option<MessageId>,
    last_message_ts_ms: Option<i64>,
) -> bool {
    match (last_message_ts_ms, receipt_ts) {
        (Some(last_ts), Some(rt)) => rt >= last_ts,
        (Some(_), None) => false,
        (None, _) => last_message_id.is_none() || last_message_id == Some(receipt_id),
    }
}

fn resolve_pending_receipts_on(conn: &Connection, room_id: RoomId) -> DomainResult<bool> {
    let room_key = room_id.0.to_string();
    let Some((raw_room, mut local_read_receipt_ts_ms)) = conn
        .query_row(
            "SELECT summary_json, local_read_receipt_ts_ms FROM rooms WHERE id = ?1",
            params![room_key],
            |r| Ok((r.get::<_, String>(0)?, r.get::<_, Option<i64>>(1)?)),
        )
        .optional()
        .map_err(sql_err)?
    else {
        return Ok(false);
    };
    let Ok(mut room) = serde_json::from_str::<RoomSummary>(&raw_room) else {
        return Ok(false);
    };
    let prev_fully_read = room.fully_read_event_id;
    let prev_fully_read_ts = room.fully_read_up_to_ts_ms;
    let prev_unread = room.unread_count;
    let prev_highlight = room.highlight_count;
    let prev_peer_event = room.peer_read_event_id;
    let prev_peer_ts = room.peer_read_up_to_ts_ms;
    let prev_local_read_ts = local_read_receipt_ts_ms;

    // 1. Resolve `room.fully_read_event_id` and `room.peer_read_event_id` timestamps if previously unknown.
    if let Some(fr_eid) = room.fully_read_event_id
        && let Some(ts) = message_timestamp_on(conn, &room_key, fr_eid)?
        && room.fully_read_up_to_ts_ms.is_none_or(|cur| ts > cur)
    {
        room.fully_read_up_to_ts_ms = Some(ts);
    }
    if let Some(peer_eid) = room.peer_read_event_id
        && let Some(ts) = message_timestamp_on(conn, &room_key, peer_eid)?
        && room.peer_read_up_to_ts_ms.is_none_or(|cur| ts > cur)
    {
        room.peer_read_up_to_ts_ms = Some(ts);
    }

    // 2. Resolve any deferred uncached receipt / read-marker targets in `room_pending_receipts`.
    let pending: Vec<(String, String, bool)> = {
        let mut stmt = conn
            .prepare(
                "SELECT kind, event_id, clear_unread FROM room_pending_receipts WHERE room_id = ?1",
            )
            .map_err(sql_err)?;
        let rows = stmt
            .query_map(params![room_key], |r| {
                Ok((r.get(0)?, r.get(1)?, r.get::<_, i64>(2)? != 0))
            })
            .map_err(sql_err)?;
        rows.collect::<Result<Vec<_>, _>>().map_err(sql_err)?
    };

    for (kind, event_str, clear_unread) in pending {
        let Ok(uuid) = Uuid::parse_str(&event_str) else {
            conn.execute(
                "DELETE FROM room_pending_receipts WHERE room_id = ?1 AND kind = ?2 AND event_id = ?3",
                params![room_key, kind, event_str],
            )
            .map_err(sql_err)?;
            continue;
        };
        let eid = MessageId(uuid);
        let Some(ts) = message_timestamp_on(conn, &room_key, eid)? else {
            if is_event_missing_on(conn, &room_key, eid)? {
                conn.execute(
                    "DELETE FROM room_pending_receipts WHERE room_id = ?1 AND kind = ?2 AND event_id = ?3",
                    params![room_key, kind, event_str],
                )
                .map_err(sql_err)?;
            }
            continue;
        };
        if kind == "peer_read" {
            if room.peer_read_up_to_ts_ms.is_none_or(|cur| ts >= cur) {
                room.peer_read_event_id = Some(eid);
                room.peer_read_up_to_ts_ms = Some(ts);
            }
            conn.execute(
                "DELETE FROM room_pending_receipts WHERE room_id = ?1 AND kind = 'peer_read' AND event_id = ?2",
                params![room_key, event_str],
            )
            .map_err(sql_err)?;
        } else if kind == "local_read" {
            local_read_receipt_ts_ms =
                Some(local_read_receipt_ts_ms.map_or(ts, |prev| prev.max(ts)));
            if clear_unread
                && receipt_covers_latest(
                    eid,
                    Some(ts),
                    room.last_message_id,
                    room.last_message_ts_ms,
                )
            {
                room.unread_count = 0;
                room.highlight_count = 0;
            }
            conn.execute(
                "DELETE FROM room_pending_receipts WHERE room_id = ?1 AND kind = 'local_read' AND event_id = ?2",
                params![room_key, event_str],
            )
            .map_err(sql_err)?;
        } else if kind == "fully_read" || kind == "sync_fully_read" {
            // `fully_read` rows are strictly marker-only (never promote into
            // `local_read_receipt_ts_ms` or clear server unread counts). If `cur_id`
            // permanently 404'd, drop the pending row without guessing (reconciliation's
            // causally fresh `GET .../m.fully_read` probe resolves it authoritatively).
            let can_resolve = match room.fully_read_event_id {
                None => {
                    room.fully_read_event_id = Some(eid);
                    room.fully_read_up_to_ts_ms =
                        Some(room.fully_read_up_to_ts_ms.map_or(ts, |cur| cur.max(ts)));
                    true
                }
                Some(cur_id) if cur_id == eid => {
                    room.fully_read_up_to_ts_ms =
                        Some(room.fully_read_up_to_ts_ms.map_or(ts, |cur| cur.max(ts)));
                    true
                }
                Some(cur_id) => match message_timestamp_on(conn, &room_key, cur_id)? {
                    Some(cur_ts) => {
                        if ts >= cur_ts {
                            room.fully_read_event_id = Some(eid);
                            room.fully_read_up_to_ts_ms =
                                Some(room.fully_read_up_to_ts_ms.map_or(ts, |cur| cur.max(ts)));
                        } else {
                            room.fully_read_up_to_ts_ms = Some(
                                room.fully_read_up_to_ts_ms
                                    .map_or(cur_ts, |cur| cur.max(cur_ts)),
                            );
                        }
                        true
                    }
                    None => is_event_missing_on(conn, &room_key, cur_id)?,
                },
            };
            if can_resolve {
                conn.execute(
                    "DELETE FROM room_pending_receipts WHERE room_id = ?1 AND kind = ?2 AND event_id = ?3",
                    params![room_key, kind, event_str],
                )
                .map_err(sql_err)?;
            }
        }
    }

    // 3. Resolve any deferred per-actor `room_peer_reads` rows whose `message_ts_ms` was NULL
    //    before the referenced message hydrated into `messages`.
    let unresolved_peer_reads: Vec<(String, String, Option<i64>)> = {
        let mut stmt = conn
            .prepare(
                "SELECT actor_id, event_id, read_at_ms FROM room_peer_reads
                 WHERE room_id = ?1 AND message_ts_ms IS NULL",
            )
            .map_err(sql_err)?;
        let rows = stmt
            .query_map(params![room_key], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
            .map_err(sql_err)?;
        rows.collect::<Result<Vec<_>, _>>().map_err(sql_err)?
    };
    for (actor_str, event_str, read_at_ms) in unresolved_peer_reads {
        let Ok(uuid) = Uuid::parse_str(&event_str) else {
            conn.execute(
                "DELETE FROM room_peer_reads WHERE room_id = ?1 AND actor_id = ?2 AND event_id = ?3",
                params![room_key, actor_str, event_str],
            )
            .map_err(sql_err)?;
            continue;
        };
        let eid = MessageId(uuid);
        if let Some(ts) = message_timestamp_on(conn, &room_key, eid)? {
            let _ = upsert_peer_read_on(conn, &room_key, &actor_str, eid, Some(ts), read_at_ms)?;
        } else if is_event_missing_on(conn, &room_key, eid)? {
            conn.execute(
                "DELETE FROM room_peer_reads WHERE room_id = ?1 AND actor_id = ?2 AND event_id = ?3",
                params![room_key, actor_str, event_str],
            )
            .map_err(sql_err)?;
        }
    }

    let prev_is_marked_unread = room.is_marked_unread;
    if room.is_marked_unread
        && room.unread_count == 0
        && let Some(fr_id) = room.fully_read_event_id
        && room.fully_read_event_id != prev_fully_read
        && receipt_covers_latest(
            fr_id,
            room.fully_read_up_to_ts_ms,
            room.last_message_id,
            room.last_message_ts_ms,
        )
    {
        room.is_marked_unread = false;
    }

    let summary_changed = room.fully_read_event_id != prev_fully_read
        || room.fully_read_up_to_ts_ms != prev_fully_read_ts
        || room.unread_count != prev_unread
        || room.highlight_count != prev_highlight
        || room.is_marked_unread != prev_is_marked_unread
        || room.peer_read_event_id != prev_peer_event
        || room.peer_read_up_to_ts_ms != prev_peer_ts;
    if !summary_changed && local_read_receipt_ts_ms == prev_local_read_ts {
        return Ok(false);
    }
    let updated_json = serde_json::to_string(&room).map_err(ser_err)?;
    conn.execute(
        "UPDATE rooms SET unread_count = ?1, is_marked_unread = ?2, local_read_receipt_ts_ms = ?3, summary_json = ?4, updated_at_ms = ?5 WHERE id = ?6",
        params![
            room.unread_count as i64,
            room.is_marked_unread as i64,
            local_read_receipt_ts_ms,
            updated_json,
            now_ms(),
            room_key,
        ],
    )
    .map_err(sql_err)?;
    Ok(summary_changed)
}

/// Monotonically records a single `(room_id, actor_id, event_id)` read receipt in
/// `room_peer_reads`, collapsing older resolved watermarks for the same actor while keeping
/// unresolved (`message_ts_ms IS NULL`) receipts until their referenced event hydrates.
fn upsert_peer_read_on(
    conn: &Connection,
    room_key: &str,
    actor_key: &str,
    event_id: MessageId,
    msg_ts: Option<i64>,
    read_at_ms: Option<i64>,
) -> DomainResult<bool> {
    let event_key = event_id.0.to_string();
    if let Some(ts) = msg_ts {
        let cur_max_ts: Option<i64> = conn
            .query_row(
                "SELECT MAX(message_ts_ms) FROM room_peer_reads
                 WHERE room_id = ?1 AND actor_id = ?2 AND message_ts_ms IS NOT NULL",
                params![room_key, actor_key],
                |r| r.get(0),
            )
            .map_err(sql_err)?;
        if cur_max_ts.is_some_and(|cur| ts < cur) {
            let deleted = conn
                .execute(
                    "DELETE FROM room_peer_reads
                     WHERE room_id = ?1 AND actor_id = ?2 AND event_id = ?3 AND message_ts_ms IS NULL",
                    params![room_key, actor_key, event_key],
                )
                .map_err(sql_err)?;
            return Ok(deleted > 0);
        }
        conn.execute(
            "DELETE FROM room_peer_reads
             WHERE room_id = ?1 AND actor_id = ?2 AND message_ts_ms IS NOT NULL
               AND (message_ts_ms < ?3 OR (message_ts_ms = ?3 AND event_id != ?4))",
            params![room_key, actor_key, ts, event_key],
        )
        .map_err(sql_err)?;

        let prev: Option<(Option<i64>, Option<i64>)> = conn
            .query_row(
                "SELECT message_ts_ms, read_at_ms FROM room_peer_reads
                 WHERE room_id = ?1 AND actor_id = ?2 AND event_id = ?3",
                params![room_key, actor_key, event_key],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()
            .map_err(sql_err)?;
        let merged_read_at = match (prev.and_then(|(_, r)| r), read_at_ms) {
            (Some(old), Some(new)) => Some(old.max(new)),
            (Some(old), None) => Some(old),
            (None, new) => new,
        };
        if prev == Some((Some(ts), merged_read_at)) {
            return Ok(false);
        }
        conn.execute(
            "INSERT INTO room_peer_reads (room_id, actor_id, event_id, message_ts_ms, read_at_ms)
             VALUES (?1, ?2, ?3, ?4, ?5)
             ON CONFLICT(room_id, actor_id, event_id) DO UPDATE SET
               message_ts_ms = excluded.message_ts_ms,
               read_at_ms = excluded.read_at_ms",
            params![room_key, actor_key, event_key, ts, merged_read_at],
        )
        .map_err(sql_err)?;
        Ok(true)
    } else {
        if is_event_missing_on(conn, room_key, event_id)? {
            return Ok(false);
        }
        let prev: Option<(Option<i64>, Option<i64>)> = conn
            .query_row(
                "SELECT message_ts_ms, read_at_ms FROM room_peer_reads
                 WHERE room_id = ?1 AND actor_id = ?2 AND event_id = ?3",
                params![room_key, actor_key, event_key],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()
            .map_err(sql_err)?;
        let merged_read_at = match (prev.and_then(|(_, r)| r), read_at_ms) {
            (Some(old), Some(new)) => Some(old.max(new)),
            (Some(old), None) => Some(old),
            (None, new) => new,
        };
        if let Some((_, prev_read_at)) = prev {
            if prev_read_at == merged_read_at {
                return Ok(false);
            }
            conn.execute(
                "UPDATE room_peer_reads SET read_at_ms = ?1
                 WHERE room_id = ?2 AND actor_id = ?3 AND event_id = ?4",
                params![merged_read_at, room_key, actor_key, event_key],
            )
            .map_err(sql_err)?;
            return Ok(true);
        }
        conn.execute(
            "INSERT INTO room_peer_reads (room_id, actor_id, event_id, message_ts_ms, read_at_ms)
             VALUES (?1, ?2, ?3, NULL, ?4)",
            params![room_key, actor_key, event_key, merged_read_at],
        )
        .map_err(sql_err)?;
        Ok(true)
    }
}

fn clear_room_preview_if_matching_on(
    conn: &Connection,
    room_key: &str,
    event_id: MessageId,
    now: i64,
) -> DomainResult<bool> {
    let raw_room: Option<String> = conn
        .query_row(
            "SELECT summary_json FROM rooms WHERE id = ?1",
            params![room_key],
            |r| r.get(0),
        )
        .optional()
        .map_err(sql_err)?;
    if let Some(raw) = raw_room
        && let Ok(mut room) = serde_json::from_str::<RoomSummary>(&raw)
        && room.last_message_id == Some(event_id)
        && room.last_message_preview.is_some()
    {
        room.last_message_preview = None;
        let updated_json = serde_json::to_string(&room).map_err(ser_err)?;
        conn.execute(
            "UPDATE rooms SET summary_json = ?1, updated_at_ms = ?2 WHERE id = ?3",
            params![updated_json, now, room_key],
        )
        .map_err(sql_err)?;
        return Ok(true);
    }
    Ok(false)
}

fn upsert_message_on(
    conn: &Connection,
    item: &TimelineItem,
) -> DomainResult<(Option<TimelineItem>, bool)> {
    upsert_message_with_edit_and_source_on(conn, item, None, item.send_state == SendState::Sent)
}

fn upsert_message_with_edit_on(
    conn: &Connection,
    item: &TimelineItem,
    applied_edit_id: Option<MessageId>,
) -> DomainResult<(Option<TimelineItem>, bool)> {
    upsert_message_with_edit_and_source_on(
        conn,
        item,
        applied_edit_id,
        item.send_state == SendState::Sent,
    )
}

fn upsert_message_with_edit_and_source_on(
    conn: &Connection,
    item: &TimelineItem,
    applied_edit_id: Option<MessageId>,
    server_ts_observed: bool,
) -> DomainResult<(Option<TimelineItem>, bool)> {
    let room_key = item.room_id.0.to_string();
    let event_key = item.id.0.to_string();
    let mut effective_item = item.clone();
    let mut preview_cleared = false;
    let wire_redacted = effective_item.content == MessageContent::Redacted;
    if wire_redacted {
        conn.execute(
            "INSERT OR IGNORE INTO room_redacted_events (room_id, event_id) VALUES (?1, ?2)",
            params![room_key, event_key],
        )
        .map_err(sql_err)?;
        let deleted_my_rxn = conn
            .execute(
                "DELETE FROM room_my_reactions WHERE room_id = ?1 AND reaction_event_id = ?2",
                params![room_key, event_key],
            )
            .map_err(sql_err)?
            > 0;
        conn.execute(
            "DELETE FROM room_my_reactions WHERE room_id = ?1 AND target_event_id = ?2",
            params![room_key, event_key],
        )
        .map_err(sql_err)?;
        bump_reaction_sender_rev_for_event_on(conn, &room_key, &event_key)?;
        conn.execute(
            "DELETE FROM room_reaction_senders WHERE room_id = ?1 AND (reaction_event_id = ?2 OR target_event_id = ?2)",
            params![room_key, event_key],
        )
        .map_err(sql_err)?;
        let now = now_ms();
        preview_cleared =
            clear_room_preview_if_matching_on(conn, &room_key, effective_item.id, now)?;
        let (_, parent_preview_cleared) = scrub_parents_for_redacted_edit_on(
            conn,
            &room_key,
            &event_key,
            deleted_my_rxn,
            true,
            now,
        )?;
        preview_cleared |= parent_preview_cleared;
        effective_item.is_edited = false;
    } else if is_event_redacted_on(conn, &room_key, &event_key)? {
        // Honor persisted redaction tombstones so an in-flight pre-redaction `/messages` or
        // `/event` response can never resurrect deleted message text or previews.
        effective_item.content = MessageContent::Redacted;
        effective_item.is_edited = false;
        preview_cleared =
            clear_room_preview_if_matching_on(conn, &room_key, effective_item.id, now_ms())?;
    }
    // `server-go` strips `m.relates_to` from redacted events (`content: {}`) and filters
    // redacted replies out of `/relations`. For wire-redacted server events with no
    // `thread_root_id`, preserve any existing cached row's `thread_root_id` — and if the
    // event was NEVER cached before redaction AND has no `thread_summary` confirming it is
    // a main-timeline thread root, its thread placement is unresolved (it may be a redacted
    // thread reply or redacted edit), so keep the tombstone & cleared preview without
    // inserting it into the main timeline.
    if wire_redacted
        && effective_item.send_state == SendState::Sent
        && effective_item.thread_root_id.is_none()
        && effective_item.thread_summary.is_none()
    {
        let existing_root: Option<Option<String>> = conn
            .query_row(
                "SELECT thread_root_id FROM messages WHERE id = ?1",
                params![event_key],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?;
        match existing_root {
            Some(Some(root_str)) => {
                if let Ok(root_uuid) = Uuid::parse_str(&root_str) {
                    effective_item.thread_root_id = Some(MessageId(root_uuid));
                }
            }
            Some(None) => {}
            None => {
                // Persist the fetched `origin_server_ts` independently of `messages` so an
                // uncached redacted read-marker or receipt anchor can still be ordered by
                // `resolve_pending_receipts_on` without inserting an unplaced redacted row.
                conn.execute(
                    "INSERT INTO room_event_timestamps (room_id, event_id, timestamp_ms) VALUES (?1, ?2, ?3)
                     ON CONFLICT(room_id, event_id) DO UPDATE SET timestamp_ms = excluded.timestamp_ms",
                    params![room_key, event_key, effective_item.timestamp_ms],
                )
                .map_err(sql_err)?;
                return Ok((None, preview_cleared));
            }
        }
    }
    if !effective_item.reactions.is_empty() {
        let mut stmt = conn
            .prepare(
                r#"
                SELECT m.emoji_key, m.reaction_event_id
                FROM room_my_reactions m
                LEFT JOIN room_redacted_events r
                    ON r.room_id = m.room_id AND r.event_id = m.reaction_event_id
                WHERE m.room_id = ?1 AND m.target_event_id = ?2 AND r.event_id IS NULL
                "#,
            )
            .map_err(sql_err)?;
        let my_map: HashMap<String, MessageId> = stmt
            .query_map(params![room_key, event_key], |r| {
                Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
            })
            .map_err(sql_err)?
            .filter_map(Result::ok)
            .filter_map(|(k, id_str)| Uuid::parse_str(&id_str).ok().map(|u| (k, MessageId(u))))
            .collect();
        for rxn in &mut effective_item.reactions {
            if let Some(rxn_event_id) = rxn.my_reaction_event_id {
                let rxn_key = rxn_event_id.0.to_string();
                if is_event_redacted_on(conn, &room_key, &rxn_key)? {
                    rxn.reacted_by_me = false;
                    rxn.my_reaction_event_id = None;
                } else {
                    conn.execute(
                        r#"
                        INSERT INTO room_my_reactions (room_id, target_event_id, emoji_key, reaction_event_id)
                        VALUES (?1, ?2, ?3, ?4)
                        ON CONFLICT(room_id, reaction_event_id) DO UPDATE SET
                            target_event_id = excluded.target_event_id,
                            emoji_key = excluded.emoji_key
                        "#,
                        params![room_key, event_key, rxn.key, rxn_key],
                    )
                    .map_err(sql_err)?;
                }
            } else if let Some(&my_rxn_id) = my_map.get(&rxn.key) {
                rxn.reacted_by_me = true;
                rxn.my_reaction_event_id = Some(my_rxn_id);
            }
        }
    }
    let stored_edit_id =
        if effective_item.is_edited && effective_item.content != MessageContent::Redacted {
            applied_edit_id.map(|id| id.0.to_string())
        } else {
            None
        };
    let existing_row: Option<(String, i64)> = conn
        .query_row(
            "SELECT item_json, server_ts_observed FROM messages WHERE id = ?1",
            params![event_key],
            |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?)),
        )
        .optional()
        .map_err(sql_err)?;
    let existing_observed = existing_row.as_ref().is_some_and(|(_, obs)| *obs != 0);
    if effective_item.local_echo_id.is_none()
        && effective_item.send_state == SendState::Sent
        && let Some((existing_json, _)) = existing_row
        && let Ok(existing_item) = serde_json::from_str::<TimelineItem>(&existing_json)
    {
        effective_item.local_echo_id = existing_item.local_echo_id;
    }
    let effective_observed =
        (server_ts_observed || existing_observed) && effective_item.send_state == SendState::Sent;
    effective_item.server_ts_observed = effective_observed;
    let json = serde_json::to_string(&effective_item).map_err(ser_err)?;
    let observed_flag = i64::from(effective_observed);
    conn.execute(
        r#"
        INSERT INTO messages (id, room_id, thread_root_id, timestamp_ms, send_state, item_json, applied_edit_id, edit_body_suppressed, server_ts_observed)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, 0, ?8)
        ON CONFLICT(id) DO UPDATE SET
            thread_root_id = COALESCE(excluded.thread_root_id, messages.thread_root_id),
            timestamp_ms = CASE
                WHEN excluded.server_ts_observed = 1 OR messages.server_ts_observed = 0 THEN excluded.timestamp_ms
                ELSE messages.timestamp_ms
            END,
            send_state = excluded.send_state,
            item_json = excluded.item_json,
            applied_edit_id = excluded.applied_edit_id,
            edit_body_suppressed = 0,
            server_ts_observed = CASE
                WHEN excluded.server_ts_observed = 1 THEN 1
                ELSE messages.server_ts_observed
            END
        "#,
        params![
            event_key,
            room_key,
            effective_item.thread_root_id.map(|id| id.0.to_string()),
            effective_item.timestamp_ms,
            send_state_key(effective_item.send_state),
            json,
            stored_edit_id,
            observed_flag,
        ],
    )
    .map_err(sql_err)?;
    if let Some(ref edit_key) = stored_edit_id {
        conn.execute(
            r#"
            INSERT INTO room_relation_targets (room_id, relation_event_id, target_event_id)
            VALUES (?1, ?2, ?3)
            ON CONFLICT(room_id, relation_event_id) DO UPDATE SET
                target_event_id = excluded.target_event_id
            "#,
            params![room_key, edit_key, event_key],
        )
        .map_err(sql_err)?;
    }
    for rxn in &effective_item.reactions {
        if let Some(rxn_event_id) = rxn.my_reaction_event_id {
            conn.execute(
                r#"
                INSERT INTO room_relation_targets (room_id, relation_event_id, target_event_id, is_reaction)
                VALUES (?1, ?2, ?3, 1)
                ON CONFLICT(room_id, relation_event_id) DO UPDATE SET
                    target_event_id = excluded.target_event_id,
                    is_reaction = 1
                "#,
                params![room_key, rxn_event_id.0.to_string(), event_key,],
            )
            .map_err(sql_err)?;
        }
    }
    Ok((Some(effective_item), preview_cleared))
}

fn update_message_send_state(
    conn: &Connection,
    message_id: MessageId,
    new_state: SendState,
) -> DomainResult<()> {
    let existing: Option<String> = conn
        .query_row(
            "SELECT item_json FROM messages WHERE id = ?1",
            params![message_id.0.to_string()],
            |r| r.get(0),
        )
        .optional()
        .map_err(sql_err)?;

    let Some(raw) = existing else {
        return Ok(());
    };
    let mut item: TimelineItem = serde_json::from_str(&raw).map_err(ser_err)?;
    item.send_state = new_state;
    let _ = upsert_message_with_edit_and_source_on(conn, &item, None, false)?;
    Ok(())
}

fn decode_outbox_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<DomainResult<OutboxItem>> {
    let txn_raw: String = row.get(0)?;
    let room_raw: String = row.get(1)?;
    let echo_raw: String = row.get(2)?;
    let state_raw: String = row.get(3)?;
    let attempts: i64 = row.get(4)?;
    let last_error: Option<String> = row.get(5)?;
    let payload_json: String = row.get(6)?;
    let created_at_ms: i64 = row.get(7)?;

    let parsed = (|| -> DomainResult<OutboxItem> {
        let txn_id = Uuid::parse_str(&txn_raw)
            .map_err(|e| DomainError::Storage(format!("bad outbox txn_id: {e}")))?;
        let room_id = RoomId(
            Uuid::parse_str(&room_raw)
                .map_err(|e| DomainError::Storage(format!("bad outbox room_id: {e}")))?,
        );
        let local_echo_id = MessageId(
            Uuid::parse_str(&echo_raw)
                .map_err(|e| DomainError::Storage(format!("bad outbox echo_id: {e}")))?,
        );
        let state = match state_raw.as_str() {
            "pending" => OutboxState::Pending,
            "sending" => OutboxState::Sending,
            "failed" => OutboxState::Failed,
            other => {
                return Err(DomainError::Storage(format!(
                    "unknown outbox state: {other}"
                )));
            }
        };
        let payload: OutboxPayload = serde_json::from_str(&payload_json).map_err(ser_err)?;
        Ok(OutboxItem {
            txn_id,
            room_id,
            local_echo_id,
            payload,
            state,
            attempts: attempts as u32,
            last_error,
            created_at_ms,
        })
    })();

    Ok(parsed)
}

fn media_cache_key(mxc_uri: &str, variant: MediaVariant) -> String {
    let mut hasher = Sha256::new();
    hasher.update(mxc_uri.as_bytes());
    hasher.update(b"|");
    hasher.update(variant.cache_key_suffix().as_bytes());
    format!("{:x}", hasher.finalize())
}

fn room_kind_key(kind: RoomKind) -> &'static str {
    match kind {
        RoomKind::Direct => "direct",
        RoomKind::Group => "group",
        RoomKind::Updates => "updates",
        RoomKind::Comments => "comments",
        RoomKind::Discussion => "discussion",
    }
}

fn container_kind_key(kind: ContainerKind) -> &'static str {
    match kind {
        ContainerKind::Space => "space",
        ContainerKind::Subspace => "subspace",
        ContainerKind::Forum => "forum",
        ContainerKind::ForumCategory => "forum_category",
        ContainerKind::KnowledgeBase => "knowledge_base",
    }
}

fn send_state_key(state: SendState) -> &'static str {
    match state {
        SendState::LocalEcho => "local_echo",
        SendState::Sent => "sent",
        SendState::Failed => "failed",
    }
}

fn outbox_state_key(state: OutboxState) -> &'static str {
    match state {
        OutboxState::Pending => "pending",
        OutboxState::Sending => "sending",
        OutboxState::Failed => "failed",
    }
}

fn bump_reaction_sender_rev_on(
    conn: &Connection,
    room_key: &str,
    target_key: &str,
) -> DomainResult<()> {
    conn.execute(
        r#"
        INSERT INTO room_reaction_sender_revs (room_id, target_event_id, sender_rev)
        VALUES (?1, ?2, 1)
        ON CONFLICT(room_id, target_event_id) DO UPDATE SET
            sender_rev = room_reaction_sender_revs.sender_rev + 1
        "#,
        params![room_key, target_key],
    )
    .map_err(sql_err)?;
    Ok(())
}

fn bump_reaction_sender_rev_for_event_on(
    conn: &Connection,
    room_key: &str,
    event_key: &str,
) -> DomainResult<()> {
    let mut targets: Vec<String> = Vec::new();
    {
        let mut stmt = conn
            .prepare(
                "SELECT target_event_id FROM room_reaction_senders WHERE room_id = ?1 AND reaction_event_id = ?2
                 UNION
                 SELECT target_event_id FROM room_my_reactions WHERE room_id = ?1 AND reaction_event_id = ?2
                 UNION
                 SELECT target_event_id FROM room_relation_targets WHERE room_id = ?1 AND relation_event_id = ?2",
            )
            .map_err(sql_err)?;
        let rows = stmt
            .query_map(params![room_key, event_key], |r| r.get::<_, String>(0))
            .map_err(sql_err)?;
        for target in rows.filter_map(Result::ok) {
            if !targets.contains(&target) {
                targets.push(target);
            }
        }
    }
    if !targets.iter().any(|t| t == event_key) {
        targets.push(event_key.to_string());
    }
    for target_key in targets {
        bump_reaction_sender_rev_on(conn, room_key, &target_key)?;
    }
    Ok(())
}

fn allocate_draft_rev(tx: &rusqlite::Transaction<'_>) -> DomainResult<u64> {
    let current: u64 = tx
        .query_row(
            "SELECT CAST(value AS INTEGER) FROM kv_meta WHERE key = 'draft_rev_seq'",
            [],
            |r| r.get::<_, i64>(0),
        )
        .optional()
        .map_err(sql_err)?
        .and_then(|v| u64::try_from(v).ok())
        .unwrap_or(0);
    let next = current.saturating_add(1);
    tx.execute(
        r#"
        INSERT INTO kv_meta (key, value) VALUES ('draft_rev_seq', ?1)
        ON CONFLICT(key) DO UPDATE SET value = excluded.value
        "#,
        params![next.to_string()],
    )
    .map_err(sql_err)?;
    Ok(next)
}

fn allocate_membership_gen(tx: &rusqlite::Transaction<'_>) -> DomainResult<i64> {
    let current: i64 = tx
        .query_row(
            "SELECT CAST(value AS INTEGER) FROM kv_meta WHERE key = 'room_membership_gen_seq'",
            [],
            |r| r.get(0),
        )
        .optional()
        .map_err(sql_err)?
        .unwrap_or(1);
    let next = current + 1;
    tx.execute(
        r#"
        INSERT INTO kv_meta (key, value) VALUES ('room_membership_gen_seq', ?1)
        ON CONFLICT(key) DO UPDATE SET value = excluded.value
        "#,
        params![next.to_string()],
    )
    .map_err(sql_err)?;
    Ok(next)
}

/// Shared transactional purge for all SQLite rows owned by a single room (`rooms`, `messages`,
/// `drafts`, `thread_drafts`, `chat_folder_members`, `outbox`, sync/receipt/read markers).
/// Returns `(deleted_rooms_count, staged_outbox_media_paths)`.
pub(crate) fn purge_room_rows_on(
    tx: &rusqlite::Transaction<'_>,
    room_key: &str,
) -> DomainResult<(usize, Vec<String>)> {
    let staged_paths = collect_room_outbox_media_paths_on(tx, room_key)?;
    let deleted_rooms = tx
        .execute("DELETE FROM rooms WHERE id = ?1", params![room_key])
        .map_err(sql_err)?;
    tx.execute("DELETE FROM messages WHERE room_id = ?1", params![room_key])
        .map_err(sql_err)?;
    tx.execute("DELETE FROM drafts WHERE room_id = ?1", params![room_key])
        .map_err(sql_err)?;
    tx.execute(
        "DELETE FROM thread_drafts WHERE room_id = ?1",
        params![room_key],
    )
    .map_err(sql_err)?;
    tx.execute(
        "DELETE FROM chat_folder_members WHERE room_id = ?1",
        params![room_key],
    )
    .map_err(sql_err)?;
    tx.execute("DELETE FROM outbox WHERE room_id = ?1", params![room_key])
        .map_err(sql_err)?;
    delete_room_sync_state_on(tx, room_key)?;
    tx.execute(
        "DELETE FROM room_pending_receipts WHERE room_id = ?1",
        params![room_key],
    )
    .map_err(sql_err)?;
    tx.execute(
        "DELETE FROM room_peer_reads WHERE room_id = ?1",
        params![room_key],
    )
    .map_err(sql_err)?;
    tx.execute(
        "DELETE FROM room_event_timestamps WHERE room_id = ?1",
        params![room_key],
    )
    .map_err(sql_err)?;
    tx.execute(
        "DELETE FROM room_missing_events WHERE room_id = ?1",
        params![room_key],
    )
    .map_err(sql_err)?;
    tx.execute(
        "DELETE FROM room_rechecked_markers WHERE room_id = ?1",
        params![room_key],
    )
    .map_err(sql_err)?;
    Ok((deleted_rooms, staged_paths))
}

fn delete_room_sync_state_on(tx: &rusqlite::Transaction<'_>, room_key: &str) -> DomainResult<()> {
    tx.execute(
        "DELETE FROM room_sync_state WHERE room_id = ?1",
        params![room_key],
    )
    .map_err(sql_err)?;
    tx.execute(
        "DELETE FROM room_dirty_targets WHERE room_id = ?1",
        params![room_key],
    )
    .map_err(sql_err)?;
    tx.execute(
        "DELETE FROM room_relation_targets WHERE room_id = ?1",
        params![room_key],
    )
    .map_err(sql_err)?;
    tx.execute(
        "DELETE FROM room_my_reactions WHERE room_id = ?1",
        params![room_key],
    )
    .map_err(sql_err)?;
    tx.execute(
        "DELETE FROM room_reaction_senders WHERE room_id = ?1",
        params![room_key],
    )
    .map_err(sql_err)?;
    tx.execute(
        "UPDATE room_reaction_sender_revs SET sender_rev = sender_rev + 1 WHERE room_id = ?1",
        params![room_key],
    )
    .map_err(sql_err)?;
    tx.execute(
        "DELETE FROM room_rechecked_markers WHERE room_id = ?1",
        params![room_key],
    )
    .map_err(sql_err)?;
    tx.execute(
        "DELETE FROM room_event_write_revs WHERE room_id = ?1",
        params![room_key],
    )
    .map_err(sql_err)?;
    tx.execute(
        "DELETE FROM room_pending_edit_refreshes WHERE room_id = ?1",
        params![room_key],
    )
    .map_err(sql_err)?;
    Ok(())
}

fn enqueue_pending_edit_refresh_on(
    conn: &Connection,
    room_key: &str,
    event_id: MessageId,
) -> DomainResult<()> {
    let rev = allocate_dirty_target_rev_on(conn)?;
    conn.execute(
        r#"
        INSERT INTO room_pending_edit_refreshes (room_id, event_id, dirty_rev)
        VALUES (?1, ?2, ?3)
        ON CONFLICT(room_id, event_id) DO UPDATE SET dirty_rev = excluded.dirty_rev
        "#,
        params![room_key, event_id.0.to_string(), rev],
    )
    .map_err(sql_err)?;
    Ok(())
}

type SelfWriteRevTracker<'a> = (i64, &'a mut HashMap<MessageId, i64>);

fn clear_cached_my_reaction_on(
    conn: &Connection,
    room_key: &str,
    rxn_id: MessageId,
    skip_bump_ids: Option<&HashSet<MessageId>>,
    mut self_write_tracker: Option<SelfWriteRevTracker<'_>>,
    mark_dirty_target: bool,
) -> DomainResult<Vec<MessageId>> {
    let rxn_key = rxn_id.0.to_string();
    let known_target: Option<String> = conn
        .query_row(
            "SELECT target_event_id FROM room_my_reactions WHERE room_id = ?1 AND reaction_event_id = ?2",
            params![room_key, rxn_key],
            |r| r.get(0),
        )
        .optional()
        .map_err(sql_err)?
        .or_else(|| {
            conn.query_row(
                "SELECT target_event_id FROM room_relation_targets WHERE room_id = ?1 AND relation_event_id = ?2",
                params![room_key, rxn_key],
                |r| r.get(0),
            )
            .optional()
            .ok()
            .flatten()
        });

    let candidates: Vec<(String, String)> = if let Some(target_key) = known_target {
        conn.query_row(
            "SELECT id, item_json FROM messages WHERE room_id = ?1 AND id = ?2",
            params![room_key, target_key],
            |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)),
        )
        .optional()
        .map_err(sql_err)?
        .into_iter()
        .collect()
    } else {
        let pattern = format!("%{rxn_key}%");
        let mut stmt = conn
            .prepare("SELECT id, item_json FROM messages WHERE room_id = ?1 AND item_json LIKE ?2")
            .map_err(sql_err)?;
        let rows = stmt
            .query_map(params![room_key, pattern], |r| {
                Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
            })
            .map_err(sql_err)?;
        rows.collect::<Result<Vec<_>, _>>().map_err(sql_err)?
    };

    let mut mutated_ids = Vec::new();
    for (msg_key, raw_json) in candidates {
        let Ok(mut item) = serde_json::from_str::<TimelineItem>(&raw_json) else {
            continue;
        };
        let mut changed = false;
        for group in &mut item.reactions {
            if group.my_reaction_event_id == Some(rxn_id) {
                // Clear ONLY local ownership (`reacted_by_me` + `my_reaction_event_id`) without
                // guessing a `count` decrement: if a prior history fetch already received the
                // post-redaction server aggregate (`count = 1` for a remaining peer), subtracting
                // here would erroneously drop `1 -> 0` and hide the peer's reaction! Instead,
                // mark the off-page parent in `room_dirty_targets` so reconciliation refreshes
                // the authoritative server count cleanly.
                group.reacted_by_me = false;
                group.my_reaction_event_id = None;
                changed = true;
            }
        }
        if changed {
            let updated = serde_json::to_string(&item).map_err(ser_err)?;
            conn.execute(
                "UPDATE messages SET item_json = ?1 WHERE room_id = ?2 AND id = ?3",
                params![updated, room_key, msg_key],
            )
            .map_err(sql_err)?;
            if !skip_bump_ids.is_some_and(|set| set.contains(&item.id)) {
                if mark_dirty_target {
                    let target_dirty_rev = allocate_dirty_target_rev_on(conn)?;
                    conn.execute(
                        r#"
                        INSERT INTO room_dirty_targets (room_id, event_id, dirty_rev)
                        VALUES (?1, ?2, ?3)
                        ON CONFLICT(room_id, event_id) DO UPDATE SET
                            dirty_rev = excluded.dirty_rev
                        "#,
                        params![room_key, msg_key, target_dirty_rev],
                    )
                    .map_err(sql_err)?;
                }
                let no_concurrent_writer = self_write_tracker
                    .as_ref()
                    .map(|(base_seq, tracked)| {
                        let ceiling = tracked
                            .get(&item.id)
                            .copied()
                            .map_or(*base_seq, |prev| (*base_seq).max(prev));
                        !event_write_rev_exceeds(conn, room_key, &msg_key, ceiling).unwrap_or(true)
                    })
                    .unwrap_or(false);
                let new_rev = bump_event_write_rev_on(conn, room_key, &msg_key)?;
                if no_concurrent_writer && let Some((_, tracked)) = self_write_tracker.as_mut() {
                    tracked.insert(item.id, new_rev);
                }
            }
            mutated_ids.push(item.id);
        }
    }
    Ok(mutated_ids)
}

fn mark_redacted_reactions_on(
    conn: &Connection,
    room_key: &str,
    redacted_reactions: &[MessageId],
    skip_bump_ids: Option<&HashSet<MessageId>>,
    mut self_write_tracker: Option<SelfWriteRevTracker<'_>>,
    mark_dirty_target: bool,
) -> DomainResult<Vec<MessageId>> {
    let mut mutated_ids = Vec::new();
    for &rxn_id in redacted_reactions {
        let rxn_key = rxn_id.0.to_string();
        let sub_tracker = self_write_tracker
            .as_mut()
            .map(|(base, map)| (*base, &mut **map));
        mutated_ids.extend(clear_cached_my_reaction_on(
            conn,
            room_key,
            rxn_id,
            skip_bump_ids,
            sub_tracker,
            mark_dirty_target,
        )?);
        conn.execute(
            "INSERT INTO room_redacted_events (room_id, event_id, is_reaction)
             VALUES (?1, ?2, 1)
             ON CONFLICT(room_id, event_id) DO UPDATE SET is_reaction = 1",
            params![room_key, rxn_key],
        )
        .map_err(sql_err)?;
        conn.execute(
            "DELETE FROM room_my_reactions WHERE room_id = ?1 AND reaction_event_id = ?2",
            params![room_key, rxn_key],
        )
        .map_err(sql_err)?;
        bump_reaction_sender_rev_for_event_on(conn, room_key, &rxn_key)?;
        conn.execute(
            "DELETE FROM room_reaction_senders WHERE room_id = ?1 AND reaction_event_id = ?2",
            params![room_key, rxn_key],
        )
        .map_err(sql_err)?;
        conn.execute(
            "UPDATE room_relation_targets SET is_reaction = 1 WHERE room_id = ?1 AND relation_event_id = ?2",
            params![room_key, rxn_key],
        )
        .map_err(sql_err)?;
    }
    Ok(mutated_ids)
}

#[allow(clippy::too_many_arguments)]
fn apply_single_redaction_on(
    conn: &Connection,
    room_key: &str,
    event_id: MessageId,
    allow_room_wide_legacy: bool,
    skip_bump_ids: Option<&HashSet<MessageId>>,
    self_write_tracker: Option<SelfWriteRevTracker<'_>>,
    mark_dirty_target: bool,
    now: i64,
) -> DomainResult<(bool, bool, Vec<MessageId>)> {
    let event_key = event_id.0.to_string();
    let rxn_mutated_ids = clear_cached_my_reaction_on(
        conn,
        room_key,
        event_id,
        skip_bump_ids,
        self_write_tracker,
        mark_dirty_target,
    )?;
    let mut mutated = !rxn_mutated_ids.is_empty();
    conn.execute(
        "INSERT OR IGNORE INTO room_redacted_events (room_id, event_id) VALUES (?1, ?2)",
        params![room_key, event_key],
    )
    .map_err(sql_err)?;
    let deleted_my_rxn = conn
        .execute(
            "DELETE FROM room_my_reactions WHERE room_id = ?1 AND reaction_event_id = ?2",
            params![room_key, event_key],
        )
        .map_err(sql_err)?
        > 0;
    if deleted_my_rxn {
        conn.execute(
            "UPDATE room_relation_targets SET is_reaction = 1 WHERE room_id = ?1 AND relation_event_id = ?2",
            params![room_key, event_key],
        )
        .map_err(sql_err)?;
    }
    conn.execute(
        "DELETE FROM room_my_reactions WHERE room_id = ?1 AND target_event_id = ?2",
        params![room_key, event_key],
    )
    .map_err(sql_err)?;
    bump_reaction_sender_rev_for_event_on(conn, room_key, &event_key)?;
    conn.execute(
        "DELETE FROM room_reaction_senders WHERE room_id = ?1 AND (reaction_event_id = ?2 OR target_event_id = ?2)",
        params![room_key, event_key],
    )
    .map_err(sql_err)?;
    let cached_msg: Option<String> = conn
        .query_row(
            "SELECT item_json FROM messages WHERE id = ?1 AND room_id = ?2",
            params![event_key, room_key],
            |r| r.get(0),
        )
        .optional()
        .map_err(sql_err)?;
    if let Some(raw_msg) = cached_msg
        && let Ok(mut cached_item) = serde_json::from_str::<TimelineItem>(&raw_msg)
        && cached_item.content != MessageContent::Redacted
    {
        cached_item.content = MessageContent::Redacted;
        cached_item.is_edited = false;
        let updated_msg = serde_json::to_string(&cached_item).map_err(ser_err)?;
        conn.execute(
            "UPDATE messages SET item_json = ?1, applied_edit_id = NULL, edit_body_suppressed = 0 WHERE id = ?2",
            params![updated_msg, event_key],
        )
        .map_err(sql_err)?;
        mutated = true;
    }
    let mut preview_cleared = clear_room_preview_if_matching_on(conn, room_key, event_id, now)?;
    let (scrubbed_parents, parent_preview_cleared) = scrub_parents_for_redacted_edit_on(
        conn,
        room_key,
        &event_key,
        deleted_my_rxn,
        allow_room_wide_legacy,
        now,
    )?;
    mutated |= scrubbed_parents;
    preview_cleared |= parent_preview_cleared;
    Ok((mutated, preview_cleared, rxn_mutated_ids))
}

#[allow(clippy::too_many_arguments)]
fn preapply_wire_redactions_with_mutation_on(
    conn: &Connection,
    room_key: &str,
    items: &[TimelineItem],
    explicit_redactions: &[MessageId],
    allow_room_wide_legacy: bool,
    skip_bump_ids: Option<&HashSet<MessageId>>,
    mut self_write_tracker: Option<SelfWriteRevTracker<'_>>,
    mark_dirty_target: bool,
    now: i64,
) -> DomainResult<(bool, bool, Vec<MessageId>)> {
    let mut mutated_timeline = false;
    let mut preview_cleared = false;
    let mut rxn_mutated_ids = Vec::new();
    for item in items {
        if item.content != MessageContent::Redacted {
            continue;
        }
        let item_room_key = item.room_id.0.to_string();
        let sub_tracker = self_write_tracker
            .as_mut()
            .map(|(base, map)| (*base, &mut **map));
        let (mutated, cleared, rxn_ids) = apply_single_redaction_on(
            conn,
            &item_room_key,
            item.id,
            allow_room_wide_legacy,
            skip_bump_ids,
            sub_tracker,
            mark_dirty_target,
            now,
        )?;
        mutated_timeline |= mutated;
        preview_cleared |= cleared;
        rxn_mutated_ids.extend(rxn_ids);
    }
    for &redacted_id in explicit_redactions {
        let sub_tracker = self_write_tracker
            .as_mut()
            .map(|(base, map)| (*base, &mut **map));
        let (mutated, cleared, rxn_ids) = apply_single_redaction_on(
            conn,
            room_key,
            redacted_id,
            allow_room_wide_legacy,
            skip_bump_ids,
            sub_tracker,
            mark_dirty_target,
            now,
        )?;
        mutated_timeline |= mutated;
        preview_cleared |= cleared;
        rxn_mutated_ids.extend(rxn_ids);
    }
    Ok((mutated_timeline, preview_cleared, rxn_mutated_ids))
}

/// Pre-applies both wire-redacted events AND explicit `m.room.redaction` targets present in a
/// fetched `/messages` page BEFORE the main loop selects cached fallbacks or checks
/// `applied_edit_ids`, guaranteeing order-independence even when a page carries an
/// `m.room.redaction` without its target replacement or parent event.
#[allow(clippy::too_many_arguments)]
fn preapply_wire_redactions_on(
    conn: &Connection,
    room_key: &str,
    items: &[TimelineItem],
    explicit_redactions: &[MessageId],
    allow_room_wide_legacy: bool,
    skip_bump_ids: Option<&HashSet<MessageId>>,
    self_write_tracker: Option<SelfWriteRevTracker<'_>>,
    mark_dirty_target: bool,
    now: i64,
) -> DomainResult<(bool, Vec<MessageId>)> {
    let (_, cleared, rxn_ids) = preapply_wire_redactions_with_mutation_on(
        conn,
        room_key,
        items,
        explicit_redactions,
        allow_room_wide_legacy,
        skip_bump_ids,
        self_write_tracker,
        mark_dirty_target,
        now,
    )?;
    Ok((cleared, rxn_ids))
}

/// Suppresses unverified edit bodies on any cached parent message affected by a redacted event
/// (`redacted_event_key`) IN PLACE — preserving the message row, `thread_root_id`, timestamp,
/// reactions, and timeline placement — while clearing matching room previews and queueing
/// authoritative background edit refreshes.
fn scrub_parents_for_redacted_edit_on(
    conn: &Connection,
    room_key: &str,
    redacted_event_key: &str,
    is_known_reaction: bool,
    allow_room_wide_legacy: bool,
    now: i64,
) -> DomainResult<(bool, bool)> {
    let rel_info: Option<(String, i64)> = conn
        .query_row(
            "SELECT target_event_id, is_reaction FROM room_relation_targets WHERE room_id = ?1 AND relation_event_id = ?2",
            params![room_key, redacted_event_key],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()
        .map_err(sql_err)?;
    let tomb_is_reaction: i64 = conn
        .query_row(
            "SELECT is_reaction FROM room_redacted_events WHERE room_id = ?1 AND event_id = ?2",
            params![room_key, redacted_event_key],
            |r| r.get(0),
        )
        .optional()
        .map_err(sql_err)?
        .unwrap_or(0);
    let effective_is_reaction = is_known_reaction
        || tomb_is_reaction != 0
        || rel_info.as_ref().is_some_and(|(_, is_rxn)| *is_rxn != 0);
    let known_target = rel_info.map(|(target, _)| target);

    // During per-page backfill (`!allow_room_wide_legacy`), NEVER suppress legacy
    // `applied_edit_id IS NULL` rows — even if an upgraded `room_relation_targets` row exists
    // with default `is_reaction = 0` — because a parent link alone does not prove the relation
    // is an edit rather than a peer reaction whose type arrives on page 2.
    let affected_parents: Vec<(String, String)> = if effective_is_reaction
        || !allow_room_wide_legacy
    {
        let mut stmt = conn
            .prepare(
                "SELECT id, item_json FROM messages WHERE room_id = ?1 AND applied_edit_id = ?2",
            )
            .map_err(sql_err)?;
        let rows = stmt
            .query_map(params![room_key, redacted_event_key], |r| {
                Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
            })
            .map_err(sql_err)?;
        rows.collect::<Result<Vec<_>, _>>().map_err(sql_err)?
    } else if let Some(ref target_key) = known_target {
        let mut stmt = conn
            .prepare(
                "SELECT id, item_json FROM messages
                 WHERE room_id = ?1
                   AND (
                       applied_edit_id = ?2
                       OR (id = ?3 AND applied_edit_id IS NULL AND item_json LIKE '%\"is_edited\":true%')
                   )",
            )
            .map_err(sql_err)?;
        let rows = stmt
            .query_map(params![room_key, redacted_event_key, target_key], |r| {
                Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
            })
            .map_err(sql_err)?;
        rows.collect::<Result<Vec<_>, _>>().map_err(sql_err)?
    } else {
        let mut stmt = conn
            .prepare(
                "SELECT id, item_json FROM messages
                 WHERE room_id = ?1
                   AND (
                       applied_edit_id = ?2
                       OR (applied_edit_id IS NULL AND item_json LIKE '%\"is_edited\":true%')
                   )",
            )
            .map_err(sql_err)?;
        let rows = stmt
            .query_map(params![room_key, redacted_event_key], |r| {
                Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
            })
            .map_err(sql_err)?;
        rows.collect::<Result<Vec<_>, _>>().map_err(sql_err)?
    };

    let mut mutated = false;
    let mut preview_cleared = false;
    for (parent_key, raw_json) in affected_parents {
        let Ok(mut item) = serde_json::from_str::<TimelineItem>(&raw_json) else {
            continue;
        };
        if item.content == MessageContent::Redacted {
            if item.is_edited {
                item.is_edited = false;
                let updated = serde_json::to_string(&item).map_err(ser_err)?;
                conn.execute(
                    "UPDATE messages SET item_json = ?1, applied_edit_id = NULL, edit_body_suppressed = 0 WHERE room_id = ?2 AND id = ?3",
                    params![updated, room_key, parent_key],
                )
                .map_err(sql_err)?;
            } else {
                conn.execute(
                    "UPDATE messages SET applied_edit_id = NULL, edit_body_suppressed = 0 WHERE room_id = ?1 AND id = ?2",
                    params![room_key, parent_key],
                )
                .map_err(sql_err)?;
            }
            continue;
        }
        // Suppress ONLY the unverified/redacted edit body while preserving the message row,
        // `thread_root_id`, timestamp, reactions, and thread placement on disk.
        item.content = MessageContent::Text(MessageBody {
            plain: String::new(),
            html: None,
            mentions: Default::default(),
        });
        item.is_edited = false;
        let updated = serde_json::to_string(&item).map_err(ser_err)?;
        conn.execute(
            "UPDATE messages SET item_json = ?1, applied_edit_id = NULL, edit_body_suppressed = 1 WHERE room_id = ?2 AND id = ?3",
            params![updated, room_key, parent_key],
        )
        .map_err(sql_err)?;
        mutated = true;
        if let Ok(parent_uuid) = Uuid::parse_str(&parent_key) {
            let parent_id = MessageId(parent_uuid);
            preview_cleared |= clear_room_preview_if_matching_on(conn, room_key, parent_id, now)?;
            enqueue_pending_edit_refresh_on(conn, room_key, parent_id)?;
        }
    }
    Ok((mutated, preview_cleared))
}

/// Loads a cached `TimelineItem` ONLY if it is safe to serve:
/// - A cached `MessageContent::Redacted` placeholder is always safe (normalized with
///   `is_edited = false`) so stale pre-redaction reads never bypass the redacted placeholder.
/// - Non-redacted rows are rejected if the parent `event_key` is tombstoned, if their edit body
///   is currently suppressed awaiting refresh, or if `is_edited == true` without a non-tombstoned
///   `applied_edit_id`.
fn load_safe_cached_message_on(
    conn: &Connection,
    room_key: &str,
    event_key: &str,
) -> DomainResult<Option<TimelineItem>> {
    let cached: Option<(String, Option<String>, i64)> = conn
        .query_row(
            "SELECT item_json, applied_edit_id, edit_body_suppressed FROM messages WHERE id = ?1 AND room_id = ?2",
            params![event_key, room_key],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .optional()
        .map_err(sql_err)?;
    let Some((raw, cached_edit_id, edit_body_suppressed)) = cached else {
        return Ok(None);
    };
    let Ok(mut item) = serde_json::from_str::<TimelineItem>(&raw) else {
        return Ok(None);
    };
    if item.content == MessageContent::Redacted {
        item.is_edited = false;
        return Ok(Some(item));
    }
    if is_event_redacted_on(conn, room_key, event_key)? {
        return Ok(None);
    }
    if edit_body_suppressed != 0 {
        return Ok(None);
    }
    if item.is_edited {
        let Some(eid) = cached_edit_id.as_deref() else {
            return Ok(None);
        };
        if is_event_redacted_on(conn, room_key, eid)? {
            return Ok(None);
        }
    }
    Ok(Some(item))
}

fn load_live_cached_edited_with_id_on(
    conn: &Connection,
    room_key: &str,
    event_key: &str,
) -> DomainResult<Option<(TimelineItem, MessageId)>> {
    let cached: Option<(String, Option<String>, i64)> = conn
        .query_row(
            "SELECT item_json, applied_edit_id, edit_body_suppressed FROM messages WHERE id = ?1 AND room_id = ?2",
            params![event_key, room_key],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .optional()
        .map_err(sql_err)?;
    let Some((raw, Some(eid_str), edit_body_suppressed)) = cached else {
        return Ok(None);
    };
    if edit_body_suppressed != 0 {
        return Ok(None);
    }
    let Ok(edit_uuid) = Uuid::parse_str(&eid_str) else {
        return Ok(None);
    };
    let Ok(item) = serde_json::from_str::<TimelineItem>(&raw) else {
        return Ok(None);
    };
    if !item.is_edited
        || item.content == MessageContent::Redacted
        || is_event_redacted_on(conn, room_key, event_key)?
        || is_event_redacted_on(conn, room_key, &eid_str)?
    {
        return Ok(None);
    }
    Ok(Some((item, MessageId(edit_uuid))))
}

fn load_live_cached_edited_on(
    conn: &Connection,
    room_key: &str,
    event_key: &str,
) -> DomainResult<Option<TimelineItem>> {
    Ok(load_live_cached_edited_with_id_on(conn, room_key, event_key)?.map(|(it, _)| it))
}

fn sanitize_slice_on(
    conn: &Connection,
    items: &[TimelineItem],
    applied_edit_ids: &HashMap<MessageId, MessageId>,
    unedited_originals: &HashMap<MessageId, TimelineItem>,
    failed_edit_targets: &[MessageId],
) -> DomainResult<Vec<TimelineItem>> {
    let failed_set: HashSet<MessageId> = failed_edit_targets.iter().copied().collect();
    let mut out = Vec::with_capacity(items.len());
    for item in items {
        let room_key = item.room_id.0.to_string();
        let event_key = item.id.0.to_string();
        let mut copy = if let Some(&edit_id) = applied_edit_ids.get(&item.id)
            && is_event_redacted_on(conn, &room_key, &edit_id.0.to_string())?
        {
            let Some(orig) = unedited_originals.get(&item.id) else {
                continue;
            };
            orig.clone()
        } else if failed_set.contains(&item.id)
            && item.content != MessageContent::Redacted
            && let Some(mut fresh) = load_live_cached_edited_on(conn, &room_key, &event_key)?
        {
            fresh.reactions = item.reactions.clone();
            fresh.thread_summary = item.thread_summary.clone();
            fresh
        } else {
            item.clone()
        };
        if copy.content != MessageContent::Redacted
            && is_event_redacted_on(conn, &room_key, &event_key)?
        {
            copy.content = MessageContent::Redacted;
        }
        if copy.content != MessageContent::Redacted && !copy.reactions.is_empty() {
            hydrate_my_reactions_read_only_on(conn, &room_key, &event_key, &mut copy.reactions)?;
        }
        out.push(copy);
    }
    Ok(out)
}

/// Read-only hydration of `reacted_by_me` and `my_reaction_event_id` from non-redacted
/// `room_my_reactions` rows onto server `{key, count}` aggregates (used by `sanitize_slice_on`
/// for `fetch_room_threads` without mutating SQLite).
fn hydrate_my_reactions_read_only_on(
    conn: &Connection,
    room_key: &str,
    event_key: &str,
    reactions: &mut [ReactionGroup],
) -> DomainResult<()> {
    let mut stmt = conn
        .prepare(
            r#"
            SELECT m.emoji_key, m.reaction_event_id
            FROM room_my_reactions m
            LEFT JOIN room_redacted_events r
                ON r.room_id = m.room_id AND r.event_id = m.reaction_event_id
            WHERE m.room_id = ?1 AND m.target_event_id = ?2 AND r.event_id IS NULL
            "#,
        )
        .map_err(sql_err)?;
    let my_map: HashMap<String, MessageId> = stmt
        .query_map(params![room_key, event_key], |r| {
            Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
        })
        .map_err(sql_err)?
        .filter_map(Result::ok)
        .filter_map(|(k, id_str)| Uuid::parse_str(&id_str).ok().map(|u| (k, MessageId(u))))
        .collect();
    for rxn in reactions {
        if let Some(rxn_event_id) = rxn.my_reaction_event_id {
            if is_event_redacted_on(conn, room_key, &rxn_event_id.0.to_string())? {
                rxn.reacted_by_me = false;
                rxn.my_reaction_event_id = None;
            }
        } else if let Some(&my_rxn_id) = my_map.get(&rxn.key) {
            rxn.reacted_by_me = true;
            rxn.my_reaction_event_id = Some(my_rxn_id);
        }
    }
    Ok(())
}

fn room_membership_gen_matches_on(
    tx: &rusqlite::Transaction<'_>,
    room_key: &str,
    expected_gen: i64,
) -> DomainResult<bool> {
    let current_gen: Option<i64> = tx
        .query_row(
            "SELECT membership_gen FROM rooms WHERE id = ?1",
            params![room_key],
            |r| r.get(0),
        )
        .optional()
        .map_err(sql_err)?;
    Ok(current_gen == Some(expected_gen))
}

fn current_dirty_target_rev_on(conn: &Connection) -> DomainResult<i64> {
    match conn
        .query_row(
            "SELECT CAST(value AS INTEGER) FROM kv_meta WHERE key = 'dirty_target_rev_seq'",
            [],
            |r| r.get(0),
        )
        .optional()
        .map_err(sql_err)?
    {
        Some(v) => Ok(v),
        None => conn
            .query_row(
                "SELECT COALESCE(MAX(dirty_rev), 0) FROM room_dirty_targets",
                [],
                |r| r.get(0),
            )
            .map_err(sql_err),
    }
}

fn allocate_dirty_target_rev_on(conn: &Connection) -> DomainResult<i64> {
    let current = current_dirty_target_rev_on(conn)?;
    let next = current + 1;
    conn.execute(
        r#"
        INSERT INTO kv_meta (key, value) VALUES ('dirty_target_rev_seq', ?1)
        ON CONFLICT(key) DO UPDATE SET value = excluded.value
        "#,
        params![next.to_string()],
    )
    .map_err(sql_err)?;
    Ok(next)
}

fn allocate_recheck_rev_on(tx: &rusqlite::Transaction<'_>) -> DomainResult<i64> {
    let current: i64 = match tx
        .query_row(
            "SELECT CAST(value AS INTEGER) FROM kv_meta WHERE key = 'recheck_rev_seq'",
            [],
            |r| r.get(0),
        )
        .optional()
        .map_err(sql_err)?
    {
        Some(v) => v,
        None => tx
            .query_row(
                "SELECT COALESCE(MAX(recheck_rev), 0) FROM room_sync_state",
                [],
                |r| r.get(0),
            )
            .map_err(sql_err)?,
    };
    let next = current + 1;
    tx.execute(
        r#"
        INSERT INTO kv_meta (key, value) VALUES ('recheck_rev_seq', ?1)
        ON CONFLICT(key) DO UPDATE SET value = excluded.value
        "#,
        params![next.to_string()],
    )
    .map_err(sql_err)?;
    Ok(next)
}

fn current_event_write_seq(conn: &Connection) -> DomainResult<i64> {
    Ok(conn
        .query_row(
            "SELECT CAST(value AS INTEGER) FROM kv_meta WHERE key = 'message_write_rev_seq'",
            [],
            |r| r.get(0),
        )
        .optional()
        .map_err(sql_err)?
        .unwrap_or(0))
}

fn event_write_rev_exceeds(
    conn: &Connection,
    room_key: &str,
    event_key: &str,
    max_write_rev: i64,
) -> DomainResult<bool> {
    let latest_rev: Option<i64> = conn
        .query_row(
            "SELECT write_rev FROM room_event_write_revs WHERE room_id = ?1 AND event_id = ?2",
            params![room_key, event_key],
            |r| r.get(0),
        )
        .optional()
        .map_err(sql_err)?;
    Ok(latest_rev.is_some_and(|rev| rev > max_write_rev))
}

fn event_read_or_write_rev_exceeds(
    conn: &Connection,
    room_key: &str,
    event_key: &str,
    max_write_rev: i64,
    read_ticket: i64,
) -> DomainResult<bool> {
    let latest: Option<(i64, i64)> = conn
        .query_row(
            "SELECT write_rev, read_rev FROM room_event_write_revs WHERE room_id = ?1 AND event_id = ?2",
            params![room_key, event_key],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()
        .map_err(sql_err)?;
    Ok(latest.is_some_and(|(wrev, rrev)| wrev > max_write_rev || rrev > read_ticket))
}

fn event_worker_write_rev_exceeds(
    conn: &Connection,
    room_key: &str,
    event_key: &str,
    max_write_rev: i64,
    max_fg_edit_commit_rev: i64,
) -> DomainResult<bool> {
    let latest: Option<(i64, i64)> = conn
        .query_row(
            "SELECT write_rev, fg_edit_commit_rev FROM room_event_write_revs WHERE room_id = ?1 AND event_id = ?2",
            params![room_key, event_key],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()
        .map_err(sql_err)?;
    Ok(latest.is_some_and(|(wrev, fgrev)| wrev > max_write_rev || fgrev > max_fg_edit_commit_rev))
}

fn current_fg_edit_commit_seq(conn: &Connection) -> DomainResult<i64> {
    Ok(conn
        .query_row(
            "SELECT CAST(value AS INTEGER) FROM kv_meta WHERE key = 'fg_edit_commit_seq'",
            [],
            |r| r.get(0),
        )
        .optional()
        .map_err(sql_err)?
        .unwrap_or(0))
}

fn bump_fg_edit_commit_rev_on(
    tx: &rusqlite::Transaction<'_>,
    room_key: &str,
    event_key: &str,
) -> DomainResult<i64> {
    let next = current_fg_edit_commit_seq(tx)? + 1;
    tx.execute(
        r#"
        INSERT INTO kv_meta (key, value) VALUES ('fg_edit_commit_seq', ?1)
        ON CONFLICT(key) DO UPDATE SET value = excluded.value
        "#,
        params![next.to_string()],
    )
    .map_err(sql_err)?;
    tx.execute(
        r#"
        INSERT INTO room_event_write_revs (room_id, event_id, write_rev, read_rev, fg_edit_commit_rev)
        VALUES (?1, ?2, 0, 0, ?3)
        ON CONFLICT(room_id, event_id) DO UPDATE SET
            fg_edit_commit_rev = excluded.fg_edit_commit_rev
        "#,
        params![room_key, event_key, next],
    )
    .map_err(sql_err)?;
    Ok(next)
}

fn event_read_rev_exceeds(
    conn: &Connection,
    room_key: &str,
    event_key: &str,
    max_read_ticket: i64,
) -> DomainResult<bool> {
    let read_rev: i64 = conn
        .query_row(
            "SELECT read_rev FROM room_event_write_revs WHERE room_id = ?1 AND event_id = ?2",
            params![room_key, event_key],
            |r| r.get(0),
        )
        .optional()
        .map_err(sql_err)?
        .unwrap_or(0);
    Ok(read_rev > max_read_ticket)
}

fn current_history_read_ticket(conn: &Connection) -> DomainResult<i64> {
    Ok(conn
        .query_row(
            "SELECT CAST(value AS INTEGER) FROM kv_meta WHERE key = 'history_read_ticket_seq'",
            [],
            |r| r.get(0),
        )
        .optional()
        .map_err(sql_err)?
        .unwrap_or(0))
}

fn allocate_history_read_ticket_on(tx: &rusqlite::Transaction<'_>) -> DomainResult<i64> {
    let next = current_history_read_ticket(tx)? + 1;
    tx.execute(
        r#"
        INSERT INTO kv_meta (key, value) VALUES ('history_read_ticket_seq', ?1)
        ON CONFLICT(key) DO UPDATE SET value = excluded.value
        "#,
        params![next.to_string()],
    )
    .map_err(sql_err)?;
    Ok(next)
}

fn record_event_read_ticket_on(
    tx: &rusqlite::Transaction<'_>,
    room_key: &str,
    event_key: &str,
    read_ticket: i64,
) -> DomainResult<()> {
    tx.execute(
        r#"
        INSERT INTO room_event_write_revs (room_id, event_id, write_rev, read_rev)
        VALUES (?1, ?2, 0, ?3)
        ON CONFLICT(room_id, event_id) DO UPDATE SET
            read_rev = MAX(room_event_write_revs.read_rev, excluded.read_rev)
        "#,
        params![room_key, event_key, read_ticket],
    )
    .map_err(sql_err)?;
    Ok(())
}

fn bump_event_write_rev_on(
    conn: &Connection,
    room_key: &str,
    event_key: &str,
) -> DomainResult<i64> {
    let next = current_event_write_seq(conn)? + 1;
    conn.execute(
        r#"
        INSERT INTO kv_meta (key, value) VALUES ('message_write_rev_seq', ?1)
        ON CONFLICT(key) DO UPDATE SET value = excluded.value
        "#,
        params![next.to_string()],
    )
    .map_err(sql_err)?;
    conn.execute(
        r#"
        INSERT INTO room_event_write_revs (room_id, event_id, write_rev)
        VALUES (?1, ?2, ?3)
        ON CONFLICT(room_id, event_id) DO UPDATE SET write_rev = excluded.write_rev
        "#,
        params![room_key, event_key, next],
    )
    .map_err(sql_err)?;
    Ok(next)
}

fn ensure_column(conn: &Connection, table: &str, column: &str, spec: &str) -> DomainResult<()> {
    let mut stmt = conn
        .prepare(&format!("PRAGMA table_info({table})"))
        .map_err(sql_err)?;
    let exists = stmt
        .query_map([], |r| r.get::<_, String>(1))
        .map_err(sql_err)?
        .filter_map(Result::ok)
        .any(|name| name == column);
    if !exists {
        conn.execute(
            &format!("ALTER TABLE {table} ADD COLUMN {column} {spec}"),
            [],
        )
        .map_err(sql_err)?;
    }
    Ok(())
}

/// Advances `rooms.last_message_id` / `last_message_preview` / `last_message_ts_ms` from the
/// newest server-observed `.sent` message in `messages` when a foreground history/thread fetch
/// discovers a newer message than the cached preview (comparing against `prev_id`'s OWN verified
/// timestamp rather than an unrelated `sdk_ts_ms` / `recency_stamp` bump). Returns `Ok(true)` if
/// the room summary changed so callers emit `RoomsUpdated`.
fn refresh_room_preview_from_latest_sent_on(
    tx: &rusqlite::Transaction<'_>,
    room_id: RoomId,
) -> DomainResult<bool> {
    let room_key = room_id.0.to_string();
    let Some((raw_room, reset_cutoff_unverified)) = tx
        .query_row(
            "SELECT summary_json, reset_cutoff_unverified FROM rooms WHERE id = ?1",
            params![room_key],
            |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)? != 0)),
        )
        .optional()
        .map_err(sql_err)?
    else {
        return Ok(false);
    };
    if reset_cutoff_unverified {
        return Ok(false);
    }
    let Ok(mut room) = serde_json::from_str::<RoomSummary>(&raw_room) else {
        return Ok(false);
    };
    let Some(latest) = tx
        .query_row(
            "SELECT item_json FROM messages WHERE room_id = ?1 AND send_state = 'sent' AND server_ts_observed = 1 ORDER BY timestamp_ms DESC, id DESC LIMIT 1",
            params![room_key],
            |r| r.get::<_, String>(0),
        )
        .optional()
        .map_err(sql_err)?
        .and_then(|s| serde_json::from_str::<TimelineItem>(&s).ok())
    else {
        return Ok(false);
    };
    let prev_id = room.last_message_id;
    let prev_preview = room.last_message_preview.clone();
    let prev_ts = room.last_message_ts_ms;
    let prev_id_own_ts = match prev_id {
        Some(pid) => message_timestamp_on(tx, &room_key, pid)?,
        None => None,
    };
    let prev_compare_ts = prev_id_own_ts.or(prev_ts);
    let latest_beats_prev = match prev_compare_ts {
        Some(old_ts) => {
            latest.timestamp_ms > old_ts
                || (latest.timestamp_ms == old_ts && prev_id.is_none_or(|pid| latest.id.0 >= pid.0))
        }
        None => true,
    };
    let should_adopt = prev_id.is_none() || prev_id == Some(latest.id) || latest_beats_prev;
    if !should_adopt {
        return Ok(false);
    }
    let next_preview = preview_for_timeline_item(&latest);
    let next_ts = Some(prev_ts.map_or(latest.timestamp_ms, |t| t.max(latest.timestamp_ms)));
    if prev_id == Some(latest.id) && prev_preview == next_preview && prev_ts == next_ts {
        return Ok(false);
    }
    room.last_message_id = Some(latest.id);
    room.last_message_preview = next_preview;
    room.last_message_ts_ms = next_ts;
    let updated_json = serde_json::to_string(&room).map_err(ser_err)?;
    tx.execute(
        "UPDATE rooms SET last_message_ts_ms = ?1, summary_json = ?2, updated_at_ms = ?3 WHERE id = ?4",
        params![room.last_message_ts_ms, updated_json, now_ms(), room_key],
    )
    .map_err(sql_err)?;
    Ok(true)
}

fn preview_for_timeline_item(item: &TimelineItem) -> Option<String> {
    match &item.content {
        MessageContent::Text(body) => {
            alkemio_domain::format_preview_text(&body.plain, body.html.as_deref())
        }
        MessageContent::Image { caption, .. } => {
            let cap = caption
                .as_ref()
                .and_then(|b| alkemio_domain::format_preview_text(&b.plain, b.html.as_deref()));
            Some(match cap {
                Some(text) => format!("Photo: {text}"),
                None => "Photo".to_string(),
            })
        }
        MessageContent::Video { .. } => Some("Video".to_string()),
        MessageContent::Audio { is_voice_note, .. } => Some(if *is_voice_note {
            "Voice message".to_string()
        } else {
            "Audio".to_string()
        }),
        MessageContent::File { caption, media } => {
            let label = caption
                .as_ref()
                .and_then(|b| alkemio_domain::format_preview_text(&b.plain, b.html.as_deref()))
                .or_else(|| {
                    media
                        .filename
                        .as_deref()
                        .map(str::trim)
                        .filter(|s| !s.is_empty())
                        .map(str::to_string)
                });
            Some(match label {
                Some(name) => format!("File: {name}"),
                None => "File".to_string(),
            })
        }
        MessageContent::Call(c) => Some(c.display_text().to_string()),
        MessageContent::Redacted => None,
    }
}

fn apply_direct_peer_kind_on(conn: &Connection, room: &mut RoomSummary) -> DomainResult<()> {
    if room.kind != RoomKind::Direct {
        room.is_virtual_contributor = false;
        room.capabilities.can_reset_conversation = false;
        room.peer_presence = None;
        return Ok(());
    }
    let Some(peer_id) = room.direct_peer_id else {
        room.is_virtual_contributor = false;
        room.capabilities.can_reset_conversation = false;
        room.peer_presence = None;
        return Ok(());
    };
    let peer_key = peer_id.0.to_string();
    let kind: Option<Option<String>> = conn
        .query_row(
            "SELECT actor_kind FROM actor_profiles WHERE actor_id = ?1",
            params![&peer_key],
            |r| r.get(0),
        )
        .optional()
        .map_err(sql_err)?;
    let peer_kind = kind.flatten();
    let is_vc = peer_kind
        .as_deref()
        .is_some_and(|k| k.eq_ignore_ascii_case("virtual_contributor"));
    room.is_virtual_contributor = is_vc;
    room.capabilities.can_reset_conversation = is_vc;
    room.peer_presence = match peer_kind.as_deref() {
        Some(k) if !is_non_human_actor_kind(k) => {
            let raw_presence: Option<String> = conn
                .query_row(
                    "SELECT presence FROM actor_presence WHERE actor_id = ?1",
                    params![&peer_key],
                    |r| r.get(0),
                )
                .optional()
                .map_err(sql_err)?;
            Some(
                raw_presence
                    .as_deref()
                    .map(presence_from_db)
                    .unwrap_or(PresenceState::Offline),
            )
        }
        _ => None,
    };
    Ok(())
}

fn collect_room_outbox_media_paths_on(
    conn: &Connection,
    room_key: &str,
) -> DomainResult<Vec<String>> {
    let mut stmt = conn
        .prepare("SELECT payload_json FROM outbox WHERE room_id = ?1")
        .map_err(sql_err)?;
    let rows = stmt
        .query_map(params![room_key], |r| r.get::<_, String>(0))
        .map_err(sql_err)?;
    let mut paths = Vec::new();
    for row in rows {
        let raw = row.map_err(sql_err)?;
        if let Ok(OutboxPayload::Media { local_path, .. }) = serde_json::from_str(&raw) {
            paths.push(local_path);
        }
    }
    Ok(paths)
}

fn load_actor_profiles_on(
    conn: &Connection,
    actor_ids: &[ActorId],
) -> DomainResult<HashMap<ActorId, ObservedActorProfile>> {
    let mut map = HashMap::new();
    if actor_ids.is_empty() {
        return Ok(map);
    }
    let mut unique_ids: Vec<(ActorId, String)> = Vec::with_capacity(actor_ids.len());
    let mut seen = HashSet::with_capacity(actor_ids.len());
    for &actor_id in actor_ids {
        if seen.insert(actor_id) {
            unique_ids.push((actor_id, actor_id.0.to_string()));
        }
    }
    for chunk in unique_ids.chunks(200) {
        let placeholders = vec!["?"; chunk.len()].join(", ");
        let sql = format!(
            "SELECT actor_id, display_name, avatar_mxc FROM actor_profiles \
             WHERE actor_id IN ({placeholders})"
        );
        let mut stmt = conn.prepare(&sql).map_err(sql_err)?;
        let rows = stmt
            .query_map(
                rusqlite::params_from_iter(chunk.iter().map(|(_, s)| s.as_str())),
                |r| {
                    Ok((
                        r.get::<_, String>(0)?,
                        r.get::<_, Option<String>>(1)?,
                        r.get::<_, Option<String>>(2)?,
                    ))
                },
            )
            .map_err(sql_err)?;
        for row in rows {
            let (id_str, display_name, avatar_mxc) = row.map_err(sql_err)?;
            if let Ok(uuid) = Uuid::parse_str(&id_str) {
                let actor_id = ActorId(uuid);
                map.insert(
                    actor_id,
                    ObservedActorProfile {
                        actor_id,
                        display_name,
                        avatar_mxc,
                    },
                );
            }
        }
    }
    Ok(map)
}

fn hydrate_timeline_items_on(conn: &Connection, items: &mut [TimelineItem]) -> DomainResult<()> {
    if items.is_empty() {
        return Ok(());
    }
    // Resolve quoted reply authors strictly from `reply.target_message_id` (first within the
    // current slice, then batched via `messages` in SQLite). Never attribute `reply.sender_id`'s
    // decoder placeholder (which holds the replier's ID) as the quoted message author.
    let mut needed_reply_keys: HashSet<(RoomId, MessageId)> = HashSet::new();
    for item in items.iter() {
        if let Some(ref reply) = item.reply_to {
            needed_reply_keys.insert((item.room_id, reply.target_message_id));
        }
    }

    let mut resolved_reply_targets: HashMap<(RoomId, MessageId), (ActorId, Option<MessageBody>)> =
        HashMap::with_capacity(needed_reply_keys.len());
    if !needed_reply_keys.is_empty() {
        for item in items.iter() {
            let key = (item.room_id, item.id);
            if needed_reply_keys.contains(&key) {
                let target_body = match &item.content {
                    MessageContent::Text(b) => Some(b.clone()),
                    _ => None,
                };
                resolved_reply_targets.insert(key, (item.sender_id, target_body));
            }
        }
    }
    let mut missing_replies_by_room: HashMap<RoomId, Vec<MessageId>> = HashMap::new();
    for (room_id, target_id) in needed_reply_keys {
        if !resolved_reply_targets.contains_key(&(room_id, target_id)) {
            missing_replies_by_room
                .entry(room_id)
                .or_default()
                .push(target_id);
        }
    }
    for (room_id, target_ids) in missing_replies_by_room {
        let room_key = room_id.0.to_string();
        for chunk in target_ids.chunks(200) {
            let placeholders = vec!["?"; chunk.len()].join(", ");
            let sql = format!(
                "SELECT id, item_json FROM messages WHERE room_id = ?1 AND id IN ({placeholders})"
            );
            let mut stmt = conn.prepare(&sql).map_err(sql_err)?;
            let mut bind_values: Vec<String> = Vec::with_capacity(chunk.len() + 1);
            bind_values.push(room_key.clone());
            for mid in chunk {
                bind_values.push(mid.0.to_string());
            }
            let rows = stmt
                .query_map(rusqlite::params_from_iter(bind_values.iter()), |r| {
                    Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
                })
                .map_err(sql_err)?;
            for row in rows {
                let (id_str, json) = row.map_err(sql_err)?;
                if let (Ok(uuid), Ok(target_item)) = (
                    Uuid::parse_str(&id_str),
                    serde_json::from_str::<TimelineItem>(&json),
                ) {
                    let target_body = match target_item.content {
                        MessageContent::Text(b) => Some(b),
                        _ => None,
                    };
                    resolved_reply_targets.insert(
                        (room_id, MessageId(uuid)),
                        (target_item.sender_id, target_body),
                    );
                }
            }
        }
    }

    type CachedReactionRow = (String, MessageId, ActorId);
    let mut rxn_senders_by_target: HashMap<(RoomId, MessageId), Vec<CachedReactionRow>> =
        HashMap::new();
    let mut my_rxn_event_ids: HashSet<MessageId> = HashSet::new();
    let mut reacted_targets_by_room: HashMap<RoomId, Vec<MessageId>> = HashMap::new();
    let mut seen_reacted: HashSet<(RoomId, MessageId)> = HashSet::new();
    for item in items.iter() {
        if item.reactions.is_empty() {
            continue;
        }
        for rxn in &item.reactions {
            if let Some(my_id) = rxn.my_reaction_event_id {
                my_rxn_event_ids.insert(my_id);
            }
        }
        if seen_reacted.insert((item.room_id, item.id)) {
            reacted_targets_by_room
                .entry(item.room_id)
                .or_default()
                .push(item.id);
        }
    }
    for (room_id, target_ids) in reacted_targets_by_room {
        let room_key = room_id.0.to_string();
        for chunk in target_ids.chunks(200) {
            let placeholders = vec!["?"; chunk.len()].join(", ");
            let mut bind_values: Vec<String> = Vec::with_capacity(chunk.len() + 1);
            bind_values.push(room_key.clone());
            for mid in chunk {
                bind_values.push(mid.0.to_string());
            }

            let my_sql = format!(
                "SELECT m.reaction_event_id \
                 FROM room_my_reactions m \
                 LEFT JOIN room_redacted_events r \
                     ON r.room_id = m.room_id AND r.event_id = m.reaction_event_id \
                 WHERE m.room_id = ?1 AND m.target_event_id IN ({placeholders}) AND r.event_id IS NULL"
            );
            let mut my_stmt = conn.prepare(&my_sql).map_err(sql_err)?;
            let my_rows = my_stmt
                .query_map(rusqlite::params_from_iter(bind_values.iter()), |r| {
                    r.get::<_, String>(0)
                })
                .map_err(sql_err)?;
            for id_str in my_rows.filter_map(Result::ok) {
                if let Ok(u) = Uuid::parse_str(&id_str) {
                    my_rxn_event_ids.insert(MessageId(u));
                }
            }

            let rxn_sql = format!(
                "SELECT s.target_event_id, s.emoji_key, s.reaction_event_id, s.sender_id \
                 FROM room_reaction_senders s \
                 LEFT JOIN room_redacted_events r \
                     ON r.room_id = s.room_id AND r.event_id = s.reaction_event_id \
                 WHERE s.room_id = ?1 AND s.target_event_id IN ({placeholders}) AND r.event_id IS NULL \
                 ORDER BY s.timestamp_ms ASC, s.reaction_event_id ASC"
            );
            let mut rxn_stmt = conn.prepare(&rxn_sql).map_err(sql_err)?;
            let rows = rxn_stmt
                .query_map(rusqlite::params_from_iter(bind_values.iter()), |r| {
                    Ok((
                        r.get::<_, String>(0)?,
                        r.get::<_, String>(1)?,
                        r.get::<_, String>(2)?,
                        r.get::<_, String>(3)?,
                    ))
                })
                .map_err(sql_err)?;
            for (target_str, emoji, rxn_str, sender_str) in rows.filter_map(Result::ok) {
                if let (Ok(target_u), Ok(rxn_u), Ok(sender_u)) = (
                    Uuid::parse_str(&target_str),
                    Uuid::parse_str(&rxn_str),
                    Uuid::parse_str(&sender_str),
                ) {
                    rxn_senders_by_target
                        .entry((room_id, MessageId(target_u)))
                        .or_default()
                        .push((emoji, MessageId(rxn_u), ActorId(sender_u)));
                }
            }
        }
    }

    let mut actor_ids = Vec::with_capacity(items.len() + resolved_reply_targets.len());
    for item in items.iter() {
        actor_ids.push(item.sender_id);
    }
    actor_ids.extend(resolved_reply_targets.values().map(|(author, _)| *author));
    for entries in rxn_senders_by_target.values() {
        for (_, _, sender_id) in entries {
            actor_ids.push(*sender_id);
        }
    }
    let profiles = load_actor_profiles_on(conn, &actor_ids)?;
    let actor_kinds = load_actor_kinds_for_ids_on(conn, &actor_ids)?;

    for item in items.iter_mut() {
        if let Some(profile) = profiles.get(&item.sender_id) {
            if profile.display_name.is_some() {
                item.sender_name = profile.display_name.clone();
            }
            if profile.avatar_mxc.is_some() {
                item.sender_avatar_mxc = profile.avatar_mxc.clone();
            }
        }
        item.sender_is_virtual_contributor = actor_kinds
            .get(&item.sender_id)
            .is_some_and(|k| k.eq_ignore_ascii_case("virtual_contributor"));
        let sender_seed = item.sender_id.0.to_string();
        let label = item
            .sender_name
            .as_deref()
            .filter(|s| !s.trim().is_empty())
            .unwrap_or(&sender_seed);
        item.sender_avatar_monogram = compute_avatar_monogram(label);
        item.sender_avatar_color_index = compute_avatar_color_index(&sender_seed);

        let reply_body_opt = match &item.content {
            MessageContent::Text(b) => Some(b),
            _ => None,
        };
        if let Some(ref mut reply) = item.reply_to
            && let Some((author_id, target_body)) =
                resolved_reply_targets.get(&(item.room_id, reply.target_message_id))
        {
            reply.sender_id = *author_id;
            if let Some(profile) = profiles.get(author_id)
                && profile.display_name.is_some()
            {
                reply.sender_name = profile.display_name.clone();
            }
            if let (Some(rb), Some(tb)) = (reply_body_opt, target_body.as_ref()) {
                if let Some(excerpt) = extract_reply_quote_excerpt(rb, tb) {
                    reply.snippet = excerpt.clone();
                    reply.quoted_excerpt = Some(excerpt);
                } else if reply.snippet.is_empty()
                    && let Some(preview) = format_preview_text(&tb.plain, tb.html.as_deref())
                {
                    reply.snippet = preview;
                }
            }
        }

        if !item.reactions.is_empty() {
            let target_entries = rxn_senders_by_target.get(&(item.room_id, item.id));
            let self_actor_id: Option<ActorId> = target_entries.and_then(|entries| {
                entries.iter().find_map(|(_, rxn_id, sender_id)| {
                    if my_rxn_event_ids.contains(rxn_id) {
                        Some(*sender_id)
                    } else {
                        None
                    }
                })
            });
            for rxn in &mut item.reactions {
                let cap = (rxn.count as usize).min(3);
                let mut preview: Vec<String> = Vec::with_capacity(cap);
                if cap > 0 {
                    if rxn.reacted_by_me {
                        preview.push("You".to_string());
                    }
                    if let Some(entries) = target_entries {
                        let mut seen_senders: HashSet<ActorId> = HashSet::new();
                        if rxn.reacted_by_me
                            && let Some(me) = self_actor_id
                        {
                            seen_senders.insert(me);
                        }
                        for (emoji, rxn_id, sender_id) in entries {
                            if preview.len() >= cap {
                                break;
                            }
                            if emoji != &rxn.key || my_rxn_event_ids.contains(rxn_id) {
                                continue;
                            }
                            if !seen_senders.insert(*sender_id) {
                                continue;
                            }
                            if let Some(name) = profiles
                                .get(sender_id)
                                .and_then(|p| p.display_name.as_deref())
                                .map(str::trim)
                                .filter(|s| !s.is_empty())
                            {
                                preview.push(name.to_string());
                            }
                        }
                    }
                }
                rxn.preview_senders = preview;
            }
        }
    }
    Ok(())
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

fn sql_err(err: rusqlite::Error) -> DomainError {
    if let rusqlite::Error::SqliteFailure(ffi_err, _) = &err
        && (ffi_err.extended_code == rusqlite::ffi::SQLITE_CONSTRAINT_COMMITHOOK
            || ffi_err.code == rusqlite::ErrorCode::OperationInterrupted)
    {
        return DomainError::Unavailable("local store retired by sign-out or shutdown".into());
    }
    DomainError::Storage(format!("sqlite error: {err}"))
}

fn ser_err(err: serde_json::Error) -> DomainError {
    DomainError::Storage(format!("json serialization error: {err}"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use alkemio_domain::{ActorId, Mentions, MessageBody, MessageContent, RoomCapabilities};

    fn sample_room(id: Uuid, kind: RoomKind, pinned: bool, ts: i64, unread: u32) -> RoomSummary {
        RoomSummary {
            id: RoomId(id),
            matrix_room_id: format!("!{id}:alkem.io"),
            kind,
            title: format!("Room {ts}"),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: String::new(),
            avatar_color_index: 0,
            unread_count: unread,
            highlight_count: 0,
            last_message_id: None,
            last_message_preview: None,
            last_message_ts_ms: Some(ts),
            typing_actors: vec![],
            typing_names: vec![],
            is_pinned: pinned,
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
            capabilities: RoomCapabilities::default(),
        }
    }

    fn sample_echo(room_id: RoomId, echo_id: MessageId, text: &str) -> TimelineItem {
        TimelineItem {
            id: echo_id,
            matrix_event_id: format!("${}", echo_id.0),
            room_id,
            sender_id: ActorId(Uuid::new_v4()),
            sender_name: None,
            sender_avatar_mxc: None,
            sender_avatar_monogram: String::new(),
            sender_avatar_color_index: 0,
            sender_is_virtual_contributor: false,
            timestamp_ms: 1000,
            content: MessageContent::Text(MessageBody {
                plain: text.into(),
                html: None,
                mentions: Mentions::default(),
            }),
            is_edited: false,
            reply_to: None,
            thread_root_id: None,
            thread_summary: None,
            reactions: vec![],
            send_state: SendState::LocalEcho,
            local_echo_id: None,
            server_ts_observed: false,
        }
    }

    fn sample_sent(room_id: RoomId, id: MessageId, text: &str) -> TimelineItem {
        TimelineItem {
            send_state: SendState::Sent,
            ..sample_echo(room_id, id, text)
        }
    }

    #[test]
    fn conversations_sort_pinned_then_recency_and_attach_drafts() {
        let tmp = tempfile::tempdir().unwrap();
        let store = LocalStore::open(tmp.path(), 1024 * 1024).unwrap();

        let r_old_pinned = Uuid::new_v4();
        let r_newest = Uuid::new_v4();
        let r_space_updates = Uuid::new_v4();

        store
            .upsert_room(&sample_room(r_old_pinned, RoomKind::Direct, true, 100, 0))
            .unwrap();
        store
            .upsert_room(&sample_room(r_newest, RoomKind::Group, false, 500, 3))
            .unwrap();
        store
            .upsert_room(&sample_room(
                r_space_updates,
                RoomKind::Updates,
                false,
                900,
                5,
            ))
            .unwrap();

        store
            .save_draft(&Draft {
                room_id: RoomId(r_newest),
                text: "WIP reply".into(),
                reply_to_message_id: None,
                thread_root_id: None,
                editing_message_id: None,
                updated_at_ms: 600,
            })
            .unwrap();

        let all = store.list_conversations(&ChatFilter::All, false).unwrap();
        assert_eq!(all.len(), 2);
        assert_eq!(all[0].id, RoomId(r_old_pinned));
        assert_eq!(all[1].id, RoomId(r_newest));
        assert_eq!(all[1].draft_text.as_deref(), Some("WIP reply"));

        let unread = store
            .list_conversations(&ChatFilter::Unread, false)
            .unwrap();
        assert_eq!(unread.len(), 1);
        assert_eq!(unread[0].id, RoomId(r_newest));
    }

    #[test]
    fn outbox_atomic_claim_fail_retry_cancel_and_promotion() {
        let tmp = tempfile::tempdir().unwrap();
        let store = LocalStore::open(tmp.path(), 1024 * 1024).unwrap();

        let room_id = RoomId(Uuid::new_v4());
        let echo_id = MessageId(Uuid::new_v4());
        let server_id = MessageId(Uuid::new_v4());
        let txn_id = Uuid::new_v4();

        let echo = sample_echo(room_id, echo_id, "hello");
        let item = OutboxItem {
            txn_id,
            room_id,
            local_echo_id: echo_id,
            payload: OutboxPayload::Text {
                body: MessageBody {
                    plain: "hello".into(),
                    html: None,
                    mentions: Mentions::default(),
                },
                reply_to: None,
                thread_root: None,
            },
            state: OutboxState::Pending,
            attempts: 0,
            last_error: None,
            created_at_ms: 1000,
        };
        store.enqueue_outbox_with_echo(&item, &echo, true).unwrap();

        // First claim wins with attempt 1; second claim returns None.
        let claim1 = store.claim_outbox_item(txn_id).unwrap().unwrap();
        assert_eq!(claim1, 1);
        assert!(store.claim_outbox_item(txn_id).unwrap().is_none());

        // Cannot cancel OR retry while in flight (`sending`).
        assert!(store.cancel_outbox_with_echo(txn_id).is_err());
        assert!(store.retry_outbox_with_echo(txn_id).is_err());

        // Stale claim ownership fails completion without mutating messages.
        let mut confirmed = echo.clone();
        confirmed.id = server_id;
        confirmed.matrix_event_id = format!("${}", server_id.0);
        confirmed.send_state = SendState::Sent;
        assert!(
            !store
                .complete_outbox_with_confirmed(txn_id, 999, echo_id, &confirmed)
                .unwrap()
        );
        assert_eq!(
            store.list_timeline(room_id, None, 10).unwrap()[0].id,
            echo_id
        );

        // Failure transitions BOTH outbox and timeline echo to Failed.
        assert!(
            store
                .mark_outbox_failed_with_echo(txn_id, claim1, echo_id, "timeout")
                .unwrap()
        );
        let tl = store.list_timeline(room_id, None, 10).unwrap();
        assert_eq!(tl[0].send_state, SendState::Failed);

        // Retry via `local_echo_id` transitions BOTH back to Pending / LocalEcho.
        assert_eq!(
            store.retry_outbox_with_echo(echo_id.0).unwrap(),
            Some(room_id)
        );
        let tl = store.list_timeline(room_id, None, 10).unwrap();
        assert_eq!(tl[0].send_state, SendState::LocalEcho);

        // Claim attempt 2 and atomically complete + promote.
        let claim2 = store.claim_outbox_item(txn_id).unwrap().unwrap();
        assert_eq!(claim2, 2);
        assert!(
            store
                .complete_outbox_with_confirmed(txn_id, claim2, echo_id, &confirmed)
                .unwrap()
        );

        let tl = store.list_timeline(room_id, None, 10).unwrap();
        assert_eq!(tl.len(), 1);
        assert_eq!(tl[0].id, server_id);
        assert_eq!(tl[0].send_state, SendState::Sent);
        assert_eq!(tl[0].local_echo_id, Some(echo_id));
        assert!(
            !tl[0].server_ts_observed,
            "outbox-promoted row carries client clock until server sync observes it"
        );
        assert!(store.list_outbox_for_room(room_id).unwrap().is_empty());

        // Subsequent server sync/edit upsert with `local_echo_id: None` must preserve `Some(echo_id)`
        // AND flip `server_ts_observed` to `true`!
        let mut server_resync = confirmed.clone();
        server_resync.local_echo_id = None;
        server_resync.timestamp_ms += 500;
        store.upsert_messages_batch(&[server_resync]).unwrap();
        let tl_after_resync = store.list_timeline(room_id, None, 10).unwrap();
        assert_eq!(tl_after_resync[0].local_echo_id, Some(echo_id));
        assert!(
            tl_after_resync[0].server_ts_observed,
            "server sync upsert must mark server_ts_observed = true"
        );

        // Server-observed-first path: sync inserts `server_id2` before `complete_outbox_with_confirmed`.
        let txn_id2 = Uuid::new_v4();
        let echo_id2 = MessageId(Uuid::new_v4());
        let server_id2 = MessageId(Uuid::new_v4());
        let echo2 = sample_echo(room_id, echo_id2, "sync-first");
        let item2 = OutboxItem {
            txn_id: txn_id2,
            room_id,
            local_echo_id: echo_id2,
            payload: OutboxPayload::Text {
                body: MessageBody {
                    plain: "sync-first".into(),
                    html: None,
                    mentions: Mentions::default(),
                },
                reply_to: None,
                thread_root: None,
            },
            state: OutboxState::Pending,
            attempts: 0,
            last_error: None,
            created_at_ms: 2000,
        };
        store
            .enqueue_outbox_with_echo(&item2, &echo2, true)
            .unwrap();
        let claim_sync_first = store.claim_outbox_item(txn_id2).unwrap().unwrap();
        let mut server_first = echo2.clone();
        server_first.id = server_id2;
        server_first.matrix_event_id = format!("${}", server_id2.0);
        server_first.send_state = SendState::Sent;
        server_first.local_echo_id = None;
        store
            .upsert_messages_batch(&[server_first.clone()])
            .unwrap();
        assert!(
            store
                .complete_outbox_with_confirmed(txn_id2, claim_sync_first, echo_id2, &server_first)
                .unwrap()
        );
        let tl_sync_first = store.list_timeline(room_id, None, 10).unwrap();
        let synced_row = tl_sync_first.iter().find(|it| it.id == server_id2).unwrap();
        assert_eq!(synced_row.local_echo_id, Some(echo_id2));
        assert!(tl_sync_first.iter().all(|it| it.id != echo_id2));

        // Cancelling a pending item prevents any subsequent claim and removes its echo.
        let txn2 = Uuid::new_v4();
        let echo2_id = MessageId(Uuid::new_v4());
        let echo2 = sample_echo(room_id, echo2_id, "cancel me");
        let mut item2 = item;
        item2.txn_id = txn2;
        item2.local_echo_id = echo2_id;
        store
            .enqueue_outbox_with_echo(&item2, &echo2, false)
            .unwrap();
        assert!(store.cancel_outbox_with_echo(echo2_id.0).unwrap().is_some());
        assert!(store.claim_outbox_item(txn2).unwrap().is_none());
        let tl_after_cancel = store.list_timeline(room_id, None, 10).unwrap();
        assert_eq!(tl_after_cancel.len(), 2);
        assert!(tl_after_cancel.iter().all(|it| it.id != echo2_id));
    }

    #[test]
    fn sync_rooms_removes_departed_rooms_and_get_message_finds_any_cached_event() {
        let tmp = tempfile::tempdir().unwrap();
        let store = LocalStore::open(tmp.path(), 1024 * 1024).unwrap();

        let room_stay = Uuid::new_v4();
        let room_leave = Uuid::new_v4();

        store
            .sync_rooms(&[
                sample_room(room_stay, RoomKind::Direct, false, 100, 0),
                sample_room(room_leave, RoomKind::Group, false, 200, 0),
            ])
            .unwrap();
        assert_eq!(
            store
                .list_conversations(&ChatFilter::All, false)
                .unwrap()
                .len(),
            2
        );
        // Departing `room_leave` must remove it from Chats.
        assert_eq!(
            store
                .sync_rooms(&[sample_room(room_stay, RoomKind::Direct, false, 100, 0)])
                .unwrap(),
            1
        );
        let remaining = store.list_conversations(&ChatFilter::All, false).unwrap();
        assert_eq!(remaining.len(), 1);
        assert_eq!(remaining[0].id, RoomId(room_stay));

        // Direct O(1) lookup by `(room_id, message_id)` works for both top-level and deep thread replies.
        let top_id = MessageId(Uuid::new_v4());
        let reply_id = MessageId(Uuid::new_v4());
        store
            .upsert_message(&sample_echo(RoomId(room_stay), top_id, "root"))
            .unwrap();
        let mut reply = sample_echo(RoomId(room_stay), reply_id, "deep thread reply");
        reply.thread_root_id = Some(top_id);
        store.upsert_message(&reply).unwrap();

        assert_eq!(
            store
                .get_message(RoomId(room_stay), top_id)
                .unwrap()
                .unwrap()
                .id,
            top_id
        );
        assert_eq!(
            store
                .get_message(RoomId(room_stay), reply_id)
                .unwrap()
                .unwrap()
                .id,
            reply_id
        );
        assert!(
            store
                .get_message(RoomId(room_leave), top_id)
                .unwrap()
                .is_none()
        );

        // Atomic staging publishes complete bytes via `.part` + `rename` and sweeps orphans.
        let src = tmp.path().join("photo.png");
        fs::write(&src, b"png-bytes").unwrap();
        let txn = Uuid::new_v4();
        let staged = store
            .stage_outbox_media(txn, src.to_str().unwrap())
            .unwrap();
        assert_eq!(fs::read(&staged).unwrap(), b"png-bytes");
        assert!(
            !tmp.path()
                .join("outbox-media")
                .join(format!("{txn}.part"))
                .exists()
        );
        store.reclaim_orphaned_outbox_media();
        assert!(!Path::new(&staged).exists());
    }

    #[test]
    fn hierarchy_scope_handles_deep_chains_and_detects_cycles() {
        let tmp = tempfile::tempdir().unwrap();
        let store = LocalStore::open(tmp.path(), 1024 * 1024).unwrap();

        // 20-level valid hierarchy must NOT be silently truncated at 16 hops.
        let mut parent = None;
        let mut last = Uuid::new_v4();
        for depth in 0..20 {
            let id = Uuid::new_v4();
            store
                .upsert_hierarchy_node(&HierarchyNode {
                    id,
                    parent_id: parent,
                    kind: if depth == 0 {
                        ContainerKind::Space
                    } else {
                        ContainerKind::Subspace
                    },
                    title: format!("Level {depth}"),
                    avatar_mxc: None,
                    unread_count: 0,
                    mention_count: 0,
                    child_container_ids: vec![],
                    child_room_ids: vec![],
                })
                .unwrap();
            parent = Some(id);
            last = id;
        }
        let deep = store.load_hierarchy_scope(Some(last)).unwrap();
        assert_eq!(deep.breadcrumb.len(), 20);
        assert_eq!(deep.breadcrumb[0].title, "Level 0");
        assert_eq!(deep.breadcrumb[19].title, "Level 19");

        // Cyclic parent pointers must terminate cleanly without repeating nodes.
        let a = Uuid::new_v4();
        let b = Uuid::new_v4();
        store
            .upsert_hierarchy_node(&HierarchyNode {
                id: a,
                parent_id: Some(b),
                kind: ContainerKind::Space,
                title: "A".into(),
                avatar_mxc: None,
                unread_count: 0,
                mention_count: 0,
                child_container_ids: vec![],
                child_room_ids: vec![],
            })
            .unwrap();
        store
            .upsert_hierarchy_node(&HierarchyNode {
                id: b,
                parent_id: Some(a),
                kind: ContainerKind::Subspace,
                title: "B".into(),
                avatar_mxc: None,
                unread_count: 0,
                mention_count: 0,
                child_container_ids: vec![],
                child_room_ids: vec![],
            })
            .unwrap();
        let cyc = store.load_hierarchy_scope(Some(a)).unwrap();
        assert_eq!(cyc.breadcrumb.len(), 2);
    }

    #[test]
    fn media_cache_evicts_older_lru_and_never_self_evicts_oversized_download() {
        let tmp = tempfile::tempdir().unwrap();
        let store = LocalStore::open(tmp.path(), 100).unwrap();

        let p1 = store
            .put_cached_media("mxc://alkem.io/1", MediaVariant::Original, &[1u8; 60])
            .unwrap();
        std::thread::sleep(std::time::Duration::from_millis(2));
        // Single file larger than 100-byte cache budget must evict older entries
        // while still returning a valid existing path for itself.
        let p_big = store
            .put_cached_media("mxc://alkem.io/big", MediaVariant::Original, &[9u8; 150])
            .unwrap();

        assert!(!p1.exists());
        assert!(p_big.exists());
        assert_eq!(fs::read(&p_big).unwrap().len(), 150);
    }

    #[test]
    fn direct_reaction_mutation_never_clears_pending_room_reconcile() {
        let tmp = tempfile::tempdir().unwrap();
        let store = LocalStore::open(tmp.path(), 1024 * 1024).unwrap();
        let room_id = RoomId(Uuid::new_v4());
        let event_id = MessageId(Uuid::new_v4());
        let actor_id = alkemio_domain::ActorId(Uuid::new_v4());

        store
            .upsert_room(&RoomSummary {
                id: room_id,
                matrix_room_id: format!("!{}:alkem.io", room_id.0),
                kind: RoomKind::Direct,
                title: "Peer".into(),
                topic: None,
                avatar_mxc: None,
                avatar_monogram: String::new(),
                avatar_color_index: 0,
                unread_count: 1,
                highlight_count: 0,
                last_message_id: None,
                last_message_preview: None,
                last_message_ts_ms: None,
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

        // Sliding Sync marked room dirty for pending room-wide history (`needs_reconcile = 1`).
        store.mark_rooms_dirty(&[room_id]).unwrap();

        // Foreground reaction toggle reserves & commits a direct refresh for `event_id`.
        let reservation = store.reserve_event_mutation(room_id, event_id).unwrap();
        let committed = store
            .upsert_message_from_direct_mutation(
                &TimelineItem {
                    id: event_id,
                    matrix_event_id: format!("${}", event_id.0),
                    room_id,
                    sender_id: actor_id,
                    sender_name: Some("Alice".into()),
                    sender_avatar_mxc: None,
                    sender_avatar_monogram: String::new(),
                    sender_avatar_color_index: 0,
                    sender_is_virtual_contributor: false,
                    timestamp_ms: 1000,
                    content: MessageContent::Text(alkemio_domain::MessageBody {
                        plain: "reacted".into(),
                        html: None,
                        mentions: alkemio_domain::Mentions::default(),
                    }),
                    is_edited: false,
                    reply_to: None,
                    thread_root_id: None,
                    thread_summary: None,
                    reactions: vec![],
                    send_state: SendState::Sent,
                    local_echo_id: None,
                    server_ts_observed: true,
                },
                None,
                reservation,
            )
            .unwrap();
        assert!(committed);

        // Pending room-wide history reconciliation (`needs_reconcile = 1`) MUST remain intact,
        // while the target-specific `room_dirty_targets` entry was cleanly cleared!
        let snap = store
            .snapshot_dirty_room(room_id)
            .unwrap()
            .expect("room must remain dirty for pending room-wide history");
        assert!(snap.dirty_targets.is_empty());
        assert_eq!(store.list_dirty_rooms().unwrap(), vec![room_id]);

        // ABA regression: a stale reconcile capturing reservation #1 (rev 1) MUST NOT delete a
        // subsequent reservation #2 (rev > 1) re-inserted after reservation #1 was committed & deleted!
        let res1 = store.reserve_event_mutation(room_id, event_id).unwrap();
        let stale_snap = store.snapshot_dirty_room(room_id).unwrap().unwrap();
        assert_eq!(
            stale_snap.dirty_targets,
            vec![(event_id, res1.target_dirty_rev)]
        );
        // First reaction refresh commits and deletes row with `res1.target_dirty_rev`.
        assert!(
            store
                .upsert_message_from_direct_mutation(
                    &TimelineItem {
                        id: event_id,
                        matrix_event_id: format!("${}", event_id.0),
                        room_id,
                        sender_id: actor_id,
                        sender_name: Some("Alice".into()),
                        sender_avatar_mxc: None,
                        sender_avatar_monogram: String::new(),
                        sender_avatar_color_index: 0,
                        sender_is_virtual_contributor: false,
                        timestamp_ms: 1000,
                        content: MessageContent::Text(alkemio_domain::MessageBody {
                            plain: "reacted 1".into(),
                            html: None,
                            mentions: alkemio_domain::Mentions::default(),
                        }),
                        is_edited: false,
                        reply_to: None,
                        thread_root_id: None,
                        thread_summary: None,
                        reactions: vec![],
                        send_state: SendState::Sent,
                        local_echo_id: None,
                        server_ts_observed: true,
                    },
                    None,
                    res1,
                )
                .unwrap()
        );
        // Second reaction reserves again (simulating a cancelled second refresh); its rev MUST exceed `res1.target_dirty_rev`!
        let res2 = store.reserve_event_mutation(room_id, event_id).unwrap();
        assert!(res2.target_dirty_rev > res1.target_dirty_rev);
        // Stale reconcile commits with `stale_snap` (holding `res1.target_dirty_rev`) -> MUST NOT delete `res2`!
        let _ = store
            .complete_room_reconcile(RoomReconcileCommit {
                room_id,
                items: &[],
                event_timestamps: &[],
                missing_events: &[],
                rechecked_fully_read: FullyReadRecheckOutcome::NotRequested,
                relation_links: &[],
                redacted_reactions: &[],
                newest_event_id: None,
                expected_fence: Some((stale_snap.membership_gen, stale_snap.dirty_rev)),
                max_event_write_seq: Some(stale_snap.event_write_seq),
                cleared_targets: &stale_snap.dirty_targets,
            })
            .unwrap();
        assert_eq!(store.list_dirty_targets(room_id).unwrap(), vec![event_id]);
    }

    #[test]
    fn mute_fully_read_peer_receipts_and_url_preview_cache_persist_cleanly() {
        let tmp = tempfile::tempdir().unwrap();
        let store = LocalStore::open(tmp.path(), 1024 * 1024).unwrap();
        let room_uuid = Uuid::new_v4();
        let room_id = RoomId(room_uuid);
        let msg1 = MessageId(Uuid::new_v4());
        let msg2 = MessageId(Uuid::new_v4());

        store
            .sync_rooms(&[sample_room(room_uuid, RoomKind::Direct, false, 2000, 3)])
            .unwrap();

        // 1. Local mute survives subsequent Sliding Sync ticks (`is_muted: false` from server).
        let muted = store.set_room_muted(room_id, true).unwrap().unwrap();
        assert!(muted.is_muted);
        store
            .sync_rooms(&[sample_room(room_uuid, RoomKind::Direct, false, 2500, 4)])
            .unwrap();
        assert!(store.get_room(room_id).unwrap().unwrap().is_muted);

        // 2. Peer read receipt arriving BEFORE message hydration resolves timestamp once
        //    messages hydrate, and never regresses to an older message!
        let updated = store
            .record_peer_read_receipts(room_id, &[msg2])
            .unwrap()
            .unwrap();
        assert_eq!(updated.peer_read_event_id, Some(msg2));
        assert_eq!(updated.peer_read_up_to_ts_ms, None);

        let item1 = TimelineItem {
            timestamp_ms: 1000,
            ..sample_sent(room_id, msg1, "first")
        };
        let item2 = TimelineItem {
            timestamp_ms: 2000,
            ..sample_sent(room_id, msg2, "second")
        };
        let (_, summary_changed) = store.upsert_messages_batch(&[item1, item2]).unwrap();
        assert!(summary_changed);
        let after_hydrate = store.get_room(room_id).unwrap().unwrap();
        assert_eq!(after_hydrate.peer_read_event_id, Some(msg2));
        assert_eq!(after_hydrate.peer_read_up_to_ts_ms, Some(2000));

        // Older receipt from another group member (`msg1`, ts=1000) MUST NOT regress watermark!
        assert!(
            store
                .record_peer_read_receipts(room_id, &[msg1])
                .unwrap()
                .is_none()
        );
        assert_eq!(
            store
                .get_room(room_id)
                .unwrap()
                .unwrap()
                .peer_read_up_to_ts_ms,
            Some(2000)
        );

        // 3. `set_room_fully_read` clears unread count & advances `fully_read_event_id`, and a
        //    stale sync tick carrying older `msg1` MUST NOT regress it back from `msg2`!
        // 3. Peer receipt for an UNCACHED newer message (`msg3`, ts=3000) arriving AFTER `msg2`
        //    already established `peer_read_up_to_ts_ms = 2000` MUST be retained in
        //    `room_pending_receipts` and advance the watermark once `msg3` hydrates!
        let msg3 = MessageId(Uuid::new_v4());
        assert!(
            store
                .record_peer_read_receipts(room_id, &[msg3])
                .unwrap()
                .is_none()
        );
        let item3 = TimelineItem {
            timestamp_ms: 3000,
            ..sample_sent(room_id, msg3, "third")
        };
        let (_, hydrated_msg3) = store.upsert_messages_batch(&[item3]).unwrap();
        assert!(hydrated_msg3);
        let after_msg3 = store.get_room(room_id).unwrap().unwrap();
        assert_eq!(after_msg3.peer_read_event_id, Some(msg3));
        assert_eq!(after_msg3.peer_read_up_to_ts_ms, Some(3000));

        // 4. `set_room_fully_read` clears unread ONLY when it covers the latest message; a delayed
        //    `mark_read` for older `msg2` after newer `msg3` arrived MUST preserve unread_count!
        let mut newer_sync_room = sample_room(room_uuid, RoomKind::Direct, false, 3000, 2);
        newer_sync_room.last_message_id = Some(msg3);
        newer_sync_room.highlight_count = 1;
        store.sync_rooms(&[newer_sync_room]).unwrap();

        let partial_read = store
            .set_room_fully_read(room_id, msg2, Some(msg2))
            .unwrap()
            .unwrap();
        assert_eq!(partial_read.fully_read_event_id, Some(msg2));
        assert_eq!(
            partial_read.unread_count, 2,
            "marking older msg2 read must not hide newer unread msg3"
        );
        assert_eq!(partial_read.highlight_count, 1);

        // Marking latest `msg3` read advances `fully_read_event_id` AND clears unread counts.
        let full_read = store
            .set_room_fully_read(room_id, msg3, Some(msg3))
            .unwrap()
            .unwrap();
        assert_eq!(full_read.fully_read_event_id, Some(msg3));
        assert_eq!(full_read.unread_count, 0);
        assert_eq!(full_read.highlight_count, 0);

        // A stale sync tick carrying uncached older `msg0` MUST NOT overwrite `msg3` (deferred
        // in `room_pending_receipts`, then rejected once `msg0` hydrates with ts=500)!
        let msg0 = MessageId(Uuid::new_v4());
        let mut stale_sync_room = sample_room(room_uuid, RoomKind::Direct, false, 3000, 0);
        stale_sync_room.fully_read_event_id = Some(msg0);
        store.sync_rooms(&[stale_sync_room]).unwrap();
        assert_eq!(
            store
                .get_room(room_id)
                .unwrap()
                .unwrap()
                .fully_read_event_id,
            Some(msg3)
        );
        let item0 = TimelineItem {
            timestamp_ms: 500,
            ..sample_sent(room_id, msg0, "zero")
        };
        let (_, _) = store.upsert_messages_batch(&[item0]).unwrap();
        assert_eq!(
            store
                .get_room(room_id)
                .unwrap()
                .unwrap()
                .fully_read_event_id,
            Some(msg3)
        );

        // Uncached existing marker (`other_device_newer`, ts=9000) MUST NOT be blindly overwritten
        // by non-authoritative `set_room_fully_read(latest_cached, ts=5000)`: it defers and enqueues
        // the uncached anchor into `room_dirty_targets` so reconciliation resolves true order!
        // Meanwhile, authoritative `set_room_fully_read_authoritative` (from `GET .../m.fully_read`)
        // adopts the server's exact marker immediately.
        let room_ancient_uuid = Uuid::new_v4();
        let room_ancient = RoomId(room_ancient_uuid);
        let uncached_anchor = MessageId(Uuid::new_v4());
        let latest_cached = MessageId(Uuid::new_v4());
        let mut ancient_room = sample_room(room_ancient_uuid, RoomKind::Direct, false, 5000, 3);
        ancient_room.fully_read_event_id = Some(uncached_anchor);
        ancient_room.last_message_id = Some(latest_cached);
        store.sync_rooms(&[ancient_room]).unwrap();
        let latest_item = TimelineItem {
            timestamp_ms: 5000,
            ..sample_sent(room_ancient, latest_cached, "latest cached")
        };
        let (_, _) = store.upsert_messages_batch(&[latest_item]).unwrap();
        let deferred = store
            .set_room_fully_read(room_ancient, latest_cached, Some(latest_cached))
            .unwrap()
            .unwrap();
        // `m.fully_read` defers until `uncached_anchor` hydrates, while the confirmed `m.read`
        // receipt (`latest_cached`, ts=5000) clears unread counts immediately and independently!
        assert_eq!(deferred.fully_read_event_id, Some(uncached_anchor));
        assert_eq!(deferred.unread_count, 0);
        assert!(
            store
                .list_dirty_targets(room_ancient)
                .unwrap()
                .contains(&uncached_anchor),
            "uncached anchor must be enqueued in room_dirty_targets for timestamp resolution"
        );
        // Once the uncached anchor hydrates as OLDER (ts=1000), `latest_cached` (ts=5000) wins!
        let old_anchor_item = TimelineItem {
            timestamp_ms: 1000,
            ..sample_sent(room_ancient, uncached_anchor, "ancient anchor")
        };
        let (_, resolved_on_hydrate) = store.upsert_messages_batch(&[old_anchor_item]).unwrap();
        assert!(resolved_on_hydrate);
        let hydrated_ancient = store.get_room(room_ancient).unwrap().unwrap();
        assert_eq!(hydrated_ancient.fully_read_event_id, Some(latest_cached));
        assert_eq!(hydrated_ancient.unread_count, 0);
        // A delayed out-of-order `set_room_fully_read(uncached_anchor, ...)` MUST NOT regress
        // `fully_read_event_id` back from `latest_cached`!
        let delayed_older_res = store
            .set_room_fully_read(room_ancient, uncached_anchor, Some(uncached_anchor))
            .unwrap()
            .unwrap();
        assert_eq!(delayed_older_res.fully_read_event_id, Some(latest_cached));

        // Contract with `server-go/internal/adapter/postgres/native_sync_unread_test.go:111`:
        // Setting `m.fully_read` to the latest event via sync WITHOUT a local `m.read` receipt
        // MUST preserve server-computed `unread_count` and `highlight_count`!
        let room_sync_only_uuid = Uuid::new_v4();
        let room_sync_only = RoomId(room_sync_only_uuid);
        let sync_latest = MessageId(Uuid::new_v4());
        let mut sync_only_room = sample_room(room_sync_only_uuid, RoomKind::Direct, false, 5000, 4);
        sync_only_room.highlight_count = 2;
        sync_only_room.fully_read_event_id = Some(sync_latest);
        sync_only_room.last_message_id = Some(sync_latest);
        store.sync_rooms(&[sync_only_room]).unwrap();
        let after_sync_only = store.get_room(room_sync_only).unwrap().unwrap();
        assert_eq!(after_sync_only.fully_read_event_id, Some(sync_latest));
        assert_eq!(
            after_sync_only.unread_count, 4,
            "m.fully_read from sync without local m.read must never erase server unread counts"
        );
        assert_eq!(after_sync_only.highlight_count, 2);

        // Legacy upgrade safety: a pre-upgrade `room_pending_receipts` row with
        // `kind = 'fully_read', clear_unread = 1` MUST stay marker-only when hydrated — never
        // promoted into `local_read_receipt_ts_ms` and never erasing server unread counts!
        let legacy_room_uuid = Uuid::new_v4();
        let legacy_room_id = RoomId(legacy_room_uuid);
        let legacy_old = MessageId(Uuid::new_v4());
        let legacy_new = MessageId(Uuid::new_v4());
        let mut legacy_room = sample_room(legacy_room_uuid, RoomKind::Direct, false, 5000, 4);
        legacy_room.highlight_count = 2;
        legacy_room.fully_read_event_id = Some(legacy_old);
        legacy_room.last_message_id = Some(legacy_new);
        store.sync_rooms(&[legacy_room.clone()]).unwrap();
        let _ = store
            .upsert_messages_batch(&[TimelineItem {
                timestamp_ms: 1000,
                ..sample_sent(legacy_room_id, legacy_old, "legacy old")
            }])
            .unwrap();
        {
            let conn = store.lock().unwrap();
            conn.execute(
                "INSERT INTO room_pending_receipts (room_id, kind, event_id, clear_unread)
                 VALUES (?1, 'fully_read', ?2, 1)",
                params![legacy_room_uuid.to_string(), legacy_new.0.to_string()],
            )
            .unwrap();
        }
        let (_, legacy_resolved) = store
            .upsert_messages_batch(&[TimelineItem {
                timestamp_ms: 5000,
                ..sample_sent(legacy_room_id, legacy_new, "legacy new")
            }])
            .unwrap();
        assert!(legacy_resolved);
        let after_legacy = store.get_room(legacy_room_id).unwrap().unwrap();
        assert_eq!(after_legacy.fully_read_event_id, Some(legacy_new));
        assert_eq!(
            after_legacy.unread_count, 4,
            "legacy fully_read row must not clear unread counts"
        );
        assert_eq!(after_legacy.highlight_count, 2);
        // Subsequent sync must also keep server unread counts (no unverified receipt watermark).
        store.sync_rooms(&[legacy_room]).unwrap();
        let after_legacy_sync = store.get_room(legacy_room_id).unwrap().unwrap();
        assert_eq!(after_legacy_sync.unread_count, 4);
        assert_eq!(after_legacy_sync.highlight_count, 2);

        // An uncached REDACTED old anchor (`redacted_anchor`, ts=1000) skipped by `messages` MUST
        // persist its timestamp in `room_event_timestamps` so pending newer `fully_read` (`ts=5000`)
        // resolves immediately on reconcile; meanwhile the confirmed `m.read` receipt on cached
        // `newer_marker` clears unread counts immediately and independently!
        let room_redacted_uuid = Uuid::new_v4();
        let room_redacted = RoomId(room_redacted_uuid);
        let redacted_anchor = MessageId(Uuid::new_v4());
        let newer_marker = MessageId(Uuid::new_v4());
        let mut r_room = sample_room(room_redacted_uuid, RoomKind::Direct, false, 5000, 2);
        r_room.highlight_count = 1;
        r_room.fully_read_event_id = Some(redacted_anchor);
        r_room.last_message_id = Some(newer_marker);
        store.sync_rooms(&[r_room]).unwrap();
        let newer_item = TimelineItem {
            timestamp_ms: 5000,
            ..sample_sent(room_redacted, newer_marker, "newer visible")
        };
        let (_, _) = store.upsert_messages_batch(&[newer_item]).unwrap();
        // `m.fully_read` defers because `redacted_anchor` is uncached, while verified `m.read`
        // (`newer_marker`, ts=5000) records `local_read_receipt_ts_ms` and clears unread counts!
        let _ = store
            .set_room_fully_read(room_redacted, newer_marker, Some(newer_marker))
            .unwrap();
        let before_resolve = store.get_room(room_redacted).unwrap().unwrap();
        assert_eq!(before_resolve.fully_read_event_id, Some(redacted_anchor));
        assert_eq!(before_resolve.unread_count, 0);
        assert_eq!(before_resolve.highlight_count, 0);
        // Reconcile fetches the redacted anchor with `timestamp_ms = 1000` (skipped from `messages`!).
        let redacted_item = TimelineItem {
            id: redacted_anchor,
            matrix_event_id: format!("${}", redacted_anchor.0),
            room_id: room_redacted,
            sender_id: ActorId(Uuid::new_v4()),
            sender_name: None,
            sender_avatar_mxc: None,
            sender_avatar_monogram: String::new(),
            sender_avatar_color_index: 0,
            sender_is_virtual_contributor: false,
            timestamp_ms: 1000,
            content: MessageContent::Redacted,
            is_edited: false,
            reply_to: None,
            thread_root_id: None,
            thread_summary: None,
            reactions: vec![],
            send_state: SendState::Sent,
            local_echo_id: None,
            server_ts_observed: true,
        };
        let (_, resolved) = store.upsert_messages_batch(&[redacted_item]).unwrap();
        assert!(resolved);
        assert!(
            store
                .get_message(room_redacted, redacted_anchor)
                .unwrap()
                .is_none()
        );
        let after_resolve = store.get_room(room_redacted).unwrap().unwrap();
        assert_eq!(after_resolve.fully_read_event_id, Some(newer_marker));
        assert_eq!(after_resolve.fully_read_up_to_ts_ms, Some(5000));
        assert_eq!(after_resolve.unread_count, 0);
        assert_eq!(after_resolve.highlight_count, 0);
        assert!(
            !store
                .list_conversations(&ChatFilter::Unread, false)
                .unwrap()
                .iter()
                .any(|r| r.id == room_redacted),
            "rooms.unread_count column must be cleared on verified local read receipt"
        );

        // Delayed Sliding Sync snapshot with stale positive unread/highlight counts at `ts=5000`
        // MUST NOT resurrect unread counts once our own `m.read` receipt confirmed `ts=5000`.
        let mut stale_sync = sample_room(room_redacted_uuid, RoomKind::Direct, false, 5000, 3);
        stale_sync.highlight_count = 2;
        stale_sync.fully_read_event_id = Some(redacted_anchor);
        stale_sync.last_message_id = Some(newer_marker);
        store.sync_rooms(&[stale_sync]).unwrap();
        let after_stale = store.get_room(room_redacted).unwrap().unwrap();
        assert_eq!(after_stale.fully_read_event_id, Some(newer_marker));
        assert_eq!(after_stale.unread_count, 0);
        assert_eq!(after_stale.highlight_count, 0);

        // A snapshot retaining preview ID `newer_marker` (ts=5000) while reporting a NEWER room
        // activity timestamp (`ts=5500 > 5000`) MUST preserve unread/highlight counts!
        let mut stale_preview_newer_ts =
            sample_room(room_redacted_uuid, RoomKind::Direct, false, 5500, 1);
        stale_preview_newer_ts.highlight_count = 1;
        stale_preview_newer_ts.fully_read_event_id = Some(newer_marker);
        stale_preview_newer_ts.last_message_id = Some(newer_marker);
        store.sync_rooms(&[stale_preview_newer_ts]).unwrap();
        let after_newer_ts = store.get_room(room_redacted).unwrap().unwrap();
        assert_eq!(
            after_newer_ts.unread_count, 1,
            "matching preview ID must not override newer room activity timestamp"
        );
        assert_eq!(after_newer_ts.highlight_count, 1);
        // Re-sending `set_room_fully_read(newer_marker)` (ts=5000) while room activity is ts=5500
        // must also preserve unread counts.
        let still_unread = store
            .set_room_fully_read(room_redacted, newer_marker, Some(newer_marker))
            .unwrap()
            .unwrap();
        assert_eq!(still_unread.unread_count, 1);
        assert_eq!(still_unread.highlight_count, 1);

        // A genuinely newer message (`ts=6000 > 5000`) arriving in Sliding Sync MUST still surface
        // positive unread/highlight counts because our receipt (`ts=5000`) does not cover it.
        let even_newer = MessageId(Uuid::new_v4());
        let mut fresh_unread = sample_room(room_redacted_uuid, RoomKind::Direct, false, 6000, 1);
        fresh_unread.highlight_count = 1;
        fresh_unread.fully_read_event_id = Some(newer_marker);
        fresh_unread.last_message_id = Some(even_newer);
        store.sync_rooms(&[fresh_unread]).unwrap();
        let after_fresh = store.get_room(room_redacted).unwrap().unwrap();
        assert_eq!(after_fresh.fully_read_event_id, Some(newer_marker));
        assert_eq!(after_fresh.unread_count, 1);
        assert_eq!(after_fresh.highlight_count, 1);

        // An uncached REDACTED receipt target (`redacted_receipt`, ts=5000) defers via
        // `kind = 'local_read'` and clears `unread_count` / `highlight_count` as soon as
        // reconciliation hydrates its timestamp into `room_event_timestamps` (without a second
        // `set_room_fully_read`)!
        let room_deferred_rcpt_uuid = Uuid::new_v4();
        let room_deferred_rcpt = RoomId(room_deferred_rcpt_uuid);
        let redacted_receipt = MessageId(Uuid::new_v4());
        let mut d_room = sample_room(room_deferred_rcpt_uuid, RoomKind::Direct, false, 5000, 3);
        d_room.highlight_count = 2;
        d_room.last_message_id = Some(redacted_receipt);
        store.sync_rooms(&[d_room]).unwrap();
        let _ = store
            .set_room_fully_read(room_deferred_rcpt, redacted_receipt, Some(redacted_receipt))
            .unwrap();
        let before_rcpt_hydrate = store.get_room(room_deferred_rcpt).unwrap().unwrap();
        assert_eq!(before_rcpt_hydrate.unread_count, 3);
        assert_eq!(before_rcpt_hydrate.highlight_count, 2);
        let redacted_rcpt_item = TimelineItem {
            id: redacted_receipt,
            matrix_event_id: format!("${}", redacted_receipt.0),
            room_id: room_deferred_rcpt,
            sender_id: ActorId(Uuid::new_v4()),
            sender_name: None,
            sender_avatar_mxc: None,
            sender_avatar_monogram: String::new(),
            sender_avatar_color_index: 0,
            sender_is_virtual_contributor: false,
            timestamp_ms: 5000,
            content: MessageContent::Redacted,
            is_edited: false,
            reply_to: None,
            thread_root_id: None,
            thread_summary: None,
            reactions: vec![],
            send_state: SendState::Sent,
            local_echo_id: None,
            server_ts_observed: true,
        };
        let (_, rcpt_resolved) = store.upsert_messages_batch(&[redacted_rcpt_item]).unwrap();
        assert!(rcpt_resolved);
        let after_rcpt_hydrate = store.get_room(room_deferred_rcpt).unwrap().unwrap();
        assert_eq!(after_rcpt_hydrate.unread_count, 0);
        assert_eq!(after_rcpt_hydrate.highlight_count, 0);
        assert!(
            !store
                .list_conversations(&ChatFilter::Unread, false)
                .unwrap()
                .iter()
                .any(|r| r.id == room_deferred_rcpt)
        );

        // An uncached receipt on a room whose `last_message_ts_ms` is `None` clears unread
        // immediately AND STILL queues `kind = 'local_read'` so hydrating the event populates
        // `local_read_receipt_ts_ms` and blocks delayed sync snapshots from resurrecting unread!
        let room_nots_uuid = Uuid::new_v4();
        let room_nots = RoomId(room_nots_uuid);
        let nots_receipt = MessageId(Uuid::new_v4());
        let mut nots_room = sample_room(room_nots_uuid, RoomKind::Direct, false, 0, 2);
        nots_room.last_message_ts_ms = None;
        nots_room.last_message_id = Some(nots_receipt);
        store.sync_rooms(&[nots_room]).unwrap();
        let immediate_clear = store
            .set_room_fully_read(room_nots, nots_receipt, Some(nots_receipt))
            .unwrap()
            .unwrap();
        assert_eq!(immediate_clear.unread_count, 0);
        // Hydrate `nots_receipt` at `ts=4000`, resolving `local_read_receipt_ts_ms = 4000`.
        let (_, _) = store
            .upsert_messages_batch(&[TimelineItem {
                timestamp_ms: 4000,
                ..sample_sent(room_nots, nots_receipt, "hydrated no-ts receipt")
            }])
            .unwrap();
        // Delayed sync snapshot at `ts=4000` with stale `unread_count = 2` MUST be suppressed!
        let mut stale_nots_sync = sample_room(room_nots_uuid, RoomKind::Direct, false, 4000, 2);
        stale_nots_sync.last_message_id = Some(nots_receipt);
        store.sync_rooms(&[stale_nots_sync]).unwrap();
        assert_eq!(
            store.get_room(room_nots).unwrap().unwrap().unread_count,
            0,
            "resolved local_read_receipt_ts_ms must suppress delayed sync even after immediate no-ts clear"
        );

        // Redacted read marker `C` (ts=3000, omitted from `messages`) between cached `B` (ts=2000)
        // and unread `D` (ts=4000) MUST expose `fully_read_up_to_ts_ms = Some(3000)` so UI shells
        // place the "Unread Messages" divider cleanly before `D` without guessing!
        let room_rmark_uuid = Uuid::new_v4();
        let room_rmark = RoomId(room_rmark_uuid);
        let ev_b = MessageId(Uuid::new_v4());
        let ev_c = MessageId(Uuid::new_v4());
        let ev_d = MessageId(Uuid::new_v4());
        let mut rmark_room = sample_room(room_rmark_uuid, RoomKind::Direct, false, 2000, 0);
        rmark_room.fully_read_event_id = Some(ev_b);
        rmark_room.last_message_id = Some(ev_b);
        store.sync_rooms(&[rmark_room]).unwrap();
        let (_, _) = store
            .upsert_messages_batch(&[TimelineItem {
                timestamp_ms: 2000,
                ..sample_sent(room_rmark, ev_b, "B")
            }])
            .unwrap();
        assert_eq!(
            store
                .get_room(room_rmark)
                .unwrap()
                .unwrap()
                .fully_read_up_to_ts_ms,
            Some(2000)
        );
        // Another device reads through redacted `C` while `D` remains unread.
        let mut rmark_adv = sample_room(room_rmark_uuid, RoomKind::Direct, false, 4000, 1);
        rmark_adv.fully_read_event_id = Some(ev_c);
        rmark_adv.last_message_id = Some(ev_d);
        store.sync_rooms(&[rmark_adv]).unwrap();
        // Hydrate redacted `C` (ts=3000, skipped from `messages`) and visible `D` (ts=4000).
        let redacted_c = TimelineItem {
            id: ev_c,
            matrix_event_id: format!("${}", ev_c.0),
            room_id: room_rmark,
            sender_id: ActorId(Uuid::new_v4()),
            sender_name: None,
            sender_avatar_mxc: None,
            sender_avatar_monogram: String::new(),
            sender_avatar_color_index: 0,
            sender_is_virtual_contributor: false,
            timestamp_ms: 3000,
            content: MessageContent::Redacted,
            is_edited: false,
            reply_to: None,
            thread_root_id: None,
            thread_summary: None,
            reactions: vec![],
            send_state: SendState::Sent,
            local_echo_id: None,
            server_ts_observed: true,
        };
        let visible_d = TimelineItem {
            timestamp_ms: 4000,
            ..sample_sent(room_rmark, ev_d, "D")
        };
        let (_, rmark_resolved) = store
            .upsert_messages_batch(&[redacted_c, visible_d])
            .unwrap();
        assert!(rmark_resolved);
        let after_rmark = store.get_room(room_rmark).unwrap().unwrap();
        assert_eq!(after_rmark.fully_read_event_id, Some(ev_c));
        assert_eq!(after_rmark.fully_read_up_to_ts_ms, Some(3000));
        assert_eq!(after_rmark.unread_count, 1);

        // First-sight (cold room with no prior SQLite row) whose `m.fully_read` marker sits
        // outside the initial history page MUST immediately enqueue that marker in
        // `room_dirty_targets` so background reconciliation resolves `fully_read_up_to_ts_ms`!
        let cold_room_uuid = Uuid::new_v4();
        let cold_room_id = RoomId(cold_room_uuid);
        let cold_old_marker = MessageId(Uuid::new_v4());
        let cold_recent_msg = MessageId(Uuid::new_v4());
        let mut cold_room = sample_room(cold_room_uuid, RoomKind::Direct, false, 9000, 5);
        cold_room.fully_read_event_id = Some(cold_old_marker);
        cold_room.last_message_id = Some(cold_recent_msg);
        store.sync_rooms(&[cold_room]).unwrap();
        assert!(
            store
                .list_dirty_targets(cold_room_id)
                .unwrap()
                .contains(&cold_old_marker),
            "first-sight uncached fully_read marker must be queued in room_dirty_targets"
        );
        // Initial history page contains only recent message (`ts=9000`), not `cold_old_marker`.
        let (_, _) = store
            .upsert_messages_batch(&[TimelineItem {
                timestamp_ms: 9000,
                ..sample_sent(cold_room_id, cold_recent_msg, "recent page item")
            }])
            .unwrap();
        assert_eq!(
            store
                .get_room(cold_room_id)
                .unwrap()
                .unwrap()
                .fully_read_up_to_ts_ms,
            None
        );
        // Dirty-target fetch resolves `cold_old_marker` (`ts=1500`) and populates timestamp!
        let (_, cold_resolved) = store
            .upsert_messages_batch(&[TimelineItem {
                timestamp_ms: 1500,
                ..sample_sent(cold_room_id, cold_old_marker, "out-of-window marker")
            }])
            .unwrap();
        assert!(cold_resolved);
        let after_cold = store.get_room(cold_room_id).unwrap().unwrap();
        assert_eq!(after_cold.fully_read_event_id, Some(cold_old_marker));
        assert_eq!(after_cold.fully_read_up_to_ts_ms, Some(1500));

        // Pre-upgrade persisted room (saved with an unchanged out-of-window marker and
        // `fully_read_up_to_ts_ms = None`, no `room_dirty_targets`) MUST enqueue the marker on
        // its next sync AND resolve `fully_read_up_to_ts_ms` even if the fetched target is a
        // non-message event (e.g. `m.reaction`, persisted solely via `event_timestamps`)!
        let upgrade_room_uuid = Uuid::new_v4();
        let upgrade_room_id = RoomId(upgrade_room_uuid);
        let rxn_marker = MessageId(Uuid::new_v4());
        let mut pre_upgrade_room = sample_room(upgrade_room_uuid, RoomKind::Direct, false, 9000, 2);
        pre_upgrade_room.fully_read_event_id = Some(rxn_marker);
        pre_upgrade_room.fully_read_up_to_ts_ms = None;
        store.upsert_room(&pre_upgrade_room).unwrap();
        assert!(
            store
                .list_dirty_targets(upgrade_room_id)
                .unwrap()
                .is_empty()
        );
        // Next sync carries the exact same unchanged marker ID -> must still enqueue lookup!
        store.sync_rooms(&[pre_upgrade_room.clone()]).unwrap();
        assert_eq!(
            store.list_dirty_targets(upgrade_room_id).unwrap(),
            vec![rxn_marker]
        );
        // Reconcile resolves `rxn_marker` via `event_timestamps` alone (no `TimelineItem`).
        let snap = store.snapshot_dirty_room(upgrade_room_id).unwrap().unwrap();
        let outcome = store
            .complete_room_reconcile(RoomReconcileCommit {
                room_id: upgrade_room_id,
                items: &[],
                event_timestamps: &[(rxn_marker, 3500)],
                missing_events: &[],
                rechecked_fully_read: FullyReadRecheckOutcome::NotRequested,
                relation_links: &[],
                redacted_reactions: &[],
                newest_event_id: None,
                expected_fence: Some((snap.membership_gen, snap.dirty_rev)),
                max_event_write_seq: Some(snap.event_write_seq),
                cleared_targets: &snap.dirty_targets,
            })
            .unwrap();
        assert_eq!(
            outcome,
            ReconcileCommitOutcome::Committed {
                summary_updated: true
            }
        );
        let after_upgrade = store.get_room(upgrade_room_id).unwrap().unwrap();
        assert_eq!(after_upgrade.fully_read_event_id, Some(rxn_marker));
        assert_eq!(after_upgrade.fully_read_up_to_ts_ms, Some(3500));
        assert!(
            store
                .list_dirty_targets(upgrade_room_id)
                .unwrap()
                .is_empty()
        );
        // Subsequent sync sees `resolved.is_some()` and does not re-queue.
        store.sync_rooms(&[pre_upgrade_room]).unwrap();
        assert!(
            store
                .list_dirty_targets(upgrade_room_id)
                .unwrap()
                .is_empty()
        );

        // A permanently missing 404 marker `A` NEVER gets blindly overwritten by either a
        // delayed HTTP GET OR a replayed Sliding Sync snapshot. Instead, any distinct candidate
        // `(A, X)` schedules ONE deduped causally fresh `GET .../account_data/m.fully_read`
        // probe (`needs_fully_read_recheck`), which advances via CAS ONLY when the server
        // authoritatively reports a newer marker `C` (even if sync skipped `A` completely:
        // `B -> HTTP A(404) -> sync C`)!
        let inv_uuid = Uuid::new_v4();
        let inv_id = RoomId(inv_uuid);
        let older_b = MessageId(Uuid::new_v4());
        let missing_a = MessageId(Uuid::new_v4());
        let newer_c = MessageId(Uuid::new_v4());
        let concurrent_d = MessageId(Uuid::new_v4());

        // 1. Sync tick 1 sees `older_b` (`ts=2000`), then HTTP installs `missing_a` (uncached).
        let mut inv_room = sample_room(inv_uuid, RoomKind::Direct, false, 6000, 1);
        inv_room.fully_read_event_id = None;
        store.sync_rooms(&[inv_room.clone()]).unwrap();
        let (_, _) = store
            .upsert_messages_batch(&[
                TimelineItem {
                    timestamp_ms: 2000,
                    ..sample_sent(inv_id, older_b, "older B")
                },
                TimelineItem {
                    timestamp_ms: 6000,
                    ..sample_sent(inv_id, newer_c, "newer C")
                },
                TimelineItem {
                    timestamp_ms: 7000,
                    ..sample_sent(inv_id, concurrent_d, "concurrent D")
                },
            ])
            .unwrap();
        let _ = store.set_room_fully_read(inv_id, missing_a, None).unwrap();
        // `/event/missing_a` settles as 404 while fresh GET confirms server is still at `missing_a`.
        let inv_snap = store.snapshot_dirty_room(inv_id).unwrap().unwrap();
        let _ = store
            .complete_room_reconcile(RoomReconcileCommit {
                room_id: inv_id,
                items: &[],
                event_timestamps: &[],
                missing_events: &[missing_a],
                rechecked_fully_read: FullyReadRecheckOutcome::Confirmed {
                    expected_prev: Some(missing_a),
                    server_marker: Some(missing_a),
                },
                relation_links: &[],
                redacted_reactions: &[],
                newest_event_id: None,
                expected_fence: Some((inv_snap.membership_gen, inv_snap.dirty_rev)),
                max_event_write_seq: Some(inv_snap.event_write_seq),
                cleared_targets: &inv_snap.dirty_targets,
            })
            .unwrap();
        assert!(store.list_dirty_rooms().unwrap().is_empty());

        // 2. Sync replays stale cached `older_b` -> does NOT overwrite `missing_a`, schedules ONE
        //    causally fresh recheck probe, and never re-queues `/event/missing_a`!
        let mut sync_b = inv_room.clone();
        sync_b.fully_read_event_id = Some(older_b);
        store.sync_rooms(&[sync_b.clone()]).unwrap();
        assert_eq!(
            store.get_room(inv_id).unwrap().unwrap().fully_read_event_id,
            Some(missing_a)
        );
        assert!(store.list_dirty_targets(inv_id).unwrap().is_empty());
        let recheck_b_snap = store.snapshot_dirty_room(inv_id).unwrap().unwrap();
        assert!(recheck_b_snap.needs_fully_read_recheck);
        // Fresh GET confirms server is STILL at `missing_a` -> clears `needs_fully_read_recheck`.
        let _ = store
            .apply_fully_read_recheck(
                inv_id,
                recheck_b_snap.membership_gen,
                recheck_b_snap.recheck_rev,
                FullyReadRecheckOutcome::Confirmed {
                    expected_prev: Some(missing_a),
                    server_marker: Some(missing_a),
                },
            )
            .unwrap();
        assert!(store.list_dirty_rooms().unwrap().is_empty());
        assert!(!store.has_fully_read_recheck_rooms().unwrap());
        // Repeated replays of `older_b` (or delayed GET returning `older_b`) are deduped -> ZERO new probes!
        store.sync_rooms(&[sync_b]).unwrap();
        let _ = store.set_room_fully_read(inv_id, older_b, None).unwrap();
        assert!(
            store.list_dirty_rooms().unwrap().is_empty()
                && !store.has_fully_read_recheck_rooms().unwrap(),
            "repeated stale candidate B against 404 A must be deduped"
        );

        // 3. Sync skips intermediate `missing_a` completely (`B -> C` in sync while `A` was only
        //    observed via HTTP!) -> schedules ONE fresh recheck probe; fresh GET returns `newer_c`
        //    -> CAS advances cleanly to `newer_c` (`fully_read_up_to_ts_ms = 6000`)!
        let mut sync_c = inv_room;
        sync_c.fully_read_event_id = Some(newer_c);
        store.sync_rooms(&[sync_c]).unwrap();
        let recheck_c_snap = store.snapshot_dirty_room(inv_id).unwrap().unwrap();
        assert!(recheck_c_snap.needs_fully_read_recheck);
        let c_outcome = store
            .apply_fully_read_recheck(
                inv_id,
                recheck_c_snap.membership_gen,
                recheck_c_snap.recheck_rev,
                FullyReadRecheckOutcome::Confirmed {
                    expected_prev: Some(missing_a),
                    server_marker: Some(newer_c),
                },
            )
            .unwrap();
        assert_eq!(
            c_outcome,
            FullyReadRecheckCommitOutcome::Committed {
                summary_updated: true,
                queued_timeline_work: false,
            }
        );
        let after_c = store.get_room(inv_id).unwrap().unwrap();
        assert_eq!(after_c.fully_read_event_id, Some(newer_c));
        assert_eq!(after_c.fully_read_up_to_ts_ms, Some(6000));
        assert!(store.list_dirty_rooms().unwrap().is_empty());
        assert!(!store.has_fully_read_recheck_rooms().unwrap());

        // 4. CAS safety: if concurrent `set_room_fully_read(concurrent_d, ts=7000)` moved the
        //    marker past `newer_c` while an older recheck GET returning `newer_c` was in flight,
        //    the stale recheck MUST NOT overwrite `concurrent_d`!
        let _ = store
            .set_room_fully_read(inv_id, concurrent_d, None)
            .unwrap();
        let _ = store
            .complete_room_reconcile(RoomReconcileCommit {
                room_id: inv_id,
                items: &[],
                event_timestamps: &[],
                missing_events: &[],
                rechecked_fully_read: FullyReadRecheckOutcome::Confirmed {
                    expected_prev: Some(missing_a),
                    server_marker: Some(newer_c),
                },
                relation_links: &[],
                redacted_reactions: &[],
                newest_event_id: None,
                expected_fence: None,
                max_event_write_seq: None,
                cleared_targets: &[],
            })
            .unwrap();
        let after_cas = store.get_room(inv_id).unwrap().unwrap();
        assert_eq!(after_cas.fully_read_event_id, Some(concurrent_d));
        assert_eq!(after_cas.fully_read_up_to_ts_ms, Some(7000));

        // 5. Both stored marker `both_a` AND incoming candidate `both_c` are 404 -> comparison
        //    MUST still schedule a recheck probe, and an empty/404 probe response (`None`) MUST
        //    release the dedupe entry so seeing `both_c` again after recovery schedules a fresh
        //    probe that confirms `both_c`!
        let both_uuid = Uuid::new_v4();
        let both_id = RoomId(both_uuid);
        let both_a = MessageId(Uuid::new_v4());
        let both_c = MessageId(Uuid::new_v4());
        let mut both_room = sample_room(both_uuid, RoomKind::Direct, false, 8000, 1);
        both_room.fully_read_event_id = Some(both_a);
        store.sync_rooms(&[both_room.clone()]).unwrap();
        let both_snap = store.snapshot_dirty_room(both_id).unwrap().unwrap();
        let _ = store
            .complete_room_reconcile(RoomReconcileCommit {
                room_id: both_id,
                items: &[],
                event_timestamps: &[],
                missing_events: &[both_a, both_c],
                rechecked_fully_read: FullyReadRecheckOutcome::Confirmed {
                    expected_prev: Some(both_a),
                    server_marker: Some(both_a),
                },
                relation_links: &[],
                redacted_reactions: &[],
                newest_event_id: None,
                expected_fence: Some((both_snap.membership_gen, both_snap.dirty_rev)),
                max_event_write_seq: Some(both_snap.event_write_seq),
                cleared_targets: &both_snap.dirty_targets,
            })
            .unwrap();
        // Incoming 404 candidate `both_c` against 404 `both_a` schedules a probe!
        let mut both_room_c = both_room;
        both_room_c.fully_read_event_id = Some(both_c);
        store.sync_rooms(&[both_room_c.clone()]).unwrap();
        let empty_probe_snap = store.snapshot_dirty_room(both_id).unwrap().unwrap();
        assert!(empty_probe_snap.needs_fully_read_recheck);
        // Empty/404 probe (`None`) clears flag AND releases dedupe entry for `both_a`.
        let _ = store
            .apply_fully_read_recheck(
                both_id,
                empty_probe_snap.membership_gen,
                empty_probe_snap.recheck_rev,
                FullyReadRecheckOutcome::Confirmed {
                    expected_prev: Some(both_a),
                    server_marker: None,
                },
            )
            .unwrap();
        assert!(store.list_dirty_rooms().unwrap().is_empty());
        assert!(!store.has_fully_read_recheck_rooms().unwrap());
        // Seeing `both_c` again after endpoint recovery schedules a fresh probe!
        store.sync_rooms(&[both_room_c]).unwrap();
        let recovered_snap = store.snapshot_dirty_room(both_id).unwrap().unwrap();
        assert!(recovered_snap.needs_fully_read_recheck);
        let _ = store
            .apply_fully_read_recheck(
                both_id,
                recovered_snap.membership_gen,
                recovered_snap.recheck_rev,
                FullyReadRecheckOutcome::Confirmed {
                    expected_prev: Some(both_a),
                    server_marker: Some(both_c),
                },
            )
            .unwrap();
        assert_eq!(
            store
                .get_room(both_id)
                .unwrap()
                .unwrap()
                .fully_read_event_id,
            Some(both_c)
        );

        // 6. Probe-only state (`needs_reconcile = 0`, no dirty targets,
        //    `needs_fully_read_recheck = 1`) MUST report `has_fully_read_recheck_rooms() == true`
        //    while keeping `has_dirty_rooms() == false` (independent of timeline reconciliation),
        //    AND `clear_room_sync_state_if_gen` (history 403/404 cleanup) MUST release
        //    `room_rechecked_markers` so replaying the same candidate after access recovers
        //    schedules a fresh probe!
        let recov_uuid = Uuid::new_v4();
        let recov_id = RoomId(recov_uuid);
        let recov_a = MessageId(Uuid::new_v4());
        let recov_c = MessageId(Uuid::new_v4());
        let mut recov_room = sample_room(recov_uuid, RoomKind::Direct, false, 8100, 1);
        recov_room.fully_read_event_id = Some(recov_a);
        store.sync_rooms(&[recov_room.clone()]).unwrap();
        let recov_snap = store.snapshot_dirty_room(recov_id).unwrap().unwrap();
        let _ = store
            .complete_room_reconcile(RoomReconcileCommit {
                room_id: recov_id,
                items: &[],
                event_timestamps: &[],
                missing_events: &[recov_a],
                rechecked_fully_read: FullyReadRecheckOutcome::Confirmed {
                    expected_prev: Some(recov_a),
                    server_marker: Some(recov_a),
                },
                relation_links: &[],
                redacted_reactions: &[],
                newest_event_id: None,
                expected_fence: Some((recov_snap.membership_gen, recov_snap.dirty_rev)),
                max_event_write_seq: Some(recov_snap.event_write_seq),
                cleared_targets: &recov_snap.dirty_targets,
            })
            .unwrap();
        assert!(!store.has_dirty_rooms().unwrap());
        assert!(!store.has_fully_read_recheck_rooms().unwrap());
        let mut recov_room_c = recov_room;
        recov_room_c.fully_read_event_id = Some(recov_c);
        store.sync_rooms(&[recov_room_c.clone()]).unwrap();
        assert!(
            !store.has_dirty_rooms().unwrap(),
            "probe-only recheck must stay decoupled from timeline dirty-room reconciliation"
        );
        assert!(
            store.has_fully_read_recheck_rooms().unwrap(),
            "probe-only needs_fully_read_recheck=1 must report has_fully_read_recheck_rooms()==true"
        );
        assert_eq!(
            store.list_fully_read_recheck_rooms().unwrap(),
            vec![recov_id]
        );
        // Simulate history 403/404 cleanup before the probe runs.
        let before_403 = store.snapshot_dirty_room(recov_id).unwrap().unwrap();
        assert!(
            store
                .clear_room_sync_state_if_gen(
                    recov_id,
                    before_403.membership_gen,
                    before_403.dirty_rev,
                    before_403.recheck_rev,
                    &before_403.dirty_targets,
                )
                .unwrap()
        );
        assert!(!store.has_fully_read_recheck_rooms().unwrap());
        // After access recovers, replaying the SAME candidate `recov_c` MUST schedule a fresh
        // probe with a strictly larger `recheck_rev` so a stale probe from BEFORE cleanup cannot
        // clear the replacement flag!
        store.sync_rooms(&[recov_room_c]).unwrap();
        assert!(
            store.has_fully_read_recheck_rooms().unwrap(),
            "clear_room_sync_state_if_gen must clear room_rechecked_markers so candidate retries"
        );
        let after_403 = store.snapshot_dirty_room(recov_id).unwrap().unwrap();
        assert!(after_403.needs_fully_read_recheck);
        assert!(
            after_403.recheck_rev > before_403.recheck_rev,
            "recheck_rev must stay globally monotonic across 403/404 cleanup"
        );
        // Stale probe response carrying `before_403.recheck_rev` MUST be rejected and MUST leave
        // the replacement probe pending!
        assert_eq!(
            store
                .apply_fully_read_recheck(
                    recov_id,
                    before_403.membership_gen,
                    before_403.recheck_rev,
                    FullyReadRecheckOutcome::Confirmed {
                        expected_prev: Some(recov_a),
                        server_marker: Some(recov_a),
                    },
                )
                .unwrap(),
            FullyReadRecheckCommitOutcome::RejectedStale
        );
        assert!(
            store.has_fully_read_recheck_rooms().unwrap(),
            "stale pre-cleanup probe must not clear replacement needs_fully_read_recheck"
        );

        // 5. URL preview cache: positive hit, negative hit, and expiration.
        let url = "https://alkem.io/messenger";
        assert_eq!(store.get_cached_url_preview(url).unwrap(), None);
        let preview = UrlPreview {
            url: url.into(),
            canonical_url: url.into(),
            site_name: Some("Alkemio".into()),
            title: Some("Alkemio Messenger".into()),
            description: Some("Native Rust + SwiftUI".into()),
            image_url: None,
            image_local_path: None,
            fetched_at_ms: now_ms(),
        };
        store
            .put_cached_url_preview(url, Some(&preview), 60_000)
            .unwrap();
        assert_eq!(
            store.get_cached_url_preview(url).unwrap(),
            Some(Some(preview))
        );

        let empty_url = "https://example.org/plain.txt";
        store
            .put_cached_url_preview(empty_url, None, 60_000)
            .unwrap();
        assert_eq!(store.get_cached_url_preview(empty_url).unwrap(), Some(None));

        let expired_url = "https://example.org/expired";
        store.put_cached_url_preview(expired_url, None, 0).unwrap();
        assert_eq!(store.get_cached_url_preview(expired_url).unwrap(), None);
    }

    #[test]
    fn upgraded_db_seeds_recheck_rev_seq_before_403_cleanup() {
        let dir = tempfile::tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let room_uuid = Uuid::new_v4();
        let room_id = RoomId(room_uuid);
        let missing_a = MessageId(Uuid::new_v4());
        let cand_c = MessageId(Uuid::new_v4());
        let mut room = sample_room(room_uuid, RoomKind::Direct, false, 9000, 1);
        room.fully_read_event_id = Some(missing_a);
        store.sync_rooms(&[room.clone()]).unwrap();
        let snap0 = store.snapshot_dirty_room(room_id).unwrap().unwrap();
        let _ = store
            .complete_room_reconcile(RoomReconcileCommit {
                room_id,
                items: &[],
                event_timestamps: &[],
                missing_events: &[missing_a],
                rechecked_fully_read: FullyReadRecheckOutcome::Confirmed {
                    expected_prev: Some(missing_a),
                    server_marker: Some(missing_a),
                },
                relation_links: &[],
                redacted_reactions: &[],
                newest_event_id: None,
                expected_fence: Some((snap0.membership_gen, snap0.dirty_rev)),
                max_event_write_seq: Some(snap0.event_write_seq),
                cleared_targets: &snap0.dirty_targets,
            })
            .unwrap();
        // Schedule pending probe (`recheck_rev = 1`), then simulate a pre-upgrade DB by removing
        // `recheck_rev_seq` from `kv_meta` and reopening `LocalStore`!
        let mut room_c = room;
        room_c.fully_read_event_id = Some(cand_c);
        store.sync_rooms(&[room_c.clone()]).unwrap();
        {
            let conn = store.lock().unwrap();
            conn.execute("DELETE FROM kv_meta WHERE key = 'recheck_rev_seq'", [])
                .unwrap();
        }
        drop(store);

        let reopened = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let before_403 = reopened.snapshot_dirty_room(room_id).unwrap().unwrap();
        assert_eq!(before_403.recheck_rev, 1);
        assert!(before_403.needs_fully_read_recheck);

        // 403/404 cleanup deletes `room_sync_state` before any allocation happens after reopen!
        assert!(
            reopened
                .clear_room_sync_state_if_gen(
                    room_id,
                    before_403.membership_gen,
                    before_403.dirty_rev,
                    before_403.recheck_rev,
                    &before_403.dirty_targets,
                )
                .unwrap()
        );
        assert!(!reopened.has_fully_read_recheck_rooms().unwrap());

        // Replaying `cand_c` after recovery MUST allocate `recheck_rev > 1` (never reusing 1)!
        reopened.sync_rooms(&[room_c]).unwrap();
        let after_403 = reopened.snapshot_dirty_room(room_id).unwrap().unwrap();
        assert!(after_403.needs_fully_read_recheck);
        assert!(
            after_403.recheck_rev > before_403.recheck_rev,
            "upgraded DB must seed recheck_rev_seq on open so cleanup never causes revision reuse"
        );
        assert_eq!(
            reopened
                .apply_fully_read_recheck(
                    room_id,
                    before_403.membership_gen,
                    before_403.recheck_rev,
                    FullyReadRecheckOutcome::Confirmed {
                        expected_prev: Some(missing_a),
                        server_marker: Some(missing_a),
                    },
                )
                .unwrap(),
            FullyReadRecheckCommitOutcome::RejectedStale
        );
        assert!(reopened.has_fully_read_recheck_rooms().unwrap());
    }

    #[test]
    fn upsert_messages_batch_fenced_respects_membership_gen_write_rev_read_order_and_tombstones() {
        let dir = tempfile::tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let room_uuid = Uuid::new_v4();
        let room_id = RoomId(room_uuid);
        let msg_id = MessageId(Uuid::new_v4());
        let edit_id = MessageId(Uuid::new_v4());

        let room = sample_room(room_uuid, RoomKind::Direct, false, 1000, 0);
        // 0. Cold read while room is absent from `rooms` (`membership_gen == None`) MUST NOT
        //    persist rows into SQLite even if the room joins (or joins and leaves) in flight!
        let cold_absent_fence = store.snapshot_room_read_fence(room_id).unwrap();
        assert!(cold_absent_fence.membership_gen.is_none());
        store.sync_rooms(std::slice::from_ref(&room)).unwrap();
        let empty_edits = HashMap::new();
        let empty_origs = HashMap::new();
        let empty_checked = HashSet::new();
        let cold_item = sample_echo(room_id, MessageId(Uuid::new_v4()), "cold absent read");
        let FencedBatchOutcome {
            items: cold_out,
            persisted_main_item_ids: cold_persisted,
            ..
        } = store
            .upsert_messages_batch_fenced(
                room_id,
                cold_absent_fence,
                std::slice::from_ref(&cold_item),
                &empty_edits,
                &empty_origs,
                &empty_checked,
                &[],
            )
            .unwrap();
        assert_eq!(cold_out.len(), 1);
        assert!(
            cold_persisted.is_empty(),
            "no-membership read writes no rows so persisted_main_item_ids must stay empty"
        );
        assert!(
            store.get_message(room_id, cold_item.id).unwrap().is_none(),
            "cold read captured with membership_gen=None must never write into SQLite after room joins"
        );

        let fence1 = store.snapshot_room_read_fence(room_id).unwrap();
        let fence2 = store.snapshot_room_read_fence(room_id).unwrap();
        assert!(fence1.membership_gen.is_some());
        assert!(fence2.read_ticket > fence1.read_ticket);

        // 1. Out-of-order concurrent history reads (same write_seq, ticket2 > ticket1):
        //    Read #2 commits the latest edit first; delayed Read #1 MUST NOT overwrite Read #2!
        let mut read2_item = sample_echo(room_id, msg_id, "newer read 2 edit");
        read2_item.is_edited = true;
        let stale_read1_item = sample_echo(room_id, msg_id, "older read 1 original");
        let edit2_id = MessageId(Uuid::new_v4());
        let read2_edits = HashMap::from([(msg_id, edit2_id)]);
        let checked_msg = HashSet::from([msg_id]);
        let FencedBatchOutcome {
            items: r2_out,
            persisted_main_item_ids: r2_persisted,
            ..
        } = store
            .upsert_messages_batch_fenced(
                room_id,
                fence2,
                std::slice::from_ref(&read2_item),
                &read2_edits,
                &empty_origs,
                &checked_msg,
                &[],
            )
            .unwrap();
        assert!(r2_out[0].is_edited);
        assert_eq!(r2_persisted, vec![msg_id]);
        assert_eq!(
            store.resolve_relation_target(room_id, edit2_id).unwrap(),
            Some(msg_id),
            "cold thread/history write with edit_id must persist E -> M relation link"
        );
        let FencedBatchOutcome {
            items: r1_out,
            persisted_main_item_ids: r1_persisted,
            ..
        } = store
            .upsert_messages_batch_fenced(
                room_id,
                fence1,
                std::slice::from_ref(&stale_read1_item),
                &empty_edits,
                &empty_origs,
                &empty_checked,
                &[],
            )
            .unwrap();
        assert!(r1_out[0].is_edited);
        assert!(
            r1_persisted.is_empty(),
            "stale read-ticket fallback writes no rows so persisted_main_item_ids must stay empty"
        );
        assert!(matches!(
            &r1_out[0].content,
            MessageContent::Text(b) if b.plain == "newer read 2 edit"
        ));

        // 1a. Failed inline `/m.replace` lookup (`failed_edit_targets` includes `msg_id`):
        //     MUST preserve SQLite's existing `applied_edit_id = edit2_id` untouched so redacting
        //     `edit2_id` afterwards STILL scrubs the parent row cleanly!
        let fence_failed = store.snapshot_room_read_fence(room_id).unwrap();
        let FencedBatchOutcome {
            items: failed_out, ..
        } = store
            .upsert_messages_batch_fenced(
                room_id,
                fence_failed,
                std::slice::from_ref(&stale_read1_item),
                &empty_edits,
                &empty_origs,
                &empty_checked,
                &[msg_id],
            )
            .unwrap();
        assert!(failed_out[0].is_edited);
        assert!(matches!(
            &failed_out[0].content,
            MessageContent::Text(b) if b.plain == "newer read 2 edit"
        ));

        // 1b. Redacting `edit2_id` MUST suppress the deleted edit body in place while preserving
        //     the message row (proving step 1a preserved `applied_edit_id`!) so neither cached
        //     reads nor stale-read fallback can return deleted edit text!
        let mutated_rooms = store.record_redactions(&[(room_id, edit2_id)]).unwrap();
        assert_eq!(mutated_rooms, vec![room_id]);
        let suppressed_parent = store
            .get_message(room_id, msg_id)
            .unwrap()
            .expect("redacting applied edit must preserve parent message row in SQLite");
        assert!(
            !suppressed_parent.is_edited
                && matches!(&suppressed_parent.content, MessageContent::Text(b) if b.plain.is_empty()),
            "redacting applied edit must suppress deleted edit body in place"
        );
        assert!(store.has_pending_edit_refreshes().unwrap());
        let FencedBatchOutcome {
            items: fallback_after_redact,
            ..
        } = store
            .upsert_messages_batch_fenced(
                room_id,
                fence1,
                std::slice::from_ref(&stale_read1_item),
                &empty_edits,
                &empty_origs,
                &empty_checked,
                &[],
            )
            .unwrap();
        assert!(
            !fallback_after_redact[0].is_edited
                && matches!(&fallback_after_redact[0].content, MessageContent::Text(b) if b.plain == "older read 1 original"),
            "stale-read fallback must not return scrubbed redacted edit text"
        );

        // 1c. Equal-ticket race: foreground read allocates `fg_fence` BEFORE the edit worker
        //     snapshots, then commits a fresher edit-checked body AFTER the worker snapshots ->
        //     commit-time `fg_edit_commit_rev` beats the worker's older snapshot AND returns
        //     `RetryStaleConflict` WITHOUT deleting the pending refresh entry!
        let fg_fence_before_worker = store.snapshot_room_read_fence(room_id).unwrap();
        let pending_after_fg_start = store.snapshot_pending_edit_refreshes().unwrap();
        assert_eq!(pending_after_fg_start.len(), 1);
        let mut fg_newer = sample_echo(room_id, msg_id, "newer foreground edit");
        fg_newer.is_edited = true;
        let fg_edit_id = MessageId(Uuid::new_v4());
        let fg_edits = HashMap::from([(msg_id, fg_edit_id)]);
        let _ = store
            .upsert_messages_batch_fenced(
                room_id,
                fg_fence_before_worker,
                std::slice::from_ref(&fg_newer),
                &fg_edits,
                &empty_origs,
                &checked_msg,
                &[],
            )
            .unwrap();
        let worker_older = sample_echo(room_id, msg_id, "older worker snapshot");
        let conflict_outcome = store
            .complete_pending_edit_refresh(pending_after_fg_start[0], Some(&worker_older), None)
            .unwrap();
        assert_eq!(
            conflict_outcome,
            EditRefreshCommitOutcome::RetryStaleConflict,
            "worker conflict must return RetryStaleConflict instead of dropping pending refresh"
        );
        assert!(
            store.has_pending_edit_refreshes().unwrap(),
            "RetryStaleConflict must keep pending edit refresh queued so a fresher worker edit can converge"
        );
        let stored_after_worker = store.get_message(room_id, msg_id).unwrap().unwrap();
        assert!(
            matches!(&stored_after_worker.content, MessageContent::Text(b) if b.plain == "newer foreground edit"),
            "older edit worker commit must not overwrite a fresher foreground read that started before snapshot"
        );

        // 1c2. Read-only `sanitize_timeline_items_with_edits` (`fetch_room_threads`) preserves
        //      verified cached edits when `failed_edit_targets` includes the thread root AND
        //      merges fresh server `{key, count}` reaction aggregates with verified local
        //      `room_my_reactions` ownership!
        let thread_my_rxn_id = MessageId(Uuid::new_v4());
        store
            .record_my_reaction(room_id, msg_id, "🚀", thread_my_rxn_id)
            .unwrap();
        let mut stale_read1_with_rxn = stale_read1_item.clone();
        stale_read1_with_rxn.reactions = vec![ReactionGroup {
            key: "🚀".into(),
            count: 2,
            reacted_by_me: false,
            my_reaction_event_id: None,
            preview_senders: Vec::new(),
        }];
        let thread_sanitized = store
            .sanitize_timeline_items_with_edits(
                std::slice::from_ref(&stale_read1_with_rxn),
                &empty_edits,
                &empty_origs,
                &[msg_id],
            )
            .unwrap();
        assert!(thread_sanitized[0].is_edited);
        assert!(
            matches!(&thread_sanitized[0].content, MessageContent::Text(b) if b.plain == "newer foreground edit"),
            "sanitize_timeline_items_with_edits must preserve verified cached edit on lookup failure"
        );
        assert_eq!(thread_sanitized[0].reactions.len(), 1);
        assert_eq!(thread_sanitized[0].reactions[0].count, 2);
        assert!(
            thread_sanitized[0].reactions[0].reacted_by_me
                && thread_sanitized[0].reactions[0].my_reaction_event_id == Some(thread_my_rxn_id),
            "read-only thread-list fallback must re-hydrate local reaction ownership onto fresh server counts"
        );
        store
            .remove_my_reaction_by_event_id(room_id, thread_my_rxn_id)
            .unwrap();

        // 1c3. Reconcile transaction protects concurrently committed foreground edits while STILL
        //      applying fresh server `reactions` and `thread_summary` independently of edit-body
        //      resolution, and queues a pending edit refresh!
        let pending_before_rec = store.snapshot_pending_edit_refreshes().unwrap();
        let _ = store
            .complete_pending_edit_refresh(pending_before_rec[0], None, None)
            .unwrap();
        assert!(!store.has_pending_edit_refreshes().unwrap());
        store.mark_rooms_dirty(&[room_id]).unwrap();
        let raw_snap = store.snapshot_dirty_room(room_id).unwrap().unwrap();
        let mut raw_unbundled = sample_echo(room_id, msg_id, "raw unbundled reconcile original");
        raw_unbundled.reactions = vec![ReactionGroup {
            key: "🎉".into(),
            count: 3,
            reacted_by_me: false,
            my_reaction_event_id: None,
            preview_senders: Vec::new(),
        }];
        let _ = store
            .complete_room_reconcile(RoomReconcileCommit {
                room_id,
                items: std::slice::from_ref(&raw_unbundled),
                event_timestamps: &[],
                missing_events: &[],
                rechecked_fully_read: FullyReadRecheckOutcome::NotRequested,
                relation_links: &[],
                redacted_reactions: &[],
                newest_event_id: Some(msg_id),
                expected_fence: Some((raw_snap.membership_gen, raw_snap.dirty_rev)),
                max_event_write_seq: Some(raw_snap.event_write_seq),
                cleared_targets: &raw_snap.dirty_targets,
            })
            .unwrap();
        let stored_after_raw_rec = store.get_message(room_id, msg_id).unwrap().unwrap();
        assert!(
            stored_after_raw_rec.is_edited
                && matches!(&stored_after_raw_rec.content, MessageContent::Text(b) if b.plain == "newer foreground edit"),
            "unbundled reconcile item must not clobber concurrently committed verified live edit"
        );
        assert_eq!(
            stored_after_raw_rec.reactions.len(),
            1,
            "reconcile must apply fresh reaction counts onto live edited row independently of edit-body resolution"
        );
        assert_eq!(stored_after_raw_rec.reactions[0].key, "🎉");
        assert_eq!(stored_after_raw_rec.reactions[0].count, 3);
        assert!(
            store.has_pending_edit_refreshes().unwrap(),
            "preserving live edit during raw reconcile must queue a pending edit refresh"
        );

        // 1c4. Legacy pre-migration edited rows with `applied_edit_id IS NULL`:
        //      - Never trusted by failed-edit fallback or `sanitize_timeline_items_with_edits`.
        //      - Unrelated known reaction redaction does NOT disturb them.
        //      - Unknown redaction suppresses ONLY the unverified edit body IN PLACE while
        //        preserving the message row AND its `thread_root_id` placement!
        let thread_root_id = MessageId(Uuid::new_v4());
        let legacy_msg_id = MessageId(Uuid::new_v4());
        let mut legacy_edited = sample_echo(room_id, legacy_msg_id, "LEGACY UNTAGGED EDIT");
        legacy_edited.is_edited = true;
        legacy_edited.thread_root_id = Some(thread_root_id);
        let _ = store
            .upsert_messages_batch(std::slice::from_ref(&legacy_edited))
            .unwrap();
        let legacy_wire_orig = sample_echo(room_id, legacy_msg_id, "fresh wire original");
        let legacy_thread_out = store
            .sanitize_timeline_items_with_edits(
                std::slice::from_ref(&legacy_wire_orig),
                &empty_edits,
                &empty_origs,
                &[legacy_msg_id],
            )
            .unwrap();
        assert!(
            !legacy_thread_out[0].is_edited
                && matches!(&legacy_thread_out[0].content, MessageContent::Text(b) if b.plain == "fresh wire original"),
            "legacy edited row with applied_edit_id=NULL must never be trusted on failed lookup"
        );
        // A reaction removal on the legacy edited message itself MUST NOT blank its body,
        // including exact `toggle_reaction` ordering (`set_my_reactions_for_target` ->
        // `record_reaction_redaction` -> delayed Sliding Sync `record_redactions`) AND even if
        // `remove_my_reaction_by_event_id` ran before `record_redactions`!
        let my_rxn_id = MessageId(Uuid::new_v4());
        store
            .set_my_reactions_for_target(room_id, legacy_msg_id, &[("👍".into(), my_rxn_id)])
            .unwrap();
        store.record_reaction_redaction(room_id, my_rxn_id).unwrap();
        let rxn_mutated = store.record_redactions(&[(room_id, my_rxn_id)]).unwrap();
        assert!(
            rxn_mutated.is_empty(),
            "toggle_reaction + delayed Sliding Sync reaction redaction must not blank target legacy edited message"
        );
        let my_rxn_id2 = MessageId(Uuid::new_v4());
        store
            .record_my_reaction(room_id, legacy_msg_id, "❤️", my_rxn_id2)
            .unwrap();
        store
            .remove_my_reaction_by_event_id(room_id, my_rxn_id2)
            .unwrap();
        let rxn_mutated2 = store.record_redactions(&[(room_id, my_rxn_id2)]).unwrap();
        assert!(
            rxn_mutated2.is_empty(),
            "reaction redaction after remove_my_reaction_by_event_id must still be recognized via is_reaction=1"
        );
        // A PEER removing their reaction (observed via Sliding Sync / history relation_links,
        // with NO row in `room_my_reactions`) MUST also preserve the target's legacy edited body!
        let peer_rxn_id = MessageId(Uuid::new_v4());
        store
            .record_relation_targets(&[(room_id, peer_rxn_id, legacy_msg_id, true)])
            .unwrap();
        let peer_rxn_mutated = store.record_redactions(&[(room_id, peer_rxn_id)]).unwrap();
        assert!(
            peer_rxn_mutated.is_empty(),
            "peer reaction redaction must not blank target legacy edited message"
        );
        let still_present = store.get_message(room_id, legacy_msg_id).unwrap().unwrap();
        assert!(matches!(
            &still_present.content,
            MessageContent::Text(b) if b.plain == "LEGACY UNTAGGED EDIT"
        ));
        // An unknown redaction suppresses ONLY the unverified edit body while keeping the row
        // and its `thread_root_id` intact in `list_thread`!
        let unrelated_redacted_ev = MessageId(Uuid::new_v4());
        let scrubbed_rooms = store
            .record_redactions(&[(room_id, unrelated_redacted_ev)])
            .unwrap();
        assert_eq!(scrubbed_rooms, vec![room_id]);
        let preserved_legacy = store
            .get_message(room_id, legacy_msg_id)
            .unwrap()
            .expect("suppressing legacy edit body must preserve message row");
        assert_eq!(
            preserved_legacy.thread_root_id,
            Some(thread_root_id),
            "suppressing legacy edit body must preserve thread placement"
        );
        assert!(
            !preserved_legacy.is_edited
                && matches!(&preserved_legacy.content, MessageContent::Text(b) if b.plain.is_empty()),
            "suppressing legacy edit body must clear unverified edit text"
        );
        let thread_rows = store.list_thread(room_id, thread_root_id, 10).unwrap();
        assert_eq!(thread_rows.len(), 1);
        assert_eq!(thread_rows[0].id, legacy_msg_id);
        let legacy_pending = store
            .snapshot_pending_edit_refreshes()
            .unwrap()
            .into_iter()
            .find(|p| p.event_id == legacy_msg_id)
            .expect("suppressing legacy edited row must enqueue a pending edit refresh");
        let _ = store
            .complete_pending_edit_refresh(legacy_pending, None, None)
            .unwrap();

        // 1c5. History-first edit redaction (Finding #2): `/messages` returns ONLY the redacted
        //      replacement event `hist_edit_id` without its parent `hist_parent_id`. Upserting
        //      that wire-redacted replacement MUST immediately suppress the parent's cached edit
        //      text in `messages`/`list_timeline`, clear matching room preview, and queue refresh!
        let hist_parent_id = MessageId(Uuid::new_v4());
        let hist_edit_id = MessageId(Uuid::new_v4());
        let mut hist_parent = sample_echo(room_id, hist_parent_id, "DELETED HISTORY EDIT BODY");
        hist_parent.is_edited = true;
        hist_parent.timestamp_ms = 5000;
        let mut room_with_preview = room.clone();
        room_with_preview.last_message_id = Some(hist_parent_id);
        room_with_preview.last_message_preview = Some("DELETED HISTORY EDIT BODY".into());
        store.sync_rooms(&[room_with_preview]).unwrap();
        let hist_fence = store.snapshot_room_read_fence(room_id).unwrap();
        let hist_edits = HashMap::from([(hist_parent_id, hist_edit_id)]);
        let _ = store
            .upsert_messages_batch_fenced(
                room_id,
                hist_fence,
                std::slice::from_ref(&hist_parent),
                &hist_edits,
                &empty_origs,
                &HashSet::from([hist_parent_id]),
                &[],
            )
            .unwrap();
        let mut wire_redacted_edit = sample_echo(room_id, hist_edit_id, "");
        wire_redacted_edit.content = MessageContent::Redacted;
        let hist_redact_fence = store.snapshot_room_read_fence(room_id).unwrap();
        let FencedBatchOutcome {
            items: _,
            preview_cleared: hist_preview_cleared,
            ..
        } = store
            .upsert_messages_batch_fenced(
                room_id,
                hist_redact_fence,
                std::slice::from_ref(&wire_redacted_edit),
                &empty_edits,
                &empty_origs,
                &empty_checked,
                &[],
            )
            .unwrap();
        assert!(
            hist_preview_cleared,
            "history-first redacted replacement must clear matching parent room preview"
        );
        let hist_parent_after = store.get_message(room_id, hist_parent_id).unwrap().unwrap();
        assert!(
            !hist_parent_after.is_edited
                && matches!(&hist_parent_after.content, MessageContent::Text(b) if b.plain.is_empty()),
            "history-first redacted replacement must suppress deleted edit text in cached timeline"
        );
        let hist_pending = store
            .snapshot_pending_edit_refreshes()
            .unwrap()
            .into_iter()
            .find(|p| p.event_id == hist_parent_id)
            .expect("history-first redacted replacement must enqueue parent edit refresh");
        let _ = store
            .complete_pending_edit_refresh(hist_pending, None, None)
            .unwrap();

        // 1c5b. Same-page parent + redacted replacement when `/m.replace` fails with 503:
        //       Parent appears BEFORE its wire-redacted replacement in the same `/messages` page
        //       and `failed_edit_targets` includes the parent -> pre-applying page redactions
        //       MUST ensure NEITHER the returned `sanitized` slice NOR SQLite carries the deleted
        //       edit body!
        let same_page_parent_id = MessageId(Uuid::new_v4());
        let same_page_edit_id = MessageId(Uuid::new_v4());
        let mut cached_same_page_parent = sample_echo(
            room_id,
            same_page_parent_id,
            "SECRET SAME-PAGE DELETED EDIT",
        );
        cached_same_page_parent.is_edited = true;
        let sp_seed_fence = store.snapshot_room_read_fence(room_id).unwrap();
        let sp_edits = HashMap::from([(same_page_parent_id, same_page_edit_id)]);
        let _ = store
            .upsert_messages_batch_fenced(
                room_id,
                sp_seed_fence,
                std::slice::from_ref(&cached_same_page_parent),
                &sp_edits,
                &empty_origs,
                &HashSet::from([same_page_parent_id]),
                &[],
            )
            .unwrap();
        let wire_parent_orig =
            sample_echo(room_id, same_page_parent_id, "safe original before edit");
        let mut wire_same_page_redacted_edit = sample_echo(room_id, same_page_edit_id, "");
        wire_same_page_redacted_edit.content = MessageContent::Redacted;
        let sp_503_fence = store.snapshot_room_read_fence(room_id).unwrap();
        let FencedBatchOutcome { items: sp_out, .. } = store
            .upsert_messages_batch_fenced(
                room_id,
                sp_503_fence,
                &[wire_parent_orig, wire_same_page_redacted_edit],
                &empty_edits,
                &empty_origs,
                &empty_checked,
                &[same_page_parent_id],
            )
            .unwrap();
        let sp_returned_parent = sp_out
            .iter()
            .find(|it| it.id == same_page_parent_id)
            .expect("parent must be returned in sanitized page");
        assert!(
            !sp_returned_parent.is_edited
                && matches!(&sp_returned_parent.content, MessageContent::Text(b) if b.plain == "safe original before edit"),
            "same-page redacted edit must prevent 503 fallback from returning deleted edit text"
        );
        let sp_cached_after = store
            .get_message(room_id, same_page_parent_id)
            .unwrap()
            .unwrap();
        assert!(
            !sp_cached_after.is_edited
                && matches!(&sp_cached_after.content, MessageContent::Text(b) if b.plain == "safe original before edit"),
            "same-page redacted edit must not leave deleted edit text in SQLite"
        );
        let sp_pending = store
            .snapshot_pending_edit_refreshes()
            .unwrap()
            .into_iter()
            .find(|p| p.event_id == same_page_parent_id)
            .expect("failed 503 parent must remain queued for background edit refresh");
        let _ = store
            .complete_pending_edit_refresh(sp_pending, None, None)
            .unwrap();

        // 1c5c. Explicit `m.room.redaction` on a `/messages` page WITHOUT its target replacement
        //       or parent on the page (Finding #1): `upsert_messages_batch_fenced_with_page_events`
        //       MUST suppress the cached parent's deleted edit body, clear matching room preview,
        //       and queue a background edit refresh immediately!
        let exp_parent_id = MessageId(Uuid::new_v4());
        let exp_edit_id = MessageId(Uuid::new_v4());
        let mut exp_parent = sample_echo(room_id, exp_parent_id, "EXPLICIT REDACTION DELETED EDIT");
        exp_parent.is_edited = true;
        exp_parent.timestamp_ms = 6000;
        let mut exp_room = room.clone();
        exp_room.last_message_id = Some(exp_parent_id);
        exp_room.last_message_preview = Some("EXPLICIT REDACTION DELETED EDIT".into());
        store.sync_rooms(&[exp_room]).unwrap();
        let exp_seed_fence = store.snapshot_room_read_fence(room_id).unwrap();
        let exp_edits = HashMap::from([(exp_parent_id, exp_edit_id)]);
        let _ = store
            .upsert_messages_batch_fenced(
                room_id,
                exp_seed_fence,
                std::slice::from_ref(&exp_parent),
                &exp_edits,
                &empty_origs,
                &HashSet::from([exp_parent_id]),
                &[],
            )
            .unwrap();
        // Page contains ZERO TimelineItems — ONLY the explicit `m.room.redaction` targeting `exp_edit_id`!
        let exp_page_fence = store.snapshot_room_read_fence(room_id).unwrap();
        let FencedBatchOutcome {
            items: exp_out,
            preview_cleared: exp_preview_cleared,
            ..
        } = store
            .upsert_messages_batch_fenced_with_page_events(
                room_id,
                exp_page_fence,
                &[],
                &empty_edits,
                &empty_origs,
                &empty_checked,
                &[],
                &[],
                &[],
                &[exp_edit_id],
            )
            .unwrap();
        assert!(exp_out.is_empty());
        assert!(
            exp_preview_cleared,
            "explicit m.room.redaction on history page must clear matching parent room preview"
        );
        let exp_parent_after = store.get_message(room_id, exp_parent_id).unwrap().unwrap();
        assert!(
            !exp_parent_after.is_edited
                && matches!(&exp_parent_after.content, MessageContent::Text(b) if b.plain.is_empty()),
            "explicit m.room.redaction without target on page must suppress cached parent edit body"
        );
        let exp_pending = store
            .snapshot_pending_edit_refreshes()
            .unwrap()
            .into_iter()
            .find(|p| p.event_id == exp_parent_id)
            .expect("explicit m.room.redaction must enqueue parent edit refresh");
        let _ = store
            .complete_pending_edit_refresh(exp_pending, None, None)
            .unwrap();

        // 1c5d. Peer reaction FIRST seen after redaction (NO row in `room_my_reactions` AND NO
        //       row in `room_relation_targets`, server preserved `type: m.reaction` while stripping
        //       parent link) MUST NOT blank unrelated legacy edited messages via foreground history,
        //       background backfill pre-commit, OR Sliding Sync!
        let legacy_peer_rxn_target = MessageId(Uuid::new_v4());
        let mut legacy_edited_2 =
            sample_echo(room_id, legacy_peer_rxn_target, "LEGACY EDIT SURVIVES");
        legacy_edited_2.is_edited = true;
        let _ = store
            .upsert_messages_batch(std::slice::from_ref(&legacy_edited_2))
            .unwrap();
        let unseen_peer_rxn_fg = MessageId(Uuid::new_v4());
        let fg_rxn_fence = store.snapshot_room_read_fence(room_id).unwrap();
        let _ = store
            .upsert_messages_batch_fenced_with_page_events(
                room_id,
                fg_rxn_fence,
                &[],
                &empty_edits,
                &empty_origs,
                &empty_checked,
                &[],
                &[],
                &[unseen_peer_rxn_fg],
                &[unseen_peer_rxn_fg],
            )
            .unwrap();
        let unseen_peer_rxn_bg = MessageId(Uuid::new_v4());
        let bg_fence = store.snapshot_room_read_fence(room_id).unwrap();
        let bg_gen = bg_fence.membership_gen.unwrap();
        let mut bg_self_revs = HashMap::new();
        let _ = store
            .record_backfill_redactions_fenced(
                room_id,
                bg_gen,
                bg_fence.write_seq,
                &[],
                &[unseen_peer_rxn_bg],
                &[],
                &[unseen_peer_rxn_bg],
                &mut bg_self_revs,
            )
            .unwrap();
        let unseen_peer_rxn_sync = MessageId(Uuid::new_v4());
        store
            .record_redacted_reactions(&[(room_id, unseen_peer_rxn_sync)])
            .unwrap();
        let sync_mut = store
            .record_redactions(&[(room_id, unseen_peer_rxn_sync)])
            .unwrap();
        assert!(sync_mut.is_empty());
        let legacy_after_unseen_rxns = store
            .get_message(room_id, legacy_peer_rxn_target)
            .unwrap()
            .unwrap();
        assert!(
            legacy_after_unseen_rxns.is_edited
                && matches!(&legacy_after_unseen_rxns.content, MessageContent::Text(b) if b.plain == "LEGACY EDIT SURVIVES"),
            "unknown-parent redacted peer reaction must never blank unrelated legacy edited messages"
        );
        // Clean up the legacy row so later room-wide assertions stay isolated.
        store.delete_message(legacy_peer_rxn_target).unwrap();

        // 1c5e. Foreground history redacted `m.reaction` clears stale `reacted_by_me` and
        //       `my_reaction_event_id` on cached parent messages EVEN WHEN the parent is outside
        //       the fetched `/messages` page, NEVER undercounts a remaining peer's `count = 1`
        //       to `0`, queues the off-page parent in `room_dirty_targets` for authoritative
        //       count refresh, AND advances `write_rev` so a delayed pre-redaction history
        //       response cannot restore `reacted_by_me = true`!
        let rxn_parent_id = MessageId(Uuid::new_v4());
        let rxn_keep_peer = MessageId(Uuid::new_v4());
        let rxn_drop_zero = MessageId(Uuid::new_v4());
        let mut rxn_parent = sample_echo(room_id, rxn_parent_id, "reacted parent off page");
        rxn_parent.reactions = vec![
            ReactionGroup {
                key: "👍".into(),
                count: 1,
                reacted_by_me: true,
                my_reaction_event_id: Some(rxn_keep_peer),
                preview_senders: Vec::new(),
            },
            ReactionGroup {
                key: "❤️".into(),
                count: 1,
                reacted_by_me: true,
                my_reaction_event_id: Some(rxn_drop_zero),
                preview_senders: Vec::new(),
            },
        ];
        let _ = store
            .upsert_messages_batch(std::slice::from_ref(&rxn_parent))
            .unwrap();
        let delayed_rxn_fence = store.snapshot_room_read_fence(room_id).unwrap();
        let rxn_page_fence = store.snapshot_room_read_fence(room_id).unwrap();
        let _ = store
            .upsert_messages_batch_fenced_with_page_events(
                room_id,
                rxn_page_fence,
                &[],
                &empty_edits,
                &empty_origs,
                &empty_checked,
                &[],
                &[],
                &[rxn_keep_peer, rxn_drop_zero],
                &[rxn_keep_peer, rxn_drop_zero],
            )
            .unwrap();
        let rxn_parent_after = store.get_message(room_id, rxn_parent_id).unwrap().unwrap();
        assert_eq!(
            rxn_parent_after.reactions.len(),
            2,
            "redaction cleanup must clear ownership without guessing a count decrement that could delete a remaining peer's reaction"
        );
        assert_eq!(rxn_parent_after.reactions[0].key, "👍");
        assert_eq!(rxn_parent_after.reactions[0].count, 1);
        assert!(!rxn_parent_after.reactions[0].reacted_by_me);
        assert_eq!(rxn_parent_after.reactions[0].my_reaction_event_id, None);
        assert!(!rxn_parent_after.reactions[1].reacted_by_me);
        assert_eq!(rxn_parent_after.reactions[1].my_reaction_event_id, None);
        assert!(
            store
                .list_dirty_targets(room_id)
                .unwrap()
                .contains(&rxn_parent_id),
            "off-page reaction parent must be marked dirty so reconciliation refreshes authoritative count"
        );
        // Delayed history response started BEFORE the redaction carries stale `reacted_by_me = true`
        // -> MUST NOT overwrite our cleared ownership!
        let mut stale_aggregate_parent =
            sample_echo(room_id, rxn_parent_id, "reacted parent off page");
        stale_aggregate_parent.reactions = vec![ReactionGroup {
            key: "👍".into(),
            count: 2,
            reacted_by_me: true,
            my_reaction_event_id: Some(rxn_keep_peer),
            preview_senders: Vec::new(),
        }];
        let FencedBatchOutcome {
            items: delayed_out, ..
        } = store
            .upsert_messages_batch_fenced(
                room_id,
                delayed_rxn_fence,
                std::slice::from_ref(&stale_aggregate_parent),
                &empty_edits,
                &empty_origs,
                &empty_checked,
                &[],
            )
            .unwrap();
        assert!(
            !delayed_out[0].reactions[0].reacted_by_me && delayed_out[0].reactions[0].count == 1,
            "delayed pre-redaction history response must not overwrite cleared reaction ownership"
        );

        // 1c5f. Unreact + `/event` 503 fallback MUST NOT double-decrement: `record_reaction_redaction`
        //       followed by `reserve_event_mutation` + `apply_my_reaction_delta(added: None)` leaves
        //       the peer's reaction (`count == 1`) intact!
        let unreact_msg_id = MessageId(Uuid::new_v4());
        let unreact_rxn_id = MessageId(Uuid::new_v4());
        let mut unreact_msg = sample_echo(room_id, unreact_msg_id, "peer + me reacted");
        unreact_msg.reactions = vec![ReactionGroup {
            key: "👍".into(),
            count: 2,
            reacted_by_me: true,
            my_reaction_event_id: Some(unreact_rxn_id),
            preview_senders: Vec::new(),
        }];
        let _ = store
            .upsert_messages_batch(std::slice::from_ref(&unreact_msg))
            .unwrap();
        store
            .record_reaction_redaction(room_id, unreact_rxn_id)
            .unwrap();
        let res = store
            .reserve_event_mutation(room_id, unreact_msg_id)
            .unwrap();
        store
            .apply_my_reaction_delta(room_id, unreact_msg_id, "👍", None, res)
            .unwrap();
        let unreact_after = store.get_message(room_id, unreact_msg_id).unwrap().unwrap();
        assert_eq!(
            unreact_after.reactions.len(),
            1,
            "unreact + 503 fallback must not double-decrement and remove peer's reaction"
        );
        assert_eq!(unreact_after.reactions[0].count, 1);
        assert!(!unreact_after.reactions[0].reacted_by_me);
        store.delete_message(unreact_msg_id).unwrap();

        // 1c5g. Multi-page backfill split + upgraded relation row (`is_reaction = 0` default)
        //       + same-page failed-`/m.replace` reaction fence + same-pass backfill self-bump:
        //       (a) Even if an upgraded `room_relation_targets` row points `split_peer_rxn ->
        //           split_legacy_id` with default `is_reaction = 0`, page 1 MUST NOT blank
        //           `split_legacy_id` before page 2 delivers `redacted_reactions`!
        //       (b) Same-page parent with verified cached edit + failed `/m.replace` (`failed_edit_targets`)
        //           + redacted `my_reaction` STILL advances `write_rev` so an older history read
        //           cannot restore the removed reaction count!
        //       (c) Per-page backfill reaction cleanup reports `self_bumped_write_revs` so the
        //           SAME pass's final `complete_room_reconcile_with_edit_work` commits its fresh
        //           server aggregate (e.g., peer's new 🔥 reaction) instead of rejecting itself!
        let split_legacy_id = MessageId(Uuid::new_v4());
        let mut split_legacy = sample_echo(room_id, split_legacy_id, "SPLIT LEGACY INTACT");
        split_legacy.is_edited = true;
        let _ = store
            .upsert_messages_batch(std::slice::from_ref(&split_legacy))
            .unwrap();
        let split_peer_rxn = MessageId(Uuid::new_v4());
        // Simulate upgraded DB relation link with default `is_reaction = 0`.
        store
            .record_relation_targets(&[(room_id, split_peer_rxn, split_legacy_id, false)])
            .unwrap();
        let split_fence = store.snapshot_room_read_fence(room_id).unwrap();
        let split_gen = split_fence.membership_gen.unwrap();
        // Page 1: explicit redaction only (reaction type arrives on page 2).
        let mut split_self_revs = HashMap::new();
        let _ = store
            .record_backfill_redactions_fenced(
                room_id,
                split_gen,
                split_fence.write_seq,
                &[],
                &[],
                &[],
                &[split_peer_rxn],
                &mut split_self_revs,
            )
            .unwrap();
        // Page 2: redacted peer reaction arrives.
        let _ = store
            .record_backfill_redactions_fenced(
                room_id,
                split_gen,
                split_fence.write_seq,
                &[],
                &[split_peer_rxn],
                &[],
                &[],
                &mut split_self_revs,
            )
            .unwrap();
        let split_after = store
            .get_message(room_id, split_legacy_id)
            .unwrap()
            .unwrap();
        assert!(
            split_after.is_edited
                && matches!(&split_after.content, MessageContent::Text(b) if b.plain == "SPLIT LEGACY INTACT"),
            "page 1 explicit redaction with upgraded is_reaction=0 relation row must not blank legacy edit before page 2"
        );
        store.delete_message(split_legacy_id).unwrap();

        // (b) Same-page parent with verified cached edit + failed `/m.replace` + redacted reaction:
        let sp_rxn_parent_id = MessageId(Uuid::new_v4());
        let sp_rxn_edit_id = MessageId(Uuid::new_v4());
        let sp_rxn_event_id = MessageId(Uuid::new_v4());
        let mut sp_rxn_cached = sample_echo(room_id, sp_rxn_parent_id, "verified edit + reaction");
        sp_rxn_cached.is_edited = true;
        sp_rxn_cached.reactions = vec![ReactionGroup {
            key: "👍".into(),
            count: 2,
            reacted_by_me: true,
            my_reaction_event_id: Some(sp_rxn_event_id),
            preview_senders: Vec::new(),
        }];
        let sp_seed = store.snapshot_room_read_fence(room_id).unwrap();
        let _ = store
            .upsert_messages_batch_fenced(
                room_id,
                sp_seed,
                std::slice::from_ref(&sp_rxn_cached),
                &HashMap::from([(sp_rxn_parent_id, sp_rxn_edit_id)]),
                &empty_origs,
                &HashSet::from([sp_rxn_parent_id]),
                &[],
            )
            .unwrap();
        let older_sp_fence = store.snapshot_room_read_fence(room_id).unwrap();
        let cur_sp_fence = store.snapshot_room_read_fence(room_id).unwrap();
        let mut wire_sp_parent = sample_echo(room_id, sp_rxn_parent_id, "unedited wire original");
        // Fresh history page carries corrected reaction count (`count = 1`) even though `/m.replace` failed!
        wire_sp_parent.reactions = vec![ReactionGroup {
            key: "👍".into(),
            count: 1,
            reacted_by_me: false,
            my_reaction_event_id: None,
            preview_senders: Vec::new(),
        }];
        let FencedBatchOutcome {
            items: cur_sp_out, ..
        } = store
            .upsert_messages_batch_fenced_with_page_events(
                room_id,
                cur_sp_fence,
                std::slice::from_ref(&wire_sp_parent),
                &empty_edits,
                &empty_origs,
                &empty_checked,
                &[sp_rxn_parent_id],
                &[],
                &[sp_rxn_event_id],
                &[sp_rxn_event_id],
            )
            .unwrap();
        assert!(
            cur_sp_out[0].is_edited
                && matches!(&cur_sp_out[0].content, MessageContent::Text(b) if b.plain == "verified edit + reaction"),
            "failed /m.replace must preserve verified cached edit body"
        );
        assert_eq!(
            cur_sp_out[0].reactions[0].count, 1,
            "failed /m.replace must STILL apply fresh server reaction count independently of edit lookup"
        );
        assert!(!cur_sp_out[0].reactions[0].reacted_by_me);
        let mut stale_sp_parent = sample_echo(room_id, sp_rxn_parent_id, "unedited wire original");
        stale_sp_parent.reactions = vec![ReactionGroup {
            key: "👍".into(),
            count: 2,
            reacted_by_me: true,
            my_reaction_event_id: Some(sp_rxn_event_id),
            preview_senders: Vec::new(),
        }];
        let FencedBatchOutcome {
            items: older_sp_out,
            ..
        } = store
            .upsert_messages_batch_fenced(
                room_id,
                older_sp_fence,
                std::slice::from_ref(&stale_sp_parent),
                &empty_edits,
                &empty_origs,
                &empty_checked,
                &[],
            )
            .unwrap();
        assert!(
            !older_sp_out[0].reactions[0].reacted_by_me
                && older_sp_out[0].reactions[0].my_reaction_event_id.is_none(),
            "same-page failed /m.replace early-return must still advance write_rev so older read cannot restore removed reaction ownership"
        );
        if let Some(p) = store
            .snapshot_pending_edit_refreshes()
            .unwrap()
            .into_iter()
            .find(|p| p.event_id == sp_rxn_parent_id)
        {
            let _ = store.complete_pending_edit_refresh(p, None, None).unwrap();
        }
        store.delete_message(sp_rxn_parent_id).unwrap();

        // (c) Backfill per-page reaction cleanup removing TWO reactions from the SAME message
        //     must advance `self_bumped_write_revs` through BOTH cleanups so the SAME pass's
        //     final reconcile commit applies its fresh server aggregate (e.g., peer's 🔥)!
        let bf_parent_id = MessageId(Uuid::new_v4());
        let bf_rxn_id_1 = MessageId(Uuid::new_v4());
        let bf_rxn_id_2 = MessageId(Uuid::new_v4());
        let mut bf_cached = sample_echo(room_id, bf_parent_id, "backfill reaction parent");
        bf_cached.reactions = vec![
            ReactionGroup {
                key: "👍".into(),
                count: 1,
                reacted_by_me: true,
                my_reaction_event_id: Some(bf_rxn_id_1),
                preview_senders: Vec::new(),
            },
            ReactionGroup {
                key: "❤️".into(),
                count: 1,
                reacted_by_me: true,
                my_reaction_event_id: Some(bf_rxn_id_2),
                preview_senders: Vec::new(),
            },
        ];
        let _ = store
            .upsert_messages_batch(std::slice::from_ref(&bf_cached))
            .unwrap();
        store.mark_rooms_dirty(&[room_id]).unwrap();
        let bf_snap = store.snapshot_dirty_room(room_id).unwrap().unwrap();
        let mut bf_self_revs = HashMap::new();
        let _ = store
            .record_backfill_redactions_fenced(
                room_id,
                bf_snap.membership_gen,
                bf_snap.event_write_seq,
                &[],
                &[bf_rxn_id_1, bf_rxn_id_2],
                &[],
                &[bf_rxn_id_1, bf_rxn_id_2],
                &mut bf_self_revs,
            )
            .unwrap()
            .unwrap();
        assert!(bf_self_revs.contains_key(&bf_parent_id));
        let mut bf_fresh_from_page = sample_echo(room_id, bf_parent_id, "backfill reaction parent");
        bf_fresh_from_page.reactions = vec![ReactionGroup {
            key: "🔥".into(),
            count: 1,
            reacted_by_me: false,
            my_reaction_event_id: None,
            preview_senders: Vec::new(),
        }];
        let _ = store
            .complete_room_reconcile_with_edit_work(
                RoomReconcileCommit {
                    room_id,
                    items: std::slice::from_ref(&bf_fresh_from_page),
                    event_timestamps: &[],
                    missing_events: &[],
                    rechecked_fully_read: FullyReadRecheckOutcome::NotRequested,
                    relation_links: &[],
                    redacted_reactions: &[bf_rxn_id_1, bf_rxn_id_2],
                    newest_event_id: Some(bf_parent_id),
                    expected_fence: Some((bf_snap.membership_gen, bf_snap.dirty_rev)),
                    max_event_write_seq: Some(bf_snap.event_write_seq),
                    cleared_targets: &bf_snap.dirty_targets,
                },
                &[],
                &HashMap::new(),
                &[bf_rxn_id_1, bf_rxn_id_2],
                &bf_self_revs,
                Some(bf_snap.history_read_ticket),
            )
            .unwrap();
        let bf_after = store.get_message(room_id, bf_parent_id).unwrap().unwrap();
        assert_eq!(
            bf_after.reactions.len(),
            1,
            "same-pass reconcile commit must apply fresh server aggregate after removing two reactions from one message"
        );
        assert_eq!(bf_after.reactions[0].key, "🔥");
        store.delete_message(bf_parent_id).unwrap();

        // (d) Overlap test: foreground history commits a fresher reaction count AFTER backfill's
        //     per-page cleanup and BEFORE backfill's final commit -> backfill MUST NOT overwrite
        //     the fresher foreground history commit with its older aggregate!
        let ov_parent_id = MessageId(Uuid::new_v4());
        let ov_rxn_id = MessageId(Uuid::new_v4());
        let mut ov_cached = sample_echo(room_id, ov_parent_id, "overlap fg vs backfill");
        ov_cached.reactions = vec![ReactionGroup {
            key: "👍".into(),
            count: 1,
            reacted_by_me: true,
            my_reaction_event_id: Some(ov_rxn_id),
            preview_senders: Vec::new(),
        }];
        let _ = store
            .upsert_messages_batch(std::slice::from_ref(&ov_cached))
            .unwrap();
        store.mark_rooms_dirty(&[room_id]).unwrap();
        let ov_snap = store.snapshot_dirty_room(room_id).unwrap().unwrap();
        let mut ov_self_revs = HashMap::new();
        let _ = store
            .record_backfill_redactions_fenced(
                room_id,
                ov_snap.membership_gen,
                ov_snap.event_write_seq,
                &[],
                &[ov_rxn_id],
                &[],
                &[ov_rxn_id],
                &mut ov_self_revs,
            )
            .unwrap()
            .unwrap();
        // Foreground history starts AFTER `ov_snap` + per-page cleanup and commits newer `🔥 count = 3`.
        let ov_fg_fence = store.snapshot_room_read_fence(room_id).unwrap();
        let mut ov_fg_newer = sample_echo(room_id, ov_parent_id, "overlap fg vs backfill");
        ov_fg_newer.reactions = vec![ReactionGroup {
            key: "🔥".into(),
            count: 3,
            reacted_by_me: false,
            my_reaction_event_id: None,
            preview_senders: Vec::new(),
        }];
        let _ = store
            .upsert_messages_batch_fenced(
                room_id,
                ov_fg_fence,
                std::slice::from_ref(&ov_fg_newer),
                &empty_edits,
                &empty_origs,
                &empty_checked,
                &[],
            )
            .unwrap();
        // Now backfill finishes with its older aggregate (`🔥 count = 1`) -> MUST NOT clobber `count = 3`!
        let mut ov_backfill_older = sample_echo(room_id, ov_parent_id, "overlap fg vs backfill");
        ov_backfill_older.reactions = vec![ReactionGroup {
            key: "🔥".into(),
            count: 1,
            reacted_by_me: false,
            my_reaction_event_id: None,
            preview_senders: Vec::new(),
        }];
        let _ = store
            .complete_room_reconcile_with_edit_work(
                RoomReconcileCommit {
                    room_id,
                    items: std::slice::from_ref(&ov_backfill_older),
                    event_timestamps: &[],
                    missing_events: &[],
                    rechecked_fully_read: FullyReadRecheckOutcome::NotRequested,
                    relation_links: &[],
                    redacted_reactions: &[ov_rxn_id],
                    newest_event_id: Some(ov_parent_id),
                    expected_fence: Some((ov_snap.membership_gen, ov_snap.dirty_rev)),
                    max_event_write_seq: Some(ov_snap.event_write_seq),
                    cleared_targets: &ov_snap.dirty_targets,
                },
                &[],
                &HashMap::new(),
                &[ov_rxn_id],
                &ov_self_revs,
                Some(ov_snap.history_read_ticket),
            )
            .unwrap();
        let ov_after = store.get_message(room_id, ov_parent_id).unwrap().unwrap();
        assert_eq!(
            ov_after.reactions[0].count, 3,
            "final backfill commit must not overwrite a fresher foreground history read committed after per-page cleanup"
        );
        store.delete_message(ov_parent_id).unwrap();

        // (e) Edit worker vs fresher foreground history reactions:
        //     Edit worker snapshots `ew_pending` (capturing `history_read_ticket`), then a newer
        //     foreground history read commits `🔥 count = 4` (advancing `read_rev`), then the
        //     edit worker completes with resolved edit `"authoritative edit body"` carrying older
        //     `🔥 count = 1` -> MUST apply `"authoritative edit body"` AND preserve `🔥 count = 4`!
        let ew_msg_id = MessageId(Uuid::new_v4());
        let ew_edit_id = MessageId(Uuid::new_v4());
        let ew_initial = sample_echo(room_id, ew_msg_id, "unedited original");
        let _ = store
            .upsert_messages_batch(std::slice::from_ref(&ew_initial))
            .unwrap();
        store
            .enqueue_pending_edit_refreshes(room_id, &[ew_msg_id])
            .unwrap();
        let ew_pending = store
            .snapshot_pending_edit_refreshes()
            .unwrap()
            .into_iter()
            .find(|p| p.event_id == ew_msg_id)
            .unwrap();
        let ew_fg_fence = store.snapshot_room_read_fence(room_id).unwrap();
        let mut ew_fg_fresh_rxn = sample_echo(room_id, ew_msg_id, "unedited original");
        ew_fg_fresh_rxn.reactions = vec![ReactionGroup {
            key: "🔥".into(),
            count: 4,
            reacted_by_me: false,
            my_reaction_event_id: None,
            preview_senders: Vec::new(),
        }];
        ew_fg_fresh_rxn.thread_summary = Some(alkemio_domain::ThreadSummary {
            reply_count: 1,
            latest_reply_id: Some(MessageId(Uuid::new_v4())),
            latest_reply_ts_ms: Some(9000),
            has_unread: true,
        });
        let _ = store
            .upsert_messages_batch_fenced(
                room_id,
                ew_fg_fence,
                std::slice::from_ref(&ew_fg_fresh_rxn),
                &empty_edits,
                &empty_origs,
                &empty_checked,
                &[],
            )
            .unwrap();
        let mut ew_resolved = sample_echo(room_id, ew_msg_id, "authoritative edit body");
        ew_resolved.is_edited = true;
        ew_resolved.reactions = vec![ReactionGroup {
            key: "🔥".into(),
            count: 1,
            reacted_by_me: false,
            my_reaction_event_id: None,
            preview_senders: Vec::new(),
        }];
        ew_resolved.thread_summary = None;
        let _ = store
            .complete_pending_edit_refresh(ew_pending, Some(&ew_resolved), Some(ew_edit_id))
            .unwrap();
        let ew_after = store.get_message(room_id, ew_msg_id).unwrap().unwrap();
        assert!(
            ew_after.is_edited
                && matches!(&ew_after.content, MessageContent::Text(b) if b.plain == "authoritative edit body"),
            "edit worker must still apply resolved edit body"
        );
        assert_eq!(
            ew_after.reactions[0].count, 4,
            "edit worker must preserve fresher reaction aggregates committed by a newer foreground history read"
        );
        assert_eq!(
            ew_after.thread_summary.as_ref().map(|t| t.reply_count),
            Some(1),
            "edit worker must preserve fresher thread_summary committed by a newer foreground history read"
        );
        store.delete_message(ew_msg_id).unwrap();
        store.delete_message(rxn_parent_id).unwrap();

        // 1c6. Overlapping history reads vs redacted parent (Finding #1):
        //      Read A starts BEFORE redaction, Read B commits a redacted placeholder (including
        //      a legacy row that had `is_edited = true` & `applied_edit_id = NULL`), then delayed
        //      Read A arrives with pre-redaction text -> Read A MUST return Redacted!
        let overlap_id = MessageId(Uuid::new_v4());
        let initial_overlap = sample_echo(room_id, overlap_id, "initial before redact");
        let _ = store
            .upsert_messages_batch(std::slice::from_ref(&initial_overlap))
            .unwrap();
        let overlap_fence_early = store.snapshot_room_read_fence(room_id).unwrap();
        let overlap_fence_late = store.snapshot_room_read_fence(room_id).unwrap();
        let mut legacy_redacted_placeholder = sample_echo(room_id, overlap_id, "");
        legacy_redacted_placeholder.content = MessageContent::Redacted;
        legacy_redacted_placeholder.is_edited = true;
        let _ = store
            .upsert_messages_batch_fenced(
                room_id,
                overlap_fence_late,
                std::slice::from_ref(&legacy_redacted_placeholder),
                &empty_edits,
                &empty_origs,
                &empty_checked,
                &[],
            )
            .unwrap();
        assert_eq!(
            store
                .get_message(room_id, overlap_id)
                .unwrap()
                .unwrap()
                .content,
            MessageContent::Redacted
        );
        // Also simulate a legacy pre-existing row in SQLite that had `is_edited: true` inside
        // a redacted placeholder (`applied_edit_id = NULL`), plus parent tombstone in place.
        let stale_pre_redact = sample_echo(room_id, overlap_id, "SECRET PRE-REDACTION BODY");
        let FencedBatchOutcome {
            items: early_out, ..
        } = store
            .upsert_messages_batch_fenced(
                room_id,
                overlap_fence_early,
                std::slice::from_ref(&stale_pre_redact),
                &empty_edits,
                &empty_origs,
                &empty_checked,
                &[],
            )
            .unwrap();
        assert_eq!(
            early_out[0].content,
            MessageContent::Redacted,
            "delayed pre-redaction history read must return Redacted, never original body"
        );
        // Also verify tombstone fallback even when the cached row was deleted/missing:
        store.delete_message(overlap_id).unwrap();
        let FencedBatchOutcome {
            items: early_out_deleted_row,
            ..
        } = store
            .upsert_messages_batch_fenced(
                room_id,
                overlap_fence_early,
                std::slice::from_ref(&stale_pre_redact),
                &empty_edits,
                &empty_origs,
                &empty_checked,
                &[],
            )
            .unwrap();
        assert_eq!(
            early_out_deleted_row[0].content,
            MessageContent::Redacted,
            "stale-read fallback must enforce parent tombstone even if cached row is absent"
        );

        // 1d. Unchecked unedited history write vs pending edit worker:
        //     An unedited history read that did NOT check `/m.replace` (`edit_checked_ids` empty)
        //     MUST NOT block the worker's authoritative edit or drop the pending refresh!
        store
            .enqueue_pending_edit_refreshes(room_id, &[msg_id])
            .unwrap();
        let pending_for_unchecked = store.snapshot_pending_edit_refreshes().unwrap();
        let pending_msg = pending_for_unchecked
            .into_iter()
            .find(|p| p.event_id == msg_id)
            .unwrap();
        let unchecked_fence = store.snapshot_room_read_fence(room_id).unwrap();
        let unchecked_orig = sample_echo(room_id, msg_id, "unchecked unedited original");
        let _ = store
            .upsert_messages_batch_fenced(
                room_id,
                unchecked_fence,
                std::slice::from_ref(&unchecked_orig),
                &empty_edits,
                &empty_origs,
                &empty_checked,
                &[],
            )
            .unwrap();
        let mut worker_auth = sample_echo(room_id, msg_id, "worker authoritative edit");
        worker_auth.is_edited = true;
        let worker_auth_edit_id = MessageId(Uuid::new_v4());
        let _ = store
            .complete_pending_edit_refresh(
                pending_msg,
                Some(&worker_auth),
                Some(worker_auth_edit_id),
            )
            .unwrap();
        let stored_after_auth = store.get_message(room_id, msg_id).unwrap().unwrap();
        assert!(stored_after_auth.is_edited);
        assert!(
            matches!(&stored_after_auth.content, MessageContent::Text(b) if b.plain == "worker authoritative edit"),
            "unchecked unedited history write must not block authoritative edit worker"
        );

        // 2. Write-rev fence + non-interference: foreground reads did NOT bump `write_rev`, so an
        //    in-flight reconcile snapshotted at `write_seq == fence1.write_seq` STILL commits cleanly.
        store.mark_rooms_dirty(&[room_id]).unwrap();
        let snap = store.snapshot_dirty_room(room_id).unwrap().unwrap();
        let mut reconciled = sample_echo(room_id, msg_id, "authoritative reconcile edit");
        reconciled.is_edited = true;
        let reconciled_edit_id = MessageId(Uuid::new_v4());
        let reconciled_edits = HashMap::from([(msg_id, reconciled_edit_id)]);
        let _ = store
            .complete_room_reconcile_with_edit_work(
                RoomReconcileCommit {
                    room_id,
                    items: std::slice::from_ref(&reconciled),
                    event_timestamps: &[],
                    missing_events: &[],
                    rechecked_fully_read: FullyReadRecheckOutcome::NotRequested,
                    relation_links: &[],
                    redacted_reactions: &[],
                    newest_event_id: Some(msg_id),
                    expected_fence: Some((snap.membership_gen, snap.dirty_rev)),
                    max_event_write_seq: Some(snap.event_write_seq),
                    cleared_targets: &snap.dirty_targets,
                },
                &[],
                &reconciled_edits,
                &[],
                &HashMap::new(),
                None,
            )
            .unwrap();
        let stored_rec = store.get_message(room_id, msg_id).unwrap().unwrap();
        assert!(matches!(
            &stored_rec.content,
            MessageContent::Text(b) if b.plain == "authoritative reconcile edit"
        ));

        // 3. Tombstoned edit event ID: an in-flight response carrying a redacted `edit_id`
        //    MUST NOT write or return the deleted edit text, and queues a pending edit refresh.
        let _ = store.record_redactions(&[(room_id, edit_id)]).unwrap();
        let fence3 = store.snapshot_room_read_fence(room_id).unwrap();
        let mut stale_redacted_edit = sample_echo(room_id, msg_id, "DELETED EDIT SECRET");
        stale_redacted_edit.is_edited = true;
        let orig_fallback = sample_echo(room_id, msg_id, "safe original");
        let applied_edits = HashMap::from([(msg_id, edit_id)]);
        let originals = HashMap::from([(msg_id, orig_fallback)]);
        let FencedBatchOutcome { items: r3_out, .. } = store
            .upsert_messages_batch_fenced(
                room_id,
                fence3,
                std::slice::from_ref(&stale_redacted_edit),
                &applied_edits,
                &originals,
                &checked_msg,
                &[],
            )
            .unwrap();
        assert!(!r3_out[0].is_edited);
        assert!(matches!(
            &r3_out[0].content,
            MessageContent::Text(b) if b.plain == "safe original"
        ));
        let stored_after_tomb = store.get_message(room_id, msg_id).unwrap().unwrap();
        assert!(
            matches!(&stored_after_tomb.content, MessageContent::Text(b) if b.plain != "DELETED EDIT SECRET"),
            "tombstoned edit body must never be written to SQLite"
        );
        assert!(store.has_pending_edit_refreshes().unwrap());
        let pending = store.snapshot_pending_edit_refreshes().unwrap();
        assert_eq!(pending.len(), 1);
        assert_eq!(
            store
                .complete_pending_edit_refresh(
                    pending[0],
                    Some(&stale_redacted_edit),
                    Some(edit_id)
                )
                .unwrap(),
            EditRefreshCommitOutcome::RetryTombstonedEdit
        );

        // 4. Membership-gen fence: after room departure (`sync_rooms(&[])`) and/or rejoin,
        //    a delayed history batch captured under `fence1` MUST write ZERO rows to SQLite,
        //    and `sync_rooms` departure clears `room_pending_edit_refreshes`.
        store.sync_rooms(&[]).unwrap();
        assert!(!store.has_pending_edit_refreshes().unwrap());
        let msg2 = sample_echo(room_id, MessageId(Uuid::new_v4()), "post-departure stale");
        let _ = store
            .upsert_messages_batch_fenced(
                room_id,
                fence1,
                std::slice::from_ref(&msg2),
                &empty_edits,
                &empty_origs,
                &empty_checked,
                &[],
            )
            .unwrap();
        assert!(store.get_message(room_id, msg2.id).unwrap().is_none());

        store.sync_rooms(&[room]).unwrap();
        let _ = store
            .upsert_messages_batch_fenced(
                room_id,
                fence1,
                std::slice::from_ref(&msg2),
                &empty_edits,
                &empty_origs,
                &empty_checked,
                &[],
            )
            .unwrap();
        assert!(
            store.get_message(room_id, msg2.id).unwrap().is_none(),
            "stale pre-departure history batch must not write into rejoined room"
        );
    }

    #[test]
    fn noop_save_draft_and_clear_draft_return_false() {
        let dir = tempfile::tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let room_id = RoomId(Uuid::new_v4());

        assert!(!store.clear_draft(room_id).unwrap());
        let empty = Draft {
            room_id,
            text: "   ".into(),
            reply_to_message_id: None,
            thread_root_id: None,
            editing_message_id: None,
            updated_at_ms: 100,
        };
        assert!(!store.save_draft(&empty).unwrap());

        let d1 = Draft {
            room_id,
            text: "hello".into(),
            reply_to_message_id: None,
            thread_root_id: None,
            editing_message_id: None,
            updated_at_ms: 200,
        };
        assert!(store.save_draft(&d1).unwrap());

        // Same semantic draft with newer timestamp must be a no-op.
        let d1_same = Draft {
            updated_at_ms: 300,
            ..d1.clone()
        };
        assert!(!store.save_draft(&d1_same).unwrap());

        let d2 = Draft {
            text: "hello world".into(),
            updated_at_ms: 400,
            ..d1
        };
        assert!(store.save_draft(&d2).unwrap());
        assert!(store.clear_draft(room_id).unwrap());
        assert!(!store.clear_draft(room_id).unwrap());
    }

    #[test]
    fn actor_profiles_hydrate_messages_and_preserve_avatar_on_display_name_update() {
        let dir = tempfile::tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let room_id = RoomId(Uuid::new_v4());
        let sender = ActorId(Uuid::new_v4());
        let msg_id = MessageId(Uuid::new_v4());

        // Pre-upgrade unnamed dynamic group row (empty avatar_monogram) gets computed on read,
        // including multibyte UTF-8 titles without panicking on byte boundaries.
        let mut legacy_group = sample_room(room_id.0, RoomKind::Group, false, 1000, 0);
        legacy_group.title = "Evgeni Dimitrov, Polina Boneva".into();
        legacy_group.avatar_monogram = String::new();
        store.upsert_room(&legacy_group).unwrap();

        let cjk_room_id = RoomId(Uuid::new_v4());
        let mut cjk_group = sample_room(cjk_room_id.0, RoomKind::Group, false, 900, 0);
        cjk_group.title = "张伟, 李娜".into();
        cjk_group.avatar_monogram = String::new();
        store.upsert_room(&cjk_group).unwrap();

        let rooms = store.list_conversations(&ChatFilter::All, false).unwrap();
        assert_eq!(rooms.len(), 2);
        assert_eq!(rooms[0].avatar_monogram, "EP");
        assert_eq!(
            rooms[0].avatar_color_index,
            compute_avatar_color_index(&room_id.0.to_string())
        );
        assert_eq!(rooms[1].avatar_monogram, "张李");
        assert_eq!(
            rooms[1].avatar_color_index,
            compute_avatar_color_index(&cjk_room_id.0.to_string())
        );

        let mut msg = sample_echo(room_id, msg_id, "hi");
        msg.sender_id = sender;
        msg.sender_name = None;
        msg.sender_avatar_mxc = None;
        store.upsert_message(&msg).unwrap();

        assert!(
            store
                .upsert_actor_profiles(&[ObservedActorProfile {
                    actor_id: sender,
                    display_name: Some("Daniel Carter".into()),
                    avatar_mxc: Some("mxc://alkem.io/dc".into()),
                }])
                .unwrap()
        );
        // Repeat identical profile must return false (no-op).
        assert!(
            !store
                .upsert_actor_profiles(&[ObservedActorProfile {
                    actor_id: sender,
                    display_name: Some("Daniel Carter".into()),
                    avatar_mxc: Some("mxc://alkem.io/dc".into()),
                }])
                .unwrap()
        );

        let hydrated = store.list_timeline(room_id, None, 10).unwrap();
        assert_eq!(hydrated[0].sender_name.as_deref(), Some("Daniel Carter"));
        assert_eq!(
            hydrated[0].sender_avatar_mxc.as_deref(),
            Some("mxc://alkem.io/dc")
        );
        assert_eq!(hydrated[0].sender_avatar_monogram, "DC");
        assert_eq!(
            hydrated[0].sender_avatar_color_index,
            compute_avatar_color_index(&sender.0.to_string())
        );

        // GraphQL display_name update must preserve cached Matrix avatar_mxc.
        assert!(
            store
                .upsert_actor_display_name(sender, Some("Dan Carter"))
                .unwrap()
        );
        let after = store.get_message(room_id, msg_id).unwrap().unwrap();
        assert_eq!(after.sender_name.as_deref(), Some("Dan Carter"));
        assert_eq!(
            after.sender_avatar_mxc.as_deref(),
            Some("mxc://alkem.io/dc")
        );

        // Reply hydration must attribute the quoted message to its ACTUAL target author (Dan Carter),
        // never to the replier's placeholder `reply_to.sender_id` (Bob), and leave `sender_name`
        // unset when the quoted target message is not cached.
        let bob = ActorId(Uuid::new_v4());
        store
            .upsert_actor_profiles(&[ObservedActorProfile {
                actor_id: bob,
                display_name: Some("Bob Replier".into()),
                avatar_mxc: None,
            }])
            .unwrap();
        let reply_to_cached_id = MessageId(Uuid::new_v4());
        let mut reply_to_cached = sample_echo(room_id, reply_to_cached_id, "replying to Dan");
        reply_to_cached.sender_id = bob;
        reply_to_cached.timestamp_ms = 2000;
        reply_to_cached.reply_to = Some(alkemio_domain::ReplyPreview {
            target_message_id: msg_id,
            sender_id: bob, // decoder placeholder
            sender_name: None,
            snippet: String::new(),
            quoted_excerpt: None,
        });
        let missing_target_id = MessageId(Uuid::new_v4());
        let reply_to_missing_id = MessageId(Uuid::new_v4());
        let mut reply_to_missing = sample_echo(room_id, reply_to_missing_id, "replying to missing");
        reply_to_missing.sender_id = bob;
        reply_to_missing.timestamp_ms = 3000;
        reply_to_missing.reply_to = Some(alkemio_domain::ReplyPreview {
            target_message_id: missing_target_id,
            sender_id: bob, // decoder placeholder
            sender_name: None,
            snippet: String::new(),
            quoted_excerpt: None,
        });
        store.upsert_message(&reply_to_cached).unwrap();
        store.upsert_message(&reply_to_missing).unwrap();

        let loaded_cached_reply = store
            .get_message(room_id, reply_to_cached_id)
            .unwrap()
            .unwrap();
        let cached_preview = loaded_cached_reply.reply_to.as_ref().unwrap();
        assert_eq!(cached_preview.sender_id, sender);
        assert_eq!(cached_preview.sender_name.as_deref(), Some("Dan Carter"));

        let loaded_missing_reply = store
            .get_message(room_id, reply_to_missing_id)
            .unwrap()
            .unwrap();
        let missing_preview = loaded_missing_reply.reply_to.as_ref().unwrap();
        assert_eq!(
            missing_preview.sender_name, None,
            "uncached reply target must never inherit the replier's display name"
        );
    }

    #[test]
    fn apply_local_edit_updates_message_and_preview_and_fences_stale_acks_and_tombstones() {
        let dir = tempfile::tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let room_id = RoomId(Uuid::new_v4());
        let msg_id = MessageId(Uuid::new_v4());
        let edit_id = MessageId(Uuid::new_v4());

        let mut room = sample_room(room_id.0, RoomKind::Direct, false, 1000, 0);
        room.last_message_id = Some(msg_id);
        room.last_message_preview = Some("before".into());
        store.upsert_room(&room).unwrap();
        store
            .upsert_message(&sample_echo(room_id, msg_id, "before"))
            .unwrap();

        let baseline_before_a = store.snapshot_local_edit_fence(room_id).unwrap();
        let outcome = store
            .apply_local_edit(
                room_id,
                msg_id,
                edit_id,
                &MessageBody {
                    plain: "after edit".into(),
                    html: None,
                    mentions: Mentions::default(),
                },
                baseline_before_a,
            )
            .unwrap();
        assert_eq!(
            outcome,
            LocalEditOutcome::Applied {
                summary_updated: true
            }
        );

        let updated = store.get_message(room_id, msg_id).unwrap().unwrap();
        assert!(updated.is_edited);
        assert!(matches!(&updated.content, MessageContent::Text(b) if b.plain == "after edit"));
        let rooms = store.list_conversations(&ChatFilter::All, false).unwrap();
        assert_eq!(rooms[0].last_message_preview.as_deref(), Some("after edit"));

        // A delayed edit ack captured under an older `baseline_fence` (before another
        // device's edit bumped `write_rev`) MUST NOT overwrite the newer cached edit and
        // MUST queue a background edit refresh to confirm authoritative server ordering.
        let delayed_outcome = store
            .apply_local_edit(
                room_id,
                msg_id,
                MessageId(Uuid::new_v4()),
                &MessageBody {
                    plain: "stale delayed edit A".into(),
                    html: None,
                    mentions: Mentions::default(),
                },
                baseline_before_a,
            )
            .unwrap();
        assert_eq!(delayed_outcome, LocalEditOutcome::DeferredToReconcile);
        let still_newer = store.get_message(room_id, msg_id).unwrap().unwrap();
        assert!(
            matches!(&still_newer.content, MessageContent::Text(b) if b.plain == "after edit"),
            "delayed edit ack must never overwrite a newer cached edit"
        );
        assert!(store.has_pending_edit_refreshes().unwrap());

        // A history/thread read verifying a newer foreground edit advances ONLY
        // `fg_edit_commit_rev` (without bumping `write_rev`); a delayed local edit ack
        // captured BEFORE that history read MUST also defer instead of overwriting it!
        let fence_before_history_edit = store.snapshot_local_edit_fence(room_id).unwrap();
        let history_fence = store.snapshot_room_read_fence(room_id).unwrap();
        let edit_from_history_id = MessageId(Uuid::new_v4());
        let mut history_verified_item = sample_echo(room_id, msg_id, "verified from history read");
        history_verified_item.is_edited = true;
        history_verified_item.send_state = SendState::Sent;
        let _ = store
            .upsert_messages_batch_fenced(
                room_id,
                history_fence,
                std::slice::from_ref(&history_verified_item),
                &HashMap::from([(msg_id, edit_from_history_id)]),
                &HashMap::new(),
                &HashSet::from([msg_id]),
                &[],
            )
            .unwrap();
        // Verify write_seq did not change while fg_edit_commit_seq advanced.
        let fence_after_history_edit = store.snapshot_local_edit_fence(room_id).unwrap();
        assert_eq!(
            fence_after_history_edit.write_seq,
            fence_before_history_edit.write_seq
        );
        assert!(
            fence_after_history_edit.fg_edit_commit_seq
                > fence_before_history_edit.fg_edit_commit_seq
        );

        let delayed_vs_fg_edit = store
            .apply_local_edit(
                room_id,
                msg_id,
                MessageId(Uuid::new_v4()),
                &MessageBody {
                    plain: "stale delayed edit overwriting fg history edit".into(),
                    html: None,
                    mentions: Mentions::default(),
                },
                fence_before_history_edit,
            )
            .unwrap();
        assert_eq!(delayed_vs_fg_edit, LocalEditOutcome::DeferredToReconcile);
        let still_history = store.get_message(room_id, msg_id).unwrap().unwrap();
        assert!(
            matches!(&still_history.content, MessageContent::Text(b) if b.plain == "verified from history read"),
            "delayed edit ack must never overwrite a history-verified foreground edit"
        );

        // Leave + rejoin deletes per-room revision rows while retaining cached messages.
        // A delayed pre-departure edit ack MUST be ignored by `membership_gen` BEFORE writing
        // either `room_relation_targets` or `messages`.
        store.sync_rooms(&[]).unwrap();
        store.sync_rooms(&[room]).unwrap();
        let pre_leave_edit_id = MessageId(Uuid::new_v4());
        let stale_after_rejoin = store
            .apply_local_edit(
                room_id,
                msg_id,
                pre_leave_edit_id,
                &MessageBody {
                    plain: "pre-departure edit overwriting post-rejoin cache".into(),
                    html: None,
                    mentions: Mentions::default(),
                },
                fence_before_history_edit,
            )
            .unwrap();
        assert_eq!(stale_after_rejoin, LocalEditOutcome::Ignored);
        assert_eq!(
            store
                .resolve_relation_target(room_id, pre_leave_edit_id)
                .unwrap(),
            None,
            "rejected pre-departure edit must not write relation links"
        );
        let still_after_rejoin = store.get_message(room_id, msg_id).unwrap().unwrap();
        assert!(
            matches!(&still_after_rejoin.content, MessageContent::Text(b) if b.plain == "verified from history read"),
            "rejected pre-departure edit must not overwrite cached message after leave/rejoin"
        );

        // Redacting the message prevents any subsequent local edit from resurrecting it.
        store.record_redactions(&[(room_id, msg_id)]).unwrap();
        let baseline_after_redact = store.snapshot_local_edit_fence(room_id).unwrap();
        let redacted_outcome = store
            .apply_local_edit(
                room_id,
                msg_id,
                MessageId(Uuid::new_v4()),
                &MessageBody {
                    plain: "should not resurrect".into(),
                    html: None,
                    mentions: Mentions::default(),
                },
                baseline_after_redact,
            )
            .unwrap();
        assert_eq!(redacted_outcome, LocalEditOutcome::Ignored);
        let after_redact = store.get_message(room_id, msg_id).unwrap().unwrap();
        assert_eq!(after_redact.content, MessageContent::Redacted);
    }

    #[test]
    fn outbox_fifo_uses_insertion_order_even_when_wall_clock_moves_backward() {
        let dir = tempfile::tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let room_id = RoomId(Uuid::new_v4());
        let txn1 = Uuid::new_v4();
        let txn2 = Uuid::new_v4();
        let echo1 = MessageId(Uuid::new_v4());
        let echo2 = MessageId(Uuid::new_v4());

        // Enqueue msg 1 at wall-clock ts = 50_000, claim it, and place it into retry backoff until 60_000.
        store
            .enqueue_outbox_with_echo(
                &OutboxItem {
                    txn_id: txn1,
                    room_id,
                    local_echo_id: echo1,
                    payload: OutboxPayload::Text {
                        body: MessageBody {
                            plain: "first".into(),
                            html: None,
                            mentions: Mentions::default(),
                        },
                        reply_to: None,
                        thread_root: None,
                    },
                    state: OutboxState::Pending,
                    attempts: 0,
                    last_error: None,
                    created_at_ms: 50_000,
                },
                &sample_echo(room_id, echo1, "first"),
                false,
            )
            .unwrap();
        let claim1 = store.claim_outbox_item(txn1).unwrap().unwrap();
        assert!(
            store
                .schedule_outbox_retry(txn1, claim1, 60_000, "503")
                .unwrap()
        );

        // Wall clock jumps BACKWARD to 10_000 and msg 2 is enqueued in the SAME room.
        store
            .enqueue_outbox_with_echo(
                &OutboxItem {
                    txn_id: txn2,
                    room_id,
                    local_echo_id: echo2,
                    payload: OutboxPayload::Text {
                        body: MessageBody {
                            plain: "second after backward clock jump".into(),
                            html: None,
                            mentions: Mentions::default(),
                        },
                        reply_to: None,
                        thread_root: None,
                    },
                    state: OutboxState::Pending,
                    attempts: 0,
                    last_error: None,
                    created_at_ms: 10_000,
                },
                &sample_echo(room_id, echo2, "second after backward clock jump"),
                false,
            )
            .unwrap();

        // At now = 55_000 (< 60_000), msg 1 is still backed off so msg 2 MUST NOT bypass it!
        let batch = store.list_due_pending_outbox(55_000).unwrap();
        assert!(
            batch.due_items.is_empty(),
            "msg 2 with earlier wall-clock ts must not bypass backed-off msg 1"
        );
        assert_eq!(batch.earliest_future_retry_ms, Some(60_000));

        // Once now reaches 60_000, msg 1 MUST come strictly BEFORE msg 2!
        let due_after = store.list_due_pending_outbox(60_000).unwrap();
        assert_eq!(due_after.due_items.len(), 2);
        assert_eq!(due_after.due_items[0].0.txn_id, txn1);
        assert_eq!(due_after.due_items[1].0.txn_id, txn2);
    }

    #[test]
    fn actor_kind_hydrates_virtual_contributor_dm_and_reset_clears_cache_with_gen_fence() {
        let dir = tempfile::tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let vc_peer = ActorId(Uuid::new_v4());
        let dm_id = RoomId(Uuid::new_v4());
        let msg_id = MessageId(Uuid::new_v4());

        let mut dm = sample_room(dm_id.0, RoomKind::Direct, false, 5000, 2);
        dm.direct_peer_id = Some(vc_peer);
        dm.last_message_id = Some(msg_id);
        dm.last_message_preview = Some("Hello AI".into());
        store.upsert_room(&dm).unwrap();
        store
            .upsert_message(&sample_echo(dm_id, msg_id, "Hello AI"))
            .unwrap();

        // Initially actor_kind is unknown -> not VC yet.
        let before = store.get_room(dm_id).unwrap().unwrap();
        assert!(!before.is_virtual_contributor);
        assert!(!before.capabilities.can_reset_conversation);

        // Caching `virtual_contributor` kind automatically marks the Direct room as VC!
        assert!(
            store
                .upsert_actor_kind(vc_peer, "virtual_contributor")
                .unwrap()
        );
        assert!(
            !store
                .upsert_actor_kind(vc_peer, "virtual_contributor")
                .unwrap()
        );
        let after = store.get_room(dm_id).unwrap().unwrap();
        assert!(after.is_virtual_contributor);
        assert!(after.capabilities.can_reset_conversation);

        // Capture a read fence and pre-reset cutoff BEFORE resetting the conversation.
        let pre_reset_fence = store.snapshot_room_read_fence(dm_id).unwrap();
        let pre_reset_cutoff = store.room_latest_cached_ts(dm_id).unwrap();
        store
            .reset_room_conversation_cache(dm_id, pre_reset_cutoff)
            .unwrap();

        // Cached timeline and summary preview/unread must be wiped.
        assert!(store.list_timeline(dm_id, None, 20).unwrap().is_empty());
        let reset_room = store.get_room(dm_id).unwrap().unwrap();
        assert_eq!(reset_room.unread_count, 0);
        assert_eq!(reset_room.last_message_id, None);
        assert_eq!(reset_room.last_message_preview, None);
        assert_eq!(reset_room.last_message_ts_ms, None);

        // Pre-reset history read MUST be fenced out by bumped `membership_gen`, returning
        // `generation_stale = true` and zero stale items.
        let outcome = store
            .upsert_messages_batch_fenced(
                dm_id,
                pre_reset_fence,
                &[sample_echo(dm_id, msg_id, "stale pre-reset")],
                &HashMap::new(),
                &HashMap::new(),
                &HashSet::new(),
                &[],
            )
            .unwrap();
        assert!(outcome.generation_stale);
        assert!(outcome.items.is_empty());
        assert!(store.list_timeline(dm_id, None, 20).unwrap().is_empty());

        // Finding #5: both an in-flight reset-fenced `sync_rooms_fenced` tick (even with a newer
        // ts) AND a post-restart replay with `ts <= reset_cutoff_ts_ms` MUST NOT restore the
        // deleted pre-reset preview into the chat list, while a genuinely newer post-reset
        // message (`ts > reset_cutoff_ts_ms`) IS accepted cleanly.
        let mut stale_inflight = dm.clone();
        stale_inflight.last_message_ts_ms = Some(9_000);
        stale_inflight.last_message_preview = Some("deleted in-flight preview".into());
        stale_inflight.unread_count = 3;
        store
            .sync_rooms_fenced(&[stale_inflight], &HashSet::from([dm_id]))
            .unwrap();
        let after_fenced = store.get_room(dm_id).unwrap().unwrap();
        assert_eq!(after_fenced.last_message_preview, None);
        assert_eq!(after_fenced.last_message_ts_ms, None);
        assert_eq!(after_fenced.unread_count, 0);

        // Unfenced replay at `ts == 5000 <= reset_cutoff_ts_ms (5000)` is also rejected.
        store.sync_rooms(&[dm.clone()]).unwrap();
        let after_cutoff_replay = store.get_room(dm_id).unwrap().unwrap();
        assert_eq!(after_cutoff_replay.last_message_preview, None);
        assert_eq!(after_cutoff_replay.last_message_ts_ms, None);
        assert_eq!(after_cutoff_replay.unread_count, 0);

        // Fresh post-reset message at `ts == 6000 > reset_cutoff_ts_ms (5000)` IS accepted.
        let mut fresh = dm.clone();
        fresh.last_message_id = Some(MessageId(Uuid::new_v4()));
        fresh.last_message_ts_ms = Some(6_000);
        fresh.last_message_preview = Some("Fresh post-reset message".into());
        store.sync_rooms(&[fresh]).unwrap();
        let after_fresh = store.get_room(dm_id).unwrap().unwrap();
        assert_eq!(
            after_fresh.last_message_preview.as_deref(),
            Some("Fresh post-reset message")
        );
        assert_eq!(after_fresh.last_message_ts_ms, Some(6_000));
    }

    #[test]
    fn update_room_metadata_and_remove_room_locally() {
        let dir = tempfile::tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let room_id = RoomId(Uuid::new_v4());
        let msg_id = MessageId(Uuid::new_v4());

        store
            .upsert_room(&sample_room(room_id.0, RoomKind::Group, false, 1000, 0))
            .unwrap();
        store
            .upsert_message(&sample_echo(room_id, msg_id, "hello"))
            .unwrap();

        assert!(
            store
                .update_room_metadata_locally(
                    room_id,
                    Some("Design Squad"),
                    Some(Some("mxc://alkem.io/ds")),
                )
                .unwrap()
        );
        let updated = store.get_room(room_id).unwrap().unwrap();
        assert_eq!(updated.title, "Design Squad");
        assert_eq!(updated.avatar_monogram, "DS");
        assert_eq!(updated.avatar_mxc.as_deref(), Some("mxc://alkem.io/ds"));

        // Clear avatar locally.
        assert!(
            store
                .update_room_metadata_locally(room_id, None, Some(None))
                .unwrap()
        );
        assert_eq!(store.get_room(room_id).unwrap().unwrap().avatar_mxc, None);

        // Remove room locally clears room + messages.
        let staged = store.remove_room_locally(room_id).unwrap();
        assert!(staged.is_empty());
        assert!(store.get_room(room_id).unwrap().is_none());
        assert!(store.list_timeline(room_id, None, 20).unwrap().is_empty());
    }

    #[test]
    fn reset_cutoff_ignores_unsent_local_echo_clock_skew() {
        let dir = tempfile::tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let dm_id = RoomId(Uuid::new_v4());

        let dm = sample_room(dm_id.0, RoomKind::Direct, false, 5_000, 0);
        store.upsert_room(&dm).unwrap();

        let mut sent_msg = sample_echo(dm_id, MessageId(Uuid::new_v4()), "server-stamped");
        sent_msg.timestamp_ms = 5_000;
        sent_msg.send_state = SendState::Sent;
        store.upsert_message(&sent_msg).unwrap();

        // Simulate a fast client clock writing unsent/failed local echoes far ahead of server time.
        let mut pending_echo = sample_echo(dm_id, MessageId(Uuid::new_v4()), "queued fast clock");
        pending_echo.timestamp_ms = 9_999_999;
        pending_echo.send_state = SendState::LocalEcho;
        store.upsert_message(&pending_echo).unwrap();

        let mut failed_echo = sample_echo(dm_id, MessageId(Uuid::new_v4()), "failed fast clock");
        failed_echo.timestamp_ms = 10_000_000;
        failed_echo.send_state = SendState::Failed;
        store.upsert_message(&failed_echo).unwrap();

        // Simulate a SUCCESSFUL outbox send promoted to `SendState::Sent` with a skewed client
        // clock (`12_000_000`), followed IMMEDIATELY by reset before sync echoes `origin_server_ts`.
        let txn_id = Uuid::new_v4();
        let echo_id = MessageId(Uuid::new_v4());
        let confirmed_id = MessageId(Uuid::new_v4());
        let mut echo = sample_echo(dm_id, echo_id, "just sent fast clock");
        echo.timestamp_ms = 12_000_000;
        let outbox_item = OutboxItem {
            txn_id,
            room_id: dm_id,
            local_echo_id: echo_id,
            state: OutboxState::Pending,
            attempts: 0,
            last_error: None,
            payload: OutboxPayload::Text {
                body: MessageBody {
                    plain: "just sent fast clock".into(),
                    html: None,
                    mentions: Mentions::default(),
                },
                reply_to: None,
                thread_root: None,
            },
            created_at_ms: 12_000_000,
        };
        store
            .enqueue_outbox_with_echo(&outbox_item, &echo, false)
            .unwrap();
        let claimed_attempt = store.claim_outbox_item(txn_id).unwrap().unwrap();
        let mut confirmed = sample_echo(dm_id, confirmed_id, "just sent fast clock");
        confirmed.timestamp_ms = 12_000_000;
        confirmed.send_state = SendState::Sent;
        assert!(
            store
                .complete_outbox_with_confirmed(txn_id, claimed_attempt, echo_id, &confirmed)
                .unwrap()
        );

        // Cutoff MUST reflect ONLY server-observed timestamps (5_000), ignoring both unsent echoes
        // AND the outbox-promoted `Sent` row whose timestamp came from the client clock!
        let cutoff = store.room_latest_cached_ts(dm_id).unwrap();
        assert_eq!(cutoff, Some(5_000));

        // Reset immediately after successful send; a server-stamped post-reset reply at 6_000
        // MUST preserve preview, unread_count, and highlight_count.
        store.reset_room_conversation_cache(dm_id, cutoff).unwrap();

        let mut fresh = dm.clone();
        fresh.last_message_id = Some(MessageId(Uuid::new_v4()));
        fresh.last_message_ts_ms = Some(6_000);
        fresh.last_message_preview = Some("Fresh post-reset VC reply".into());
        fresh.unread_count = 1;
        fresh.highlight_count = 1;
        store.sync_rooms(&[fresh]).unwrap();

        let after = store.get_room(dm_id).unwrap().unwrap();
        assert_eq!(
            after.last_message_preview.as_deref(),
            Some("Fresh post-reset VC reply")
        );
        assert_eq!(after.last_message_ts_ms, Some(6_000));
        assert_eq!(after.unread_count, 1);
        assert_eq!(after.highlight_count, 1);

        // Once server sync/history DOES write a server-observed event at 7_500, `room_latest_cached_ts`
        // observes it accurately.
        let mut server_synced = sample_echo(dm_id, MessageId(Uuid::new_v4()), "server echoed");
        server_synced.timestamp_ms = 7_500;
        server_synced.send_state = SendState::Sent;
        store.upsert_messages_batch(&[server_synced]).unwrap();
        assert_eq!(store.room_latest_cached_ts(dm_id).unwrap(), Some(7_500));
    }

    #[test]
    fn upgraded_db_scrubs_inflated_room_ts_and_reset_cutoff() {
        let dir = tempfile::tempdir().unwrap();
        let valid_dm_id = RoomId(Uuid::new_v4());
        let inflated_dm_id = RoomId(Uuid::new_v4());
        let valid_dm = sample_room(valid_dm_id.0, RoomKind::Direct, false, 5_000, 0);
        let inflated_dm = sample_room(inflated_dm_id.0, RoomKind::Direct, false, 12_000_000, 0);

        {
            let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
            store.upsert_room(&valid_dm).unwrap();
            store.upsert_room(&inflated_dm).unwrap();
            // Simulate a pre-migration database with BOTH:
            // (A) `valid_dm_id`: a valid VC reset cutoff (`5_000`) whose deleted pre-reset
            //     preview/unread must STILL be rejected on launch after upgrade!
            // (B) `inflated_dm_id`: an inflated client-clock outbox timestamp (`12_000_000`)
            //     already persisted in `rooms.last_message_ts_ms`, `rooms.reset_cutoff_ts_ms`,
            //     and a pre-provenance `messages` row (`server_ts_observed = 0`).
            store
                .reset_room_conversation_cache(valid_dm_id, Some(5_000))
                .unwrap();
            let conn = store.lock().unwrap();
            let mut inflated_msg =
                sample_echo(inflated_dm_id, MessageId(Uuid::new_v4()), "old outbox");
            inflated_msg.timestamp_ms = 12_000_000;
            inflated_msg.send_state = SendState::Sent;
            let raw_msg = serde_json::to_string(&inflated_msg).unwrap();
            conn.execute(
                "INSERT INTO messages (id, room_id, thread_root_id, timestamp_ms, send_state, item_json, applied_edit_id, edit_body_suppressed, server_ts_observed)
                 VALUES (?1, ?2, NULL, 12000000, 'sent', ?3, NULL, 0, 0)",
                params![
                    inflated_msg.id.0.to_string(),
                    inflated_dm_id.0.to_string(),
                    raw_msg
                ],
            )
            .unwrap();
            conn.execute(
                "UPDATE rooms SET last_message_ts_ms = 12000000, reset_cutoff_ts_ms = 12000000, reset_cutoff_unverified = 0 WHERE id = ?1",
                params![inflated_dm_id.0.to_string()],
            )
            .unwrap();
            conn.execute(
                "DELETE FROM kv_meta WHERE key = 'migrated_server_ts_provenance_v2'",
                [],
            )
            .unwrap();
        }

        // Reopening runs the one-time provenance migration: scrubs unverified `last_message_ts_ms`
        // while keeping `reset_cutoff_ts_ms` intact (marked unverified for reconcile repair).
        let reopened = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        assert_eq!(
            reopened.room_latest_cached_ts(inflated_dm_id).unwrap(),
            None
        );
        assert_eq!(
            reopened
                .get_room(inflated_dm_id)
                .unwrap()
                .unwrap()
                .last_message_ts_ms,
            None
        );

        // Scenario A: replaying a stale pre-reset Sliding Sync snapshot for `valid_dm_id`
        // (`ts = 5_000 <= 5_000`) on first launch after upgrade MUST STILL BE REJECTED!
        let mut stale_valid = valid_dm.clone();
        stale_valid.last_message_id = Some(MessageId(Uuid::new_v4()));
        stale_valid.last_message_ts_ms = Some(5_000);
        stale_valid.last_message_preview = Some("deleted pre-reset preview".into());
        stale_valid.unread_count = 2;
        stale_valid.highlight_count = 1;

        // Scenario B (part 1): stale pre-reset replay on `inflated_dm_id` (`ts = 4_000`) is ALSO
        // rejected immediately!
        let mut stale_inflated = inflated_dm.clone();
        stale_inflated.last_message_id = Some(MessageId(Uuid::new_v4()));
        stale_inflated.last_message_ts_ms = Some(4_000);
        stale_inflated.last_message_preview = Some("deleted inflated pre-reset".into());
        stale_inflated.unread_count = 3;
        stale_inflated.highlight_count = 1;

        reopened
            .sync_rooms(&[stale_valid.clone(), stale_inflated])
            .unwrap();
        let after_valid_replay = reopened.get_room(valid_dm_id).unwrap().unwrap();
        assert_eq!(after_valid_replay.last_message_preview, None);
        assert_eq!(after_valid_replay.last_message_ts_ms, None);
        assert_eq!(after_valid_replay.unread_count, 0);
        assert_eq!(after_valid_replay.highlight_count, 0);

        let after_inflated_replay = reopened.get_room(inflated_dm_id).unwrap().unwrap();
        assert_eq!(after_inflated_replay.last_message_preview, None);
        assert_eq!(after_inflated_replay.unread_count, 0);

        // Authoritative empty `/messages` reconcile keeps deleted pre-reset replays rejected,
        // EVEN IF an old cached `server_ts_observed = 1` row remained locally from before an
        // offline reset on another device!
        let mut stale_cached_row = sample_echo(
            valid_dm_id,
            stale_valid.last_message_id.unwrap(),
            "offline stale",
        );
        stale_cached_row.timestamp_ms = 5_000;
        stale_cached_row.send_state = SendState::Sent;
        reopened.upsert_messages_batch(&[stale_cached_row]).unwrap();
        let snap_valid = reopened.snapshot_dirty_room(valid_dm_id).unwrap().unwrap();
        reopened
            .complete_room_reconcile(RoomReconcileCommit {
                room_id: valid_dm_id,
                items: &[],
                event_timestamps: &[],
                missing_events: &[],
                rechecked_fully_read: FullyReadRecheckOutcome::NotRequested,
                relation_links: &[],
                redacted_reactions: &[],
                newest_event_id: None,
                expected_fence: Some((snap_valid.membership_gen, snap_valid.dirty_rev)),
                max_event_write_seq: Some(snap_valid.event_write_seq),
                cleared_targets: &snap_valid.dirty_targets,
            })
            .unwrap();
        let after_empty_reconcile = reopened.get_room(valid_dm_id).unwrap().unwrap();
        assert_eq!(after_empty_reconcile.last_message_preview, None);
        assert_eq!(after_empty_reconcile.unread_count, 0);
        assert_eq!(after_empty_reconcile.highlight_count, 0);

        // Repeated unchanged rejected snapshot at `ts == 5_000` is STILL rejected AND MUST NOT
        // re-dirty `room_sync_state` on every Sliding Sync tick!
        reopened
            .sync_rooms(&[stale_valid.clone(), inflated_dm.clone()])
            .unwrap();
        let after_second_replay = reopened.get_room(valid_dm_id).unwrap().unwrap();
        assert_eq!(after_second_replay.last_message_preview, None);
        assert_eq!(after_second_replay.unread_count, 0);
        assert!(
            reopened.snapshot_dirty_room(valid_dm_id).unwrap().is_none(),
            "unchanged rejected snapshot must not re-trigger /messages on subsequent ticks"
        );

        // Resetting `valid_dm_id` a second time while empty MUST preserve its migrated replay
        // cutoff (`5_000`) so the same pre-reset snapshot stays rejected!
        reopened
            .reset_room_conversation_cache(valid_dm_id, None)
            .unwrap();
        reopened
            .sync_rooms(&[stale_valid, inflated_dm.clone()])
            .unwrap();
        let after_second_reset = reopened.get_room(valid_dm_id).unwrap().unwrap();
        assert_eq!(after_second_reset.last_message_preview, None);
        assert_eq!(after_second_reset.unread_count, 0);

        // Scenario B (part 2): a genuinely fresh post-reset VC reply at `ts = 6_000` arrives on
        // `inflated_dm_id` (below the inflated `12_000_000` cutoff). `sync_rooms` stashes the
        // candidate and marks the room dirty; authoritative `/messages` reconciliation confirms
        // `fresh_ev` exists on the server, repairs `reset_cutoff_ts_ms` (`5_999`), and restores
        // preview, timestamp, `unread_count = 1`, and `highlight_count = 1`!
        let fresh_ev = MessageId(Uuid::new_v4());
        let mut fresh_sync = inflated_dm.clone();
        fresh_sync.last_message_id = Some(fresh_ev);
        fresh_sync.last_message_ts_ms = Some(6_000);
        fresh_sync.last_message_preview = Some("Fresh post-upgrade VC reply".into());
        fresh_sync.unread_count = 1;
        fresh_sync.highlight_count = 1;
        reopened
            .sync_rooms(&[valid_dm.clone(), fresh_sync])
            .unwrap();

        let snap_inflated = reopened
            .snapshot_dirty_room(inflated_dm_id)
            .unwrap()
            .unwrap();
        let mut fresh_item = sample_echo(inflated_dm_id, fresh_ev, "Fresh post-upgrade VC reply");
        fresh_item.timestamp_ms = 6_000;
        fresh_item.send_state = SendState::Sent;
        let outcome = reopened
            .complete_room_reconcile(RoomReconcileCommit {
                room_id: inflated_dm_id,
                items: &[fresh_item],
                event_timestamps: &[(fresh_ev, 6_000)],
                missing_events: &[],
                rechecked_fully_read: FullyReadRecheckOutcome::NotRequested,
                relation_links: &[],
                redacted_reactions: &[],
                newest_event_id: Some(fresh_ev),
                expected_fence: Some((snap_inflated.membership_gen, snap_inflated.dirty_rev)),
                max_event_write_seq: Some(snap_inflated.event_write_seq),
                cleared_targets: &snap_inflated.dirty_targets,
            })
            .unwrap();
        assert!(matches!(
            outcome,
            ReconcileCommitOutcome::Committed {
                summary_updated: true
            }
        ));

        let after_repair = reopened.get_room(inflated_dm_id).unwrap().unwrap();
        assert_eq!(after_repair.last_message_ts_ms, Some(6_000));
        assert_eq!(
            after_repair.last_message_preview.as_deref(),
            Some("Fresh post-upgrade VC reply")
        );
        assert_eq!(after_repair.unread_count, 1);
        assert_eq!(after_repair.highlight_count, 1);

        // Subsequent fresh post-reset reply at `ts = 7_000` is accepted directly by `sync_rooms`
        // (because the inflated cutoff was repaired to `5_999`), AND restarts preserve it!
        let mut next_fresh = inflated_dm;
        next_fresh.last_message_id = Some(MessageId(Uuid::new_v4()));
        next_fresh.last_message_ts_ms = Some(7_000);
        next_fresh.last_message_preview = Some("Second post-upgrade reply".into());
        next_fresh.unread_count = 2;
        next_fresh.highlight_count = 1;
        reopened.sync_rooms(&[valid_dm, next_fresh]).unwrap();

        drop(reopened);
        let reopened_again = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let after_restart = reopened_again.get_room(inflated_dm_id).unwrap().unwrap();
        assert_eq!(after_restart.last_message_ts_ms, Some(7_000));
        assert_eq!(after_restart.unread_count, 2);
        assert_eq!(
            reopened_again
                .room_latest_cached_ts(inflated_dm_id)
                .unwrap(),
            Some(7_000)
        );
    }

    #[test]
    fn upgraded_cutoff_repair_respects_redactions_and_refreshes_pending_unread_counts() {
        let dir = tempfile::tempdir().unwrap();
        let dm_id = RoomId(Uuid::new_v4());
        let dm = sample_room(dm_id.0, RoomKind::Direct, false, 12_000_000, 0);
        {
            let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
            store.upsert_room(&dm).unwrap();
            let conn = store.lock().unwrap();
            conn.execute(
                "UPDATE rooms SET last_message_ts_ms = 12000000, reset_cutoff_ts_ms = 12000000, reset_cutoff_unverified = 0 WHERE id = ?1",
                params![dm_id.0.to_string()],
            )
            .unwrap();
            conn.execute(
                "DELETE FROM kv_meta WHERE key = 'migrated_server_ts_provenance_v2'",
                [],
            )
            .unwrap();
        }

        let reopened = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let fresh_ev = MessageId(Uuid::new_v4());

        // Tick 1: fresh post-reset reply arrives with `unread_count = 2, highlight_count = 1`.
        let mut tick1 = dm.clone();
        tick1.last_message_id = Some(fresh_ev);
        tick1.last_message_ts_ms = Some(6_000);
        tick1.last_message_preview = Some("Secret before redaction".into());
        tick1.unread_count = 2;
        tick1.highlight_count = 1;
        reopened.sync_rooms(&[tick1]).unwrap();
        let snap1 = reopened.snapshot_dirty_room(dm_id).unwrap().unwrap();

        // Tick 2 (while `/messages` is in flight): another device read the message (`unread = 0,
        // highlight = 0`), AND a redaction landed for `fresh_ev`!
        let mut tick2 = dm;
        tick2.last_message_id = Some(fresh_ev);
        tick2.last_message_ts_ms = Some(6_000);
        tick2.last_message_preview = Some("Secret before redaction".into());
        tick2.unread_count = 0;
        tick2.highlight_count = 0;
        reopened.sync_rooms(&[tick2]).unwrap();
        let snap2 = reopened.snapshot_dirty_room(dm_id).unwrap().unwrap();
        // Same pending event MUST NOT re-bump `dirty_rev`, while updating stashed counts to 0!
        assert_eq!(snap2.dirty_rev, snap1.dirty_rev);
        reopened.record_redactions(&[(dm_id, fresh_ev)]).unwrap();

        // In-flight `/messages` response returns the pre-redaction text of `fresh_ev`.
        // Reconcile MUST sanitize the preview via the tombstone (`None`) AND restore the updated
        // `unread_count = 0, highlight_count = 0` (NOT stale `2` / `1`), while repairing cutoff!
        let mut raw_item = sample_echo(dm_id, fresh_ev, "Secret before redaction");
        raw_item.timestamp_ms = 6_000;
        raw_item.send_state = SendState::Sent;
        reopened
            .complete_room_reconcile(RoomReconcileCommit {
                room_id: dm_id,
                items: &[raw_item],
                event_timestamps: &[(fresh_ev, 6_000)],
                missing_events: &[],
                rechecked_fully_read: FullyReadRecheckOutcome::NotRequested,
                relation_links: &[],
                redacted_reactions: &[],
                newest_event_id: Some(fresh_ev),
                expected_fence: Some((snap1.membership_gen, snap1.dirty_rev)),
                max_event_write_seq: Some(snap1.event_write_seq),
                cleared_targets: &snap1.dirty_targets,
            })
            .unwrap();

        let after = reopened.get_room(dm_id).unwrap().unwrap();
        assert_eq!(
            after.last_message_preview, None,
            "tombstoned redaction must never resurrect deleted preview text"
        );
        assert_eq!(
            after.unread_count, 0,
            "cleared unread count must not regress"
        );
        assert_eq!(
            after.highlight_count, 0,
            "cleared highlight count must not regress"
        );
        assert_eq!(after.last_message_ts_ms, Some(6_000));
    }

    #[test]
    fn thread_drafts_persist_independently_and_clear_only_matching_scope_on_enqueue() {
        let dir = tempfile::tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let room_id = RoomId(Uuid::new_v4());
        let root_a = MessageId(Uuid::new_v4());
        let root_b = MessageId(Uuid::new_v4());
        store
            .upsert_room(&sample_room(room_id.0, RoomKind::Group, false, 1_000, 0))
            .unwrap();

        // Save room draft + two thread drafts.
        assert!(
            store
                .save_draft(&Draft {
                    room_id,
                    text: "main draft".into(),
                    reply_to_message_id: None,
                    thread_root_id: None,
                    editing_message_id: None,
                    updated_at_ms: 1_000,
                })
                .unwrap()
        );
        assert!(
            store
                .save_thread_draft(room_id, root_a, "thread A draft")
                .unwrap()
        );
        assert!(
            !store
                .save_thread_draft(room_id, root_a, "thread A draft")
                .unwrap()
        );
        assert!(
            store
                .save_thread_draft(room_id, root_b, "thread B draft")
                .unwrap()
        );

        assert_eq!(
            store.get_thread_draft(room_id, root_a).unwrap().as_deref(),
            Some("thread A draft")
        );
        assert_eq!(
            store.get_thread_draft(room_id, root_b).unwrap().as_deref(),
            Some("thread B draft")
        );

        // Sending a reply in `root_a` clears ONLY `root_a`'s draft, keeping main draft & `root_b`.
        let txn_a = Uuid::new_v4();
        let mut echo_a = sample_echo(room_id, MessageId(txn_a), "sent to thread A");
        echo_a.thread_root_id = Some(root_a);
        store
            .enqueue_outbox_with_echo(
                &OutboxItem {
                    txn_id: txn_a,
                    room_id,
                    local_echo_id: MessageId(txn_a),
                    state: OutboxState::Pending,
                    attempts: 0,
                    last_error: None,
                    payload: OutboxPayload::Text {
                        body: MessageBody {
                            plain: "sent to thread A".into(),
                            html: None,
                            mentions: Mentions::default(),
                        },
                        reply_to: None,
                        thread_root: Some(root_a),
                    },
                    created_at_ms: 2_000,
                },
                &echo_a,
                true,
            )
            .unwrap();

        assert_eq!(store.get_thread_draft(room_id, root_a).unwrap(), None);
        assert_eq!(
            store.get_thread_draft(room_id, root_b).unwrap().as_deref(),
            Some("thread B draft")
        );
        assert_eq!(
            store.get_draft(room_id).unwrap().map(|d| d.text).as_deref(),
            Some("main draft")
        );

        // Saving whitespace clears the draft.
        assert!(store.save_thread_draft(room_id, root_b, "   ").unwrap());
        assert!(!store.save_thread_draft(room_id, root_b, "").unwrap());
        assert_eq!(store.get_thread_draft(room_id, root_b).unwrap(), None);

        // Reset & remove clean up remaining thread drafts.
        assert!(store.save_thread_draft(room_id, root_b, "after").unwrap());
        store.reset_room_conversation_cache(room_id, None).unwrap();
        assert_eq!(store.get_thread_draft(room_id, root_b).unwrap(), None);
    }

    #[test]
    fn room_marked_unread_persists_across_sync_filters_unread_and_clears_on_read_or_reset() {
        let dir = tempfile::tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let room_id = RoomId(Uuid::new_v4());
        let msg_id = MessageId(Uuid::new_v4());
        let mut room = sample_room(room_id.0, RoomKind::Direct, false, 1_000, 0);
        room.last_message_id = Some(msg_id);
        store.upsert_room(&room).unwrap();

        // Not unread initially.
        assert!(
            store
                .list_conversations(&ChatFilter::Unread, false)
                .unwrap()
                .is_empty()
        );

        // Mark unread -> appears in ChatFilter::Unread; no-op repeat returns None.
        let marked = store
            .set_room_marked_unread(room_id, true)
            .unwrap()
            .unwrap();
        assert!(marked.is_marked_unread);
        assert!(
            store
                .set_room_marked_unread(room_id, true)
                .unwrap()
                .is_none()
        );
        let unread_rooms = store
            .list_conversations(&ChatFilter::Unread, false)
            .unwrap();
        assert_eq!(unread_rooms.len(), 1);
        assert_eq!(unread_rooms[0].id, room_id);
        assert!(unread_rooms[0].is_marked_unread);

        // Preserved across Sliding Sync tick.
        store.sync_rooms(&[room.clone()]).unwrap();
        assert!(store.get_room(room_id).unwrap().unwrap().is_marked_unread);

        // Round 76 Finding #2: Atomic pin & archive mutations preserve `is_marked_unread`,
        // `is_muted`, and `marked_unread_rev` without clobbering concurrent unread marks.
        let fence_before_pin = store.room_marked_unread_fence(room_id).unwrap();
        store.set_room_muted(room_id, true).unwrap();
        let pinned = store.set_room_pinned(room_id, true).unwrap().unwrap();
        assert!(pinned.is_pinned);
        assert!(pinned.is_muted);
        assert!(pinned.is_marked_unread);
        assert_eq!(
            store.room_marked_unread_fence(room_id).unwrap(),
            fence_before_pin
        );
        let archived = store.set_room_archived(room_id, true).unwrap().unwrap();
        assert!(archived.is_archived);
        assert!(archived.is_pinned);
        assert!(archived.is_muted);
        assert!(archived.is_marked_unread);
        assert_eq!(
            store.room_marked_unread_fence(room_id).unwrap(),
            fence_before_pin
        );
        store.set_room_archived(room_id, false).unwrap();
        store.set_room_pinned(room_id, false).unwrap();
        store.set_room_muted(room_id, false).unwrap();

        // Auto-cleared when confirmed read receipt is persisted.
        let read = store
            .set_room_fully_read(room_id, msg_id, Some(msg_id))
            .unwrap()
            .unwrap();
        assert!(!read.is_marked_unread);
        assert!(
            store
                .list_conversations(&ChatFilter::Unread, false)
                .unwrap()
                .is_empty()
        );

        // Auto-cleared on conversation cache reset.
        store.set_room_marked_unread(room_id, true).unwrap();
        store.reset_room_conversation_cache(room_id, None).unwrap();
        assert!(!store.get_room(room_id).unwrap().unwrap().is_marked_unread);
    }

    #[test]
    fn cancel_sending_upload_with_echo_is_fenced_by_state_and_attempt() {
        let dir = tempfile::tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let room_id = RoomId(Uuid::new_v4());
        let txn_id = Uuid::new_v4();
        let echo_id = MessageId(txn_id);
        store
            .upsert_room(&sample_room(room_id.0, RoomKind::Direct, false, 1_000, 0))
            .unwrap();

        let item = OutboxItem {
            txn_id,
            room_id,
            local_echo_id: echo_id,
            state: OutboxState::Pending,
            attempts: 0,
            last_error: None,
            payload: OutboxPayload::Media {
                local_path: "/tmp/staged.bin".into(),
                filename: "staged.bin".into(),
                mime_type: "application/octet-stream".into(),
                caption: None,
                is_voice_note: false,
                reply_to: None,
                thread_root: None,
                uploaded_mxc: None,
                uploaded_size: None,
            },
            created_at_ms: 1_500,
        };
        let echo = sample_echo(room_id, echo_id, "staged.bin");
        store.enqueue_outbox_with_echo(&item, &echo, false).unwrap();

        // Pending row cannot be cancelled via `cancel_sending_upload_with_echo`.
        assert!(
            store
                .cancel_sending_upload_with_echo(txn_id, 0)
                .unwrap()
                .is_none()
        );

        // Claim moves it to `sending` with `attempts == 1`.
        let claim_attempt = store.claim_outbox_item(txn_id).unwrap().unwrap();
        assert_eq!(claim_attempt, 1);

        // Wrong attempt does not cancel.
        assert!(
            store
                .cancel_sending_upload_with_echo(txn_id, 2)
                .unwrap()
                .is_none()
        );

        // Matching `(txn_id, 1)` removes both outbox row and local echo.
        let removed = store
            .cancel_sending_upload_with_echo(txn_id, 1)
            .unwrap()
            .unwrap();
        assert_eq!(removed.txn_id, txn_id);
        assert!(store.list_outbox_for_room(room_id).unwrap().is_empty());
        assert!(store.list_timeline(room_id, None, 10).unwrap().is_empty());
    }

    #[test]
    fn fenced_mark_read_preserves_newer_manual_unread_and_outbox_clear_if_matches_preserves_newer_draft()
     {
        let dir = tempfile::tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let room_id = RoomId(Uuid::new_v4());
        let msg_id = MessageId(Uuid::new_v4());
        let root_id = MessageId(Uuid::new_v4());
        let mut room = sample_room(room_id.0, RoomKind::Direct, false, 1_000, 0);
        room.last_message_id = Some(msg_id);
        store.upsert_room(&room).unwrap();

        // Finding #7 & Round 2 #4: capture `(membership_gen, marked_unread_rev)` before mark_read,
        // then user marks unread -> delayed fenced mark_read must NOT clear the newer manual unread
        // mark; AND leave+rejoin recreating the room row at the same `rev == 1` with a higher
        // `membership_gen` must ALSO preserve the new manual unread mark!
        let fence_before = store.room_marked_unread_fence(room_id).unwrap();
        store.set_room_marked_unread(room_id, true).unwrap();
        let fence_after = store.room_marked_unread_fence(room_id).unwrap();
        assert_ne!(fence_after, fence_before);
        let stale_ack = store
            .set_room_fully_read_fenced(room_id, msg_id, Some(msg_id), Some(fence_before))
            .unwrap()
            .unwrap();
        assert!(
            stale_ack.is_marked_unread,
            "delayed mark_read ack must not erase newer manual unread mark"
        );
        // Leave + rejoin: old fence `(gen1, rev1)` vs recreated room at `(gen2, rev1)` ->
        // Round 3 #4: MUST reject the ENTIRE acknowledgement (returning `Ok(None)` without
        // setting `m.fully_read`, clearing `unread_count`, or clearing `is_marked_unread`)!
        store.remove_room_locally(room_id).unwrap();
        let mut rejoined_room = room.clone();
        rejoined_room.unread_count = 3;
        store.upsert_room(&rejoined_room).unwrap();
        let mut tail_msg = sample_echo(room_id, msg_id, "tail");
        tail_msg.timestamp_ms = 1_000;
        tail_msg.send_state = SendState::Sent;
        store.upsert_message(&tail_msg).unwrap();
        store.set_room_marked_unread(room_id, true).unwrap();
        let fence_rejoined = store.room_marked_unread_fence(room_id).unwrap();
        assert_eq!(fence_rejoined.unwrap().1, fence_after.unwrap().1);
        assert_ne!(fence_rejoined.unwrap().0, fence_after.unwrap().0);
        assert!(
            store
                .set_room_fully_read_fenced(room_id, msg_id, Some(msg_id), Some(fence_after))
                .unwrap()
                .is_none(),
            "stale membership_gen ack must be rejected completely"
        );
        // Room absent at request start (`Some(None)`) must also be rejected completely.
        assert!(
            store
                .set_room_fully_read_fenced(room_id, msg_id, Some(msg_id), Some(None))
                .unwrap()
                .is_none(),
            "absent-at-start ack must be rejected completely"
        );
        let after_rejected = store.get_room(room_id).unwrap().unwrap();
        assert_eq!(after_rejected.fully_read_event_id, None);
        assert_eq!(after_rejected.unread_count, 3);
        assert!(after_rejected.is_marked_unread);

        // A fresh mark_read capturing `fence_rejoined` DOES advance & clear it.
        let fresh_ack = store
            .set_room_fully_read_fenced(room_id, msg_id, Some(msg_id), Some(fence_rejoined))
            .unwrap()
            .unwrap();
        assert!(!fresh_ack.is_marked_unread);
        assert_eq!(fresh_ack.unread_count, 0);

        // Finding #6 & Round 3 #1: `OutboxDraftClear::IfRev` clears BOTH main `drafts` AND
        // `thread_drafts` ONLY when the exact monotonic `draft_rev` matches — preserving a newer
        // edit even if the user typed the exact same text again!
        let (changed_main, rev_main_1) = store
            .save_draft_with_rev(&Draft {
                room_id,
                text: "main attachment caption".into(),
                reply_to_message_id: None,
                thread_root_id: None,
                editing_message_id: None,
                updated_at_ms: 1_500,
            })
            .unwrap();
        assert!(changed_main && rev_main_1 >= 1);
        // Re-saving identical text (e.g. user retypes the exact same caption while an earlier
        // attachment is still staging BEFORE enqueue deletes the original row!) still reports
        // `changed == false` (no redundant broadcast) while allocating a strictly higher
        // `draft_rev` so the older `IfRev(rev_main_1)` enqueue MUST NOT delete the newer draft!
        let (noop_main, rev_main_1_retyped) = store
            .save_draft_with_rev(&Draft {
                room_id,
                text: "main attachment caption".into(),
                reply_to_message_id: None,
                thread_root_id: None,
                editing_message_id: None,
                updated_at_ms: 1_550,
            })
            .unwrap();
        assert!(!noop_main);
        assert!(
            rev_main_1_retyped > rev_main_1,
            "retyping identical text while staging must allocate a strictly newer draft_rev"
        );

        let txn_main_stale = Uuid::new_v4();
        let echo_main_stale = sample_echo(
            room_id,
            MessageId(txn_main_stale),
            "main attachment caption",
        );
        let item_main_ok = OutboxItem {
            txn_id: txn_main_stale,
            room_id,
            local_echo_id: MessageId(txn_main_stale),
            state: OutboxState::Pending,
            attempts: 0,
            last_error: None,
            payload: OutboxPayload::Media {
                local_path: "/tmp/main.bin".into(),
                filename: "main.bin".into(),
                mime_type: "application/octet-stream".into(),
                caption: None,
                is_voice_note: false,
                reply_to: None,
                thread_root: None,
                uploaded_mxc: None,
                uploaded_size: None,
            },
            created_at_ms: 1_600,
        };
        // Older `rev_main_1` commit leaves the retyped `rev_main_1_retyped` row intact!
        assert!(
            !store
                .enqueue_outbox_with_echo_options(
                    &item_main_ok,
                    &echo_main_stale,
                    OutboxDraftClear::IfRev(rev_main_1),
                    None,
                    None,
                )
                .unwrap()
        );
        assert_eq!(
            store.get_draft(room_id).unwrap().map(|d| d.text).as_deref(),
            Some("main attachment caption")
        );

        // Matching `rev_main_1_retyped` commit DOES consume it atomically.
        let txn_main_ok = Uuid::new_v4();
        let echo_main_ok = sample_echo(room_id, MessageId(txn_main_ok), "main attachment caption");
        let mut item_main_consume = item_main_ok.clone();
        item_main_consume.txn_id = txn_main_ok;
        item_main_consume.local_echo_id = MessageId(txn_main_ok);
        assert!(
            store
                .enqueue_outbox_with_echo_options(
                    &item_main_consume,
                    &echo_main_ok,
                    OutboxDraftClear::IfRev(rev_main_1_retyped),
                    None,
                    None,
                )
                .unwrap()
        );
        assert_eq!(store.get_draft(room_id).unwrap(), None);

        // Same ordering for `thread_drafts`: retyping identical caption BEFORE enqueue commits
        // bumps `draft_rev`, protecting the newer thread draft from the older send's `IfRev`!
        let (changed_th, rev_th_1) = store
            .save_thread_draft_with_rev(room_id, root_id, "submitted caption")
            .unwrap();
        assert!(changed_th && rev_th_1 > rev_main_1_retyped);
        let (noop_th, rev_th_1_retyped) = store
            .save_thread_draft_with_rev(room_id, root_id, "submitted caption")
            .unwrap();
        assert!(!noop_th && rev_th_1_retyped > rev_th_1);
        let txn1_stale = Uuid::new_v4();
        let mut echo1_stale = sample_echo(room_id, MessageId(txn1_stale), "submitted caption");
        echo1_stale.thread_root_id = Some(root_id);
        let item1 = OutboxItem {
            txn_id: txn1_stale,
            room_id,
            local_echo_id: MessageId(txn1_stale),
            state: OutboxState::Pending,
            attempts: 0,
            last_error: None,
            payload: OutboxPayload::Media {
                local_path: "/tmp/a.bin".into(),
                filename: "a.bin".into(),
                mime_type: "application/octet-stream".into(),
                caption: None,
                is_voice_note: false,
                reply_to: None,
                thread_root: Some(root_id),
                uploaded_mxc: None,
                uploaded_size: None,
            },
            created_at_ms: 2_000,
        };
        store
            .enqueue_outbox_with_echo_options(
                &item1,
                &echo1_stale,
                OutboxDraftClear::IfRev(rev_th_1),
                None,
                None,
            )
            .unwrap();
        assert_eq!(
            store.get_thread_draft(room_id, root_id).unwrap().as_deref(),
            Some("submitted caption")
        );
        let txn1 = Uuid::new_v4();
        let mut echo1 = sample_echo(room_id, MessageId(txn1), "submitted caption");
        echo1.thread_root_id = Some(root_id);
        let mut item1_consume = item1.clone();
        item1_consume.txn_id = txn1;
        item1_consume.local_echo_id = MessageId(txn1);
        store
            .enqueue_outbox_with_echo_options(
                &item1_consume,
                &echo1,
                OutboxDraftClear::IfRev(rev_th_1_retyped),
                None,
                None,
            )
            .unwrap();
        assert_eq!(store.get_thread_draft(room_id, root_id).unwrap(), None);

        // Finding #3, Round 2 #6, Round 3 #6: `require_unredacted_source` and
        // `require_target_membership_gen` reject enqueue inside the transaction if source was
        // tombstoned OR if either source or destination room was reset / departed!
        let src_gen = store.room_membership_gen(room_id).unwrap().unwrap();
        let redacted_src = MessageId(Uuid::new_v4());
        store.record_redactions(&[(room_id, redacted_src)]).unwrap();
        let txn3 = Uuid::new_v4();
        let echo3 = sample_echo(room_id, MessageId(txn3), "forwarded");
        let mut item3 = item1.clone();
        item3.txn_id = txn3;
        item3.local_echo_id = MessageId(txn3);
        assert!(matches!(
            store.enqueue_outbox_with_echo_options(
                &item3,
                &echo3,
                OutboxDraftClear::None,
                Some((room_id, redacted_src, src_gen)),
                Some(src_gen),
            ),
            Err(DomainError::InvalidConfig(_))
        ));
        // Unredacted source whose room was reset (bumping membership_gen) is rejected.
        let unredacted_src = MessageId(Uuid::new_v4());
        store.reset_room_conversation_cache(room_id, None).unwrap();
        let new_gen = store.room_membership_gen(room_id).unwrap().unwrap();
        assert_ne!(new_gen, src_gen);
        let txn4 = Uuid::new_v4();
        let echo4 = sample_echo(room_id, MessageId(txn4), "forwarded after reset");
        let mut item4 = item1.clone();
        item4.txn_id = txn4;
        item4.local_echo_id = MessageId(txn4);
        assert!(matches!(
            store.enqueue_outbox_with_echo_options(
                &item4,
                &echo4,
                OutboxDraftClear::None,
                Some((room_id, unredacted_src, src_gen)),
                Some(new_gen),
            ),
            Err(DomainError::InvalidConfig(_))
        ));
        // Valid source gen + stale destination gen is ALSO rejected.
        let txn5 = Uuid::new_v4();
        let echo5 = sample_echo(room_id, MessageId(txn5), "forwarded into stale dest");
        let mut item5 = item1;
        item5.txn_id = txn5;
        item5.local_echo_id = MessageId(txn5);
        assert!(matches!(
            store.enqueue_outbox_with_echo_options(
                &item5,
                &echo5,
                OutboxDraftClear::None,
                Some((room_id, unredacted_src, new_gen)),
                Some(src_gen),
            ),
            Err(DomainError::InvalidConfig(_))
        ));
    }

    #[test]
    fn round7_receipt_target_ignores_unhydrated_outbox_clock_and_repeat_mark_unread_bumps_rev() {
        let dir = tempfile::tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let room_uuid = Uuid::new_v4();
        let room_id = RoomId(room_uuid);
        let ev_server = MessageId(Uuid::new_v4());
        let ev_outbox = MessageId(Uuid::new_v4());
        let txn_id = Uuid::new_v4();
        let echo_id = MessageId(txn_id);

        // Finding #1: Server-observed message (`ts = 2_000`) + outbox-confirmed message with fast
        // client clock (`ts = 99_999`, `server_ts_observed = 0`).
        store
            .upsert_room(&sample_room(room_uuid, RoomKind::Direct, false, 2_000, 1))
            .unwrap();
        store
            .upsert_message(&TimelineItem {
                timestamp_ms: 2_000,
                ..sample_sent(room_id, ev_server, "server observed")
            })
            .unwrap();
        let outbox_item = OutboxItem {
            txn_id,
            room_id,
            local_echo_id: echo_id,
            state: OutboxState::Pending,
            attempts: 0,
            last_error: None,
            payload: OutboxPayload::Text {
                body: MessageBody {
                    plain: "fast clock outbox".into(),
                    html: None,
                    mentions: Mentions::default(),
                },
                reply_to: None,
                thread_root: None,
            },
            created_at_ms: 99_999,
        };
        let echo = TimelineItem {
            timestamp_ms: 99_999,
            ..sample_echo(room_id, echo_id, "fast clock outbox")
        };
        store
            .enqueue_outbox_with_echo(&outbox_item, &echo, false)
            .unwrap();
        let claimed_attempt = store.claim_outbox_item(txn_id).unwrap().unwrap();
        let confirmed = TimelineItem {
            timestamp_ms: 99_999,
            ..sample_sent(room_id, ev_outbox, "fast clock outbox")
        };
        assert!(
            store
                .complete_outbox_with_confirmed(txn_id, claimed_attempt, echo_id, &confirmed)
                .unwrap()
        );

        // `resolve_latest_sent_receipt_target` MUST ignore `ev_outbox`'s `server_ts_observed = 0`
        // row and request a server tail while carrying ONLY the verified `ev_server` fallback.
        assert_eq!(
            store.resolve_latest_sent_receipt_target(room_id).unwrap(),
            ReceiptTargetLookup::NeedsServerTail(Some((ev_server, 2_000)))
        );

        // Direct `set_room_fully_read(ev_outbox)` MUST NOT read `99_999` into
        // `local_read_receipt_ts_ms`: a newer sync snapshot at `3_000` must remain unread!
        let _ = store
            .set_room_fully_read(room_id, ev_outbox, Some(ev_outbox))
            .unwrap();
        store
            .sync_rooms(&[sample_room(room_uuid, RoomKind::Direct, false, 3_000, 1)])
            .unwrap();
        assert_eq!(
            store.get_room(room_id).unwrap().unwrap().unread_count,
            1,
            "unhydrated outbox client clock must never inflate local_read_receipt_ts_ms"
        );

        // Finding #3: Cold-cache `set_room_fully_read_fenced_with_timestamps` seeds the verified
        // server timestamp atomically inside the fenced transaction and clears unread immediately.
        let cold_uuid = Uuid::new_v4();
        let cold_room_id = RoomId(cold_uuid);
        let ev_cold = MessageId(Uuid::new_v4());
        let mut cold_room = sample_room(cold_uuid, RoomKind::Direct, false, 5_000, 2);
        cold_room.highlight_count = 1;
        cold_room.is_marked_unread = true;
        store.upsert_room(&cold_room).unwrap();
        let cold_fence = store
            .room_marked_unread_fence(cold_room_id)
            .unwrap()
            .unwrap();
        let cleared_cold = store
            .set_room_fully_read_fenced_with_timestamps(
                cold_room_id,
                ev_cold,
                Some(ev_cold),
                &[(ev_cold, 5_000)],
                Some(Some(cold_fence)),
            )
            .unwrap()
            .unwrap();
        assert_eq!(cleared_cold.unread_count, 0);
        assert_eq!(cleared_cold.highlight_count, 0);
        assert!(!cleared_cold.is_marked_unread);
        assert_eq!(cleared_cold.fully_read_up_to_ts_ms, Some(5_000));

        // Finding #4: Explicit repeat `set_room_marked_unread(room, true)` when already `true`
        // STILL bumps `marked_unread_rev` (same `membership_gen`), invalidating an older fence.
        let repeat_uuid = Uuid::new_v4();
        let repeat_room_id = RoomId(repeat_uuid);
        let mut repeat_room = sample_room(repeat_uuid, RoomKind::Direct, false, 1_000, 0);
        repeat_room.is_marked_unread = true;
        store.upsert_room(&repeat_room).unwrap();
        let fence_before = store
            .room_marked_unread_fence(repeat_room_id)
            .unwrap()
            .unwrap();
        assert!(
            store
                .set_room_marked_unread(repeat_room_id, true)
                .unwrap()
                .is_none()
        );
        let fence_after = store
            .room_marked_unread_fence(repeat_room_id)
            .unwrap()
            .unwrap();
        assert_eq!(fence_after.0, fence_before.0);
        assert_eq!(fence_after.1, fence_before.1 + 1);
        assert!(
            store
                .set_room_marked_unread_fenced(repeat_room_id, false, fence_before)
                .unwrap()
                .is_none()
        );
        assert!(
            store
                .get_room(repeat_room_id)
                .unwrap()
                .unwrap()
                .is_marked_unread
        );
    }

    #[test]
    fn upgraded_db_scrubs_inflated_local_read_receipt_ts_and_rederives_marker_timestamps() {
        let dir = tempfile::tempdir().unwrap();
        let room_inflated_uuid = Uuid::new_v4();
        let room_inflated = RoomId(room_inflated_uuid);
        let ev_outbox = MessageId(Uuid::new_v4());
        let room_clean_uuid = Uuid::new_v4();
        let room_clean = RoomId(room_clean_uuid);
        let ev_verified = MessageId(Uuid::new_v4());

        {
            let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
            let mut inflated_summary =
                sample_room(room_inflated_uuid, RoomKind::Direct, false, 1_000, 0);
            inflated_summary.fully_read_event_id = Some(ev_outbox);
            inflated_summary.fully_read_up_to_ts_ms = Some(99_999_999);
            store.upsert_room(&inflated_summary).unwrap();

            let txn = Uuid::new_v4();
            let echo_id = MessageId(txn);
            let echo = TimelineItem {
                timestamp_ms: 99_999_999,
                ..sample_echo(room_inflated, echo_id, "fast clock")
            };
            let outbox = OutboxItem {
                txn_id: txn,
                room_id: room_inflated,
                local_echo_id: echo_id,
                state: OutboxState::Pending,
                attempts: 0,
                last_error: None,
                payload: OutboxPayload::Text {
                    body: MessageBody {
                        plain: "fast clock".into(),
                        html: None,
                        mentions: Mentions::default(),
                    },
                    reply_to: None,
                    thread_root: None,
                },
                created_at_ms: 99_999_999,
            };
            store
                .enqueue_outbox_with_echo(&outbox, &echo, false)
                .unwrap();
            let attempt = store.claim_outbox_item(txn).unwrap().unwrap();
            let confirmed = TimelineItem {
                timestamp_ms: 99_999_999,
                ..sample_sent(room_inflated, ev_outbox, "fast clock")
            };
            assert!(
                store
                    .complete_outbox_with_confirmed(txn, attempt, echo_id, &confirmed)
                    .unwrap()
            );

            // Second room has a verified server-observed fully_read marker (`ts = 2_000`).
            let mut clean_summary = sample_room(room_clean_uuid, RoomKind::Direct, false, 2_000, 0);
            clean_summary.fully_read_event_id = Some(ev_verified);
            clean_summary.fully_read_up_to_ts_ms = Some(2_000);
            store.upsert_room(&clean_summary).unwrap();
            store
                .upsert_message(&TimelineItem {
                    timestamp_ms: 2_000,
                    ..sample_sent(room_clean, ev_verified, "verified server msg")
                })
                .unwrap();

            // Simulate pre-migration DB with an inflated `local_read_receipt_ts_ms = 99_999_999`
            // and missing `migrated_local_read_receipt_ts_v1` sentinel.
            let conn = store.lock().unwrap();
            conn.execute(
                "UPDATE rooms SET local_read_receipt_ts_ms = 99999999 WHERE id = ?1",
                params![room_inflated_uuid.to_string()],
            )
            .unwrap();
            conn.execute(
                "DELETE FROM kv_meta WHERE key = 'migrated_local_read_receipt_ts_v1'",
                [],
            )
            .unwrap();
        }

        // Reopen triggers one-time `migrated_local_read_receipt_ts_v1` migration.
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        // Verified server-observed marker in the second room is preserved accurately.
        let migrated_clean = store.get_room(room_clean).unwrap().unwrap();
        assert_eq!(migrated_clean.fully_read_up_to_ts_ms, Some(2_000));

        let migrated_inflated = store.get_room(room_inflated).unwrap().unwrap();
        assert_eq!(
            migrated_inflated.fully_read_up_to_ts_ms, None,
            "inflated fully_read_up_to_ts_ms from unhydrated outbox row must be scrubbed"
        );
        assert!(
            store
                .list_dirty_targets(room_inflated)
                .unwrap()
                .contains(&ev_outbox),
            "scrubbed unverified fully_read_event_id must be queued in room_dirty_targets"
        );
        // Subsequent Sliding Sync at `ts = 3_000` with `unread_count = 2` MUST surface unread!
        store
            .sync_rooms(&[sample_room(
                room_inflated_uuid,
                RoomKind::Direct,
                false,
                3_000,
                2,
            )])
            .unwrap();
        assert_eq!(
            store.get_room(room_inflated).unwrap().unwrap().unread_count,
            2,
            "scrubbed local_read_receipt_ts_ms must allow Sliding Sync unread counts to surface"
        );
    }

    #[test]
    fn round11_if_rev_clears_originating_draft_across_thread_routing_and_abort_flag_blocks_commit()
    {
        let dir = tempfile::tempdir().unwrap();
        let store = std::sync::Arc::new(LocalStore::open(dir.path(), 1024 * 1024).unwrap());
        let room_uuid = Uuid::new_v4();
        let room_id = RoomId(room_uuid);
        let root_id = MessageId(Uuid::new_v4());
        let mut room = sample_room(room_uuid, RoomKind::Group, false, 2_000, 3);
        room.is_marked_unread = true;
        store.upsert_room(&room).unwrap();

        // Finding #4: Main composer holds a draft (`rev_main`), thread composer holds its own
        // draft (`rev_thread`). Sending a main-composer reply routed into `root_id` with
        // `OutboxDraftClear::IfRev(rev_main)` MUST clear main `drafts` and preserve `thread_drafts`!
        let (_, rev_main) = store
            .save_draft_with_rev(&Draft {
                room_id,
                text: "main composer caption replying to pinned thread msg".into(),
                reply_to_message_id: Some(root_id),
                thread_root_id: None,
                editing_message_id: None,
                updated_at_ms: 1_000,
            })
            .unwrap();
        let (_, _rev_thread) = store
            .save_thread_draft_with_rev(room_id, root_id, "separate thread draft")
            .unwrap();
        let txn = Uuid::new_v4();
        let mut echo = sample_echo(room_id, MessageId(txn), "caption");
        echo.thread_root_id = Some(root_id);
        let item = OutboxItem {
            txn_id: txn,
            room_id,
            local_echo_id: MessageId(txn),
            state: OutboxState::Pending,
            attempts: 0,
            last_error: None,
            payload: OutboxPayload::Text {
                body: MessageBody {
                    plain: "caption".into(),
                    html: None,
                    mentions: Mentions::default(),
                },
                reply_to: Some(root_id),
                thread_root: Some(root_id),
            },
            created_at_ms: 1_500,
        };
        let cleared_main = store
            .enqueue_outbox_with_echo_options(
                &item,
                &echo,
                OutboxDraftClear::IfRev(rev_main),
                None,
                None,
            )
            .unwrap();
        assert!(
            cleared_main,
            "IfRev(rev_main) must clear main drafts even when echo.thread_root_id is Some"
        );
        assert!(store.get_draft(room_id).unwrap().is_none());
        assert_eq!(
            store.get_thread_draft(room_id, root_id).unwrap().as_deref(),
            Some("separate thread draft"),
            "thread draft must remain untouched when main composer draft is consumed"
        );

        // Finding #2 (Round 13): A corrupt draft JSON in an UNRELATED room B MUST NOT roll back
        // a valid read receipt or manual unread update in room A!
        let fence = store.room_marked_unread_fence(room_id).unwrap().unwrap();
        let ev_id = MessageId(Uuid::new_v4());
        let bad_room_uuid = Uuid::new_v4();
        store
            .upsert_room(&sample_room(
                bad_room_uuid,
                RoomKind::Direct,
                false,
                1_000,
                0,
            ))
            .unwrap();
        {
            let conn = store.lock().unwrap();
            conn.execute(
                "INSERT INTO drafts (room_id, draft_json, updated_at_ms, draft_rev) VALUES (?1, ?2, 1000, 999)",
                params![bad_room_uuid.to_string(), "{corrupt-draft-json"],
            )
            .unwrap();
        }
        let committed = store
            .set_room_fully_read_fenced_with_timestamps(
                room_id,
                ev_id,
                Some(ev_id),
                &[(ev_id, 2_000)],
                Some(Some(fence)),
            )
            .unwrap()
            .unwrap();
        assert_eq!(committed.unread_count, 0);
        assert!(!committed.is_marked_unread);

        // Finding #1 (Round 14): Exact open-transaction reproduction — writer updates a room
        // inside an open SQLite transaction and pauses BEFORE calling `tx.commit()` (no statement
        // running). `retire_lock_free()` returns immediately without taking `store.lock()`, and
        // SQLite's own `commit_hook` atomically converts `tx.commit()` into `ROLLBACK`!
        let mut unread_room = sample_room(room_uuid, RoomKind::Group, false, 3_000, 5);
        unread_room.is_marked_unread = true;
        store.upsert_room(&unread_room).unwrap();
        {
            let mut conn = store.lock().unwrap();
            let tx = conn.transaction().unwrap();
            tx.execute(
                "UPDATE rooms SET unread_count = 0, is_marked_unread = 0 WHERE id = ?1",
                params![room_uuid.to_string()],
            )
            .unwrap();
            // No SQLite statement is currently running; `retire_lock_free()` fires while `conn`
            // mutex is held (strictly non-blocking!).
            store.retire_lock_free();
            let commit_err = tx.commit().map_err(sql_err);
            assert!(
                matches!(commit_err, Err(DomainError::Unavailable(_))),
                "SQLite commit_hook must convert COMMIT on retired store into Unavailable rollback, got {commit_err:?}"
            );
        }
        // Re-open DB (fresh connection) and verify SQLite rolled back the uncommitted UPDATE!
        let reopened = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let after = reopened.get_room(room_id).unwrap().unwrap();
        assert_eq!(after.unread_count, 5);
        assert!(after.is_marked_unread);

        // Finding #4 (Round 15 & Round 16): If SQLite rejects the `media_cache` index write AFTER
        // `put_cached_media` writes its unique blob file into `media_dir` (e.g. retirement commit
        // hook or DB error), `put_cached_media` MUST remove ONLY its own unique file (zero orphan
        // leak) AND MUST NEVER overwrite or delete a replacement session's valid cached file!
        let orphan_mxc = format!("mxc://alkem.io/{}", Uuid::new_v4());
        let orphan_prefix = media_cache_key(&orphan_mxc, MediaVariant::Original);
        let replacement_store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let replacement_path = replacement_store
            .put_cached_media(&orphan_mxc, MediaVariant::Original, b"replacement-session")
            .unwrap();
        assert!(replacement_path.exists());
        {
            let conn = reopened.lock().unwrap();
            conn.execute_batch(
                "CREATE TEMP TRIGGER fail_media_cache_insert
                 BEFORE INSERT ON media_cache
                 BEGIN
                     SELECT RAISE(ABORT, 'simulated retirement between write and index');
                 END;
                 CREATE TEMP TRIGGER fail_media_cache_update
                 BEFORE UPDATE ON media_cache
                 BEGIN
                     SELECT RAISE(ABORT, 'simulated retirement between write and index');
                 END;",
            )
            .unwrap();
        }
        let pub_err = reopened.put_cached_media(&orphan_mxc, MediaVariant::Original, b"stale-old");
        assert!(pub_err.is_err());
        assert_eq!(
            fs::read(&replacement_path).unwrap(),
            b"replacement-session",
            "failed/retired old writer must never overwrite or delete replacement session's cached file"
        );
        let matching_files: Vec<_> = fs::read_dir(&reopened.media_dir)
            .unwrap()
            .filter_map(|e| e.ok())
            .filter(|e| e.file_name().to_string_lossy().starts_with(&orphan_prefix))
            .collect();
        assert_eq!(
            matching_files.len(),
            1,
            "only the replacement session's indexed file may remain (no orphan from failed writer)"
        );

        // Round 17 Finding #5: Duplicate concurrent download for the same `(mxc, variant)` MUST
        // preserve the first already-indexed live path (never unlinking it out from under an
        // earlier caller like `forward_message` or media playback) and clean up its own duplicate.
        let dup_mxc = format!("mxc://alkem.io/{}", Uuid::new_v4());
        let dup_prefix = media_cache_key(&dup_mxc, MediaVariant::Original);
        let first_path = replacement_store
            .put_cached_media(&dup_mxc, MediaVariant::Original, b"immutable-payload")
            .unwrap();
        let second_path = replacement_store
            .put_cached_media(&dup_mxc, MediaVariant::Original, b"immutable-payload")
            .unwrap();
        assert_eq!(
            second_path, first_path,
            "duplicate put_cached_media must preserve and return the existing indexed path"
        );
        assert!(
            first_path.exists(),
            "first returned path must remain live after duplicate download"
        );
        let dup_files: Vec<_> = fs::read_dir(&replacement_store.media_dir)
            .unwrap()
            .filter_map(|e| e.ok())
            .filter(|e| e.file_name().to_string_lossy().starts_with(&dup_prefix))
            .collect();
        assert_eq!(
            dup_files.len(),
            1,
            "duplicate download must unlink its own redundant blob file"
        );

        // Round 18 Finding #4: Sliding Sync departures (`sync_rooms_fenced` deleting a departed
        // room) MUST bump `room_reset_epoch` so paused pre-departure snapshots are invalidated.
        let epoch_before_depart = replacement_store
            .room_reset_epoch_handle()
            .load(Ordering::SeqCst);
        let removed_count = replacement_store.sync_rooms(&[]).unwrap();
        assert!(removed_count >= 1);
        assert!(
            replacement_store
                .room_reset_epoch_handle()
                .load(Ordering::SeqCst)
                > epoch_before_depart,
            "Sliding Sync room departure must bump room_reset_epoch"
        );

        // Round 18 Finding #5 & Round 19 Finding #3: Even when BOTH `media_dir` AND SQLite
        // (`PRAGMA query_only = ON`, returning `SQLITE_READONLY` on any write/WAL commit) refuse
        // writes, a duplicate `put_cached_media` for an already-indexed intact file MUST still
        // succeed and return the existing readable path!
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let orig_mode = fs::metadata(&replacement_store.media_dir)
                .unwrap()
                .permissions()
                .mode();
            fs::set_permissions(
                &replacement_store.media_dir,
                fs::Permissions::from_mode(0o555),
            )
            .unwrap();
            {
                let conn = replacement_store.lock().unwrap();
                conn.execute_batch("PRAGMA query_only = ON;").unwrap();
            }
            let get_ro_res = replacement_store.get_cached_media(&dup_mxc, MediaVariant::Original);
            let dup_ro_res = replacement_store.put_cached_media(
                &dup_mxc,
                MediaVariant::Original,
                b"immutable-payload",
            );
            {
                let conn = replacement_store.lock().unwrap();
                conn.execute_batch("PRAGMA query_only = OFF;").unwrap();
            }
            fs::set_permissions(
                &replacement_store.media_dir,
                fs::Permissions::from_mode(orig_mode),
            )
            .unwrap();
            assert_eq!(
                get_ro_res.unwrap(),
                Some(first_path.clone()),
                "get_cached_media must still return an intact cached file when SQLite cannot write"
            );
            assert_eq!(
                dup_ro_res.unwrap(),
                first_path,
                "duplicate put_cached_media must reuse existing live file even when BOTH media_dir and SQLite reject writes"
            );
        }

        // Round 21 Finding #2: Two-connection eviction serialization — when connection B holds
        // `BEGIN IMMEDIATE`, evicts `mxc_evict`, commits, and unlinks the blob while connection A
        // calls `get_cached_media`, connection A's `BEGIN IMMEDIATE` serializes after B's commit
        // and MUST return `Ok(None)` (never returning a deleted path after a zero-row LRU update).
        {
            let mxc_evict = "mxc://alkem.io/round21-concurrent-evict";
            let evicted_path = replacement_store
                .put_cached_media(mxc_evict, MediaVariant::Original, b"evict-me")
                .unwrap();
            assert!(evicted_path.exists());
            let conn_a = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
            let conn_b = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
            let evict_key = media_cache_key(mxc_evict, MediaVariant::Original);
            let mut raw_b = conn_b.lock().unwrap();
            let tx_b = raw_b
                .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)
                .unwrap();
            let deleted = tx_b
                .execute(
                    "DELETE FROM media_cache WHERE cache_key = ?1",
                    params![evict_key],
                )
                .unwrap();
            assert_eq!(deleted, 1);

            let handle_a = std::thread::spawn(move || {
                conn_a.get_cached_media(mxc_evict, MediaVariant::Original)
            });
            // Let connection A start and queue behind B's `BEGIN IMMEDIATE` write lock.
            std::thread::sleep(std::time::Duration::from_millis(50));
            tx_b.commit().unwrap();
            drop(raw_b);
            fs::remove_file(&evicted_path).unwrap();

            let res_a = handle_a.join().unwrap().unwrap();
            assert_eq!(
                res_a, None,
                "get_cached_media serialized against concurrent eviction must return Ok(None), never the unlinked path"
            );
        }

        // External shared shutdown flag (`open_with_shutdown_flag`) atomically retires the store
        // BEFORE schema setup/migrations (Round 17 Finding #4) AND aborts uncommitted writes via
        // `commit_hook` without acquiring any store lock.
        let pre_retired_dir = tempfile::tempdir().unwrap();
        let pre_retired_sd = Arc::new(AtomicBool::new(true));
        let pre_retired_open = LocalStore::open_with_shutdown_flag(
            pre_retired_dir.path(),
            1024 * 1024,
            pre_retired_sd,
        );
        assert!(
            matches!(pre_retired_open, Err(DomainError::Unavailable(_))),
            "open_with_shutdown_flag must reject before schema setup when shutdown flag is already set"
        );
        assert!(
            !pre_retired_dir.path().join("amsg-local.sqlite3").exists(),
            "rejected open_with_shutdown_flag must not create or mutate SQLite database"
        );

        let shared_sd = Arc::new(AtomicBool::new(false));
        let ext_store =
            LocalStore::open_with_shutdown_flag(dir.path(), 1024 * 1024, shared_sd.clone())
                .unwrap();
        assert!(!ext_store.is_retired());
        shared_sd.store(true, Ordering::SeqCst);
        assert!(ext_store.is_retired());
        let draft_err = ext_store.save_draft_with_rev(&Draft {
            room_id,
            text: "post-shutdown".into(),
            reply_to_message_id: None,
            thread_root_id: None,
            editing_message_id: None,
            updated_at_ms: 9999,
        });
        assert!(
            matches!(draft_err, Err(DomainError::Unavailable(_))),
            "shared engine shutdown flag must atomically reject uncommitted SQLite writes, got {draft_err:?}"
        );
    }

    #[test]
    fn open_cached_media_survives_concurrent_lru_eviction_and_stages_cleanly() {
        let dir = tempfile::tempdir().unwrap();
        // Cache cap of 16 bytes: storing a 12-byte blob A then a 12-byte blob B evicts & unlinks A.
        let store = LocalStore::open(dir.path(), 16).unwrap();
        let mxc_a = "mxc://alkem.io/evict-source-a";
        let mxc_b = "mxc://alkem.io/evict-trigger-b";
        let payload_a = b"source-bytes"; // 12 bytes
        let payload_b = b"evict-trigg!"; // 12 bytes

        let path_a = store
            .put_cached_media(mxc_a, MediaVariant::Original, payload_a)
            .unwrap();
        assert!(path_a.exists());

        let mut handle_a = store
            .open_cached_media(mxc_a, MediaVariant::Original)
            .unwrap()
            .expect("cached blob A must open");

        // Concurrent download writes blob B, exceeding 16 bytes -> evicts & unlinks blob A on disk.
        let path_b = store
            .put_cached_media(mxc_b, MediaVariant::Original, payload_b)
            .unwrap();
        assert!(path_b.exists());
        assert!(
            !path_a.exists(),
            "blob A must be evicted and unlinked from media_cache before staging"
        );
        assert_eq!(
            store
                .get_cached_media(mxc_a, MediaVariant::Original)
                .unwrap(),
            None
        );

        // Staging from the open FD still succeeds and copies the exact bytes of A.
        let txn_id = Uuid::new_v4();
        let staged = store
            .stage_outbox_media_from_reader(txn_id, &mut handle_a)
            .unwrap();
        assert_eq!(fs::read(&staged).unwrap(), payload_a);

        // Staging directly from downloaded bytes also works independently of media_cache.
        let txn_bytes = Uuid::new_v4();
        let staged_bytes = store
            .stage_outbox_media_bytes(txn_bytes, payload_b)
            .unwrap();
        assert_eq!(fs::read(&staged_bytes).unwrap(), payload_b);
    }

    #[test]
    fn find_direct_room_by_peer_finds_active_and_archived_and_ignores_groups() {
        let dir = tempfile::tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let peer_active = ActorId(Uuid::new_v4());
        let peer_archived = ActorId(Uuid::new_v4());
        let peer_missing = ActorId(Uuid::new_v4());

        let mut archived_older = sample_room(Uuid::new_v4(), RoomKind::Direct, false, 10_000, 0);
        archived_older.is_archived = true;
        archived_older.direct_peer_id = Some(peer_active);

        let mut active_dm = sample_room(Uuid::new_v4(), RoomKind::Direct, false, 5_000, 0);
        active_dm.direct_peer_id = Some(peer_active);

        let mut only_archived = sample_room(Uuid::new_v4(), RoomKind::Direct, false, 8_000, 0);
        only_archived.is_archived = true;
        only_archived.direct_peer_id = Some(peer_archived);

        let mut group = sample_room(Uuid::new_v4(), RoomKind::Group, false, 20_000, 0);
        group.direct_peer_id = Some(peer_missing);

        store.upsert_room(&archived_older).unwrap();
        store.upsert_room(&active_dm).unwrap();
        store.upsert_room(&only_archived).unwrap();
        store.upsert_room(&group).unwrap();

        let found_active = store
            .find_direct_room_by_peer(peer_active)
            .unwrap()
            .unwrap();
        assert_eq!(found_active.id, active_dm.id);
        assert!(!found_active.is_archived);

        let found_archived = store
            .find_direct_room_by_peer(peer_archived)
            .unwrap()
            .unwrap();
        assert_eq!(found_archived.id, only_archived.id);
        assert!(found_archived.is_archived);

        assert!(
            store
                .find_direct_room_by_peer(peer_missing)
                .unwrap()
                .is_none()
        );

        // `set_room_archived_fenced` updates only when `(membership_gen, archive_rev)` still
        // matches, preventing delayed unarchive from mutating a leave/rejoin replacement row OR
        // overwriting a newer same-membership Archive action.
        let (_, (archived_gen, archived_rev)) = store
            .get_room_with_archive_fence(only_archived.id)
            .unwrap()
            .unwrap();
        assert!(
            store
                .set_room_archived_fenced(
                    only_archived.id,
                    false,
                    (archived_gen + 999, archived_rev)
                )
                .unwrap()
                .is_none()
        );
        assert!(
            store
                .set_room_archived_fenced(only_archived.id, false, (archived_gen, archived_rev + 1))
                .unwrap()
                .is_none()
        );
        assert!(
            store
                .get_room(only_archived.id)
                .unwrap()
                .unwrap()
                .is_archived
        );
        // Simulate a newer Archive action bumping `archive_rev` within the same membership_gen.
        store.set_room_archived(only_archived.id, true).unwrap();
        assert!(
            store
                .set_room_archived_fenced(only_archived.id, false, (archived_gen, archived_rev))
                .unwrap()
                .is_none(),
            "stale archive_rev must not overwrite a newer same-membership Archive"
        );
        let (_, fresh_fence) = store
            .get_room_with_archive_fence(only_archived.id)
            .unwrap()
            .unwrap();
        assert!(
            store
                .set_room_archived_fenced(only_archived.id, false, fresh_fence)
                .unwrap()
                .is_some()
        );
        assert!(
            !store
                .get_room(only_archived.id)
                .unwrap()
                .unwrap()
                .is_archived
        );
    }

    #[test]
    fn reaction_preview_senders_hydrate_you_first_peers_cap_and_redactions() {
        let dir = tempfile::tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let room_id = RoomId(Uuid::new_v4());
        let msg_id = MessageId(Uuid::new_v4());
        let me = ActorId(Uuid::new_v4());
        let maya = ActorId(Uuid::new_v4());
        let liam = ActorId(Uuid::new_v4());
        let noah = ActorId(Uuid::new_v4());
        let nameless = ActorId(Uuid::new_v4());

        let my_rxn = MessageId(Uuid::new_v4());
        let maya_rxn = MessageId(Uuid::new_v4());
        let liam_rxn = MessageId(Uuid::new_v4());
        let noah_rxn = MessageId(Uuid::new_v4());
        let nameless_rxn = MessageId(Uuid::new_v4());

        store
            .upsert_actor_profiles(&[
                ObservedActorProfile {
                    actor_id: me,
                    display_name: Some("Anton".into()),
                    avatar_mxc: None,
                },
                ObservedActorProfile {
                    actor_id: maya,
                    display_name: Some("Maya Lin".into()),
                    avatar_mxc: None,
                },
                ObservedActorProfile {
                    actor_id: liam,
                    display_name: Some("Liam Patel".into()),
                    avatar_mxc: None,
                },
                ObservedActorProfile {
                    actor_id: noah,
                    display_name: Some("Noah Kim".into()),
                    avatar_mxc: None,
                },
                ObservedActorProfile {
                    actor_id: nameless,
                    display_name: Some("   ".into()),
                    avatar_mxc: None,
                },
            ])
            .unwrap();

        store
            .upsert_room(&sample_room(room_id.0, RoomKind::Group, false, 1_000, 0))
            .unwrap();
        let mut msg = sample_sent(room_id, msg_id, "Hello!");
        msg.sender_id = maya;
        msg.reactions = vec![
            ReactionGroup {
                key: "👍".into(),
                count: 5,
                reacted_by_me: true,
                my_reaction_event_id: Some(my_rxn),
                preview_senders: Vec::new(),
            },
            ReactionGroup {
                key: "❤️".into(),
                count: 2,
                reacted_by_me: false,
                my_reaction_event_id: None,
                preview_senders: Vec::new(),
            },
        ];
        store.upsert_message(&msg).unwrap();
        store
            .record_my_reaction(room_id, msg_id, "👍", my_rxn)
            .unwrap();

        // Even before any peer sender rows exist, own reaction immediately previews as ["You"].
        let initial = store.get_message(room_id, msg_id).unwrap().unwrap();
        assert_eq!(initial.reactions[0].preview_senders, vec!["You"]);
        assert!(initial.reactions[1].preview_senders.is_empty());

        // Authoritative snapshot caches all senders, skips blank/nameless actors (never raw UUID),
        // puts "You" first without duplicating "Anton", and caps at 3 names.
        let heart_rxn = MessageId(Uuid::new_v4());
        let snapshot = vec![
            ("👍".into(), maya_rxn, maya, 100),
            ("👍".into(), nameless_rxn, nameless, 150),
            ("👍".into(), my_rxn, me, 200),
            ("👍".into(), liam_rxn, liam, 300),
            ("👍".into(), noah_rxn, noah, 400),
            ("❤️".into(), heart_rxn, liam, 250),
        ];
        let fence1 = store
            .snapshot_reaction_sender_fence(room_id, msg_id)
            .unwrap()
            .unwrap();
        assert!(
            store
                .set_reaction_senders_for_target_fenced(room_id, msg_id, &snapshot, fence1)
                .unwrap()
        );
        // Replaying with stale fence1 returns false; identical snapshot with fresh fence returns false.
        assert!(
            !store
                .set_reaction_senders_for_target_fenced(room_id, msg_id, &snapshot, fence1)
                .unwrap()
        );
        let fence2 = store
            .snapshot_reaction_sender_fence(room_id, msg_id)
            .unwrap()
            .unwrap();
        assert!(
            !store
                .set_reaction_senders_for_target_fenced(room_id, msg_id, &snapshot, fence2)
                .unwrap()
        );
        let hydrated = store.get_message(room_id, msg_id).unwrap().unwrap();
        assert_eq!(
            hydrated.reactions[0].preview_senders,
            vec!["You", "Maya Lin", "Liam Patel"]
        );
        assert_eq!(hydrated.reactions[1].preview_senders, vec!["Liam Patel"]);

        // Simulate a newer Sliding Sync reaction arriving while an older `/relations` lookup was
        // in flight: the older snapshot (`fence2`) MUST be rejected and NEVER erase the new sender!
        let live_rxn = MessageId(Uuid::new_v4());
        store
            .record_observed_reactions(&[ObservedReactionSender {
                room_id,
                target_event_id: msg_id,
                emoji_key: "❤️".into(),
                reaction_event_id: live_rxn,
                sender_id: noah,
                timestamp_ms: 500,
            }])
            .unwrap();
        assert!(
            !store
                .set_reaction_senders_for_target_fenced(room_id, msg_id, &snapshot, fence2)
                .unwrap(),
            "delayed /relations snapshot must not overwrite newer Sliding Sync reaction"
        );
        let after_live = store.get_message(room_id, msg_id).unwrap().unwrap();
        assert_eq!(
            after_live.reactions[1].preview_senders,
            vec!["Liam Patel", "Noah Kim"]
        );

        // Redacting Maya's reaction immediately drops her from preview_senders and lets Noah promote.
        store.record_reaction_redaction(room_id, maya_rxn).unwrap();
        // Even with a fresh fence, a delayed replay of the old snapshot must not resurrect redacted Maya.
        let fence3 = store
            .snapshot_reaction_sender_fence(room_id, msg_id)
            .unwrap()
            .unwrap();
        let _ = store
            .set_reaction_senders_for_target_fenced(room_id, msg_id, &snapshot, fence3)
            .unwrap();
        let after_redact = store.get_message(room_id, msg_id).unwrap().unwrap();
        assert_eq!(
            after_redact.reactions[0].preview_senders,
            vec!["You", "Liam Patel", "Noah Kim"]
        );

        // Departing & rejoining bumps `membership_gen`, rejecting any delayed snapshot from the
        // previous membership so departed/reset rooms are never repopulated.
        let pre_depart_fence = store
            .snapshot_reaction_sender_fence(room_id, msg_id)
            .unwrap()
            .unwrap();
        store.remove_room_locally(room_id).unwrap();
        assert!(
            !store
                .set_reaction_senders_for_target_fenced(
                    room_id,
                    msg_id,
                    &snapshot,
                    pre_depart_fence
                )
                .unwrap(),
            "delayed /relations snapshot must not repopulate a departed room"
        );
        store
            .upsert_room(&sample_room(room_id.0, RoomKind::Group, false, 2_000, 0))
            .unwrap();
        assert!(
            !store
                .set_reaction_senders_for_target_fenced(
                    room_id,
                    msg_id,
                    &snapshot,
                    pre_depart_fence
                )
                .unwrap(),
            "delayed /relations snapshot from previous membership_gen must be rejected after rejoin"
        );
    }

    #[test]
    fn chat_folders_filter_summaries_pending_fence_tombstones_presence_and_sender_rev_monotonic() {
        let dir = tempfile::tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();

        let peer_a = ActorId(Uuid::new_v4());
        let dm_id = Uuid::new_v4();
        let group_id = Uuid::new_v4();
        let space_room_id = Uuid::new_v4();

        let mut dm = sample_room(dm_id, RoomKind::Direct, false, 3_000, 2);
        dm.direct_peer_id = Some(peer_a);
        dm.typing_actors = vec![peer_a];
        dm.highlight_count = 1;

        let mut group = sample_room(group_id, RoomKind::Group, false, 2_000, 4);
        group.is_muted = true;

        let space_room = sample_room(space_room_id, RoomKind::Updates, false, 1_000, 1);

        store.upsert_room(&dm).unwrap();
        store.upsert_room(&group).unwrap();
        store.upsert_room(&space_room).unwrap();

        // Presence + typing_names hydration
        store
            .upsert_actor_profiles(&[ObservedActorProfile {
                actor_id: peer_a,
                display_name: Some("Maya Lin".into()),
                avatar_mxc: None,
            }])
            .unwrap();
        store.upsert_actor_kind(peer_a, "user").unwrap();
        store
            .upsert_actor_presence(&[(peer_a, PresenceState::Online)])
            .unwrap();

        let all_chats = store.list_conversations(&ChatFilter::All, false).unwrap();
        assert_eq!(all_chats.len(), 2, "Updates room excluded from default All");
        let hydrated_dm = all_chats.iter().find(|r| r.id == RoomId(dm_id)).unwrap();
        assert_eq!(hydrated_dm.peer_presence, Some(PresenceState::Online));
        assert_eq!(hydrated_dm.typing_names, vec!["Maya Lin".to_string()]);

        // Badge summary excludes muted group and non-conversation Updates room.
        assert_eq!(
            store.badge_summary().unwrap(),
            BadgeSummary {
                unread_chats: 1,
                unread_messages: 2,
                mentions: 1,
            }
        );

        // Create custom folder including DM, muted Group, AND Space Updates room!
        let folder_id = ChatFolderId("clients".into());
        let folder = store
            .create_chat_folder(
                folder_id.clone(),
                "Clients".into(),
                Some("💼".into()),
                &[RoomId(dm_id), RoomId(group_id), RoomId(space_room_id)],
            )
            .unwrap();
        assert_eq!(folder.title.as_deref(), Some("Clients"));

        // Pending 'add' survives a Sliding Sync tick that has not yet echoed the tag back!
        store
            .sync_rooms(&[dm.clone(), group.clone(), space_room.clone()])
            .unwrap();
        let in_clients = store
            .list_conversations(
                &ChatFilter::Folder {
                    id: folder_id.clone(),
                },
                false,
            )
            .unwrap();
        assert_eq!(
            in_clients.len(),
            3,
            "pending 'add' must survive sync_rooms AND Space room must be included in custom folder"
        );

        // Folder summaries compute unmuted vs muted counts accurately.
        let summaries = store.list_chat_folders().unwrap();
        let clients_summary = summaries
            .iter()
            .find(|s| s.folder.id == folder_id)
            .expect("Clients folder summary");
        assert_eq!(clients_summary.chat_count, 3);
        assert_eq!(clients_summary.unread_chat_count, 2); // dm + space_room
        assert_eq!(clients_summary.muted_unread_chat_count, 1); // muted group
        assert_eq!(clients_summary.mention_count, 1);

        // Pending 'remove' prevents sync_rooms with stale tag from resurrecting membership.
        let prev = store
            .begin_chat_folder_membership(&folder_id, RoomId(dm_id), false)
            .unwrap();
        assert!(prev);
        let mut dm_with_stale_tag = dm.clone();
        dm_with_stale_tag.folder_ids = vec![folder_id.clone()];
        store
            .sync_rooms(&[dm_with_stale_tag.clone(), group.clone(), space_room.clone()])
            .unwrap();
        let after_pending_remove = store
            .list_conversations(
                &ChatFilter::Folder {
                    id: folder_id.clone(),
                },
                false,
            )
            .unwrap();
        assert!(!after_pending_remove.iter().any(|r| r.id == RoomId(dm_id)));

        // Deleting a folder tombstones it so stale server room tags NEVER resurrect it.
        let removed_members = store.delete_chat_folder(&folder_id).unwrap();
        assert!(!removed_members.is_empty());
        store
            .sync_rooms(&[dm_with_stale_tag, group.clone(), space_room.clone()])
            .unwrap();
        let summaries_after_delete = store.list_chat_folders().unwrap();
        assert!(
            !summaries_after_delete
                .iter()
                .any(|s| s.folder.id == folder_id)
        );

        // Sender rev monotonicity across clear_room_sync_state (zero ABA reset to 0).
        let msg_id = MessageId(Uuid::new_v4());
        store
            .record_observed_reactions(&[ObservedReactionSender {
                room_id: RoomId(dm_id),
                reaction_event_id: MessageId(Uuid::new_v4()),
                target_event_id: msg_id,
                emoji_key: "👍".into(),
                sender_id: peer_a,
                timestamp_ms: 100,
            }])
            .unwrap();
        let fence_before = store
            .snapshot_reaction_sender_fence(RoomId(dm_id), msg_id)
            .unwrap()
            .unwrap();
        store.clear_room_sync_state(RoomId(dm_id)).unwrap();
        let fence_after = store
            .snapshot_reaction_sender_fence(RoomId(dm_id), msg_id)
            .unwrap()
            .unwrap();
        assert!(
            fence_after.1 > fence_before.1,
            "clear_room_sync_state must monotonically bump sender_rev instead of resetting to 0"
        );
    }

    #[test]
    fn app_preferences_roundtrip_and_synced_room_ids() {
        let dir = tempfile::tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();

        let defaults = store.get_app_preferences().unwrap();
        assert_eq!(defaults, AppPreferences::default());
        assert!(!defaults.experimental_spaces_enabled);

        let mut custom = defaults;
        custom.show_message_preview = false;
        custom.show_archived_chats = true;
        custom.badge_mode = alkemio_domain::AppBadgeMode::UnreadChats;
        custom.sound = alkemio_domain::NotificationSound::Bell;
        custom.send_read_receipts = false;
        custom.experimental_spaces_enabled = true;
        let saved = store.set_app_preferences(&custom).unwrap();
        assert_eq!(saved, custom);
        assert_eq!(store.get_app_preferences().unwrap(), custom);

        let room_a = Uuid::new_v4();
        store
            .upsert_room(&sample_room(room_a, RoomKind::Direct, false, 1_000, 0))
            .unwrap();
        let synced = store.synced_room_ids().unwrap();
        assert!(synced.contains(&RoomId(room_a)));
        assert_eq!(synced.len(), 1);
    }

    #[test]
    fn wal_read_connection_does_not_block_behind_active_write_transaction() {
        let dir = tempfile::tempdir().unwrap();
        let store = Arc::new(LocalStore::open(dir.path(), 1024 * 1024).unwrap());
        let room_id = RoomId(Uuid::new_v4());
        store
            .upsert_room(&sample_room(room_id.0, RoomKind::Direct, false, 1_000, 1))
            .unwrap();
        let msg = sample_sent(room_id, MessageId(Uuid::new_v4()), "hello wal");
        store.upsert_message(&msg).unwrap();

        let (tx_started_tx, tx_started_rx) = std::sync::mpsc::channel();
        let (release_tx, release_rx) = std::sync::mpsc::channel();
        let writer_store = store.clone();
        let writer = std::thread::spawn(move || {
            let mut conn = writer_store.lock().unwrap();
            let tx = conn.transaction().unwrap();
            tx.execute(
                "INSERT OR REPLACE INTO kv_meta (key, value) VALUES ('wal_test_lock', '1')",
                [],
            )
            .unwrap();
            tx_started_tx.send(()).unwrap();
            // Hold the write mutex + SQLite write transaction open until the reader finishes.
            release_rx.recv().unwrap();
            tx.commit().unwrap();
        });

        tx_started_rx.recv().unwrap();
        let start = std::time::Instant::now();
        let rooms = store.list_conversations(&ChatFilter::All, false).unwrap();
        let timeline = store.list_timeline(room_id, None, 50).unwrap();
        let elapsed = start.elapsed();

        release_tx.send(()).unwrap();
        writer.join().unwrap();

        assert_eq!(rooms.len(), 1);
        assert_eq!(timeline.len(), 1);
        assert!(
            elapsed < std::time::Duration::from_millis(250),
            "WAL reader must never block behind active writer mutex/tx (took {elapsed:?})"
        );
    }

    #[test]
    fn top_reaction_emojis_orders_by_frequency_and_fills_defaults() {
        let dir = tempfile::tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();

        // Cold start returns defaults without duplicates.
        assert_eq!(
            store.top_reaction_emojis(6).unwrap(),
            vec!["👍", "❤️", "😂", "🎉", "👀", "🔥"]
        );

        // Existing `room_my_reactions` seeds frequency before explicit usage rows exist.
        let room = RoomId(Uuid::new_v4());
        store
            .record_my_reaction(
                room,
                MessageId(Uuid::new_v4()),
                "🚀",
                MessageId(Uuid::new_v4()),
            )
            .unwrap();
        store
            .record_my_reaction(
                room,
                MessageId(Uuid::new_v4()),
                "🚀",
                MessageId(Uuid::new_v4()),
            )
            .unwrap();
        let seeded = store.top_reaction_emojis(3).unwrap();
        assert_eq!(seeded, vec!["🚀", "👍", "❤️"]);

        // Explicit usage increments rank highest-frequency emojis first.
        store.record_emoji_reaction_use("🙌").unwrap();
        store.record_emoji_reaction_use("🙌").unwrap();
        store.record_emoji_reaction_use("🙌").unwrap();
        store.record_emoji_reaction_use("🔥").unwrap();
        store.record_emoji_reaction_use("🔥").unwrap();
        let top = store.top_reaction_emojis(6).unwrap();
        assert_eq!(top, vec!["🙌", "🔥", "👍", "❤️", "😂", "🎉"]);
    }

    #[test]
    fn room_shared_content_counts_and_paged_listing_cover_media_files_and_links() {
        let dir = tempfile::tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let room_id = RoomId(Uuid::new_v4());
        let alice = ActorId(Uuid::new_v4());
        store
            .upsert_actor_profiles(&[ObservedActorProfile {
                actor_id: alice,
                display_name: Some("Alice".into()),
                avatar_mxc: None,
            }])
            .unwrap();

        let mut img = sample_sent(room_id, MessageId(Uuid::new_v4()), "");
        img.sender_id = alice;
        img.timestamp_ms = 1_000;
        img.content = MessageContent::Image {
            caption: None,
            media: alkemio_domain::MediaAttachment {
                mxc_uri: "mxc://alkem.io/img1".into(),
                mime_type: Some("image/png".into()),
                filename: Some("diagram.png".into()),
                size_bytes: Some(2048),
                width: Some(800),
                height: Some(600),
                duration_ms: None,
                thumbnail_mxc_uri: None,
            },
        };
        store.upsert_message(&img).unwrap();

        let mut file = sample_sent(room_id, MessageId(Uuid::new_v4()), "");
        file.sender_id = alice;
        file.timestamp_ms = 2_000;
        file.content = MessageContent::File {
            caption: None,
            media: alkemio_domain::MediaAttachment {
                mxc_uri: "mxc://alkem.io/doc1".into(),
                mime_type: Some("application/pdf".into()),
                filename: Some("roadmap.pdf".into()),
                size_bytes: Some(9000),
                width: None,
                height: None,
                duration_ms: None,
                thumbnail_mxc_uri: None,
            },
        };
        store.upsert_message(&file).unwrap();

        let mut link_msg = sample_sent(
            room_id,
            MessageId(Uuid::new_v4()),
            "Check https://alkem.io/hub/climate for details",
        );
        link_msg.sender_id = alice;
        link_msg.timestamp_ms = 3_000;
        store.upsert_message(&link_msg).unwrap();

        let counts = store.room_shared_content_counts(room_id).unwrap();
        assert_eq!(counts.media_count, 1);
        assert_eq!(counts.files_count, 1);
        assert_eq!(counts.links_count, 1);

        let media = store
            .list_room_shared_content(room_id, SharedContentKind::Media, None, 20)
            .unwrap();
        assert_eq!(media.len(), 1);
        assert_eq!(media[0].sender_name.as_deref(), Some("Alice"));
        assert_eq!(media[0].filename.as_deref(), Some("diagram.png"));

        let files = store
            .list_room_shared_content(room_id, SharedContentKind::Files, None, 20)
            .unwrap();
        assert_eq!(files.len(), 1);
        assert_eq!(files[0].filename.as_deref(), Some("roadmap.pdf"));

        let links = store
            .list_room_shared_content(room_id, SharedContentKind::Links, None, 20)
            .unwrap();
        assert_eq!(links.len(), 1);
        assert_eq!(
            links[0].url.as_deref(),
            Some("https://alkem.io/hub/climate")
        );
        assert_eq!(links[0].url_domain.as_deref(), Some("alkem.io"));

        // `before_ts_ms` pagination respects strict `<` bound.
        let older_media = store
            .list_room_shared_content(room_id, SharedContentKind::Media, Some(1_000), 20)
            .unwrap();
        assert!(older_media.is_empty());

        // Boundary-safe pagination: a message with 3 links at ts=5_000 plus an older link at
        // ts=4_000 MUST NOT drop links 2 & 3 when `limit = 2`!
        let mut older_link = sample_sent(
            room_id,
            MessageId(Uuid::new_v4()),
            "Older https://alkem.io/older",
        );
        older_link.timestamp_ms = 4_000;
        store.upsert_message(&older_link).unwrap();

        let mut multi_link = sample_sent(
            room_id,
            MessageId(Uuid::new_v4()),
            "Multi https://alkem.io/one https://alkem.io/two https://alkem.io/three",
        );
        multi_link.timestamp_ms = 5_000;
        store.upsert_message(&multi_link).unwrap();

        let page1 = store
            .list_room_shared_content(room_id, SharedContentKind::Links, None, 2)
            .unwrap();
        assert_eq!(
            page1.len(),
            3,
            "must finish all 3 links at boundary ts=5000"
        );
        let page2 = store
            .list_room_shared_content(
                room_id,
                SharedContentKind::Links,
                Some(page1.last().unwrap().timestamp_ms),
                2,
            )
            .unwrap();
        assert_eq!(page2.len(), 2, "must return ts=4000 and ts=3000 links");
        assert_eq!(page2[0].url.as_deref(), Some("https://alkem.io/older"));
        assert_eq!(
            page2[1].url.as_deref(),
            Some("https://alkem.io/hub/climate")
        );
    }

    #[test]
    fn peer_read_receipts_resolve_per_actor_group_readers_and_clean_on_reset() {
        let dir = tempfile::tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let room_id = RoomId(Uuid::new_v4());
        let me = ActorId(Uuid::new_v4());
        let alice = ActorId(Uuid::new_v4());
        let bob = ActorId(Uuid::new_v4());
        let carol = ActorId(Uuid::new_v4());

        store
            .upsert_room(&sample_room(room_id.0, RoomKind::Group, false, 1_000, 0))
            .unwrap();

        store
            .upsert_actor_profiles(&[
                ObservedActorProfile {
                    actor_id: alice,
                    display_name: Some("Alice Chen".into()),
                    avatar_mxc: Some("mxc://alkem.io/alice".into()),
                },
                ObservedActorProfile {
                    actor_id: bob,
                    display_name: Some("Bob Patel".into()),
                    avatar_mxc: None,
                },
                ObservedActorProfile {
                    actor_id: carol,
                    display_name: Some("Carol Diaz".into()),
                    avatar_mxc: None,
                },
            ])
            .unwrap();

        let msg1 = MessageId(Uuid::new_v4());
        let msg2 = MessageId(Uuid::new_v4());
        let msg3 = MessageId(Uuid::new_v4());

        let mut item1 = sample_sent(room_id, msg1, "First message");
        item1.sender_id = me;
        item1.timestamp_ms = 1_000;
        let mut item2 = sample_sent(room_id, msg2, "Second message");
        item2.sender_id = me;
        item2.timestamp_ms = 2_000;
        store.upsert_message(&item1).unwrap();
        store.upsert_message(&item2).unwrap();

        let (summary, changed) = store
            .record_peer_reads(
                room_id,
                &[
                    ObservedPeerRead {
                        actor_id: alice,
                        event_id: msg2,
                        read_at_ms: Some(2_500),
                    },
                    ObservedPeerRead {
                        actor_id: bob,
                        event_id: msg1,
                        read_at_ms: Some(1_500),
                    },
                    ObservedPeerRead {
                        actor_id: carol,
                        event_id: msg3,
                        read_at_ms: Some(3_500),
                    },
                    ObservedPeerRead {
                        actor_id: me,
                        event_id: msg2,
                        read_at_ms: Some(2_600),
                    },
                ],
            )
            .unwrap();
        assert!(changed);
        assert_eq!(summary.unwrap().peer_read_up_to_ts_ms, Some(2_000));

        let readers_msg1 = store.list_message_readers(room_id, msg1).unwrap();
        assert_eq!(readers_msg1.len(), 2);
        assert_eq!(readers_msg1[0].actor_id, alice);
        assert_eq!(readers_msg1[0].display_name.as_deref(), Some("Alice Chen"));
        assert_eq!(readers_msg1[0].read_at_ms, Some(2_500));
        assert_eq!(readers_msg1[1].actor_id, bob);
        assert_eq!(readers_msg1[1].read_at_ms, Some(1_500));

        let readers_msg2 = store.list_message_readers(room_id, msg2).unwrap();
        assert_eq!(readers_msg2.len(), 1);
        assert_eq!(readers_msg2[0].actor_id, alice);

        let mut item3 = sample_sent(room_id, msg3, "Third message");
        item3.sender_id = me;
        item3.timestamp_ms = 3_000;
        store.upsert_messages_batch(&[item3]).unwrap();

        let readers_msg2_after = store.list_message_readers(room_id, msg2).unwrap();
        assert_eq!(readers_msg2_after.len(), 2);
        assert_eq!(readers_msg2_after[0].actor_id, carol);
        assert_eq!(readers_msg2_after[0].read_at_ms, Some(3_500));
        assert_eq!(readers_msg2_after[1].actor_id, alice);

        let (_, regressed) = store
            .record_peer_reads(
                room_id,
                &[ObservedPeerRead {
                    actor_id: alice,
                    event_id: msg1,
                    read_at_ms: Some(1_100),
                }],
            )
            .unwrap();
        assert!(!regressed);
        let readers_msg2_still = store.list_message_readers(room_id, msg2).unwrap();
        assert_eq!(readers_msg2_still.len(), 2);
        assert_eq!(readers_msg2_still[1].actor_id, alice);
        assert_eq!(readers_msg2_still[1].read_at_ms, Some(2_500));

        store
            .reset_room_conversation_cache(room_id, Some(4_000))
            .unwrap();
        assert!(
            store
                .list_message_readers(room_id, msg2)
                .unwrap()
                .is_empty()
        );

        // Partial Quote & Reply hydration collapses matching leading blockquote into `quoted_excerpt`.
        let orig_id = MessageId(Uuid::new_v4());
        let mut orig = sample_sent(
            room_id,
            orig_id,
            "A Space on Alkemio is a virtual environment. Together, exchanging ideas, and driving collective progress.",
        );
        orig.sender_id = alice;
        orig.timestamp_ms = 5_000;
        let reply_id = MessageId(Uuid::new_v4());
        let mut reply = sample_sent(
            room_id,
            reply_id,
            "> Together, exchanging ideas, and driving collective progress.\n\ntest!",
        );
        reply.sender_id = me;
        reply.timestamp_ms = 5_100;
        reply.reply_to = Some(alkemio_domain::ReplyPreview {
            target_message_id: orig_id,
            sender_id: me,
            sender_name: None,
            snippet: String::new(),
            quoted_excerpt: None,
        });
        store.upsert_message(&orig).unwrap();
        store.upsert_message(&reply).unwrap();

        let loaded_reply = store.get_message(room_id, reply_id).unwrap().unwrap();
        let preview = loaded_reply.reply_to.as_ref().unwrap();
        assert_eq!(preview.sender_name.as_deref(), Some("Alice Chen"));
        assert_eq!(
            preview.quoted_excerpt.as_deref(),
            Some("Together, exchanging ideas, and driving collective progress.")
        );
        assert_eq!(
            preview.snippet,
            "Together, exchanging ideas, and driving collective progress."
        );
    }

    #[test]
    fn cross_device_fully_read_advance_clears_local_marked_unread_without_clearing_static_manual_mark()
     {
        let dir = tempfile::tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1_000_000).unwrap();
        let room_id = RoomId(Uuid::new_v4());
        let m1 = MessageId(Uuid::new_v4());
        let m2 = MessageId(Uuid::new_v4());
        let m3 = MessageId(Uuid::new_v4());

        let mut base = sample_room(room_id.0, RoomKind::Direct, false, 1_000, 0);
        base.last_message_id = Some(m1);
        base.last_message_ts_ms = Some(1_000);
        base.fully_read_event_id = Some(m1);
        base.fully_read_up_to_ts_ms = Some(1_000);
        base.unread_count = 0;
        store.sync_rooms(&[base.clone()]).unwrap();
        let mut item1 = sample_sent(room_id, m1, "first");
        item1.timestamp_ms = 1_000;
        store.upsert_message(&item1).unwrap();

        // Manual "Mark as Unread" on an already-read room must survive repeated sync ticks
        // when `m.fully_read` does NOT advance.
        store.set_room_marked_unread(room_id, true).unwrap();
        store.sync_rooms(&[base.clone()]).unwrap();
        let after_static = store
            .list_conversations(&ChatFilter::All, false)
            .unwrap()
            .into_iter()
            .find(|r| r.id == room_id)
            .unwrap();
        assert!(
            after_static.is_marked_unread,
            "manual mark-unread must persist when m.fully_read has not advanced"
        );

        // When another device reads a newer message `m2` (cached locally), advancing
        // `m.fully_read` to cover `last_message_ts_ms` with `unread_count == 0` auto-clears
        // the stale local `is_marked_unread` flag.
        let mut item2 = sample_sent(room_id, m2, "second");
        item2.timestamp_ms = 2_000;
        store.upsert_message(&item2).unwrap();
        let mut read_m2 = base.clone();
        read_m2.last_message_id = Some(m2);
        read_m2.last_message_ts_ms = Some(2_000);
        read_m2.fully_read_event_id = Some(m2);
        read_m2.fully_read_up_to_ts_ms = None;
        read_m2.unread_count = 0;
        store.sync_rooms(&[read_m2]).unwrap();
        let after_advance = store
            .list_conversations(&ChatFilter::All, false)
            .unwrap()
            .into_iter()
            .find(|r| r.id == room_id)
            .unwrap();
        assert!(
            !after_advance.is_marked_unread,
            "cross-device m.fully_read advance covering latest message must clear local is_marked_unread"
        );

        // Same auto-clear works via deferred `resolve_pending_receipts` when `m3` hydrates later.
        store.set_room_marked_unread(room_id, true).unwrap();
        let mut read_m3_uncached = base.clone();
        read_m3_uncached.last_message_id = Some(m3);
        read_m3_uncached.last_message_ts_ms = Some(3_000);
        read_m3_uncached.fully_read_event_id = Some(m3);
        read_m3_uncached.fully_read_up_to_ts_ms = None;
        read_m3_uncached.unread_count = 0;
        store.sync_rooms(&[read_m3_uncached]).unwrap();
        let mut item3 = sample_sent(room_id, m3, "third");
        item3.timestamp_ms = 3_000;
        store.upsert_messages_batch(&[item3]).unwrap();
        let after_deferred = store
            .list_conversations(&ChatFilter::All, false)
            .unwrap()
            .into_iter()
            .find(|r| r.id == room_id)
            .unwrap();
        assert_eq!(after_deferred.fully_read_event_id, Some(m3));
        assert!(
            !after_deferred.is_marked_unread,
            "deferred cross-device m.fully_read resolution must clear local is_marked_unread"
        );
    }

    #[test]
    fn apply_muted_rooms_from_push_rules_reconciles_all_rooms_and_badge_summary() {
        let dir = tempfile::tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let room_a = RoomId(Uuid::new_v4());
        let room_b = RoomId(Uuid::new_v4());

        let summary_a = sample_room(room_a.0, RoomKind::Direct, false, 1_000, 3);
        let summary_b = sample_room(room_b.0, RoomKind::Group, false, 2_000, 2);
        store.sync_rooms(&[summary_a, summary_b]).unwrap();
        assert_eq!(store.badge_summary().unwrap().unread_messages, 5);

        // Remote mute of room_a updates SQLite & excludes room_a from badge_summary.
        assert!(
            store
                .apply_muted_rooms_from_push_rules(&HashSet::from([room_a]))
                .unwrap()
        );
        assert!(
            !store
                .apply_muted_rooms_from_push_rules(&HashSet::from([room_a]))
                .unwrap()
        );
        let rooms = store.list_conversations(&ChatFilter::All, false).unwrap();
        assert!(rooms.iter().find(|r| r.id == room_a).unwrap().is_muted);
        assert!(!rooms.iter().find(|r| r.id == room_b).unwrap().is_muted);
        assert_eq!(store.badge_summary().unwrap().unread_messages, 2);

        // Remote unmute of all rooms (empty set) clears is_muted & restores badge_summary.
        assert!(
            store
                .apply_muted_rooms_from_push_rules(&HashSet::new())
                .unwrap()
        );
        let rooms_after = store.list_conversations(&ChatFilter::All, false).unwrap();
        assert!(!rooms_after.iter().any(|r| r.is_muted));
        assert_eq!(store.badge_summary().unwrap().unread_messages, 5);
    }

    #[test]
    fn apply_marked_unread_from_sync_updates_rooms_and_badge_summary() {
        let dir = tempfile::tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let room_a = RoomId(Uuid::new_v4());
        let room_b = RoomId(Uuid::new_v4());

        store
            .sync_rooms(&[
                sample_room(room_a.0, RoomKind::Direct, false, 1_000, 0),
                sample_room(room_b.0, RoomKind::Group, false, 2_000, 0),
            ])
            .unwrap();
        assert_eq!(store.badge_summary().unwrap().unread_chats, 0);

        let mut updates = HashMap::new();
        updates.insert(room_a, true);
        assert!(store.apply_marked_unread_from_sync(&updates).unwrap());
        assert!(!store.apply_marked_unread_from_sync(&updates).unwrap());
        assert!(store.is_room_marked_unread(room_a).unwrap());
        assert!(!store.is_room_marked_unread(room_b).unwrap());
        assert_eq!(store.badge_summary().unwrap().unread_chats, 1);

        updates.insert(room_a, false);
        assert!(store.apply_marked_unread_from_sync(&updates).unwrap());
        assert!(!store.is_room_marked_unread(room_a).unwrap());
        assert_eq!(store.badge_summary().unwrap().unread_chats, 0);
    }

    #[test]
    fn reconcile_initial_actor_presence_clears_stale_online_and_tracks_changes() {
        let dir = tempfile::tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let stale_peer = ActorId(Uuid::new_v4());
        let peer_a = ActorId(Uuid::new_v4());
        let peer_b = ActorId(Uuid::new_v4());

        assert!(
            store
                .upsert_actor_presence(&[(stale_peer, PresenceState::Online)])
                .unwrap()
        );
        // Repeating the identical presence reports no change.
        assert!(
            !store
                .upsert_actor_presence(&[(stale_peer, PresenceState::Online)])
                .unwrap()
        );

        // Initial MSC4559 snapshot omits `stale_peer` (now offline) and reports `peer_a` online,
        // `peer_b` unavailable.
        assert!(
            store
                .reconcile_initial_actor_presence(&[
                    (peer_a, PresenceState::Online),
                    (peer_b, PresenceState::Unavailable),
                ])
                .unwrap()
        );
        let fetched = store
            .get_actor_presence(&[stale_peer, peer_a, peer_b])
            .unwrap();
        assert_eq!(fetched.get(&stale_peer), Some(&PresenceState::Offline));
        assert_eq!(fetched.get(&peer_a), Some(&PresenceState::Online));
        assert_eq!(fetched.get(&peer_b), Some(&PresenceState::Unavailable));
        // Unresolved actors (`actor_kind IS NULL`) are excluded from `list_all_actor_presence`
        // so cold start never flashes premature offline dots on AI virtual contributors.
        assert!(store.list_all_actor_presence().unwrap().is_empty());

        // Once actor kinds are persisted, known humans appear (including Offline) while
        // virtual contributors and agents are excluded even if `actor_presence` has Online.
        let vc_actor = ActorId(Uuid::new_v4());
        let human_offline = ActorId(Uuid::new_v4());
        store
            .upsert_actor_presence(&[(vc_actor, PresenceState::Online)])
            .unwrap();
        let mut kinds = HashMap::new();
        kinds.insert(stale_peer, "user".to_string());
        kinds.insert(peer_a, "user".to_string());
        kinds.insert(peer_b, "organization".to_string());
        kinds.insert(human_offline, "user".to_string());
        kinds.insert(vc_actor, "virtual_contributor".to_string());
        assert!(store.upsert_actor_kinds(&kinds).unwrap());
        assert!(!store.upsert_actor_kinds(&kinds).unwrap());

        let visible = store.list_all_actor_presence().unwrap();
        assert_eq!(visible.get(&stale_peer), Some(&PresenceState::Offline));
        assert_eq!(visible.get(&peer_a), Some(&PresenceState::Online));
        assert_eq!(visible.get(&peer_b), Some(&PresenceState::Unavailable));
        assert_eq!(visible.get(&human_offline), Some(&PresenceState::Offline));
        assert!(!visible.contains_key(&vc_actor));

        // Timeline hydration sets `sender_is_virtual_contributor` from `actor_profiles.actor_kind`.
        let group_id = RoomId(Uuid::new_v4());
        let mut vc_msg = sample_sent(group_id, MessageId(Uuid::new_v4()), "AI answer");
        vc_msg.sender_id = vc_actor;
        let mut human_msg = sample_sent(group_id, MessageId(Uuid::new_v4()), "Human hi");
        human_msg.sender_id = peer_a;
        let mut items = vec![vc_msg, human_msg];
        store.hydrate_timeline_items(&mut items).unwrap();
        assert!(items[0].sender_is_virtual_contributor);
        assert!(!items[1].sender_is_virtual_contributor);

        // DM hydration: unknown -> None, VC -> None (even when Online), human -> Some(state).
        let dm_unknown = RoomId(Uuid::new_v4());
        let dm_vc = RoomId(Uuid::new_v4());
        let dm_human = RoomId(Uuid::new_v4());
        let unknown_peer = ActorId(Uuid::new_v4());
        let mk_dm = |id: RoomId, peer: ActorId| {
            let mut r = sample_room(id.0, RoomKind::Direct, false, 1_000, 0);
            r.direct_peer_id = Some(peer);
            r.peer_presence = Some(PresenceState::Online);
            r
        };
        store
            .sync_rooms(&[
                mk_dm(dm_unknown, unknown_peer),
                mk_dm(dm_vc, vc_actor),
                mk_dm(dm_human, peer_a),
            ])
            .unwrap();
        let listed = store.list_conversations(&ChatFilter::All, false).unwrap();
        let by_id: HashMap<RoomId, RoomSummary> = listed.into_iter().map(|r| (r.id, r)).collect();
        assert_eq!(by_id[&dm_unknown].peer_presence, None);
        assert!(!by_id[&dm_unknown].is_virtual_contributor);
        assert_eq!(by_id[&dm_vc].peer_presence, None);
        assert!(by_id[&dm_vc].is_virtual_contributor);
        assert_eq!(by_id[&dm_human].peer_presence, Some(PresenceState::Online));
        assert!(!by_id[&dm_human].is_virtual_contributor);
    }

    #[test]
    fn room_preview_never_regresses_on_cross_device_read_or_inflated_sdk_timestamp() {
        let dir = tempfile::tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let room_id = RoomId(Uuid::new_v4());
        let m1_id = MessageId(Uuid::new_v4());
        let m2_id = MessageId(Uuid::new_v4());

        // Seed M1 (ts = 1000) and M2 (ts = 2000) as server-observed sent messages.
        let mut m1 = sample_sent(room_id, m1_id, "Older message M1");
        m1.timestamp_ms = 1_000;
        let mut m2 = sample_sent(room_id, m2_id, "Newest message M2");
        m2.timestamp_ms = 2_000;

        // 1. Initial room has M1 preview, then an unrelated SDK activity bump (reaction /
        //    cross-device m.fully_read / recency_stamp) inflates `last_message_ts_ms` to 2500.
        let mut initial = sample_room(room_id.0, RoomKind::Direct, false, 1_000, 1);
        initial.last_message_id = Some(m1_id);
        initial.last_message_preview = Some("Older message M1".into());
        store.sync_rooms(&[initial]).unwrap();
        store.upsert_messages_batch(&[m1.clone()]).unwrap();

        let mut inflated_tick = sample_room(room_id.0, RoomKind::Direct, false, 2_500, 0);
        inflated_tick.last_message_id = None;
        inflated_tick.last_message_preview = None;
        inflated_tick.fully_read_event_id = Some(m2_id);
        store.sync_rooms(&[inflated_tick]).unwrap();
        let after_inflate = store.get_room(room_id).unwrap().unwrap();
        assert_eq!(after_inflate.last_message_id, Some(m1_id));
        assert_eq!(after_inflate.last_message_ts_ms, Some(2_500));

        // 2. Reconciling M2 (ts = 2000 < inflated 2500) MUST still adopt M2 because M2 > M1 (1000)!
        let snapshot = store.snapshot_dirty_room(room_id).unwrap().unwrap();
        let outcome = store
            .complete_room_reconcile_with_edit_work(
                RoomReconcileCommit {
                    room_id,
                    items: &[m1.clone(), m2.clone()],
                    event_timestamps: &[],
                    missing_events: &[],
                    rechecked_fully_read: FullyReadRecheckOutcome::NotRequested,
                    relation_links: &[],
                    redacted_reactions: &[],
                    newest_event_id: Some(m2_id),
                    expected_fence: Some((snapshot.membership_gen, snapshot.dirty_rev)),
                    max_event_write_seq: Some(snapshot.event_write_seq),
                    cleared_targets: &snapshot.dirty_targets,
                },
                &[],
                &HashMap::new(),
                &[],
                &HashMap::new(),
                Some(snapshot.history_read_ticket),
            )
            .unwrap();
        assert!(matches!(
            outcome,
            ReconcileCommitOutcome::Committed {
                summary_updated: true
            }
        ));
        let after_reconcile = store.get_room(room_id).unwrap().unwrap();
        assert_eq!(after_reconcile.last_message_id, Some(m2_id));
        assert_eq!(
            after_reconcile.last_message_preview.as_deref(),
            Some("Newest message M2")
        );

        // 3. Cross-device Mac read (`m.fully_read` projection) re-emits stale Sliding Sync
        //    in-memory preview M1 (own ts = 1000) paired with `sdk_ts_ms = 3000`.
        //    `try_sync_rooms_fenced` MUST compare M1's own ts (1000) vs M2's own ts (2000)
        //    and NEVER regress the chat list preview back to M1!
        let mut stale_projection = sample_room(room_id.0, RoomKind::Direct, false, 3_000, 0);
        stale_projection.last_message_id = Some(m1_id);
        stale_projection.last_message_preview = Some("Older message M1".into());
        stale_projection.fully_read_event_id = Some(m2_id);
        store.sync_rooms(&[stale_projection]).unwrap();
        let after_stale = store.get_room(room_id).unwrap().unwrap();
        assert_eq!(after_stale.last_message_id, Some(m2_id));
        assert_eq!(
            after_stale.last_message_preview.as_deref(),
            Some("Newest message M2")
        );

        // 4. Foreground history fetch (`upsert_messages_batch_fenced`) discovering M3 (ts = 2800,
        //    still below inflated `last_message_ts_ms = 3000`) MUST heal the preview to M3 and
        //    flag `preview_cleared = true` so `RoomsUpdated` is emitted!
        let m3_id = MessageId(Uuid::new_v4());
        let mut m3 = sample_sent(room_id, m3_id, "History fetched M3");
        m3.timestamp_ms = 2_800;
        let fence = store.snapshot_room_read_fence(room_id).unwrap();
        let hist_outcome = store
            .upsert_messages_batch_fenced(
                room_id,
                fence,
                &[m3],
                &HashMap::new(),
                &HashMap::new(),
                &HashSet::new(),
                &[],
            )
            .unwrap();
        assert!(hist_outcome.preview_cleared);
        let after_hist = store.get_room(room_id).unwrap().unwrap();
        assert_eq!(after_hist.last_message_id, Some(m3_id));
        assert_eq!(
            after_hist.last_message_preview.as_deref(),
            Some("History fetched M3")
        );

        // 5. Fresh Sliding Sync tick carrying M4 (ts = 2900, below inflated 3000) MUST still
        //    beat M3 (own ts = 2800) immediately!
        let m4_id = MessageId(Uuid::new_v4());
        let mut fresh_sync = sample_room(room_id.0, RoomKind::Direct, false, 2_900, 0);
        fresh_sync.last_message_id = Some(m4_id);
        fresh_sync.last_message_preview = Some("Fresh sync M4".into());
        store.sync_rooms(&[fresh_sync]).unwrap();
        let after_fresh = store.get_room(room_id).unwrap().unwrap();
        assert_eq!(after_fresh.last_message_id, Some(m4_id));
        assert_eq!(
            after_fresh.last_message_preview.as_deref(),
            Some("Fresh sync M4")
        );

        // 6. Concurrent Sliding Sync race: while reconcile was in flight (captured_rev),
        //    a newer uncached event M5 (ts = 4000) bumped `dirty_rev` and `last_message_id`.
        //    Committing the older reconcile page (M3 at ts = 2800) MUST NOT regress M5!
        let m5_id = MessageId(Uuid::new_v4());
        store.mark_rooms_dirty(&[room_id]).unwrap();
        let stale_snap = store.snapshot_dirty_room(room_id).unwrap().unwrap();
        let mut concurrent_m5 = sample_room(room_id.0, RoomKind::Direct, false, 4_000, 1);
        concurrent_m5.last_message_id = Some(m5_id);
        concurrent_m5.last_message_preview = Some("In-flight M5".into());
        store.sync_rooms(&[concurrent_m5]).unwrap();
        store.mark_rooms_dirty(&[room_id]).unwrap();
        store
            .complete_room_reconcile_with_edit_work(
                RoomReconcileCommit {
                    room_id,
                    items: &[m1, m2],
                    event_timestamps: &[],
                    missing_events: &[],
                    rechecked_fully_read: FullyReadRecheckOutcome::NotRequested,
                    relation_links: &[],
                    redacted_reactions: &[],
                    newest_event_id: Some(m2_id),
                    expected_fence: Some((stale_snap.membership_gen, stale_snap.dirty_rev)),
                    max_event_write_seq: Some(stale_snap.event_write_seq),
                    cleared_targets: &stale_snap.dirty_targets,
                },
                &[],
                &HashMap::new(),
                &[],
                &HashMap::new(),
                Some(stale_snap.history_read_ticket),
            )
            .unwrap();
        let after_race = store.get_room(room_id).unwrap().unwrap();
        assert_eq!(after_race.last_message_id, Some(m5_id));
        assert_eq!(
            after_race.last_message_preview.as_deref(),
            Some("In-flight M5")
        );

        // 7. Thread reply fetched via `upsert_messages_batch_fenced` becoming newest message
        //    updates the room preview cleanly.
        let reply_id = MessageId(Uuid::new_v4());
        let mut thread_reply = sample_sent(room_id, reply_id, "Latest thread reply");
        thread_reply.timestamp_ms = 5_000;
        thread_reply.thread_root_id = Some(m2_id);
        let fence2 = store.snapshot_room_read_fence(room_id).unwrap();
        let reply_outcome = store
            .upsert_messages_batch_fenced(
                room_id,
                fence2,
                &[thread_reply],
                &HashMap::new(),
                &HashMap::new(),
                &HashSet::new(),
                &[],
            )
            .unwrap();
        assert!(reply_outcome.preview_cleared);
        let after_reply = store.get_room(room_id).unwrap().unwrap();
        assert_eq!(after_reply.last_message_id, Some(reply_id));
        assert_eq!(
            after_reply.last_message_preview.as_deref(),
            Some("Latest thread reply")
        );
    }
}
