// SPDX-License-Identifier: EUPL-1.2

use std::collections::HashSet;

use alkemio_domain::{
    ContinueWorkingItem, DomainResult, SpaceLensState, SpaceSummary, WorkObjectKind,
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
            let mut summary: SpaceSummary = serde_json::from_str(&json).map_err(ser_err)?;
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
        // Keep bounded to the 100 most recently touched items on device.
        conn.execute(
            "DELETE FROM recent_work_items WHERE item_key NOT IN (
                SELECT item_key FROM recent_work_items ORDER BY touched_at_ms DESC LIMIT 100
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
                "SELECT item_json FROM recent_work_items ORDER BY touched_at_ms DESC LIMIT ?1",
            )
            .map_err(sql_err)?;
        let rows = stmt
            .query_map(params![limit as i64], |r| r.get::<_, String>(0))
            .map_err(sql_err)?;
        let mut out = Vec::new();
        for raw in rows {
            let json = raw.map_err(sql_err)?;
            out.push(serde_json::from_str(&json).map_err(ser_err)?);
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
            Some(json) => Ok(Some(serde_json::from_str(&json).map_err(ser_err)?)),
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
}
