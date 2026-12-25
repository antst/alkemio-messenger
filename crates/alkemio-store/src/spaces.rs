// SPDX-License-Identifier: EUPL-1.2

use std::collections::HashSet;

use alkemio_domain::{
    ContinueWorkingItem, DomainResult, PostDraftPublishState, RoomId, RoomKind, SpaceLensState,
    SpacePostDraft, SpaceSummary, WatchedSpaceRoom, WorkObjectKind,
};
use rusqlite::{OptionalExtension, params};
use uuid::Uuid;

use crate::{LocalStore, now_ms, ser_err, sql_err};

fn work_item_key(kind: WorkObjectKind, object_id: Uuid) -> String {
    let prefix = match kind {
        WorkObjectKind::Post => "post",
        WorkObjectKind::Response => "response",
        WorkObjectKind::Memo => "memo",
        WorkObjectKind::Whiteboard => "whiteboard",
        WorkObjectKind::OfficeDoc => "office_doc",
        WorkObjectKind::Pdf => "pdf",
        WorkObjectKind::Space => "space",
    };
    format!("{prefix}:{object_id}")
}

impl LocalStore {
    /// Returns only Chats-list room IDs (`direct` and `group`) — strictly excluding temporary
    /// on-demand `RoomInterest` Space rooms (`updates`, `comments`, `discussion`) so opening
    /// a Space comment sheet never suppresses its Activity notifications (`ADR-0018`).
    pub fn chat_list_room_ids(&self) -> DomainResult<HashSet<alkemio_domain::RoomId>> {
        let conn = self.lock_read()?;
        let mut stmt = conn
            .prepare_cached("SELECT id FROM rooms WHERE kind IN ('direct', 'group')")
            .map_err(sql_err)?;
        let rows = stmt
            .query_map([], |r| r.get::<_, String>(0))
            .map_err(sql_err)?;
        let mut out = HashSet::new();
        for raw in rows {
            let s = raw.map_err(sql_err)?;
            if let Ok(uuid) = Uuid::parse_str(&s) {
                out.insert(alkemio_domain::RoomId(uuid));
            }
        }
        Ok(out)
    }

    pub fn replace_cached_spaces(&self, spaces: &[SpaceSummary]) -> DomainResult<()> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        tx.execute("DELETE FROM cached_spaces", [])
            .map_err(sql_err)?;
        let now = now_ms();
        {
            let mut stmt = tx
                .prepare_cached(
                    "INSERT INTO cached_spaces (space_id, summary_json, updated_at_ms)
                     VALUES (?1, ?2, ?3)",
                )
                .map_err(sql_err)?;
            for space in spaces {
                let json = serde_json::to_string(space).map_err(ser_err)?;
                stmt.execute(params![space.id.to_string(), json, now])
                    .map_err(sql_err)?;
            }
        }
        tx.commit().map_err(sql_err)?;
        Ok(())
    }

    pub fn list_cached_spaces(&self) -> DomainResult<Vec<SpaceSummary>> {
        let conn = self.lock_read()?;
        let pinned = self.list_pinned_space_ids_on(&conn)?;
        let mut stmt = conn
            .prepare_cached("SELECT summary_json FROM cached_spaces")
            .map_err(sql_err)?;
        let rows = stmt
            .query_map([], |r| r.get::<_, String>(0))
            .map_err(sql_err)?;
        let mut out = Vec::new();
        for raw in rows {
            let json = raw.map_err(sql_err)?;
            let Ok(mut summary) = serde_json::from_str::<SpaceSummary>(&json) else {
                continue;
            };
            summary.is_pinned_local = pinned.contains(&summary.id);
            out.push(summary);
        }
        out.sort_by(|a, b| {
            b.is_pinned_local
                .cmp(&a.is_pinned_local)
                .then_with(|| b.last_participated_at_ms.cmp(&a.last_participated_at_ms))
                .then_with(|| {
                    a.display_name
                        .to_lowercase()
                        .cmp(&b.display_name.to_lowercase())
                })
        });
        Ok(out)
    }

    pub fn set_space_pinned(&self, space_id: Uuid, pinned: bool) -> DomainResult<()> {
        let conn = self.lock()?;
        if pinned {
            conn.execute(
                "INSERT INTO pinned_spaces (space_id, pinned_at_ms)
                 VALUES (?1, ?2)
                 ON CONFLICT(space_id) DO UPDATE SET pinned_at_ms = excluded.pinned_at_ms",
                params![space_id.to_string(), now_ms()],
            )
            .map_err(sql_err)?;
        } else {
            conn.execute(
                "DELETE FROM pinned_spaces WHERE space_id = ?1",
                params![space_id.to_string()],
            )
            .map_err(sql_err)?;
        }
        Ok(())
    }

    pub fn list_pinned_space_ids(&self) -> DomainResult<HashSet<Uuid>> {
        let conn = self.lock_read()?;
        self.list_pinned_space_ids_on(&conn)
    }

    fn list_pinned_space_ids_on(&self, conn: &rusqlite::Connection) -> DomainResult<HashSet<Uuid>> {
        let mut stmt = conn
            .prepare_cached("SELECT space_id FROM pinned_spaces")
            .map_err(sql_err)?;
        let rows = stmt
            .query_map([], |r| r.get::<_, String>(0))
            .map_err(sql_err)?;
        let mut out = HashSet::new();
        for raw in rows {
            let s = raw.map_err(sql_err)?;
            if let Ok(id) = Uuid::parse_str(&s) {
                out.insert(id);
            }
        }
        Ok(out)
    }

    pub fn record_recent_work_item(&self, item: &ContinueWorkingItem) -> DomainResult<()> {
        let conn = self.lock()?;
        let key = work_item_key(item.kind, item.object_id);
        let json = serde_json::to_string(item).map_err(ser_err)?;
        conn.execute(
            "INSERT INTO recent_work_items (item_key, item_json, touched_at_ms)
             VALUES (?1, ?2, ?3)
             ON CONFLICT(item_key) DO UPDATE SET
               item_json = excluded.item_json,
               touched_at_ms = excluded.touched_at_ms",
            params![key, json, item.touched_at_ms],
        )
        .map_err(sql_err)?;
        // Keep non-draft history bounded to the 100 most recently touched items on device while
        // never evicting unfinished local drafts (`is_local_draft: true`).
        conn.execute(
            "DELETE FROM recent_work_items
             WHERE COALESCE(json_extract(item_json, '$.is_local_draft'), 0) = 0
               AND item_key NOT IN (
                 SELECT item_key FROM recent_work_items
                 WHERE COALESCE(json_extract(item_json, '$.is_local_draft'), 0) = 0
                 ORDER BY touched_at_ms DESC
                 LIMIT 100
               )",
            [],
        )
        .map_err(sql_err)?;
        Ok(())
    }

    pub fn list_recent_work_items(&self, limit: usize) -> DomainResult<Vec<ContinueWorkingItem>> {
        if limit == 0 {
            return Ok(Vec::new());
        }
        let conn = self.lock_read()?;
        let mut stmt = conn
            .prepare_cached(
                "SELECT item_json FROM recent_work_items
                 ORDER BY COALESCE(json_extract(item_json, '$.is_local_draft'), 0) DESC,
                          touched_at_ms DESC
                 LIMIT ?1",
            )
            .map_err(sql_err)?;
        let rows = stmt
            .query_map(params![limit as i64], |r| r.get::<_, String>(0))
            .map_err(sql_err)?;
        let mut out = Vec::new();
        for raw in rows {
            let json = raw.map_err(sql_err)?;
            if let Ok(parsed) = serde_json::from_str::<ContinueWorkingItem>(&json) {
                out.push(parsed);
            }
        }
        Ok(out)
    }

    pub fn get_space_lens_state(&self, space_id: Uuid) -> DomainResult<Option<SpaceLensState>> {
        let conn = self.lock_read()?;
        let raw: Option<String> = conn
            .prepare_cached("SELECT state_json FROM space_lens_state WHERE space_id = ?1")
            .map_err(sql_err)?
            .query_row(params![space_id.to_string()], |r| r.get(0))
            .optional()
            .map_err(sql_err)?;
        match raw {
            Some(json) => Ok(serde_json::from_str(&json).ok()),
            None => Ok(None),
        }
    }

    pub fn set_space_lens_state(&self, state: &SpaceLensState) -> DomainResult<()> {
        let conn = self.lock()?;
        let json = serde_json::to_string(state).map_err(ser_err)?;
        conn.execute(
            "INSERT INTO space_lens_state (space_id, state_json, updated_at_ms)
             VALUES (?1, ?2, ?3)
             ON CONFLICT(space_id) DO UPDATE SET
               state_json = excluded.state_json,
               updated_at_ms = excluded.updated_at_ms",
            params![state.space_id.to_string(), json, now_ms()],
        )
        .map_err(sql_err)?;
        Ok(())
    }

    /// Records known non-conversation room IDs (`updates`, `comments`, `discussion`) belonging to
    /// `space_id` so automatic Space-leave eviction can purge them without relying on
    /// `RoomSummary.context`.
    pub fn record_space_rooms(
        &self,
        space_id: Uuid,
        room_ids: &[alkemio_domain::RoomId],
    ) -> DomainResult<()> {
        if room_ids.is_empty() {
            return Ok(());
        }
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let sid = space_id.to_string();
        {
            let mut stmt = tx
                .prepare_cached(
                    "INSERT OR IGNORE INTO space_rooms (space_id, room_id) VALUES (?1, ?2)",
                )
                .map_err(sql_err)?;
            for rid in room_ids {
                stmt.execute(params![sid, rid.0.to_string()])
                    .map_err(sql_err)?;
            }
        }
        tx.commit().map_err(sql_err)?;
        Ok(())
    }

    /// Evicts all local Spaces cache state for `space_id` (`cached_spaces`, `pinned_spaces`,
    /// `space_lens_state`, `space_rooms`, and matching `recent_work_items`), plus local
    /// room/message/draft/outbox rows for any verified non-conversation rooms recorded in
    /// `space_rooms`, passed via `space_room_ids` (only if cached as non-conversation or in
    /// `space_rooms`), or cached with `summary_json.context.owning_space_id == space_id`.
    /// Strictly fail-closed: `direct`/`group` conversations and unverified unknown room IDs are
    /// never purged. Bumps `room_reset_epoch` when any room row is deleted.
    /// Returns `(evicted_room_ids, staged_outbox_media_paths)`.
    pub fn evict_space_local_state(
        &self,
        space_id: Uuid,
        space_room_ids: &[alkemio_domain::RoomId],
    ) -> DomainResult<(Vec<alkemio_domain::RoomId>, Vec<String>)> {
        let mut conn = self.lock()?;
        let tx = conn.transaction().map_err(sql_err)?;
        let sid = space_id.to_string();
        tx.execute(
            "DELETE FROM cached_spaces WHERE space_id = ?1",
            params![sid],
        )
        .map_err(sql_err)?;
        tx.execute(
            "DELETE FROM pinned_spaces WHERE space_id = ?1",
            params![sid],
        )
        .map_err(sql_err)?;
        tx.execute(
            "DELETE FROM space_lens_state WHERE space_id = ?1",
            params![sid],
        )
        .map_err(sql_err)?;
        tx.execute(
            "DELETE FROM recent_work_items
             WHERE json_extract(item_json, '$.space_id') = ?1
                OR json_extract(item_json, '$.object_id') = ?1",
            params![sid],
        )
        .map_err(sql_err)?;

        let mut registered_space_rooms: HashSet<alkemio_domain::RoomId> = HashSet::new();
        {
            let mut stmt = tx
                .prepare_cached("SELECT room_id FROM space_rooms WHERE space_id = ?1")
                .map_err(sql_err)?;
            let rows = stmt
                .query_map(params![sid], |r| r.get::<_, String>(0))
                .map_err(sql_err)?;
            for raw in rows {
                let s = raw.map_err(sql_err)?;
                if let Ok(u) = Uuid::parse_str(&s) {
                    registered_space_rooms.insert(alkemio_domain::RoomId(u));
                }
            }
        }
        tx.execute("DELETE FROM space_rooms WHERE space_id = ?1", params![sid])
            .map_err(sql_err)?;
        tx.execute(
            "DELETE FROM space_post_drafts WHERE space_id = ?1",
            params![sid],
        )
        .map_err(sql_err)?;
        tx.execute(
            "DELETE FROM watched_space_rooms WHERE space_id = ?1",
            params![sid],
        )
        .map_err(sql_err)?;

        let mut target_rooms: HashSet<alkemio_domain::RoomId> =
            space_room_ids.iter().copied().collect();
        target_rooms.extend(registered_space_rooms.iter().copied());
        {
            let mut stmt = tx
                .prepare_cached(
                    "SELECT id FROM rooms
                     WHERE kind NOT IN ('direct', 'group')
                       AND json_extract(summary_json, '$.context.owning_space_id') = ?1",
                )
                .map_err(sql_err)?;
            let rows = stmt
                .query_map(params![sid], |r| r.get::<_, String>(0))
                .map_err(sql_err)?;
            for raw in rows {
                let s = raw.map_err(sql_err)?;
                if let Ok(u) = Uuid::parse_str(&s) {
                    target_rooms.insert(alkemio_domain::RoomId(u));
                }
            }
        }

        let mut evicted_rooms = Vec::new();
        let mut staged_paths = Vec::new();
        let mut total_deleted_rooms = 0usize;
        for room_id in target_rooms {
            let room_key = room_id.0.to_string();
            let room_kind: Option<String> = tx
                .query_row(
                    "SELECT kind FROM rooms WHERE id = ?1",
                    params![room_key],
                    |r| r.get(0),
                )
                .optional()
                .map_err(sql_err)?;
            // Fail-closed: never evict Direct/Group chats, and never purge uncached/unknown room
            // IDs unless they were explicitly recorded in `space_rooms`.
            if matches!(room_kind.as_deref(), Some("direct" | "group")) {
                continue;
            }
            if room_kind.is_none() && !registered_space_rooms.contains(&room_id) {
                continue;
            }
            evicted_rooms.push(room_id);
            let (deleted_rooms, paths) = crate::purge_room_rows_on(&tx, &room_key)?;
            total_deleted_rooms += deleted_rooms;
            staged_paths.extend(paths);
        }
        tx.commit().map_err(sql_err)?;
        if total_deleted_rooms > 0 {
            self.room_reset_epoch
                .fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        }
        Ok((evicted_rooms, staged_paths))
    }

    // -------------------------------------------------------------------------
    // Durable Local Space Post / Response Drafts (`WP-M7-2`)
    // -------------------------------------------------------------------------

    pub fn upsert_post_draft(&self, draft: &SpacePostDraft) -> DomainResult<SpacePostDraft> {
        let conn = self.lock()?;
        // Core owns `publish_state` and `last_error`: never let a client save overwrite an
        // in-flight `Publishing` row (which would disable crash recovery and allow duplicate posts).
        let existing_raw: Option<String> = conn
            .prepare_cached("SELECT draft_json FROM space_post_drafts WHERE draft_id = ?1")
            .map_err(sql_err)?
            .query_row(params![draft.id.to_string()], |r| r.get(0))
            .optional()
            .map_err(sql_err)?;
        let mut stored = draft.clone();
        if let Some(raw) = existing_raw
            && let Ok(prev) = serde_json::from_str::<SpacePostDraft>(&raw)
        {
            if prev.publish_state == PostDraftPublishState::Publishing {
                return Err(alkemio_domain::DomainError::InvalidConfig(
                    "cannot edit a draft while it is being published".into(),
                ));
            }
            if stored.created_at_ms <= 0 {
                stored.created_at_ms = prev.created_at_ms;
            }
        }
        stored.publish_state = PostDraftPublishState::Draft;
        stored.last_error = None;
        let now = now_ms();
        if stored.created_at_ms <= 0 {
            stored.created_at_ms = now;
        }
        stored.updated_at_ms = now;
        let json = serde_json::to_string(&stored).map_err(ser_err)?;
        conn.execute(
            "INSERT INTO space_post_drafts (draft_id, space_id, parent_id, draft_json, updated_at_ms)
             VALUES (?1, ?2, ?3, ?4, ?5)
             ON CONFLICT(draft_id) DO UPDATE SET
               space_id = excluded.space_id,
               parent_id = excluded.parent_id,
               draft_json = excluded.draft_json,
               updated_at_ms = excluded.updated_at_ms",
            params![
                stored.id.to_string(),
                stored.space_id.to_string(),
                stored.parent_id.to_string(),
                json,
                stored.updated_at_ms,
            ],
        )
        .map_err(sql_err)?;
        Ok(stored)
    }

    /// Atomically claims an existing non-`Publishing` draft for a single explicit publish attempt,
    /// transitioning its persisted state to `Publishing` inside one write lock. Returns `None` if
    /// the draft does not exist or is already in `Publishing` state.
    pub fn try_claim_post_draft_for_publish(
        &self,
        draft_id: Uuid,
    ) -> DomainResult<Option<SpacePostDraft>> {
        let conn = self.lock()?;
        let raw: Option<String> = conn
            .prepare_cached("SELECT draft_json FROM space_post_drafts WHERE draft_id = ?1")
            .map_err(sql_err)?
            .query_row(params![draft_id.to_string()], |r| r.get(0))
            .optional()
            .map_err(sql_err)?;
        let Some(json) = raw else {
            return Ok(None);
        };
        let Ok(mut draft) = serde_json::from_str::<SpacePostDraft>(&json) else {
            return Ok(None);
        };
        if draft.publish_state == PostDraftPublishState::Publishing {
            return Ok(None);
        }
        draft.publish_state = PostDraftPublishState::Publishing;
        draft.last_error = None;
        draft.updated_at_ms = now_ms();
        let next_json = serde_json::to_string(&draft).map_err(ser_err)?;
        conn.execute(
            "UPDATE space_post_drafts SET draft_json = ?1, updated_at_ms = ?2 WHERE draft_id = ?3",
            params![next_json, draft.updated_at_ms, draft_id.to_string()],
        )
        .map_err(sql_err)?;
        Ok(Some(draft))
    }

    pub fn get_post_draft(&self, draft_id: Uuid) -> DomainResult<Option<SpacePostDraft>> {
        let conn = self.lock_read()?;
        let raw: Option<String> = conn
            .prepare_cached("SELECT draft_json FROM space_post_drafts WHERE draft_id = ?1")
            .map_err(sql_err)?
            .query_row(params![draft_id.to_string()], |r| r.get(0))
            .optional()
            .map_err(sql_err)?;
        match raw {
            Some(json) => Ok(serde_json::from_str(&json).ok()),
            None => Ok(None),
        }
    }

    pub fn list_post_drafts(&self, space_id: Option<Uuid>) -> DomainResult<Vec<SpacePostDraft>> {
        let conn = self.lock_read()?;
        let mut out = Vec::new();
        if let Some(sid) = space_id {
            let mut stmt = conn
                .prepare_cached(
                    "SELECT draft_json FROM space_post_drafts
                     WHERE space_id = ?1
                     ORDER BY updated_at_ms DESC",
                )
                .map_err(sql_err)?;
            let rows = stmt
                .query_map(params![sid.to_string()], |r| r.get::<_, String>(0))
                .map_err(sql_err)?;
            for raw in rows {
                let json = raw.map_err(sql_err)?;
                if let Ok(parsed) = serde_json::from_str::<SpacePostDraft>(&json) {
                    out.push(parsed);
                }
            }
        } else {
            let mut stmt = conn
                .prepare_cached(
                    "SELECT draft_json FROM space_post_drafts ORDER BY updated_at_ms DESC",
                )
                .map_err(sql_err)?;
            let rows = stmt
                .query_map([], |r| r.get::<_, String>(0))
                .map_err(sql_err)?;
            for raw in rows {
                let json = raw.map_err(sql_err)?;
                if let Ok(parsed) = serde_json::from_str::<SpacePostDraft>(&json) {
                    out.push(parsed);
                }
            }
        }
        Ok(out)
    }

    pub fn delete_post_draft(&self, draft_id: Uuid) -> DomainResult<bool> {
        let conn = self.lock()?;
        let affected = conn
            .execute(
                "DELETE FROM space_post_drafts WHERE draft_id = ?1",
                params![draft_id.to_string()],
            )
            .map_err(sql_err)?;
        Ok(affected > 0)
    }

    pub fn set_post_draft_publish_state(
        &self,
        draft_id: Uuid,
        state: PostDraftPublishState,
        last_error: Option<String>,
    ) -> DomainResult<Option<SpacePostDraft>> {
        let conn = self.lock()?;
        let raw: Option<String> = conn
            .prepare_cached("SELECT draft_json FROM space_post_drafts WHERE draft_id = ?1")
            .map_err(sql_err)?
            .query_row(params![draft_id.to_string()], |r| r.get(0))
            .optional()
            .map_err(sql_err)?;
        let Some(json) = raw else {
            return Ok(None);
        };
        let Ok(mut draft) = serde_json::from_str::<SpacePostDraft>(&json) else {
            return Ok(None);
        };
        draft.publish_state = state;
        draft.last_error = last_error;
        draft.updated_at_ms = now_ms();
        let next_json = serde_json::to_string(&draft).map_err(ser_err)?;
        conn.execute(
            "UPDATE space_post_drafts SET draft_json = ?1, updated_at_ms = ?2 WHERE draft_id = ?3",
            params![next_json, draft.updated_at_ms, draft_id.to_string()],
        )
        .map_err(sql_err)?;
        Ok(Some(draft))
    }

    /// Resets any drafts left in `Publishing` state across an unclean process crash back to
    /// `Failed` with an explicit user-review message so drafts are NEVER auto-published blindly.
    pub fn recover_interrupted_post_drafts(&self) -> DomainResult<usize> {
        let conn = self.lock()?;
        let mut stmt = conn
            .prepare_cached("SELECT draft_id, draft_json FROM space_post_drafts")
            .map_err(sql_err)?;
        let rows: Vec<(String, String)> = stmt
            .query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))
            .map_err(sql_err)?
            .filter_map(Result::ok)
            .collect();
        drop(stmt);
        let mut recovered = 0usize;
        for (id_str, json) in rows {
            if let Ok(mut draft) = serde_json::from_str::<SpacePostDraft>(&json)
                && draft.publish_state == PostDraftPublishState::Publishing
            {
                draft.publish_state = PostDraftPublishState::Failed;
                draft.last_error = Some(
                    "Publishing was interrupted before confirmation. Check the Space before retrying."
                        .into(),
                );
                draft.updated_at_ms = now_ms();
                let next_json = serde_json::to_string(&draft).map_err(ser_err)?;
                conn.execute(
                    "UPDATE space_post_drafts SET draft_json = ?1, updated_at_ms = ?2 WHERE draft_id = ?3",
                    params![next_json, draft.updated_at_ms, id_str],
                )
                .map_err(sql_err)?;
                recovered += 1;
            }
        }
        Ok(recovered)
    }

    // -------------------------------------------------------------------------
    // Watched Space Rooms (`WP-M7-2`)
    // -------------------------------------------------------------------------

    pub fn set_room_watched(
        &self,
        room_id: RoomId,
        space_id: Uuid,
        kind: RoomKind,
        title: &str,
        watched: bool,
    ) -> DomainResult<()> {
        let conn = self.lock()?;
        if watched {
            let kind_str = match kind {
                RoomKind::Direct => "direct",
                RoomKind::Group => "group",
                RoomKind::Updates => "updates",
                RoomKind::Comments => "comments",
                RoomKind::Discussion => "discussion",
            };
            conn.execute(
                "INSERT INTO watched_space_rooms (room_id, space_id, kind, title, watched_at_ms)
                 VALUES (?1, ?2, ?3, ?4, ?5)
                 ON CONFLICT(room_id) DO UPDATE SET
                   space_id = excluded.space_id,
                   kind = excluded.kind,
                   title = excluded.title,
                   watched_at_ms = excluded.watched_at_ms",
                params![
                    room_id.0.to_string(),
                    space_id.to_string(),
                    kind_str,
                    title.trim(),
                    now_ms(),
                ],
            )
            .map_err(sql_err)?;
        } else {
            conn.execute(
                "DELETE FROM watched_space_rooms WHERE room_id = ?1",
                params![room_id.0.to_string()],
            )
            .map_err(sql_err)?;
        }
        Ok(())
    }

    pub fn is_room_watched(&self, room_id: RoomId) -> DomainResult<bool> {
        let conn = self.lock_read()?;
        let found: Option<i64> = conn
            .prepare_cached("SELECT 1 FROM watched_space_rooms WHERE room_id = ?1")
            .map_err(sql_err)?
            .query_row(params![room_id.0.to_string()], |r| r.get(0))
            .optional()
            .map_err(sql_err)?;
        Ok(found.is_some())
    }

    pub fn list_watched_space_rooms(
        &self,
        space_id: Option<Uuid>,
    ) -> DomainResult<Vec<WatchedSpaceRoom>> {
        let conn = self.lock_read()?;
        let parse_row = |r: &rusqlite::Row<'_>| -> rusqlite::Result<Option<WatchedSpaceRoom>> {
            let room_raw: String = r.get(0)?;
            let space_raw: String = r.get(1)?;
            let kind_raw: String = r.get(2)?;
            let title: String = r.get(3)?;
            let watched_at_ms: i64 = r.get(4)?;
            let (Ok(ru), Ok(su)) = (Uuid::parse_str(&room_raw), Uuid::parse_str(&space_raw)) else {
                return Ok(None);
            };
            let kind = match kind_raw.as_str() {
                "updates" => RoomKind::Updates,
                "comments" => RoomKind::Comments,
                "discussion" => RoomKind::Discussion,
                "group" => RoomKind::Group,
                _ => RoomKind::Direct,
            };
            Ok(Some(WatchedSpaceRoom {
                room_id: RoomId(ru),
                space_id: su,
                kind,
                title,
                watched_at_ms,
            }))
        };
        let mut out = Vec::new();
        if let Some(sid) = space_id {
            let mut stmt = conn
                .prepare_cached(
                    "SELECT room_id, space_id, kind, title, watched_at_ms
                     FROM watched_space_rooms
                     WHERE space_id = ?1
                     ORDER BY watched_at_ms DESC",
                )
                .map_err(sql_err)?;
            let rows = stmt
                .query_map(params![sid.to_string()], parse_row)
                .map_err(sql_err)?;
            for row in rows {
                if let Some(item) = row.map_err(sql_err)? {
                    out.push(item);
                }
            }
        } else {
            let mut stmt = conn
                .prepare_cached(
                    "SELECT room_id, space_id, kind, title, watched_at_ms
                     FROM watched_space_rooms
                     ORDER BY watched_at_ms DESC",
                )
                .map_err(sql_err)?;
            let rows = stmt.query_map([], parse_row).map_err(sql_err)?;
            for row in rows {
                if let Some(item) = row.map_err(sql_err)? {
                    out.push(item);
                }
            }
        }
        Ok(out)
    }

    // -------------------------------------------------------------------------
    // Persisted Opened/Resolved Activity Items (`WP-M7-2`)
    // Distinct from bulk `is_read` so "Mark all as read" clears unread dots only
    // while explicitly opening a personal mention persists across restarts.
    // -------------------------------------------------------------------------

    pub fn mark_activity_item_opened(
        &self,
        notification_id: Uuid,
        opened: bool,
    ) -> DomainResult<()> {
        // Match `server-go`'s 90-day notification inbox retention so this local table stays bounded.
        const RETENTION_MS: i64 = 90 * 24 * 60 * 60 * 1_000;
        let conn = self.lock()?;
        let now = now_ms();
        if opened {
            conn.execute(
                "INSERT INTO opened_activity_items (notification_id, opened_at_ms)
                 VALUES (?1, ?2)
                 ON CONFLICT(notification_id) DO UPDATE SET opened_at_ms = excluded.opened_at_ms",
                params![notification_id.to_string(), now],
            )
            .map_err(sql_err)?;
            let cutoff = now.saturating_sub(RETENTION_MS);
            let _ = conn.execute(
                "DELETE FROM opened_activity_items WHERE opened_at_ms < ?1",
                params![cutoff],
            );
        } else {
            conn.execute(
                "DELETE FROM opened_activity_items WHERE notification_id = ?1",
                params![notification_id.to_string()],
            )
            .map_err(sql_err)?;
        }
        Ok(())
    }

    pub fn list_opened_activity_item_ids(&self) -> DomainResult<HashSet<Uuid>> {
        let conn = self.lock_read()?;
        let mut stmt = conn
            .prepare_cached("SELECT notification_id FROM opened_activity_items")
            .map_err(sql_err)?;
        let rows = stmt
            .query_map([], |r| r.get::<_, String>(0))
            .map_err(sql_err)?;
        let mut out = HashSet::new();
        for raw in rows {
            let s = raw.map_err(sql_err)?;
            if let Ok(id) = Uuid::parse_str(&s) {
                out.insert(id);
            }
        }
        Ok(out)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use alkemio_domain::{RoomCapabilities, RoomId, RoomKind, SpaceKind, SpaceStatus};
    use tempfile::tempdir;

    #[test]
    fn chat_list_room_ids_excludes_temporary_space_rooms() {
        let dir = tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let dm = RoomId(Uuid::new_v4());
        let grp = RoomId(Uuid::new_v4());
        let comments = RoomId(Uuid::new_v4());
        let updates = RoomId(Uuid::new_v4());

        for (rid, kind) in [
            (dm, RoomKind::Direct),
            (grp, RoomKind::Group),
            (comments, RoomKind::Comments),
            (updates, RoomKind::Updates),
        ] {
            let summary = alkemio_domain::RoomSummary {
                id: rid,
                matrix_room_id: format!("!{}:alkem.io", rid.0),
                kind,
                title: "Room".into(),
                topic: None,
                avatar_mxc: None,
                avatar_monogram: "R".into(),
                avatar_color_index: 0,
                unread_count: 0,
                highlight_count: 0,
                last_message_id: None,
                last_message_preview: None,
                last_message_ts_ms: None,
                typing_actors: Vec::new(),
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
                active_call_participants: Vec::new(),
                active_call_memberships: Vec::new(),
                folder_ids: Vec::new(),
                context: None,
                capabilities: RoomCapabilities::default(),
            };
            store.upsert_room(&summary).unwrap();
        }

        let chats = store.chat_list_room_ids().unwrap();
        assert!(chats.contains(&dm));
        assert!(chats.contains(&grp));
        assert!(!chats.contains(&comments));
        assert!(!chats.contains(&updates));
    }

    #[test]
    fn spaces_cache_pins_recents_and_lens_state_roundtrip() {
        let dir = tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let s1 = Uuid::new_v4();
        let s2 = Uuid::new_v4();
        let mk = |id, name: &str| SpaceSummary {
            id,
            parent_id: None,
            parent_title: None,
            handle: name.to_lowercase(),
            display_name: name.into(),
            tagline: None,
            url: None,
            kind: SpaceKind::Space,
            status: SpaceStatus::Active,
            depth: 0,
            audience: None,
            member_count: Some(10),
            current_stage_name: Some("Discover".into()),
            avatar_monogram: "C".into(),
            avatar_color_index: 1,
            is_pinned_local: false,
            last_participated_at_ms: Some(100),
        };
        store
            .replace_cached_spaces(&[mk(s1, "Alpha"), mk(s2, "Zeta")])
            .unwrap();
        store.set_space_pinned(s2, true).unwrap();
        let listed = store.list_cached_spaces().unwrap();
        assert_eq!(listed[0].id, s2);
        assert!(listed[0].is_pinned_local);
        assert_eq!(listed[1].id, s1);

        let lens = SpaceLensState {
            space_id: s2,
            active_stage_id: Some(Uuid::new_v4()),
            active_post_id: Some(Uuid::new_v4()),
            active_response_id: None,
            welcomed_at_ms: Some(12345),
            updated_at_ms: 12345,
        };
        store.set_space_lens_state(&lens).unwrap();
        assert_eq!(store.get_space_lens_state(s2).unwrap(), Some(lens));

        let recent = ContinueWorkingItem {
            object_id: Uuid::new_v4(),
            kind: WorkObjectKind::Memo,
            title: "Spec".into(),
            space_id: Some(s2),
            space_title: Some("Zeta".into()),
            is_local_draft: false,
            touched_at_ms: 999,
        };
        store.record_recent_work_item(&recent).unwrap();
        assert_eq!(store.list_recent_work_items(5).unwrap(), vec![recent]);
    }

    #[test]
    fn releasing_space_room_interest_never_triggers_departure_or_wipes_drafts() {
        use crate::GuardedRoomSyncOutcome;
        use alkemio_domain::MessageId;

        let dir = tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let dm = RoomId(Uuid::new_v4());
        let comments = RoomId(Uuid::new_v4());

        let mk_room = |rid: RoomId, kind: RoomKind| alkemio_domain::RoomSummary {
            id: rid,
            matrix_room_id: format!("!{}:alkem.io", rid.0),
            kind,
            title: "Room".into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: "R".into(),
            avatar_color_index: 0,
            unread_count: 0,
            highlight_count: 0,
            last_message_id: None,
            last_message_preview: None,
            last_message_ts_ms: None,
            typing_actors: Vec::new(),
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
            active_call_participants: Vec::new(),
            active_call_memberships: Vec::new(),
            folder_ids: Vec::new(),
            context: None,
            capabilities: RoomCapabilities::default(),
        };

        let dm_summary = mk_room(dm, RoomKind::Direct);
        let comments_summary = mk_room(comments, RoomKind::Comments);
        store.upsert_room(&dm_summary).unwrap();
        store.upsert_room(&comments_summary).unwrap();

        let thread_root = MessageId(Uuid::new_v4());
        store
            .save_thread_draft(comments, thread_root, "Unfinished comment reply")
            .unwrap();

        // Next sync tick after `release_room_interest(comments)` only reports the DM room.
        let departing = store
            .list_departing_room_ids(std::slice::from_ref(&dm_summary))
            .unwrap();
        assert!(departing.is_empty());

        let outcome = store
            .try_sync_rooms_fenced_with_guarded_departures(
                std::slice::from_ref(&dm_summary),
                &HashSet::new(),
                &HashSet::new(),
            )
            .unwrap();
        assert_eq!(outcome, GuardedRoomSyncOutcome::Committed(Vec::new()));

        // Comments room and its thread draft survive intact without entering the Chats list.
        assert!(store.get_room(comments).unwrap().is_some());
        assert_eq!(
            store.get_thread_draft(comments, thread_root).unwrap(),
            Some("Unfinished comment reply".to_string())
        );
        let chats = store.chat_list_room_ids().unwrap();
        assert!(chats.contains(&dm));
        assert!(!chats.contains(&comments));
    }

    #[test]
    fn recent_work_items_cap_never_evicts_local_drafts() {
        let dir = tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let draft = ContinueWorkingItem {
            object_id: Uuid::new_v4(),
            kind: WorkObjectKind::Response,
            title: "Important draft".into(),
            space_id: None,
            space_title: None,
            is_local_draft: true,
            touched_at_ms: 1,
        };
        store.record_recent_work_item(&draft).unwrap();
        for i in 0..105i64 {
            store
                .record_recent_work_item(&ContinueWorkingItem {
                    object_id: Uuid::new_v4(),
                    kind: WorkObjectKind::Post,
                    title: format!("Post {i}"),
                    space_id: None,
                    space_title: None,
                    is_local_draft: false,
                    touched_at_ms: 100 + i,
                })
                .unwrap();
        }
        let items = store.list_recent_work_items(120).unwrap();
        assert_eq!(items.len(), 101);
        assert_eq!(items[0], draft);
    }

    #[test]
    fn evict_space_local_state_purges_space_caches_and_content_rooms_only() {
        let dir = tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let space_a = Uuid::new_v4();
        let space_b = Uuid::new_v4();
        let dm = RoomId(Uuid::new_v4());
        let updates = RoomId(Uuid::new_v4());
        let comments = RoomId(Uuid::new_v4());

        for (rid, kind) in [
            (dm, RoomKind::Direct),
            (updates, RoomKind::Updates),
            (comments, RoomKind::Comments),
        ] {
            store
                .upsert_room(&alkemio_domain::RoomSummary {
                    id: rid,
                    matrix_room_id: format!("!{}:alkem.io", rid.0),
                    kind,
                    title: "R".into(),
                    topic: None,
                    avatar_mxc: None,
                    avatar_monogram: "R".into(),
                    avatar_color_index: 0,
                    unread_count: 0,
                    highlight_count: 0,
                    last_message_id: None,
                    last_message_preview: None,
                    last_message_ts_ms: None,
                    typing_actors: Vec::new(),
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
                    active_call_participants: Vec::new(),
                    active_call_memberships: Vec::new(),
                    folder_ids: Vec::new(),
                    context: None,
                    capabilities: RoomCapabilities::default(),
                })
                .unwrap();
        }
        store
            .save_draft(&alkemio_domain::Draft {
                room_id: comments,
                text: "unfinished comment".into(),
                reply_to_message_id: None,
                thread_root_id: None,
                editing_message_id: None,
                updated_at_ms: 10,
            })
            .unwrap();
        store
            .save_draft(&alkemio_domain::Draft {
                room_id: dm,
                text: "keep dm draft".into(),
                reply_to_message_id: None,
                thread_root_id: None,
                editing_message_id: None,
                updated_at_ms: 10,
            })
            .unwrap();

        let make_space = |id: Uuid, name: &str| SpaceSummary {
            id,
            handle: name.to_lowercase(),
            display_name: name.into(),
            kind: SpaceKind::Space,
            status: SpaceStatus::Active,
            member_count: Some(5),
            ..SpaceSummary::default()
        };
        store
            .replace_cached_spaces(&[make_space(space_a, "Alpha"), make_space(space_b, "Beta")])
            .unwrap();
        store.set_space_pinned(space_a, true).unwrap();
        store.set_space_pinned(space_b, true).unwrap();
        store
            .set_space_lens_state(&SpaceLensState {
                space_id: space_a,
                active_stage_id: None,
                active_post_id: None,
                active_response_id: None,
                welcomed_at_ms: Some(123),
                updated_at_ms: 123,
            })
            .unwrap();
        store
            .record_recent_work_item(&ContinueWorkingItem {
                object_id: Uuid::new_v4(),
                kind: WorkObjectKind::Post,
                title: "Alpha Post".into(),
                space_id: Some(space_a),
                space_title: Some("Alpha".into()),
                is_local_draft: true,
                touched_at_ms: 50,
            })
            .unwrap();
        store
            .record_recent_work_item(&ContinueWorkingItem {
                object_id: Uuid::new_v4(),
                kind: WorkObjectKind::Post,
                title: "Beta Post".into(),
                space_id: Some(space_b),
                space_title: Some("Beta".into()),
                is_local_draft: false,
                touched_at_ms: 40,
            })
            .unwrap();

        // Evict space_a (intentionally passing `dm` too to prove DMs are protected!).
        let (evicted_rooms, _) = store
            .evict_space_local_state(space_a, &[updates, comments, dm])
            .unwrap();
        assert!(evicted_rooms.contains(&updates));
        assert!(evicted_rooms.contains(&comments));
        assert!(!evicted_rooms.contains(&dm));

        let remaining_spaces = store.list_cached_spaces().unwrap();
        assert_eq!(remaining_spaces.len(), 1);
        assert_eq!(remaining_spaces[0].id, space_b);
        assert!(!store.list_pinned_space_ids().unwrap().contains(&space_a));
        assert!(store.list_pinned_space_ids().unwrap().contains(&space_b));
        assert!(store.get_space_lens_state(space_a).unwrap().is_none());
        let recents = store.list_recent_work_items(10).unwrap();
        assert_eq!(recents.len(), 1);
        assert_eq!(recents[0].space_id, Some(space_b));

        // Space content rooms & drafts are gone; DM room & draft remain intact.
        assert!(store.get_room(updates).unwrap().is_none());
        assert!(store.get_room(comments).unwrap().is_none());
        assert!(store.get_draft(comments).unwrap().is_none());
        assert!(store.get_room(dm).unwrap().is_some());
        assert_eq!(
            store.get_draft(dm).unwrap().map(|d| d.text),
            Some("keep dm draft".into())
        );

        // Verify automatic `space_rooms` eviction with empty explicit room list (`&[]`),
        // `room_reset_epoch` bump, and fail-closed protection for uncached unknown room IDs!
        let space_c = Uuid::new_v4();
        let auto_room = RoomId(Uuid::new_v4());
        let unknown_uncached_dm = RoomId(Uuid::new_v4());
        store
            .upsert_room(&alkemio_domain::RoomSummary {
                id: auto_room,
                matrix_room_id: format!("!{}:alkem.io", auto_room.0),
                kind: RoomKind::Comments,
                title: "Auto Comments".into(),
                topic: None,
                avatar_mxc: None,
                avatar_monogram: "A".into(),
                avatar_color_index: 0,
                unread_count: 0,
                highlight_count: 0,
                last_message_id: None,
                last_message_preview: None,
                last_message_ts_ms: None,
                typing_actors: Vec::new(),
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
                active_call_participants: Vec::new(),
                active_call_memberships: Vec::new(),
                folder_ids: Vec::new(),
                context: None,
                capabilities: RoomCapabilities::default(),
            })
            .unwrap();
        store
            .save_draft(&alkemio_domain::Draft {
                room_id: auto_room,
                text: "auto comment draft".into(),
                reply_to_message_id: None,
                thread_root_id: None,
                editing_message_id: None,
                updated_at_ms: 20,
            })
            .unwrap();
        store
            .save_draft(&alkemio_domain::Draft {
                room_id: unknown_uncached_dm,
                text: "uncached dm draft must survive".into(),
                reply_to_message_id: None,
                thread_root_id: None,
                editing_message_id: None,
                updated_at_ms: 21,
            })
            .unwrap();
        store.record_space_rooms(space_c, &[auto_room]).unwrap();

        let epoch_before = store
            .room_reset_epoch_handle()
            .load(std::sync::atomic::Ordering::SeqCst);
        // Empty explicit list `&[]` still finds `auto_room` via `space_rooms`; passing
        // `unknown_uncached_dm` is rejected fail-closed because its room kind is unknown and it
        // is not in `space_rooms`.
        let (auto_evicted, _) = store
            .evict_space_local_state(space_c, &[unknown_uncached_dm])
            .unwrap();
        let epoch_after = store
            .room_reset_epoch_handle()
            .load(std::sync::atomic::Ordering::SeqCst);
        assert_eq!(auto_evicted, vec![auto_room]);
        assert!(epoch_after > epoch_before);
        assert!(store.get_room(auto_room).unwrap().is_none());
        assert!(store.get_draft(auto_room).unwrap().is_none());
        assert_eq!(
            store
                .get_draft(unknown_uncached_dm)
                .unwrap()
                .map(|d| d.text),
            Some("uncached dm draft must survive".into())
        );

        // Verify `invalidate_cached_media` deletes indexed row & file on disk.
        let key = "alkemio-pdf://test/doc.pdf";
        let path = store
            .put_cached_media(key, alkemio_domain::MediaVariant::Original, b"%PDF-1.7")
            .unwrap();
        assert!(path.exists());
        assert!(
            store
                .invalidate_cached_media(key, alkemio_domain::MediaVariant::Original)
                .unwrap()
        );
        assert!(!path.exists());
        assert!(
            store
                .get_cached_media(key, alkemio_domain::MediaVariant::Original)
                .unwrap()
                .is_none()
        );
        assert!(
            !store
                .invalidate_cached_media(key, alkemio_domain::MediaVariant::Original)
                .unwrap()
        );
    }

    #[test]
    fn post_drafts_and_watched_rooms_roundtrip_crash_recovery_and_eviction() {
        use alkemio_domain::PostDraftKind;

        let dir = tempdir().unwrap();
        let store = LocalStore::open(dir.path(), 1024 * 1024).unwrap();
        let space_a = Uuid::new_v4();
        let space_b = Uuid::new_v4();
        let draft_a = SpacePostDraft {
            id: Uuid::new_v4(),
            space_id: space_a,
            parent_id: space_a,
            kind: PostDraftKind::Memo,
            title: "Coastal flood checklist".into(),
            initial_markdown: Some("# Checklist\n- Pump readiness".into()),
            ..SpacePostDraft::default()
        };
        let draft_b = SpacePostDraft {
            id: Uuid::new_v4(),
            space_id: space_b,
            parent_id: space_b,
            kind: PostDraftKind::Link,
            title: "EU Water Directive".into(),
            link_url: Some("https://example.org/water".into()),
            ..SpacePostDraft::default()
        };

        store.upsert_post_draft(&draft_a).unwrap();
        store.upsert_post_draft(&draft_b).unwrap();
        assert_eq!(store.list_post_drafts(None).unwrap().len(), 2);
        assert_eq!(store.list_post_drafts(Some(space_a)).unwrap().len(), 1);

        // Simulate unclean shutdown mid-publish: recover marks Failed (never auto-retries).
        store
            .set_post_draft_publish_state(draft_a.id, PostDraftPublishState::Publishing, None)
            .unwrap();
        assert_eq!(store.recover_interrupted_post_drafts().unwrap(), 1);
        let recovered = store.get_post_draft(draft_a.id).unwrap().unwrap();
        assert_eq!(recovered.publish_state, PostDraftPublishState::Failed);
        assert!(recovered.last_error.is_some());

        // Watched rooms round-trip & filter by space.
        let room_a = RoomId(Uuid::new_v4());
        let room_b = RoomId(Uuid::new_v4());
        store
            .set_room_watched(room_a, space_a, RoomKind::Updates, "Updates", true)
            .unwrap();
        store
            .set_room_watched(room_b, space_b, RoomKind::Comments, "Comments", true)
            .unwrap();
        assert!(store.is_room_watched(room_a).unwrap());
        assert_eq!(
            store.list_watched_space_rooms(Some(space_a)).unwrap().len(),
            1
        );

        // Evicting space_a purges space_a's drafts & watched rooms while preserving space_b.
        store.evict_space_local_state(space_a, &[]).unwrap();
        assert!(store.get_post_draft(draft_a.id).unwrap().is_none());
        assert!(store.get_post_draft(draft_b.id).unwrap().is_some());
        assert!(!store.is_room_watched(room_a).unwrap());
        assert!(store.is_room_watched(room_b).unwrap());
    }
}
