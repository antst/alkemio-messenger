// SPDX-License-Identifier: EUPL-1.2

use std::collections::BTreeMap;
use std::sync::{
    Arc,
    atomic::{AtomicBool, AtomicU64, Ordering},
};

use alkemio_collab::{BoardSession, BoardViewer, board::PdfImage};
use alkemio_domain::{
    BoardCamera, BoardCommand, BoardFrame, BoardImageSize, BoardImageUpload, BoardMinimap,
    BoardPoint, BoardPointerButton, BoardPointerSample, BoardPointerTool, BoardRect,
    BoardSearchHit, CollabIdentity, CollabPhase, CollabStatus, DocumentId, DocumentIntent,
    DocumentKind, DomainError, DomainResult, MediaVariant,
};
use tokio::sync::watch;
use uuid::Uuid;

use crate::{
    ActiveRuntime, CoreEvent, CoreEventBus, MessengerEngine,
    collab::{RegisteredDocument, SqliteJournal},
};

pub(crate) struct BoardDocument {
    id: Uuid,
    document_id: DocumentId,
    intent: DocumentIntent,
    session: BoardSession,
    pending: AtomicBool,
    events: CoreEventBus,
    epoch: u64,
}

/// The viewer lease and frame cursor are independent for each native window.
pub struct WhiteboardSession {
    board: Arc<BoardDocument>,
    viewer: BoardViewer,
    pulled: AtomicU64,
    runtime: std::sync::Weak<ActiveRuntime>,
    cancel: watch::Receiver<bool>,
}

impl BoardDocument {
    pub(crate) fn phase(&self) -> CollabPhase {
        self.session.status().phase
    }

    fn signal(&self) {
        if !self.pending.swap(true, Ordering::AcqRel) {
            self.events.send_for_session(
                self.epoch,
                CoreEvent::DocumentChanged {
                    session_id: self.id,
                },
            );
        }
    }

    fn window(
        self: &Arc<Self>,
        runtime: &Arc<ActiveRuntime>,
        identity: Option<CollabIdentity>,
    ) -> Option<Arc<WhiteboardSession>> {
        let viewer = self.session.attach_with_identity(identity)?;
        self.pending.store(false, Ordering::Release);
        self.signal();
        Some(Arc::new(WhiteboardSession {
            board: self.clone(),
            viewer,
            pulled: AtomicU64::new(0),
            runtime: Arc::downgrade(runtime),
            cancel: runtime.cancel_tx.subscribe(),
        }))
    }
}

fn account_changed() -> DomainError {
    DomainError::Unavailable("the authenticated session has changed".into())
}

impl WhiteboardSession {
    fn active(&self) -> DomainResult<()> {
        if *self.cancel.borrow() {
            Err(account_changed())
        } else {
            Ok(())
        }
    }
    pub fn id(&self) -> Uuid {
        self.board.id
    }
    pub fn document_id(&self) -> DocumentId {
        self.board.document_id
    }
    pub fn status(&self) -> DomainResult<CollabStatus> {
        self.active()?;
        self.viewer.status()
    }
    pub fn take_frame(&self, since_rev: Option<u64>) -> DomainResult<BoardFrame> {
        self.active()?;
        let changed = self.board.session.subscribe();
        self.pulled.store(*changed.borrow(), Ordering::Release);
        self.viewer.take_frame(since_rev)
    }
    pub fn park(&self) -> DomainResult<()> {
        self.status()?;
        self.board.pending.store(false, Ordering::Release);
        let changed = self.board.session.subscribe();
        if *changed.borrow() > self.pulled.load(Ordering::Acquire) {
            self.board.signal();
        }
        Ok(())
    }
    pub fn set_viewport(&self, rect: BoardRect) -> DomainResult<()> {
        self.active()?;
        self.viewer.set_viewport(rect)
    }
    pub fn set_pointer(
        &self,
        point: Option<BoardPoint>,
        button: BoardPointerButton,
        tool: BoardPointerTool,
    ) -> DomainResult<()> {
        self.active()?;
        self.viewer.set_pointer(point, button, tool)
    }
    pub fn follow(&self, id: Option<u64>) -> DomainResult<()> {
        self.active()?;
        self.viewer.follow(id)
    }
    pub fn minimap(&self) -> DomainResult<BoardMinimap> {
        self.active()?;
        self.viewer.minimap()
    }
    pub fn find_text(&self, query: &str) -> DomainResult<Vec<BoardSearchHit>> {
        self.active()?;
        self.viewer.find_text(query)
    }
    pub fn fit_element(&self, id: &str) -> DomainResult<()> {
        self.active()?;
        self.viewer.fit_element(id)
    }
    pub fn fit_scene(&self) -> DomainResult<()> {
        self.active()?;
        self.viewer.fit_scene()
    }
    pub fn fit_frame(&self, id: &str) -> DomainResult<()> {
        self.active()?;
        self.viewer.fit_frame(id)
    }
    pub fn export_svg(&self, id: Option<&str>) -> DomainResult<String> {
        self.active()?;
        self.viewer.export_svg(id)
    }
    pub async fn export_pdf(&self, id: Option<&str>) -> DomainResult<Vec<u8>> {
        self.active()?;
        let status = self.viewer.status()?;
        route_board_pdf(
            status,
            id,
            || self.viewer.persist(),
            || async {
                let runtime = self.runtime.upgrade().ok_or_else(account_changed)?;
                let mut cancel = self.cancel.clone();
                let bytes = tokio::select! {
                    biased;
                    _=cancel.wait_for(|&stop|stop)=>return Err(account_changed()),
                    response=runtime.graphql.document_pdf(self.document_id())=>response?,
                };
                self.active()?;
                Ok(bytes)
            },
            || self.export_local_pdf(id),
        )
        .await
    }

    async fn export_local_pdf(&self, id: Option<&str>) -> DomainResult<Vec<u8>> {
        self.active()?;
        let scene = self.viewer.export_scene()?;
        let requests = scene.export_assets(id)?;
        let runtime = self.runtime.upgrade().ok_or_else(account_changed)?;
        let mut originals = Vec::new();
        for request in requests {
            let Ok(storage_id) = Uuid::parse_str(&request.storage_id) else {
                continue;
            };
            if let Ok(bytes) = original_image(&runtime, storage_id).await {
                originals.push((request.file_id, bytes));
            }
            self.active()?;
        }
        let id = id.map(str::to_owned);
        let pdf = tokio::task::spawn_blocking(move || {
            let images = originals
                .into_iter()
                .filter_map(|(id, bytes)| {
                    let pixels = image::load_from_memory(&bytes).ok()?.into_rgba8();
                    let (width, height) = pixels.dimensions();
                    let image = PdfImage::from_rgba(width, height, pixels.into_raw()).ok()?;
                    Some((id, image))
                })
                .collect::<BTreeMap<_, _>>();
            scene.export_pdf_with_images(id.as_deref(), &images)
        })
        .await
        .map_err(|_| DomainError::Unavailable("whiteboard PDF export was interrupted".into()))??;
        self.active()?;
        Ok(pdf)
    }
    pub fn pointer_batch(
        &self,
        samples: &[BoardPointerSample],
        camera: BoardCamera,
    ) -> DomainResult<()> {
        self.active()?;
        self.viewer.pointer_batch(samples, camera)
    }
    pub fn command(&self, command: BoardCommand) -> DomainResult<()> {
        self.active()?;
        if let BoardCommand::InsertImage {
            ref file_id,
            ref storage_id,
            ..
        } = command
        {
            let valid_id = file_id.len() == 40
                && file_id
                    .bytes()
                    .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase());
            let matching = self
                .viewer
                .image_locator(file_id)?
                .and_then(|id| Uuid::parse_str(&id).ok());
            if !valid_id
                || Uuid::parse_str(storage_id).ok().filter(|id| !id.is_nil()) != matching
                || matching.is_none()
            {
                return Err(DomainError::Forbidden(
                    "upload a whiteboard image before inserting its file locator".into(),
                ));
            }
        }
        self.viewer.command(command)
    }
    pub fn send_reaction(&self, emoji: String, x: f64, y: f64) -> DomainResult<()> {
        self.active()?;
        self.viewer.send_reaction(emoji, x, y)
    }
    pub fn start_timer(&self, duration_secs: u32) -> DomainResult<()> {
        self.active()?;
        self.viewer.start_timer(duration_secs)
    }
    pub fn cancel_timer(&self) -> DomainResult<()> {
        self.active()?;
        self.viewer.cancel_timer()
    }
    pub async fn upload_board_image(&self, input: BoardImageUpload) -> DomainResult<String> {
        let status = self.status()?;
        if !status.editable {
            return Err(DomainError::Forbidden(
                "this whiteboard session cannot be edited".into(),
            ));
        }
        let BoardImageUpload {
            filename,
            mime_type,
            bytes,
            x,
            y,
            width,
            height,
        } = input;
        if !(BoardRect {
            x,
            y,
            width,
            height,
        })
        .is_valid()
            || width <= 0.
            || height <= 0.
            || bytes.is_empty()
            || !mime_type.trim().to_ascii_lowercase().starts_with("image/")
        {
            return Err(DomainError::InvalidConfig(
                "invalid whiteboard image upload".into(),
            ));
        }
        let runtime = self.runtime.upgrade().ok_or_else(account_changed)?;
        let (file_id, bytes) =
            tokio::task::spawn_blocking(move || (crate::board_image_id::file_id(&bytes), bytes))
                .await
                .map_err(|_| {
                    DomainError::Unavailable("whiteboard image hashing was interrupted".into())
                })?;
        self.active()?;
        let storage_id = if let Some(locator) = self.viewer.image_locator(&file_id)? {
            locator
        } else {
            let mut cancel = self.cancel.clone();
            tokio::select! {
                biased;
                _=cancel.wait_for(|&stop|stop)=>return Err(account_changed()),
                storage=runtime.graphql.upload_board_image(self.document_id(),&mime_type,&filename,bytes)=>storage?.to_string(),
            }
        };
        // Finish the upload before publishing the image and its locator together.
        self.active()?;
        self.viewer.command(BoardCommand::InsertImage {
            file_id: file_id.clone(),
            storage_id,
            width,
            height,
            x,
            y,
        })?;
        Ok(file_id)
    }
    pub async fn export_excalidraw_json(&self) -> DomainResult<String> {
        self.active()?;
        let (json, scene) = self.viewer.export_excalidraw_scene()?;
        let assets = scene.export_assets(None)?;
        let mut scene: serde_json::Value =
            serde_json::from_str(&json).map_err(|e| DomainError::Protocol(e.to_string()))?;
        let runtime = if assets.is_empty() {
            None
        } else {
            Some(self.runtime.upgrade().ok_or_else(account_changed)?)
        };
        let mut files = serde_json::Map::new();
        let mut cancel = self.cancel.clone();
        let exported_at = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default()
            .as_millis() as u64;
        for request in assets {
            let bytes = async {
                let id = Uuid::parse_str(&request.storage_id)
                    .map_err(|_| DomainError::InvalidId("invalid board image identifier".into()))?;
                runtime
                    .as_ref()
                    .expect("runtime for asset downloads")
                    .graphql
                    .board_image_with_type(id, BoardImageSize::Original)
                    .await
            };
            let response = tokio::select! {
                biased;
                _=cancel.wait_for(|&stop|stop)=>return Err(account_changed()),
                response=bytes=>response,
            };
            if let Ok((mime, bytes)) = response
                && let Ok(Some(url)) =
                    tokio::task::spawn_blocking(move || export_image_url(&mime, &bytes)).await
            {
                files.insert(request.file_id.clone(),serde_json::json!({"id":request.file_id,"mimeType":url.1,"dataURL":url.0,"created":exported_at,"lastRetrieved":exported_at}));
            }
        }
        // Keep the placement so a reader can identify the missing image.
        // Excalidraw treats an absent binary file as pending.
        if let Some(elements) = scene["elements"].as_array_mut() {
            for element in elements
                .iter_mut()
                .filter(|e| e["type"] == "image" && e["status"] == "saved")
            {
                if !element["fileId"]
                    .as_str()
                    .is_some_and(|id| files.contains_key(id))
                {
                    element["status"] = serde_json::json!("pending");
                }
            }
        }
        scene["files"] = serde_json::Value::Object(files);
        self.active()?;
        Ok(scene.to_string())
    }
    pub fn retry(&self) -> DomainResult<()> {
        self.active()?;
        self.viewer.retry()
    }
    pub fn discard_local_edits(&self) -> DomainResult<()> {
        self.active()?;
        self.viewer.discard_local_edits()
    }
    pub fn reload_saved(&self) -> DomainResult<()> {
        self.active()?;
        self.viewer.reload_saved()
    }
    pub fn close(&self) -> DomainResult<()> {
        self.viewer.close()
    }
    pub async fn resolve_asset(
        &self,
        storage_id: &str,
        size: BoardImageSize,
    ) -> DomainResult<String> {
        self.status()?;
        let runtime = self.runtime.upgrade().ok_or_else(account_changed)?;
        resolve_image(&runtime, storage_id, size).await
    }
}

impl MessengerEngine {
    pub async fn open_whiteboard(
        &self,
        id: DocumentId,
        intent: DocumentIntent,
    ) -> DomainResult<Arc<WhiteboardSession>> {
        self.open_board(id, intent, None).await
    }

    pub async fn open_whiteboard_with_identity(
        &self,
        id: DocumentId,
        intent: DocumentIntent,
        identity: CollabIdentity,
    ) -> DomainResult<Arc<WhiteboardSession>> {
        self.open_board(id, intent, Some(identity)).await
    }

    async fn open_board(
        &self,
        id: DocumentId,
        intent: DocumentIntent,
        identity: Option<CollabIdentity>,
    ) -> DomainResult<Arc<WhiteboardSession>> {
        let runtime = self.require_runtime().await?;
        let origin = self.config.graphql_url.clone();
        let events = self.events.clone();
        tokio::task::spawn_blocking(move || {
            open_board_document(&runtime, &origin, &events, id, intent, identity, false)?
                .ok_or_else(account_changed)
        })
        .await
        .map_err(|_| DomainError::Unavailable("opening the whiteboard was interrupted".into()))?
    }

    pub async fn resolve_board_image_asset(
        &self,
        storage_id: &str,
        size: BoardImageSize,
    ) -> DomainResult<String> {
        let runtime = self.require_runtime().await?;
        resolve_image(&runtime, storage_id, size).await
    }
}

pub(crate) fn open_board_document(
    runtime: &Arc<ActiveRuntime>,
    origin: &url::Url,
    events: &CoreEventBus,
    id: DocumentId,
    intent: DocumentIntent,
    identity: Option<CollabIdentity>,
    background: bool,
) -> DomainResult<Option<Arc<WhiteboardSession>>> {
    let identity = if background {
        None
    } else {
        let identity = match identity {
            Some(identity) => identity,
            None => CollabIdentity {
                name: runtime
                    .store
                    .get_actor_profiles(&[runtime.actor_id])?
                    .remove(&runtime.actor_id)
                    .and_then(|profile| profile.display_name)
                    .unwrap_or_default(),
                color: "#5c7cfa".into(),
            },
        };
        Some(identity)
    };
    let mut sessions = runtime.documents.lock().unwrap_or_else(|e| e.into_inner());
    if *runtime.cancel_tx.borrow() {
        return Err(account_changed());
    }
    if let Some(existing) = sessions.get(&id).filter(|entry| entry.active()) {
        if background {
            return Ok(None);
        }
        if let RegisteredDocument::Whiteboard(document) = existing {
            if let Some(board) = document.upgrade() {
                if board.intent == intent {
                    if let Some(window) = board.window(runtime, identity.clone()) {
                        return Ok(Some(window));
                    }
                } else if !board.session.release_background() {
                    return Err(DomainError::Unavailable(
                        "whiteboard already open with a different viewing intent".into(),
                    ));
                }
            }
        } else {
            return Err(DomainError::Unavailable(
                "the document already has a memo session".into(),
            ));
        }
    }
    let store = Arc::new(SqliteJournal(
        runtime.store.clone(),
        DocumentKind::Whiteboard,
    ));
    let cancel = runtime.cancel_tx.subscribe();
    let session = if background {
        BoardSession::open_background(id, origin, runtime.collab_tokens.clone(), store, cancel)?
    } else {
        BoardSession::open(
            id,
            intent,
            origin,
            runtime.collab_tokens.clone(),
            store,
            identity.expect("interactive sessions have an identity"),
            cancel,
        )?
    };
    let board = Arc::new(BoardDocument {
        id: Uuid::new_v4(),
        document_id: id,
        intent,
        session,
        pending: AtomicBool::new(false),
        events: events.clone(),
        epoch: runtime.session_epoch,
    });
    let view = if background {
        None
    } else {
        board.window(runtime, None)
    };
    sessions.insert(id, RegisteredDocument::Whiteboard(Arc::downgrade(&board)));
    let weak_runtime = Arc::downgrade(runtime);
    let mut changed = board.session.subscribe();
    tokio::spawn(async move {
        let mut interactive = !background;
        loop {
            interactive |= board.session.has_windows();
            if interactive {
                board.signal();
            }
            if board.phase() == CollabPhase::Closed {
                if let Some(runtime) = weak_runtime.upgrade() {
                    let mut sessions = runtime.documents.lock().unwrap_or_else(|e| e.into_inner());
                    if matches!(sessions.get(&id),Some(RegisteredDocument::Whiteboard(entry)) if entry.ptr_eq(&Arc::downgrade(&board)))
                    {
                        sessions.remove(&id);
                    }
                    runtime.collab_journal_changed.notify_one();
                }
                break;
            }
            if changed.changed().await.is_err() {
                break;
            }
        }
    });
    Ok(view)
}

async fn route_board_pdf(
    status: CollabStatus,
    frame: Option<&str>,
    persist: impl AsyncFnOnce() -> DomainResult<()>,
    canonical: impl AsyncFnOnce() -> DomainResult<Vec<u8>>,
    local: impl AsyncFnOnce() -> DomainResult<Vec<u8>>,
) -> DomainResult<Vec<u8>> {
    if frame.is_none() && status.phase == CollabPhase::Live {
        if !status.view_only && status.has_unsaved_edits {
            match persist().await {
                Ok(()) => {}
                Err(DomainError::Unavailable(_) | DomainError::Network(_)) => return local().await,
                Err(error) => return Err(error),
            }
        }
        match canonical().await {
            Err(DomainError::Unavailable(_) | DomainError::Network(_)) => {}
            result => return result,
        }
    }
    local().await
}

fn export_image_url(mime: &str, bytes: &[u8]) -> Option<(String, String)> {
    if mime == "image/svg+xml" {
        // SVGs are transported as vector data. The raster decoder has no SVG
        // codec, so check the document type before embedding the original.
        let svg = std::str::from_utf8(bytes).ok()?;
        let root = svg.match_indices("<").find_map(|(i, _)| {
            let next = &svg[i + 1..];
            (!next.starts_with(['!', '?'])).then_some(next)
        })?;
        if !root.strip_prefix("svg").is_some_and(|rest| {
            rest.starts_with(|c: char| c.is_whitespace() || c == '>' || c == '/')
        }) {
            return None;
        }
    } else {
        image::load_from_memory(bytes).ok()?;
    }
    Some((
        crate::board_image_id::data_url(mime, bytes),
        mime.to_owned(),
    ))
}

fn image_key(id: Uuid, size: BoardImageSize) -> String {
    format!("whiteboard-image:{id}/{size:?}")
}

async fn download_image(
    runtime: &ActiveRuntime,
    id: Uuid,
    size: BoardImageSize,
) -> DomainResult<Vec<u8>> {
    let mut cancel = runtime.cancel_tx.subscribe();
    let bytes = tokio::select! {
        biased;
        _ = cancel.wait_for(|&stop|stop) => return Err(account_changed()),
        response = runtime.graphql.board_image(id,size) => response?,
    };
    if *cancel.borrow() {
        return Err(account_changed());
    }
    Ok(bytes)
}

async fn original_image(runtime: &ActiveRuntime, id: Uuid) -> DomainResult<Vec<u8>> {
    let size = BoardImageSize::Original;
    let key = image_key(id, size);
    if let Some(path) = runtime
        .store
        .get_cached_media(&key, MediaVariant::Original)?
        && let Ok(bytes) = tokio::fs::read(path).await
    {
        return Ok(bytes);
    }
    let bytes = download_image(runtime, id, size).await?;
    // The export owns the downloaded bytes even if a small or busy LRU
    // evicts the cache entry before replay begins.
    let _ = runtime
        .store
        .put_cached_media(&key, MediaVariant::Original, &bytes);
    Ok(bytes)
}

async fn resolve_image(
    runtime: &ActiveRuntime,
    storage_id: &str,
    size: BoardImageSize,
) -> DomainResult<String> {
    let id = Uuid::parse_str(storage_id)
        .map_err(|_| DomainError::InvalidId("invalid board image identifier".into()))?;
    let key = image_key(id, size);
    if *runtime.cancel_tx.borrow() {
        return Err(account_changed());
    }
    let file = if let Some(file) = runtime
        .store
        .get_cached_media(&key, MediaVariant::Original)?
    {
        file
    } else {
        let bytes = download_image(runtime, id, size).await?;
        runtime
            .store
            .put_cached_media(&key, MediaVariant::Original, &bytes)?
    };
    file.into_os_string()
        .into_string()
        .map_err(|_| DomainError::Storage("board asset path is not UTF-8".into()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use alkemio_auth::StaticTokenProvider;
    use alkemio_store::LocalStore;
    use std::time::Duration;

    #[tokio::test]
    async fn live_whole_board_pdf_persists_before_calling_document_service() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = url::Url::parse(&format!(
            "http://{}/graphql",
            listener.local_addr().unwrap()
        ))
        .unwrap();
        let graphql = alkemio_graphql::AlkemioGraphqlClient::new(
            reqwest::Client::new(),
            url,
            Arc::new(StaticTokenProvider::new("fixture-token")),
        );
        let id = DocumentId(Uuid::from_u128(75));
        let saved = Arc::new(AtomicBool::new(false));
        let server_saved = saved.clone();
        let server = tokio::spawn(async move {
            let (mut socket, _) = listener.accept().await.unwrap();
            let mut request = Vec::new();
            let mut bytes = [0u8; 1024];
            while !request.ends_with(b"\r\n\r\n") {
                let len = socket.read(&mut bytes).await.unwrap();
                assert!(len > 0);
                request.extend_from_slice(&bytes[..len]);
            }
            assert!(server_saved.load(Ordering::Acquire));
            let request = String::from_utf8(request).unwrap();
            assert_eq!(
                request.lines().next().unwrap(),
                format!("GET /api/private/rest/document/{}/pdf HTTP/1.1", id.0)
            );
            assert!(
                request
                    .lines()
                    .any(|line| line.eq_ignore_ascii_case("authorization: Bearer fixture-token"))
            );
            socket.write_all(b"HTTP/1.1 200 OK\r\nContent-Type: application/pdf\r\nContent-Length: 8\r\nConnection: close\r\n\r\n%PDF-1.7").await.unwrap();
        });
        let result = route_board_pdf(
            pdf_status(CollabPhase::Live),
            None,
            async || {
                saved.store(true, Ordering::Release);
                Ok(())
            },
            async || graphql.document_pdf(id).await,
            async || panic!("live whole-board export used the local renderer"),
        )
        .await
        .unwrap();
        assert_eq!(result, b"%PDF-1.7");
        server.await.unwrap();
    }

    fn pdf_status(phase: CollabPhase) -> CollabStatus {
        CollabStatus {
            phase,
            save: alkemio_domain::CollabSaveState::Saving,
            banner: None,
            editable: true,
            view_only: false,
            has_unsaved_edits: true,
            users: 1,
        }
    }

    #[tokio::test]
    async fn offline_or_single_frame_pdf_uses_local_vector_renderer() {
        let board = alkemio_collab::board::Board::default();
        board
            .apply(include_bytes!(
                "../../alkemio-collab/tests/fixtures/board-viewer.v1"
            ))
            .unwrap();
        let mut scene = alkemio_collab::board::scene::Scene::default();
        scene.refresh(&board);
        let frame = &scene.frames()[0];
        let media = format!("/MediaBox [0 0 {} {}]", frame.width, frame.height);
        for (phase, id) in [
            (CollabPhase::Offline, None),
            (CollabPhase::Reconnecting, None),
            (CollabPhase::Live, Some(frame.id.as_str())),
        ] {
            let output = route_board_pdf(
                pdf_status(phase),
                id,
                async || panic!("local PDF tried to persist"),
                async || panic!("local PDF contacted the document service"),
                async || scene.export_pdf(id),
            )
            .await
            .unwrap();
            let pdf = String::from_utf8_lossy(&output);
            assert!(pdf.starts_with("%PDF-1.4"));
            assert!(pdf.contains("W n"));
            if id.is_some() {
                assert!(pdf.contains(&media));
                assert_eq!(pdf.matches("/Type /Page ").count(), 1);
            }
        }
    }

    #[tokio::test]
    async fn whole_board_pdf_propagates_a_failed_durability_barrier() {
        let result = route_board_pdf(
            pdf_status(CollabPhase::Live),
            None,
            async || Err(DomainError::Storage("fixture journal failure".into())),
            async || panic!("PDF requested before persisted reply"),
            async || panic!("live export silently fell back to the local PDF"),
        )
        .await;
        assert!(matches!(result, Err(DomainError::Storage(_))));
    }

    #[tokio::test]
    async fn live_export_falls_back_when_the_save_confirmation_is_unavailable() {
        for error in [
            DomainError::Unavailable("fixture durability timeout".into()),
            DomainError::Network("fixture connection lost".into()),
        ] {
            let pdf = route_board_pdf(
                pdf_status(CollabPhase::Live),
                None,
                async || Err(error),
                async || panic!("canonical export requires save confirmation"),
                async || Ok(b"%PDF-1.4".to_vec()),
            )
            .await
            .unwrap();
            assert_eq!(pdf, b"%PDF-1.4");
        }
        for error in [
            DomainError::NotFound("fixture missing document".into()),
            DomainError::Forbidden("fixture denied document".into()),
            DomainError::InvalidConfig("fixture document size limit".into()),
            DomainError::Protocol("fixture document content refusal".into()),
        ] {
            let expected = error.to_string();
            let result = route_board_pdf(
                pdf_status(CollabPhase::Live),
                None,
                async || Err(error),
                async || panic!("canonical export requires save confirmation"),
                async || panic!("denied export must surface the error"),
            )
            .await;
            assert_eq!(result.unwrap_err().to_string(), expected);
        }
    }

    #[tokio::test]
    async fn whole_board_pdf_falls_back_only_for_transient_canonical_failures() {
        let saved = AtomicBool::new(false);
        for error in [
            DomainError::Unavailable("fixture HTTP 503".into()),
            DomainError::Network("fixture connection lost".into()),
        ] {
            saved.store(false, Ordering::Relaxed);
            let output = route_board_pdf(
                pdf_status(CollabPhase::Live),
                None,
                async || {
                    saved.store(true, Ordering::Relaxed);
                    Ok(())
                },
                async || {
                    assert!(saved.load(Ordering::Relaxed));
                    Err(error)
                },
                async || Ok(b"%PDF-1.4".to_vec()),
            )
            .await
            .unwrap();
            assert_eq!(output, b"%PDF-1.4");
        }
        let denied = route_board_pdf(
            pdf_status(CollabPhase::Live),
            None,
            async || Ok(()),
            async || Err(DomainError::NotFound("fixture hidden document".into())),
            async || panic!("the canonical endpoint can conceal a denied read with 404"),
        )
        .await;
        assert!(matches!(denied, Err(DomainError::NotFound(_))));
    }

    #[test]
    fn excalidraw_asset_export_does_not_embed_corrupt_images() {
        assert!(export_image_url("image/png", b"not an image").is_none());
        assert!(export_image_url("image/svg+xml", b"<html></html>").is_none());
        assert!(export_image_url("image/svg+xml", b"<svg viewBox='0 0 1 1'></svg>").is_some());
    }

    #[tokio::test]
    async fn writable_whiteboard_survives_offline_close_and_sqlite_reopen() {
        let directory = tempfile::tempdir().unwrap();
        let id = DocumentId(Uuid::from_u128(27));
        let origin = url::Url::parse("http://127.0.0.1:0/graphql").unwrap();
        let store = Arc::new(LocalStore::open(directory.path(), 0).unwrap());
        store.checkpoint_collab(id, &[0, 0], true, None).unwrap();
        let cancel = watch::channel(false).0;
        let open = |store: Arc<LocalStore>| {
            BoardSession::open(
                id,
                DocumentIntent::Edit,
                &origin,
                Arc::new(StaticTokenProvider::new("fixture-token")),
                Arc::new(SqliteJournal(store, DocumentKind::Whiteboard)),
                CollabIdentity {
                    name: "Fixture".into(),
                    color: "#222222".into(),
                },
                cancel.subscribe(),
            )
            .unwrap()
        };
        let session = open(store.clone());
        let window = session.attach().unwrap();
        let other = session.attach().unwrap();
        assert!(window.status().unwrap().editable);
        window
            .command(BoardCommand::InsertImage {
                file_id: "b".repeat(40),
                storage_id: Uuid::from_u128(28).to_string(),
                width: 64.,
                height: 48.,
                x: 8.,
                y: 12.,
            })
            .unwrap();
        assert_eq!(store.load_collab(id).unwrap().journal.len(), 1);
        assert_eq!(
            window.take_frame(None).unwrap().ui.unwrap().selection_count,
            1
        );
        assert_eq!(
            other.take_frame(None).unwrap().ui.unwrap().selection_count,
            0
        );
        window.close().unwrap();
        assert_eq!(other.take_frame(None).unwrap().upserts.len(), 1);
        drop(other);
        drop(window);
        let mut changes = session.subscribe();
        tokio::time::timeout(Duration::from_secs(5), async {
            while session.status().phase != CollabPhase::Closed {
                changes.changed().await.unwrap();
            }
        })
        .await
        .unwrap();
        drop(session);
        drop(store);

        let store = Arc::new(LocalStore::open(directory.path(), 0).unwrap());
        let restored = open(store.clone());
        let window = restored.attach().unwrap();
        let frame = window.take_frame(None).unwrap();
        assert_eq!(frame.upserts.len(), 1);
        assert_eq!(
            frame.asset_requests[0].storage_id,
            Uuid::from_u128(28).to_string()
        );
        assert!(window.status().unwrap().has_unsaved_edits);
        assert_eq!(store.load_collab(id).unwrap().journal.len(), 1);
        store
            .set_collab_blocked(id, Some(alkemio_domain::CollabBanner::ContentRefused))
            .unwrap();
        window.discard_local_edits().unwrap();
        let cleared = store.load_collab(id).unwrap();
        assert!(cleared.journal.is_empty() && cleared.snapshot.is_none());
        assert_eq!(store.collab_blocked(id).unwrap(), None);
        window.close().unwrap();
    }
}
