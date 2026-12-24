// SPDX-License-Identifier: EUPL-1.2

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};

use alkemio_collab::{DocumentSession, JournalStore, StoredDocument};
use alkemio_domain::{
    CollabBanner, CollabIdentity, CollabPhase, CollabStatus, DocumentId, DocumentInfo,
    DocumentIntent, DocumentKind, DocumentRef, DomainError, DomainResult, MemoChanges, MemoCommand,
    MemoSelection, MemoSnapshot,
};
use alkemio_graphql::AlkemioGraphqlClient;
use alkemio_store::LocalStore;
use tokio::sync::watch;
use uuid::Uuid;

use crate::{ActiveRuntime, CoreEvent, CoreEventBus, MessengerEngine};

pub(crate) struct SqliteJournal(pub(crate) Arc<LocalStore>, pub(crate) DocumentKind);

impl JournalStore for SqliteJournal {
    fn load(&self, id: DocumentId) -> DomainResult<StoredDocument> {
        let rows = self.0.load_collab(id)?;
        Ok(StoredDocument {
            snapshot: rows.snapshot,
            journal: rows.journal,
            writable: rows.writable,
        })
    }

    fn append(&self, id: DocumentId, update: &[u8]) -> DomainResult<u64> {
        self.0.append_collab_for(id, self.1, update)
    }

    fn checkpoint(
        &self,
        id: DocumentId,
        snapshot: &[u8],
        writable: bool,
        through: Option<u64>,
    ) -> DomainResult<()> {
        self.0.checkpoint_collab(id, snapshot, writable, through)
    }

    fn discard(&self, id: DocumentId) -> DomainResult<()> {
        self.0.discard_collab(id)
    }
    fn blocked(&self, id: DocumentId) -> DomainResult<Option<CollabBanner>> {
        self.0.collab_blocked(id)
    }

    fn set_blocked(&self, id: DocumentId, banner: Option<CollabBanner>) -> DomainResult<()> {
        self.0.set_collab_blocked(id, banner)
    }
}

/// A document's journal and transport survive the last window long enough to drain.
pub(crate) struct MemoDocument {
    id: Uuid,
    document_id: DocumentId,
    intent: DocumentIntent,
    session: DocumentSession,
    graphql: AlkemioGraphqlClient,
    cancel: watch::Receiver<bool>,
    events: CoreEventBus,
    epoch: u64,
    signal_pending: AtomicBool,
    windows: Mutex<usize>,
}

/// An independent lease and Flow Mirror cursor for one window.
pub struct MemoSession {
    document: Arc<MemoDocument>,
    cursor: Mutex<Option<MemoCursor>>,
}

#[derive(Default)]
struct MemoCursor {
    previous: MemoSnapshot,
    pulled: u64,
}

pub(crate) enum RegisteredDocument {
    Memo(std::sync::Weak<MemoDocument>),
    Whiteboard(std::sync::Weak<crate::board::BoardDocument>),
}

impl RegisteredDocument {
    pub(crate) fn active(&self) -> bool {
        match self {
            Self::Memo(document) => document
                .upgrade()
                .is_some_and(|doc| doc.session.status().phase != CollabPhase::Closed),
            Self::Whiteboard(document) => document
                .upgrade()
                .is_some_and(|doc| doc.phase() != CollabPhase::Closed),
        }
    }
}

impl MemoDocument {
    fn open_window(
        self: &Arc<Self>,
        intent: DocumentIntent,
        identity: Option<CollabIdentity>,
    ) -> DomainResult<Option<Arc<MemoSession>>> {
        let mut windows = self.windows.lock().unwrap_or_else(|e| e.into_inner());
        if self.session.status().phase == CollabPhase::Closed {
            return Ok(None);
        }
        if self.intent != intent {
            if self.session.release_background() {
                return Ok(None);
            }
            return Err(DomainError::Unavailable(
                "the memo is already open with a different viewing intent".into(),
            ));
        }
        if !self.session.reopen_with_identity(identity) {
            return Ok(None);
        }
        *windows += 1;
        self.signal_pending.store(false, Ordering::Release);
        Ok(Some(Arc::new(MemoSession {
            document: self.clone(),
            cursor: Mutex::new(Some(MemoCursor::default())),
        })))
    }

    fn release_window(&self, abandoned: bool) -> DomainResult<()> {
        let mut windows = self.windows.lock().unwrap_or_else(|e| e.into_inner());
        if *windows == 1
            && let Err(error) = self.session.close()
        {
            if !abandoned {
                return Err(error);
            }
            self.session.close_abandoned();
        }
        *windows -= 1;
        Ok(())
    }

    fn signal(&self) {
        if !self.signal_pending.swap(true, Ordering::AcqRel) {
            self.events.send_for_session(
                self.epoch,
                CoreEvent::DocumentChanged {
                    session_id: self.id,
                },
            );
        }
    }
}

impl MemoSession {
    pub fn id(&self) -> Uuid {
        self.document.id
    }

    pub fn document_id(&self) -> DocumentId {
        self.document.document_id
    }

    fn window(&self) -> DomainResult<MutexGuard<'_, Option<MemoCursor>>> {
        let cursor = self.cursor.lock().unwrap_or_else(|e| e.into_inner());
        if *self.document.cancel.borrow() {
            Err(DomainError::Unavailable(
                "the authenticated session has changed".into(),
            ))
        } else if cursor.is_none() {
            Err(DomainError::Unavailable("the memo window is closed".into()))
        } else {
            Ok(cursor)
        }
    }

    pub fn status(&self) -> DomainResult<CollabStatus> {
        let _window = self.window()?;
        Ok(self.document.session.status())
    }

    pub fn snapshot(&self) -> DomainResult<MemoSnapshot> {
        let mut window = self.window()?;
        let cursor = window.as_mut().unwrap();
        cursor.pulled = *self.document.session.subscribe().borrow();
        let snapshot = self.document.session.snapshot();
        cursor.previous = snapshot.clone();
        Ok(snapshot)
    }

    pub fn park(&self) {
        if let Ok(window) = self.window() {
            self.document.signal_pending.store(false, Ordering::Release);
            if *self.document.session.subscribe().borrow() > window.as_ref().unwrap().pulled {
                self.document.signal();
            }
        }
    }

    pub fn take_changes(&self) -> DomainResult<MemoChanges> {
        let mut window = self.window()?;
        let cursor = window.as_mut().unwrap();
        cursor.pulled = *self.document.session.subscribe().borrow();
        let snapshot = self.document.session.snapshot();
        let patches = alkemio_collab::memo::diff(&cursor.previous, snapshot.clone());
        cursor.previous = snapshot;
        Ok(patches)
    }

    pub fn command(&self, revision: u64, command: MemoCommand) -> DomainResult<()> {
        let _window = self.window()?;
        self.document.session.command(revision, command)
    }

    pub fn set_selection(
        &self,
        revision: u64,
        selection: Option<MemoSelection>,
    ) -> DomainResult<()> {
        let _window = self.window()?;
        self.document.session.selection(revision, selection)
    }

    pub fn retry(&self) -> DomainResult<()> {
        let _window = self.window()?;
        self.document.session.retry()
    }

    pub fn reload_saved(&self) -> DomainResult<()> {
        let _window = self.window()?;
        self.document.session.reload_saved()
    }

    pub fn close(&self) -> DomainResult<()> {
        let mut window = self.cursor.lock().unwrap_or_else(|e| e.into_inner());
        if window.is_some() {
            self.document.release_window(false)?;
            *window = None;
        }
        Ok(())
    }

    pub fn export_markdown(&self) -> DomainResult<String> {
        let _window = self.window()?;
        Ok(self.document.session.markdown())
    }

    pub async fn persist(&self) -> DomainResult<()> {
        drop(self.window()?);
        self.document.session.persist().await
    }

    pub async fn export_pdf(&self) -> DomainResult<Vec<u8>> {
        drop(self.window()?);
        let mut cancel = self.document.cancel.clone();
        tokio::select! {
            biased;
            _ = cancel.wait_for(|&stop| stop) => Err(DomainError::Unavailable("the authenticated session has changed".into())),
            result = async {
                self.document.session.persist().await?;
                self.document.graphql.memo_pdf(self.document_id()).await
            } => result,
        }
    }
}

impl Drop for MemoSession {
    fn drop(&mut self) {
        if self
            .cursor
            .get_mut()
            .unwrap_or_else(|e| e.into_inner())
            .take()
            .is_some()
        {
            let _ = self.document.release_window(true);
        }
    }
}

impl MessengerEngine {
    pub async fn document_info(&self, id: DocumentId) -> DomainResult<Option<DocumentInfo>> {
        let rt = self.require_runtime().await?;
        let mut cancel = rt.cancel_tx.subscribe();
        tokio::select! {
            biased;
            _ = cancel.wait_for(|&stop| stop) => Err(DomainError::Unavailable("the authenticated session has changed".into())),
            response = rt.graphql.collab_document(DocumentRef::Id(id)) => response,
        }
    }

    pub async fn resolve_document_link(&self, url: &str) -> DomainResult<Option<DocumentInfo>> {
        let Some(reference) = DocumentRef::from_link(&self.config.graphql_url, url) else {
            return Ok(None);
        };
        let rt = self.require_runtime().await?;
        let mut cancel = rt.cancel_tx.subscribe();
        tokio::select! {
            biased;
            _ = cancel.wait_for(|&stop| stop) => Err(DomainError::Unavailable("the authenticated session has changed".into())),
            response = rt.graphql.collab_document(reference) => response,
        }
    }

    pub async fn rename_document(&self, id: DocumentId, title: &str) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        let mut cancel = rt.cancel_tx.subscribe();
        tokio::select! {
            biased;
            _ = cancel.wait_for(|&stop| stop) => Err(DomainError::Unavailable("the authenticated session has changed".into())),
            result = rt.graphql.rename_collab_document(id, title) => result,
        }
    }

    pub async fn delete_document(&self, id: DocumentId) -> DomainResult<()> {
        let rt = self.require_runtime().await?;
        let mut cancel = rt.cancel_tx.subscribe();
        tokio::select! {
            biased;
            _ = cancel.wait_for(|&stop| stop) => Err(DomainError::Unavailable("the authenticated session has changed".into())),
            result = rt.graphql.delete_collab_document(id) => result,
        }
    }

    pub async fn open_memo(
        &self,
        id: DocumentId,
        intent: DocumentIntent,
        identity: CollabIdentity,
    ) -> DomainResult<Arc<MemoSession>> {
        let rt = self.require_runtime().await?;
        let origin = self.config.graphql_url.clone();
        let events = self.events.clone();
        tokio::task::spawn_blocking(move || {
            open_memo_document(&rt, &origin, &events, id, intent, Some(identity))?.ok_or_else(
                || DomainError::Unavailable("the memo session ended during open".into()),
            )
        })
        .await
        .map_err(|_| DomainError::Unavailable("opening the memo was interrupted".into()))?
    }
}

fn open_memo_document(
    rt: &Arc<ActiveRuntime>,
    origin: &url::Url,
    events: &CoreEventBus,
    id: DocumentId,
    intent: DocumentIntent,
    identity: Option<CollabIdentity>,
) -> DomainResult<Option<Arc<MemoSession>>> {
    let mut sessions = rt.documents.lock().unwrap_or_else(|e| e.into_inner());
    if *rt.cancel_tx.borrow() {
        return Err(DomainError::Unavailable(
            "the authenticated session has changed".into(),
        ));
    }
    if let Some(existing) = sessions.get(&id).filter(|entry| entry.active()) {
        if identity.is_none() {
            return Ok(None);
        }
        if let RegisteredDocument::Memo(document) = existing {
            if let Some(document) = document.upgrade()
                && let Some(window) = document.open_window(intent, identity.clone())?
            {
                return Ok(Some(window));
            }
        } else {
            return Err(DomainError::Unavailable(
                "the document already has a whiteboard session".into(),
            ));
        }
    }
    let cancel = rt.cancel_tx.subscribe();
    let store = Arc::new(SqliteJournal(rt.store.clone(), DocumentKind::Memo));
    let background = identity.is_none();
    let session = match identity {
        Some(identity) => DocumentSession::open(
            id,
            intent,
            origin,
            rt.collab_tokens.clone(),
            store,
            identity,
            cancel.clone(),
        ),
        None => DocumentSession::open_background(
            id,
            origin,
            rt.collab_tokens.clone(),
            store,
            cancel.clone(),
        ),
    }?;
    let memo = Arc::new(MemoDocument {
        id: Uuid::new_v4(),
        document_id: id,
        intent,
        graphql: rt.graphql.clone(),
        events: events.clone(),
        epoch: rt.session_epoch,
        cancel,
        signal_pending: AtomicBool::new(false),
        windows: Mutex::new(0),
        session,
    });
    let window = if background {
        None
    } else {
        memo.open_window(intent, None)?
    };
    sessions.insert(id, RegisteredDocument::Memo(Arc::downgrade(&memo)));
    let weak_rt = Arc::downgrade(rt);
    let mut changed = memo.session.subscribe();
    tokio::spawn(async move {
        let mut checked_draft = false;
        let mut interactive = !background;
        loop {
            let phase = memo.session.status().phase;
            interactive |= *memo.windows.lock().unwrap_or_else(|e| e.into_inner()) > 0;
            if interactive {
                memo.signal();
                if !checked_draft && phase == CollabPhase::Live {
                    checked_draft = true;
                    tokio::spawn(renew_draft(memo.graphql.clone(), memo.cancel.clone(), id));
                }
            }
            if phase == CollabPhase::Closed {
                if let Some(rt) = weak_rt.upgrade() {
                    let mut sessions = rt.documents.lock().unwrap_or_else(|e| e.into_inner());
                    if matches!(sessions.get(&id),Some(RegisteredDocument::Memo(session)) if session.ptr_eq(&Arc::downgrade(&memo)))
                    {
                        sessions.remove(&id);
                    }
                    rt.collab_journal_changed.notify_one();
                }
                break;
            }
            if changed.changed().await.is_err() {
                break;
            }
        }
    });
    Ok(window)
}

/// Reuses each document's transport and its reconnect schedule. The scanner
/// only retries discovery, including metadata lookups for older journals.
pub(crate) fn start_journal_drain(rt: &Arc<ActiveRuntime>, origin: url::Url, events: CoreEventBus) {
    let wake = rt.collab_journal_changed.clone();
    let mut cancel = rt.cancel_tx.subscribe();
    let runtime = Arc::downgrade(rt);
    tokio::spawn(async move {
        loop {
            let Some(rt) = runtime.upgrade() else { break };
            let retry = tokio::select! {
                biased;
                _ = cancel.wait_for(|&stop| stop) => break,
                retry = resume_closed_journals(rt, &origin, &events) => retry,
            };
            tokio::select! {
                biased;
                _ = cancel.wait_for(|&stop| stop) => break,
                _ = wake.notified() => {}
                _ = tokio::time::sleep(retry.unwrap_or_default()), if retry.is_some() => {}
            }
        }
    });
}

async fn resume_closed_journals(
    rt: Arc<ActiveRuntime>,
    origin: &url::Url,
    events: &CoreEventBus,
) -> Option<std::time::Duration> {
    use std::time::Duration;
    // Retry discovery at the transport's maximum backoff. The websocket
    // tasks own connection retries once a document's type is known.
    const DISCOVERY_RETRY: Duration = Duration::from_secs(30);
    let runtime = rt.clone();
    let pending = match tokio::task::spawn_blocking(move || {
        let mut pending = runtime.store.pending_collab_documents()?;
        let documents = runtime.documents.lock().unwrap_or_else(|e| e.into_inner());
        pending.retain(|doc| {
            !documents
                .get(&doc.id)
                .is_some_and(RegisteredDocument::active)
        });
        // Open typed journals even if a legacy metadata lookup is slow.
        pending.sort_by_key(|doc| doc.kind.is_none());
        Ok::<_, DomainError>(pending)
    })
    .await
    {
        Ok(Ok(pending)) => pending,
        error => {
            tracing::warn!(?error, "collaboration journal discovery failed");
            return Some(DISCOVERY_RETRY);
        }
    };

    let mut retry: Option<Duration> = None;
    for document in pending {
        let id = document.id;
        let kind = match document.kind {
            Some(kind) => kind,
            None => match rt.graphql.collab_document(DocumentRef::Id(id)).await {
                Ok(Some(info)) => info.card.kind,
                Ok(None) | Err(DomainError::NotFound(_) | DomainError::Forbidden(_)) => continue,
                Err(error) => {
                    let delay = match error {
                        DomainError::RateLimited { retry_after_ms } => {
                            Duration::from_millis(retry_after_ms).max(DISCOVERY_RETRY)
                        }
                        _ => DISCOVERY_RETRY,
                    };
                    tracing::debug!(%error, "collaboration journal type lookup failed");
                    retry = Some(retry.unwrap_or_default().max(delay));
                    continue;
                }
            },
        };
        let legacy = document.kind.is_none();
        let (rt, origin, events) = (rt.clone(), origin.clone(), events.clone());
        let opened = tokio::task::spawn_blocking(move || {
            if legacy {
                rt.store.remember_collab_kind(id, kind)?;
            }
            match kind {
                DocumentKind::Memo => {
                    open_memo_document(&rt, &origin, &events, id, DocumentIntent::Edit, None)
                        .map(|_| ())
                }
                DocumentKind::Whiteboard => crate::board::open_board_document(
                    &rt,
                    &origin,
                    &events,
                    id,
                    DocumentIntent::Edit,
                    None,
                    true,
                )
                .map(|_| ()),
                _ => Ok(()),
            }
        })
        .await;
        if !matches!(opened, Ok(Ok(()))) {
            tracing::warn!(
                ?opened,
                "collaboration journal could not be opened for replay"
            );
            retry = Some(retry.unwrap_or_default().max(DISCOVERY_RETRY));
        }
    }
    retry
}

async fn renew_draft(
    graphql: AlkemioGraphqlClient,
    mut cancel: watch::Receiver<bool>,
    id: DocumentId,
) {
    tokio::select! {
        biased;
        _ = cancel.wait_for(|&stop| stop) => {}
        _ = async {
            if let Ok(Some(info)) = graphql.collab_document(DocumentRef::Id(id)).await
                && info.draft_expires_at.is_some()
                && let Err(error) = graphql.renew_collab_draft(id).await
            {
                tracing::debug!(%error, "collaboration draft renewal failed");
            }
        } => {}
    }
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::AtomicU64;
    use std::time::Duration;

    use alkemio_auth::StaticTokenProvider;
    use alkemio_domain::{MemoPoint, MemoSelection};

    use super::*;

    #[tokio::test]
    async fn activation_drains_closed_sqlite_journal_and_keeps_refused_updates() {
        use alkemio_auth::InMemorySecureStore;
        use alkemio_domain::{ActorId, AuthSession, DeviceId, MatrixIdCodec};
        use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};
        use tokio::net::TcpListener;

        async fn frame(socket: &mut BufReader<tokio::net::TcpStream>) -> Vec<u8> {
            assert_eq!(socket.read_u8().await.unwrap(), 0x82);
            let len = socket.read_u8().await.unwrap();
            assert!(len & 0x80 != 0, "client frames must be masked");
            let len = match len & 0x7f {
                126 => socket.read_u16().await.unwrap() as usize,
                127 => usize::try_from(socket.read_u64().await.unwrap()).unwrap(),
                len => len as usize,
            };
            let mut mask = [0; 4];
            socket.read_exact(&mut mask).await.unwrap();
            let mut bytes = vec![0; len];
            socket.read_exact(&mut bytes).await.unwrap();
            for (byte, key) in bytes.iter_mut().zip(mask.iter().cycle()) {
                *byte ^= key;
            }
            bytes
        }

        async fn send(socket: &mut BufReader<tokio::net::TcpStream>, payload: &[u8]) {
            assert!(payload.len() < 126);
            socket
                .get_mut()
                .write_all(&[0x82, payload.len() as u8])
                .await
                .unwrap();
            socket.get_mut().write_all(payload).await.unwrap();
        }

        let dir = tempfile::tempdir().unwrap();
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let base = url::Url::parse(&format!("http://{addr}/")).unwrap();
        let graphql = base.join("graphql").unwrap();
        let server_name = "alkem.io";
        let actor = ActorId(Uuid::from_u128(201));
        let memo = DocumentId(Uuid::from_u128(202));
        let board = DocumentId(Uuid::from_u128(203));
        let paused = DocumentId(Uuid::from_u128(204));
        let account = crate::account_storage_dir(dir.path(), &base, &graphql, server_name, actor);
        let store = LocalStore::open(&account, 0).unwrap();
        let memo_update = include_bytes!("../../alkemio-collab/tests/fixtures/memo.v1");
        let board_update = include_bytes!("../../alkemio-collab/tests/fixtures/board-viewer.v1");
        store
            .append_collab_for(memo, DocumentKind::Memo, memo_update)
            .unwrap();
        store
            .append_collab_for(board, DocumentKind::Whiteboard, board_update)
            .unwrap();
        store
            .append_collab_for(paused, DocumentKind::Memo, memo_update)
            .unwrap();
        store
            .set_collab_blocked(paused, Some(CollabBanner::SizeLimit))
            .unwrap();
        drop(store);
        drop(listener);

        let engine = MessengerEngine::new(
            crate::EngineConfig::new(
                base.clone(),
                graphql.clone(),
                server_name,
                dir.path().to_owned(),
                crate::OidcConfig::default(),
            ),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap();
        engine
            .login_with_session(AuthSession {
                homeserver_url: base,
                graphql_url: graphql,
                server_name: server_name.into(),
                actor_id: actor,
                matrix_user_id: MatrixIdCodec::new(server_name).unwrap().format_user(actor),
                device_id: DeviceId("journal-fixture".into()),
                access_token: "fixture-token".into(),
                refresh_token: None,
                expires_at_unix_secs: Some(9_999_999_999),
            })
            .await
            .unwrap();

        let runtime = engine.require_runtime().await.unwrap();
        tokio::time::timeout(Duration::from_secs(10), async {
            loop {
                let ready = {
                    let docs = runtime.documents.lock().unwrap();
                    matches!(docs.get(&memo), Some(RegisteredDocument::Memo(_)))
                        && matches!(docs.get(&board), Some(RegisteredDocument::Whiteboard(_)))
                        && !docs.contains_key(&paused)
                };
                if ready {
                    break;
                }
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        })
        .await
        .expect("startup should open both journal owners even while offline");

        let listener = TcpListener::bind(addr).await.unwrap();
        let requests = [
            format!("GET /collab/{}?type=memo ", memo.0),
            format!("GET /collab/{}?type=whiteboard ", board.0),
        ];
        let seen = tokio::time::timeout(Duration::from_secs(10), async {
            let mut seen = std::collections::BTreeSet::new();
            while seen.len() < requests.len() {
                let (socket, _) = listener.accept().await.unwrap();
                let mut socket = BufReader::new(socket);
                let mut line = String::new();
                socket.read_line(&mut line).await.unwrap();
                let request = requests
                    .iter()
                    .position(|expected| line.starts_with(expected));
                let mut authorized = false;
                let mut key = String::new();
                loop {
                    line.clear();
                    if socket.read_line(&mut line).await.unwrap() == 0 || line == "\r\n" {
                        break;
                    }
                    if let Some((header, value)) = line.split_once(':') {
                        if header.eq_ignore_ascii_case("sec-websocket-key") {
                            key = value.trim().to_owned();
                        }
                        if header.eq_ignore_ascii_case("authorization") {
                            authorized = value.trim() == "Bearer fixture-token";
                        }
                    }
                }
                if let Some(request) = request {
                    assert!(authorized);
                    assert!(seen.insert(request));
                    if request == 0 {
                        // This mock accepts the Memo, then answers its correlated save barrier.
                        key.push_str("258EAFA5-E914-47DA-95CA-C5AB0DC85B11");
                        let hex = crate::board_image_id::file_id(key.as_bytes());
                        let bytes: Vec<_> = (0..hex.len()).step_by(2)
                            .map(|i| u8::from_str_radix(&hex[i..i+2],16).unwrap()).collect();
                        let url = crate::board_image_id::data_url("application/octet-stream", &bytes);
                        let accept = url.split_once(',').unwrap().1;
                        let headers = format!("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {accept}\r\n\r\n");
                        socket.get_mut().write_all(headers.as_bytes()).await.unwrap();
                        send(&mut socket, b"\x03{\"kind\":\"admission\",\"mode\":\"write\"}").await;
                        send(&mut socket, &[0, 0, 1, 0]).await; // empty SyncStep1 state vector
                        assert!(frame(&mut socket).await.starts_with(&[0, 0]));
                        let replay = frame(&mut socket).await;
                        assert!(replay.starts_with(&[0, 1]) && replay.len() > 5);
                        send(&mut socket, &[0, 1, 2, 0, 0]).await;
                        let barrier = frame(&mut socket).await;
                        assert_eq!(barrier[0], 4);
                        let body: serde_json::Value = serde_json::from_slice(&barrier[1..]).unwrap();
                        let reply = format!("\x03{}", serde_json::json!({"kind":"persisted","requestId":body["requestId"]}));
                        assert_eq!(runtime.store.load_collab(memo).unwrap().journal.len(), 1);
                        send(&mut socket, reply.as_bytes()).await;
                        // Wait for the close frame emitted after the journal checkpoint.
                        assert_eq!(socket.read_u8().await.unwrap(), 0x88);
                        continue;
                    }
                }
                socket.get_mut().write_all(b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n").await.unwrap();
            }
            seen
        })
        .await
        .unwrap();
        assert_eq!(seen.len(), 2);

        tokio::time::timeout(Duration::from_secs(10), async {
            loop {
                if runtime.store.pending_collab_documents().unwrap().is_empty() {
                    break;
                }
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        })
        .await
        .expect("saved journals should drain and refused journals should park");
        for (id, banner) in [
            (board, CollabBanner::Unavailable),
            (paused, CollabBanner::SizeLimit),
        ] {
            assert_eq!(runtime.store.collab_blocked(id).unwrap(), Some(banner));
            let rows = runtime.store.load_collab(id).unwrap();
            assert_eq!(rows.journal.len(), 1);
            assert_eq!(
                rows.journal[0].1,
                if id == board {
                    board_update.as_slice()
                } else {
                    memo_update.as_slice()
                }
            );
        }
        let saved = runtime.store.load_collab(memo).unwrap();
        assert!(saved.journal.is_empty());
        assert!(saved.snapshot.is_some());
        assert_eq!(runtime.store.collab_blocked(memo).unwrap(), None);
        engine.force_shutdown().await;
    }

    #[tokio::test]
    async fn windows_have_independent_handles_and_delta_cursors() {
        let dir = tempfile::tempdir().unwrap();
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = url::Url::parse(&format!(
            "http://{}/graphql",
            listener.local_addr().unwrap()
        ))
        .unwrap();
        let (cancel, _) = watch::channel(false);
        let id = DocumentId(Uuid::new_v4());
        let store = Arc::new(LocalStore::open(dir.path(), 0).unwrap());
        store.checkpoint_collab(id, &[0, 0], true, None).unwrap();
        let tokens = Arc::new(StaticTokenProvider::new("fixture-token"));
        let session = DocumentSession::open(
            id,
            DocumentIntent::Edit,
            &url,
            tokens.clone(),
            Arc::new(SqliteJournal(store, DocumentKind::Memo)),
            CollabIdentity {
                name: "Fixture".into(),
                color: "#222222".into(),
            },
            cancel.subscribe(),
        )
        .unwrap();
        let document = Arc::new(MemoDocument {
            id: Uuid::new_v4(),
            document_id: id,
            intent: DocumentIntent::Edit,
            session,
            graphql: AlkemioGraphqlClient::new(reqwest::Client::new(), url, tokens),
            cancel: cancel.subscribe(),
            events: CoreEventBus::new(
                8,
                Arc::new(AtomicBool::new(false)),
                Arc::new(AtomicU64::new(1)),
                Arc::new(AtomicU64::new(0)),
            ),
            epoch: 1,
            signal_pending: AtomicBool::new(false),
            windows: Mutex::new(0),
        });
        let first = document
            .open_window(DocumentIntent::Edit, None)
            .unwrap()
            .unwrap();
        let second = document
            .open_window(DocumentIntent::Edit, None)
            .unwrap()
            .unwrap();
        assert_eq!(first.id(), second.id());
        assert!(!Arc::ptr_eq(&first, &second));
        let initial = first.snapshot().unwrap();
        let at = MemoPoint {
            segment: 0,
            cell: None,
            offset: 0,
        };
        second
            .command(
                initial.revision,
                MemoCommand::Replace {
                    range: MemoSelection {
                        anchor: at.clone(),
                        head: at,
                    },
                    text: "window edit".into(),
                },
            )
            .unwrap();
        assert!(!first.take_changes().unwrap().patches.is_empty());
        assert!(!second.take_changes().unwrap().patches.is_empty());
        assert!(first.take_changes().unwrap().patches.is_empty());

        first.close().unwrap();
        first.close().unwrap();
        drop(first);
        assert!(second.status().unwrap().editable);
        assert_eq!(*document.windows.lock().unwrap(), 1);
        let mut changed = document.session.subscribe();
        drop(second);
        tokio::time::timeout(Duration::from_secs(3), async {
            while document.session.status().phase != CollabPhase::Closed {
                changed.changed().await.unwrap();
            }
        })
        .await
        .unwrap();
        assert!(
            document
                .open_window(DocumentIntent::Edit, None)
                .unwrap()
                .is_none()
        );
    }

    #[tokio::test]
    async fn wss_dial_builds_explicit_rustls_provider_without_panicking() {
        // Reserve and immediately release an ephemeral localhost port so TCP connect fails
        // deterministically AFTER constructing the rustls Connector for `wss://`.
        let port = std::net::TcpListener::bind("127.0.0.1:0")
            .unwrap()
            .local_addr()
            .unwrap()
            .port();
        let origin = url::Url::parse(&format!("https://127.0.0.1:{port}")).unwrap();
        let dir = tempfile::tempdir().unwrap();
        let (cancel, _) = watch::channel(false);
        let store = Arc::new(LocalStore::open(dir.path(), 0).unwrap());
        let session = DocumentSession::open(
            DocumentId(Uuid::new_v4()),
            DocumentIntent::View,
            &origin,
            Arc::new(StaticTokenProvider::new("fixture-token")),
            Arc::new(SqliteJournal(store, DocumentKind::Memo)),
            CollabIdentity {
                name: "Fixture".into(),
                color: "#222222".into(),
            },
            cancel.subscribe(),
        )
        .unwrap();
        let mut changed = session.subscribe();
        tokio::time::timeout(Duration::from_secs(5), async {
            while session.status().phase != CollabPhase::Offline {
                changed.changed().await.unwrap();
            }
        })
        .await
        .expect("wss:// dial must transition to Offline rather than panicking on CryptoProvider");
        session.close().unwrap();
    }
}
