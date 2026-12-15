use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};

use amsg_domain::{
    BreadcrumbItem, ChatFilter, ContainerKind, DomainError, DomainResult, Draft, HierarchyNode,
    HierarchyScope, MediaVariant, MessageId, OutboxItem, OutboxPayload, OutboxState, RoomId,
    RoomKind, RoomSummary, SendState, TimelineItem,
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
"#;

/// TDLib-inspired local SQLite state & LRU media cache for `amsg-core`.
/// Enables instant (<16ms) paint of chat lists, timelines, threads, drafts,
/// multi-level Space/Forum scopes, and offline optimistic send queues.
pub struct LocalStore {
    conn: Mutex<Connection>,
    media_dir: PathBuf,
    media_max_bytes: u64,
}

impl LocalStore {
    pub fn open(data_dir: &Path, media_max_bytes: u64) -> DomainResult<Self> {
        fs::create_dir_all(data_dir)
            .map_err(|e| DomainError::Storage(format!("create data_dir: {e}")))?;
        let media_dir = data_dir.join("media-cache");
        fs::create_dir_all(&media_dir)
            .map_err(|e| DomainError::Storage(format!("create media_dir: {e}")))?;

        let db_path = data_dir.join("amsg-local.sqlite3");
        let conn = Connection::open(db_path)
            .map_err(|e| DomainError::Storage(format!("open sqlite: {e}")))?;
        conn.execute_batch(SCHEMA_SQL)
            .map_err(|e| DomainError::Storage(format!("init sqlite schema: {e}")))?;

        Ok(Self {
            conn: Mutex::new(conn),
            media_dir,
            media_max_bytes,
        })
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

    // ---- Rooms ----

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
        Ok(())
    }

    /// Replaces a local echo item with the confirmed server event atomically.
    pub fn promote_local_echo(
        &self,
        local_echo_id: MessageId,
        confirmed: &TimelineItem,
    ) -> DomainResult<()> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        tx.execute(
            "DELETE FROM messages WHERE id = ?1",
            params![local_echo_id.0.to_string()],
        )
        .map_err(sql_err)?;
        let json = serde_json::to_string(confirmed).map_err(ser_err)?;
        tx.execute(
            r#"
            INSERT OR REPLACE INTO messages (id, room_id, thread_root_id, timestamp_ms, send_state, item_json)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6)
            "#,
            params![
                confirmed.id.0.to_string(),
                confirmed.room_id.0.to_string(),
                confirmed.thread_root_id.map(|id| id.0.to_string()),
                confirmed.timestamp_ms,
                send_state_key(confirmed.send_state),
                json,
            ],
        )
        .map_err(sql_err)?;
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

    // ---- Persistent Optimistic Outbox ----

    pub fn enqueue_outbox(&self, item: &OutboxItem) -> DomainResult<()> {
        let conn = self.lock()?;
        let payload_json = serde_json::to_string(&item.payload).map_err(ser_err)?;
        conn.execute(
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

    pub fn mark_outbox_sending(&self, txn_id: Uuid) -> DomainResult<()> {
        let conn = self.lock()?;
        conn.execute(
            "UPDATE outbox SET state = 'sending', attempts = attempts + 1 WHERE txn_id = ?1",
            params![txn_id.to_string()],
        )
        .map_err(sql_err)?;
        Ok(())
    }

    pub fn mark_outbox_failed(&self, txn_id: Uuid, error: &str) -> DomainResult<()> {
        let conn = self.lock()?;
        conn.execute(
            "UPDATE outbox SET state = 'failed', last_error = ?2 WHERE txn_id = ?1",
            params![txn_id.to_string(), error],
        )
        .map_err(sql_err)?;
        Ok(())
    }

    pub fn retry_outbox_item(&self, txn_id: Uuid) -> DomainResult<()> {
        let conn = self.lock()?;
        conn.execute(
            "UPDATE outbox SET state = 'pending', last_error = NULL WHERE txn_id = ?1",
            params![txn_id.to_string()],
        )
        .map_err(sql_err)?;
        Ok(())
    }

    pub fn remove_outbox_item(&self, txn_id: Uuid) -> DomainResult<Option<OutboxItem>> {
        let conn = self.lock()?;
        let existing = conn
            .query_row(
                r#"
                SELECT txn_id, room_id, local_echo_id, state, attempts, last_error, payload_json, created_at_ms
                FROM outbox WHERE txn_id = ?1
                "#,
                params![txn_id.to_string()],
                decode_outbox_row,
            )
            .optional()
            .map_err(sql_err)?
            .transpose()?;

        conn.execute(
            "DELETE FROM outbox WHERE txn_id = ?1",
            params![txn_id.to_string()],
        )
        .map_err(sql_err)?;

        Ok(existing)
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

        // Walk ancestor chain (bounded to 16 hops against malformed cycles).
        let mut breadcrumb = Vec::new();
        let mut cursor = current.clone();
        for _ in 0..16 {
            let Some(node) = cursor else { break };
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

    pub fn put_cached_media(
        &self,
        mxc_uri: &str,
        variant: MediaVariant,
        bytes: &[u8],
    ) -> DomainResult<PathBuf> {
        let key = media_cache_key(mxc_uri, variant);
        let path = self.media_dir.join(&key);
        fs::write(&path, bytes)
            .map_err(|e| DomainError::Storage(format!("write cached media: {e}")))?;

        let conn = self.lock()?;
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

        self.evict_media_lru(&conn)?;
        Ok(path)
    }

    fn evict_media_lru(&self, conn: &Connection) -> DomainResult<()> {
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
        assert_eq!(all.len(), 2); // Updates room excluded from Conversations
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
    fn outbox_recovers_in_flight_and_promotes_local_echo() {
        let tmp = tempfile::tempdir().unwrap();
        let store = LocalStore::open(tmp.path(), 1024 * 1024).unwrap();

        let room_id = RoomId(Uuid::new_v4());
        let echo_id = MessageId(Uuid::new_v4());
        let server_id = MessageId(Uuid::new_v4());
        let txn_id = Uuid::new_v4();

        let echo_item = TimelineItem {
            id: echo_id,
            matrix_event_id: format!("${}", echo_id.0),
            room_id,
            sender_id: ActorId(Uuid::new_v4()),
            sender_name: None,
            sender_avatar_mxc: None,
            timestamp_ms: 1000,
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
            send_state: SendState::LocalEcho,
        };
        store.upsert_message(&echo_item).unwrap();

        store
            .enqueue_outbox(&OutboxItem {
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
            })
            .unwrap();

        store.mark_outbox_sending(txn_id).unwrap();
        assert_eq!(store.list_pending_outbox().unwrap().len(), 0);

        // Simulate app restart recovery.
        assert_eq!(store.recover_in_flight_outbox().unwrap(), 1);
        assert_eq!(store.list_pending_outbox().unwrap().len(), 1);

        let mut confirmed = echo_item.clone();
        confirmed.id = server_id;
        confirmed.matrix_event_id = format!("${}", server_id.0);
        confirmed.send_state = SendState::Sent;
        store.promote_local_echo(echo_id, &confirmed).unwrap();
        store.remove_outbox_item(txn_id).unwrap();

        let tl = store.list_timeline(room_id, None, 20).unwrap();
        assert_eq!(tl.len(), 1);
        assert_eq!(tl[0].id, server_id);
        assert_eq!(tl[0].send_state, SendState::Sent);
    }

    #[test]
    fn hierarchy_scope_builds_multilevel_breadcrumb_and_partitions_children() {
        let tmp = tempfile::tempdir().unwrap();
        let store = LocalStore::open(tmp.path(), 1024 * 1024).unwrap();

        let root_space = Uuid::new_v4();
        let subspace = Uuid::new_v4();
        let forum = Uuid::new_v4();
        let nested_sub = Uuid::new_v4();

        store
            .upsert_hierarchy_node(&HierarchyNode {
                id: root_space,
                parent_id: None,
                kind: ContainerKind::Space,
                title: "Climate Lab".into(),
                avatar_mxc: None,
                unread_count: 2,
                mention_count: 0,
                child_container_ids: vec![subspace],
                child_room_ids: vec![],
            })
            .unwrap();

        store
            .upsert_hierarchy_node(&HierarchyNode {
                id: subspace,
                parent_id: Some(root_space),
                kind: ContainerKind::Subspace,
                title: "Policy".into(),
                avatar_mxc: None,
                unread_count: 1,
                mention_count: 0,
                child_container_ids: vec![forum, nested_sub],
                child_room_ids: vec![],
            })
            .unwrap();

        store
            .upsert_hierarchy_node(&HierarchyNode {
                id: forum,
                parent_id: Some(subspace),
                kind: ContainerKind::Forum,
                title: "Proposals".into(),
                avatar_mxc: None,
                unread_count: 1,
                mention_count: 0,
                child_container_ids: vec![],
                child_room_ids: vec![],
            })
            .unwrap();

        store
            .upsert_hierarchy_node(&HierarchyNode {
                id: nested_sub,
                parent_id: Some(subspace),
                kind: ContainerKind::Subspace,
                title: "EU Working Group".into(),
                avatar_mxc: None,
                unread_count: 0,
                mention_count: 0,
                child_container_ids: vec![],
                child_room_ids: vec![],
            })
            .unwrap();

        let scope = store.load_hierarchy_scope(Some(subspace)).unwrap();
        assert_eq!(scope.breadcrumb.len(), 2);
        assert_eq!(scope.breadcrumb[0].title, "Climate Lab");
        assert_eq!(scope.breadcrumb[1].title, "Policy");
        assert_eq!(scope.child_forums.len(), 1);
        assert_eq!(scope.child_subspaces.len(), 1);
    }

    #[test]
    fn media_cache_evicts_lru_entries_over_budget() {
        let tmp = tempfile::tempdir().unwrap();
        let store = LocalStore::open(tmp.path(), 100).unwrap();

        let p1 = store
            .put_cached_media("mxc://alkem.io/1", MediaVariant::Original, &[1u8; 60])
            .unwrap();
        std::thread::sleep(std::time::Duration::from_millis(2));
        let p2 = store
            .put_cached_media("mxc://alkem.io/2", MediaVariant::Original, &[2u8; 60])
            .unwrap();

        assert!(!p1.exists());
        assert!(p2.exists());
        assert!(
            store
                .get_cached_media("mxc://alkem.io/1", MediaVariant::Original)
                .unwrap()
                .is_none()
        );
        assert!(
            store
                .get_cached_media("mxc://alkem.io/2", MediaVariant::Original)
                .unwrap()
                .is_some()
        );
    }
}
