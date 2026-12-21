// SPDX-License-Identifier: EUPL-1.2

use std::collections::BTreeMap;
use std::sync::{
    Arc,
    atomic::{AtomicBool, AtomicU64, Ordering},
};

use alkemio_collab::{BoardSession, BoardViewer, board::PdfImage};
use alkemio_domain::{
    BoardFrame, BoardImageSize, BoardPoint, BoardPointerButton, BoardPointerTool, BoardRect,
    CollabIdentity, CollabPhase, CollabStatus, DocumentId, DocumentIntent, DomainError,
    DomainResult, MediaVariant,
};
use tokio::sync::watch;
use uuid::Uuid;

use crate::{ActiveRuntime, CoreEvent, CoreEventBus, MessengerEngine, collab::SqliteJournal};

pub(crate) struct BoardDocument {
    id: Uuid,
    document_id: DocumentId,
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

    fn window(self: &Arc<Self>, runtime: &Arc<ActiveRuntime>) -> Option<Arc<WhiteboardSession>> {
        let viewer = self.session.attach()?;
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
    pub fn retry(&self) -> DomainResult<()> {
        self.active()?;
        self.viewer.retry()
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
        if intent != DocumentIntent::View {
            return Err(DomainError::Forbidden("whiteboards are view-only".into()));
        }
        let runtime = self.require_runtime().await?;
        let mut sessions = runtime.boards.lock().unwrap_or_else(|e| e.into_inner());
        if *runtime.cancel_tx.borrow() {
            return Err(account_changed());
        }
        if let Some(board) = sessions.get(&id).and_then(std::sync::Weak::upgrade)
            && let Some(view) = board.window(&runtime)
        {
            return Ok(view);
        }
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
        let session = BoardSession::open(
            id,
            intent,
            &self.config.graphql_url,
            runtime.collab_tokens.clone(),
            Arc::new(SqliteJournal(runtime.store.clone())),
            identity,
            runtime.cancel_tx.subscribe(),
        )?;
        let board = Arc::new(BoardDocument {
            id: Uuid::new_v4(),
            document_id: id,
            session,
            pending: AtomicBool::new(false),
            events: self.events.clone(),
            epoch: runtime.session_epoch,
        });
        let view = board.window(&runtime).ok_or_else(account_changed)?;
        sessions.insert(id, Arc::downgrade(&board));
        let weak_runtime = Arc::downgrade(&runtime);
        let mut changed = board.session.subscribe();
        tokio::spawn(async move {
            loop {
                board.signal();
                if board.session.status().phase == CollabPhase::Closed {
                    if let Some(runtime) = weak_runtime.upgrade() {
                        let mut sessions = runtime.boards.lock().unwrap_or_else(|e| e.into_inner());
                        if sessions
                            .get(&id)
                            .is_some_and(|entry| entry.ptr_eq(&Arc::downgrade(&board)))
                        {
                            sessions.remove(&id);
                        }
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

    pub async fn resolve_board_image_asset(
        &self,
        storage_id: &str,
        size: BoardImageSize,
    ) -> DomainResult<String> {
        let runtime = self.require_runtime().await?;
        resolve_image(&runtime, storage_id, size).await
    }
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
