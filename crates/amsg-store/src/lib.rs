use std::collections::HashSet;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};

use amsg_domain::{
    ActorId, BreadcrumbItem, ChatFilter, ContainerKind, DomainError, DomainResult, Draft,
    HierarchyNode, HierarchyScope, MediaAttachment, MediaVariant, MessageContent, MessageId,
    OutboxItem, OutboxPayload, OutboxState, ReplyPreview, RoomId, RoomKind, RoomSummary, SendState,
    TimelineItem,
};
use rusqlite::{Connection, OptionalExtension, params};
use sha2::{Digest, Sha256};
use uuid::Uuid;

const SCHEMA_SQL: &str = r#"
PRAGMA journal_mode = WAL;
PRAGMA synchronous = NORMAL;
PRAGMA foreign_keys = ON;

CREATE TABLE IF NOT EXISTS rooms (
    id TEXT PRIMARY KEY,
    kind TEXT NOT NULL,
    is_pinned INTEGER NOT NULL DEFAULT 0,
    is_muted INTEGER NOT NULL DEFAULT 0,
    is_archived INTEGER NOT NULL DEFAULT 0,
    unread_count INTEGER NOT NULL DEFAULT 0,
    last_message_ts_ms INTEGER,
    summary_json TEXT NOT NULL,
    updated_at_ms INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_rooms_sort
    ON rooms (is_archived, is_pinned DESC, COALESCE(last_message_ts_ms, 0) DESC);

CREATE TABLE IF NOT EXISTS messages (
    id TEXT PRIMARY KEY,
    room_id TEXT NOT NULL,
    thread_root_id TEXT,
    timestamp_ms INTEGER NOT NULL,
    send_state TEXT NOT NULL,
    item_json TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_messages_room_ts
    ON messages (room_id, timestamp_ms DESC);

CREATE INDEX IF NOT EXISTS idx_messages_thread_ts
    ON messages (room_id, thread_root_id, timestamp_ms ASC)
    WHERE thread_root_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS drafts (
    room_id TEXT PRIMARY KEY,
    draft_json TEXT NOT NULL,
    updated_at_ms INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS outbox (
    txn_id TEXT PRIMARY KEY,
    room_id TEXT NOT NULL,
    local_echo_id TEXT NOT NULL,
    state TEXT NOT NULL,
    attempts INTEGER NOT NULL DEFAULT 0,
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
    last_synced_event_id TEXT
);

CREATE TABLE IF NOT EXISTS room_dirty_targets (
    room_id TEXT NOT NULL,
    event_id TEXT NOT NULL,
    PRIMARY KEY (room_id, event_id)
);

CREATE TABLE IF NOT EXISTS room_relation_targets (
    room_id TEXT NOT NULL,
    relation_event_id TEXT NOT NULL,
    target_event_id TEXT NOT NULL,
    PRIMARY KEY (room_id, relation_event_id)
);
"#;

/// TDLib-inspired account-scoped SQLite state & LRU media cache for `amsg-core`.
/// Enables instant (<16ms) paint of chat lists, timelines, threads, drafts,
/// multi-level Space/Forum scopes, and crash-safe optimistic send queues.
pub struct LocalStore {
    conn: Mutex<Connection>,
    account_dir: PathBuf,
    db_path: PathBuf,
    media_dir: PathBuf,
    media_max_bytes: u64,
}

impl LocalStore {
    pub fn open(account_dir: &Path, media_max_bytes: u64) -> DomainResult<Self> {
        fs::create_dir_all(account_dir)
            .map_err(|e| DomainError::Storage(format!("create account_dir: {e}")))?;
        let media_dir = account_dir.join("media-cache");
        fs::create_dir_all(&media_dir)
            .map_err(|e| DomainError::Storage(format!("create media_dir: {e}")))?;

        let db_path = account_dir.join("amsg-local.sqlite3");
        let conn = Connection::open(&db_path)
            .map_err(|e| DomainError::Storage(format!("open sqlite: {e}")))?;
        conn.execute_batch(SCHEMA_SQL)
            .map_err(|e| DomainError::Storage(format!("init sqlite schema: {e}")))?;

        Ok(Self {
            conn: Mutex::new(conn),
            account_dir: account_dir.to_path_buf(),
            db_path,
            media_dir,
            media_max_bytes,
        })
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

    /// Copies attachment bytes into `<account_dir>/outbox-media/<txn_id>` so pending uploads
    /// remain readable even if the original picker/legacy file is removed.
    pub fn stage_outbox_media(&self, txn_id: Uuid, source_path: &str) -> DomainResult<String> {
        let dir = self.account_dir.join("outbox-media");
        fs::create_dir_all(&dir)
            .map_err(|e| DomainError::Storage(format!("create outbox media dir: {e}")))?;
        let dest = dir.join(txn_id.to_string());
        if !is_same_file(Path::new(source_path), &dest) {
            fs::copy(source_path, &dest).map_err(|e| {
                DomainError::Storage(format!("stage media attachment {source_path}: {e}"))
            })?;
        }
        Ok(dest.to_string_lossy().into_owned())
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
            "UPDATE outbox SET state = 'pending' WHERE state = 'sending'",
            [],
        )
        .map_err(sql_err)
    }

    /// Ownership- and deployment-provenance-safe automatic migration from an older
    /// `<legacy_dir>/amsg-local.sqlite3` layout into `self` for `(owner_actor_id, expected_deployment_key)`.
    /// - Exact deployment provenance (`kv_meta.owner_deployment_key == expected_deployment_key`)
    ///   is REQUIRED before ANY draft or outbox row is imported automatically. Cloned deployments
    ///   sharing a Matrix `server_name` on different URLs, or pre-deployment-key legacy DBs, are
    ///   never auto-imported (use `import_legacy_dir_explicit` for explicit operator recovery).
    /// - Pending unuploaded media attachments are staged into destination `<account_dir>/outbox-media/<txn_id>`
    ///   before consuming their source row; rows whose files are missing are preserved and reported.
    /// - Outbox items with a local echo are migrated iff `echo.sender_id == owner_actor_id`.
    /// - Authorless rows (drafts and pre-echo legacy media outbox items without a local echo)
    ///   are migrated ONLY when `kv_meta.owner_actor_id` explicitly records `owner_actor_id`.
    /// - Source rows are deleted ONLY after verifying the destination store holds the exact
    ///   matching `txn_id` + `payload_json` (or exact matching `Draft`).
    pub fn migrate_legacy_root_if_owned(
        &self,
        root_data_dir: &Path,
        owner_actor_id: ActorId,
        expected_deployment_key: &str,
    ) -> DomainResult<usize> {
        self.migrate_legacy_dir_inner(root_data_dir, owner_actor_id, expected_deployment_key, true)
    }

    /// Explicit operator-triggered import of drafts and outbox items belonging to `owner_actor_id`
    /// from a pre-deployment-key legacy directory (`<data_dir>` or `<data_dir>/accounts/<actor>`).
    ///
    /// Allows a legacy DB whose `kv_meta.owner_deployment_key` is absent (or matches
    /// `expected_deployment_key`), and **refuses** any DB explicitly bound to a DIFFERENT
    /// deployment key. Pending media attachments are staged into the destination account before
    /// deleting legacy rows.
    pub fn import_legacy_dir_explicit(
        &self,
        legacy_dir: &Path,
        owner_actor_id: ActorId,
        expected_deployment_key: &str,
    ) -> DomainResult<usize> {
        self.migrate_legacy_dir_inner(legacy_dir, owner_actor_id, expected_deployment_key, false)
    }

    fn migrate_legacy_dir_inner(
        &self,
        root_data_dir: &Path,
        owner_actor_id: ActorId,
        expected_deployment_key: &str,
        require_deployment_key: bool,
    ) -> DomainResult<usize> {
        let legacy_path = root_data_dir.join("amsg-local.sqlite3");
        if !legacy_path.exists() {
            return Ok(0);
        }
        // Never treat our own destination database as a legacy source (catches symlinks & hard links).
        if is_same_file(&legacy_path, &self.db_path) {
            return Ok(0);
        }

        let mut legacy = Connection::open(&legacy_path)
            .map_err(|e| DomainError::Storage(format!("open legacy sqlite: {e}")))?;

        let has_outbox: bool = legacy
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='outbox')",
                [],
                |r| r.get(0),
            )
            .map_err(sql_err)?;
        if !has_outbox {
            return Ok(0);
        }

        // Check explicit owner & deployment provenance in `kv_meta`.
        let has_kv_meta: bool = legacy
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='kv_meta')",
                [],
                |r| r.get(0),
            )
            .map_err(sql_err)?;
        let explicit_owner: Option<ActorId> = if has_kv_meta {
            legacy
                .query_row(
                    "SELECT value FROM kv_meta WHERE key = 'owner_actor_id'",
                    [],
                    |r| r.get::<_, String>(0),
                )
                .optional()
                .map_err(sql_err)?
                .and_then(|raw| Uuid::parse_str(&raw).ok())
                .map(ActorId)
        } else {
            None
        };
        let explicit_deployment: Option<String> = if has_kv_meta {
            legacy
                .query_row(
                    "SELECT value FROM kv_meta WHERE key = 'owner_deployment_key'",
                    [],
                    |r| r.get::<_, String>(0),
                )
                .optional()
                .map_err(sql_err)?
        } else {
            None
        };
        match (require_deployment_key, explicit_deployment.as_deref()) {
            (true, Some(bound)) if bound == expected_deployment_key => {}
            (true, _) => return Ok(0),
            (false, None) => {}
            (false, Some(bound)) if bound == expected_deployment_key => {}
            (false, Some(_)) => {
                return Err(DomainError::InvalidConfig(
                    "legacy store is bound to a different deployment; refusing cross-deployment import"
                        .into(),
                ));
            }
        }
        let explicitly_owned = explicit_owner == Some(owner_actor_id);

        // 1. Collect outbox items (LEFT JOIN messages so pre-echo legacy media queues are visible).
        let mut owned_outbox: Vec<(OutboxItem, TimelineItem, bool)> = Vec::new();
        {
            let mut stmt = legacy
                .prepare(
                    r#"
                    SELECT o.txn_id, o.room_id, o.local_echo_id, o.state, o.attempts, o.last_error, o.payload_json, o.created_at_ms, m.item_json
                    FROM outbox o
                    LEFT JOIN messages m ON m.id = o.local_echo_id
                    "#,
                )
                .map_err(sql_err)?;

            let rows = stmt
                .query_map([], |row| {
                    let outbox_res = decode_outbox_row(row)?;
                    let item_json: Option<String> = row.get(8)?;
                    Ok((outbox_res, item_json))
                })
                .map_err(sql_err)?;

            for row in rows {
                let (outbox_res, item_json) = row.map_err(sql_err)?;
                let mut item = outbox_res?;
                if item.state == OutboxState::Sending {
                    item.state = OutboxState::Pending;
                }
                match item_json {
                    Some(raw) => {
                        let echo: TimelineItem = serde_json::from_str(&raw).map_err(ser_err)?;
                        if echo.sender_id == owner_actor_id {
                            owned_outbox.push((item, echo, true));
                        }
                    }
                    None if explicitly_owned => {
                        let echo = synthesize_legacy_echo(&item, owner_actor_id);
                        owned_outbox.push((item, echo, false));
                    }
                    None => {
                        // Authorless legacy row without independent owner record: preserve untouched.
                    }
                }
            }
        }

        // 2. Drafts carry no author column; migrate ONLY when `kv_meta.owner_actor_id`
        //    independently proves ownership.
        let mut owned_drafts: Vec<Draft> = Vec::new();
        if explicitly_owned {
            let mut draft_stmt = legacy
                .prepare("SELECT draft_json FROM drafts")
                .map_err(sql_err)?;
            for row in draft_stmt
                .query_map([], |r| r.get::<_, String>(0))
                .map_err(sql_err)?
            {
                let raw = row.map_err(sql_err)?;
                let draft: Draft = serde_json::from_str(&raw).map_err(ser_err)?;
                owned_drafts.push(draft);
            }
        }

        // 3. Copy to destination, staging any unuploaded media attachments into destination
        //    `<account_dir>/outbox-media/<txn_id>` and verifying exact matching row equality
        //    BEFORE deleting anything from the legacy DB. Missing media files and conflicting
        //    drafts preserve their legacy source rows untouched.
        let mut confirmed_outbox: Vec<(OutboxItem, bool)> = Vec::new();
        let mut missing_media_errors: Vec<String> = Vec::new();
        for (orig_item, orig_echo, had_legacy_echo) in &owned_outbox {
            let mut item = orig_item.clone();
            let mut echo = orig_echo.clone();
            let mut media_lock: Option<fs::File> = None;
            let mut staged_copy: Option<String> = None;

            if let OutboxPayload::Media {
                ref mut local_path,
                uploaded_mxc: None,
                ..
            } = item.payload
            {
                media_lock = Some(self.lock_outbox_media()?);
                let dest_path = self
                    .account_dir
                    .join("outbox-media")
                    .join(item.txn_id.to_string());
                let staged = if dest_path.is_file() {
                    dest_path.to_string_lossy().into_owned()
                } else {
                    match self.stage_outbox_media(item.txn_id, local_path) {
                        Ok(p) => {
                            staged_copy = Some(p.clone());
                            p
                        }
                        Err(err) => {
                            missing_media_errors.push(format!("txn {}: {err}", item.txn_id));
                            continue;
                        }
                    }
                };
                *local_path = staged.clone();
                rewrite_echo_local_media_uri(&mut echo, &staged);
            }

            let expected_payload = serde_json::to_string(&item.payload).map_err(ser_err)?;
            if !self.has_matching_outbox_row(item.txn_id, &expected_payload)?
                && let Err(err) = self.enqueue_outbox_with_echo(&item, &echo, false)
            {
                if let Some(ref staged) = staged_copy {
                    self.remove_staged_outbox_media(staged);
                }
                return Err(err);
            }
            if self.has_matching_outbox_row(item.txn_id, &expected_payload)? {
                confirmed_outbox.push((item, *had_legacy_echo));
            }
            drop(media_lock);
        }

        let mut confirmed_drafts: Vec<Draft> = Vec::new();
        for draft in &owned_drafts {
            match self.get_draft(draft.room_id)? {
                None => {
                    self.save_draft(draft)?;
                    if self.get_draft(draft.room_id)?.as_ref() == Some(draft) {
                        confirmed_drafts.push(draft.clone());
                    }
                }
                Some(ref existing) if existing == draft => {
                    confirmed_drafts.push(draft.clone());
                }
                Some(_) => {
                    // Destination already holds a different draft; preserve source untouched.
                }
            }
        }

        let migrated = confirmed_outbox.len() + confirmed_drafts.len();
        if migrated > 0 {
            let tx = legacy.transaction().map_err(sql_err)?;
            for (item, had_legacy_echo) in &confirmed_outbox {
                tx.execute(
                    "DELETE FROM outbox WHERE txn_id = ?1",
                    params![item.txn_id.to_string()],
                )
                .map_err(sql_err)?;
                if *had_legacy_echo {
                    tx.execute(
                        "DELETE FROM messages WHERE id = ?1",
                        params![item.local_echo_id.0.to_string()],
                    )
                    .map_err(sql_err)?;
                }
            }
            for draft in &confirmed_drafts {
                tx.execute(
                    "DELETE FROM drafts WHERE room_id = ?1",
                    params![draft.room_id.0.to_string()],
                )
                .map_err(sql_err)?;
            }
            tx.commit().map_err(sql_err)?;
        }

        if !missing_media_errors.is_empty() {
            return Err(DomainError::Storage(format!(
                "migrated {migrated} record(s), but {} legacy media outbox item(s) could not be staged and were preserved in legacy store: {}",
                missing_media_errors.len(),
                missing_media_errors.join("; ")
            )));
        }

        Ok(migrated)
    }

    pub fn set_owner_metadata(&self, owner: ActorId, deployment_key: &str) -> DomainResult<()> {
        let conn = self.lock()?;
        conn.execute(
            "INSERT INTO kv_meta (key, value) VALUES ('owner_actor_id', ?1) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            params![owner.0.to_string()],
        )
        .map_err(sql_err)?;
        conn.execute(
            "INSERT INTO kv_meta (key, value) VALUES ('owner_deployment_key', ?1) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            params![deployment_key],
        )
        .map_err(sql_err)?;
        Ok(())
    }

    fn has_matching_outbox_row(
        &self,
        txn_id: Uuid,
        expected_payload_json: &str,
    ) -> DomainResult<bool> {
        let conn = self.lock()?;
        let found: Option<String> = conn
            .query_row(
                "SELECT payload_json FROM outbox WHERE txn_id = ?1",
                params![txn_id.to_string()],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?;
        Ok(found.as_deref() == Some(expected_payload_json))
    }

    // ---- Rooms ----

    /// Atomically upserts all currently joined rooms and removes any cached room rows
    /// that are no longer joined (reconciling leaves, kicks, and bans).
    pub fn sync_rooms(&self, joined_rooms: &[RoomSummary]) -> DomainResult<usize> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;

        let joined_ids: HashSet<String> = joined_rooms.iter().map(|r| r.id.0.to_string()).collect();

        let existing_ids: Vec<String> = {
            let mut stmt = tx.prepare("SELECT id FROM rooms").map_err(sql_err)?;
            stmt.query_map([], |r| r.get::<_, String>(0))
                .map_err(sql_err)?
                .collect::<Result<Vec<_>, _>>()
                .map_err(sql_err)?
        };

        let mut removed = 0usize;
        for id in existing_ids {
            if !joined_ids.contains(&id) {
                tx.execute("DELETE FROM rooms WHERE id = ?1", params![id])
                    .map_err(sql_err)?;
                tx.execute(
                    "DELETE FROM room_sync_state WHERE room_id = ?1",
                    params![id],
                )
                .map_err(sql_err)?;
                tx.execute(
                    "DELETE FROM room_dirty_targets WHERE room_id = ?1",
                    params![id],
                )
                .map_err(sql_err)?;
                tx.execute(
                    "DELETE FROM room_relation_targets WHERE room_id = ?1",
                    params![id],
                )
                .map_err(sql_err)?;
                removed += 1;
            }
        }

        let now = now_ms();
        for room in joined_rooms {
            let json = serde_json::to_string(room).map_err(ser_err)?;
            tx.execute(
                r#"
                INSERT INTO rooms (id, kind, is_pinned, is_muted, is_archived, unread_count, last_message_ts_ms, summary_json, updated_at_ms)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)
                ON CONFLICT(id) DO UPDATE SET
                    kind = excluded.kind,
                    is_pinned = excluded.is_pinned,
                    is_muted = excluded.is_muted,
                    is_archived = excluded.is_archived,
                    unread_count = excluded.unread_count,
                    last_message_ts_ms = excluded.last_message_ts_ms,
                    summary_json = excluded.summary_json,
                    updated_at_ms = excluded.updated_at_ms
                "#,
                params![
                    room.id.0.to_string(),
                    room_kind_key(room.kind),
                    room.is_pinned as i64,
                    room.is_muted as i64,
                    room.is_archived as i64,
                    room.unread_count as i64,
                    room.last_message_ts_ms,
                    json,
                    now,
                ],
            )
            .map_err(sql_err)?;
        }

        tx.commit().map_err(sql_err)?;
        Ok(removed)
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
                INSERT INTO room_sync_state (room_id, needs_reconcile)
                VALUES (?1, 1)
                ON CONFLICT(room_id) DO UPDATE SET needs_reconcile = 1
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
            tx.execute(
                "INSERT OR IGNORE INTO room_dirty_targets (room_id, event_id) VALUES (?1, ?2)",
                params![rid.0.to_string(), eid.0.to_string()],
            )
            .map_err(sql_err)?;
            tx.execute(
                r#"
                INSERT INTO room_sync_state (room_id, needs_reconcile)
                VALUES (?1, 1)
                ON CONFLICT(room_id) DO UPDATE SET needs_reconcile = 1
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
        tx.execute(
            "DELETE FROM room_sync_state WHERE room_id = ?1",
            params![room_id.0.to_string()],
        )
        .map_err(sql_err)?;
        tx.execute(
            "DELETE FROM room_dirty_targets WHERE room_id = ?1",
            params![room_id.0.to_string()],
        )
        .map_err(sql_err)?;
        tx.execute(
            "DELETE FROM room_relation_targets WHERE room_id = ?1",
            params![room_id.0.to_string()],
        )
        .map_err(sql_err)?;
        tx.commit().map_err(sql_err)?;
        Ok(())
    }

    /// Persists `(room_id, relation_event_id -> target_event_id)` mappings observed prior to
    /// redaction so redacting a reaction whose `/event/{id}` returns `content: {}` still
    /// resolves and refreshes the parent message.
    pub fn record_relation_targets(
        &self,
        mappings: &[(RoomId, MessageId, MessageId)],
    ) -> DomainResult<()> {
        if mappings.is_empty() {
            return Ok(());
        }
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        for (room_id, rel_id, target_id) in mappings {
            tx.execute(
                r#"
                INSERT INTO room_relation_targets (room_id, relation_event_id, target_event_id)
                VALUES (?1, ?2, ?3)
                ON CONFLICT(room_id, relation_event_id) DO UPDATE SET
                    target_event_id = excluded.target_event_id
                "#,
                params![
                    room_id.0.to_string(),
                    rel_id.0.to_string(),
                    target_id.0.to_string(),
                ],
            )
            .map_err(sql_err)?;
        }
        tx.commit().map_err(sql_err)?;
        Ok(())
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

    pub fn list_dirty_rooms(&self) -> DomainResult<Vec<RoomId>> {
        let conn = self.lock()?;
        let mut stmt = conn
            .prepare("SELECT room_id FROM room_sync_state WHERE needs_reconcile = 1")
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
    /// updates `last_synced_event_id`, clears reconciled target markers, and clears `needs_reconcile`.
    pub fn complete_room_reconcile(
        &self,
        room_id: RoomId,
        items: &[TimelineItem],
        newest_event_id: Option<MessageId>,
        cleared_targets: &[MessageId],
    ) -> DomainResult<()> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        for item in items {
            upsert_message_on(&tx, item)?;
        }
        for target_id in cleared_targets {
            tx.execute(
                "DELETE FROM room_dirty_targets WHERE room_id = ?1 AND event_id = ?2",
                params![room_id.0.to_string(), target_id.0.to_string()],
            )
            .map_err(sql_err)?;
        }
        tx.execute(
            r#"
            INSERT INTO room_sync_state (room_id, needs_reconcile, last_synced_event_id)
            VALUES (?1, 0, ?2)
            ON CONFLICT(room_id) DO UPDATE SET
                needs_reconcile = 0,
                last_synced_event_id = COALESCE(excluded.last_synced_event_id, room_sync_state.last_synced_event_id)
            "#,
            params![
                room_id.0.to_string(),
                newest_event_id.map(|id| id.0.to_string()),
            ],
        )
        .map_err(sql_err)?;
        tx.commit().map_err(sql_err)?;
        Ok(())
    }

    pub fn upsert_room(&self, room: &RoomSummary) -> DomainResult<()> {
        let conn = self.lock()?;
        let json = serde_json::to_string(room).map_err(ser_err)?;
        conn.execute(
            r#"
            INSERT INTO rooms (id, kind, is_pinned, is_muted, is_archived, unread_count, last_message_ts_ms, summary_json, updated_at_ms)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)
            ON CONFLICT(id) DO UPDATE SET
                kind = excluded.kind,
                is_pinned = excluded.is_pinned,
                is_muted = excluded.is_muted,
                is_archived = excluded.is_archived,
                unread_count = excluded.unread_count,
                last_message_ts_ms = excluded.last_message_ts_ms,
                summary_json = excluded.summary_json,
                updated_at_ms = excluded.updated_at_ms
            "#,
            params![
                room.id.0.to_string(),
                room_kind_key(room.kind),
                room.is_pinned as i64,
                room.is_muted as i64,
                room.is_archived as i64,
                room.unread_count as i64,
                room.last_message_ts_ms,
                json,
                now_ms(),
            ],
        )
        .map_err(sql_err)?;
        Ok(())
    }

    pub fn get_room(&self, room_id: RoomId) -> DomainResult<Option<RoomSummary>> {
        let conn = self.lock()?;
        let row: Option<String> = conn
            .query_row(
                "SELECT summary_json FROM rooms WHERE id = ?1",
                params![room_id.0.to_string()],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?;
        row.map(|s| serde_json::from_str(&s).map_err(ser_err))
            .transpose()
    }

    /// Lists cached conversations ordered Telegram-style: pinned first, then newest activity,
    /// attaching any persisted local draft text.
    pub fn list_conversations(
        &self,
        filter: &ChatFilter,
        include_archived: bool,
    ) -> DomainResult<Vec<RoomSummary>> {
        let conn = self.lock()?;
        let mut stmt = conn
            .prepare(
                r#"
                SELECT r.summary_json, d.draft_json
                FROM rooms r
                LEFT JOIN drafts d ON d.room_id = r.id
                WHERE r.kind IN ('direct', 'group')
                  AND (?1 = 1 OR r.is_archived = 0)
                ORDER BY r.is_pinned DESC, COALESCE(r.last_message_ts_ms, 0) DESC
                "#,
            )
            .map_err(sql_err)?;

        let rows = stmt
            .query_map(params![include_archived as i64], |row| {
                let summary_json: String = row.get(0)?;
                let draft_json: Option<String> = row.get(1)?;
                Ok((summary_json, draft_json))
            })
            .map_err(sql_err)?;

        let mut rooms = Vec::new();
        for item in rows {
            let (summary_json, draft_json) = item.map_err(sql_err)?;
            let mut room: RoomSummary = serde_json::from_str(&summary_json).map_err(ser_err)?;
            if let Some(dj) = draft_json {
                let draft: Draft = serde_json::from_str(&dj).map_err(ser_err)?;
                room.draft_text = Some(draft.text);
            }
            let keep = match filter {
                ChatFilter::All => true,
                ChatFilter::Unread => room.unread_count > 0 || room.highlight_count > 0,
                ChatFilter::Direct => room.kind == RoomKind::Direct,
                ChatFilter::Groups => room.kind == RoomKind::Group,
                ChatFilter::CustomFolder { .. } => true,
            };
            if keep {
                rooms.push(room);
            }
        }
        Ok(rooms)
    }

    // ---- Messages & Threads ----

    pub fn upsert_message(&self, item: &TimelineItem) -> DomainResult<()> {
        let conn = self.lock()?;
        upsert_message_on(&conn, item)
    }

    pub fn upsert_messages_batch(&self, items: &[TimelineItem]) -> DomainResult<()> {
        if items.is_empty() {
            return Ok(());
        }
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        for item in items {
            upsert_message_on(&tx, item)?;
        }
        tx.commit().map_err(sql_err)?;
        Ok(())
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
    pub fn list_timeline(
        &self,
        room_id: RoomId,
        before_ts_ms: Option<i64>,
        limit: usize,
    ) -> DomainResult<Vec<TimelineItem>> {
        let conn = self.lock()?;
        let mut stmt = conn
            .prepare(
                r#"
                SELECT item_json FROM messages
                WHERE room_id = ?1
                  AND thread_root_id IS NULL
                  AND (?2 IS NULL OR timestamp_ms < ?2)
                ORDER BY timestamp_ms DESC
                LIMIT ?3
                "#,
            )
            .map_err(sql_err)?;

        let mut items: Vec<TimelineItem> = stmt
            .query_map(
                params![room_id.0.to_string(), before_ts_ms, limit as i64],
                |r| r.get::<_, String>(0),
            )
            .map_err(sql_err)?
            .map(|res| {
                let raw = res.map_err(sql_err)?;
                serde_json::from_str(&raw).map_err(ser_err)
            })
            .collect::<DomainResult<Vec<_>>>()?;

        items.reverse();
        Ok(items)
    }

    /// Direct O(1) lookup of a cached message (top-level or thread reply) by `(room_id, message_id)`.
    pub fn get_message(
        &self,
        room_id: RoomId,
        message_id: MessageId,
    ) -> DomainResult<Option<TimelineItem>> {
        let conn = self.lock()?;
        let raw: Option<String> = conn
            .query_row(
                "SELECT item_json FROM messages WHERE room_id = ?1 AND id = ?2",
                params![room_id.0.to_string(), message_id.0.to_string()],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?;
        raw.map(|s| serde_json::from_str(&s).map_err(ser_err))
            .transpose()
    }

    /// Returns replies in a thread ordered oldest-to-newest.
    pub fn list_thread(
        &self,
        room_id: RoomId,
        thread_root_id: MessageId,
        limit: usize,
    ) -> DomainResult<Vec<TimelineItem>> {
        let conn = self.lock()?;
        let mut stmt = conn
            .prepare(
                r#"
                SELECT item_json FROM messages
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
            |r| r.get::<_, String>(0),
        )
        .map_err(sql_err)?
        .map(|res| {
            let raw = res.map_err(sql_err)?;
            serde_json::from_str(&raw).map_err(ser_err)
        })
        .collect()
    }

    // ---- Drafts ----

    pub fn save_draft(&self, draft: &Draft) -> DomainResult<()> {
        let conn = self.lock()?;
        if draft.text.trim().is_empty()
            && draft.reply_to_message_id.is_none()
            && draft.editing_message_id.is_none()
        {
            conn.execute(
                "DELETE FROM drafts WHERE room_id = ?1",
                params![draft.room_id.0.to_string()],
            )
            .map_err(sql_err)?;
            return Ok(());
        }
        let json = serde_json::to_string(draft).map_err(ser_err)?;
        conn.execute(
            r#"
            INSERT INTO drafts (room_id, draft_json, updated_at_ms)
            VALUES (?1, ?2, ?3)
            ON CONFLICT(room_id) DO UPDATE SET
                draft_json = excluded.draft_json,
                updated_at_ms = excluded.updated_at_ms
            "#,
            params![draft.room_id.0.to_string(), json, draft.updated_at_ms],
        )
        .map_err(sql_err)?;
        Ok(())
    }

    pub fn get_draft(&self, room_id: RoomId) -> DomainResult<Option<Draft>> {
        let conn = self.lock()?;
        let row: Option<String> = conn
            .query_row(
                "SELECT draft_json FROM drafts WHERE room_id = ?1",
                params![room_id.0.to_string()],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?;
        row.map(|s| serde_json::from_str(&s).map_err(ser_err))
            .transpose()
    }

    pub fn clear_draft(&self, room_id: RoomId) -> DomainResult<()> {
        let conn = self.lock()?;
        conn.execute(
            "DELETE FROM drafts WHERE room_id = ?1",
            params![room_id.0.to_string()],
        )
        .map_err(sql_err)?;
        Ok(())
    }

    // ---- Atomic Persistent Optimistic Outbox ----

    /// Atomically inserts the local echo timeline item, enqueues the outbox row,
    /// and optionally clears the room's draft in a single SQLite transaction.
    pub fn enqueue_outbox_with_echo(
        &self,
        item: &OutboxItem,
        echo: &TimelineItem,
        clear_draft: bool,
    ) -> DomainResult<()> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;

        upsert_message_on(&tx, echo)?;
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

        if clear_draft {
            tx.execute(
                "DELETE FROM drafts WHERE room_id = ?1",
                params![item.room_id.0.to_string()],
            )
            .map_err(sql_err)?;
        }

        tx.commit().map_err(sql_err)?;
        Ok(())
    }

    pub fn list_pending_outbox(&self) -> DomainResult<Vec<OutboxItem>> {
        self.query_outbox_by_state("pending")
    }

    pub fn list_outbox_for_room(&self, room_id: RoomId) -> DomainResult<Vec<OutboxItem>> {
        let conn = self.lock()?;
        let mut stmt = conn
            .prepare(
                r#"
                SELECT txn_id, room_id, local_echo_id, state, attempts, last_error, payload_json, created_at_ms
                FROM outbox
                WHERE room_id = ?1
                ORDER BY created_at_ms ASC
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
                "UPDATE outbox SET state = 'sending', attempts = attempts + 1 WHERE txn_id = ?1 AND state = 'pending' RETURNING attempts",
                params![txn_id.to_string()],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql_err)?;
        Ok(attempt.map(|n| n as u32))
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
        upsert_message_on(&tx, confirmed)?;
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
            "UPDATE outbox SET state = 'pending', last_error = NULL WHERE txn_id = ?1 AND state = 'failed'",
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

    /// Returns all `txn_id` strings currently tracked in the outbox (pending, sending, or failed)
    /// so `amsg-core` can reclaim orphaned staged attachment files on startup.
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
                ORDER BY created_at_ms ASC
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
        let conn = self.lock()?;
        let row: Option<String> = conn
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
            conn.execute("DELETE FROM media_cache WHERE cache_key = ?1", params![key])
                .map_err(sql_err)?;
            return Ok(None);
        }

        conn.execute(
            "UPDATE media_cache SET last_accessed_ms = ?2 WHERE cache_key = ?1",
            params![key, now_ms()],
        )
        .map_err(sql_err)?;

        Ok(Some(path))
    }

    /// Publishes media bytes atomically under the cache lock (temp file -> rename -> metadata upsert)
    /// and evicts older LRU entries while protecting `key` itself so an oversized download
    /// never returns a deleted path.
    pub fn put_cached_media(
        &self,
        mxc_uri: &str,
        variant: MediaVariant,
        bytes: &[u8],
    ) -> DomainResult<PathBuf> {
        let key = media_cache_key(mxc_uri, variant);
        let path = self.media_dir.join(&key);
        let tmp_path = self.media_dir.join(format!("{key}.{}.tmp", Uuid::new_v4()));

        // Serialize file publication with metadata + LRU eviction to prevent write/unlink races.
        let conn = self.lock()?;
        fs::write(&tmp_path, bytes)
            .map_err(|e| DomainError::Storage(format!("write cached media temp file: {e}")))?;
        if let Err(e) = fs::rename(&tmp_path, &path) {
            let _ = fs::remove_file(&tmp_path);
            return Err(DomainError::Storage(format!(
                "publish cached media file: {e}"
            )));
        }

        conn.execute(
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
                path.to_string_lossy().to_string(),
                bytes.len() as i64,
                now_ms(),
            ],
        )
        .map_err(sql_err)?;

        self.evict_media_lru(&conn, Some(&key))?;
        Ok(path)
    }

    fn evict_media_lru(&self, conn: &Connection, protected_key: Option<&str>) -> DomainResult<()> {
        let mut total: u64 = conn
            .query_row(
                "SELECT COALESCE(SUM(size_bytes), 0) FROM media_cache",
                [],
                |r| r.get::<_, i64>(0),
            )
            .map_err(sql_err)? as u64;

        if total <= self.media_max_bytes {
            return Ok(());
        }

        let mut stmt = conn
            .prepare(
                "SELECT cache_key, file_path, size_bytes FROM media_cache ORDER BY last_accessed_ms ASC",
            )
            .map_err(sql_err)?;

        let victims: Vec<(String, String, u64)> = stmt
            .query_map([], |r| {
                Ok((
                    r.get::<_, String>(0)?,
                    r.get::<_, String>(1)?,
                    r.get::<_, i64>(2)? as u64,
                ))
            })
            .map_err(sql_err)?
            .collect::<Result<Vec<_>, _>>()
            .map_err(sql_err)?;

        for (key, file_path, size) in victims {
            if total <= self.media_max_bytes {
                break;
            }
            if protected_key == Some(key.as_str()) {
                continue;
            }
            let _ = fs::remove_file(&file_path);
            conn.execute("DELETE FROM media_cache WHERE cache_key = ?1", params![key])
                .map_err(sql_err)?;
            total = total.saturating_sub(size);
        }
        Ok(())
    }

    fn lock(&self) -> DomainResult<std::sync::MutexGuard<'_, Connection>> {
        self.conn
            .lock()
            .map_err(|_| DomainError::Storage("sqlite mutex poisoned".into()))
    }
}

fn is_same_file(a: &Path, b: &Path) -> bool {
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        if let (Ok(ma), Ok(mb)) = (fs::metadata(a), fs::metadata(b)) {
            return ma.dev() == mb.dev() && ma.ino() == mb.ino();
        }
    }
    matches!((fs::canonicalize(a), fs::canonicalize(b)), (Ok(ca), Ok(cb)) if ca == cb)
}

fn rewrite_echo_local_media_uri(echo: &mut TimelineItem, staged_path: &str) {
    let replacement = format!("local://{staged_path}");
    match &mut echo.content {
        MessageContent::Image { media, .. }
        | MessageContent::Video { media, .. }
        | MessageContent::Audio { media, .. }
        | MessageContent::File { media, .. }
            if media.mxc_uri.starts_with("local://") =>
        {
            media.mxc_uri = replacement;
        }
        _ => {}
    }
}

fn synthesize_legacy_echo(item: &OutboxItem, sender_id: ActorId) -> TimelineItem {
    let (content, reply_to, thread_root_id) = match &item.payload {
        OutboxPayload::Text {
            body,
            reply_to,
            thread_root,
        } => (MessageContent::Text(body.clone()), *reply_to, *thread_root),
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
            let media = MediaAttachment {
                mxc_uri: uploaded_mxc
                    .clone()
                    .unwrap_or_else(|| format!("local://{local_path}")),
                filename: Some(filename.clone()),
                mime_type: Some(mime_type.clone()),
                size_bytes: *uploaded_size,
                width: None,
                height: None,
                duration_ms: None,
                thumbnail_mxc_uri: None,
            };
            let content = if mime_type.starts_with("image/") {
                MessageContent::Image {
                    caption: caption.clone(),
                    media,
                }
            } else if mime_type.starts_with("video/") {
                MessageContent::Video {
                    caption: caption.clone(),
                    media,
                }
            } else if mime_type.starts_with("audio/") || *is_voice_note {
                MessageContent::Audio {
                    caption: caption.clone(),
                    media,
                    is_voice_note: *is_voice_note,
                }
            } else {
                MessageContent::File {
                    caption: caption.clone(),
                    media,
                }
            };
            (content, *reply_to, *thread_root)
        }
        _ => (MessageContent::Redacted, None, None),
    };

    TimelineItem {
        id: item.local_echo_id,
        matrix_event_id: format!("${}", item.local_echo_id.0),
        room_id: item.room_id,
        sender_id,
        sender_name: None,
        sender_avatar_mxc: None,
        timestamp_ms: item.created_at_ms,
        content,
        is_edited: false,
        reply_to: reply_to.map(|target| ReplyPreview {
            target_message_id: target,
            sender_id,
            sender_name: None,
            snippet: String::new(),
        }),
        thread_root_id,
        thread_summary: None,
        reactions: Vec::new(),
        send_state: match item.state {
            OutboxState::Failed => SendState::Failed,
            OutboxState::Pending | OutboxState::Sending => SendState::LocalEcho,
        },
    }
}

fn upsert_message_on(conn: &Connection, item: &TimelineItem) -> DomainResult<()> {
    let json = serde_json::to_string(item).map_err(ser_err)?;
    conn.execute(
        r#"
        INSERT INTO messages (id, room_id, thread_root_id, timestamp_ms, send_state, item_json)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6)
        ON CONFLICT(id) DO UPDATE SET
            thread_root_id = excluded.thread_root_id,
            timestamp_ms = excluded.timestamp_ms,
            send_state = excluded.send_state,
            item_json = excluded.item_json
        "#,
        params![
            item.id.0.to_string(),
            item.room_id.0.to_string(),
            item.thread_root_id.map(|id| id.0.to_string()),
            item.timestamp_ms,
            send_state_key(item.send_state),
            json,
        ],
    )
    .map_err(sql_err)?;
    for rxn in &item.reactions {
        if let Some(rxn_event_id) = rxn.my_reaction_event_id {
            conn.execute(
                r#"
                INSERT INTO room_relation_targets (room_id, relation_event_id, target_event_id)
                VALUES (?1, ?2, ?3)
                ON CONFLICT(room_id, relation_event_id) DO UPDATE SET
                    target_event_id = excluded.target_event_id
                "#,
                params![
                    item.room_id.0.to_string(),
                    rxn_event_id.0.to_string(),
                    item.id.0.to_string(),
                ],
            )
            .map_err(sql_err)?;
        }
    }
    Ok(())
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
    upsert_message_on(conn, &item)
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

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

fn sql_err(err: rusqlite::Error) -> DomainError {
    DomainError::Storage(format!("sqlite error: {err}"))
}

fn ser_err(err: serde_json::Error) -> DomainError {
    DomainError::Storage(format!("json serialization error: {err}"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use amsg_domain::{ActorId, Mentions, MessageBody, MessageContent, RoomCapabilities};

    fn sample_room(id: Uuid, kind: RoomKind, pinned: bool, ts: i64, unread: u32) -> RoomSummary {
        RoomSummary {
            id: RoomId(id),
            matrix_room_id: format!("!{id}:alkem.io"),
            kind,
            title: format!("Room {ts}"),
            topic: None,
            avatar_mxc: None,
            unread_count: unread,
            highlight_count: 0,
            last_message_id: None,
            last_message_preview: None,
            last_message_ts_ms: Some(ts),
            typing_actors: vec![],
            is_pinned: pinned,
            is_muted: false,
            is_archived: false,
            draft_text: None,
            peer_presence: None,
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
        assert!(store.list_outbox_for_room(room_id).unwrap().is_empty());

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
        assert_eq!(store.list_timeline(room_id, None, 10).unwrap().len(), 1);
    }

    #[test]
    fn sync_rooms_removes_departed_rooms_and_legacy_migration_respects_ownership() {
        let tmp = tempfile::tempdir().unwrap();
        let legacy = LocalStore::open(tmp.path(), 1024 * 1024).unwrap();

        let owner = ActorId(Uuid::new_v4());
        let other = ActorId(Uuid::new_v4());
        let room_stay = Uuid::new_v4();
        let room_leave = Uuid::new_v4();

        legacy
            .sync_rooms(&[
                sample_room(room_stay, RoomKind::Direct, false, 100, 0),
                sample_room(room_leave, RoomKind::Group, false, 200, 0),
            ])
            .unwrap();
        assert_eq!(
            legacy
                .list_conversations(&ChatFilter::All, false)
                .unwrap()
                .len(),
            2
        );
        // Departing `room_leave` must remove it from Chats.
        assert_eq!(
            legacy
                .sync_rooms(&[sample_room(room_stay, RoomKind::Direct, false, 100, 0)])
                .unwrap(),
            1
        );
        let remaining = legacy.list_conversations(&ChatFilter::All, false).unwrap();
        assert_eq!(remaining.len(), 1);
        assert_eq!(remaining[0].id, RoomId(room_stay));

        // Seed legacy DB with explicit owner + deployment key + outbox item + draft authored by `owner`.
        let prod_key = "https://alkem.io/\0https://alkem.io/graphql\0alkem.io";
        let cloned_same_server_name_key =
            "https://staging.alkem.io/\0https://staging.alkem.io/graphql\0alkem.io";
        legacy.set_owner_metadata(owner, prod_key).unwrap();
        let echo_id = MessageId(Uuid::new_v4());
        let mut echo = sample_echo(RoomId(room_stay), echo_id, "legacy queued");
        echo.sender_id = owner;
        let outbox_item = OutboxItem {
            txn_id: Uuid::new_v4(),
            room_id: RoomId(room_stay),
            local_echo_id: echo_id,
            payload: OutboxPayload::Text {
                body: MessageBody {
                    plain: "legacy queued".into(),
                    html: None,
                    mentions: Mentions::default(),
                },
                reply_to: None,
                thread_root: None,
            },
            state: OutboxState::Pending,
            attempts: 0,
            last_error: None,
            created_at_ms: 500,
        };
        legacy
            .enqueue_outbox_with_echo(&outbox_item, &echo, false)
            .unwrap();
        legacy
            .save_draft(&Draft {
                room_id: RoomId(room_stay),
                text: "legacy draft".into(),
                reply_to_message_id: None,
                thread_root_id: None,
                editing_message_id: None,
                updated_at_ms: 501,
            })
            .unwrap();

        // A DIFFERENT account (`other`) must migrate 0 rows!
        let other_store = LocalStore::open(&tmp.path().join("acct-other"), 1024 * 1024).unwrap();
        assert_eq!(
            other_store
                .migrate_legacy_root_if_owned(tmp.path(), other, prod_key)
                .unwrap(),
            0
        );
        assert!(other_store.list_pending_outbox().unwrap().is_empty());

        // The SAME account (`owner`) on a CLONED deployment sharing the same `server_name`
        // (`alkem.io`) but a different URL must ALSO migrate 0 rows automatically!
        let clone_store = LocalStore::open(&tmp.path().join("acct-clone"), 1024 * 1024).unwrap();
        assert_eq!(
            clone_store
                .migrate_legacy_root_if_owned(tmp.path(), owner, cloned_same_server_name_key)
                .unwrap(),
            0
        );
        assert!(clone_store.list_pending_outbox().unwrap().is_empty());

        // Explicit import MUST refuse a source DB explicitly bound to a DIFFERENT deployment!
        assert!(matches!(
            clone_store.import_legacy_dir_explicit(tmp.path(), owner, cloned_same_server_name_key),
            Err(DomainError::InvalidConfig(_))
        ));
        assert!(clone_store.list_pending_outbox().unwrap().is_empty());

        // Self-migration against the store's own directory (or a hard-linked alias) must be a
        // safe no-op and never delete rows.
        assert_eq!(
            legacy
                .import_legacy_dir_explicit(tmp.path(), owner, prod_key)
                .unwrap(),
            0
        );
        #[cfg(unix)]
        {
            let hardlink_dir = tmp.path().join("hardlink-alias");
            fs::create_dir_all(&hardlink_dir).unwrap();
            fs::hard_link(
                tmp.path().join("amsg-local.sqlite3"),
                hardlink_dir.join("amsg-local.sqlite3"),
            )
            .unwrap();
            assert_eq!(
                legacy
                    .import_legacy_dir_explicit(&hardlink_dir, owner, prod_key)
                    .unwrap(),
                0
            );
        }
        assert_eq!(legacy.list_pending_outbox().unwrap().len(), 1);

        // The owning account (`owner`) on the matching deployment migrates BOTH queued send and draft.
        let owner_store = LocalStore::open(&tmp.path().join("acct-owner"), 1024 * 1024).unwrap();
        assert_eq!(
            owner_store
                .migrate_legacy_root_if_owned(tmp.path(), owner, prod_key)
                .unwrap(),
            2
        );
        assert_eq!(owner_store.list_pending_outbox().unwrap().len(), 1);
        assert_eq!(
            owner_store
                .get_message(RoomId(room_stay), echo_id)
                .unwrap()
                .unwrap()
                .id,
            echo_id
        );
        assert_eq!(
            owner_store
                .get_draft(RoomId(room_stay))
                .unwrap()
                .unwrap()
                .text,
            "legacy draft"
        );

        // Pre-deployment-key legacy DB (with rooms ending in `:alkem.io` and owned outbox, but
        // NO `owner_deployment_key`): automatic migration MUST refuse (0 rows), while explicit
        // operator import (`import_legacy_dir_explicit`) recovers the owned outbox item cleanly!
        let pre_key_dir = tempfile::tempdir().unwrap();
        let pre_key_legacy = LocalStore::open(pre_key_dir.path(), 1024 * 1024).unwrap();
        pre_key_legacy
            .sync_rooms(&[sample_room(room_stay, RoomKind::Direct, false, 100, 0)])
            .unwrap();
        let pre_key_echo_id = MessageId(Uuid::new_v4());
        let mut pre_key_echo = sample_echo(RoomId(room_stay), pre_key_echo_id, "pre-key queued");
        pre_key_echo.sender_id = owner;
        let pre_key_item = OutboxItem {
            txn_id: Uuid::new_v4(),
            room_id: RoomId(room_stay),
            local_echo_id: pre_key_echo_id,
            payload: OutboxPayload::Text {
                body: MessageBody {
                    plain: "pre-key queued".into(),
                    html: None,
                    mentions: Mentions::default(),
                },
                reply_to: None,
                thread_root: None,
            },
            state: OutboxState::Pending,
            attempts: 0,
            last_error: None,
            created_at_ms: 600,
        };
        pre_key_legacy
            .enqueue_outbox_with_echo(&pre_key_item, &pre_key_echo, false)
            .unwrap();
        let pre_key_dest =
            LocalStore::open(&pre_key_dir.path().join("acct-dest"), 1024 * 1024).unwrap();
        assert_eq!(
            pre_key_dest
                .migrate_legacy_root_if_owned(pre_key_dir.path(), owner, prod_key)
                .unwrap(),
            0
        );
        assert!(pre_key_dest.list_pending_outbox().unwrap().is_empty());
        assert_eq!(
            pre_key_dest
                .import_legacy_dir_explicit(pre_key_dir.path(), owner, prod_key)
                .unwrap(),
            1
        );
        assert_eq!(pre_key_dest.list_pending_outbox().unwrap().len(), 1);
        assert!(pre_key_legacy.list_pending_outbox().unwrap().is_empty());

        // Incoming-only cache WITHOUT `kv_meta.owner_actor_id`:
        // User A's legacy DB contains only an incoming message sent by User B, plus A's draft
        // and A's pre-echo media upload. User B MUST NOT claim or delete A's draft or upload!
        let incoming_dir = tempfile::tempdir().unwrap();
        let incoming_legacy = LocalStore::open(incoming_dir.path(), 1024 * 1024).unwrap();
        let mut msg_from_b = sample_echo(RoomId(room_stay), MessageId(Uuid::new_v4()), "from B");
        msg_from_b.sender_id = other;
        incoming_legacy.upsert_message(&msg_from_b).unwrap();
        incoming_legacy
            .save_draft(&Draft {
                room_id: RoomId(room_stay),
                text: "user A private draft".into(),
                reply_to_message_id: None,
                thread_root_id: None,
                editing_message_id: None,
                updated_at_ms: 999,
            })
            .unwrap();
        let pre_echo_txn = Uuid::new_v4();
        let pre_echo_id = MessageId(Uuid::new_v4());
        {
            let conn = incoming_legacy.lock().unwrap();
            let payload_json = serde_json::to_string(&OutboxPayload::Media {
                local_path: "/tmp/pic.png".into(),
                filename: "pic.png".into(),
                mime_type: "image/png".into(),
                caption: None,
                is_voice_note: false,
                reply_to: None,
                thread_root: None,
                uploaded_mxc: None,
                uploaded_size: None,
            })
            .unwrap();
            conn.execute(
                "INSERT INTO outbox (txn_id, room_id, local_echo_id, state, attempts, last_error, payload_json, created_at_ms) VALUES (?1, ?2, ?3, 'pending', 0, NULL, ?4, 1000)",
                params![pre_echo_txn.to_string(), room_stay.to_string(), pre_echo_id.0.to_string(), payload_json],
            )
            .unwrap();
        }
        let b_store = LocalStore::open(&incoming_dir.path().join("acct-b"), 1024 * 1024).unwrap();
        assert_eq!(
            b_store
                .migrate_legacy_root_if_owned(incoming_dir.path(), other, prod_key)
                .unwrap(),
            0
        );
        assert_eq!(
            b_store
                .import_legacy_dir_explicit(incoming_dir.path(), other, prod_key)
                .unwrap(),
            0
        );
        // Draft & pre-echo media row are preserved intact in legacy DB!
        assert!(
            incoming_legacy
                .get_draft(RoomId(room_stay))
                .unwrap()
                .is_some()
        );
        assert_eq!(incoming_legacy.list_pending_outbox().unwrap().len(), 1);

        // Explicitly-owned legacy DB with a real pre-echo media attachment, a MISSING media
        // attachment, AND a conflicting draft:
        // - Real media attachment is staged into destination `<acct-a>/outbox-media/<txn_id>`,
        //   payload `local_path` is rewritten, and bytes survive legacy file deletion.
        // - Missing media attachment returns an error and preserves its legacy outbox row.
        // - Conflicting draft is preserved untouched in the legacy DB!
        let owned_dir = tempfile::tempdir().unwrap();
        let owned_legacy = LocalStore::open(owned_dir.path(), 1024 * 1024).unwrap();
        owned_legacy.set_owner_metadata(owner, prod_key).unwrap();
        let legacy_media_file = owned_dir.path().join("solo.png");
        fs::write(&legacy_media_file, b"png-bytes").unwrap();
        owned_legacy
            .save_draft(&Draft {
                room_id: RoomId(room_stay),
                text: "older legacy draft".into(),
                reply_to_message_id: None,
                thread_root_id: None,
                editing_message_id: None,
                updated_at_ms: 800,
            })
            .unwrap();
        let missing_media_txn = Uuid::new_v4();
        let missing_media_echo = MessageId(Uuid::new_v4());
        {
            let conn = owned_legacy.lock().unwrap();
            let valid_payload = serde_json::to_string(&OutboxPayload::Media {
                local_path: legacy_media_file.to_string_lossy().into_owned(),
                filename: "solo.png".into(),
                mime_type: "image/png".into(),
                caption: None,
                is_voice_note: false,
                reply_to: None,
                thread_root: None,
                uploaded_mxc: None,
                uploaded_size: None,
            })
            .unwrap();
            conn.execute(
                "INSERT INTO outbox (txn_id, room_id, local_echo_id, state, attempts, last_error, payload_json, created_at_ms) VALUES (?1, ?2, ?3, 'pending', 0, NULL, ?4, 1000)",
                params![pre_echo_txn.to_string(), room_stay.to_string(), pre_echo_id.0.to_string(), valid_payload],
            )
            .unwrap();
            let missing_payload = serde_json::to_string(&OutboxPayload::Media {
                local_path: owned_dir
                    .path()
                    .join("gone.png")
                    .to_string_lossy()
                    .into_owned(),
                filename: "gone.png".into(),
                mime_type: "image/png".into(),
                caption: None,
                is_voice_note: false,
                reply_to: None,
                thread_root: None,
                uploaded_mxc: None,
                uploaded_size: None,
            })
            .unwrap();
            conn.execute(
                "INSERT INTO outbox (txn_id, room_id, local_echo_id, state, attempts, last_error, payload_json, created_at_ms) VALUES (?1, ?2, ?3, 'pending', 0, NULL, ?4, 1001)",
                params![missing_media_txn.to_string(), room_stay.to_string(), missing_media_echo.0.to_string(), missing_payload],
            )
            .unwrap();
        }
        let a_store = LocalStore::open(&owned_dir.path().join("acct-a"), 1024 * 1024).unwrap();
        a_store
            .save_draft(&Draft {
                room_id: RoomId(room_stay),
                text: "newer account draft".into(),
                reply_to_message_id: None,
                thread_root_id: None,
                editing_message_id: None,
                updated_at_ms: 900,
            })
            .unwrap();
        // Migration reports the missing media item while committing the valid staged attachment!
        let mig_err = a_store
            .migrate_legacy_root_if_owned(owned_dir.path(), owner, prod_key)
            .unwrap_err();
        assert!(matches!(mig_err, DomainError::Storage(_)));

        // Valid attachment migrated AND was staged inside `acct-a/outbox-media/<txn>` so it
        // survives deletion of the legacy source file!
        fs::remove_file(&legacy_media_file).unwrap();
        let migrated_items = a_store.list_pending_outbox().unwrap();
        assert_eq!(migrated_items.len(), 1);
        assert_eq!(migrated_items[0].txn_id, pre_echo_txn);
        if let OutboxPayload::Media { ref local_path, .. } = migrated_items[0].payload {
            assert!(Path::new(local_path).starts_with(a_store.account_dir().join("outbox-media")));
            assert_eq!(fs::read(local_path).unwrap(), b"png-bytes");
        } else {
            panic!("expected migrated media payload");
        }
        // Missing media row is preserved in legacy DB; valid row was deleted!
        let remaining_legacy = owned_legacy.list_pending_outbox().unwrap();
        assert_eq!(remaining_legacy.len(), 1);
        assert_eq!(remaining_legacy[0].txn_id, missing_media_txn);
        assert_eq!(
            a_store
                .list_timeline(RoomId(room_stay), None, 10)
                .unwrap()
                .len(),
            1
        );
        assert_eq!(
            a_store.get_draft(RoomId(room_stay)).unwrap().unwrap().text,
            "newer account draft"
        );
        assert_eq!(
            owned_legacy
                .get_draft(RoomId(room_stay))
                .unwrap()
                .unwrap()
                .text,
            "older legacy draft"
        );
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
}
