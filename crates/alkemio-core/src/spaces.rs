// SPDX-License-Identifier: EUPL-1.2

use std::sync::atomic::Ordering;

use alkemio_domain::{
    AlkemioLinkTarget, CachedPdfDocument, ChatFilter, ContinueWorkingItem, DocumentId,
    DocumentKind, DomainError, DomainResult, LocalUrlClassification, MediaVariant, MessageId,
    PostItem, PostOrder, PostPage, ResolvedDocumentTarget, RoomId, RoomKind,
    RoomMessageContextPage, SpaceActivityItem, SpaceActivityPage, SpaceDetail, SpaceLensState,
    SpaceMemberPage, SpaceSummary, WopiDocumentSession, WorkObjectKind, classify_local_alkemio_url,
    merge_continue_working_items,
};
use uuid::Uuid;

use crate::MessengerEngine;

fn activity_to_continue_working(entry: SpaceActivityItem) -> Option<ContinueWorkingItem> {
    let object_id = entry.subject_id?;
    let title = entry.subject_title?.trim().to_string();
    if title.is_empty() {
        return None;
    }
    let kind = match entry
        .subject_type
        .as_deref()
        .unwrap_or_default()
        .to_ascii_lowercase()
        .as_str()
    {
        "post" => WorkObjectKind::Post,
        "document" => match entry.subject_doc_type {
            Some(DocumentKind::Whiteboard) => WorkObjectKind::Whiteboard,
            Some(DocumentKind::Memo) => WorkObjectKind::Memo,
            Some(doc_type) if doc_type.is_office_wopi() => WorkObjectKind::OfficeDoc,
            Some(DocumentKind::Pdf) => WorkObjectKind::Pdf,
            _ => return None,
        },
        "space" => WorkObjectKind::Space,
        _ => return None,
    };
    Some(ContinueWorkingItem {
        object_id,
        kind,
        title,
        space_id: entry.space_id,
        space_title: entry.space_title,
        is_local_draft: false,
        touched_at_ms: entry.created_at_ms,
    })
}

impl MessengerEngine {
    /// Acquires a ref-counted on-demand Sliding Sync `RoomInterest` for a Space Updates or Post
    /// Comments room (`ADR-0018`). Returns a globally monotonic opaque lease ID to pass to
    /// `release_room_interest` when the view closes. Lease IDs never reset across sessions, so
    /// late releases from a prior session are guaranteed no-ops.
    pub async fn acquire_room_interest(
        &self,
        room_id: RoomId,
        kind: RoomKind,
    ) -> DomainResult<u64> {
        if kind.is_conversation() {
            return Err(DomainError::InvalidConfig(
                "room interest is reserved for non-conversation Space/comment rooms".into(),
            ));
        }
        let rt = self.require_runtime().await?;
        let lease_id = self
            .next_room_interest_lease
            .fetch_add(1, Ordering::Relaxed);
        // Both `room_interest_leases` and `MatrixAdapter::acquire_room_interest` are synchronous,
        // so dropping the caller future can never desync the lease map and Matrix ref-count.
        {
            let mut leases = rt
                .room_interest_leases
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            rt.matrix.acquire_room_interest(room_id, kind);
            leases.insert(lease_id, room_id);
        }
        Ok(lease_id)
    }

    /// Releases a previously acquired `RoomInterest` lease (idempotent if already released or
    /// if the session changed). Uses a synchronous `try_read` fast-path so cancelled caller
    /// futures (e.g. Kotlin coroutines / Swift Tasks cancelled on view teardown) still release
    /// without suspending.
    pub async fn release_room_interest(&self, lease_id: u64) -> DomainResult<()> {
        let rt_opt = if let Ok(guard) = self.runtime.try_read() {
            guard.clone()
        } else {
            self.runtime.read().await.clone()
        };
        let Some(rt) = rt_opt else {
            return Ok(());
        };
        let mut leases = rt
            .room_interest_leases
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        if let Some(room_id) = leases.remove(&lease_id) {
            rt.matrix.release_room_interest(room_id);
        }
        Ok(())
    }

    /// Atomically binds a named UI slot (e.g. `"main"`, `"wopi:<docId>"`, `"memo:<docId>"`) to
    /// an on-demand `RoomInterest` (or releases it when `room_id` is `None`).
    /// Eliminates per-client lease-ID bookkeeping, mid-flight races, and forgotten releases.
    pub async fn set_room_interest_slot(
        &self,
        slot: &str,
        room_id: Option<RoomId>,
        kind: RoomKind,
    ) -> DomainResult<()> {
        let slot_key = slot.trim();
        if slot_key.is_empty() {
            return Err(DomainError::InvalidConfig(
                "room interest slot key cannot be empty".into(),
            ));
        }
        if room_id.is_some() && kind.is_conversation() {
            return Err(DomainError::InvalidConfig(
                "room interest is reserved for non-conversation Space/comment rooms".into(),
            ));
        }
        let rt_opt = if room_id.is_none() {
            if let Ok(guard) = self.runtime.try_read() {
                guard.clone()
            } else {
                self.runtime.read().await.clone()
            }
        } else {
            Some(self.require_runtime().await?)
        };
        let Some(rt) = rt_opt else {
            return Ok(());
        };

        let mut slots = rt
            .room_interest_slots
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        let mut leases = rt
            .room_interest_leases
            .lock()
            .unwrap_or_else(|e| e.into_inner());

        if let Some((prev_room, _)) = slots.get(slot_key)
            && Some(*prev_room) == room_id
        {
            return Ok(());
        }
        if let Some((_, prev_lease_id)) = slots.remove(slot_key)
            && let Some(prev_room) = leases.remove(&prev_lease_id)
        {
            rt.matrix.release_room_interest(prev_room);
        }
        if let Some(next_room) = room_id {
            let lease_id = self
                .next_room_interest_lease
                .fetch_add(1, Ordering::Relaxed);
            rt.matrix.acquire_room_interest(next_room, kind);
            leases.insert(lease_id, next_room);
            slots.insert(slot_key.to_string(), (next_room, lease_id));
        }
        Ok(())
    }

    /// Atomically clears every named `RoomInterest` slot across ALL open windows and releases all
    /// their leases. Intended for sign-out, account switch, or full session reset; individual
    /// views/windows closing must release only their own slot via
    /// `set_room_interest_slot(slot, None, ...)`.
    pub async fn clear_all_room_interest_slots(&self) -> DomainResult<()> {
        let rt_opt = if let Ok(guard) = self.runtime.try_read() {
            guard.clone()
        } else {
            self.runtime.read().await.clone()
        };
        let Some(rt) = rt_opt else {
            return Ok(());
        };
        let mut slots = rt
            .room_interest_slots
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        let mut leases = rt
            .room_interest_leases
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        for (_, (_, lease_id)) in slots.drain() {
            if let Some(room_id) = leases.remove(&lease_id) {
                rt.matrix.release_room_interest(room_id);
            }
        }
        Ok(())
    }

    /// Fetches surrounding timeline context around a specific Matrix event via
    /// `GET /_matrix/client/v3/rooms/{roomId}/context/{eventId}?limit={limit}` for sub-second
    /// notification deep-linking to older comments (`ADR-0018`).
    ///
    /// Returns the chronological slice + `start_token`/`end_token` directly without mutating the
    /// contiguous local SQLite timeline cache (avoiding unmarked gaps or overwriting local edits
    /// and redactions).
    pub async fn fetch_room_message_context(
        &self,
        room_id: RoomId,
        event_id: MessageId,
        limit: u32,
    ) -> DomainResult<RoomMessageContextPage> {
        let rt = self.require_runtime().await?;
        rt.matrix.fetch_room_context(room_id, event_id, limit).await
    }

    /// Refreshes all Spaces the viewer belongs to from GraphQL, updates the SQLite cache,
    /// automatically evicts local state/pins/lens/rooms for any departed Space, and overlays
    /// local pin status.
    pub async fn list_my_spaces(&self) -> DomainResult<Vec<SpaceSummary>> {
        let rt = self.require_runtime().await?;
        let previous = rt.store.list_cached_spaces().unwrap_or_default();
        let mut spaces = rt.graphql.list_my_spaces().await?;
        let current_ids: std::collections::HashSet<Uuid> = spaces.iter().map(|s| s.id).collect();
        for old in previous {
            if !current_ids.contains(&old.id) {
                let _ = self.evict_space_local_state(old.id, &[]).await;
            }
        }
        rt.store.replace_cached_spaces(&spaces)?;
        let pinned = rt.store.list_pinned_space_ids()?;
        for space in &mut spaces {
            space.is_pinned_local = pinned.contains(&space.id);
        }
        spaces.sort_by(|a, b| {
            b.is_pinned_local
                .cmp(&a.is_pinned_local)
                .then_with(|| b.last_participated_at_ms.cmp(&a.last_participated_at_ms))
                .then_with(|| {
                    a.display_name
                        .to_lowercase()
                        .cmp(&b.display_name.to_lowercase())
                })
        });
        Ok(spaces)
    }

    /// Reads cached Spaces synchronously from SQLite for instant cold-start rendering & `⌘K`.
    pub fn cached_spaces(&self) -> DomainResult<Vec<SpaceSummary>> {
        self.require_store()?.list_cached_spaces()
    }

    /// Evicts all local caches, pins, lens state, recent work items, non-conversation rooms/drafts,
    /// and active `RoomInterest` slots associated with a departed or inaccessible Space.
    pub async fn evict_space_local_state(
        &self,
        space_id: Uuid,
        space_room_ids: &[RoomId],
    ) -> DomainResult<()> {
        let rt_opt = if let Ok(guard) = self.runtime.try_read() {
            guard.clone()
        } else {
            self.runtime.read().await.clone()
        };
        let Some(rt) = rt_opt else {
            return Ok(());
        };
        let (evicted_rooms, staged_paths) =
            rt.store.evict_space_local_state(space_id, space_room_ids)?;
        let rooms_evicted = !evicted_rooms.is_empty();
        let rooms_to_release: std::collections::HashSet<RoomId> = evicted_rooms
            .into_iter()
            .chain(space_room_ids.iter().copied())
            .collect();

        // Release any active named RoomInterest slots bound to this Space's rooms.
        if !rooms_to_release.is_empty() {
            let mut slots = rt
                .room_interest_slots
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            let mut leases = rt
                .room_interest_leases
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            let matching_keys: Vec<String> = slots
                .iter()
                .filter(|(_, (rid, _))| rooms_to_release.contains(rid))
                .map(|(k, _)| k.clone())
                .collect();
            for key in matching_keys {
                if let Some((_, lease_id)) = slots.remove(&key)
                    && let Some(rid) = leases.remove(&lease_id)
                {
                    rt.matrix.release_room_interest(rid);
                }
            }
        }

        for path in staged_paths {
            rt.store.remove_staged_outbox_media(&path);
        }

        if rooms_evicted
            && self.ensure_same_runtime(&rt).await.is_ok()
            && let Ok((reset_epoch, all)) =
                rt.store.list_conversations_fenced(&ChatFilter::All, false)
        {
            let _ = self
                .events
                .send_rooms_snapshot(rt.session_epoch, &rt.store, reset_epoch, all);
        }
        Ok(())
    }

    /// Loads full Space orientation details (stages, subspaces, leads, external videoCallUrl,
    /// membership/wouldJoin consequences, capabilities, and Updates room). Automatically evicts
    /// stale local state ONLY on explicit `NotFound` / `Forbidden` (never on transient `Ok(None)`
    /// partial-error results).
    pub async fn get_space_detail(&self, space_id: Uuid) -> DomainResult<Option<SpaceDetail>> {
        let rt = self.require_runtime().await?;
        let mut detail = match rt.graphql.get_space_detail(space_id).await {
            Ok(Some(d)) => Some(d),
            Ok(None) => return Ok(None),
            Err(err @ (DomainError::NotFound(_) | DomainError::Forbidden(_))) => {
                let _ = self.evict_space_local_state(space_id, &[]).await;
                return Err(err);
            }
            Err(err) => return Err(err),
        };
        if let Some(ref mut d) = detail {
            if let Some(updates_room_id) = d.updates_room_id {
                let _ = rt
                    .store
                    .record_space_rooms(d.summary.id, &[updates_room_id]);
            }
            let pinned = rt.store.list_pinned_space_ids()?;
            d.summary.is_pinned_local = pinned.contains(&d.summary.id);
            for sub in &mut d.subspaces {
                sub.is_pinned_local = pinned.contains(&sub.id);
            }
        }
        Ok(detail)
    }

    pub async fn list_space_posts(
        &self,
        space_id: Uuid,
        stage_id: Option<Uuid>,
        kinds: Option<Vec<String>>,
        order: PostOrder,
        first: u32,
        after: Option<String>,
    ) -> DomainResult<PostPage> {
        let rt = self.require_runtime().await?;
        let page = rt
            .graphql
            .list_space_posts(
                space_id,
                stage_id,
                kinds.as_deref(),
                order,
                first,
                after.as_deref(),
            )
            .await?;
        let mut by_space: std::collections::HashMap<Uuid, Vec<RoomId>> =
            std::collections::HashMap::new();
        for post in &page.items {
            if let Some(ref room) = post.room {
                by_space
                    .entry(post.space_id.unwrap_or(space_id))
                    .or_default()
                    .push(room.id);
            }
        }
        for (sid, rids) in by_space {
            let _ = rt.store.record_space_rooms(sid, &rids);
        }
        Ok(page)
    }

    pub async fn get_post_detail(&self, post_id: Uuid) -> DomainResult<Option<PostItem>> {
        let rt = self.require_runtime().await?;
        let post = rt.graphql.get_post_detail(post_id).await?;
        if let Some(ref item) = post
            && let (Some(sid), Some(room)) = (item.space_id, item.room.as_ref())
        {
            let _ = rt.store.record_space_rooms(sid, &[room.id]);
        }
        Ok(post)
    }

    pub async fn list_post_responses(
        &self,
        post_id: Uuid,
        mine_only: bool,
        order: PostOrder,
        first: u32,
        after: Option<String>,
    ) -> DomainResult<PostPage> {
        let rt = self.require_runtime().await?;
        let page = rt
            .graphql
            .list_post_responses(post_id, mine_only, order, first, after.as_deref())
            .await?;
        let mut by_space: std::collections::HashMap<Uuid, Vec<RoomId>> =
            std::collections::HashMap::new();
        for post in &page.items {
            if let (Some(sid), Some(room)) = (post.space_id, post.room.as_ref()) {
                by_space.entry(sid).or_default().push(room.id);
            }
        }
        for (sid, rids) in by_space {
            let _ = rt.store.record_space_rooms(sid, &rids);
        }
        Ok(page)
    }

    pub async fn vote_poll(&self, post_id: Uuid, option_ids: Vec<Uuid>) -> DomainResult<PostItem> {
        let rt = self.require_runtime().await?;
        rt.graphql.vote_poll(post_id, &option_ids).await
    }

    pub async fn list_space_activity(
        &self,
        space_id: Option<Uuid>,
        mine_only: bool,
        first: u32,
        after: Option<String>,
    ) -> DomainResult<SpaceActivityPage> {
        let rt = self.require_runtime().await?;
        rt.graphql
            .list_activity(space_id, mine_only, first, after.as_deref())
            .await
    }

    pub async fn list_space_members(
        &self,
        space_id: Uuid,
        terms: Option<String>,
        first: u32,
        after: Option<String>,
    ) -> DomainResult<SpaceMemberPage> {
        let rt = self.require_runtime().await?;
        rt.graphql
            .list_space_members(space_id, terms.as_deref(), first, after.as_deref())
            .await
    }

    pub async fn join_space(&self, space_id: Uuid) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        rt.graphql.join_space(rt.actor_id.0, space_id).await
    }

    pub async fn respond_to_membership_request(
        &self,
        request_id: Uuid,
        event: &str,
    ) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        rt.graphql
            .respond_to_membership_request(request_id, event)
            .await
    }

    /// Pins or unpins a Space locally for fast Spaces switcher & rail lens access (never
    /// subscribes to any Matrix rooms).
    pub fn pin_space(&self, space_id: Uuid, pinned: bool) -> DomainResult<()> {
        self.require_store()?.set_space_pinned(space_id, pinned)
    }

    pub fn record_recent_work_item(&self, item: ContinueWorkingItem) -> DomainResult<()> {
        self.require_store()?.record_recent_work_item(&item)
    }

    /// Returns the merged "Continue working" list combining local recent items (and drafts) with
    /// best-effort cross-device `activity(mine: true)` (`ADR-0018`).
    pub async fn list_continue_working(
        &self,
        limit: usize,
    ) -> DomainResult<Vec<ContinueWorkingItem>> {
        let rt = self.require_runtime().await?;
        let local = rt.store.list_recent_work_items(limit.max(20))?;
        let remote = match rt.graphql.list_activity(None, true, 20, None).await {
            Ok(page) => page
                .items
                .into_iter()
                .filter_map(activity_to_continue_working)
                .collect(),
            Err(_) => Vec::new(),
        };
        let (drafts, recents): (Vec<_>, Vec<_>) =
            local.into_iter().partition(|item| item.is_local_draft);
        Ok(merge_continue_working_items(drafts, recents, remote, limit))
    }

    pub fn get_space_lens_state(&self, space_id: Uuid) -> DomainResult<Option<SpaceLensState>> {
        self.require_store()?.get_space_lens_state(space_id)
    }

    pub fn set_space_lens_state(&self, state: SpaceLensState) -> DomainResult<()> {
        self.require_store()?.set_space_lens_state(&state)
    }

    /// Mints an authenticated Collabora Online WOPI session (`DocumentSessionKind::WOPI`) for
    /// opening Office documents inside an isolated native WebView window/sheet (`ADR-0018`).
    pub async fn open_wopi_document(
        &self,
        document_id: DocumentId,
    ) -> DomainResult<WopiDocumentSession> {
        let rt = self.require_runtime().await?;
        rt.graphql.open_wopi_document(document_id).await
    }

    /// Unified link router for ALL clicked URLs across Chats, Threads, Post Comments, Space
    /// Updates, Post bodies, DB `Link` records, Activity, and Push notifications.
    pub async fn resolve_alkemio_link(&self, url: &str) -> DomainResult<AlkemioLinkTarget> {
        match classify_local_alkemio_url(&self.config.homeserver_url, url) {
            LocalUrlClassification::Chat(room_id) => Ok(AlkemioLinkTarget::Chat { room_id }),
            LocalUrlClassification::External(ext) => {
                Ok(AlkemioLinkTarget::ExternalUrl { url: ext })
            }
            LocalUrlClassification::Invalid => {
                Err(DomainError::InvalidConfig("invalid link URL".into()))
            }
            LocalUrlClassification::SameOriginPath {
                path,
                canonical_url,
            } => {
                let rt = self.require_runtime().await?;
                match rt.graphql.resolve_alkemio_link(&path).await {
                    Ok(Some(target)) => Ok(target),
                    Ok(None) | Err(DomainError::NotFound(_)) | Err(DomainError::Forbidden(_)) => {
                        Ok(AlkemioLinkTarget::ExternalUrl { url: canonical_url })
                    }
                    Err(err) => Err(err),
                }
            }
        }
    }

    /// Resolves any readable Alkemio document (Memo, Whiteboard, Collabora Office, or PDF) by UUID
    /// into a single unified [`ResolvedDocumentTarget`].
    pub async fn resolve_document_target(
        &self,
        document_id: DocumentId,
    ) -> DomainResult<Option<ResolvedDocumentTarget>> {
        let rt = self.require_runtime().await?;
        rt.graphql.resolve_document_target(document_id).await
    }

    /// Resolves and caches a native PDF `Document` (`DocumentKind::Pdf`) into the existing SQLite
    /// LRU media cache over authenticated `/api/files/{file}` (`Authorization: Bearer`, never
    /// `?access_token=`), returning a verified local file path for native in-app rendering.
    pub async fn fetch_document_pdf(
        &self,
        document_id: DocumentId,
    ) -> DomainResult<CachedPdfDocument> {
        self.fetch_document_pdf_inner(document_id, false).await
    }

    /// Invalidates any locally cached copy of `document_id` and re-downloads fresh verified PDF
    /// bytes (used by native PDF viewer `Reload` buttons to recover from corrupt or updated files).
    pub async fn reload_document_pdf(
        &self,
        document_id: DocumentId,
    ) -> DomainResult<CachedPdfDocument> {
        self.fetch_document_pdf_inner(document_id, true).await
    }

    async fn fetch_document_pdf_inner(
        &self,
        document_id: DocumentId,
        force_reload: bool,
    ) -> DomainResult<CachedPdfDocument> {
        let rt = self.require_runtime().await?;
        let target = rt
            .graphql
            .resolve_document_target(document_id)
            .await?
            .ok_or_else(|| DomainError::NotFound("PDF document not found".into()))?;
        if target.kind != DocumentKind::Pdf {
            return Err(DomainError::InvalidConfig(
                "requested document is not a PDF".into(),
            ));
        }
        let file_url = target
            .content_file_url
            .as_deref()
            .ok_or_else(|| DomainError::NotFound("PDF document has no downloadable file".into()))?;
        let cache_key = format!("alkemio-pdf://{}/{}", document_id.0, file_url);
        let local_path = if !force_reload
            && let Some(existing) = rt
                .store
                .get_cached_media(&cache_key, MediaVariant::Original)?
        {
            existing
        } else {
            // Download fresh bytes BEFORE invalidating the previous cached copy so a transient
            // reload error never destroys the last good verified PDF on disk.
            let bytes = rt.graphql.download_document_pdf_file(file_url).await?;
            if force_reload {
                let _ = rt
                    .store
                    .invalidate_cached_media(&cache_key, MediaVariant::Original);
            }
            rt.store
                .put_cached_media(&cache_key, MediaVariant::Original, &bytes)?
        };
        let size_bytes = std::fs::metadata(&local_path)
            .map(|m| m.len())
            .or_else(|_| target.content_file_size.ok_or(()))
            .unwrap_or(0);
        let safe_stem: String = target
            .title
            .trim()
            .chars()
            .map(|c| match c {
                '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|' => '-',
                c if c.is_control() => ' ',
                c => c,
            })
            .collect();
        let stem = safe_stem.trim();
        let filename = if stem.is_empty() {
            format!("{}.pdf", document_id.0)
        } else if stem.to_ascii_lowercase().ends_with(".pdf") {
            stem.to_string()
        } else {
            format!("{stem}.pdf")
        };
        Ok(CachedPdfDocument {
            document_id,
            title: target.title,
            local_path: local_path.to_string_lossy().into_owned(),
            filename,
            size_bytes,
            url: target.url,
            discussion_room_id: target.discussion_room_id,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::EngineConfig;
    use alkemio_auth::{InMemorySecureStore, OidcConfig};
    use std::sync::Arc;
    use url::Url;

    #[test]
    fn activity_to_continue_working_maps_posts_docs_and_spaces() {
        let post_id = Uuid::new_v4();
        let space_id = Uuid::new_v4();
        let post_item = activity_to_continue_working(SpaceActivityItem {
            id: Uuid::new_v4(),
            kind: "post.updated".into(),
            actor: None,
            space_id: Some(space_id),
            space_title: Some("Climate Lab".into()),
            subject_type: Some("Post".into()),
            subject_doc_type: None,
            subject_id: Some(post_id),
            subject_title: Some("Q4 Poll".into()),
            created_at_ms: 42_000,
        })
        .expect("post mapped");
        assert_eq!(post_item.kind, WorkObjectKind::Post);
        assert_eq!(post_item.object_id, post_id);
        assert_eq!(post_item.space_id, Some(space_id));
        assert!(!post_item.is_local_draft);

        let office_item = activity_to_continue_working(SpaceActivityItem {
            id: Uuid::new_v4(),
            kind: "document.updated".into(),
            actor: None,
            space_id: None,
            space_title: None,
            subject_type: Some("Document".into()),
            subject_doc_type: Some(DocumentKind::OfficeSheet),
            subject_id: Some(Uuid::new_v4()),
            subject_title: Some("Budget.xlsx".into()),
            created_at_ms: 50_000,
        })
        .expect("office doc mapped");
        assert_eq!(office_item.kind, WorkObjectKind::OfficeDoc);

        // PDFs now map natively to WorkObjectKind::Pdf so they open in the native PDF viewer.
        let pdf_item = activity_to_continue_working(SpaceActivityItem {
            id: Uuid::new_v4(),
            kind: "document.uploaded".into(),
            actor: None,
            space_id: None,
            space_title: None,
            subject_type: Some("Document".into()),
            subject_doc_type: Some(DocumentKind::Pdf),
            subject_id: Some(Uuid::new_v4()),
            subject_title: Some("Report.pdf".into()),
            created_at_ms: 60_000,
        })
        .expect("pdf mapped");
        assert_eq!(pdf_item.kind, WorkObjectKind::Pdf);
    }

    #[tokio::test]
    async fn acquire_room_interest_rejects_conversation_kinds_and_release_is_idempotent() {
        let dir = tempfile::tempdir().unwrap();
        let engine = MessengerEngine::new(
            EngineConfig::new(
                Url::parse("https://alkem.io").unwrap(),
                Url::parse("https://alkem.io/graphql").unwrap(),
                "alkem.io",
                dir.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap();

        let err = engine
            .acquire_room_interest(RoomId(Uuid::new_v4()), RoomKind::Direct)
            .await
            .unwrap_err();
        assert!(matches!(err, DomainError::InvalidConfig(_)));

        let err = engine
            .acquire_room_interest(RoomId(Uuid::new_v4()), RoomKind::Group)
            .await
            .unwrap_err();
        assert!(matches!(err, DomainError::InvalidConfig(_)));

        let err = engine
            .acquire_room_interest(RoomId(Uuid::new_v4()), RoomKind::Comments)
            .await
            .unwrap_err();
        assert!(matches!(err, DomainError::Unauthenticated(_)));

        // Releasing unknown/stale lease is a no-op even when unauthenticated.
        engine.release_room_interest(12345).await.unwrap();

        // Named slot validation & unauthenticated clear/release safety
        let empty_slot = engine
            .set_room_interest_slot("  ", None, RoomKind::Comments)
            .await
            .unwrap_err();
        assert!(matches!(empty_slot, DomainError::InvalidConfig(_)));
        let conv_slot = engine
            .set_room_interest_slot("main", Some(RoomId(Uuid::new_v4())), RoomKind::Direct)
            .await
            .unwrap_err();
        assert!(matches!(conv_slot, DomainError::InvalidConfig(_)));
        engine
            .set_room_interest_slot("main", None, RoomKind::Comments)
            .await
            .unwrap();
        engine.clear_all_room_interest_slots().await.unwrap();

        // Unified local link classification (zero network I/O for external & chat links)
        let ext = engine
            .resolve_alkemio_link("https://example.org/docs/guide")
            .await
            .unwrap();
        assert_eq!(
            ext,
            AlkemioLinkTarget::ExternalUrl {
                url: "https://example.org/docs/guide".into()
            }
        );
        let chat_id = Uuid::new_v4();
        let chat = engine
            .resolve_alkemio_link(&format!("https://alkem.io/?chat={chat_id}"))
            .await
            .unwrap();
        assert_eq!(
            chat,
            AlkemioLinkTarget::Chat {
                room_id: RoomId(chat_id)
            }
        );
        let cred_err = engine
            .resolve_alkemio_link("https://user:pass@alkem.io/coastal")
            .await
            .unwrap_err();
        assert!(matches!(cred_err, DomainError::InvalidConfig(_)));
    }

    #[tokio::test]
    async fn room_interest_slots_acquire_replace_same_room_release_and_clear_atomically() {
        use alkemio_domain::{ActorId, AuthSession, DeviceId, MatrixIdCodec};

        let dir = tempfile::tempdir().unwrap();
        let base = Url::parse("https://alkem.io").unwrap();
        let engine = MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                dir.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap();

        let me = ActorId(Uuid::new_v4());
        let codec = MatrixIdCodec::new("alkem.io").unwrap();
        engine
            .login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: me,
                matrix_user_id: codec.format_user(me),
                device_id: DeviceId("dev-slot-test".into()),
                access_token: "tok-slot-test".into(),
                refresh_token: None,
                expires_at_unix_secs: None,
            })
            .await
            .unwrap();

        let rt = engine.require_runtime().await.unwrap();
        let r1 = RoomId(Uuid::new_v4());
        let r2 = RoomId(Uuid::new_v4());
        let r3 = RoomId(Uuid::new_v4());

        // 1. Acquire slot "main" -> R1.
        engine
            .set_room_interest_slot("main", Some(r1), RoomKind::Comments)
            .await
            .unwrap();
        assert_eq!(
            rt.matrix.subscribed_room_interests(),
            vec![(r1, RoomKind::Comments)]
        );
        assert_eq!(rt.room_interest_leases.lock().unwrap().len(), 1);

        // 2. Setting same slot to same room is a no-op (does not double-acquire).
        engine
            .set_room_interest_slot("main", Some(r1), RoomKind::Comments)
            .await
            .unwrap();
        assert_eq!(rt.room_interest_leases.lock().unwrap().len(), 1);

        // 3. Second independent window slot "wopi:doc1" -> R1 shares ref-count cleanly.
        engine
            .set_room_interest_slot("wopi:doc1", Some(r1), RoomKind::Comments)
            .await
            .unwrap();
        assert_eq!(rt.room_interest_leases.lock().unwrap().len(), 2);

        // 4. Replacing "main" from R1 -> R2 keeps R1 alive for "wopi:doc1" and adds R2.
        engine
            .set_room_interest_slot("main", Some(r2), RoomKind::Updates)
            .await
            .unwrap();
        let active: std::collections::HashSet<RoomId> = rt
            .matrix
            .subscribed_room_interests()
            .into_iter()
            .map(|(id, _)| id)
            .collect();
        assert!(active.contains(&r1));
        assert!(active.contains(&r2));
        assert_eq!(active.len(), 2);

        // 5. Releasing "wopi:doc1" drops R1 while keeping "main" (R2) alive.
        engine
            .set_room_interest_slot("wopi:doc1", None, RoomKind::Comments)
            .await
            .unwrap();
        assert_eq!(
            rt.matrix.subscribed_room_interests(),
            vec![(r2, RoomKind::Updates)]
        );
        assert_eq!(rt.room_interest_leases.lock().unwrap().len(), 1);

        // 6. Add another window slot "pdf:doc2" -> R3, then clear all slots at once.
        engine
            .set_room_interest_slot("pdf:doc2", Some(r3), RoomKind::Comments)
            .await
            .unwrap();
        assert_eq!(rt.room_interest_leases.lock().unwrap().len(), 2);
        engine.clear_all_room_interest_slots().await.unwrap();
        assert!(rt.matrix.subscribed_room_interests().is_empty());
        assert!(rt.room_interest_leases.lock().unwrap().is_empty());
        assert!(rt.room_interest_slots.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn evict_space_local_state_releases_active_slots_and_purges_caches() {
        use alkemio_domain::{
            ActorId, AuthSession, DeviceId, MatrixIdCodec, SpaceKind, SpaceStatus,
        };

        let dir = tempfile::tempdir().unwrap();
        let base = Url::parse("https://alkem.io").unwrap();
        let engine = MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                dir.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap();

        let me = ActorId(Uuid::new_v4());
        let codec = MatrixIdCodec::new("alkem.io").unwrap();
        engine
            .login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: me,
                matrix_user_id: codec.format_user(me),
                device_id: DeviceId("dev-evict-test".into()),
                access_token: "tok-evict-test".into(),
                refresh_token: None,
                expires_at_unix_secs: None,
            })
            .await
            .unwrap();

        let rt = engine.require_runtime().await.unwrap();
        let space_id = Uuid::new_v4();
        let updates_room = RoomId(Uuid::new_v4());
        let other_room = RoomId(Uuid::new_v4());

        rt.store
            .replace_cached_spaces(&[SpaceSummary {
                id: space_id,
                handle: "coastal".into(),
                display_name: "Coastal".into(),
                kind: SpaceKind::Space,
                status: SpaceStatus::Active,
                member_count: Some(3),
                ..SpaceSummary::default()
            }])
            .unwrap();
        engine.pin_space(space_id, true).unwrap();
        engine
            .set_room_interest_slot("main", Some(updates_room), RoomKind::Updates)
            .await
            .unwrap();
        engine
            .set_room_interest_slot("wopi:doc1", Some(other_room), RoomKind::Comments)
            .await
            .unwrap();

        // Evicting `space_id` with its updates room releases the active `main` slot, purges
        // pins/caches, and leaves unrelated `wopi:doc1` intact.
        engine
            .evict_space_local_state(space_id, &[updates_room])
            .await
            .unwrap();
        assert!(engine.cached_spaces().unwrap().is_empty());
        assert!(
            !rt.store
                .list_pinned_space_ids()
                .unwrap()
                .contains(&space_id)
        );
        assert_eq!(
            rt.matrix.subscribed_room_interests(),
            vec![(other_room, RoomKind::Comments)]
        );
    }

    async fn spawn_spaces_http_mock<F>(handler: F) -> Url
    where
        F: Fn(&str, &str, &str) -> (u16, &'static str, Vec<u8>) + Send + Sync + 'static,
    {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;

        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let handler = Arc::new(handler);
        tokio::spawn(async move {
            while let Ok((mut stream, _)) = listener.accept().await {
                let handler = handler.clone();
                tokio::spawn(async move {
                    let mut buf = Vec::with_capacity(4096);
                    let mut tmp = [0u8; 4096];
                    let header_end = loop {
                        let n = stream.read(&mut tmp).await.unwrap_or(0);
                        if n == 0 {
                            return;
                        }
                        buf.extend_from_slice(&tmp[..n]);
                        if let Some(pos) = buf.windows(4).position(|w| w == b"\r\n\r\n") {
                            break pos + 4;
                        }
                    };
                    let header_str = String::from_utf8_lossy(&buf[..header_end]).to_string();
                    let content_len = header_str
                        .lines()
                        .find_map(|l| {
                            let (k, v) = l.split_once(':')?;
                            if k.eq_ignore_ascii_case("content-length") {
                                v.trim().parse::<usize>().ok()
                            } else {
                                None
                            }
                        })
                        .unwrap_or(0);
                    while buf.len() < header_end + content_len {
                        let n = stream.read(&mut tmp).await.unwrap_or(0);
                        if n == 0 {
                            break;
                        }
                        buf.extend_from_slice(&tmp[..n]);
                    }
                    let req_line = header_str.lines().next().unwrap_or("");
                    let mut parts = req_line.split_whitespace();
                    let method = parts.next().unwrap_or("GET");
                    let path = parts.next().unwrap_or("/");
                    let body = String::from_utf8_lossy(
                        &buf[header_end..buf.len().min(header_end + content_len)],
                    )
                    .to_string();
                    let (status, content_type, payload) = handler(method, path, &body);
                    let head = format!(
                        "HTTP/1.1 {status} OK\r\nContent-Type: {content_type}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                        payload.len()
                    );
                    let _ = stream.write_all(head.as_bytes()).await;
                    let _ = stream.write_all(&payload).await;
                });
            }
        });
        Url::parse(&format!("http://{addr}")).unwrap()
    }

    #[tokio::test]
    async fn departed_space_and_forbidden_detail_evict_recorded_rooms_while_ok_none_preserves() {
        use alkemio_domain::{
            ActorId, AuthSession, DeviceId, MatrixIdCodec, RoomCapabilities, RoomSummary,
        };
        use std::sync::atomic::AtomicUsize;

        let space_keep = Uuid::new_v4();
        let space_depart = Uuid::new_v4();
        let space_forbid = Uuid::new_v4();
        let updates_room = RoomId(Uuid::new_v4());
        let comments_room = RoomId(Uuid::new_v4());
        let dm_room = RoomId(Uuid::new_v4());
        let post_id = Uuid::new_v4();

        let spaces_phase = Arc::new(AtomicUsize::new(0));
        let detail_phase = Arc::new(AtomicUsize::new(0));
        let sp = spaces_phase.clone();
        let dp = detail_phase.clone();

        let base = spawn_spaces_http_mock(move |_method, path, body| {
            assert_eq!(path, "/graphql");
            let v: serde_json::Value = serde_json::from_str(body).unwrap();
            let query = v["query"].as_str().unwrap_or_default();
            if query.contains("NativeMySpaces") {
                let mut edges = vec![serde_json::json!({
                    "node": {
                        "id": space_keep,
                        "handle": "keep-lab",
                        "url": "/hub/keep-lab",
                        "kind": "SPACE",
                        "status": "ACTIVE",
                        "depth": 0,
                        "audience": "REGISTERED",
                        "memberCount": 5,
                        "about": { "displayName": "Keep Lab" },
                        "parent": null,
                        "currentStage": null
                    }
                })];
                if sp.load(Ordering::SeqCst) == 0 {
                    edges.push(serde_json::json!({
                        "node": {
                            "id": space_depart,
                            "handle": "depart-lab",
                            "url": "/hub/depart-lab",
                            "kind": "SPACE",
                            "status": "ACTIVE",
                            "depth": 0,
                            "audience": "REGISTERED",
                            "memberCount": 2,
                            "about": { "displayName": "Depart Lab" },
                            "parent": null,
                            "currentStage": null
                        }
                    }));
                    edges.push(serde_json::json!({
                        "node": {
                            "id": space_forbid,
                            "handle": "forbid-lab",
                            "url": "/hub/forbid-lab",
                            "kind": "SPACE",
                            "status": "ACTIVE",
                            "depth": 0,
                            "audience": "REGISTERED",
                            "memberCount": 2,
                            "about": { "displayName": "Forbid Lab" },
                            "parent": null,
                            "currentStage": null
                        }
                    }));
                }
                let payload = serde_json::json!({
                    "data": {
                        "spaces": {
                            "edges": edges,
                            "pageInfo": { "endCursor": null, "hasNextPage": false }
                        },
                        "viewer": { "recentSpaces": [] }
                    }
                });
                (200, "application/json", payload.to_string().into_bytes())
            } else if query.contains("NativeSpaceDetail") {
                let id_str = v["variables"]["id"].as_str().unwrap_or_default();
                if id_str == space_depart.to_string() {
                    let payload = serde_json::json!({
                        "data": {
                            "node": {
                                "__typename": "Space",
                                "id": space_depart,
                                "handle": "depart-lab",
                                "url": "/hub/depart-lab",
                                "kind": "SPACE",
                                "status": "ACTIVE",
                                "depth": 0,
                                "audience": "REGISTERED",
                                "memberCount": 2,
                                "about": { "displayName": "Depart Lab" },
                                "parent": null,
                                "currentStage": null,
                                "tags": [],
                                "videoCallUrl": null,
                                "stages": [],
                                "subspaces": [],
                                "leads": [],
                                "host": null,
                                "membership": null,
                                "can": {
                                    "read": true, "update": false, "createPost": false,
                                    "createEvent": false, "createDocument": false, "invite": false,
                                    "readActivity": true, "join": false, "apply": false
                                }
                            },
                            "subtree": { "edges": [{ "node": { "id": updates_room.0 } }] }
                        }
                    });
                    (200, "application/json", payload.to_string().into_bytes())
                } else if id_str == space_forbid.to_string() {
                    if dp.load(Ordering::SeqCst) == 0 {
                        // Transient partial-error `Ok(None)` must NOT evict local pins/cache!
                        let payload = serde_json::json!({
                            "data": { "node": null, "subtree": null },
                            "errors": [{ "message": "temporary resolver glitch" }]
                        });
                        (200, "application/json", payload.to_string().into_bytes())
                    } else {
                        // Explicit FORBIDDEN (no data) MUST evict!
                        let payload = serde_json::json!({
                            "data": null,
                            "errors": [{
                                "message": "forbidden",
                                "extensions": { "code": "FORBIDDEN" }
                            }]
                        });
                        (200, "application/json", payload.to_string().into_bytes())
                    }
                } else {
                    (200, "application/json", b"{\"data\":{\"node\":null}}".to_vec())
                }
            } else if query.contains("NativeSpacePosts") {
                let payload = serde_json::json!({
                    "data": {
                        "spacePosts": {
                            "edges": [{
                                "node": {
                                    "id": post_id,
                                    "handle": "post-1",
                                    "contentKind": "text",
                                    "status": "PUBLISHED",
                                    "url": "/hub/depart-lab/p/1",
                                    "createdAt": "2026-12-24T12:00:00Z",
                                    "updatedAt": "2026-12-24T12:00:00Z",
                                    "about": { "displayName": "Post 1" },
                                    "space": { "id": space_depart },
                                    "stage": null,
                                    "author": null,
                                    "room": { "id": comments_room.0, "kind": "comments", "messageCount": 1, "can": { "createMessage": true } },
                                    "reactions": { "total": 0, "myReactionEmoji": null },
                                    "parentPost": null,
                                    "responseCount": 0,
                                    "content": { "__typename": "Other" },
                                    "can": { "read": true, "update": false, "delete": false, "react": true, "vote": false, "respond": false }
                                }
                            }],
                            "pageInfo": { "endCursor": null, "hasNextPage": false }
                        }
                    }
                });
                (200, "application/json", payload.to_string().into_bytes())
            } else {
                (400, "application/json", b"{}".to_vec())
            }
        })
        .await;

        let dir = tempfile::tempdir().unwrap();
        let engine = MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                dir.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap();

        let me = ActorId(Uuid::new_v4());
        let codec = MatrixIdCodec::new("alkem.io").unwrap();
        engine
            .login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: me,
                matrix_user_id: codec.format_user(me),
                device_id: DeviceId("dev-depart".into()),
                access_token: "tok-depart".into(),
                refresh_token: None,
                expires_at_unix_secs: None,
            })
            .await
            .unwrap();

        let rt = engine.require_runtime().await.unwrap();
        // Initial load caches all 3 spaces.
        let initial = engine.list_my_spaces().await.unwrap();
        assert_eq!(initial.len(), 3);
        engine.pin_space(space_depart, true).unwrap();
        engine.pin_space(space_forbid, true).unwrap();

        // Discover `updates_room` via `get_space_detail` and `comments_room` via `list_space_posts`.
        let detail = engine
            .get_space_detail(space_depart)
            .await
            .unwrap()
            .unwrap();
        assert_eq!(detail.updates_room_id, Some(updates_room));
        let posts = engine
            .list_space_posts(space_depart, None, None, PostOrder::Newest, 20, None)
            .await
            .unwrap();
        assert_eq!(posts.items.len(), 1);

        // Cache DM + Updates + Comments rooms locally (with `context: None`, matching prod!).
        let mk_room = |id: RoomId, kind: RoomKind| RoomSummary {
            id,
            matrix_room_id: format!("!{}:alkem.io", id.0),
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
        };
        rt.store
            .upsert_room(&mk_room(dm_room, RoomKind::Direct))
            .unwrap();
        rt.store
            .upsert_room(&mk_room(updates_room, RoomKind::Updates))
            .unwrap();
        rt.store
            .upsert_room(&mk_room(comments_room, RoomKind::Comments))
            .unwrap();

        engine
            .set_room_interest_slot("main", Some(comments_room), RoomKind::Comments)
            .await
            .unwrap();

        // 1. Transient `Ok(None)` on `space_forbid` must NOT evict its pin or cache!
        assert!(
            engine
                .get_space_detail(space_forbid)
                .await
                .unwrap()
                .is_none()
        );
        assert!(
            rt.store
                .list_pinned_space_ids()
                .unwrap()
                .contains(&space_forbid)
        );
        assert!(
            engine
                .cached_spaces()
                .unwrap()
                .iter()
                .any(|s| s.id == space_forbid)
        );

        // 2. Explicit `Forbidden` on `space_forbid` MUST evict its pin and cache!
        detail_phase.store(1, Ordering::SeqCst);
        let err = engine.get_space_detail(space_forbid).await.unwrap_err();
        assert!(matches!(err, DomainError::Forbidden(_)));
        assert!(
            !rt.store
                .list_pinned_space_ids()
                .unwrap()
                .contains(&space_forbid)
        );
        assert!(
            !engine
                .cached_spaces()
                .unwrap()
                .iter()
                .any(|s| s.id == space_forbid)
        );

        // 3. `list_my_spaces` departure of `space_depart` automatically purges BOTH `updates_room`
        //    and `comments_room` (via `space_rooms` with empty explicit room list), releases the
        //    active `RoomInterest` slot, emits `RoomsUpdated`, and leaves `dm_room` untouched!
        let mut rx = engine.subscribe();
        spaces_phase.store(1, Ordering::SeqCst);
        let remaining = engine.list_my_spaces().await.unwrap();
        assert_eq!(remaining.len(), 1);
        assert_eq!(remaining[0].id, space_keep);
        assert!(
            !rt.store
                .list_pinned_space_ids()
                .unwrap()
                .contains(&space_depart)
        );
        assert!(rt.store.get_room(updates_room).unwrap().is_none());
        assert!(rt.store.get_room(comments_room).unwrap().is_none());
        assert!(rt.store.get_room(dm_room).unwrap().is_some());
        assert!(rt.matrix.subscribed_room_interests().is_empty());

        let mut saw_rooms_updated = false;
        while let Ok(ev) = rx.try_recv() {
            if let crate::CoreEvent::RoomsUpdated(rooms) = ev {
                saw_rooms_updated = rooms.iter().any(|r| r.id == dm_room)
                    && !rooms
                        .iter()
                        .any(|r| r.id == updates_room || r.id == comments_room);
            }
        }
        assert!(
            saw_rooms_updated,
            "evicting space rooms must publish RoomsUpdated"
        );
    }

    #[tokio::test]
    async fn reload_document_pdf_preserves_cache_on_failure_and_replaces_on_success() {
        use alkemio_domain::{ActorId, AuthSession, DeviceId, MatrixIdCodec};
        use std::sync::atomic::AtomicUsize;

        let doc_id = DocumentId(Uuid::new_v4());
        let file_id = Uuid::new_v4();
        let file_phase = Arc::new(AtomicUsize::new(0));
        let fp = file_phase.clone();

        let base = spawn_spaces_http_mock(move |_method, path, body| {
            if path == "/graphql" {
                let v: serde_json::Value = serde_json::from_str(body).unwrap();
                let query = v["query"].as_str().unwrap_or_default();
                assert!(query.contains("NativeResolveDocumentTarget"));
                let payload = serde_json::json!({
                    "data": {
                        "node": {
                            "__typename": "Document",
                            "id": doc_id.0,
                            "docType": "PDF",
                            "engine": "pdf",
                            "updatedAt": "2026-12-24T12:00:00Z",
                            "draftExpiresAt": null,
                            "url": format!("/docs/{}", doc_id.0),
                            "about": { "displayName": "Quarterly Report" },
                            "preview": null,
                            "contentFile": {
                                "id": file_id,
                                "url": format!("/api/files/{file_id}"),
                                "mime": "application/pdf",
                                "size": 16
                            },
                            "can": { "read": true, "edit": false, "rename": false, "delete": false, "share": false, "sign": false }
                        }
                    }
                });
                (200, "application/json", payload.to_string().into_bytes())
            } else if path == format!("/api/files/{file_id}") {
                match fp.load(Ordering::SeqCst) {
                    0 => (200, "application/pdf", b"%PDF-1.7-v1-body".to_vec()),
                    1 => (500, "text/plain", b"temporary error".to_vec()),
                    _ => (200, "application/pdf", b"%PDF-1.7-v2-fresh".to_vec()),
                }
            } else {
                (404, "text/plain", b"not found".to_vec())
            }
        })
        .await;

        let dir = tempfile::tempdir().unwrap();
        let engine = MessengerEngine::new(
            EngineConfig::new(
                base.clone(),
                base.join("/graphql").unwrap(),
                "alkem.io",
                dir.path().to_path_buf(),
                OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap();

        let me = ActorId(Uuid::new_v4());
        let codec = MatrixIdCodec::new("alkem.io").unwrap();
        engine
            .login_with_session(AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: me,
                matrix_user_id: codec.format_user(me),
                device_id: DeviceId("dev-pdf".into()),
                access_token: "tok-pdf".into(),
                refresh_token: None,
                expires_at_unix_secs: None,
            })
            .await
            .unwrap();

        // 1. Initial fetch caches v1 bytes.
        let v1 = engine.fetch_document_pdf(doc_id).await.unwrap();
        assert_eq!(std::fs::read(&v1.local_path).unwrap(), b"%PDF-1.7-v1-body");

        // 2. Failed reload (HTTP 500) returns error AND preserves v1 cached copy on disk!
        file_phase.store(1, Ordering::SeqCst);
        let err = engine.reload_document_pdf(doc_id).await.unwrap_err();
        assert!(matches!(err, DomainError::Unavailable(_)));
        let still_v1 = engine.fetch_document_pdf(doc_id).await.unwrap();
        assert_eq!(
            std::fs::read(&still_v1.local_path).unwrap(),
            b"%PDF-1.7-v1-body"
        );

        // 3. Successful reload (HTTP 200) replaces cached copy with v2 bytes!
        file_phase.store(2, Ordering::SeqCst);
        let v2 = engine.reload_document_pdf(doc_id).await.unwrap();
        assert_eq!(std::fs::read(&v2.local_path).unwrap(), b"%PDF-1.7-v2-fresh");
    }
}
